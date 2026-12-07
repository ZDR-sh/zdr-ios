import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
#if canImport(ImagePlayground)
import ImagePlayground
#endif

// MARK: - On-Device Picture Creation & Vision Photo Models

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
    public var pngData: Data?
    public var isGenerating: Bool
    public var errorMessage: String?
    public var createdAt: Date
    public var generationDurationSeconds: Int?

    private enum CodingKeys: String, CodingKey {
        case id
        case prompt
        case style
        case pngData
        case isGenerating
        case errorMessage
        case createdAt
        case generationDurationSeconds
    }

    public init(
        id: String = UUID().uuidString.lowercased(),
        prompt: String,
        style: ZDRImageStyle = .illustration,
        pngData: Data? = nil,
        isGenerating: Bool = false,
        errorMessage: String? = nil,
        createdAt: Date = Date(),
        generationDurationSeconds: Int? = nil
    ) {
        self.id = id
        self.prompt = prompt
        self.style = style
        self.pngData = pngData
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
        self.pngData = try container.decodeIfPresent(Data.self, forKey: .pngData)
        self.isGenerating = try container.decodeIfPresent(Bool.self, forKey: .isGenerating) ?? false
        self.errorMessage = try container.decodeIfPresent(String.self, forKey: .errorMessage)
        self.createdAt = try container.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
        self.generationDurationSeconds = try container.decodeIfPresent(Int.self, forKey: .generationDurationSeconds)
    }
}

public struct AttachedPhotoItem: Identifiable, Codable, Sendable, Equatable {
    public static let maxJPEGBytes = 512 * 1024 // 512 KiB

    public let id: String
    public var filename: String
    public var jpegData: Data

    public init(
        id: String = UUID().uuidString.lowercased(),
        filename: String,
        jpegData: Data
    ) {
        self.id = id
        self.filename = filename
        self.jpegData = jpegData
    }

    /// Data URL (`data:image/jpeg;base64,...`) formatted for OpenAI-compatible vision requests.
    public var dataURL: String {
        "data:image/jpeg;base64,\(jpegData.base64EncodedString())"
    }

    /// Ensures image bytes fit within `maxBytes` (default 512 KiB), re-encoding and scaling via CoreGraphics if needed.
    public static func boundedJPEGData(
        from rawData: Data,
        maxBytes: Int = AttachedPhotoItem.maxJPEGBytes
    ) -> Data? {
        guard !rawData.isEmpty else { return nil }
        if rawData.count <= maxBytes {
            return rawData
        }
        guard let source = CGImageSourceCreateWithData(rawData as CFData, nil),
              let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            return nil
        }

        let maxDimensions: [CGFloat] = [1600, 1280, 960, 720, 512]
        let qualities: [CGFloat] = [0.80, 0.65, 0.50, 0.38]

        for maxDim in maxDimensions {
            let candidateImage = scaledImage(cgImage, maxDimension: maxDim)
            for quality in qualities {
                if let encoded = encodeJPEG(candidateImage, quality: quality),
                   encoded.count <= maxBytes {
                    return encoded
                }
            }
        }
        return nil
    }

    private static func scaledImage(_ image: CGImage, maxDimension: CGFloat) -> CGImage {
        let width = CGFloat(image.width)
        let height = CGFloat(image.height)
        let longest = max(width, height)
        guard longest > maxDimension, longest > 0 else { return image }

        let scale = maxDimension / longest
        let targetW = max(1, Int((width * scale).rounded()))
        let targetH = max(1, Int((height * scale).rounded()))

        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(
                  data: nil,
                  width: targetW,
                  height: targetH,
                  bitsPerComponent: 8,
                  bytesPerRow: 0,
                  space: colorSpace,
                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
              ) else {
            return image
        }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: targetW, height: targetH))
        return ctx.makeImage() ?? image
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
        case .unavailableOnDevice:
            return "On-device picture creation requires Apple Intelligence enabled in iPhone Settings."
        case .cancelled:
            return "Picture creation was canceled."
        case .unsupportedLanguage:
            return "Picture creation does not yet support this language. Try describing it in English."
        case .backgroundForbidden:
            return "Keep ZDR open while your picture is being created."
        case .unsupportedPromptContent:
            return "This description could not be rendered on device. Try a simpler scene."
        case .encodingFailed:
            return "Could not prepare the generated picture."
        case .creationFailed:
            return "Could not create this picture right now. Try adjusting your prompt."
        }
    }
}

// MARK: - Zero-Retention On-Device Image Creator

public protocol OnDeviceImageGenerating: Sendable {
    func generatePNG(prompt: String, style: ZDRImageStyle) async throws -> Data
}

/// Zero-retention on-device picture generator powered by Apple's `ImagePlayground.ImageCreator`.
/// Prompts and rendered pixels never leave the device.
public struct OnDeviceImageGenerator: OnDeviceImageGenerating, Sendable {
    public init() {}

    public func generatePNG(prompt: String, style: ZDRImageStyle) async throws -> Data {
        let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw ZDRImageGenerationError.emptyPrompt
        }

        #if canImport(ImagePlayground)
        do {
            let creator = try await ImageCreator()
            let mappedStyle = Self.mapStyle(style)
            let resolvedStyle = creator.availableStyles.contains(mappedStyle)
                ? mappedStyle
                : (creator.availableStyles.first ?? mappedStyle)

            for try await created in creator.images(for: [.text(trimmed)], style: resolvedStyle, limit: 1) {
                try Task.checkCancellation()
                return try Self.encodePNG(from: created.cgImage)
            }
            throw ZDRImageGenerationError.creationFailed
        } catch is CancellationError {
            throw CancellationError()
        } catch let err as ZDRImageGenerationError {
            throw err
        } catch let err as ImageCreator.Error {
            throw Self.mapCreatorError(err)
        } catch {
            throw ZDRImageGenerationError.creationFailed
        }
        #else
        throw ZDRImageGenerationError.unavailableOnDevice
        #endif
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

    #if canImport(ImagePlayground)
    internal static func mapStyle(_ style: ZDRImageStyle) -> ImagePlaygroundStyle {
        switch style {
        case .illustration: return .illustration
        case .animation: return .animation
        case .sketch: return .sketch
        }
    }

    internal static func mapCreatorError(_ error: ImageCreator.Error) -> ZDRImageGenerationError {
        switch error {
        case .notSupported, .unavailable:
            return .unavailableOnDevice
        case .creationCancelled:
            return .cancelled
        case .unsupportedLanguage:
            return .unsupportedLanguage
        case .backgroundCreationForbidden:
            return .backgroundForbidden
        case .faceInImageTooSmall, .unsupportedInputImage, .conceptsRequirePersonIdentity:
            return .unsupportedPromptContent
        case .creationFailed:
            return .creationFailed
        @unknown default:
            return .creationFailed
        }
    }
    #endif

    /// Deterministically renders a crisp architectural twilight landscape PNG in code
    /// for Simulator visual QA fixtures (zero external network assets).
    public static func makeSampleArchitecturalLandscapePNG(size: Int = 768) -> Data {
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
