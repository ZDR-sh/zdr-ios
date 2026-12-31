import Foundation
import Testing
@testable import ZDRProtocol
import ZDRCrypto

private final class StubImageGenerator: OnDeviceImageGenerating, @unchecked Sendable {
    private let lock = NSLock()
    private var handler: @Sendable (String, ZDRImageStyle) async throws -> Data
    private var invocations: [(prompt: String, style: ZDRImageStyle)] = []

    init(handler: @escaping @Sendable (String, ZDRImageStyle) async throws -> Data) {
        self.handler = handler
    }

    func generatePNG(prompt: String, style: ZDRImageStyle) async throws -> Data {
        lock.withLock { invocations.append((prompt, style)) }
        return try await handler(prompt, style)
    }

    var calls: [(prompt: String, style: ZDRImageStyle)] {
        lock.withLock { invocations }
    }
}

private final class CapturedBodyBox: @unchecked Sendable {
    private let lock = NSLock()
    private var data: Data?

    func set(_ newData: Data?) {
        lock.withLock { data = newData }
    }

    var value: Data? {
        lock.withLock { data }
    }
}

private final class VisionMockRegistry: @unchecked Sendable {
    typealias Handler = @Sendable (URLRequest) throws -> (HTTPURLResponse, Data)
    private let lock = NSLock()
    private var handlers: [String: Handler] = [:]

    func register(host: String, handler: @escaping Handler) {
        lock.withLock { handlers[host] = handler }
    }

    func unregister(host: String) {
        _ = lock.withLock { handlers.removeValue(forKey: host) }
    }

    func handler(for host: String) -> Handler? {
        lock.withLock { handlers[host] }
    }
}

private final class VisionMockURLProtocol: URLProtocol, @unchecked Sendable {
    private static let registry = VisionMockRegistry()

    static func register(host: String, handler: @escaping VisionMockRegistry.Handler) {
        registry.register(host: host, handler: handler)
    }

    static func unregister(host: String) {
        registry.unregister(host: host)
    }

    override class func canInit(with request: URLRequest) -> Bool {
        guard let host = request.url?.host else { return false }
        return registry.handler(for: host) != nil
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        guard let host = request.url?.host,
              let handler = Self.registry.handler(for: host) else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotFindHost))
            return
        }
        do {
            let (resp, data) = try handler(request)
            client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
            if !data.isEmpty {
                client?.urlProtocol(self, didLoad: data)
            }
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

private func readRequestBody(_ request: URLRequest) -> Data? {
    if let body = request.httpBody {
        return body
    }
    guard let stream = request.httpBodyStream else { return nil }
    stream.open()
    defer { stream.close() }
    var out = Data()
    var buffer = [UInt8](repeating: 0, count: 4096)
    while stream.hasBytesAvailable {
        let count = stream.read(&buffer, maxLength: buffer.count)
        if count <= 0 { break }
        out.append(buffer, count: count)
    }
    return out
}

@Suite("Multimodal Vision, On-Device Picture Creation & Default Vault Policy")
struct MultimodalAndImageGenerationTests {

    @Test("SessionHistoryPolicy posture summaries are crisp plain English with zero jargon or em dashes")
    func sessionHistoryPolicyCopyCompliance() {
        #expect(SessionHistoryPolicy.encryptedOnDevice.postureSummary == "Encrypted on this device")
        #expect(SessionHistoryPolicy.autoBurn24Hours.postureSummary == "Auto-burns after 24 hours")
        #expect(SessionHistoryPolicy.ephemeralRAMOnly.postureSummary == "Temporary · Cleared on quit")

        let banned = ["ml-kem", "ml-dsa", "x25519", "chacha", "hkdf", "pqc", "post-quantum", "—", "→"]
        for policy in SessionHistoryPolicy.allCases {
            let combined = (policy.displayName + " " + policy.postureSummary).lowercased()
            for term in banned {
                #expect(!combined.contains(term), "Banned term '\(term)' in \(policy)")
            }
        }
    }

    @Test("ZDRImageStyle display names and SF Symbols match specification")
    func imageStyleMetadata() {
        #expect(ZDRImageStyle.allCases == [.illustration, .animation, .sketch])
        #expect(ZDRImageStyle.illustration.displayName == "Illustration")
        #expect(ZDRImageStyle.illustration.sfSymbolName == "paintbrush")
        #expect(ZDRImageStyle.animation.displayName == "Animation")
        #expect(ZDRImageStyle.animation.sfSymbolName == "sparkles")
        #expect(ZDRImageStyle.sketch.displayName == "Sketch")
        #expect(ZDRImageStyle.sketch.sfSymbolName == "pencil.tip")
    }

    @Test("ChatMessage decodes legacy Build 4 JSON seamlessly without generatedImages or attachedPhotos keys")
    func backwardsCompatibleChatMessageDecoding() throws {
        let legacyJSON = """
        {
          "id": "legacy-msg-1",
          "role": "assistant",
          "text": "Saved before image support existed.",
          "attachments": ["notes.txt"],
          "toolCalls": [],
          "modelID": "deepseek-v4.1-flash",
          "isStreaming": false,
          "zdrVerified": true,
          "timestamp": 1700000000
        }
        """
        let decoded = try JSONDecoder().decode(ChatMessage.self, from: Data(legacyJSON.utf8))
        #expect(decoded.id == "legacy-msg-1")
        #expect(decoded.text == "Saved before image support existed.")
        #expect(decoded.attachments == ["notes.txt"])
        #expect(decoded.generatedImages.isEmpty)
        #expect(decoded.attachedPhotos.isEmpty)
    }

    @Test("ZDRCloudTransport.buildChatBody encodes OpenAI multimodal content arrays when imageDataURLs is non-empty")
    func cloudTransportMultimodalVisionEncoding() throws {
        let dataURL = "data:image/jpeg;base64,/9j/4AAQSkZJRg=="
        let req = CloudChatRequest(
            model: "deepseek-dgx",
            messages: [
                CloudChatMessage(role: .user, content: "Plain text turn"),
                CloudChatMessage(role: .assistant, content: "Got it."),
                CloudChatMessage(
                    role: .user,
                    content: "What architecture style is this building?",
                    imageDataURLs: [dataURL]
                )
            ],
            effort: .off
        )

        let bodyData = try ZDRCloudTransport.buildChatBody(req)
        let json = try #require(try JSONSerialization.jsonObject(with: bodyData) as? [String: Any])
        let messages = try #require(json["messages"] as? [[String: Any]])
        #expect(messages.count == 3)

        // Text-only turn stays a plain string
        #expect(messages[0]["content"] as? String == "Plain text turn")
        #expect(messages[1]["content"] as? String == "Got it.")

        // Vision turn becomes an OpenAI multimodal content array
        let parts = try #require(messages[2]["content"] as? [[String: Any]])
        #expect(parts.count == 2)
        #expect(parts[0]["type"] as? String == "text")
        #expect(parts[0]["text"] as? String == "What architecture style is this building?")
        #expect(parts[1]["type"] as? String == "image_url")
        let imgObj = try #require(parts[1]["image_url"] as? [String: Any])
        #expect(imgObj["url"] as? String == dataURL)
    }

    @Test("HarnessCoordinator photo attachments enforce 512 KiB limit and send multimodal payloads to ZDRCloudTransport")
    @MainActor
    func coordinatorVisionPhotoAttachmentFlow() async throws {
        let hostID = "vision-chat-\(UUID().uuidString.lowercased()).test"
        defer { VisionMockURLProtocol.unregister(host: hostID) }

        let capturedBody = CapturedBodyBox()
        VisionMockURLProtocol.register(host: hostID) { req in
            let url = req.url!
            if url.path.contains("/v1/chat/completions") {
                capturedBody.set(readRequestBody(req))
                let resp = HTTPURLResponse(
                    url: url,
                    statusCode: 200,
                    httpVersion: "HTTP/1.1",
                    headerFields: [
                        "Content-Type": "text/event-stream",
                        "X-Token-Retention": "zero"
                    ]
                )!
                let sse = Data("data: {\"choices\":[{\"delta\":{\"content\":\"Minimalist glass pavilion.\"}}]}\n\ndata: [DONE]\n\n".utf8)
                return (resp, sse)
            }
            let resp = HTTPURLResponse(
                url: url,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "application/json"]
            )!
            if url.path.contains("/v1/me") {
                return (resp, Data("{\"email\":\"vision@zdr.sh\",\"name\":\"Vision\"}".utf8))
            }
            return (resp, Data("{\"data\":[]}".utf8))
        }

        let session = ZDRURLSessionFactory.makeEphemeralTLS13Session(
            protocolClasses: [VisionMockURLProtocol.self]
        )
        let origin = URL(string: "https://\(hostID)")!
        let cloud = try ZDRCloudTransport(appOrigin: origin, apiOrigin: origin, session: session)

        let keychain = InMemoryKeychainStorage()
        let suiteName = "sh.zdr.tests.vision.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        let vaultDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("zdr-vision-vault-\(UUID().uuidString)", isDirectory: true)
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: vaultDir)
        }

        let coord = HarnessCoordinator(
            keychain: keychain,
            userDefaults: defaults,
            cloudTransport: cloud,
            vaultDirectoryURL: vaultDir
        )
        try await coord.signInWithAPIKey("zdr_vision_test_key_0123456789")

        // Oversized non-image payload (> 512 KiB) is rejected cleanly with plain-English message
        coord.addPhoto(filename: "huge.jpg", jpegData: Data(repeating: 0xAA, count: AttachedPhotoItem.maxJPEGBytes + 64))
        #expect(coord.pendingPhotos.isEmpty)
        #expect(coord.bannerError?.message == "This photo is too large to attach. Choose a smaller image.")

        // Valid bounded photo attaches, removes, and sends cleanly
        let sampleJPEG = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 0x4A, 0x46, 0x49, 0x46])
        coord.addPhoto(filename: "pavilion.jpg", jpegData: sampleJPEG)
        #expect(coord.pendingPhotos.count == 1)
        let tempID = coord.pendingPhotos[0].id
        coord.removePhoto(id: tempID)
        #expect(coord.pendingPhotos.isEmpty)

        coord.addPhoto(filename: "pavilion.jpg", jpegData: sampleJPEG)
        coord.composerDraft = "Describe this structure"
        await coord.sendDraft()

        let deadline = Date().addingTimeInterval(15.0)
        while coord.isGenerating && Date() < deadline {
            try? await Task.sleep(nanoseconds: 15_000_000)
        }

        #expect(coord.pendingPhotos.isEmpty)
        #expect(coord.messages.count == 2)
        #expect(coord.messages[0].attachedPhotos.count == 1)
        #expect(coord.messages[0].attachedPhotos[0].filename == "pavilion.jpg")
        #expect(coord.messages[1].text == "Minimalist glass pavilion.")

        // Verify the HTTP JSON sent to ZDRCloudTransport used OpenAI multimodal content parts
        let rawBody = try #require(capturedBody.value)
        let bodyObj = try #require(try JSONSerialization.jsonObject(with: rawBody) as? [String: Any])
        let wireMsgs = try #require(bodyObj["messages"] as? [[String: Any]])
        #expect(wireMsgs.first?["role"] as? String == "system")
        let userWireMsg = try #require(wireMsgs.first(where: { $0["role"] as? String == "user" }))
        let parts = try #require(userWireMsg["content"] as? [[String: Any]])
        #expect(parts.count == 2)
        #expect(parts[0]["text"] as? String == "Describe this structure")
        let imgURL = (parts[1]["image_url"] as? [String: Any])?["url"] as? String
        #expect(imgURL == "data:image/jpeg;base64,\(sampleJPEG.base64EncodedString())")
    }

    @Test("On-device image generation supports generateImage, /image slash prefix, regenerateImage, cancellation, and encrypted vault persistence")
    @MainActor
    func coordinatorOnDeviceImageGenerationLifecycle() async throws {
        let samplePNG = OnDeviceImageGenerator.makeSampleArchitecturalLandscapePNG(size: 128)
        #expect(samplePNG.starts(with: Data([0x89, 0x50, 0x4E, 0x47]))) // PNG magic

        let callCount = AtomicCounter()
        let stub = StubImageGenerator { prompt, style in
            let n = callCount.increment()
            if prompt == "slow cancel test" {
                try await Task.sleep(nanoseconds: 10_000_000_000)
            }
            if prompt == "trigger error" {
                throw ZDRImageGenerationError.unavailableOnDevice
            }
            var tagged = samplePNG
            tagged.append(UInt8(n & 0xFF))
            _ = style
            return tagged
        }

        let keychain = InMemoryKeychainStorage()
        let suiteName = "sh.zdr.tests.imggen.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        let vaultDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("zdr-imggen-vault-\(UUID().uuidString)", isDirectory: true)
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: vaultDir)
        }

        let coord = HarnessCoordinator(
            keychain: keychain,
            userDefaults: defaults,
            vaultDirectoryURL: vaultDir,
            imageGenerator: stub
        )

        // 1. `/image <prompt>` prefix in sendPrompt routes straight to generateImage
        coord.selectedImageStyle = .sketch
        await coord.sendPrompt("/image Calm pavilion at dusk")
        let deadline1 = Date().addingTimeInterval(15.0)
        while coord.isGenerating && Date() < deadline1 {
            try? await Task.sleep(nanoseconds: 15_000_000)
        }

        #expect(coord.messages.count == 2)
        #expect(coord.messages[0].role == .user)
        #expect(coord.messages[0].text == "Calm pavilion at dusk")
        #expect(coord.messages[1].role == .assistant)
        #expect(coord.messages[1].generatedImages.count == 1)
        let generated = coord.messages[1].generatedImages[0]
        #expect(generated.isGenerating == false)
        #expect(generated.style == .sketch)
        #expect(generated.errorMessage == nil)
        let firstPNG = try #require(generated.pngData)
        #expect(firstPNG.starts(with: Data([0x89, 0x50, 0x4E, 0x47])))

        // 2. regenerateImage replaces PNG in place without duplicating user bubble
        let assistantMsgID = coord.messages[1].id
        await coord.regenerateImage(messageID: assistantMsgID, imageID: generated.id)
        let deadline2 = Date().addingTimeInterval(15.0)
        while coord.isGenerating && Date() < deadline2 {
            try? await Task.sleep(nanoseconds: 15_000_000)
        }
        #expect(coord.messages.filter { $0.role == .user }.count == 1)
        let secondPNG = try #require(coord.messages[1].generatedImages[0].pngData)
        #expect(secondPNG != firstPNG)

        // 3. Reloading from PQC encrypted vault restores the generated picture session cleanly
        let activeID = coord.activeSessionID
        let relaunched = HarnessCoordinator(
            keychain: keychain,
            userDefaults: defaults,
            vaultDirectoryURL: vaultDir,
            imageGenerator: stub
        )
        await relaunched.bootstrap()
        relaunched.shutdownDiscovery()
        let restored = try #require(relaunched.sessions.first(where: { $0.id == activeID }))
        #expect(restored.messages.count == 2)
        #expect(restored.messages[1].generatedImages.first?.pngData == secondPNG)

        // 4. Error handling displays calm plain-English ZDR.sh message
        await coord.generateImage(prompt: "trigger error", style: .animation)
        let deadline3 = Date().addingTimeInterval(15.0)
        while coord.isGenerating && Date() < deadline3 {
            try? await Task.sleep(nanoseconds: 15_000_000)
        }
        let erroredImg = try #require(coord.messages.last?.generatedImages.first)
        #expect(erroredImg.isGenerating == false)
        #expect(erroredImg.pngData == nil)
        #expect(erroredImg.errorMessage == "Image generation is unavailable right now.")

        // 5. Cancellation during image generation cleans up cleanly
        coord.isImageCreationMode = true
        coord.composerDraft = "slow cancel test"
        await coord.sendDraft()
        #expect(coord.isGenerating)
        coord.cancelActiveGeneration()
        #expect(!coord.isGenerating)
        let canceledImg = try #require(coord.messages.last?.generatedImages.first)
        #expect(canceledImg.isGenerating == false)
        #expect(canceledImg.errorMessage == "Picture creation was canceled.")
    }

    @Test("ZDRQAScene.canvasImageGen provides both a crisp programmatic PNG and a live generating placeholder with clean copy")
    @MainActor
    func qaSceneCanvasImageGenFixture() throws {
        let suiteName = "sh.zdr.tests.qaimg.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let coord = HarnessCoordinator(
            keychain: InMemoryKeychainStorage(),
            userDefaults: defaults
        )
        coord.applyQAScene(.canvasImageGen)

        #expect(coord.isImageCreationMode == true)
        #expect(coord.isGenerating == true)
        #expect(coord.messages.count == 4)

        let completedImg = try #require(coord.messages[1].generatedImages.first)
        #expect(completedImg.isGenerating == false)
        let png = try #require(completedImg.pngData)
        #expect(png.count > 1024)
        #expect(png.starts(with: Data([0x89, 0x50, 0x4E, 0x47])))

        let liveImg = try #require(coord.messages[3].generatedImages.first)
        #expect(liveImg.isGenerating == true)
        #expect(liveImg.pngData == nil)
    }

    @Test("All ZDRImageGenerationError descriptions are calm plain English with zero jargon or banned punctuation")
    func imageErrorCopyCompliance() {
        let allErrors: [ZDRImageGenerationError] = [
            .emptyPrompt,
            .signInRequired,
            .unavailableOnDevice,
            .cancelled,
            .unsupportedLanguage,
            .backgroundForbidden,
            .unsupportedPromptContent,
            .encodingFailed,
            .creationFailed
        ]
        let banned = ["ml-kem", "ml-dsa", "x25519", "chacha", "hkdf", "pqc", "post-quantum", "imagecreator", "apple intelligence", "image playground", "—", "→"]
        for err in allErrors {
            let desc = err.errorDescription ?? ""
            #expect(!desc.isEmpty)
            let lower = desc.lowercased()
            for term in banned {
                #expect(!lower.contains(term), "Banned term '\(term)' in '\(desc)'")
            }
        }
    }

    @Test("DeepSeek fallback models declare vision input so images are enabled offline")
    func deepSeekFallbackModelsSupportVisionInput() {
        for id in [
            "deepseek-v4.1-flash",
            "deepseek-dgx",
            "deepseek-v4.1-flash-abliterated"
        ] {
            let model = ZDRModelCatalog.builtinModels.first { $0.id == id }
            #expect(model != nil, "missing builtin model \(id)")
            #expect(model?.supportsVisionInput == true, "\(id) fallback must accept images")
        }
    }
}

private final class AtomicCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    @discardableResult
    func increment() -> Int {
        lock.withLock {
            count += 1
            return count
        }
    }
}
