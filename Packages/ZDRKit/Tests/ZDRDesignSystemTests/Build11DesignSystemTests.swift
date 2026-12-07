import Foundation
import SwiftUI
import Testing
#if canImport(UIKit)
import UIKit
#endif
@testable import ZDRDesignSystem

@Suite("Build 11 Image Cache & In-Conversation Find", .serialized)
struct Build11DesignSystemTests {
    #if canImport(UIKit)
    private func makePNGData(color: UIColor = .systemPurple, size: CGSize = CGSize(width: 24, height: 24)) -> Data {
        let renderer = UIGraphicsImageRenderer(size: size)
        let img = renderer.image { ctx in
            color.setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
        }
        return img.pngData() ?? Data()
    }
    #endif

    @Test func decodedImageCacheKeysBySHA3AndClearsCleanly() {
        let keyA = ZDRDecodedImageCache.cacheKey(for: Data("alpha".utf8))
        let keyB = ZDRDecodedImageCache.cacheKey(for: Data("alphb".utf8))
        #expect(keyA.count == 64)
        #expect(keyA == ZDRDecodedImageCache.cacheKey(for: Data("alpha".utf8)))
        #expect(keyA != keyB)

        #if canImport(UIKit)
        let cache = ZDRDecodedImageCache(countLimit: 8, totalCostLimitBytes: 8 * 1024 * 1024)
        #expect(cache.image(for: Data()) == nil)
        #expect(!cache.containsDecodedImage(for: Data()))
        #expect(cache.image(for: Data([0x00, 0x01, 0x02, 0x03])) == nil)

        let pngA = makePNGData(color: .systemIndigo, size: CGSize(width: 32, height: 32))
        let pngB = makePNGData(color: .systemTeal, size: CGSize(width: 16, height: 16))

        let first = cache.image(for: pngA)
        let second = cache.image(for: pngA)
        #expect(first != nil)
        #expect(first === second)
        #expect(cache.containsDecodedImage(for: pngA))

        let decodedB = cache.image(for: pngB)
        #expect(decodedB != nil)
        #expect(decodedB !== first)
        #expect(ZDRDecodedImageCache.estimatedBitmapCost(for: first!, fallbackByteCount: pngA.count) > 0)

        cache.clearAll()
        #expect(!cache.containsDecodedImage(for: pngA))
        #expect(!cache.containsDecodedImage(for: pngB))
        #endif
    }

    @Test func conversationFindMatcherAndNavigationState() {
        let messages: [ZDRSearchableMessage] = [
            ZDRSearchableMessage(id: "m1", text: "Fix the reconnect timeout in RelayClient.swift"),
            ZDRSearchableMessage(id: "m2", text: "Updated handleSocketClosed with backoff.", reasoning: "Inspected RelayClient timeout state"),
            ZDRSearchableMessage(id: "m3", text: "All 230 tests pass cleanly."),
            ZDRSearchableMessage(id: "m4", text: "RelayClient reconnect verified on Wi-Fi.")
        ]

        #expect(ZDRConversationFindMatcher.matchingMessageIDs(query: "", in: messages).isEmpty)
        #expect(ZDRConversationFindMatcher.matchingMessageIDs(query: "   ", in: messages).isEmpty)
        #expect(ZDRConversationFindMatcher.matchingMessageIDs(query: "relayclient", in: messages) == ["m1", "m2", "m4"])
        #expect(ZDRConversationFindMatcher.matchingMessageIDs(query: "nonexistent", in: messages).isEmpty)

        var state = ZDRConversationFindState()
        #expect(!state.isPresented)
        #expect(state.matchCounterLabel == nil)
        #expect(state.activeMatchMessageID == nil)
        #expect(state.stepNext() == nil)
        #expect(state.stepPrevious() == nil)

        // Open with initial query prefers latest match ("m4")
        state.open(initialQuery: "  RelayClient ", in: messages)
        #expect(state.isPresented)
        #expect(state.query == "RelayClient")
        #expect(state.matchedMessageIDs == ["m1", "m2", "m4"])
        #expect(state.activeMatchMessageID == "m4")
        #expect(state.matchCounterLabel == "3 of 3")

        // Step next wraps to first match ("m1")
        #expect(state.stepNext() == "m1")
        #expect(state.matchCounterLabel == "1 of 3")

        // Step previous wraps back to latest ("m4")
        #expect(state.stepPrevious() == "m4")
        #expect(state.stepPrevious() == "m2")
        #expect(state.matchCounterLabel == "2 of 3")

        // Recompute preserves active match ("m2") when still present
        state.recomputeMatches(in: messages)
        #expect(state.activeMatchMessageID == "m2")

        // Recompute resets cleanly when active match is removed
        state.recomputeMatches(in: [messages[0], messages[2]])
        #expect(state.activeMatchMessageID == "m1")
        #expect(state.matchCounterLabel == "1 of 1")

        // Unmatched query reports "0 of 0"
        state.updateQuery("xyzzy", in: messages)
        #expect(state.matchedMessageIDs.isEmpty)
        #expect(state.activeMatchMessageID == nil)
        #expect(state.matchCounterLabel == "0 of 0")

        // Close wipes all state cleanly (zero RAM residue)
        state.closeAndWipe()
        #expect(!state.isPresented)
        #expect(state.query.isEmpty)
        #expect(state.matchedMessageIDs.isEmpty)
        #expect(state.matchCounterLabel == nil)
    }

    #if canImport(UIKit)
    @Test @MainActor func conversationFindBarAndCachedImagesRenderAcrossModes() {
        let bounds = CGRect(x: 0, y: 0, width: 393, height: 852)
        let window: UIWindow
        if let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first {
            window = UIWindow(windowScene: scene)
            window.frame = bounds
        } else {
            let windowClass: UIView.Type = UIWindow.self
            guard let fallback = windowClass.init(frame: bounds) as? UIWindow else {
                Issue.record("Unable to create UIWindow for FindBar rendering")
                return
            }
            window = fallback
        }
        window.makeKeyAndVisible()

        struct FindBarHost: View {
            @State var query: String
            let counter: String?
            let hasMatches: Bool
            @FocusState var focused: Bool

            var body: some View {
                ZDRConversationFindBar(
                    query: $query,
                    matchCounterLabel: counter,
                    hasMatches: hasMatches,
                    disableKeyboardLearning: true,
                    isFocused: $focused,
                    onPrevious: {},
                    onNext: {},
                    onClose: {}
                )
                .padding()
            }
        }

        let configurations: [(String, String?, Bool, ColorScheme, DynamicTypeSize)] = [
            ("", nil, false, .dark, .large),
            ("RelayClient", "2 of 3", true, .dark, .large),
            ("missing", "0 of 0", false, .light, .large),
            ("RelayClient", "1 of 3", true, .dark, .accessibility2)
        ]

        for (query, counter, hasMatches, scheme, dt) in configurations {
            let view = FindBarHost(query: query, counter: counter, hasMatches: hasMatches)
                .environment(\.colorScheme, scheme)
                .environment(\.dynamicTypeSize, dt)
                .environment(\.zdrHapticsEnabled, false)
            let host = UIHostingController(rootView: view)
            host.view.frame = bounds
            window.rootViewController = host
            host.view.setNeedsLayout()
            host.view.layoutIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }

        // Verify ZDRGeneratedImageCard and ZDRUserMessageBubble populate ZDRDecodedImageCache.shared
        ZDRDecodedImageCache.shared.clearAll()
        let samplePNG = makePNGData(color: .systemMint, size: CGSize(width: 48, height: 48))
        let bubbleAndCard = VStack(spacing: 12) {
            ZDRUserMessageBubble(text: "Inspect", photoDataList: [samplePNG], isHighlighted: true)
            ZDRGeneratedImageCard(
                prompt: "Minimal studio",
                styleLabel: "Illustration",
                pngData: samplePNG,
                isGenerating: false,
                createdAt: Date().addingTimeInterval(-30)
            )
        }
        let host = UIHostingController(rootView: bubbleAndCard)
        host.view.frame = bounds
        window.rootViewController = host
        host.view.setNeedsLayout()
        host.view.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.02))

        #expect(ZDRDecodedImageCache.shared.containsDecodedImage(for: samplePNG))
        ZDRDecodedImageCache.shared.clearAll()
        #expect(!ZDRDecodedImageCache.shared.containsDecodedImage(for: samplePNG))

        window.isHidden = true
        window.rootViewController = nil
    }
    #endif
}
