import Compression
import EventKit
import Foundation
import LocalAuthentication
import SwiftUI
import Testing
import UniformTypeIdentifiers
#if canImport(UIKit)
import UIKit
#endif
@testable import ZDRApp
import ZDRCrypto
import ZDRDesignSystem
import ZDRProtocol

// MARK: - Deterministic Test Doubles

private final class CountingBiometricGate: BiometricAuthenticating, @unchecked Sendable {
    private let lock = NSLock()
    private var _callCount = 0
    private var _outcome: Result<Bool, Error>

    init(outcome: Result<Bool, Error>) {
        self._outcome = outcome
    }

    var callCount: Int {
        lock.withLock { _callCount }
    }

    func setOutcome(_ outcome: Result<Bool, Error>) {
        lock.withLock { _outcome = outcome }
    }

    func confirmHighRiskApproval(reason: String) async throws -> Bool {
        let current = lock.withLock { () -> Result<Bool, Error> in
            _callCount += 1
            return _outcome
        }
        return try current.get()
    }
}

private enum Build17TestAuthError: LocalizedError {
    case userCancelled

    var errorDescription: String? {
        switch self {
        case .userCancelled:
            return "Authentication was cancelled."
        }
    }
}

private final class MockDeviceActionExecutor: ZDRDeviceActionPerforming, @unchecked Sendable {
    private let lock = NSLock()
    private var _executedProposals: [ZDRDeviceActionProposal] = []
    private var _nextResult: ZDRDeviceActionCardState
    private var _suspensionGate: CheckedContinuation<Void, Never>?
    private var _shouldSuspend: Bool
    private var _hasResumed = false

    init(
        nextResult: ZDRDeviceActionCardState = .completed("Added to Reminders"),
        shouldSuspend: Bool = false
    ) {
        self._nextResult = nextResult
        self._shouldSuspend = shouldSuspend
    }

    var executedProposals: [ZDRDeviceActionProposal] {
        lock.withLock { _executedProposals }
    }

    var isSuspended: Bool {
        lock.withLock { _suspensionGate != nil }
    }

    func setNextResult(_ result: ZDRDeviceActionCardState, shouldSuspend: Bool = false) {
        lock.withLock {
            _nextResult = result
            _shouldSuspend = shouldSuspend
            _hasResumed = false
        }
    }

    func resumeSuspendedExecution() {
        let gate = lock.withLock { () -> CheckedContinuation<Void, Never>? in
            _hasResumed = true
            let current = _suspensionGate
            _suspensionGate = nil
            return current
        }
        gate?.resume()
    }

    func execute(_ proposal: ZDRDeviceActionProposal) async -> ZDRDeviceActionCardState {
        let suspend = lock.withLock { () -> Bool in
            _executedProposals.append(proposal)
            return _shouldSuspend && !_hasResumed
        }
        if suspend {
            await withCheckedContinuation { continuation in
                let shouldResumeImmediately: Bool = lock.withLock {
                    if _hasResumed {
                        return true
                    }
                    _suspensionGate = continuation
                    return false
                }
                if shouldResumeImmediately {
                    continuation.resume()
                }
            }
        }
        return lock.withLock { _nextResult }
    }
}

private final class MockEventKitActionStore: ZDREventKitActionStore, @unchecked Sendable {
    private let lock = NSLock()
    var reminderAccessResult: Result<Bool, Error> = .success(true)
    var reminderStatus: EKAuthorizationStatus = .notDetermined
    var reminderSaveError: Error?
    private(set) var savedReminders: [ZDRReminderSaveRequest] = []

    var eventAccessResult: Result<Bool, Error> = .success(true)
    var eventStatus: EKAuthorizationStatus = .notDetermined
    var eventSaveError: Error?
    private(set) var savedEvents: [ZDRCalendarEventSaveRequest] = []

    func requestFullAccessToReminders() async throws -> Bool {
        try lock.withLock { reminderAccessResult }.get()
    }

    func reminderAuthorizationStatus() -> EKAuthorizationStatus {
        lock.withLock { reminderStatus }
    }

    func saveReminder(_ request: ZDRReminderSaveRequest) throws {
        try lock.withLock {
            if let reminderSaveError { throw reminderSaveError }
            savedReminders.append(request)
        }
    }

    func requestWriteOnlyAccessToEvents() async throws -> Bool {
        try lock.withLock { eventAccessResult }.get()
    }

    func eventAuthorizationStatus() -> EKAuthorizationStatus {
        lock.withLock { eventStatus }
    }

    func saveCalendarEvent(_ request: ZDRCalendarEventSaveRequest) throws {
        try lock.withLock {
            if let eventSaveError { throw eventSaveError }
            savedEvents.append(request)
        }
    }
}

// MARK: - Build 17 App Audit Fixes Suite

@Suite(.serialized)
struct Build17AppAuditFixesTests {
    #if canImport(UIKit)
    @MainActor
    private func renderInLiveWindow<V: View>(
        _ view: V,
        size: CGSize = CGSize(width: 393, height: 1200),
        colorScheme: ColorScheme = .dark,
        dynamicTypeSize: DynamicTypeSize = .large,
        runLoopSeconds: TimeInterval = 0.04
    ) {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        guard let scene = scenes.first else { return }
        let configured = view
            .preferredColorScheme(colorScheme)
            .environment(\.colorScheme, colorScheme)
            .environment(\.dynamicTypeSize, dynamicTypeSize)
            .environment(\.zdrHapticsEnabled, true)

        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: size)
        window.overrideUserInterfaceStyle = colorScheme == .dark ? .dark : .light

        let host = UIHostingController(rootView: configured)
        host.view.frame = window.bounds
        window.rootViewController = host
        window.isHidden = false
        window.makeKeyAndVisible()

        host.view.setNeedsLayout()
        host.view.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(runLoopSeconds))
        host.view.setNeedsLayout()
        host.view.layoutIfNeeded()

        window.isHidden = true
        window.rootViewController = nil
    }

    private func makeSamplePNGData(size: CGSize = CGSize(width: 48, height: 48)) -> Data {
        let renderer = UIGraphicsImageRenderer(size: size)
        let image = renderer.image { ctx in
            UIColor.systemTeal.setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
            UIColor.white.setFill()
            ctx.fill(CGRect(x: 8, y: 8, width: max(4, size.width - 16), height: max(4, size.height - 16)))
        }
        return image.pngData() ?? Data([0x89, 0x50, 0x4E, 0x47])
    }

    private func makeSelectableTextPDF(pages: [String]) -> Data {
        let pageRect = CGRect(x: 0, y: 0, width: 612, height: 792)
        let renderer = UIGraphicsPDFRenderer(bounds: pageRect)
        return renderer.pdfData { context in
            let attrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 16),
                .foregroundColor: UIColor.black
            ]
            for text in pages {
                context.beginPage()
                (text as NSString).draw(
                    in: CGRect(x: 48, y: 48, width: 516, height: 696),
                    withAttributes: attrs
                )
            }
        }
    }

    private func makeScannedImageOnlyPDF(textLines: [String]) -> Data {
        let pageSize = CGSize(width: 612, height: 792)
        let imageRenderer = UIGraphicsImageRenderer(size: pageSize)
        let rasterizedPage = imageRenderer.image { ctx in
            UIColor.white.setFill()
            ctx.fill(CGRect(origin: .zero, size: pageSize))
            let attrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.boldSystemFont(ofSize: 42),
                .foregroundColor: UIColor.black
            ]
            var y: CGFloat = 120
            for line in textLines {
                (line as NSString).draw(
                    in: CGRect(x: 56, y: y, width: 500, height: 72),
                    withAttributes: attrs
                )
                y += 88
            }
        }

        let pdfRenderer = UIGraphicsPDFRenderer(bounds: CGRect(origin: .zero, size: pageSize))
        return pdfRenderer.pdfData { context in
            context.beginPage()
            rasterizedPage.draw(in: CGRect(origin: .zero, size: pageSize))
        }
    }

    private func makeBlankImageOnlyPDF() -> Data {
        let pageSize = CGSize(width: 200, height: 200)
        let blankImg = UIGraphicsImageRenderer(size: pageSize).image { ctx in
            UIColor.white.setFill()
            ctx.fill(CGRect(origin: .zero, size: pageSize))
        }
        return UIGraphicsPDFRenderer(bounds: CGRect(origin: .zero, size: pageSize)).pdfData { ctx in
            ctx.beginPage()
            blankImg.draw(in: CGRect(origin: .zero, size: pageSize))
        }
    }
    #endif

    @MainActor
    private func makeCoordinator(scene: ZDRQAScene? = nil) -> HarnessCoordinator {
        let suite = "zdr.test.build17.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite) ?? .standard
        let coord = HarnessCoordinator(
            keychain: InMemoryKeychainStorage(),
            userDefaults: defaults,
            allowLoopbackForTesting: true
        )
        if let scene {
            coord.applyQAScene(scene)
        }
        return coord
    }

    // MARK: - Minimal Pure-Swift ZIP Builder for DOCX Tests

    private func appendUInt16LE(_ value: UInt16, to data: inout Data) {
        data.append(UInt8(value & 0xFF))
        data.append(UInt8((value >> 8) & 0xFF))
    }

    private func appendUInt32LE(_ value: UInt32, to data: inout Data) {
        data.append(UInt8(value & 0xFF))
        data.append(UInt8((value >> 8) & 0xFF))
        data.append(UInt8((value >> 16) & 0xFF))
        data.append(UInt8((value >> 24) & 0xFF))
    }

    private func rawDeflateCompress(_ input: Data) -> Data? {
        let dstCapacity = max(input.count + 512, 1024)
        let dstBuffer = UnsafeMutablePointer<UInt8>.allocate(capacity: dstCapacity)
        defer { dstBuffer.deallocate() }

        let written = input.withUnsafeBytes { rawBuf -> Int in
            guard let srcPtr = rawBuf.bindMemory(to: UInt8.self).baseAddress else { return 0 }
            return compression_encode_buffer(
                dstBuffer,
                dstCapacity,
                srcPtr,
                input.count,
                nil,
                COMPRESSION_ZLIB
            )
        }
        guard written > 0 else { return nil }
        return Data(bytes: dstBuffer, count: written)
    }

    private func makeMinimalZIP(
        entries: [(path: String, payload: Data, compress: Bool)],
        includeCentralDirectory: Bool = true
    ) -> Data {
        var archive = Data()
        struct CDRecord {
            let pathBytes: Data
            let method: UInt16
            let compSize: UInt32
            let uncompSize: UInt32
            let localOffset: UInt32
        }
        var records: [CDRecord] = []

        for entry in entries {
            let pathBytes = Data(entry.path.utf8)
            let method: UInt16
            let body: Data
            if entry.compress, let deflated = rawDeflateCompress(entry.payload) {
                method = 8
                body = deflated
            } else {
                method = 0
                body = entry.payload
            }

            let localOffset = UInt32(archive.count)
            // Local file header (30 bytes + filename + payload)
            appendUInt32LE(0x0403_4B50, to: &archive)
            appendUInt16LE(20, to: &archive) // version
            appendUInt16LE(0, to: &archive) // flags
            appendUInt16LE(method, to: &archive)
            appendUInt16LE(0, to: &archive) // mod time
            appendUInt16LE(0, to: &archive) // mod date
            appendUInt32LE(0, to: &archive) // crc32 (unused by extractor)
            appendUInt32LE(UInt32(body.count), to: &archive)
            appendUInt32LE(UInt32(entry.payload.count), to: &archive)
            appendUInt16LE(UInt16(pathBytes.count), to: &archive)
            appendUInt16LE(0, to: &archive) // extra length
            archive.append(pathBytes)
            archive.append(body)

            records.append(
                CDRecord(
                    pathBytes: pathBytes,
                    method: method,
                    compSize: UInt32(body.count),
                    uncompSize: UInt32(entry.payload.count),
                    localOffset: localOffset
                )
            )
        }

        guard includeCentralDirectory else {
            return archive
        }

        let cdOffset = UInt32(archive.count)
        for rec in records {
            appendUInt32LE(0x0201_4B50, to: &archive)
            appendUInt16LE(20, to: &archive) // version made by
            appendUInt16LE(20, to: &archive) // version needed
            appendUInt16LE(0, to: &archive) // flags
            appendUInt16LE(rec.method, to: &archive)
            appendUInt16LE(0, to: &archive) // mod time
            appendUInt16LE(0, to: &archive) // mod date
            appendUInt32LE(0, to: &archive) // crc32
            appendUInt32LE(rec.compSize, to: &archive)
            appendUInt32LE(rec.uncompSize, to: &archive)
            appendUInt16LE(UInt16(rec.pathBytes.count), to: &archive)
            appendUInt16LE(0, to: &archive) // extra
            appendUInt16LE(0, to: &archive) // comment
            appendUInt16LE(0, to: &archive) // disk
            appendUInt16LE(0, to: &archive) // internal attrs
            appendUInt32LE(0, to: &archive) // external attrs
            appendUInt32LE(rec.localOffset, to: &archive)
            archive.append(rec.pathBytes)
        }
        let cdSize = UInt32(archive.count) - cdOffset

        // End of Central Directory (22 bytes)
        appendUInt32LE(0x0605_4B50, to: &archive)
        appendUInt16LE(0, to: &archive) // disk
        appendUInt16LE(0, to: &archive) // start disk
        appendUInt16LE(UInt16(records.count), to: &archive)
        appendUInt16LE(UInt16(records.count), to: &archive)
        appendUInt32LE(cdSize, to: &archive)
        appendUInt32LE(cdOffset, to: &archive)
        appendUInt16LE(0, to: &archive) // comment len

        return archive
    }

    // MARK: - 1. Attachment Extractor (PDF + Vision OCR, DOCX, RTF, HTML, UTF-16, Empty, Truncation, Images)

    @Test @MainActor func deviceAttachmentExtractorPDFAndVisionOCR() throws {
        #if canImport(UIKit)
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("zdr-b17-pdf-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        // 1. Multi-page selectable PDF extraction
        let pdfData = makeSelectableTextPDF(pages: [
            "Zero Data Retention Architecture Overview",
            "Second Page Verification Notes"
        ])
        let pdfURL = tmpDir.appendingPathComponent("architecture.pdf")
        try pdfData.write(to: pdfURL)

        let extracted = ZDRDeviceAttachmentExtractor.extract(from: pdfURL)
        if case let .text(content, wasTruncated, originalByteCount, ocrPageCount) = extracted {
            #expect(content.contains("[Page 1]"))
            #expect(content.contains("Zero Data Retention Architecture Overview"))
            #expect(content.contains("[Page 2]"))
            #expect(content.contains("Second Page Verification Notes"))
            #expect(wasTruncated == false)
            #expect(originalByteCount == pdfData.count)
            #expect(ocrPageCount == 0)
        } else {
            Issue.record("Expected selectable PDF text extraction, got \(extracted)")
        }

        // 2. Multi-page PDF tight byte budget triggers clean truncation notice
        let truncatedPDF = ZDRDeviceAttachmentExtractor.extract(from: pdfURL, maxTextBytes: 56)
        if case let .text(content, wasTruncated, _, ocrPageCount) = truncatedPDF {
            #expect(wasTruncated == true)
            #expect(ocrPageCount == 0)
            #expect(content.contains("[Truncated to"))
            #expect(content.contains("of 2 pages]"))
        } else {
            Issue.record("Expected truncated PDF result, got \(truncatedPDF)")
        }

        // 3. Scanned image-only PDF exercises Vision OCR fallback cleanly
        let scannedData = makeScannedImageOnlyPDF(textLines: ["INVOICE 2026", "TOTAL 4200"])
        let scannedURL = tmpDir.appendingPathComponent("scanned-invoice.pdf")
        try scannedData.write(to: scannedURL)

        let scannedResult = ZDRDeviceAttachmentExtractor.extract(from: scannedURL)
        switch scannedResult {
        case let .text(content, _, originalByteCount, ocrPageCount):
            #expect(ocrPageCount == 1)
            #expect(originalByteCount == scannedData.count)
            #expect(content.contains("[Page 1 (OCR)]"))
        case .emptyOrUnreadableDocument:
            // Acceptable fallback if headless simulator Vision runtime returns no candidates
            break
        default:
            Issue.record("Unexpected scanned PDF extraction result: \(scannedResult)")
        }

        // Also test tight truncation on OCR PDF
        let scannedTrunc = ZDRDeviceAttachmentExtractor.extractPDF(data: scannedData, maxTextBytes: 40)
        switch scannedTrunc {
        case let .text(content, wasTruncated, _, ocrPageCount):
            #expect(ocrPageCount >= 1)
            #expect(wasTruncated == true || content.contains("[Page 1 (OCR)]"))
        case .emptyOrUnreadableDocument:
            break
        default:
            Issue.record("Unexpected tight OCR result: \(scannedTrunc)")
        }

        // 4. Blank image-only PDF returns .emptyOrUnreadableDocument
        let blankPDF = makeBlankImageOnlyPDF()
        #expect(ZDRDeviceAttachmentExtractor.extractPDF(data: blankPDF) == .emptyOrUnreadableDocument)

        // 5. Corrupt PDF header returns .emptyOrUnreadableDocument
        let corruptPDFURL = tmpDir.appendingPathComponent("broken.pdf")
        try Data("%PDF-1.7\nnot-a-valid-pdf".utf8).write(to: corruptPDFURL)
        #expect(ZDRDeviceAttachmentExtractor.extract(from: corruptPDFURL) == .emptyOrUnreadableDocument)
        #endif
    }

    @Test func deviceAttachmentExtractorDOCXRTFHTMLUTF16ImagesAndEdgeCases() throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("zdr-b17-files-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let docxXML = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
          <w:body>
            <w:p><w:r><w:t>Quarterly Security Audit</w:t></w:r></w:p>
            <w:p><w:r><w:t>Finding</w:t><w:tab/><w:t>Resolved</w:t><w:br/><w:t>Zero leaks</w:t></w:r></w:p>
            <w:tbl><w:tr><w:tc><w:p><w:r><w:t>Cell A</w:t></w:r></w:p></w:tc><w:tc><w:p><w:r><w:t>Cell B</w:t></w:r></w:p></w:tc></w:tr></w:tbl>
          </w:body>
        </w:document>
        """
        let xmlPayload = Data(docxXML.utf8)

        // 1. Stored DOCX with Central Directory
        let storedDOCX = makeMinimalZIP(entries: [
            ("[Content_Types].xml", Data("<Types/>".utf8), false),
            ("word/document.xml", xmlPayload, false)
        ])
        let storedDOCXURL = tmpDir.appendingPathComponent("audit-stored.docx")
        try storedDOCX.write(to: storedDOCXURL)
        if case let .text(content, wasTruncated, _, ocrPages) = ZDRDeviceAttachmentExtractor.extract(from: storedDOCXURL) {
            #expect(content.contains("Quarterly Security Audit"))
            #expect(content.contains("Finding\tResolved\nZero leaks"))
            #expect(content.contains("Cell A"))
            #expect(content.contains("Cell B"))
            #expect(wasTruncated == false)
            #expect(ocrPages == 0)
        } else {
            Issue.record("Expected stored DOCX text extraction")
        }

        // 2. Deflated DOCX with Central Directory
        let deflatedDOCX = makeMinimalZIP(entries: [
            ("word/document.xml", xmlPayload, true)
        ])
        let deflatedDOCXURL = tmpDir.appendingPathComponent("audit-deflated.docx")
        try deflatedDOCX.write(to: deflatedDOCXURL)
        if case let .text(content, _, _, _) = ZDRDeviceAttachmentExtractor.extract(from: deflatedDOCXURL) {
            #expect(content.contains("Quarterly Security Audit"))
            #expect(content.contains("Zero leaks"))
        } else {
            Issue.record("Expected deflated DOCX text extraction")
        }

        // 3. Local-header-only DOCX fallback (missing EOCD) + ./ prefix normalization
        let localOnlyDOCX = makeMinimalZIP(
            entries: [("./word/document.xml", xmlPayload, false)],
            includeCentralDirectory: false
        )
        if case let .text(content, _, _, _) = ZDRDeviceAttachmentExtractor.extractDOCX(data: localOnlyDOCX) {
            #expect(content.contains("Quarterly Security Audit"))
        } else {
            Issue.record("Expected local-header fallback DOCX extraction")
        }

        // 4. Corrupt / empty DOCX & zip decompression guard
        let emptyXMLDOCX = makeMinimalZIP(entries: [("word/document.xml", Data("<w:document/>".utf8), false)])
        #expect(ZDRDeviceAttachmentExtractor.extractDOCX(data: emptyXMLDOCX) == .emptyOrUnreadableDocument)
        #expect(ZDRDeviceAttachmentExtractor.extractDOCX(data: Data("not-a-zip".utf8)) == .emptyOrUnreadableDocument)
        #expect(
            ZDRDeviceAttachmentExtractor.extractZIPMember(
                named: "word/document.xml",
                from: storedDOCX,
                maxDecompressedBytes: 16
            ) == nil
        )
        // Corrupt raw-deflate payload & deflate bomb exceeding maxDecompressedBytes
        var corruptDeflateZIP = Data()
        let memberName = Data("word/document.xml".utf8)
        let garbageDeflate = Data([0xFF, 0xFF, 0x00, 0x11, 0x22, 0x33])
        appendUInt32LE(0x0403_4B50, to: &corruptDeflateZIP)
        appendUInt16LE(20, to: &corruptDeflateZIP)
        appendUInt16LE(0, to: &corruptDeflateZIP)
        appendUInt16LE(8, to: &corruptDeflateZIP) // deflate
        appendUInt16LE(0, to: &corruptDeflateZIP)
        appendUInt16LE(0, to: &corruptDeflateZIP)
        appendUInt32LE(0, to: &corruptDeflateZIP)
        appendUInt32LE(UInt32(garbageDeflate.count), to: &corruptDeflateZIP)
        appendUInt32LE(1024, to: &corruptDeflateZIP)
        appendUInt16LE(UInt16(memberName.count), to: &corruptDeflateZIP)
        appendUInt16LE(0, to: &corruptDeflateZIP)
        corruptDeflateZIP.append(memberName)
        corruptDeflateZIP.append(garbageDeflate)
        #expect(ZDRDeviceAttachmentExtractor.extractDOCX(data: corruptDeflateZIP) == .emptyOrUnreadableDocument)

        // Unknown ZIP compression method (method 99) rejected cleanly
        var unknownMethodZIP = corruptDeflateZIP
        unknownMethodZIP[8] = 99
        #expect(ZDRDeviceAttachmentExtractor.extractDOCX(data: unknownMethodZIP) == .emptyOrUnreadableDocument)

        // Huge DOCX triggers character-budget truncation cleanly
        let hugeParagraph = String(repeating: "Audit paragraph text. ", count: 8_000)
        let hugeXML = "<w:document><w:body><w:p><w:r><w:t>\(hugeParagraph)</w:t></w:r></w:p></w:body></w:document>"
        let hugeDOCX = makeMinimalZIP(entries: [("word/document.xml", Data(hugeXML.utf8), true)])
        if case let .text(content, wasTruncated, _, _) = ZDRDeviceAttachmentExtractor.extractDOCX(data: hugeDOCX, maxTextBytes: 1024) {
            #expect(wasTruncated == true)
            #expect(content.contains("[Truncated to first"))
        } else {
            Issue.record("Expected truncated huge DOCX result")
        }

        // GIF, WebP, and HEIC magic-byte sniffing routes through .image branch
        let gifMagicURL = tmpDir.appendingPathComponent("magic_gif")
        try Data([0x47, 0x49, 0x46, 0x38, 0x39, 0x61, 0x00, 0x00]).write(to: gifMagicURL)
        #expect(ZDRDeviceAttachmentExtractor.extract(from: gifMagicURL) == .emptyOrUnreadableDocument)

        let webpMagicURL = tmpDir.appendingPathComponent("magic_webp")
        try Data([0x52, 0x49, 0x46, 0x46, 0x00, 0x00, 0x00, 0x00, 0x57, 0x45, 0x42, 0x50]).write(to: webpMagicURL)
        #expect(ZDRDeviceAttachmentExtractor.extract(from: webpMagicURL) == .emptyOrUnreadableDocument)

        let heicMagicURL = tmpDir.appendingPathComponent("magic_heic")
        try Data([0x00, 0x00, 0x00, 0x18, 0x66, 0x74, 0x79, 0x70, 0x68, 0x65, 0x69, 0x63]).write(to: heicMagicURL)
        #expect(ZDRDeviceAttachmentExtractor.extract(from: heicMagicURL) == .emptyOrUnreadableDocument)

        // Suspicious UTF-16 BOM binary payloads rejected cleanly
        let badUTF16LE = Data([0xFF, 0xFE, 0x00, 0x00, 0x01, 0x00, 0xFD, 0xFF])
        #expect(ZDRDeviceAttachmentExtractor.decodeTextBytes(badUTF16LE, wasInputTruncated: false) == nil)
        let badUTF16BE = Data([0xFE, 0xFF, 0x00, 0x00, 0x00, 0x01, 0xFF, 0xFD])
        #expect(ZDRDeviceAttachmentExtractor.decodeTextBytes(badUTF16BE, wasInputTruncated: false) == nil)
        let oddNulBinary = Data([0x41, 0x00, 0x00, 0x42, 0x00, 0x00, 0x43, 0x00])
        #expect(ZDRDeviceAttachmentExtractor.decodeTextBytes(oddNulBinary, wasInputTruncated: false) == nil)
        #expect(ZDRDeviceAttachmentExtractor.extractPlainText(from: Data(), originalByteCount: 0, wasInputTruncated: false) == .emptyFile)

        // 5. RTF extraction (valid + unreadable)
        let rtfURL = tmpDir.appendingPathComponent("notes.rtf")
        let rtfData = Data("{\\rtf1\\ansi\\deff0 Hello {\\b ZDR} Rich Text}".utf8)
        try rtfData.write(to: rtfURL)
        if case let .text(content, wasTruncated, _, _) = ZDRDeviceAttachmentExtractor.extract(from: rtfURL) {
            #expect(content.contains("Hello ZDR Rich Text"))
            #expect(wasTruncated == false)
        } else {
            Issue.record("Expected RTF text extraction")
        }
        #expect(ZDRDeviceAttachmentExtractor.extractRTF(data: Data("   ".utf8)) == .emptyOrUnreadableDocument)

        // 6. HTML extraction strips head/script/style/comments and decodes named + numeric entities
        let htmlURL = tmpDir.appendingPathComponent("report.html")
        let html = """
        <!doctype html>
        <html>
          <head><title>Hidden Title</title><style>.hidden { display:none; }</style></head>
          <body>
            <!-- secret comment -->
            <script>console.log("skip me")</script>
            <noscript>skip noscript</noscript>
            <h1>Security Report</h1>
            <p>Alpha &amp; Beta &lt;ok&gt; &quot;quoted&quot; &#39;single&#39; &apos;apos&apos; &#65; &#x42;&nbsp;end</p>
            <ul><li>First item</li><li>Second<br/>line</li></ul>
          </body>
        </html>
        """
        try Data(html.utf8).write(to: htmlURL)
        if case let .text(content, wasTruncated, _, _) = ZDRDeviceAttachmentExtractor.extract(from: htmlURL) {
            #expect(content.contains("Security Report"))
            #expect(content.contains("Alpha & Beta <ok> \"quoted\" 'single' 'apos' A B end"))
            #expect(content.contains("- First item"))
            #expect(content.contains("- Second\nline"))
            #expect(!content.contains("Hidden Title"))
            #expect(!content.contains("skip me"))
            #expect(!content.contains("secret comment"))
            #expect(wasTruncated == false)
        } else {
            Issue.record("Expected HTML text extraction")
        }
        #expect(
            ZDRDeviceAttachmentExtractor.extractHTML(data: Data("<script>only script</script>".utf8))
                == .emptyOrUnreadableDocument
        )

        // 7. Text encodings: UTF-8 BOM, UTF-16 LE BOM, UTF-16 BE BOM, BOM-less UTF-16 LE/BE, ISO-Latin-1
        let utf8BOMURL = tmpDir.appendingPathComponent("utf8-bom.txt")
        var utf8BOMData = Data([0xEF, 0xBB, 0xBF])
        utf8BOMData.append(Data("UTF8 with BOM".utf8))
        try utf8BOMData.write(to: utf8BOMURL)
        if case let .text(content, _, _, _) = ZDRDeviceAttachmentExtractor.extract(from: utf8BOMURL) {
            #expect(content == "UTF8 with BOM")
        } else {
            Issue.record("Expected UTF-8 BOM extraction")
        }

        let utf16LEURL = tmpDir.appendingPathComponent("utf16-le.txt")
        var utf16LEData = Data([0xFF, 0xFE])
        utf16LEData.append(try #require("Hello UTF-16 LE".data(using: .utf16LittleEndian)))
        try utf16LEData.write(to: utf16LEURL)
        if case let .text(content, _, _, _) = ZDRDeviceAttachmentExtractor.extract(from: utf16LEURL) {
            #expect(content == "Hello UTF-16 LE")
        } else {
            Issue.record("Expected UTF-16 LE extraction")
        }

        let utf16BEURL = tmpDir.appendingPathComponent("utf16-be.txt")
        var utf16BEData = Data([0xFE, 0xFF])
        utf16BEData.append(try #require("Hello UTF-16 BE".data(using: .utf16BigEndian)))
        try utf16BEData.write(to: utf16BEURL)
        if case let .text(content, _, _, _) = ZDRDeviceAttachmentExtractor.extract(from: utf16BEURL) {
            #expect(content == "Hello UTF-16 BE")
        } else {
            Issue.record("Expected UTF-16 BE extraction")
        }

        let bomlessLE = try #require("BOMless UTF-16 Little Endian text".data(using: .utf16LittleEndian))
        #expect(ZDRDeviceAttachmentExtractor.decodeTextBytes(bomlessLE, wasInputTruncated: false) == "BOMless UTF-16 Little Endian text")

        let bomlessBE = try #require("BOMless UTF-16 Big Endian text".data(using: .utf16BigEndian))
        #expect(ZDRDeviceAttachmentExtractor.decodeTextBytes(bomlessBE, wasInputTruncated: false) == "BOMless UTF-16 Big Endian text")

        // ISO-Latin-1 fallback (café = 63 61 66 E9)
        let latin1Data = Data([0x63, 0x61, 0x66, 0xE9])
        #expect(ZDRDeviceAttachmentExtractor.decodeTextBytes(latin1Data, wasInputTruncated: false) == "café")

        // Excessive control bytes rejected as unsupported binary
        let binaryData = Data([0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07, 0x08])
        let binURL = tmpDir.appendingPathComponent("opaque.dat")
        try binaryData.write(to: binURL)
        #expect(ZDRDeviceAttachmentExtractor.extract(from: binURL) == .unsupportedBinary)

        // 8. 0-byte file, directory, missing file, invalid maxTextBytes
        let emptyURL = tmpDir.appendingPathComponent("empty.txt")
        try Data().write(to: emptyURL)
        #expect(ZDRDeviceAttachmentExtractor.extract(from: emptyURL) == .emptyFile)
        #expect(ZDRDeviceAttachmentExtractor.extract(from: tmpDir) == .notRegularFile)
        #expect(
            ZDRDeviceAttachmentExtractor.extract(from: tmpDir.appendingPathComponent("does-not-exist.txt"))
                == .emptyOrUnreadableDocument
        )
        #expect(ZDRDeviceAttachmentExtractor.extract(from: utf8BOMURL, maxTextBytes: 0) == .emptyOrUnreadableDocument)

        // 9. >48 KB text file produces clean truncation notice
        let largeURL = tmpDir.appendingPathComponent("large-log.txt")
        let largeBody = String(repeating: "Line of audit output for ZDR build 17.\n", count: 1_800)
        try Data(largeBody.utf8).write(to: largeURL)
        if case let .text(content, wasTruncated, originalByteCount, ocrPages) = ZDRDeviceAttachmentExtractor.extract(from: largeURL) {
            #expect(wasTruncated == true)
            #expect(originalByteCount > 48 * 1024)
            #expect(ocrPages == 0)
            #expect(content.contains("[Truncated to first 48 KB of original file]"))
        } else {
            Issue.record("Expected truncated text extraction for >48 KB file")
        }

        // UTF-8 multi-byte boundary truncation stays valid UTF-8
        let multiByte = String(repeating: "é", count: 20)
        let cut = ZDRDeviceAttachmentExtractor.truncateUTF8Cleanly(multiByte, maxBytes: 5)
        #expect(cut == "éé")
        #expect(ZDRDeviceAttachmentExtractor.truncateUTF8Cleanly(multiByte, maxBytes: 0).isEmpty)

        // 10. Real PNG image file extracts as .image; corrupt .png returns .emptyOrUnreadableDocument
        #if canImport(UIKit)
        let pngURL = tmpDir.appendingPathComponent("diagram.png")
        let pngBytes = makeSamplePNGData()
        try pngBytes.write(to: pngURL)
        if case let .image(data, suggestedFilename) = ZDRDeviceAttachmentExtractor.extract(from: pngURL) {
            #expect(data == pngBytes)
            #expect(suggestedFilename == "diagram.png")
        } else {
            Issue.record("Expected .image result for PNG file")
        }

        // Magic-byte sniffing for extensionless PNG file
        let extensionlessPNG = tmpDir.appendingPathComponent("diagram_magic")
        try pngBytes.write(to: extensionlessPNG)
        if case .image = ZDRDeviceAttachmentExtractor.extract(from: extensionlessPNG) {
            // expected
        } else {
            Issue.record("Expected magic-byte sniffing to classify extensionless PNG as .image")
        }

        let badPNGURL = tmpDir.appendingPathComponent("corrupt.png")
        try Data("not-a-png".utf8).write(to: badPNGURL)
        #expect(ZDRDeviceAttachmentExtractor.extract(from: badPNGURL) == .emptyOrUnreadableDocument)
        #endif

        // 11. Filename disambiguation & failure message mapping
        #expect(
            ZDRDeviceAttachmentExtractor.disambiguatedFilename("README.md", existingNames: []) == "README.md"
        )
        #expect(
            ZDRDeviceAttachmentExtractor.disambiguatedFilename("README.md", existingNames: ["README.md"]) == "README (2).md"
        )
        #expect(
            ZDRDeviceAttachmentExtractor.disambiguatedFilename(
                "README.md",
                existingNames: ["README.md", "README (2).md"]
            ) == "README (3).md"
        )
        #expect(
            ZDRDeviceAttachmentExtractor.disambiguatedFilename(".env", existingNames: [".env"]) == ".env (2)"
        )
        #expect(
            ZDRDeviceAttachmentExtractor.disambiguatedFilename("Makefile", existingNames: ["Makefile"]) == "Makefile (2)"
        )
        #expect(
            ZDRDeviceAttachmentExtractor.disambiguatedFilename("   ", existingNames: []) == "attachment.txt"
        )
        #expect(
            ZDRDeviceAttachmentExtractor.uniquePhotoFilename(preferredName: "diagram.png", existingNames: []) == "diagram.jpg"
        )
        #expect(
            ZDRDeviceAttachmentExtractor.uniquePhotoFilename(
                preferredName: "diagram.png",
                existingNames: ["diagram.jpg"]
            ) == "diagram (2).jpg"
        )
        let randomPhotoName = ZDRDeviceAttachmentExtractor.uniquePhotoFilename(existingNames: [])
        #expect(randomPhotoName.hasPrefix("photo-"))
        #expect(randomPhotoName.hasSuffix(".jpg"))

        #expect(ZDRDeviceAttachmentExtractor.failureMessage(for: .text(content: "ok", wasTruncated: false, originalByteCount: 2, ocrPageCount: 0)) == nil)
        #expect(ZDRDeviceAttachmentExtractor.failureMessage(for: .image(data: Data([1]), suggestedFilename: "a.png")) == nil)
        #expect(ZDRDeviceAttachmentExtractor.failureMessage(for: .notRegularFile)?.contains("Folders") == true)
        #expect(ZDRDeviceAttachmentExtractor.failureMessage(for: .emptyFile)?.contains("empty") == true)
        #expect(ZDRDeviceAttachmentExtractor.failureMessage(for: .fileTooLarge(maxBytes: 15 * 1024 * 1024))?.contains("15 MB") == true)
        #expect(ZDRDeviceAttachmentExtractor.failureMessage(for: .emptyOrUnreadableDocument)?.contains("Could not read") == true)
        #expect(ZDRDeviceAttachmentExtractor.failureMessage(for: .unsupportedBinary)?.contains("not supported") == true)
    }

    @Test @MainActor func attachmentImportDisambiguationRoutingAndLimitBanners() async throws {
        #if canImport(UIKit)
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("zdr-b17-import-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        #expect(RootAgentView.supportedAttachmentContentTypes.contains(.pdf))
        #expect(RootAgentView.supportedAttachmentContentTypes.contains(.rtf))
        #expect(RootAgentView.supportedAttachmentContentTypes.contains(.html))
        #expect(RootAgentView.supportedAttachmentContentTypes.contains(.image))

        // 1. PNG via Files routes into coordinator.addPhoto; duplicate basename README.md disambiguates to README (2).md
        let coord = makeCoordinator(scene: .canvasEmpty)
        let canvasState = RootCanvasUIState()

        let dirA = tmpDir.appendingPathComponent("dirA", isDirectory: true)
        let dirB = tmpDir.appendingPathComponent("dirB", isDirectory: true)
        try FileManager.default.createDirectory(at: dirA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dirB, withIntermediateDirectories: true)

        let readme1 = dirA.appendingPathComponent("README.md")
        let readme2 = dirB.appendingPathComponent("README.md")
        let pngURL = tmpDir.appendingPathComponent("whiteboard.png")
        let bigURL = tmpDir.appendingPathComponent("oversized-log.txt")
        try Data("# First".utf8).write(to: readme1)
        try Data("# Second".utf8).write(to: readme2)
        try makeSamplePNGData().write(to: pngURL)
        try Data(String(repeating: "Log line 1234567890.\n", count: 3_000).utf8).write(to: bigURL)

        await RootAgentView.importAttachedFilesAsync(
            from: [readme1, readme2, pngURL, bigURL],
            into: coord,
            canvasState: canvasState
        )

        #expect(coord.pendingAttachments == ["README.md", "README (2).md", "oversized-log.txt"])
        #expect(coord.pendingAttachmentContents["README.md"] == "# First")
        #expect(coord.pendingAttachmentContents["README (2).md"] == "# Second")
        #expect(coord.pendingPhotos.count == 1)
        #expect(coord.pendingPhotos.first?.filename == "whiteboard.jpg")
        #expect(canvasState.attachmentNotice?.contains("trimmed to 48 KB") == true)

        // 2. 8-file limit banner via importAttachedFilesAsync
        var extraFiles: [URL] = []
        for idx in 1...7 {
            let file = tmpDir.appendingPathComponent("extra-\(idx).txt")
            try Data("file \(idx)".utf8).write(to: file)
            extraFiles.append(file)
        }
        await RootAgentView.importAttachedFilesAsync(from: extraFiles, into: coord, canvasState: canvasState)
        #expect(coord.pendingAttachments.count == 8)
        #expect(coord.bannerError?.message == "You can attach up to 8 files per message.")

        // 3. 4-photo limit banner via importAttachedFilesAsync & addPickedPhotos & addPickedPhotosOffMainActor
        var extraPNGs: [URL] = []
        for idx in 1...5 {
            let imgFile = tmpDir.appendingPathComponent("shot-\(idx).png")
            try makeSamplePNGData().write(to: imgFile)
            extraPNGs.append(imgFile)
        }
        coord.bannerError = nil
        await RootAgentView.importAttachedFilesAsync(from: extraPNGs, into: coord, canvasState: canvasState)
        #expect(coord.pendingPhotos.count == 4)
        #expect(coord.bannerError?.message == "You can attach up to 4 photos per message.")

        let photoCoord = makeCoordinator(scene: .canvasEmpty)
        let fiveRaw = (0..<5).map { _ in makeSamplePNGData() }
        RootAgentView.addPickedPhotos(rawDataItems: fiveRaw, into: photoCoord)
        #expect(photoCoord.pendingPhotos.count == 4)
        #expect(photoCoord.bannerError?.message == "You can attach up to 4 photos per message.")

        let photoCoordAsync = makeCoordinator(scene: .canvasEmpty)
        await RootAgentView.addPickedPhotosOffMainActor(
            fiveRaw,
            originSessionID: photoCoordAsync.activeSessionID,
            into: photoCoordAsync
        )
        #expect(photoCoordAsync.pendingPhotos.count == 4)
        #expect(photoCoordAsync.bannerError?.message == "You can attach up to 4 photos per message.")

        // 4. Synchronous importAttachedFiles rich extension path (PDF + PNG + corrupt PDF failure + 8-file/4-photo caps)
        let syncCoord = makeCoordinator(scene: .canvasEmpty)
        let pdfURL = tmpDir.appendingPathComponent("brief.pdf")
        try makeSelectableTextPDF(pages: ["Briefing note"]).write(to: pdfURL)
        RootAgentView.importAttachedFiles(from: [pdfURL, pngURL], into: syncCoord)
        #expect(syncCoord.pendingAttachments == ["brief.pdf"])
        #expect(syncCoord.pendingPhotos.count == 1)

        let badRichPDF = tmpDir.appendingPathComponent("corrupt-rich.pdf")
        try Data("%PDF-1.4\nbroken".utf8).write(to: badRichPDF)
        RootAgentView.importAttachedFiles(from: [badRichPDF], into: syncCoord)
        #expect(syncCoord.bannerError?.message.contains("Could not read") == true)

        await RootAgentView.importAttachedFilesAsync(from: [badRichPDF], into: syncCoord, canvasState: canvasState)
        #expect(syncCoord.bannerError?.message.contains("Could not read") == true)
        await RootAgentView.importAttachedFilesAsync(from: [readme1], into: syncCoord, canvasState: canvasState)
        #expect(syncCoord.bannerError == nil)

        // 5. Camera capture sheet coordinator cancel & capture callbacks
        var capturedBytes: Data?
        var cancelledCount = 0
        let cameraSheet = ZDRCameraCaptureSheet(
            onCaptureJPEGData: { capturedBytes = $0 },
            onCancel: { cancelledCount += 1 }
        )
        let camCoord = cameraSheet.makeCoordinator()
        let picker = UIImagePickerController()
        camCoord.imagePickerControllerDidCancel(picker)
        #expect(cancelledCount == 1)
        camCoord.imagePickerController(picker, didFinishPickingMediaWithInfo: [:])
        #expect(cancelledCount == 2)
        if let sampleUIImage = UIImage(data: makeSamplePNGData()) {
            camCoord.imagePickerController(picker, didFinishPickingMediaWithInfo: [.originalImage: sampleUIImage])
            for _ in 0..<25 where capturedBytes == nil {
                try? await Task.sleep(for: .milliseconds(20))
            }
            #expect(capturedBytes != nil)
        }
        #endif
    }

    // MARK: - 2. On-Device Action Cards, Presentation, & Executor

    @Test @MainActor func deviceActionPresentationExecutorAndRootCanvasStateTransitions() async {
        // 1. Presentation mapping across .reminder, .event, .attachFile
        #expect(ZDRDeviceActionPresentation.systemImage(for: .reminder) == "checklist")
        #expect(ZDRDeviceActionPresentation.systemImage(for: .event) == "calendar.badge.plus")
        #expect(ZDRDeviceActionPresentation.systemImage(for: .attachFile) == "paperclip")

        #expect(ZDRDeviceActionPresentation.actionTitle(for: .reminder) == "Add to Reminders")
        #expect(ZDRDeviceActionPresentation.actionTitle(for: .event) == "Add to Calendar")
        #expect(ZDRDeviceActionPresentation.actionTitle(for: .attachFile) == "Attach file")

        let reminderWithDue = ZDRDeviceActionProposal(
            id: "rem-1",
            kind: .reminder,
            title: "Renew TLS certificates",
            notes: "Rotate edge cert before Friday",
            dueDateISO: "2026-12-20T09:30:00Z"
        )
        let reminderNoDue = ZDRDeviceActionProposal(
            id: "rem-2",
            kind: .reminder,
            title: "Review audit checklist"
        )
        #expect(ZDRDeviceActionPresentation.subtitle(for: reminderWithDue) != nil)
        #expect(ZDRDeviceActionPresentation.subtitle(for: reminderWithDue) != "Reminder")
        #expect(ZDRDeviceActionPresentation.subtitle(for: reminderNoDue) == "Reminder")

        let sameDayEvent = ZDRDeviceActionProposal(
            id: "evt-1",
            kind: .event,
            title: "Build 17 Release Review",
            dueDateISO: "2026-12-20T14:00:00",
            endDateISO: "2026-12-20T15:00:00"
        )
        let multiDayEvent = ZDRDeviceActionProposal(
            id: "evt-2",
            kind: .event,
            title: "Security Offsite",
            dueDateISO: "2026-12-20T09:00:00",
            endDateISO: "2026-12-22T17:00:00"
        )
        let startOnlyEvent = ZDRDeviceActionProposal(
            id: "evt-3",
            kind: .event,
            title: "Quick Sync",
            dueDateISO: "2026-12-20T11:00:00"
        )
        let datelessEvent = ZDRDeviceActionProposal(
            id: "evt-4",
            kind: .event,
            title: "Unscheduled sync"
        )
        #expect(ZDRDeviceActionPresentation.subtitle(for: sameDayEvent)?.contains(" to ") == true)
        #expect(ZDRDeviceActionPresentation.subtitle(for: multiDayEvent)?.contains(" to ") == true)
        #expect(ZDRDeviceActionPresentation.subtitle(for: startOnlyEvent) != nil)
        #expect(ZDRDeviceActionPresentation.subtitle(for: datelessEvent) == "Calendar event")

        let attachWithTypes = ZDRDeviceActionProposal(
            id: "att-1",
            kind: .attachFile,
            title: "Attach invoice PDF",
            suggestedFileTypes: ["pdf", "docx"]
        )
        let attachNoTypes = ZDRDeviceActionProposal(
            id: "att-2",
            kind: .attachFile,
            title: "Attach file"
        )
        #expect(ZDRDeviceActionPresentation.subtitle(for: attachWithTypes) == "Suggested: PDF, DOCX")
        #expect(ZDRDeviceActionPresentation.subtitle(for: attachNoTypes) == nil)

        // EventKitDeviceActionExecutor returns .idle cleanly for .attachFile without invoking EventKit permissions
        let liveExecutor = EventKitDeviceActionExecutor()
        let attachOutcome = await liveExecutor.execute(attachWithTypes)
        #expect(attachOutcome == .idle)

        // Full behavioral verification of EventKitDeviceActionExecutor across all Reminders & Calendar branches
        let store = MockEventKitActionStore()
        let executor = EventKitDeviceActionExecutor(store: store)

        // Reminder success with dueDate + notes
        #expect(await executor.execute(reminderWithDue) == .completed("Added to Reminders"))
        #expect(store.savedReminders.count == 1)
        #expect(store.savedReminders.first?.title == "Renew TLS certificates")
        #expect(store.savedReminders.first?.notes == "Rotate edge cert before Friday")
        #expect(store.savedReminders.first?.dueDate != nil)

        // Reminder missing default calendar & save failure
        store.reminderSaveError = ZDRDeviceEventStoreFailure.missingDefaultCalendar
        #expect(
            await executor.execute(reminderNoDue)
                == .failed("No default Reminders list is available.", canOpenSettings: false)
        )
        store.reminderSaveError = ZDRDeviceEventStoreFailure.saveFailed
        #expect(
            await executor.execute(reminderNoDue)
                == .failed("Could not save reminder.", canOpenSettings: false)
        )
        store.reminderSaveError = nil

        // Reminder access denied (false) & access throws (.denied vs .notDetermined)
        store.reminderAccessResult = .success(false)
        #expect(
            await executor.execute(reminderNoDue)
                == .failed("Allow Reminders access in Settings.", canOpenSettings: true)
        )
        store.reminderAccessResult = .failure(Build17TestAuthError.userCancelled)
        store.reminderStatus = .denied
        #expect(
            await executor.execute(reminderNoDue)
                == .failed("Allow Reminders access in Settings.", canOpenSettings: true)
        )
        store.reminderStatus = .notDetermined
        #expect(
            await executor.execute(reminderNoDue)
                == .failed("Could not request Reminders access.", canOpenSettings: true)
        )

        // Calendar event success with explicit start/end AND 1-hour fallback when end missing
        #expect(await executor.execute(sameDayEvent) == .completed("Added to Calendar"))
        #expect(await executor.execute(startOnlyEvent) == .completed("Added to Calendar"))
        #expect(store.savedEvents.count == 2)
        if store.savedEvents.count == 2 {
            let fallbackEvent = store.savedEvents[1]
            #expect(abs(fallbackEvent.endDate.timeIntervalSince(fallbackEvent.startDate) - 3600) < 1)
        }

        // Calendar missing default calendar & save failure
        store.eventSaveError = ZDRDeviceEventStoreFailure.missingDefaultCalendar
        #expect(
            await executor.execute(datelessEvent)
                == .failed("No default calendar is available.", canOpenSettings: false)
        )
        store.eventSaveError = ZDRDeviceEventStoreFailure.saveFailed
        #expect(
            await executor.execute(datelessEvent)
                == .failed("Could not save calendar event.", canOpenSettings: false)
        )
        store.eventSaveError = nil

        // Calendar access denied (false) & access throws (.restricted vs .notDetermined)
        store.eventAccessResult = .success(false)
        #expect(
            await executor.execute(datelessEvent)
                == .failed("Allow Calendar access in Settings.", canOpenSettings: true)
        )
        store.eventAccessResult = .failure(Build17TestAuthError.userCancelled)
        store.eventStatus = .restricted
        #expect(
            await executor.execute(datelessEvent)
                == .failed("Allow Calendar access in Settings.", canOpenSettings: true)
        )
        store.eventStatus = .notDetermined
        #expect(
            await executor.execute(datelessEvent)
                == .failed("Could not request Calendar access.", canOpenSettings: true)
        )

        // 2. State transitions on RootCanvasUIState (.idle -> .working -> .completed / .failed + idempotency)
        let mockExecutor = MockDeviceActionExecutor(
            nextResult: .completed("Added to Reminders"),
            shouldSuspend: true
        )
        let canvasState = RootCanvasUIState(deviceActionExecutor: mockExecutor)
        let msgID = "msg-actions-1"

        #expect(canvasState.deviceActionState(messageID: msgID, proposalID: reminderWithDue.id) == .idle)

        // Start reminder execution and observe .working state while suspended
        let execTask = Task { @MainActor in
            await canvasState.executeDeviceAction(reminderWithDue, messageID: msgID)
        }
        for _ in 0..<50 where !mockExecutor.isSuspended {
            try? await Task.sleep(for: .milliseconds(5))
        }
        #expect(canvasState.deviceActionState(messageID: msgID, proposalID: reminderWithDue.id) == .working)

        // Duplicate trigger while .working is ignored
        await canvasState.executeDeviceAction(reminderWithDue, messageID: msgID)
        #expect(mockExecutor.executedProposals.count == 1)

        mockExecutor.resumeSuspendedExecution()
        await execTask.value
        #expect(
            canvasState.deviceActionState(messageID: msgID, proposalID: reminderWithDue.id)
                == .completed("Added to Reminders")
        )

        // Duplicate trigger after .completed is ignored
        await canvasState.executeDeviceAction(reminderWithDue, messageID: msgID)
        #expect(mockExecutor.executedProposals.count == 1)

        // Event failure with canOpenSettings: true, followed by successful retry
        mockExecutor.setNextResult(
            .failed("Allow Calendar access in Settings.", canOpenSettings: true),
            shouldSuspend: false
        )
        await canvasState.executeDeviceAction(sameDayEvent, messageID: msgID)
        #expect(
            canvasState.deviceActionState(messageID: msgID, proposalID: sameDayEvent.id)
                == .failed("Allow Calendar access in Settings.", canOpenSettings: true)
        )

        mockExecutor.setNextResult(.completed("Added to Calendar"), shouldSuspend: false)
        canvasState.performDeviceAction(sameDayEvent, messageID: msgID)
        for _ in 0..<25 where canvasState.deviceActionState(messageID: msgID, proposalID: sameDayEvent.id) != .completed("Added to Calendar") {
            try? await Task.sleep(for: .milliseconds(15))
        }
        #expect(
            canvasState.deviceActionState(messageID: msgID, proposalID: sameDayEvent.id)
                == .completed("Added to Calendar")
        )

        // Attach proposal increments pendingFileImporterToken without calling executor
        let beforeToken = canvasState.pendingFileImporterToken
        let beforeCount = mockExecutor.executedProposals.count
        canvasState.performDeviceAction(attachWithTypes, messageID: msgID)
        #expect(canvasState.pendingFileImporterToken == beforeToken + 1)
        #expect(mockExecutor.executedProposals.count == beforeCount)

        await canvasState.executeDeviceAction(attachWithTypes, messageID: msgID)
        #expect(canvasState.pendingFileImporterToken == beforeToken + 2)
        #expect(mockExecutor.executedProposals.count == beforeCount)

        // 3. Settled message with zdr-task & zdr-attach fences strips raw JSON on copy & renders ZDRDeviceActionCard
        let fencedReply = """
        I prepared both actions for you.

        ```zdr-task
        {"kind":"reminder","title":"Renew TLS certificates","due":"2026-12-20T09:30:00Z","notes":"Rotate edge cert"}
        ```

        ```zdr-attach
        {"title":"Attach signed PDF","notes":"Pick the invoice PDF from Files.","suggested_file_types":["pdf","docx"]}
        ```
        """
        let parsed = ZDRDeviceActionParser.extract(from: fencedReply, isStreaming: false)
        #expect(parsed.cleanedMarkdown == "I prepared both actions for you.")
        #expect(!parsed.cleanedMarkdown.contains("zdr-task"))
        #expect(!parsed.cleanedMarkdown.contains("zdr-attach"))
        #expect(parsed.actions.count == 2)
        #expect(parsed.actions[0].kind == .reminder)
        #expect(parsed.actions[1].kind == .attachFile)

        let msgWithActions = ChatMessage(id: msgID, role: .assistant, text: fencedReply)
        canvasState.copyMessageText(msgWithActions, resetDelay: .milliseconds(30))
        #expect(canvasState.copiedMessageID == msgID)
        #if canImport(UIKit)
        #expect(UIPasteboard.general.string == "I prepared both actions for you.")
        #endif

        // Render RootAgentView with settled action cards + live streaming partial directive
        #if canImport(UIKit)
        let actionCoord = makeCoordinator(scene: .canvasEmpty)
        actionCoord.messages = [
            ChatMessage(role: .user, text: "Remind me to renew TLS certs and inspect my PDF."),
            msgWithActions,
            ChatMessage(
                id: "msg-live-fence",
                role: .assistant,
                text: "Checking details...\n```zdr-ta",
                isStreaming: true
            )
        ]
        actionCoord.isGenerating = true
        renderInLiveWindow(RootAgentView(coordinator: actionCoord), colorScheme: .dark)
        renderInLiveWindow(
            RootAgentView(coordinator: actionCoord),
            colorScheme: .light,
            dynamicTypeSize: .accessibility2
        )

        // Render ZDRDeviceActionCard directly across all 4 states
        let allStates: [ZDRDeviceActionCardState] = [
            .idle,
            .working,
            .completed("Added to Reminders"),
            .failed("Allow Reminders access in Settings.", canOpenSettings: true),
            .failed("Could not save reminder.", canOpenSettings: false)
        ]
        for state in allStates {
            renderInLiveWindow(
                ZDRDeviceActionCard(
                    systemImage: "checklist",
                    title: "Renew TLS certificates",
                    subtitle: "Dec 20, 2026",
                    notes: "Rotate edge cert",
                    actionTitle: "Add to Reminders",
                    state: state,
                    onAction: {},
                    onOpenSettings: {}
                ),
                size: CGSize(width: 393, height: 220),
                colorScheme: .dark
            )
        }
        #endif

        canvasState.resetTransientOverlays()
        #expect(canvasState.deviceActionStates.isEmpty)
        #expect(canvasState.attachmentNotice == nil)
    }

    // MARK: - 3. Face ID Cancel Loop Guard & PrivacyOverlayWindow Key-Window Restoration

    @Test @MainActor func faceIDCancelPreventsAutoLoopAndBackgroundResetsRetryFlag() async {
        // 1. Throwing in appLockGate sets requiresManualUnlockRetry = true and blocks auto re-prompt on .active
        let coord = makeCoordinator()
        coord.completeOnboarding()
        coord.lockWithFaceID = true

        let gate = CountingBiometricGate(outcome: .failure(Build17TestAuthError.userCancelled))
        var overlayModes: [PrivacyOverlayMode] = []
        let controller = ZDRAppSessionController(
            coordinator: coord,
            intentRouter: ZDRIntentRouter(),
            appLockGate: gate,
            overlayPresenter: { mode, _ in overlayModes.append(mode) },
            processArgumentsProvider: { ["ZDRApp"] }
        )

        #expect(controller.isAppLocked == true)
        #expect(controller.requiresManualUnlockRetry == false)

        await controller.performInitialTask(scenePhase: .active)
        #expect(gate.callCount == 1)
        #expect(controller.isAppLocked == true)
        #expect(controller.requiresManualUnlockRetry == true)
        #expect(controller.lockErrorMessage == "Authentication was cancelled.")

        // System returning .active (e.g. after Face ID sheet dismissal) MUST NOT re-trigger unlockApp
        controller.handleScenePhaseChange(.active)
        try? await Task.sleep(for: .milliseconds(35))
        #expect(gate.callCount == 1)
        #expect(controller.isAppLocked == true)

        // Automatic unlockApp(userInitiated: false) is also suppressed while requiresManualUnlockRetry == true
        await controller.unlockApp(scenePhase: .active, userInitiated: false)
        #expect(gate.callCount == 1)

        // Backgrounding resets requiresManualUnlockRetry so next fresh foreground can auto-prompt once
        controller.handleScenePhaseChange(.background)
        #expect(controller.requiresManualUnlockRetry == false)
        #expect(controller.lockErrorMessage == nil)

        // Now decline without throwing (false): also latches requiresManualUnlockRetry = true
        gate.setOutcome(.success(false))
        controller.handleScenePhaseChange(.active)
        for _ in 0..<100 where gate.callCount < 2 || !controller.requiresManualUnlockRetry {
            try? await Task.sleep(for: .milliseconds(20))
        }
        #expect(gate.callCount == 2)
        #expect(controller.requiresManualUnlockRetry == true)
        #expect(controller.isAppLocked == true)

        controller.handleScenePhaseChange(.active)
        try? await Task.sleep(for: .milliseconds(35))
        #expect(gate.callCount == 2)

        // Manual tap (userInitiated: true) unlocks cleanly, bootstraps, and retries deferred vault writes
        gate.setOutcome(.success(true))
        await controller.unlockApp(scenePhase: .active, userInitiated: true)
        #expect(gate.callCount == 3)
        #expect(controller.isAppLocked == false)
        #expect(controller.requiresManualUnlockRetry == false)
        #expect(controller.hasBootstrapped == true)
        #expect(overlayModes.last == .hidden)
    }

    @Test @MainActor func unlockBiometryPresentationAndPrivacyOverlayKeyWindowBehavior() {
        // 1. UnlockBiometryPresentation mapping for all LABiometryType cases
        let faceID = UnlockBiometryPresentation.presentation(for: .faceID)
        #expect(faceID.title == "Unlock with Face ID")
        #expect(faceID.systemImage == "faceid")

        let touchID = UnlockBiometryPresentation.presentation(for: .touchID)
        #expect(touchID.title == "Unlock with Touch ID")
        #expect(touchID.systemImage == "touchid")

        let opticID = UnlockBiometryPresentation.presentation(for: .opticID)
        #expect(opticID.title == "Unlock with Optic ID")
        #expect(opticID.systemImage == "opticid")

        let none = UnlockBiometryPresentation.presentation(for: .none)
        #expect(none.title == "Unlock ZDR.sh")
        #expect(none.systemImage == "lock.open.fill")

        let current = UnlockBiometryPresentation.current()
        #expect(!current.title.isEmpty)
        #expect(!current.systemImage.isEmpty)

        #if canImport(UIKit)
        // 2. PrivacyOverlayWindowController does not steal key window for .privacyVeil and restores on .hidden
        let overlay = PrivacyOverlayWindowController()
        overlay.update(mode: .privacyVeil) {}
        #expect(overlay.isOverlayPresented == true)
        #expect(overlay.isOverlayInteractive == false)
        #expect(overlay.isOverlayKeyWindow == false)

        overlay.update(mode: .locked(errorMessage: nil)) {}
        #expect(overlay.isOverlayPresented == true)
        #expect(overlay.isOverlayInteractive == true)

        // Transition back to non-interactive .privacyVeil releases key window status cleanly
        overlay.update(mode: .privacyVeil) {}
        #expect(overlay.isOverlayPresented == true)
        #expect(overlay.isOverlayInteractive == false)

        // Hide tears down overlay and restores primary key window
        overlay.update(mode: .hidden) {}
        #expect(overlay.isOverlayPresented == false)
        #expect(overlay.isOverlayKeyWindow == false)

        // Render PrivacyOverlayContainerView with each biometry presentation
        for presentation in [faceID, touchID, opticID, none] {
            renderInLiveWindow(
                PrivacyOverlayContainerView(
                    mode: .locked(errorMessage: "Face ID cancelled."),
                    unlockPresentation: presentation,
                    onUnlock: {}
                ),
                size: CGSize(width: 393, height: 852),
                colorScheme: .dark
            )
        }
        #endif
    }

    // MARK: - 4. Sequential Sheet Queue, Scroll Throttle, Async Lightbox, Cookie Purge & Build 17 View Coverage

    @Test @MainActor func sequentialSheetQueueScrollThrottleAndCookiePurge() {
        let coord = makeCoordinator(scene: .canvasEmpty)
        let canvasState = RootCanvasUIState()

        // 1. A modal sheet queues DeviceLogin until dismiss. The retired
        // .hostedAgent route is no longer modal and presents nothing.
        #expect(RootCanvasUIState.modalSheet(from: .hostedAgent) == nil)
        coord.activeSheet = .settings
        canvasState.queueDeviceLoginAfterSheetDismiss(on: coord)
        #expect(coord.activeSheet == nil)
        #expect(canvasState.pendingDeviceLoginAfterSheetDismiss == true)
        #expect(canvasState.showDeviceLogin == false)

        canvasState.flushPendingSheetTransitionAfterDismiss(on: coord)
        #expect(canvasState.pendingDeviceLoginAfterSheetDismiss == false)
        #expect(canvasState.showDeviceLogin == true)

        // Immediate path when no modal sheet is active
        canvasState.showDeviceLogin = false
        coord.activeSheet = nil
        canvasState.queueDeviceLoginAfterSheetDismiss(on: coord)
        #expect(canvasState.showDeviceLogin == true)

        // 2. AccountHubSheetView.onOpenTargets while .accountHub is active queues .harnessSwitcher until dismiss
        coord.activeSheet = .accountHub
        canvasState.queueActiveSheetTransition(to: .harnessSwitcher, on: coord)
        #expect(coord.activeSheet == nil)
        #expect(canvasState.pendingNextActiveSheet == .harnessSwitcher)
        #expect(canvasState.pendingDeviceLoginAfterSheetDismiss == false)

        canvasState.flushPendingSheetTransitionAfterDismiss(on: coord)
        #expect(canvasState.pendingNextActiveSheet == nil)
        #expect(coord.activeSheet == .harnessSwitcher)

        // Immediate path when no modal sheet is active
        coord.activeSheet = nil
        canvasState.queueActiveSheetTransition(to: .settings, on: coord)
        #expect(coord.activeSheet == .settings)

        // 3. StreamScrollTracker 75ms auto-follow throttle
        let tracker = StreamScrollTracker()
        let t0 = ContinuousClock.now
        #expect(tracker.shouldPerformThrottledAutoFollow(now: t0) == true)
        #expect(tracker.shouldPerformThrottledAutoFollow(now: t0.advanced(by: .milliseconds(30))) == false)
        #expect(tracker.shouldPerformThrottledAutoFollow(now: t0.advanced(by: .milliseconds(80))) == true)
        tracker.resetForSessionSwitch()
        #expect(tracker.lastAutoFollowScrollAt == nil)
        #expect(tracker.shouldPerformThrottledAutoFollow(now: t0) == true)

        // 4. ZDRIntentRouter cookie purge removes zdr.sh / subdomains and leaves unrelated domains intact
        let storage = HTTPCookieStorage.shared
        let zdrCookie = HTTPCookie(properties: [
            .domain: ".zdr.sh",
            .path: "/",
            .name: "zdr_test_session",
            .value: "secret"
        ])
        let apiCookie = HTTPCookie(properties: [
            .domain: "api.zdr.sh",
            .path: "/",
            .name: "zdr_api_test",
            .value: "secret2"
        ])
        let otherCookie = HTTPCookie(properties: [
            .domain: "example.com",
            .path: "/",
            .name: "keep_me",
            .value: "ok"
        ])
        if let zdrCookie { storage.setCookie(zdrCookie) }
        if let apiCookie { storage.setCookie(apiCookie) }
        if let otherCookie { storage.setCookie(otherCookie) }
        defer {
            if let otherCookie { storage.deleteCookie(otherCookie) }
        }

        ZDRIntentRouter.purgeZDRCookies(in: storage)
        let remainingNames = Set((storage.cookies ?? []).map(\.name))
        #expect(!remainingNames.contains("zdr_test_session"))
        #expect(!remainingNames.contains("zdr_api_test"))
        if otherCookie != nil {
            #expect(remainingNames.contains("keep_me"))
        }
        ZDRIntentRouter.clearLocalNotificationsIfSupported()
    }

    @Test @MainActor func asyncImageLightboxAndBuild17UpdatedViewsCoverage() async {
        #if canImport(UIKit)
        let pngData = makeSamplePNGData(size: CGSize(width: 96, height: 96))

        // 1. ImageLightboxView async decoding (cold cache -> decoded, warm cache, empty data, corrupt data)
        ZDRDecodedImageCache.shared.clearAll()
        let coldPayload = LightboxImagePayload(
            id: "b17-cold-\(UUID().uuidString)",
            prompt: "Obsidian monolith",
            styleLabel: "Editorial",
            imageData: pngData,
            messageID: "m-b17",
            imageItemID: "img-b17"
        )
        renderInLiveWindow(
            ImageLightboxView(payload: coldPayload, onRegenerate: {}),
            size: CGSize(width: 393, height: 852),
            colorScheme: .dark,
            runLoopSeconds: 0.12
        )
        // Warm cache render
        renderInLiveWindow(
            ImageLightboxView(payload: coldPayload, onRegenerate: {}),
            size: CGSize(width: 393, height: 852),
            colorScheme: .dark,
            runLoopSeconds: 0.04
        )
        // Empty & corrupt payloads
        let emptyPayload = LightboxImagePayload(
            id: "b17-empty",
            prompt: "",
            styleLabel: "",
            imageData: Data(),
            messageID: nil,
            imageItemID: nil
        )
        renderInLiveWindow(
            ImageLightboxView(payload: emptyPayload),
            size: CGSize(width: 393, height: 852),
            colorScheme: .dark,
            runLoopSeconds: 0.05
        )
        let corruptPayload = LightboxImagePayload(
            id: "b17-corrupt-\(UUID().uuidString)",
            prompt: "Corrupt bytes",
            styleLabel: "Photo",
            imageData: Data([0xDE, 0xAD, 0xBE, 0xEF]),
            messageID: nil,
            imageItemID: nil
        )
        renderInLiveWindow(
            ImageLightboxView(payload: corruptPayload),
            size: CGSize(width: 393, height: 852),
            colorScheme: .dark,
            runLoopSeconds: 0.10
        )

        // 2. RootAgentView: text-only vision warning + PendingPhotoThumbnailView (cached, cold, empty/corrupt) + visibly empty streaming row
        let visionCoord = makeCoordinator(scene: .canvasEmpty)
        visionCoord.models = [
            ZdrModelInfo(
                id: "text-only-model",
                displayName: "Text Only 70B",
                seriesColorHex: "#FFFFFF",
                contextWindow: 131_072,
                maxOutputTokens: 8_192,
                inputEurPer1m: 0,
                outputEurPer1m: 0,
                routeDescription: "Zero retention",
                inputModalities: ["text"]
            )
        ]
        visionCoord.selectedModelID = "text-only-model"
        visionCoord.addPhoto(filename: "valid.jpg", jpegData: pngData)
        visionCoord.pendingPhotos.append(AttachedPhotoItem(filename: "empty.jpg", jpegData: Data()))
        visionCoord.pendingPhotos.append(AttachedPhotoItem(filename: "bad.jpg", jpegData: Data([0x01, 0x02])))
        renderInLiveWindow(
            RootAgentView(coordinator: visionCoord),
            colorScheme: .dark,
            runLoopSeconds: 0.10
        )

        // Visibly empty streaming assistant row renders IsolatedThinkingRowView inline
        let emptyStreamCoord = makeCoordinator(scene: .canvasEmpty)
        emptyStreamCoord.isGenerating = true
        emptyStreamCoord.activeStatusVerb = "Thinking"
        emptyStreamCoord.messages = [
            ChatMessage(role: .user, text: "Hello"),
            ChatMessage(id: "stream-empty", role: .assistant, text: "", isStreaming: true)
        ]
        renderInLiveWindow(RootAgentView(coordinator: emptyStreamCoord), colorScheme: .dark)

        // 3. HostedAgentSheetView with ScrollViewReader bottom anchor & onRequestSignIn
        let hostedCoord = makeCoordinator(scene: .hostedAgent)
        let hostedStore = hostedCoord.hostedAgentStore()
        renderInLiveWindow(
            HostedAgentSheetView(store: hostedStore, onRequestSignIn: {}),
            size: CGSize(width: 393, height: 1200),
            colorScheme: .dark,
            runLoopSeconds: 0.08
        )

        // 4. SettingsSheetView async voice languages .task + fixed language selection
        let settingsCoord = makeCoordinator(scene: .settings)
        settingsCoord.setVoiceLanguage(.fixed("en-US"))
        renderInLiveWindow(
            SettingsSheetView(coordinator: settingsCoord),
            size: CGSize(width: 393, height: 2000),
            colorScheme: .dark,
            runLoopSeconds: 0.10
        )

        // 5. DeviceLoginSheetView GeometryReader + structured countdown task (active & expired, Dark & AX2)
        let loginCoord = makeCoordinator()
        loginCoord.cloudAuthState = .authorizing(
            userCode: "ZDR7-8842",
            verificationURL: URL(string: "https://zdr.sh/device")!,
            expiresAt: Date().addingTimeInterval(180)
        )
        renderInLiveWindow(
            DeviceLoginSheetView(coordinator: loginCoord),
            size: CGSize(width: 393, height: 900),
            colorScheme: .dark,
            runLoopSeconds: 0.08
        )
        loginCoord.cloudAuthState = .authorizing(
            userCode: "ZDR7-0000",
            verificationURL: URL(string: "https://zdr.sh/device")!,
            expiresAt: Date().addingTimeInterval(-10)
        )
        renderInLiveWindow(
            DeviceLoginSheetView(coordinator: loginCoord),
            size: CGSize(width: 393, height: 900),
            colorScheme: .light,
            dynamicTypeSize: .accessibility2,
            runLoopSeconds: 0.06
        )

        // 6. PairingSheetView inline copy command + verification GeometryReader (Dark & AX2)
        let pairScanCoord = makeCoordinator(scene: .canvasEmpty)
        pairScanCoord.pairingState = .scanning
        renderInLiveWindow(
            PairingSheetView(coordinator: pairScanCoord),
            size: CGSize(width: 393, height: 900),
            colorScheme: .dark,
            dynamicTypeSize: .accessibility2
        )
        let pairVerifyCoord = makeCoordinator(scene: .pairingVerify)
        renderInLiveWindow(
            PairingSheetView(coordinator: pairVerifyCoord),
            size: CGSize(width: 393, height: 900),
            colorScheme: .light,
            dynamicTypeSize: .accessibility2
        )

        // 7. TargetsSheetView (.safeAreaBar), OnboardingSetupView (.safeAreaBar), SessionChangesSheetView (VStack)
        let targetsCoord = makeCoordinator(scene: .harnessSwitcher)
        renderInLiveWindow(
            TargetsSheetView(coordinator: targetsCoord),
            size: CGSize(width: 393, height: 1400),
            colorScheme: .dark
        )

        let onboardingCoord = makeCoordinator(scene: .onboarding)
        renderInLiveWindow(
            OnboardingSetupView(coordinator: onboardingCoord, onPairComputer: {}, onComplete: {}),
            size: CGSize(width: 393, height: 900),
            colorScheme: .dark
        )

        let changesCoord = makeCoordinator(scene: .canvasStreamingTools)
        changesCoord.sessionDiffs = [
            FileDiffRecord(
                path: "ZDRApp/App/RootAgentView.swift",
                addedLines: 12,
                removedLines: 4,
                unifiedDiff: "@@ -1,2 +1,3 @@\n-old\n+new\n",
                beforeBlake3: nil,
                afterBlake3: "abc"
            )
        ]
        renderInLiveWindow(
            SessionChangesSheetView(coordinator: changesCoord),
            size: CGSize(width: 393, height: 1000),
            colorScheme: .dark
        )

        // 8. CloudSandboxDetailSheetView: SandboxDesktopPreviewViewModel pngVersion + async decode & SandboxTelemetrySubView VStack
        let sandboxCoord = makeCoordinator(scene: .cloudSandboxDetail)
        let desktopVM = SandboxDesktopPreviewViewModel(
            coordinator: sandboxCoord,
            boxID: "box-dev-sandbox-eu",
            initialPNGData: pngData
        )
        #expect(desktopVM.pngVersion == 1)
        desktopVM.pngData = pngData
        #expect(desktopVM.pngVersion == 2)
        renderInLiveWindow(
            NavigationStack { SandboxDesktopPreviewSubView(model: desktopVM) },
            size: CGSize(width: 393, height: 900),
            colorScheme: .dark,
            runLoopSeconds: 0.12
        )
        desktopVM.pngData = nil
        #expect(desktopVM.pngVersion == 3)
        renderInLiveWindow(
            NavigationStack { SandboxDesktopPreviewSubView(model: desktopVM) },
            size: CGSize(width: 393, height: 900),
            colorScheme: .light,
            runLoopSeconds: 0.05
        )

        let telemetryVM = SandboxTelemetryViewModel(
            coordinator: sandboxCoord,
            boxID: "box-dev-sandbox-eu",
            initialLogLines: ["[info] sandbox ready", "[info] zero retention active"]
        )
        renderInLiveWindow(
            NavigationStack { SandboxTelemetrySubView(model: telemetryVM) },
            size: CGSize(width: 393, height: 900),
            colorScheme: .dark
        )
        #endif
    }
}
