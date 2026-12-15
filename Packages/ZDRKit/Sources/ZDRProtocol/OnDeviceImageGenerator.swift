import CoreGraphics
import Foundation
import ImageIO
import os
import UniformTypeIdentifiers
#if canImport(UIKit)
import UIKit
#endif
#if canImport(WebKit)
import WebKit
#endif

// MARK: - Picture Creation & Vision Photo Models

public enum ZDRImageStyle: String, Codable, Sendable, CaseIterable, Identifiable, Hashable {
    case illustration
    case animation
    case sketch

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .illustration: "Illustration"
        case .animation: "Animation"
        case .sketch: "Sketch"
        }
    }

    public var sfSymbolName: String {
        switch self {
        case .illustration: "paintbrush"
        case .animation: "sparkles"
        case .sketch: "pencil.tip"
        }
    }
}

public struct GeneratedImageItem: Identifiable, Codable, Sendable, Equatable {
    public let id: String
    public var prompt: String
    public var style: ZDRImageStyle
    public var pngData: Data? {
        didSet {
            if let data = pngData, !data.isEmpty {
                mediaBlobID = Self.makeMediaBlobID()
            } else {
                mediaBlobID = nil
            }
        }
    }
    public var mediaBlobID: String?
    public var isGenerating: Bool
    public var errorMessage: String?
    public var createdAt: Date
    public var generationDurationSeconds: Int?

    private enum CodingKeys: String, CodingKey {
        case id
        case prompt
        case style
        case pngData
        case mediaBlobID
        case isGenerating
        case errorMessage
        case createdAt
        case generationDurationSeconds
    }

    public static func makeMediaBlobID() -> String {
        "media-\(UUID().uuidString.lowercased())"
    }

    public init(
        id: String = UUID().uuidString.lowercased(),
        prompt: String,
        style: ZDRImageStyle = .illustration,
        pngData: Data? = nil,
        mediaBlobID: String? = nil,
        isGenerating: Bool = false,
        errorMessage: String? = nil,
        createdAt: Date = Date(),
        generationDurationSeconds: Int? = nil
    ) {
        self.id = id
        self.prompt = prompt
        self.style = style
        self.pngData = pngData
        if let mediaBlobID, !mediaBlobID.isEmpty {
            self.mediaBlobID = mediaBlobID
        } else if let pngData, !pngData.isEmpty {
            self.mediaBlobID = Self.makeMediaBlobID()
        } else {
            self.mediaBlobID = nil
        }
        self.isGenerating = isGenerating
        self.errorMessage = errorMessage
        self.createdAt = createdAt
        self.generationDurationSeconds = generationDurationSeconds
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(String.self, forKey: .id)
        self.prompt = try container.decode(String.self, forKey: .prompt)
        self.style = try container.decodeIfPresent(ZDRImageStyle.self, forKey: .style) ?? .illustration
        let decodedPNG = try container.decodeIfPresent(Data.self, forKey: .pngData)
        self.pngData = decodedPNG
        let decodedBlobID = try container.decodeIfPresent(String.self, forKey: .mediaBlobID)
        if let decodedBlobID, !decodedBlobID.isEmpty {
            self.mediaBlobID = decodedBlobID
        } else if let decodedPNG, !decodedPNG.isEmpty {
            self.mediaBlobID = Self.makeMediaBlobID()
        } else {
            self.mediaBlobID = nil
        }
        self.isGenerating = try container.decodeIfPresent(Bool.self, forKey: .isGenerating) ?? false
        self.errorMessage = try container.decodeIfPresent(String.self, forKey: .errorMessage)
        self.createdAt = try container.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
        self.generationDurationSeconds = try container.decodeIfPresent(Int.self, forKey: .generationDurationSeconds)
    }

    public static func == (lhs: GeneratedImageItem, rhs: GeneratedImageItem) -> Bool {
        lhs.id == rhs.id
            && lhs.prompt == rhs.prompt
            && lhs.style == rhs.style
            && lhs.pngData == rhs.pngData
            && lhs.isGenerating == rhs.isGenerating
            && lhs.errorMessage == rhs.errorMessage
            && lhs.createdAt == rhs.createdAt
            && lhs.generationDurationSeconds == rhs.generationDurationSeconds
    }

    internal mutating func hydrateMediaData(_ data: Data, blobID: String) {
        self.pngData = data
        self.mediaBlobID = blobID
    }

    internal mutating func stripInlineDataForExternalStorage(blobID: String) {
        self.pngData = nil
        self.mediaBlobID = blobID
    }
}

public struct AttachedPhotoItem: Identifiable, Codable, Sendable, Equatable {
    public static let maxJPEGBytes = 512 * 1024 // 512 KiB

    private final class DataURLCacheBox: @unchecked Sendable {
        private let lock = OSAllocatedUnfairLock<String?>(initialState: nil)

        func getOrCompute(_ compute: () -> String) -> String {
            if let cached = lock.withLock({ $0 }) {
                return cached
            }
            let computed = compute()
            lock.withLock { $0 = computed }
            return computed
        }
    }

    public let id: String
    public var filename: String
    public var jpegData: Data {
        didSet {
            dataURLCache = DataURLCacheBox()
            mediaBlobID = jpegData.isEmpty ? nil : GeneratedImageItem.makeMediaBlobID()
        }
    }
    public var mediaBlobID: String?
    private var dataURLCache: DataURLCacheBox = DataURLCacheBox()

    private enum CodingKeys: String, CodingKey {
        case id
        case filename
        case jpegData
        case mediaBlobID
    }

    public init(
        id: String = UUID().uuidString.lowercased(),
        filename: String,
        jpegData: Data,
        mediaBlobID: String? = nil
    ) {
        self.id = id
        self.filename = filename
        self.jpegData = jpegData
        if let mediaBlobID, !mediaBlobID.isEmpty {
            self.mediaBlobID = mediaBlobID
        } else {
            self.mediaBlobID = jpegData.isEmpty ? nil : GeneratedImageItem.makeMediaBlobID()
        }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(String.self, forKey: .id)
        self.filename = try container.decode(String.self, forKey: .filename)
        let decodedJPEG = try container.decodeIfPresent(Data.self, forKey: .jpegData) ?? Data()
        self.jpegData = decodedJPEG
        let decodedBlobID = try container.decodeIfPresent(String.self, forKey: .mediaBlobID)
        if let decodedBlobID, !decodedBlobID.isEmpty {
            self.mediaBlobID = decodedBlobID
        } else {
            self.mediaBlobID = decodedJPEG.isEmpty ? nil : GeneratedImageItem.makeMediaBlobID()
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(filename, forKey: .filename)
        if !jpegData.isEmpty || mediaBlobID == nil {
            try container.encode(jpegData, forKey: .jpegData)
        }
        try container.encodeIfPresent(mediaBlobID, forKey: .mediaBlobID)
    }

    public static func == (lhs: AttachedPhotoItem, rhs: AttachedPhotoItem) -> Bool {
        lhs.id == rhs.id && lhs.filename == rhs.filename && lhs.jpegData == rhs.jpegData
    }

    internal mutating func hydrateMediaData(_ data: Data, blobID: String) {
        self.jpegData = data
        self.mediaBlobID = blobID
    }

    internal mutating func stripInlineDataForExternalStorage(blobID: String) {
        self.jpegData = Data()
        self.mediaBlobID = blobID
    }

    /// Data URL (`data:image/jpeg;base64,...`) formatted for OpenAI-compatible vision requests.
    public var dataURL: String {
        dataURLCache.getOrCompute {
            "data:image/jpeg;base64,\(jpegData.base64EncodedString())"
        }
    }

    /// Ensures image bytes fit within `maxBytes` (default 512 KiB), subsampling directly via ImageIO thumbnails.
    public static func boundedJPEGData(
        from rawData: Data,
        maxBytes: Int = AttachedPhotoItem.maxJPEGBytes
    ) -> Data? {
        guard !rawData.isEmpty else { return nil }
        if rawData.count <= maxBytes {
            return rawData
        }
        guard let source = CGImageSourceCreateWithData(rawData as CFData, nil) else {
            return nil
        }

        let maxDimensions: [Int] = [1600, 1280, 960, 720, 512]
        for maxDim in maxDimensions {
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: maxDim
            ]
            guard let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
                return nil
            }
            let qualities: [CGFloat] = (maxDim == 512) ? [0.78, 0.55, 0.35] : [0.78, 0.55]
            for quality in qualities {
                if let encoded = encodeJPEG(thumbnail, quality: quality),
                   encoded.count <= maxBytes {
                    return encoded
                }
            }
        }
        return nil
    }

    private static func encodeJPEG(_ image: CGImage, quality: CGFloat) -> Data? {
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(
            out as CFMutableData,
            UTType.jpeg.identifier as CFString,
            1,
            nil
        ) else {
            return nil
        }
        let options: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: quality
        ]
        CGImageDestinationAddImage(dest, image, options as CFDictionary)
        guard CGImageDestinationFinalize(dest) else {
            return nil
        }
        return out as Data
    }
}

// MARK: - Plain-English Image Generation Errors

public enum ZDRImageGenerationError: Error, LocalizedError, Sendable, Equatable {
    case emptyPrompt
    case signInRequired
    case unavailableOnDevice
    case cancelled
    case unsupportedLanguage
    case backgroundForbidden
    case unsupportedPromptContent
    case encodingFailed
    case creationFailed

    public var errorDescription: String? {
        switch self {
        case .emptyPrompt:
            return "Describe the picture you want to create."
        case .signInRequired:
            return "Sign in to ZDR.sh to create images."
        case .unavailableOnDevice:
            return "Image generation is unavailable right now."
        case .cancelled:
            return "Picture creation was canceled."
        case .unsupportedLanguage:
            return "Picture creation does not yet support this language. Try describing it in English."
        case .backgroundForbidden:
            return "Keep ZDR open while your picture is being created."
        case .unsupportedPromptContent:
            return "This description could not be created. Try a simpler scene."
        case .encodingFailed:
            return "Could not prepare the generated picture."
        case .creationFailed:
            return "Could not create this picture right now. Try adjusting your prompt."
        }
    }
}

// MARK: - Strict Offline SVG Sanitizer (Path 2 Vector Illustration Hardening)

/// Pure, deterministic SVG sanitizer that extracts `<svg ...>...</svg>`, enforces a strict
/// 512 KiB size ceiling, and strips every scripting, XXE, foreign-content, SMIL animation,
/// event-handler, external resource, and network-exfiltration vector before offline rasterization.
public enum ZDRSVGSanitizer: Sendable {
    public static let maxSVGBytes = 512 * 1024 // 512 KiB
    private static let maxRawInputBytes = 4 * maxSVGBytes // 2 MiB ceiling to prevent regex DoS

    private static let svgOpenPattern = #"<svg(?=[\s>/])"#
    private static let svgClosePattern = #"</svg\s*>"#

    private static let xmlCommentPattern = #"<!--[\s\S]*?-->"#
    private static let doctypeSubsetPattern = #"<!DOCTYPE\b[^>]*\[[\s\S]*?\]\s*>"#
    private static let xmlDeclPattern = #"<!(?:DOCTYPE|ENTITY|ATTLIST|ELEMENT|NOTATION)\b[^>]*>"#
    private static let xmlProcessingInstructionPattern = #"<\?[\s\S]*?\?>"#

    private static let forbiddenElementNames =
        "script|foreignobject|iframe|object|embed|applet|meta|link|base|animate|animatetransform|animatemotion|animatecolor|set|feimage|handler|listener|discard|audio|video|canvas|form|input|button|textarea|select|portal|noscript"

    private static let forbiddenBlockPattern =
        #"<(?:[a-zA-Z0-9_-]+:)?("# + forbiddenElementNames + #")(?=[\s>/])[^>]*>[\s\S]*?</(?:[a-zA-Z0-9_-]+:)?\1\s*>"#
    private static let forbiddenTagPattern =
        #"</?(?:[a-zA-Z0-9_-]+:)?("# + forbiddenElementNames + #")(?=[\s>/])[^>]*>"#

    // Unwrap <a>...</a> tags so external/script links are completely stripped while preserving inner vector shapes.
    private static let anchorTagPattern =
        #"</?(?:[a-zA-Z0-9_-]+:)?a(?=[\s>/])[^>]*>"#

    private static let imageBlockPattern =
        #"<(?:[a-zA-Z0-9_-]+:)?image(?=[\s>/])[^>]*>[\s\S]*?</(?:[a-zA-Z0-9_-]+:)?image\s*>"#
    private static let imageTagPattern =
        #"<(?:[a-zA-Z0-9_-]+:)?image(?=[\s>/])[^>]*>"#

    private static let styleBlockPattern =
        #"(<(?:[a-zA-Z0-9_-]+:)?style\b[^>]*>)([\s\S]*?)(</(?:[a-zA-Z0-9_-]+:)?style\s*>)"#
    private static let inlineStyleAttrPattern =
        #"(style\s*=\s*)(?:"([^"]*)"|'([^']*)')"#

    private static let eventAttributeSeparatorPattern =
        #"[\s/]+on[a-zA-Z0-9_-]+\s*=\s*(?:"[^"]*"|'[^']*'|[^\s/>]+)"#
    private static let eventAttributeAdjacentPattern =
        #"(?<=["'])on[a-zA-Z0-9_-]+\s*=\s*(?:"[^"]*"|'[^']*'|[^\s/>]+)"#
    private static let atImportPattern =
        #"@import\b[^;{}]*(?:;|$)"#
    private static let cssExpressionPattern =
        #"(?:expression\s*\([^)]*\)|-moz-binding\s*:[^;"'{}]*|behavior\s*:[^;"'{}]*)"#
    private static let linkAttributePattern =
        #"(?:[\s/]+|(?<=["']))(?:[a-zA-Z0-9_-]+:)?(?:href|src|srcset|action|formaction|poster|data)\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s/>]+))"#
    private static let cssURLPattern =
        #"url\s*\(([^)]*)\)"#
    private static let dangerousSchemePattern =
        #"(?:(?:javascript|vbscript)\s*:|data\s*:\s*(?:text/html|application/xhtml\+xml|image/svg\+xml)|(?:https?|file|ftp)\s*://)[^\s"'<>)]*"#
    private static let protocolRelativeURLPattern =
        #"(?<=[\s"'(=,;>])//[a-zA-Z0-9._-]+(?::\d+)?(?:/[^\s"'<>)]*)?"#
    private static let safeInlineRasterDataURIPattern =
        #"data:image/(?:png|jpeg|webp);base64,[A-Za-z0-9+/=]+"#
    private static let entityTokenPattern =
        #"[^\s"'<>()]*&(?:#x?[0-9a-fA-F]+|[a-zA-Z]+);?[^\s"'<>()]*"#

    // Precompiled static NSRegularExpression instances (P1.2: zero runtime regex recompilation).
    private static func compileRegex(_ pattern: String, caseInsensitive: Bool = true) -> NSRegularExpression {
        let options: NSRegularExpression.Options = caseInsensitive ? [.caseInsensitive] : []
        return try! NSRegularExpression(pattern: pattern, options: options)
    }

    private static let svgOpenRegex = compileRegex(svgOpenPattern)
    private static let svgCloseRegex = compileRegex(svgClosePattern)
    private static let xmlCommentRegex = compileRegex(xmlCommentPattern)
    private static let doctypeSubsetRegex = compileRegex(doctypeSubsetPattern)
    private static let xmlDeclRegex = compileRegex(xmlDeclPattern)
    private static let xmlProcessingInstructionRegex = compileRegex(xmlProcessingInstructionPattern)
    private static let xmlnsSVGRegex = compileRegex(#"xmlns\s*=\s*(?:"http://www\.w3\.org/2000/svg"|'http://www\.w3\.org/2000/svg')"#)
    private static let xmlnsSVGPrefixRegex = compileRegex(#"xmlns:svg\s*=\s*(?:"http://www\.w3\.org/2000/svg"|'http://www\.w3\.org/2000/svg')"#)
    private static let xmlnsXLinkRegex = compileRegex(#"xmlns:xlink\s*=\s*(?:"http://www\.w3\.org/1999/xlink"|'http://www\.w3\.org/1999/xlink')"#)
    private static let forbiddenBlockRegex = compileRegex(forbiddenBlockPattern)
    private static let forbiddenTagRegex = compileRegex(forbiddenTagPattern)
    private static let anchorTagRegex = compileRegex(anchorTagPattern)
    private static let imageBlockRegex = compileRegex(imageBlockPattern)
    private static let imageTagRegex = compileRegex(imageTagPattern)
    private static let styleBlockRegex = compileRegex(styleBlockPattern)
    private static let inlineStyleAttrRegex = compileRegex(inlineStyleAttrPattern)
    private static let eventAttributeSeparatorRegex = compileRegex(eventAttributeSeparatorPattern)
    private static let eventAttributeAdjacentRegex = compileRegex(eventAttributeAdjacentPattern)
    private static let atImportRegex = compileRegex(atImportPattern)
    private static let cssExpressionRegex = compileRegex(cssExpressionPattern)
    private static let linkAttributeRegex = compileRegex(linkAttributePattern)
    private static let cssURLRegex = compileRegex(cssURLPattern)
    private static let dangerousSchemeRegex = compileRegex(dangerousSchemePattern)
    private static let protocolRelativeURLRegex = compileRegex(protocolRelativeURLPattern)
    private static let safeInlineRasterDataURIRegex = compileRegex(safeInlineRasterDataURIPattern)
    private static let entityTokenRegex = compileRegex(entityTokenPattern)
    private static let cssCommentRegex = compileRegex(#"/\*[\s\S]*?\*/"#)
    private static let cssHexEscapeRegex = compileRegex(#"\\([0-9a-fA-F]{1,6})\s?"#, caseInsensitive: false)
    private static let numericEntityRegex = compileRegex(#"&#(?:x([0-9a-fA-F]+)|([0-9]+));?"#, caseInsensitive: false)

    private static let svgNamespaceSentinel = "__ZDR_XMLNS_SVG__"
    private static let svgPrefixNamespaceSentinel = "__ZDR_XMLNS_SVG_PREFIX__"
    private static let xlinkNamespaceSentinel = "__ZDR_XMLNS_XLINK__"

    /// Extracts and sanitizes a standalone `<svg ...>...</svg>` document.
    /// Returns `nil` if no valid SVG document is found or if it exceeds `maxSVGBytes`.
    public static func sanitize(_ raw: String) -> String? {
        guard !raw.isEmpty, raw.utf8.count <= maxRawInputBytes else {
            return nil
        }

        // 0. Strip XXE/DOCTYPE/ENTITY/PI/comments BEFORE extracting `<svg>` so payloads
        //    smuggled inside `<!ENTITY>` cannot be extracted as an SVG document.
        let preStripped = stripXMLPrologAndDeclarations(raw)

        guard let extracted = extractSVGDocument(from: preStripped) else {
            return nil
        }
        guard extracted.utf8.count <= maxSVGBytes else {
            return nil
        }

        var svg = extracted

        // 1. Re-strip XML comments, DOCTYPE/ENTITY declarations, and processing instructions inside `<svg>`.
        svg = stripXMLPrologAndDeclarations(svg)

        // 2. Protect canonical W3C SVG & XLink namespace declarations while stripping all external URLs.
        svg = replacingMatches(in: svg, regex: xmlnsSVGRegex, with: svgNamespaceSentinel)
        svg = replacingMatches(in: svg, regex: xmlnsSVGPrefixRegex, with: svgPrefixNamespaceSentinel)
        svg = replacingMatches(in: svg, regex: xmlnsXLinkRegex, with: xlinkNamespaceSentinel)

        // 3. Repeatedly strip forbidden elements (paired and dangling/self-closing) and unwrap <a> tags until fixed point.
        svg = stripUntilStable(svg) { current in
            var next = replacingMatches(in: current, regex: forbiddenBlockRegex, with: "")
            next = replacingMatches(in: next, regex: forbiddenTagRegex, with: "")
            next = replacingMatches(in: next, regex: anchorTagRegex, with: "")
            return next
        }

        // 4. Strip <image> elements that carry external, protocol-relative, or non-local unsafe links.
        svg = stripUnsafeImageElements(in: svg, regex: imageBlockRegex)
        svg = stripUnsafeImageElements(in: svg, regex: imageTagRegex)

        // 5. Strip all on*= event attributes (including slash-separated and quote-adjacent forms) until fixed point.
        svg = stripUntilStable(svg) { current in
            var next = replacingMatches(in: current, regex: eventAttributeSeparatorRegex, with: " ")
            next = replacingMatches(in: next, regex: eventAttributeAdjacentRegex, with: "")
            return next
        }

        // 6. Normalize CSS blocks & inline styles (strip CSS comments and decode CSS hex escapes)
        //    so obfuscated `@imp/**/ort` or `\75 rl(https://...)` cannot bypass sanitization.
        svg = normalizeCSSBlocksAndAttributes(in: svg)

        // 7. Strip @import directives and legacy CSS script-execution directives.
        svg = stripUntilStable(svg) { current in
            var next = replacingMatches(in: current, regex: atImportRegex, with: "")
            next = replacingMatches(in: next, regex: cssExpressionRegex, with: "")
            return next
        }

        // 8. Strip href / xlink:href / src / srcset / action / formaction / poster / data attributes
        //    pointing anywhere outside strict local #fragments or safe inline raster base64 data URIs.
        svg = stripUnsafeLinkAttributes(in: svg)

        // 9. Enforce strict allowlist on CSS url(...) (preserving ONLY safe local url(#id) refs),
        //    strip entity-obfuscated schemes, dangerous schemes, and protocol-relative // URLs.
        svg = stripUnsafeCSSURLs(in: svg)
        svg = stripEntityObfuscatedDangerousTokens(in: svg)
        svg = stripUntilStable(svg) { current in
            var next = replacingMatches(in: current, regex: dangerousSchemeRegex, with: "")
            next = replacingMatches(in: next, regex: protocolRelativeURLRegex, with: "")
            return next
        }

        // 10. Restore canonical SVG/XLink namespace declarations.
        svg = svg.replacingOccurrences(of: svgNamespaceSentinel, with: #"xmlns="http://www.w3.org/2000/svg""#)
        svg = svg.replacingOccurrences(of: svgPrefixNamespaceSentinel, with: #"xmlns:svg="http://www.w3.org/2000/svg""#)
        svg = svg.replacingOccurrences(of: xlinkNamespaceSentinel, with: #"xmlns:xlink="http://www.w3.org/1999/xlink""#)

        // 11. Ensure the root <svg> tag declares the SVG namespace.
        if !svg.lowercased().contains(#"xmlns="http://www.w3.org/2000/svg""#),
           let openEnd = svg.range(of: "<svg", options: [.caseInsensitive]) {
            svg.insert(contentsOf: #" xmlns="http://www.w3.org/2000/svg""#, at: openEnd.upperBound)
        }

        svg = svg.trimmingCharacters(in: .whitespacesAndNewlines)
        guard svg.lowercased().hasPrefix("<svg"),
              svg.lowercased().hasSuffix("</svg>"),
              svg.utf8.count <= maxSVGBytes else {
            return nil
        }
        return svg
    }

    private static func stripXMLPrologAndDeclarations(_ input: String) -> String {
        stripUntilStable(input) { current in
            var next = replacingMatches(in: current, regex: xmlCommentRegex, with: "")
            next = replacingMatches(in: next, regex: doctypeSubsetRegex, with: "")
            next = replacingMatches(in: next, regex: xmlDeclRegex, with: "")
            next = replacingMatches(in: next, regex: xmlProcessingInstructionRegex, with: "")
            return next
        }
    }

    private static func extractSVGDocument(from raw: String) -> String? {
        let fullRange = NSRange(raw.startIndex..., in: raw)
        guard let firstOpen = svgOpenRegex.firstMatch(in: raw, range: fullRange) else {
            return nil
        }
        let closeMatches = svgCloseRegex.matches(in: raw, range: fullRange)
        guard let lastClose = closeMatches.last,
              firstOpen.range.location < lastClose.range.location + lastClose.range.length,
              let startIdx = Range(firstOpen.range, in: raw)?.lowerBound,
              let endIdx = Range(lastClose.range, in: raw)?.upperBound else {
            return nil
        }
        return String(raw[startIdx..<endIdx])
    }

    private static func stripUntilStable(_ input: String, transform: (String) -> String) -> String {
        var current = input
        for _ in 0..<8 {
            let next = transform(current)
            if next == current {
                break
            }
            current = next
        }
        return current
    }

    private static func replacingMatches(in input: String, regex: NSRegularExpression, with template: String) -> String {
        let range = NSRange(input.startIndex..., in: input)
        return regex.stringByReplacingMatches(in: input, range: range, withTemplate: template)
    }

    private static func normalizeCSSBlocksAndAttributes(in input: String) -> String {
        var current = input
        do {
            let ns = current as NSString
            let matches = styleBlockRegex.matches(in: current, range: NSRange(location: 0, length: ns.length))
            if !matches.isEmpty {
                let result = NSMutableString(string: current)
                for match in matches.reversed() {
                    let openTag = ns.substring(with: match.range(at: 1))
                    let cssBody = ns.substring(with: match.range(at: 2))
                    let closeTag = ns.substring(with: match.range(at: 3))
                    let normalizedCSS = normalizeCSSText(cssBody)
                    result.replaceCharacters(in: match.range, with: openTag + normalizedCSS + closeTag)
                }
                current = result as String
            }
        }
        do {
            let ns = current as NSString
            let matches = inlineStyleAttrRegex.matches(in: current, range: NSRange(location: 0, length: ns.length))
            if !matches.isEmpty {
                let result = NSMutableString(string: current)
                for match in matches.reversed() {
                    let prefix = ns.substring(with: match.range(at: 1))
                    let quote: String
                    let body: String
                    if match.range(at: 2).location != NSNotFound {
                        quote = "\""
                        body = ns.substring(with: match.range(at: 2))
                    } else {
                        quote = "'"
                        body = ns.substring(with: match.range(at: 3))
                    }
                    let normalizedCSS = normalizeCSSText(body)
                    result.replaceCharacters(in: match.range, with: prefix + quote + normalizedCSS + quote)
                }
                current = result as String
            }
        }
        return current
    }

    private static func normalizeCSSText(_ css: String) -> String {
        var cleaned = replacingMatches(in: css, regex: cssCommentRegex, with: "")
        cleaned = decodeEntities(cleaned)
        guard cleaned.contains("\\") else {
            return cleaned
        }
        let ns = cleaned as NSString
        let matches = cssHexEscapeRegex.matches(in: cleaned, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return cleaned }
        let result = NSMutableString(string: cleaned)
        for match in matches.reversed() {
            let hex = ns.substring(with: match.range(at: 1))
            if let value = UInt32(hex, radix: 16), let scalar = UnicodeScalar(value) {
                result.replaceCharacters(in: match.range, with: String(scalar))
            }
        }
        return result as String
    }

    private static func stripUnsafeCSSURLs(in input: String) -> String {
        let ns = input as NSString
        let matches = cssURLRegex.matches(in: input, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return input }

        let result = NSMutableString(string: input)
        for match in matches.reversed() {
            let rawInner = ns.substring(with: match.range(at: 1))
            if !isSafeLocalFragmentURL(rawInner) {
                result.replaceCharacters(in: match.range, with: "")
            }
        }
        return result as String
    }

    private static func isSafeLocalFragmentURL(_ rawInner: String) -> Bool {
        var candidate = decodeEntities(rawInner).trimmingCharacters(in: .whitespacesAndNewlines)
        if (candidate.hasPrefix("\"") && candidate.hasSuffix("\""))
            || (candidate.hasPrefix("'") && candidate.hasSuffix("'")) {
            guard candidate.count >= 2 else { return false }
            candidate = String(candidate.dropFirst().dropLast())
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return isValidLocalFragmentID(candidate)
    }

    private static func isValidLocalFragmentID(_ value: String) -> Bool {
        guard value.hasPrefix("#"), value.count > 1, value.count <= 128 else {
            return false
        }
        let idPart = value.dropFirst()
        return idPart.unicodeScalars.allSatisfy { scalar in
            let v = scalar.value
            return (v >= 0x30 && v <= 0x39)      // 0-9
                || (v >= 0x41 && v <= 0x5A)      // A-Z
                || (v >= 0x61 && v <= 0x7A)      // a-z
                || v == 0x5F || v == 0x2D || v == 0x2E || v == 0x3A // _ - . :
        }
    }

    private static func stripEntityObfuscatedDangerousTokens(in input: String) -> String {
        guard input.contains("&") else {
            return input
        }
        let ns = input as NSString
        let matches = entityTokenRegex.matches(in: input, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return input }

        let result = NSMutableString(string: input)
        for match in matches.reversed() {
            let token = ns.substring(with: match.range)
            let decodedCompact = decodeEntities(token).unicodeScalars
                .filter { $0.value > 0x20 && $0.value != 0x7F }
                .map(String.init)
                .joined()
                .lowercased()
            if containsDangerousSchemeOrURL(decodedCompact) {
                result.replaceCharacters(in: match.range, with: "")
            }
        }
        return result as String
    }

    private static func containsDangerousSchemeOrURL(_ compactLower: String) -> Bool {
        let indicators = [
            "javascript:", "vbscript:", "data:text/html",
            "data:application/xhtml", "data:image/svg",
            "http://", "https://", "file://", "ftp://", "//"
        ]
        return indicators.contains(where: { compactLower.contains($0) })
    }

    private static func stripUnsafeImageElements(in input: String, regex: NSRegularExpression) -> String {
        let ns = input as NSString
        let matches = regex.matches(in: input, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return input }

        let result = NSMutableString(string: input)
        for match in matches.reversed() {
            let fragment = ns.substring(with: match.range)
            if isUnsafeImageElement(fragment) {
                result.replaceCharacters(in: match.range, with: "")
            }
        }
        return result as String
    }

    private static func isUnsafeImageElement(_ element: String) -> Bool {
        let matches = linkAttributeRegex.matches(in: element, range: NSRange(element.startIndex..., in: element))
        for match in matches {
            let rawValue = capturedAttributeValue(from: match, in: element)
            if !isSafeAttributeLinkValue(rawValue) {
                return true
            }
        }
        // Strip verified safe inline raster data URIs before scanning for stray URL/scheme tokens
        // so valid base64 payloads containing `//` are not falsely flagged.
        let withoutSafeRasterData = replacingMatches(
            in: element,
            regex: safeInlineRasterDataURIRegex,
            with: ""
        )
        let decodedCompact = decodeEntities(withoutSafeRasterData).unicodeScalars
            .filter { $0.value > 0x20 && $0.value != 0x7F }
            .map(String.init)
            .joined()
            .lowercased()
        let directIndicators = [
            "http:", "https:", "file:", "ftp:", "//",
            "javascript:", "vbscript:", "data:text/html",
            "data:application/xhtml", "data:image/svg"
        ]
        return directIndicators.contains(where: { decodedCompact.contains($0) })
    }

    private static func stripUnsafeLinkAttributes(in input: String) -> String {
        let ns = input as NSString
        let matches = linkAttributeRegex.matches(in: input, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return input }

        let result = NSMutableString(string: input)
        for match in matches.reversed() {
            let rawValue = capturedAttributeValue(from: match, in: input)
            if !isSafeAttributeLinkValue(rawValue) {
                result.replaceCharacters(in: match.range, with: "")
            }
        }
        return result as String
    }

    private static func capturedAttributeValue(from match: NSTextCheckingResult, in source: String) -> String {
        for groupIndex in 1...3 {
            let groupRange = match.range(at: groupIndex)
            if groupRange.location != NSNotFound,
               let swiftRange = Range(groupRange, in: source) {
                return String(source[swiftRange])
            }
        }
        return ""
    }

    private static func isSafeAttributeLinkValue(_ rawValue: String) -> Bool {
        // Reject entity-encoded scheme smuggling like `java&#x09;script:` or `javascript&colon;` before checking prefixes.
        let decoded = decodeEntities(rawValue)
        let compact = decoded.unicodeScalars
            .filter { $0.value > 0x20 && $0.value != 0x7F }
            .map(String.init)
            .joined()
        guard !compact.isEmpty else { return false }
        if isValidLocalFragmentID(compact) {
            return true
        }
        let lower = compact.lowercased()
        let allowedDataPrefixes = [
            "data:image/png;base64,",
            "data:image/jpeg;base64,",
            "data:image/webp;base64,"
        ]
        for prefix in allowedDataPrefixes where lower.hasPrefix(prefix) {
            let payload = compact.dropFirst(prefix.count)
            guard !payload.isEmpty else { return false }
            let isValidBase64 = payload.utf8.allSatisfy { b in
                (b >= 0x41 && b <= 0x5A)      // A-Z
                    || (b >= 0x61 && b <= 0x7A) // a-z
                    || (b >= 0x30 && b <= 0x39) // 0-9
                    || b == 0x2B || b == 0x2F || b == 0x3D // + / =
            }
            return isValidBase64
        }
        return false
    }

    private static func decodeEntities(_ value: String) -> String {
        guard value.contains("&") else { return value }
        var current = value
        let namedMap: [(String, String)] = [
            ("&colon;", ":"),
            ("&tab;", "\t"),
            ("&newline;", "\n"),
            ("&sol;", "/"),
            ("&bsol;", "\\"),
            ("&num;", "#")
        ]
        for (entity, replacement) in namedMap {
            current = current.replacingOccurrences(of: entity, with: replacement, options: [.caseInsensitive])
        }
        guard current.contains("&#") else {
            return current
        }
        let ns = current as NSString
        let matches = numericEntityRegex.matches(in: current, range: NSRange(location: 0, length: ns.length))
        let result = NSMutableString(string: current)
        for match in matches.reversed() {
            let scalarVal: UInt32?
            if match.range(at: 1).location != NSNotFound {
                scalarVal = UInt32(ns.substring(with: match.range(at: 1)), radix: 16)
            } else if match.range(at: 2).location != NSNotFound {
                scalarVal = UInt32(ns.substring(with: match.range(at: 2)), radix: 10)
            } else {
                scalarVal = nil
            }
            if let scalarVal, let scalar = UnicodeScalar(scalarVal) {
                result.replaceCharacters(in: match.range, with: String(scalar))
            }
        }
        return result as String
    }
}

// MARK: - Hardened Offline WebKit SVG Rasterizer

/// Renders sanitized SVG documents into crisp `1024x1024` PNG data using an ephemeral,
/// JavaScript-disabled, link-preview-disabled, timeout-bounded offline `WKWebView`
/// that blocks all non-`about:blank` navigations.
public enum ZDRSVGRasterizer: Sendable {
    public static let defaultSize = 1024
    public static let defaultTimeoutSeconds: TimeInterval = 12.0

    /// Strictly permits ONLY the initial `about:blank` HTML document load.
    public static func shouldAllowNavigation(url: URL?) -> Bool {
        guard let absolute = url?.absoluteString.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() else {
            return false
        }
        return absolute == "about:blank"
    }

    /// Builds a strict Content-Security-Policy HTML wrapper around a sanitized SVG document.
    public static func buildHTMLDocument(for sanitizedSVG: String) -> String {
        """
        <!DOCTYPE html>
        <html>
        <head>
        <meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; img-src data:; font-src 'none'; script-src 'none'; connect-src 'none'; frame-src 'none'; object-src 'none'; media-src 'none'; child-src 'none'; base-uri 'none'; form-action 'none';">
        <style>
        html, body { margin: 0; padding: 0; width: 100%; height: 100%; overflow: hidden; background: #ffffff; }
        svg { display: block; width: 100vw; height: 100vh; }
        </style>
        </head>
        <body>\(sanitizedSVG)</body>
        </html>
        """
    }

    /// Rasterizes an SVG document into crisp `size x size` PNG bytes with a strict wall-clock timeout
    /// and full `Task` cancellation teardown. Runs sanitization, CoreGraphics normalization, and PNG
    /// encoding off `@MainActor` (`P1.2`), keeping only WebKit load/snapshot on `@MainActor`.
    public static func rasterize(
        svg: String,
        size: Int = ZDRSVGRasterizer.defaultSize,
        timeoutSeconds: TimeInterval = ZDRSVGRasterizer.defaultTimeoutSeconds,
        alreadySanitized: Bool = false
    ) async throws -> Data {
        try Task.checkCancellation()
        let sanitized: String
        if alreadySanitized {
            let trimmed = svg.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty,
                  trimmed.utf8.count <= ZDRSVGSanitizer.maxSVGBytes,
                  trimmed.lowercased().hasPrefix("<svg"),
                  trimmed.lowercased().hasSuffix("</svg>") else {
                throw ZDRImageGenerationError.creationFailed
            }
            sanitized = trimmed
        } else {
            let sanitizedResult: String? = await Task.detached(priority: .userInitiated) {
                ZDRSVGSanitizer.sanitize(svg)
            }.value
            guard let resolved = sanitizedResult else {
                throw ZDRImageGenerationError.creationFailed
            }
            sanitized = resolved
        }

        let targetSize = max(64, min(size, 2048))
        let totalBudget = max(0.05, timeoutSeconds)

        #if canImport(WebKit) && canImport(UIKit)
        try Task.checkCancellation()

        let cgImage = try await captureWebViewSnapshotOnMainActor(
            sanitizedSVG: sanitized,
            targetSize: targetSize,
            totalBudget: totalBudget
        )

        try Task.checkCancellation()

        // Normalize and encode PNG off `@MainActor` so the main thread never stalls on 1024x1024 redraw/encode.
        return try await Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            let normalized = normalizeCGImage(cgImage, targetSize: targetSize)
            try Task.checkCancellation()
            return try ZDRCloudImageGenerator.encodePNG(from: normalized)
        }.value
        #else
        throw ZDRImageGenerationError.unavailableOnDevice
        #endif
    }

    #if canImport(WebKit) && canImport(UIKit)
    @MainActor
    private static func captureWebViewSnapshotOnMainActor(
        sanitizedSVG: String,
        targetSize: Int,
        totalBudget: TimeInterval
    ) async throws -> CGImage {
        try Task.checkCancellation()

        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        config.suppressesIncrementalRendering = true
        config.mediaTypesRequiringUserActionForPlayback = .all
        config.allowsInlineMediaPlayback = false
        config.allowsPictureInPictureMediaPlayback = false

        let webView = WKWebView(
            frame: CGRect(x: 0, y: 0, width: targetSize, height: targetSize),
            configuration: config
        )
        webView.isOpaque = true
        webView.backgroundColor = .white
        webView.scrollView.isScrollEnabled = false
        webView.allowsLinkPreview = false
        webView.allowsBackForwardNavigationGestures = false

        let bridge = NavigationBridge()
        webView.navigationDelegate = bridge
        defer {
            bridge.cancel()
            webView.stopLoading()
            webView.navigationDelegate = nil
            webView.loadHTMLString("", baseURL: nil)
        }

        let startedAt = ContinuousClock.now
        let html = buildHTMLDocument(for: sanitizedSVG)
        try await withWebViewCancellation(webView: webView, bridge: bridge) {
            try await bridge.load(html: html, in: webView, timeoutSeconds: totalBudget)
        }

        try Task.checkCancellation()

        let elapsed = ContinuousClock.now - startedAt
        let elapsedSeconds = Double(elapsed.components.seconds)
            + Double(elapsed.components.attoseconds) / 1e18
        let remainingBudget = totalBudget - elapsedSeconds
        guard remainingBudget > 0.01 else {
            throw ZDRImageGenerationError.creationFailed
        }

        let snapshotConfig = WKSnapshotConfiguration()
        snapshotConfig.rect = CGRect(x: 0, y: 0, width: targetSize, height: targetSize)
        snapshotConfig.snapshotWidth = NSNumber(value: targetSize)

        let snapshotBridge = SnapshotBridge()
        let image = try await withWebViewCancellation(webView: webView, bridge: snapshotBridge) {
            try await snapshotBridge.takeSnapshot(
                in: webView,
                configuration: snapshotConfig,
                timeoutSeconds: remainingBudget
            )
        }

        try Task.checkCancellation()

        guard let cgImage = image.cgImage else {
            throw ZDRImageGenerationError.encodingFailed
        }
        return cgImage
    }

    @MainActor
    internal protocol WebViewCancellableBridge: AnyObject, Sendable {
        func cancel()
    }

    @MainActor
    internal static func withWebViewCancellation<T>(
        webView: WKWebView,
        bridge: any WebViewCancellableBridge,
        operation: () async throws -> T
    ) async throws -> T {
        try await withTaskCancellationHandler {
            try await operation()
        } onCancel: {
            Task { @MainActor in
                bridge.cancel()
                webView.stopLoading()
            }
        }
    }
    #endif

    internal static func normalizeCGImage(_ image: CGImage, targetSize: Int) -> CGImage {
        if image.width == targetSize && image.height == targetSize {
            return image
        }
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(
                  data: nil,
                  width: targetSize,
                  height: targetSize,
                  bitsPerComponent: 8,
                  bytesPerRow: 0,
                  space: colorSpace,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else {
            return image
        }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: targetSize, height: targetSize))
        return ctx.makeImage() ?? image
    }

    #if canImport(WebKit) && canImport(UIKit)
    @MainActor
    internal final class NavigationBridge: NSObject, WKNavigationDelegate, WebViewCancellableBridge {
        private var continuation: CheckedContinuation<Void, Error>?
        private var timeoutTask: Task<Void, Never>?
        private var terminalResult: Result<Void, Error>?

        func load(
            html: String,
            in webView: WKWebView,
            timeoutSeconds: TimeInterval = ZDRSVGRasterizer.defaultTimeoutSeconds
        ) async throws {
            let timeoutNs = UInt64(max(0.05, timeoutSeconds) * 1_000_000_000)
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                if let earlyResult = self.terminalResult {
                    cont.resume(with: earlyResult)
                    return
                }
                self.continuation = cont
                self.timeoutTask = Task { @MainActor [weak self, weak webView] in
                    do {
                        try await Task.sleep(nanoseconds: timeoutNs)
                    } catch {
                        return
                    }
                    webView?.stopLoading()
                    self?.timeout()
                }
                webView.loadHTMLString(html, baseURL: nil)
            }
        }

        func cancel() {
            resume(with: .failure(CancellationError()))
        }

        func timeout() {
            resume(with: .failure(ZDRImageGenerationError.creationFailed))
        }

        private func resume(with result: Result<Void, Error>) {
            guard terminalResult == nil else { return }
            terminalResult = result
            timeoutTask?.cancel()
            timeoutTask = nil
            let cont = continuation
            continuation = nil
            cont?.resume(with: result)
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void
        ) {
            let isMainFrame = navigationAction.targetFrame?.isMainFrame ?? true
            if isMainFrame && ZDRSVGRasterizer.shouldAllowNavigation(url: navigationAction.request.url) {
                decisionHandler(.allow)
            } else {
                decisionHandler(.cancel)
            }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            resume(with: .success(()))
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            resume(with: .failure(ZDRImageGenerationError.encodingFailed))
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            resume(with: .failure(ZDRImageGenerationError.encodingFailed))
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            resume(with: .failure(ZDRImageGenerationError.encodingFailed))
        }
    }

    @MainActor
    internal final class SnapshotBridge: WebViewCancellableBridge {
        private var continuation: CheckedContinuation<UIImage, Error>?
        private var timeoutTask: Task<Void, Never>?
        private var terminalResult: Result<UIImage, Error>?

        func takeSnapshot(
            in webView: WKWebView,
            configuration: WKSnapshotConfiguration,
            timeoutSeconds: TimeInterval
        ) async throws -> UIImage {
            let timeoutNs = UInt64(max(0.05, timeoutSeconds) * 1_000_000_000)
            return try await withCheckedThrowingContinuation { (cont: CheckedContinuation<UIImage, Error>) in
                if let earlyResult = self.terminalResult {
                    cont.resume(with: earlyResult)
                    return
                }
                self.continuation = cont
                self.timeoutTask = Task { @MainActor [weak self, weak webView] in
                    do {
                        try await Task.sleep(nanoseconds: timeoutNs)
                    } catch {
                        return
                    }
                    webView?.stopLoading()
                    self?.timeout()
                }
                webView.takeSnapshot(with: configuration) { [weak self] image, error in
                    Task { @MainActor in
                        if let image {
                            self?.resume(with: .success(image))
                        } else if error is CancellationError {
                            self?.resume(with: .failure(CancellationError()))
                        } else {
                            self?.resume(with: .failure(ZDRImageGenerationError.encodingFailed))
                        }
                    }
                }
            }
        }

        func cancel() {
            resume(with: .failure(CancellationError()))
        }

        func timeout() {
            resume(with: .failure(ZDRImageGenerationError.creationFailed))
        }

        private func resume(with result: Result<UIImage, Error>) {
            guard terminalResult == nil else { return }
            terminalResult = result
            timeoutTask?.cancel()
            timeoutTask = nil
            let cont = continuation
            continuation = nil
            cont?.resume(with: result)
        }
    }
    #endif
}

// MARK: - Dual-Path ZDR.sh Cloud Image Generator

public protocol ZDRImageGenerating: Sendable {
    func generatePNG(prompt: String, style: ZDRImageStyle) async throws -> Data
}

/// Backwards-compatible protocol alias preserved for existing callers and tests.
public typealias OnDeviceImageGenerating = ZDRImageGenerating

/// Backwards-compatible type alias preserved for existing callers and tests.
public typealias OnDeviceImageGenerator = ZDRCloudImageGenerator

/// Zero-retention ZDR.sh Cloud picture generator with automatic dual-path routing:
/// - Path 1: Native `POST https://api.zdr.sh/v1/images/generations` when a ZDR.sh image model is available.
/// - Path 2: Live ZDR.sh Cloud model SVG synthesis via `POST https://api.zdr.sh/v1/chat/completions`,
///           strictly sanitized via `ZDRSVGSanitizer` and rasterized offline via `ZDRSVGRasterizer`.
public struct ZDRCloudImageGenerator: ZDRImageGenerating, Sendable {
    public typealias ModelSelectionProvider = @Sendable () async -> (chatModelID: String, imageModelID: String?)
    public typealias SVGRasterizer = @Sendable (_ sanitizedSVG: String, _ size: Int) async throws -> Data

    private let transport: ZDRCloudTransport?
    private let modelSelectionProvider: ModelSelectionProvider
    private let svgRasterizer: SVGRasterizer
    private let imageSize: Int

    public static func defaultModelSelection() async -> (chatModelID: String, imageModelID: String?) {
        (ZDRModelCatalog.defaultModelID, nil)
    }

    public static func defaultSVGRasterizer(svg: String, size: Int) async throws -> Data {
        try await ZDRSVGRasterizer.rasterize(svg: svg, size: size, alreadySanitized: true)
    }

    /// Default unauthenticated initializer. Requests require a signed-in ZDR.sh Cloud transport.
    public init() {
        self.transport = nil
        self.modelSelectionProvider = Self.defaultModelSelection
        self.svgRasterizer = Self.defaultSVGRasterizer
        self.imageSize = ZDRSVGRasterizer.defaultSize
    }

    public init(
        transport: ZDRCloudTransport,
        modelSelectionProvider: @escaping ModelSelectionProvider = ZDRCloudImageGenerator.defaultModelSelection,
        svgRasterizer: @escaping SVGRasterizer = ZDRCloudImageGenerator.defaultSVGRasterizer,
        imageSize: Int = ZDRSVGRasterizer.defaultSize
    ) {
        self.transport = transport
        self.modelSelectionProvider = modelSelectionProvider
        self.svgRasterizer = svgRasterizer
        self.imageSize = max(64, min(imageSize, 2048))
    }

    public func generatePNG(prompt: String, style: ZDRImageStyle) async throws -> Data {
        let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw ZDRImageGenerationError.emptyPrompt
        }
        guard let transport else {
            throw ZDRImageGenerationError.signInRequired
        }

        try Task.checkCancellation()
        let selection = await modelSelectionProvider()

        // Path 1: Native ZDR.sh /v1/images/generations when a model advertises image output.
        if let imageModelID = selection.imageModelID?.trimmingCharacters(in: .whitespacesAndNewlines),
           !imageModelID.isEmpty {
            do {
                let imageBytes = try await transport.generateCloudImage(
                    prompt: trimmed,
                    style: style,
                    modelID: imageModelID,
                    size: "\(imageSize)x\(imageSize)"
                )
                try Task.checkCancellation()
                return imageBytes
            } catch ZDRTransportError.imageEndpointUnserved {
                // Dedicated image endpoint returned 404; seamlessly fall through to Path 2.
            }
        }

        // Path 2: Live ZDR.sh Cloud model SVG synthesis -> ZDRSVGSanitizer -> ZDRSVGRasterizer.
        try Task.checkCancellation()
        let sanitizedSVG = try await transport.generateCloudVectorSVG(
            prompt: trimmed,
            style: style,
            modelID: selection.chatModelID
        )
        try Task.checkCancellation()
        let pngData = try await svgRasterizer(sanitizedSVG, imageSize)
        guard !pngData.isEmpty else {
            throw ZDRImageGenerationError.encodingFailed
        }
        return pngData
    }

    public static func encodePNG(from cgImage: CGImage) throws -> Data {
        let mutableData = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            mutableData as CFMutableData,
            UTType.png.identifier as CFString,
            1,
            nil
        ) else {
            throw ZDRImageGenerationError.encodingFailed
        }
        CGImageDestinationAddImage(destination, cgImage, nil)
        guard CGImageDestinationFinalize(destination) else {
            throw ZDRImageGenerationError.encodingFailed
        }
        return mutableData as Data
    }

    private static let cachedDefaultSampleLandscapePNG: Data = renderSampleArchitecturalLandscapePNG(size: 768)

    /// Deterministically renders a crisp architectural twilight landscape PNG in code
    /// for Simulator visual QA fixtures (zero external network assets).
    public static func makeSampleArchitecturalLandscapePNG(size: Int = 768) -> Data {
        if size == 768 {
            return cachedDefaultSampleLandscapePNG
        }
        return renderSampleArchitecturalLandscapePNG(size: size)
    }

    private static func renderSampleArchitecturalLandscapePNG(size: Int) -> Data {
        let dim = max(size, 64)
        let w = CGFloat(dim)
        let h = CGFloat(dim)
        let colorSpace = CGColorSpaceCreateDeviceRGB()

        guard let ctx = CGContext(
            data: nil,
            width: dim,
            height: dim,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return Data()
        }

        // Flip to standard top-down coordinates for cleaner composition.
        ctx.translateBy(x: 0, y: h)
        ctx.scaleBy(x: 1, y: -1)

        // 1. Atmospheric twilight sky in smooth warm-slate to apricot horizon bands.
        let skyBands = 48
        let horizonY = h * 0.62
        for i in 0..<skyBands {
            let t = CGFloat(i) / CGFloat(skyBands - 1)
            let r = 0.08 + 0.56 * pow(t, 1.55)
            let g = 0.10 + 0.34 * pow(t, 1.45)
            let b = 0.16 + 0.16 * pow(t, 1.15)
            ctx.setFillColor(red: r, green: g, blue: b, alpha: 1.0)
            let bandY = (CGFloat(i) / CGFloat(skyBands)) * horizonY
            let bandH = (horizonY / CGFloat(skyBands)) + 1.5
            ctx.fill(CGRect(x: 0, y: bandY, width: w, height: bandH))
        }

        // 2. Calm low evening sun disc with subtle atmospheric halo rings.
        let sunCenter = CGPoint(x: w * 0.70, y: h * 0.34)
        let haloRadii: [(CGFloat, CGFloat)] = [
            (w * 0.22, 0.06),
            (w * 0.15, 0.10),
            (w * 0.10, 0.18)
        ]
        for (radius, alpha) in haloRadii {
            ctx.setFillColor(red: 0.98, green: 0.82, blue: 0.64, alpha: alpha)
            ctx.fillEllipse(in: CGRect(
                x: sunCenter.x - radius,
                y: sunCenter.y - radius,
                width: radius * 2,
                height: radius * 2
            ))
        }
        let sunR = w * 0.062
        ctx.setFillColor(red: 0.99, green: 0.90, blue: 0.77, alpha: 0.96)
        ctx.fillEllipse(in: CGRect(x: sunCenter.x - sunR, y: sunCenter.y - sunR, width: sunR * 2, height: sunR * 2))

        // 3. Layered distant mountain ridges.
        func drawRidge(points: [(CGFloat, CGFloat)], color: (CGFloat, CGFloat, CGFloat, CGFloat)) {
            ctx.beginPath()
            ctx.move(to: CGPoint(x: 0, y: horizonY + 4))
            for (px, py) in points {
                ctx.addLine(to: CGPoint(x: w * px, y: h * py))
            }
            ctx.addLine(to: CGPoint(x: w, y: horizonY + 4))
            ctx.closePath()
            ctx.setFillColor(red: color.0, green: color.1, blue: color.2, alpha: color.3)
            ctx.fillPath()
        }

        drawRidge(
            points: [(0.0, 0.48), (0.16, 0.40), (0.31, 0.45), (0.48, 0.35), (0.64, 0.43), (0.83, 0.38), (1.0, 0.44)],
            color: (0.20, 0.21, 0.27, 0.88)
        )
        drawRidge(
            points: [(0.0, 0.54), (0.18, 0.47), (0.38, 0.53), (0.58, 0.46), (0.78, 0.51), (1.0, 0.48)],
            color: (0.12, 0.14, 0.19, 0.96)
        )

        // 4. Reflecting mountain lake below horizon.
        let waterH = h - horizonY
        let waterBands = 40
        for i in 0..<waterBands {
            let t = CGFloat(i) / CGFloat(waterBands - 1)
            let r = 0.24 - 0.18 * pow(t, 0.85)
            let g = 0.19 - 0.12 * pow(t, 0.85)
            let b = 0.20 - 0.08 * pow(t, 0.9)
            ctx.setFillColor(red: r, green: g, blue: b, alpha: 1.0)
            let y = horizonY + (CGFloat(i) / CGFloat(waterBands)) * waterH
            ctx.fill(CGRect(x: 0, y: y, width: w, height: (waterH / CGFloat(waterBands)) + 1.5))
        }

        // Crisp sun reflection shimmer strokes on the water.
        for i in 0..<18 {
            let t = CGFloat(i) / 18.0
            let ry = horizonY + 12 + t * waterH * 0.72
            let rw = w * (0.14 - t * 0.06) * (i % 2 == 0 ? 1.0 : 0.68)
            let rx = sunCenter.x - rw * 0.5 + (i % 3 == 0 ? 6 : -4)
            ctx.setFillColor(red: 0.98, green: 0.84, blue: 0.66, alpha: max(0.06, 0.34 - t * 0.26))
            ctx.fill(CGRect(x: rx, y: ry, width: rw, height: 2.5))
        }

        // 5. Cantilevered glass-and-timber architectural pavilion on a stone pier.
        let pierY = horizonY - h * 0.015
        let pierRect = CGRect(x: w * 0.14, y: pierY, width: w * 0.50, height: h * 0.028)
        ctx.setFillColor(red: 0.08, green: 0.09, blue: 0.12, alpha: 1.0)
        ctx.fill(pierRect)

        // Warm interior glow behind floor-to-ceiling pavilion glass.
        let glassRect = CGRect(x: w * 0.20, y: pierY - h * 0.115, width: w * 0.38, height: h * 0.115)
        ctx.setFillColor(red: 0.95, green: 0.74, blue: 0.45, alpha: 0.92)
        ctx.fill(glassRect)

        // Subtle interior timber wall shadow depth.
        ctx.setFillColor(red: 0.78, green: 0.52, blue: 0.28, alpha: 0.55)
        ctx.fill(CGRect(x: glassRect.minX, y: glassRect.minY, width: glassRect.width, height: glassRect.height * 0.24))

        // Crisp cantilevered architectural flat roof plane.
        let roofRect = CGRect(x: w * 0.15, y: glassRect.minY - h * 0.024, width: w * 0.49, height: h * 0.026)
        ctx.setFillColor(red: 0.06, green: 0.07, blue: 0.09, alpha: 1.0)
        ctx.fill(roofRect)

        // Slender vertical structural steel mullions.
        let mullionFractions: [CGFloat] = [0.20, 0.295, 0.39, 0.485, 0.58]
        ctx.setFillColor(red: 0.07, green: 0.08, blue: 0.10, alpha: 1.0)
        for frac in mullionFractions {
            ctx.fill(CGRect(x: w * frac - 2.5, y: glassRect.minY, width: 5, height: glassRect.height))
        }

        // Warm reflected pavilion light columns in the calm lake below.
        for i in 0..<14 {
            let t = CGFloat(i) / 14.0
            let ry = pierY + pierRect.height + 6 + t * h * 0.18
            ctx.setFillColor(red: 0.95, green: 0.72, blue: 0.44, alpha: max(0.04, 0.32 - t * 0.26))
            ctx.fill(CGRect(
                x: glassRect.minX + 6,
                y: ry,
                width: glassRect.width - 12,
                height: 3.5
            ))
        }

        // Quiet minimalist framing shoreline silhouette in foreground corners.
        ctx.setFillColor(red: 0.05, green: 0.06, blue: 0.08, alpha: 1.0)
        ctx.beginPath()
        ctx.move(to: CGPoint(x: 0, y: h * 0.88))
        ctx.addLine(to: CGPoint(x: w * 0.26, y: h * 0.94))
        ctx.addLine(to: CGPoint(x: w * 0.36, y: h))
        ctx.addLine(to: CGPoint(x: 0, y: h))
        ctx.closePath()
        ctx.fillPath()

        guard let cgImage = ctx.makeImage(),
              let png = try? encodePNG(from: cgImage) else {
            return Data()
        }
        return png
    }
}
