import Compression
import Foundation
import ImageIO
import PDFKit
import UIKit
import UniformTypeIdentifiers
import Vision

/// Result of extracting on-device content from a user-selected file URL.
enum ZDRDeviceAttachmentExtractionResult: Equatable, Sendable {
    case text(content: String, wasTruncated: Bool, originalByteCount: Int, ocrPageCount: Int)
    case image(data: Data, suggestedFilename: String)
    case notRegularFile
    case emptyFile
    case fileTooLarge(maxBytes: Int)
    case emptyOrUnreadableDocument
    case unsupportedBinary
}

/// Pure on-device attachment extractor supporting iCloud Drive coordination, PDFs (with
/// automatic Vision OCR fallback for scanned/signed documents), DOCX archives (bounded
/// pure-Swift ZIP + raw deflate + XML parsing), RTF, HTML, images picked via Files, and
/// plain text/code files (UTF-8, UTF-16, ISO-Latin-1). Zero network calls.
enum ZDRDeviceAttachmentExtractor: Sendable {
    static let maxPDFFileSizeBytes: Int = 15 * 1024 * 1024
    static let maxDOCXFileSizeBytes: Int = 10 * 1024 * 1024
    static let maxRichTextFileSizeBytes: Int = 4 * 1024 * 1024
    static let maxPlainTextFileSizeBytes: Int = 4 * 1024 * 1024
    static let maxImageFileSizeBytes: Int = 20 * 1024 * 1024
    static let maxAttachmentTextBytes: Int = 48 * 1024
    static let maxDOCXDecompressedXMLBytes: Int = 4 * 1024 * 1024
    static let maxPDFOCRPages: Int = 12
    static let maxPDFOCRDimensionPixels: CGFloat = 1600
    static let pdfOCRRenderScale: CGFloat = 1.5

    private static let maxZIPCentralDirectoryEntries = 2_048

    private enum DetectedKind {
        case pdf
        case docx
        case rtf
        case html
        case image
        case plainText
    }

    // MARK: - Public Entry Point

    /// Coordinates security-scoped and iCloud Drive access and extracts bounded content
    /// off the main actor.
    static func extract(
        from url: URL,
        maxTextBytes: Int = maxAttachmentTextBytes
    ) -> ZDRDeviceAttachmentExtractionResult {
        guard maxTextBytes > 0 else {
            return .emptyOrUnreadableDocument
        }

        let didAccess = url.startAccessingSecurityScopedResource()
        defer {
            if didAccess {
                url.stopAccessingSecurityScopedResource()
            }
        }

        var coordinationError: NSError?
        var extractionResult: ZDRDeviceAttachmentExtractionResult?
        let coordinator = NSFileCoordinator()
        coordinator.coordinate(
            readingItemAt: url,
            options: .withoutChanges,
            error: &coordinationError
        ) { coordinatedURL in
            extractionResult = extractCoordinatedFile(
                at: coordinatedURL,
                suggestedFilename: url.lastPathComponent,
                maxTextBytes: maxTextBytes
            )
        }

        if let extractionResult {
            return extractionResult
        }
        if coordinationError != nil {
            return .emptyOrUnreadableDocument
        }
        return .emptyOrUnreadableDocument
    }

    /// Disambiguates duplicate attachment basenames cleanly (`README.md` becomes `README (2).md`).
    static func disambiguatedFilename(
        _ proposedName: String,
        existingNames: [String]
    ) -> String {
        let trimmed = proposedName.trimmingCharacters(in: .whitespacesAndNewlines)
        let baseCandidate = trimmed.isEmpty ? "attachment.txt" : trimmed
        let existingSet = Set(existingNames)
        guard existingSet.contains(baseCandidate) else {
            return baseCandidate
        }

        let (stem, ext) = splitStemAndExtension(baseCandidate)
        var counter = 2
        while counter < 10_000 {
            let next = ext.isEmpty ? "\(stem) (\(counter))" : "\(stem) (\(counter)).\(ext)"
            if !existingSet.contains(next) {
                return next
            }
            counter += 1
        }
        let suffix = UUID().uuidString.prefix(6).lowercased()
        return ext.isEmpty ? "\(stem) (\(suffix))" : "\(stem) (\(suffix)).\(ext)"
    }

    /// Generates a unique photo filename that will not collide across multi-batch selections.
    static func uniquePhotoFilename(
        preferredName: String? = nil,
        existingNames: [String]
    ) -> String {
        if let preferredName {
            let trimmed = preferredName.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                let (stem, _) = splitStemAndExtension(trimmed)
                let normalized = stem.isEmpty ? "photo.jpg" : "\(stem).jpg"
                return disambiguatedFilename(normalized, existingNames: existingNames)
            }
        }
        let prefix = UUID().uuidString.prefix(8).lowercased()
        return disambiguatedFilename("photo-\(prefix).jpg", existingNames: existingNames)
    }

    /// Maps an extraction failure into a clear, calm user-facing error message.
    static func failureMessage(for result: ZDRDeviceAttachmentExtractionResult) -> String? {
        switch result {
        case .text, .image:
            return nil
        case .notRegularFile:
            return "Folders cannot be attached. Choose a file instead."
        case .emptyFile:
            return "This file is empty."
        case .fileTooLarge(let maxBytes):
            let mb = max(1, maxBytes / (1024 * 1024))
            return "Files larger than \(mb) MB cannot be attached."
        case .emptyOrUnreadableDocument:
            return "Could not read text from this document."
        case .unsupportedBinary:
            return "This file format is not supported. Try a PDF, DOCX, RTF, image, or text file."
        }
    }

    // MARK: - Coordinated File Dispatch

    private static func extractCoordinatedFile(
        at url: URL,
        suggestedFilename: String,
        maxTextBytes: Int
    ) -> ZDRDeviceAttachmentExtractionResult {
        guard let values = try? url.resourceValues(
            forKeys: [.isRegularFileKey, .isDirectoryKey, .fileSizeKey, .contentTypeKey]
        ) else {
            return .emptyOrUnreadableDocument
        }

        if values.isDirectory == true || values.isRegularFile == false {
            return .notRegularFile
        }

        if let reportedSize = values.fileSize, reportedSize == 0 {
            return .emptyFile
        }

        let filename = suggestedFilename.isEmpty ? url.lastPathComponent : suggestedFilename
        let headerSniff = readPrefixBytes(from: url, count: 16)
        guard let headerSniff else {
            return .emptyOrUnreadableDocument
        }
        if headerSniff.isEmpty {
            return .emptyFile
        }

        let kind = detectKind(
            url: url,
            contentType: values.contentType,
            headerBytes: headerSniff
        )

        func extractBounded(
            maxBytes: Int,
            transform: (Data) -> ZDRDeviceAttachmentExtractionResult
        ) -> ZDRDeviceAttachmentExtractionResult {
            if let size = values.fileSize, size > maxBytes {
                return .fileTooLarge(maxBytes: maxBytes)
            }
            switch readBoundedFile(from: url, maxBytes: maxBytes) {
            case .data(let data):
                return data.isEmpty ? .emptyFile : transform(data)
            case .tooLarge:
                return .fileTooLarge(maxBytes: maxBytes)
            case .failed:
                return .emptyOrUnreadableDocument
            }
        }

        switch kind {
        case .pdf:
            return extractBounded(maxBytes: maxPDFFileSizeBytes) { data in
                extractPDF(data: data, fallbackURL: url, maxTextBytes: maxTextBytes)
            }

        case .docx:
            return extractBounded(maxBytes: maxDOCXFileSizeBytes) { data in
                extractDOCX(data: data, maxTextBytes: maxTextBytes)
            }

        case .rtf:
            return extractBounded(maxBytes: maxRichTextFileSizeBytes) { data in
                extractRTF(data: data, maxTextBytes: maxTextBytes)
            }

        case .html:
            return extractBounded(maxBytes: maxRichTextFileSizeBytes) { data in
                extractHTML(data: data, maxTextBytes: maxTextBytes)
            }

        case .image:
            return extractBounded(maxBytes: maxImageFileSizeBytes) { data in
                extractImage(data: data, filename: filename)
            }

        case .plainText:
            if let size = values.fileSize, size > maxPlainTextFileSizeBytes {
                return .fileTooLarge(maxBytes: maxPlainTextFileSizeBytes)
            }
            let readWindow = min(maxPlainTextFileSizeBytes, max(maxTextBytes * 2 + 8, maxTextBytes + 8))
            guard let handle = try? FileHandle(forReadingFrom: url) else {
                return .emptyOrUnreadableDocument
            }
            defer { try? handle.close() }

            var buffer = Data()
            var remaining = readWindow + 1
            do {
                while remaining > 0 {
                    let chunkSize = min(65_536, remaining)
                    guard let chunk = try handle.read(upToCount: chunkSize), !chunk.isEmpty else {
                        break
                    }
                    buffer.append(chunk)
                    remaining -= chunk.count
                }
            } catch {
                return .emptyOrUnreadableDocument
            }

            if buffer.isEmpty {
                return .emptyFile
            }

            let fileHadMoreThanReadWindow = buffer.count > readWindow
            let originalBytes = values.fileSize ?? buffer.count
            if originalBytes > maxPlainTextFileSizeBytes {
                return .fileTooLarge(maxBytes: maxPlainTextFileSizeBytes)
            }
            let boundedSlice = fileHadMoreThanReadWindow ? Data(buffer.prefix(readWindow)) : buffer
            return extractPlainText(
                from: boundedSlice,
                originalByteCount: originalBytes,
                wasInputTruncated: fileHadMoreThanReadWindow,
                maxTextBytes: maxTextBytes
            )
        }
    }

    // MARK: - Kind Detection

    private static func detectKind(
        url: URL,
        contentType: UTType?,
        headerBytes: Data
    ) -> DetectedKind {
        let ext = url.pathExtension.lowercased()

        if ext == "pdf" || contentType?.conforms(to: .pdf) == true || startsWithASCII(headerBytes, "%PDF-") {
            return .pdf
        }
        if ext == "docx" || contentType?.identifier == "org.openxmlformats.wordprocessingml.document" {
            return .docx
        }
        if ext == "rtf" || contentType?.conforms(to: .rtf) == true || startsWithASCII(headerBytes, "{\\rtf") {
            return .rtf
        }
        if ext == "html" || ext == "htm" || contentType?.conforms(to: .html) == true {
            return .html
        }

        let imageExtensions: Set<String> = [
            "png", "jpg", "jpeg", "heic", "heif", "webp", "gif", "bmp", "tif", "tiff"
        ]
        if imageExtensions.contains(ext) {
            return .image
        }
        if ext != "svg",
           let contentType,
           contentType.conforms(to: .image),
           !contentType.conforms(to: .svg) {
            return .image
        }
        if isRecognizedImageMagic(headerBytes) {
            return .image
        }

        return .plainText
    }

    private static func startsWithASCII(_ data: Data, _ prefix: String) -> Bool {
        let prefixBytes = Array(prefix.utf8)
        guard data.count >= prefixBytes.count else { return false }
        for idx in 0..<prefixBytes.count {
            if data[data.startIndex + idx] != prefixBytes[idx] {
                return false
            }
        }
        return true
    }

    private static func isRecognizedImageMagic(_ data: Data) -> Bool {
        guard data.count >= 4 else { return false }
        let b0 = data[data.startIndex]
        let b1 = data[data.startIndex + 1]
        let b2 = data[data.startIndex + 2]
        let b3 = data[data.startIndex + 3]

        // PNG: 89 50 4E 47
        if b0 == 0x89 && b1 == 0x50 && b2 == 0x4E && b3 == 0x47 { return true }
        // JPEG: FF D8 FF
        if b0 == 0xFF && b1 == 0xD8 && b2 == 0xFF { return true }
        // GIF87a / GIF89a
        if b0 == 0x47 && b1 == 0x49 && b2 == 0x46 && b3 == 0x38 { return true }
        // WebP: RIFF....WEBP
        if data.count >= 12,
           b0 == 0x52 && b1 == 0x49 && b2 == 0x46 && b3 == 0x46,
           data[data.startIndex + 8] == 0x57 && data[data.startIndex + 9] == 0x45
            && data[data.startIndex + 10] == 0x42 && data[data.startIndex + 11] == 0x50 {
            return true
        }
        // HEIC/HEIF ISO BMFF ftyp box
        if data.count >= 12,
           data[data.startIndex + 4] == 0x66 && data[data.startIndex + 5] == 0x74
            && data[data.startIndex + 6] == 0x79 && data[data.startIndex + 7] == 0x70 {
            let brand = String(decoding: data[(data.startIndex + 8)..<(data.startIndex + 12)], as: UTF8.self)
            if ["heic", "heix", "hevc", "hevx", "mif1", "msf1"].contains(brand) {
                return true
            }
        }
        return false
    }

    // MARK: - Bounded File Reading

    private enum BoundedReadResult {
        case data(Data)
        case tooLarge
        case failed
    }

    private static func readPrefixBytes(from url: URL, count: Int) -> Data? {
        guard let handle = try? FileHandle(forReadingFrom: url) else {
            return nil
        }
        defer { try? handle.close() }
        do {
            return try handle.read(upToCount: count) ?? Data()
        } catch {
            return nil
        }
    }

    private static func readBoundedFile(from url: URL, maxBytes: Int) -> BoundedReadResult {
        guard let handle = try? FileHandle(forReadingFrom: url) else {
            return .failed
        }
        defer { try? handle.close() }

        var data = Data()
        let limit = maxBytes + 1
        do {
            while data.count < limit {
                let toRead = min(65_536, limit - data.count)
                guard let chunk = try handle.read(upToCount: toRead), !chunk.isEmpty else {
                    break
                }
                data.append(chunk)
            }
        } catch {
            return .failed
        }
        if data.count > maxBytes {
            return .tooLarge
        }
        return .data(data)
    }

    // MARK: - PDF + On-Device Vision OCR

    static func extractPDF(
        data: Data,
        fallbackURL: URL? = nil,
        maxTextBytes: Int = maxAttachmentTextBytes,
        ocrRecognizer: (@Sendable (CGImage) -> String)? = nil
    ) -> ZDRDeviceAttachmentExtractionResult {
        guard let document = PDFDocument(data: data) ?? fallbackURL.flatMap({ PDFDocument(url: $0) }) else {
            return .emptyOrUnreadableDocument
        }
        if document.isLocked && !document.unlock(withPassword: "") {
            return .emptyOrUnreadableDocument
        }
        let totalPages = document.pageCount
        guard totalPages > 0 else {
            return .emptyOrUnreadableDocument
        }

        // Pass 1: Extract selectable PDF text page-by-page.
        var pageBlocks: [String] = []
        var byteTotal = 0
        var truncatedByBytes = false

        for pageIndex in 0..<totalPages {
            guard let page = document.page(at: pageIndex) else { continue }
            let rawText = page.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !rawText.isEmpty else { continue }

            let block = "[Page \(pageIndex + 1)]\n\(rawText)"
            let separatorCost = pageBlocks.isEmpty ? 0 : 2
            let blockBytes = block.utf8.count
            if byteTotal + separatorCost + blockBytes > maxTextBytes {
                let remainingBudget = maxTextBytes - byteTotal - separatorCost
                if remainingBudget > 32 {
                    pageBlocks.append(truncateUTF8Cleanly(block, maxBytes: remainingBudget))
                }
                truncatedByBytes = true
                break
            }
            pageBlocks.append(block)
            byteTotal += separatorCost + blockBytes
        }

        if !pageBlocks.isEmpty {
            let joined = pageBlocks.joined(separator: "\n\n")
            if truncatedByBytes {
                let notice = "\n\n[Truncated to \(kilobytesLabel(for: maxTextBytes)) of \(totalPages) pages]"
                return .text(
                    content: joined + notice,
                    wasTruncated: true,
                    originalByteCount: data.count,
                    ocrPageCount: 0
                )
            }
            return .text(
                content: joined,
                wasTruncated: false,
                originalByteCount: data.count,
                ocrPageCount: 0
            )
        }

        // Pass 2: Scanned/signed PDF fallback via Apple's on-device Vision OCR.
        let pagesToOCR = min(totalPages, maxPDFOCRPages)
        var ocrBlocks: [String] = []
        var ocrBytes = 0
        var ocrPagesExtracted = 0
        var ocrTruncatedByBytes = false

        for pageIndex in 0..<pagesToOCR {
            guard let page = document.page(at: pageIndex) else { continue }
            let recognizedText: String = autoreleasepool {
                guard let cgImage = renderPDFPageForOCR(page) else { return "" }
                if let ocrRecognizer {
                    return ocrRecognizer(cgImage)
                }
                return recognizeTextOnDevice(from: cgImage)
            }
            let trimmed = recognizedText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }

            ocrPagesExtracted += 1
            let block = "[Page \(pageIndex + 1) (OCR)]\n\(trimmed)"
            let separatorCost = ocrBlocks.isEmpty ? 0 : 2
            let blockBytes = block.utf8.count
            if ocrBytes + separatorCost + blockBytes > maxTextBytes {
                let remainingBudget = maxTextBytes - ocrBytes - separatorCost
                if remainingBudget > 32 {
                    ocrBlocks.append(truncateUTF8Cleanly(block, maxBytes: remainingBudget))
                }
                ocrTruncatedByBytes = true
                break
            }
            ocrBlocks.append(block)
            ocrBytes += separatorCost + blockBytes
        }

        guard !ocrBlocks.isEmpty else {
            return .emptyOrUnreadableDocument
        }

        var combinedOCR = ocrBlocks.joined(separator: "\n\n")
        let truncatedByPageCap = !ocrTruncatedByBytes && totalPages > pagesToOCR
        if ocrTruncatedByBytes {
            combinedOCR += "\n\n[Truncated to \(kilobytesLabel(for: maxTextBytes)) of \(totalPages) pages]"
        } else if truncatedByPageCap {
            combinedOCR += "\n\n[OCR processed first \(pagesToOCR) of \(totalPages) pages]"
        }

        return .text(
            content: combinedOCR,
            wasTruncated: ocrTruncatedByBytes || truncatedByPageCap,
            originalByteCount: data.count,
            ocrPageCount: ocrPagesExtracted
        )
    }

    private static func renderPDFPageForOCR(_ page: PDFPage) -> CGImage? {
        let box = page.bounds(for: .mediaBox)
        guard box.width > 0, box.height > 0 else { return nil }

        let rotation = ((page.rotation % 360) + 360) % 360
        let displayedWidth = (rotation == 90 || rotation == 270) ? box.height : box.width
        let displayedHeight = (rotation == 90 || rotation == 270) ? box.width : box.height
        let longestSide = max(displayedWidth, displayedHeight)
        guard longestSide > 0 else { return nil }

        let clampedScale = min(pdfOCRRenderScale, maxPDFOCRDimensionPixels / longestSide)
        let pixelWidth = max(1, Int((displayedWidth * clampedScale).rounded()))
        let pixelHeight = max(1, Int((displayedHeight * clampedScale).rounded()))

        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue
        guard let context = CGContext(
            data: nil,
            width: pixelWidth,
            height: pixelHeight,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            return nil
        }

        context.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: pixelWidth, height: pixelHeight))
        context.interpolationQuality = .high

        context.saveGState()
        context.scaleBy(x: clampedScale, y: clampedScale)
        context.concatenate(page.transform(for: .mediaBox))
        page.draw(with: .mediaBox, to: context)
        context.restoreGState()

        return context.makeImage()
    }

    private static func recognizeTextOnDevice(from cgImage: CGImage) -> String {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.automaticallyDetectsLanguage = true

        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        do {
            try handler.perform([request])
        } catch {
            return ""
        }
        let lines = (request.results ?? []).compactMap { observation in
            observation.topCandidates(1).first?.string
        }
        return lines.joined(separator: "\n")
    }

    // MARK: - DOCX (Bounded Pure-Swift ZIP + Compression + XMLParser)

    static func extractDOCX(
        data: Data,
        maxTextBytes: Int = maxAttachmentTextBytes
    ) -> ZDRDeviceAttachmentExtractionResult {
        guard let xmlData = extractZIPMember(
            named: "word/document.xml",
            from: data,
            maxDecompressedBytes: maxDOCXDecompressedXMLBytes
        ) else {
            return .emptyOrUnreadableDocument
        }

        let delegate = DOCXDocumentXMLDelegate(maxCharacterBudget: max(maxTextBytes * 2, 131_072))
        let parser = XMLParser(data: xmlData)
        parser.shouldResolveExternalEntities = false
        parser.shouldProcessNamespaces = false
        parser.delegate = delegate
        _ = parser.parse()

        let extracted = delegate.extractedText().trimmingCharacters(in: .whitespacesAndNewlines)
        guard !extracted.isEmpty else {
            return .emptyOrUnreadableDocument
        }

        return boundedTextResult(
            extracted,
            originalByteCount: data.count,
            wasInputTruncated: delegate.didHitBudget,
            maxTextBytes: maxTextBytes
        )
    }

    private final class DOCXDocumentXMLDelegate: NSObject, XMLParserDelegate {
        private let maxCharacterBudget: Int
        private var paragraphs: [String] = []
        private var currentParagraph = ""
        private var isInsideTextRun = false
        private var totalChars = 0
        private(set) var didHitBudget = false

        init(maxCharacterBudget: Int) {
            self.maxCharacterBudget = maxCharacterBudget
        }

        func extractedText() -> String {
            if !currentParagraph.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                paragraphs.append(currentParagraph.trimmingCharacters(in: .whitespaces))
                currentParagraph = ""
            }
            return paragraphs.joined(separator: "\n\n")
        }

        private func localName(of elementName: String) -> String {
            if let colon = elementName.lastIndex(of: ":") {
                return String(elementName[elementName.index(after: colon)...])
            }
            return elementName
        }

        func parser(
            _ parser: XMLParser,
            didStartElement elementName: String,
            namespaceURI: String?,
            qualifiedName qName: String?,
            attributes attributeDict: [String: String] = [:]
        ) {
            guard !didHitBudget else {
                parser.abortParsing()
                return
            }
            switch localName(of: elementName) {
            case "p":
                currentParagraph = ""
            case "t":
                isInsideTextRun = true
            case "tab":
                appendFragment("\t")
            case "br", "cr":
                appendFragment("\n")
            default:
                break
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            guard isInsideTextRun, !didHitBudget else { return }
            appendFragment(string)
        }

        func parser(
            _ parser: XMLParser,
            didEndElement elementName: String,
            namespaceURI: String?,
            qualifiedName qName: String?
        ) {
            switch localName(of: elementName) {
            case "t":
                isInsideTextRun = false
            case "tc":
                if !currentParagraph.isEmpty && !currentParagraph.hasSuffix("\t") {
                    appendFragment("\t")
                }
            case "p":
                let trimmed = currentParagraph.trimmingCharacters(in: .whitespaces)
                if !trimmed.isEmpty {
                    paragraphs.append(trimmed)
                }
                currentParagraph = ""
            default:
                break
            }
        }

        private func appendFragment(_ fragment: String) {
            let remaining = maxCharacterBudget - totalChars
            guard remaining > 0 else {
                didHitBudget = true
                return
            }
            if fragment.count > remaining {
                currentParagraph.append(contentsOf: fragment.prefix(remaining))
                totalChars = maxCharacterBudget
                didHitBudget = true
            } else {
                currentParagraph.append(fragment)
                totalChars += fragment.count
            }
        }
    }

    static func extractZIPMember(
        named targetPath: String,
        from archive: Data,
        maxDecompressedBytes: Int
    ) -> Data? {
        let normalizedTarget = targetPath.lowercased()

        // Prefer Central Directory (handles entries using data descriptors with 0 local sizes).
        if let entry = findCentralDirectoryEntry(named: normalizedTarget, in: archive) {
            return readAndDecompressZIPEntry(
                entry,
                from: archive,
                maxDecompressedBytes: maxDecompressedBytes
            )
        }

        // Fallback: scan local file headers sequentially when EOCD is absent.
        if let entry = findLocalHeaderEntry(named: normalizedTarget, in: archive) {
            return readAndDecompressZIPEntry(
                entry,
                from: archive,
                maxDecompressedBytes: maxDecompressedBytes
            )
        }

        return nil
    }

    private struct ZIPMemberLocation {
        let compressionMethod: UInt16
        let compressedSize: Int
        let uncompressedSize: Int
        let localHeaderOffset: Int
    }

    private static func findCentralDirectoryEntry(
        named normalizedTarget: String,
        in data: Data
    ) -> ZIPMemberLocation? {
        guard data.count >= 22 else { return nil }
        let searchMin = max(0, data.count - 65_557)
        var eocdOffset: Int?
        var cursor = data.count - 22
        while cursor >= searchMin {
            if readUInt32LE(data, at: cursor) == 0x0605_4B50 {
                eocdOffset = cursor
                break
            }
            cursor -= 1
        }
        guard let eocd = eocdOffset else { return nil }

        let totalEntries = Int(readUInt16LE(data, at: eocd + 10) ?? 0)
        let cdSize = Int(readUInt32LE(data, at: eocd + 12) ?? 0)
        let cdOffset = Int(readUInt32LE(data, at: eocd + 16) ?? 0)
        guard cdOffset >= 0, cdSize >= 0, cdOffset <= data.count - cdSize else {
            return nil
        }

        let cdEnd = cdOffset + cdSize
        var pos = cdOffset
        var visited = 0
        let entryCap = min(totalEntries, maxZIPCentralDirectoryEntries)

        while visited < entryCap && pos + 46 <= cdEnd {
            guard readUInt32LE(data, at: pos) == 0x0201_4B50 else { break }
            guard let method = readUInt16LE(data, at: pos + 10),
                  let compSize32 = readUInt32LE(data, at: pos + 20),
                  let uncompSize32 = readUInt32LE(data, at: pos + 24),
                  let nameLen = readUInt16LE(data, at: pos + 28),
                  let extraLen = readUInt16LE(data, at: pos + 30),
                  let commentLen = readUInt16LE(data, at: pos + 32),
                  let localOffset32 = readUInt32LE(data, at: pos + 42) else {
                break
            }

            let nameStart = pos + 46
            let nameEnd = nameStart + Int(nameLen)
            let nextPos = nameEnd + Int(extraLen) + Int(commentLen)
            guard nameEnd <= cdEnd, nextPos <= cdEnd else { break }

            let nameSlice = data[(data.startIndex + nameStart)..<(data.startIndex + nameEnd)]
            let rawName = String(decoding: nameSlice, as: UTF8.self)
            let cleanName = rawName.hasPrefix("./") ? String(rawName.dropFirst(2)) : rawName
            if cleanName.lowercased() == normalizedTarget {
                return ZIPMemberLocation(
                    compressionMethod: method,
                    compressedSize: Int(compSize32),
                    uncompressedSize: Int(uncompSize32),
                    localHeaderOffset: Int(localOffset32)
                )
            }
            pos = nextPos
            visited += 1
        }
        return nil
    }

    private static func findLocalHeaderEntry(
        named normalizedTarget: String,
        in data: Data
    ) -> ZIPMemberLocation? {
        var pos = 0
        var visited = 0
        while visited < maxZIPCentralDirectoryEntries && pos + 30 <= data.count {
            guard readUInt32LE(data, at: pos) == 0x0403_4B50 else { break }
            guard let method = readUInt16LE(data, at: pos + 8),
                  let compSize32 = readUInt32LE(data, at: pos + 18),
                  let uncompSize32 = readUInt32LE(data, at: pos + 22),
                  let nameLen = readUInt16LE(data, at: pos + 26),
                  let extraLen = readUInt16LE(data, at: pos + 28) else {
                break
            }
            let nameStart = pos + 30
            let nameEnd = nameStart + Int(nameLen)
            let dataStart = nameEnd + Int(extraLen)
            let compSize = Int(compSize32)
            guard dataStart <= data.count, compSize <= data.count - dataStart else { break }

            let nameSlice = data[(data.startIndex + nameStart)..<(data.startIndex + nameEnd)]
            let rawName = String(decoding: nameSlice, as: UTF8.self)
            let cleanName = rawName.hasPrefix("./") ? String(rawName.dropFirst(2)) : rawName
            if cleanName.lowercased() == normalizedTarget {
                return ZIPMemberLocation(
                    compressionMethod: method,
                    compressedSize: compSize,
                    uncompressedSize: Int(uncompSize32),
                    localHeaderOffset: pos
                )
            }
            pos = dataStart + compSize
            visited += 1
        }
        return nil
    }

    private static func readAndDecompressZIPEntry(
        _ entry: ZIPMemberLocation,
        from data: Data,
        maxDecompressedBytes: Int
    ) -> Data? {
        guard entry.uncompressedSize <= maxDecompressedBytes else { return nil }
        let header = entry.localHeaderOffset
        guard header >= 0, header + 30 <= data.count else { return nil }
        guard readUInt32LE(data, at: header) == 0x0403_4B50 else { return nil }
        guard let localNameLen = readUInt16LE(data, at: header + 26),
              let localExtraLen = readUInt16LE(data, at: header + 28) else {
            return nil
        }
        let payloadStart = header + 30 + Int(localNameLen) + Int(localExtraLen)
        guard payloadStart <= data.count,
              entry.compressedSize >= 0,
              entry.compressedSize <= data.count - payloadStart else {
            return nil
        }

        let slice = data[(data.startIndex + payloadStart)..<(data.startIndex + payloadStart + entry.compressedSize)]
        switch entry.compressionMethod {
        case 0:
            guard slice.count <= maxDecompressedBytes else { return nil }
            return Data(slice)
        case 8:
            return inflateRawDeflateBounded(Data(slice), maxOutputBytes: maxDecompressedBytes)
        default:
            return nil
        }
    }

    private static func inflateRawDeflateBounded(
        _ compressed: Data,
        maxOutputBytes: Int
    ) -> Data? {
        guard !compressed.isEmpty else { return Data() }

        let chunkSize = 65_536
        let dstBuffer = UnsafeMutablePointer<UInt8>.allocate(capacity: chunkSize)
        defer { dstBuffer.deallocate() }

        var stream = compression_stream(
            dst_ptr: dstBuffer,
            dst_size: 0,
            src_ptr: UnsafePointer(dstBuffer),
            src_size: 0,
            state: nil
        )
        let initStatus = compression_stream_init(&stream, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB)
        guard initStatus != COMPRESSION_STATUS_ERROR else { return nil }
        defer { compression_stream_destroy(&stream) }

        var output = Data()
        output.reserveCapacity(min(compressed.count * 4, maxOutputBytes))

        let success: Bool = compressed.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.bindMemory(to: UInt8.self).baseAddress else {
                return false
            }
            stream.src_ptr = base
            stream.src_size = compressed.count

            while true {
                stream.dst_ptr = dstBuffer
                stream.dst_size = chunkSize
                let status = compression_stream_process(&stream, Int32(COMPRESSION_STREAM_FINALIZE.rawValue))
                let produced = chunkSize - stream.dst_size
                if produced > 0 {
                    if output.count + produced > maxOutputBytes {
                        return false
                    }
                    output.append(dstBuffer, count: produced)
                }
                if status == COMPRESSION_STATUS_END {
                    return true
                }
                if status == COMPRESSION_STATUS_ERROR {
                    return false
                }
                if produced == 0 && stream.src_size == 0 {
                    return false
                }
            }
        }

        return success ? output : nil
    }

    private static func readUInt16LE(_ data: Data, at offset: Int) -> UInt16? {
        guard offset >= 0, offset + 2 <= data.count else { return nil }
        let idx = data.startIndex + offset
        return UInt16(data[idx]) | (UInt16(data[idx + 1]) << 8)
    }

    private static func readUInt32LE(_ data: Data, at offset: Int) -> UInt32? {
        guard offset >= 0, offset + 4 <= data.count else { return nil }
        let idx = data.startIndex + offset
        return UInt32(data[idx])
            | (UInt32(data[idx + 1]) << 8)
            | (UInt32(data[idx + 2]) << 16)
            | (UInt32(data[idx + 3]) << 24)
    }

    // MARK: - RTF & HTML

    static func extractRTF(
        data: Data,
        maxTextBytes: Int = maxAttachmentTextBytes
    ) -> ZDRDeviceAttachmentExtractionResult {
        if let attributed = try? NSAttributedString(
            data: data,
            options: [.documentType: NSAttributedString.DocumentType.rtf],
            documentAttributes: nil
        ) {
            let trimmed = attributed.string.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                return boundedTextResult(
                    trimmed,
                    originalByteCount: data.count,
                    wasInputTruncated: false,
                    maxTextBytes: maxTextBytes
                )
            }
        }
        return .emptyOrUnreadableDocument
    }

    static func extractHTML(
        data: Data,
        maxTextBytes: Int = maxAttachmentTextBytes
    ) -> ZDRDeviceAttachmentExtractionResult {
        guard let decoded = decodeTextBytes(data, wasInputTruncated: false) else {
            return .emptyOrUnreadableDocument
        }
        let scanBudget = maxTextBytes > 0 ? maxTextBytes + 1024 : 0
        let plain = stripHTMLToPlainText(decoded, maxOutputBytes: scanBudget)
        guard !plain.isEmpty else {
            return .emptyOrUnreadableDocument
        }
        return boundedTextResult(
            plain,
            originalByteCount: data.count,
            wasInputTruncated: false,
            maxTextBytes: maxTextBytes
        )
    }

    private static let htmlBlockEndTags: Set<String> = [
        "p", "div", "section", "article", "header", "footer",
        "h1", "h2", "h3", "h4", "h5", "h6", "tr", "li", "blockquote", "pre"
    ]

    private static let htmlSkippedContainers: Set<String> = [
        "script", "style", "noscript", "head"
    ]

    /// Single-pass O(N) streaming HTML-to-plain-text tokenizer and forward entity decoder.
    /// Avoids regex compilation, catastrophic backtracking, and quadratic `replaceSubrange`
    /// shifts, and stops scanning early once `maxOutputBytes` of normalized plain text is reached.
    static func stripHTMLToPlainText(_ html: String, maxOutputBytes: Int? = nil) -> String {
        guard !html.isEmpty else { return "" }
        let limit = maxOutputBytes ?? Int.max
        let bytes = Array(html.utf8)
        let count = bytes.count

        var outputBytes: [UInt8] = []
        outputBytes.reserveCapacity(min(count, max(256, min(limit, 65_536))))

        var i = 0
        var skippingTag: [UInt8]? = nil
        var pendingSpace = false
        var consecutiveNewlines = 0
        var hasEmittedNonWhitespace = false

        @inline(__always)
        func emitNewline() {
            guard hasEmittedNonWhitespace else { return }
            pendingSpace = false
            if consecutiveNewlines < 2 {
                outputBytes.append(0x0A)
                consecutiveNewlines += 1
            }
        }

        @inline(__always)
        func emitTextBytes<S: Sequence>(_ seq: S) where S.Element == UInt8 {
            for b in seq {
                if b == 0x0D {
                    continue
                }
                if b == 0x0A {
                    emitNewline()
                    continue
                }
                if b == 0x20 || b == 0x09 {
                    if hasEmittedNonWhitespace && consecutiveNewlines == 0 {
                        pendingSpace = true
                    }
                    continue
                }
                if pendingSpace {
                    outputBytes.append(0x20)
                    pendingSpace = false
                }
                outputBytes.append(b)
                hasEmittedNonWhitespace = true
                consecutiveNewlines = 0
            }
        }

        @inline(__always)
        func emitLiteralASCII(_ ascii: StaticString) {
            ascii.withUTF8Buffer { buf in
                for b in buf {
                    outputBytes.append(b)
                }
            }
        }

        @inline(__always)
        func asciiLower(_ b: UInt8) -> UInt8 {
            (b >= 0x41 && b <= 0x5A) ? (b + 32) : b
        }

        @inline(__always)
        func isASCIIAlphaNum(_ b: UInt8) -> Bool {
            (b >= 0x61 && b <= 0x7A) || (b >= 0x41 && b <= 0x5A) || (b >= 0x30 && b <= 0x39)
        }

        @inline(__always)
        func matchCI(at pos: Int, lowerBytes: [UInt8]) -> Bool {
            guard pos + lowerBytes.count <= count else { return false }
            for k in 0..<lowerBytes.count {
                if asciiLower(bytes[pos + k]) != lowerBytes[k] {
                    return false
                }
            }
            return true
        }

        while i < count && outputBytes.count < limit {
            if let skipTag = skippingTag {
                if bytes[i] == 0x3C && i + 2 + skipTag.count <= count && bytes[i + 1] == 0x2F {
                    if matchCI(at: i + 2, lowerBytes: skipTag) {
                        var j = i + 2 + skipTag.count
                        while j < count && (bytes[j] == 0x20 || bytes[j] == 0x09 || bytes[j] == 0x0A || bytes[j] == 0x0D) {
                            j += 1
                        }
                        if j < count && bytes[j] == 0x3E {
                            skippingTag = nil
                            i = j + 1
                            if hasEmittedNonWhitespace && consecutiveNewlines == 0 {
                                pendingSpace = true
                            }
                            continue
                        }
                    }
                }
                i += 1
                continue
            }

            let b = bytes[i]
            if b == 0x3C { // '<'
                // HTML comment <!-- ... -->
                if i + 3 < count && bytes[i + 1] == 0x21 && bytes[i + 2] == 0x2D && bytes[i + 3] == 0x2D {
                    var j = i + 4
                    var closed = false
                    while j + 2 < count {
                        if bytes[j] == 0x2D && bytes[j + 1] == 0x2D && bytes[j + 2] == 0x3E {
                            i = j + 3
                            closed = true
                            break
                        }
                        j += 1
                    }
                    if !closed {
                        // Unclosed comment: stop scanning safely without catastrophic backtracking
                        break
                    }
                    if hasEmittedNonWhitespace && consecutiveNewlines == 0 {
                        pendingSpace = true
                    }
                    continue
                }

                // Locate closing '>' of tag
                var tagEnd = i + 1
                while tagEnd < count && bytes[tagEnd] != 0x3E {
                    tagEnd += 1
                }
                if tagEnd < count {
                    var nameStart = i + 1
                    let isClosing = nameStart < tagEnd && bytes[nameStart] == 0x2F
                    if isClosing { nameStart += 1 }
                    var nameEnd = nameStart
                    while nameEnd < tagEnd && isASCIIAlphaNum(bytes[nameEnd]) {
                        nameEnd += 1
                    }
                    if nameEnd > nameStart {
                        var tagNameBytes: [UInt8] = []
                        tagNameBytes.reserveCapacity(nameEnd - nameStart)
                        for k in nameStart..<nameEnd {
                            tagNameBytes.append(asciiLower(bytes[k]))
                        }
                        let tagName = String(decoding: tagNameBytes, as: UTF8.self)
                        if !isClosing && htmlSkippedContainers.contains(tagName) {
                            let isSelfClosing = tagEnd > i + 1 && bytes[tagEnd - 1] == 0x2F
                            if !isSelfClosing {
                                skippingTag = tagNameBytes
                            }
                        } else if !isClosing && tagName == "br" {
                            emitNewline()
                        } else if !isClosing && tagName == "li" {
                            emitNewline()
                            if hasEmittedNonWhitespace {
                                pendingSpace = false
                                emitLiteralASCII("- ")
                                consecutiveNewlines = 0
                            } else {
                                emitLiteralASCII("- ")
                                hasEmittedNonWhitespace = true
                                consecutiveNewlines = 0
                            }
                        } else if isClosing && htmlBlockEndTags.contains(tagName) {
                            emitNewline()
                        }
                    }
                    i = tagEnd + 1
                    continue
                }
            }

            if b == 0x26 { // '&'
                if let (decodedBytes, nextIndex) = decodeSingleHTMLEntity(in: bytes, startingAt: i) {
                    emitTextBytes(decodedBytes)
                    i = nextIndex
                    continue
                }
            }

            // Copy fast contiguous non-tag, non-entity, non-whitespace run
            if b == 0x0D {
                i += 1
            } else if b == 0x0A {
                emitNewline()
                i += 1
            } else if b == 0x20 || b == 0x09 {
                if hasEmittedNonWhitespace && consecutiveNewlines == 0 {
                    pendingSpace = true
                }
                i += 1
            } else {
                if pendingSpace {
                    outputBytes.append(0x20)
                    pendingSpace = false
                }
                outputBytes.append(b)
                hasEmittedNonWhitespace = true
                consecutiveNewlines = 0
                i += 1
            }
        }

        // Trim any trailing newlines
        while outputBytes.last == 0x0A {
            outputBytes.removeLast()
        }
        return String(decoding: outputBytes, as: UTF8.self)
    }

    private static func decodeSingleHTMLEntity(
        in bytes: [UInt8],
        startingAt start: Int
    ) -> (decoded: [UInt8], nextIndex: Int)? {
        let count = bytes.count
        let maxEnd = min(count, start + 12)
        var semi = start + 1
        while semi < maxEnd && bytes[semi] != 0x3B { // ';'
            let ch = bytes[semi]
            if ch == 0x26 || ch == 0x3C || ch == 0x20 || ch == 0x0A || ch == 0x0D {
                return nil
            }
            semi += 1
        }
        guard semi < maxEnd, bytes[semi] == 0x3B, semi > start + 1 else {
            return nil
        }

        let bodyStart = start + 1
        let bodyLen = semi - bodyStart
        if bytes[bodyStart] == 0x23 { // '#'
            guard bodyLen >= 2 else { return nil }
            let isHex = bytes[bodyStart + 1] == 0x78 || bytes[bodyStart + 1] == 0x58
            let digitsStart = isHex ? bodyStart + 2 : bodyStart + 1
            guard digitsStart < semi else { return nil }
            let token = String(decoding: bytes[digitsStart..<semi], as: UTF8.self)
            guard let scalarVal = UInt32(token, radix: isHex ? 16 : 10),
                  let scalar = Unicode.Scalar(scalarVal),
                  !CharacterSet.controlCharacters.contains(scalar) || scalar == "\n" || scalar == "\t" else {
                return nil
            }
            return (Array(String(scalar).utf8), semi + 1)
        }

        let name = String(decoding: bytes[bodyStart..<semi], as: UTF8.self)
        switch name {
        case "nbsp": return ([0x20], semi + 1)
        case "lt": return ([0x3C], semi + 1)
        case "gt": return ([0x3E], semi + 1)
        case "quot": return ([0x22], semi + 1)
        case "apos": return ([0x27], semi + 1)
        case "amp": return ([0x26], semi + 1)
        default: return nil
        }
    }

    // MARK: - Images Picked via Files

    private static func extractImage(
        data: Data,
        filename: String
    ) -> ZDRDeviceAttachmentExtractionResult {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetCount(source) > 0 else {
            return .emptyOrUnreadableDocument
        }
        return .image(data: data, suggestedFilename: filename)
    }

    // MARK: - Plain Text / Code / JSON / CSV / Markdown

    static func extractPlainText(
        from data: Data,
        originalByteCount: Int,
        wasInputTruncated: Bool,
        maxTextBytes: Int = maxAttachmentTextBytes
    ) -> ZDRDeviceAttachmentExtractionResult {
        guard !data.isEmpty else {
            return .emptyFile
        }
        guard let decoded = decodeTextBytes(data, wasInputTruncated: wasInputTruncated) else {
            return .unsupportedBinary
        }
        return boundedTextResult(
            decoded,
            originalByteCount: originalByteCount,
            wasInputTruncated: wasInputTruncated,
            maxTextBytes: maxTextBytes
        )
    }

    static func decodeTextBytes(_ data: Data, wasInputTruncated: Bool) -> String? {
        guard !data.isEmpty else { return nil }

        // 1. UTF-8 BOM
        if data.count >= 3,
           data[data.startIndex] == 0xEF,
           data[data.startIndex + 1] == 0xBB,
           data[data.startIndex + 2] == 0xBF {
            let body = Data(data.dropFirst(3))
            if body.contains(0) { return nil }
            return decodeBoundedUTF8(body, wasPossiblyTruncated: wasInputTruncated)
        }

        // 2. UTF-16 LE BOM (FF FE)
        if data.count >= 4,
           data[data.startIndex] == 0xFF,
           data[data.startIndex + 1] == 0xFE {
            let body = Data(data.dropFirst(2))
            if let text = decodeBoundedUTF16(body, encoding: .utf16LittleEndian, wasPossiblyTruncated: wasInputTruncated),
               looksLikeReadableUTF16(text) {
                return text
            }
            return nil
        }

        // 3. UTF-16 BE BOM (FE FF)
        if data.count >= 4,
           data[data.startIndex] == 0xFE,
           data[data.startIndex + 1] == 0xFF {
            let body = Data(data.dropFirst(2))
            if let text = decodeBoundedUTF16(body, encoding: .utf16BigEndian, wasPossiblyTruncated: wasInputTruncated),
               looksLikeReadableUTF16(text) {
                return text
            }
            return nil
        }

        // 4. BOM-less UTF-16 heuristic (alternating NUL bytes on ASCII-dominant UTF-16)
        if data.contains(0) {
            if let detectedEncoding = detectBOMlessUTF16Encoding(data),
               let text = decodeBoundedUTF16(data, encoding: detectedEncoding, wasPossiblyTruncated: wasInputTruncated),
               looksLikeReadableUTF16(text) {
                return text
            }
            return nil
        }

        // 5. Strict UTF-8
        if let utf8Text = decodeBoundedUTF8(data, wasPossiblyTruncated: wasInputTruncated) {
            guard !hasExcessiveControlBytes(data) else { return nil }
            return utf8Text
        }

        // 6. ISO-Latin-1 fallback when payload has no NUL bytes and clean control-byte ratio
        guard !hasExcessiveControlBytes(data) else { return nil }
        return String(data: data, encoding: .isoLatin1)
    }

    static func decodeBoundedUTF8(_ data: Data, wasPossiblyTruncated: Bool) -> String? {
        if let text = String(data: data, encoding: .utf8) {
            return text
        }
        guard wasPossiblyTruncated else { return nil }
        for trim in 1...min(3, data.count) {
            let sliced = data.dropLast(trim)
            if !sliced.isEmpty, let text = String(data: sliced, encoding: .utf8) {
                return text
            }
        }
        return nil
    }

    private static func decodeBoundedUTF16(
        _ data: Data,
        encoding: String.Encoding,
        wasPossiblyTruncated: Bool
    ) -> String? {
        let evenCount = data.count - (data.count % 2)
        guard evenCount >= 2 else { return nil }
        let aligned = Data(data.prefix(evenCount))
        if let text = String(data: aligned, encoding: encoding) {
            return text
        }
        guard wasPossiblyTruncated, evenCount >= 4 else { return nil }
        return String(data: Data(aligned.dropLast(2)), encoding: encoding)
    }

    private static func detectBOMlessUTF16Encoding(_ data: Data) -> String.Encoding? {
        let sampleLen = min(data.count, 512)
        let pairs = sampleLen / 2
        guard pairs >= 4 else { return nil }

        var evenZero = 0
        var oddZero = 0
        for idx in 0..<pairs {
            let base = data.startIndex + idx * 2
            if data[base] == 0 { evenZero += 1 }
            if data[base + 1] == 0 { oddZero += 1 }
        }
        if oddZero * 10 >= pairs * 6 && evenZero == 0 {
            return .utf16LittleEndian
        }
        if evenZero * 10 >= pairs * 6 && oddZero == 0 {
            return .utf16BigEndian
        }
        return nil
    }

    private static func looksLikeReadableUTF16(_ text: String) -> Bool {
        guard !text.isEmpty else { return false }
        var total = 0
        var suspicious = 0
        for scalar in text.unicodeScalars {
            total += 1
            let v = scalar.value
            if v == 0 || (v < 0x20 && v != 0x09 && v != 0x0A && v != 0x0D) {
                suspicious += 1
            } else if v == 0xFFFD || v == 0xFFFE || v == 0xFFFF || (0xFDD0...0xFDEF).contains(v) {
                suspicious += 1
            } else if (0xE000...0xF8FF).contains(v) || (0xFB50...0xFDFF).contains(v) {
                // Reject tiny binary strings whose bytes coincidentally match UTF-16 BOM + presentation forms.
                suspicious += 1
            }
        }
        if total <= 4 {
            return suspicious == 0
        }
        return suspicious * 20 <= total
    }

    private static func hasExcessiveControlBytes(_ data: Data) -> Bool {
        guard !data.isEmpty else { return false }
        var controlCount = 0
        for byte in data {
            if byte == 0x00 || (byte < 0x09) || (byte >= 0x0E && byte <= 0x1F) || byte == 0x7F {
                controlCount += 1
            }
        }
        if data.count <= 32 {
            return controlCount > 0
        }
        return controlCount * 100 > data.count
    }

    // MARK: - Truncation & Filename Utilities

    private static func boundedTextResult(
        _ text: String,
        originalByteCount: Int,
        wasInputTruncated: Bool,
        maxTextBytes: Int
    ) -> ZDRDeviceAttachmentExtractionResult {
        let utf8Count = text.utf8.count
        if utf8Count > maxTextBytes || wasInputTruncated {
            let trimmed = utf8Count > maxTextBytes ? truncateUTF8Cleanly(text, maxBytes: maxTextBytes) : text
            let notice = "\n\n[Truncated to first \(kilobytesLabel(for: maxTextBytes)) of original file]"
            return .text(
                content: trimmed + notice,
                wasTruncated: true,
                originalByteCount: originalByteCount,
                ocrPageCount: 0
            )
        }
        return .text(
            content: text,
            wasTruncated: false,
            originalByteCount: originalByteCount,
            ocrPageCount: 0
        )
    }

    static func truncateUTF8Cleanly(_ text: String, maxBytes: Int) -> String {
        guard maxBytes > 0 else { return "" }
        guard text.utf8.count > maxBytes else { return text }
        let utf8 = text.utf8
        var endIndex = utf8.index(utf8.startIndex, offsetBy: maxBytes)
        while endIndex > utf8.startIndex {
            if let stringIndex = endIndex.samePosition(in: text) {
                return String(text[..<stringIndex])
            }
            endIndex = utf8.index(before: endIndex)
        }
        return ""
    }

    private static func kilobytesLabel(for maxBytes: Int) -> String {
        "\(max(1, maxBytes / 1024)) KB"
    }

    private static func splitStemAndExtension(_ filename: String) -> (stem: String, ext: String) {
        if filename.hasPrefix("."), !filename.dropFirst().contains(".") {
            return (filename, "")
        }
        guard let dotIndex = filename.lastIndex(of: "."),
              dotIndex > filename.startIndex,
              dotIndex < filename.index(before: filename.endIndex) else {
            return (filename, "")
        }
        let stem = String(filename[..<dotIndex])
        let ext = String(filename[filename.index(after: dotIndex)...])
        return (stem, ext)
    }
}
