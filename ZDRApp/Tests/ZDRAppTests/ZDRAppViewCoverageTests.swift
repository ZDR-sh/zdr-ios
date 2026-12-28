import AuthenticationServices
import Foundation
import os
import SwiftUI
import Testing
import UniformTypeIdentifiers
import UserNotifications
#if canImport(UIKit)
import UIKit
#endif
@testable import ZDRApp
import ZDRCrypto
import ZDRDesignSystem
import ZDRProtocol

@Suite(.serialized)
struct ZDRAppViewCoverageTests {
    #if canImport(UIKit)
    @MainActor
    private func renderInLiveWindow<V: View>(
        _ view: V,
        size: CGSize = CGSize(width: 393, height: 1400),
        colorScheme: ColorScheme = .dark,
        dynamicTypeSize: DynamicTypeSize = .large,
        reduceMotion: Bool = false,
        hapticsEnabled: Bool = true,
        runLoopSeconds: TimeInterval = 0.03
    ) {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        guard let scene = scenes.first else {
            return
        }
        let configured = view
            .preferredColorScheme(colorScheme)
            .environment(\.colorScheme, colorScheme)
            .environment(\.dynamicTypeSize, dynamicTypeSize)
            .environment(\.zdrHapticsEnabled, hapticsEnabled)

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
        if runLoopSeconds >= 0.08 {
            RunLoop.main.run(until: Date().addingTimeInterval(0.06))
            host.view.setNeedsLayout()
            host.view.layoutIfNeeded()
        }

        window.isHidden = true
        window.rootViewController = nil
    }
    #endif

    @MainActor
    private func makeCoordinator(scene: ZDRQAScene? = nil) -> HarnessCoordinator {
        let suite = "zdr.test.viewcov.\(UUID().uuidString)"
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

    @MainActor
    private func makeSamplePNGData() -> Data {
        #if canImport(UIKit)
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 32, height: 32))
        let image = renderer.image { ctx in
            UIColor.systemGray.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 32, height: 32))
        }
        return image.pngData() ?? Data([0x89, 0x50, 0x4E, 0x47])
        #else
        return Data([0x89, 0x50, 0x4E, 0x47])
        #endif
    }

    @MainActor
    private func makeSampleJPEGData() -> Data {
        #if canImport(UIKit)
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 32, height: 32))
        let image = renderer.image { ctx in
            UIColor.systemBlue.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 32, height: 32))
        }
        return image.jpegData(compressionQuality: 0.85) ?? Data([0xFF, 0xD8, 0xFF, 0xE0])
        #else
        return Data([0xFF, 0xD8, 0xFF, 0xE0])
        #endif
    }

    // MARK: - RootAgentView Coverage (All States, Schemes, AX2, Banners, Sheets)

    @Test @MainActor func rootAgentViewAllCanvasStatesAndAppearances() {
        #if canImport(UIKit)
        // 0. First-run onboarding overlay presented seamlessly over RootAgentView (--qa-scene onboarding)
        let onboardingCoord = makeCoordinator(scene: .onboarding)
        #expect(onboardingCoord.shouldPresentOnboarding)
        renderInLiveWindow(RootAgentView(coordinator: onboardingCoord), colorScheme: .dark)
        renderInLiveWindow(RootAgentView(coordinator: onboardingCoord), colorScheme: .light)

        // 1. Signed-out empty cloud canvas (Dark + Warm Paper Light + AX2 + staged launch reveal)
        let signedOutCoord = makeCoordinator()
        signedOutCoord.completeOnboarding()
        signedOutCoord.cloudAuthState = .signedOut
        renderInLiveWindow(RootAgentView(coordinator: signedOutCoord, initialHasLaunched: false), colorScheme: .dark)
        renderInLiveWindow(RootAgentView(coordinator: signedOutCoord), colorScheme: .light)
        renderInLiveWindow(
            RootAgentView(coordinator: signedOutCoord),
            colorScheme: .dark,
            dynamicTypeSize: .accessibility2
        )

        // 2. Signed-in empty cloud canvas with starter cards & image creation mode + attachments + photos
        let emptyCloud = makeCoordinator(scene: .canvasEmpty)
        renderInLiveWindow(RootAgentView(coordinator: emptyCloud), colorScheme: .dark)
        renderInLiveWindow(RootAgentView(coordinator: emptyCloud), colorScheme: .light)

        emptyCloud.isImageCreationMode = true
        emptyCloud.composerDraft = "Obsidian stone on linen"
        emptyCloud.addAttachment(name: "README.md", textContent: "# ZDR")
        emptyCloud.addPhoto(filename: "sample.jpg", jpegData: makeSamplePNGData())
        renderInLiveWindow(RootAgentView(coordinator: emptyCloud), colorScheme: .dark)
        renderInLiveWindow(
            RootAgentView(coordinator: emptyCloud),
            colorScheme: .light,
            dynamicTypeSize: .accessibility2
        )

        // 3. Empty paired harness canvas (Plan mode + Git branch + online/offline)
        let harnessEmpty = makeCoordinator(scene: .canvasEmptyHarness)
        harnessEmpty.executionMode = .plan
        renderInLiveWindow(RootAgentView(coordinator: harnessEmpty), colorScheme: .dark)
        harnessEmpty.connectionState = .disconnected
        renderInLiveWindow(RootAgentView(coordinator: harnessEmpty), colorScheme: .light)

        // 4. Streaming & tools canvas (user bubble + reasoning + tool calls + diff + assistant actions + notice)
        let streamingCoord = makeCoordinator(scene: .canvasStreamingTools)
        streamingCoord.messages.append(
            ChatMessage(role: .notice, text: "Switched to ZDR Cloud.")
        )
        streamingCoord.messages.append(
            ChatMessage(
                role: .user,
                text: "Check this screenshot",
                attachments: ["notes.txt"],
                attachedPhotos: [AttachedPhotoItem(filename: "shot.jpg", jpegData: makeSamplePNGData())]
            )
        )
        streamingCoord.messages.append(
            ChatMessage(
                role: .assistant,
                text: "Verified the diff and [docs](https://zdr.sh/docs).",
                reasoning: "Inspecting the state transitions.",
                reasoningDurationSeconds: 2,
                toolCalls: [
                    ToolCallItem(id: "t-run", name: "bash", title: "Running tests", summary: "", isRunning: true),
                    ToolCallItem(id: "t-err", name: "read", title: "Read file", summary: "Not found", isError: true),
                    ToolCallItem(id: "t-ok", name: "grep", title: "Search", summary: "3 matches")
                ],
                isStreaming: false,
                responseDurationSeconds: 1.4,
                approximateOutputTokens: 48
            )
        )
        renderInLiveWindow(RootAgentView(coordinator: streamingCoord), size: CGSize(width: 440, height: 1400), colorScheme: .dark)
        streamingCoord.isGenerating = false
        renderInLiveWindow(RootAgentView(coordinator: streamingCoord), size: CGSize(width: 375, height: 1400), colorScheme: .dark)
        renderInLiveWindow(
            RootAgentView(coordinator: streamingCoord),
            colorScheme: .light,
            dynamicTypeSize: .accessibility2
        )

        // 4b. Voice dictation active (empty draft, live transcript draft, dictation error banner)
        let dictatingCoord = makeCoordinator(scene: .canvasEmpty)
        dictatingCoord.isDictating = true
        dictatingCoord.dictationAudioLevel = 0.65
        renderInLiveWindow(RootAgentView(coordinator: dictatingCoord), colorScheme: .dark)
        dictatingCoord.composerDraft = "Draft a release checklist for build six"
        renderInLiveWindow(RootAgentView(coordinator: dictatingCoord), colorScheme: .light)
        dictatingCoord.isDictating = false
        dictatingCoord.dictationError = ZDRVoiceDictationError.onDeviceRecognitionUnavailable.errorDescription
        renderInLiveWindow(RootAgentView(coordinator: dictatingCoord), colorScheme: .dark)

        // 5. Image generation scene (generating + completed + failed)
        let imageCoord = makeCoordinator(scene: .canvasImageGen)
        renderInLiveWindow(RootAgentView(coordinator: imageCoord), colorScheme: .dark)
        renderInLiveWindow(RootAgentView(coordinator: imageCoord), colorScheme: .light)

        // 6. All BannerError kinds + minimized approval pill
        let bannerKinds: [CanvasBannerError] = [
            CanvasBannerError(kind: .unauthorized, message: "Sign in to continue."),
            CanvasBannerError(kind: .offline, message: "Computer is offline."),
            CanvasBannerError(kind: .zdrBlocked, message: "Zero-retention route unavailable."),
            CanvasBannerError(kind: .insufficientBalance, message: "No usage credit remaining on this account."),
            CanvasBannerError(kind: .rateLimited, message: "Too many requests. Try again shortly."),
            CanvasBannerError(kind: .general, message: "Something went wrong.", retryable: false)
        ]
        let bannerCoord = makeCoordinator(scene: .approvalStandard)
        bannerCoord.minimizeApproval()
        for banner in bannerKinds {
            bannerCoord.bannerError = banner
            renderInLiveWindow(RootAgentView(coordinator: bannerCoord), colorScheme: .dark)
        }

        // 7. Sidebar open + scroll-to-bottom orb (generating & idle) inside RootAgentView
        let sidebarOpenCoord = makeCoordinator(scene: .sessionDrawer)
        renderInLiveWindow(RootAgentView(coordinator: sidebarOpenCoord), colorScheme: .dark)
        renderInLiveWindow(RootAgentView(coordinator: sidebarOpenCoord), colorScheme: .light)

        let orbCoord = makeCoordinator(scene: .canvasStreamingTools)
        orbCoord.isGenerating = true
        renderInLiveWindow(
            RootAgentView(coordinator: orbCoord, initialIsNearBottom: false),
            colorScheme: .dark
        )
        orbCoord.isGenerating = false
        renderInLiveWindow(
            RootAgentView(coordinator: orbCoord, initialIsNearBottom: false),
            colorScheme: .light
        )

        // 8. FullScreenDiffSheet + RootAgentView overlays (diff sheet, lightbox, external link alert) + pure helpers
        let diffPayload = ExpandedDiffPayload(
            filePath: "Sources/Auth.swift",
            unifiedDiff: "@@ -1,2 +1,3 @@\n-old\n+new\n+added\n",
            addedLines: 2,
            removedLines: 1
        )
        renderInLiveWindow(FullScreenDiffSheet(payload: diffPayload), colorScheme: .dark)
        renderInLiveWindow(FullScreenDiffSheet(payload: diffPayload), colorScheme: .light)

        let overlayCoord = makeCoordinator(scene: .canvasEmpty)
        let sampleLightbox = LightboxImagePayload(
            id: "lb-1",
            prompt: "Minimalist studio pebble",
            styleLabel: "Illustration",
            imageData: makeSamplePNGData(),
            messageID: "m-1",
            imageItemID: "img-1"
        )
        renderInLiveWindow(
            RootAgentView(
                coordinator: overlayCoord,
                initialExpandedDiff: diffPayload,
                initialPendingExternalURL: SafeURLValidator.validateExternalLink("https://zdr.sh/docs")
            ),
            colorScheme: .dark
        )
        renderInLiveWindow(
            RootAgentView(
                coordinator: overlayCoord,
                initialLightboxImage: sampleLightbox
            ),
            colorScheme: .dark
        )

        #expect(RootAgentView.sidebarProgress(for: 0, isOpen: false, dragTranslation: 0) == 0)
        #expect(RootAgentView.sidebarProgress(for: 0, isOpen: true, dragTranslation: 0) == 1)
        #expect(RootAgentView.sidebarProgress(for: 320, isOpen: false, dragTranslation: 160) == 0.5)
        #expect(RootAgentView.sidebarProgress(for: 320, isOpen: true, dragTranslation: -160) == 0.5)
        #expect(RootAgentView.shouldOpenSidebar(translationX: 120, predictedX: 120, width: 320) == true)
        #expect(RootAgentView.shouldOpenSidebar(translationX: 20, predictedX: 30, width: 320) == false)
        #expect(RootAgentView.shouldCloseSidebar(translationX: -120, predictedX: -120, width: 320) == true)
        #expect(RootAgentView.shouldCloseSidebar(translationX: -10, predictedX: -20, width: 320) == false)
        #expect(RootAgentView.isLeadingEdgeOpenDrag(startX: 12, translation: CGSize(width: 40, height: 5)) == true)
        #expect(RootAgentView.isLeadingEdgeOpenDrag(startX: 100, translation: CGSize(width: 40, height: 5)) == false)
        #expect(RootAgentView.isHorizontalCloseDrag(translation: CGSize(width: -40, height: 5)) == true)
        #expect(RootAgentView.isHorizontalCloseDrag(translation: CGSize(width: 40, height: 5)) == false)

        let encodedJPEG = RootAgentView.encodePickedPhotoJPEG(makeSamplePNGData())
        #expect(!encodedJPEG.isEmpty)
        let passthroughBytes = Data([0x01, 0x02, 0x03])
        #expect(RootAgentView.encodePickedPhotoJPEG(passthroughBytes) == passthroughBytes)

        #expect(RootAgentView.bannerError(forPhotoSaveResult: .saved) == nil)
        #expect(RootAgentView.bannerError(forPhotoSaveResult: .permissionDenied)?.kind == .general)
        #expect(RootAgentView.bannerError(forPhotoSaveResult: .failed)?.kind == .general)

        if let normalURL = SafeURLValidator.validateExternalLink("https://zdr.sh/docs") {
            #expect(RootAgentView.externalLinkConfirmationMessage(for: normalURL).contains("zdr.sh"))
        }
        if let punyURL = SafeURLValidator.validateExternalLink("https://xn--bcher-kva.example/path") {
            #expect(RootAgentView.externalLinkConfirmationMessage(for: punyURL).contains("internationalized"))
        }

        let rootView = RootAgentView(coordinator: streamingCoord)
        #expect(rootView.effortLabel(.off) == "Off")
        #expect(rootView.effortLabel(.low) == "Low")
        #expect(rootView.effortLabel(.medium) == "Medium")
        #expect(rootView.effortLabel(.high) == "High")
        #expect(rootView.effortLabel(.max) == "Max")
        #expect(!rootView.hasPrecedingUserPrompt(for: "missing-id"))
        if let assistantMsg = streamingCoord.messages.last(where: { $0.role == .assistant }) {
            #expect(rootView.hasPrecedingUserPrompt(for: assistantMsg.id))
        }
        let runningTool = ToolCallItem(id: "1", name: "bash", title: "Run", summary: "", isRunning: true)
        let failedTool = ToolCallItem(id: "2", name: "bash", title: "Run", summary: "", isError: true)
        let diffTool = ToolCallItem(
            id: "3",
            name: "edit",
            title: "Edit",
            summary: "",
            diff: FileDiffRecord(
                path: "a.swift",
                addedLines: 1,
                removedLines: 0,
                unifiedDiff: "+a",
                beforeBlake3: nil,
                afterBlake3: "abc123"
            )
        )
        let doneTool = ToolCallItem(id: "4", name: "read", title: "Read", summary: "Done")
        _ = rootView.toolStatus(for: runningTool)
        _ = rootView.toolStatus(for: failedTool)
        _ = rootView.toolStatus(for: diffTool)
        _ = rootView.toolStatus(for: doneTool)

        // readBoundedUTF8Text: valid UTF-8, NUL binary, empty, missing
        let tmpDir = FileManager.default.temporaryDirectory
        let utf8URL = tmpDir.appendingPathComponent("zdr-utf8-\(UUID().uuidString).txt")
        let binURL = tmpDir.appendingPathComponent("zdr-bin-\(UUID().uuidString).bin")
        let emptyURL = tmpDir.appendingPathComponent("zdr-empty-\(UUID().uuidString).txt")
        let missingURL = tmpDir.appendingPathComponent("zdr-missing-\(UUID().uuidString).txt")
        defer {
            try? FileManager.default.removeItem(at: utf8URL)
            try? FileManager.default.removeItem(at: binURL)
            try? FileManager.default.removeItem(at: emptyURL)
        }
        try? Data("hello zdr".utf8).write(to: utf8URL)
        try? Data([0x41, 0x00, 0x42]).write(to: binURL)
        try? Data().write(to: emptyURL)
        #expect(RootAgentView.readBoundedUTF8Text(from: utf8URL, maxBytes: 1024) == "hello zdr")
        #expect(RootAgentView.readBoundedUTF8Text(from: binURL, maxBytes: 1024) == nil)
        #expect(RootAgentView.readBoundedUTF8Text(from: emptyURL, maxBytes: 1024) == nil)
        #expect(RootAgentView.readBoundedUTF8Text(from: missingURL, maxBytes: 1024) == nil)

        // Test RootSidebarGestureState open/close/cancel flows
        var drag = RootSidebarGestureState()
        #expect(drag.progress(for: 320, isOpen: false) == 0)
        #expect(drag.updateEdgeOpenDrag(isSidebarOpen: true, hasActiveSheet: false, startX: 10, translation: CGSize(width: 60, height: 0), width: 320) == false)
        #expect(drag.updateEdgeOpenDrag(isSidebarOpen: false, hasActiveSheet: false, startX: 10, translation: CGSize(width: 120, height: 0), width: 320) == true)
        #expect(drag.updateEdgeOpenDrag(isSidebarOpen: false, hasActiveSheet: false, startX: 10, translation: CGSize(width: 160, height: 0), width: 320) == false)
        #expect(drag.progress(for: 320, isOpen: false) == 0.5)
        #expect(drag.endEdgeOpenDrag(translationX: 160, predictedX: 200, width: 320) == true)
        drag.reset()
        #expect(drag.endEdgeOpenDrag(translationX: 160, predictedX: 200, width: 320) == false)

        drag.updateCloseDrag(isSidebarOpen: false, translationX: -50, width: 320)
        #expect(!drag.isDragging)
        drag.updateCloseDrag(isSidebarOpen: true, translationX: -120, width: 320)
        #expect(drag.isDragging)
        #expect(drag.endCloseDrag(translationX: -120, predictedX: -200, width: 320) == true)
        drag.reset()
        #expect(drag.endCloseDrag(translationX: -120, predictedX: -200, width: 320) == false)

        // importAttachedFiles & addPickedPhotos
        let attachCoord = makeCoordinator()
        RootAgentView.importAttachedFiles(from: [utf8URL], into: attachCoord)
        #expect(attachCoord.pendingAttachments == [utf8URL.lastPathComponent])
        #expect(attachCoord.pendingAttachmentContents[utf8URL.lastPathComponent] == "hello zdr")
        RootAgentView.addPickedPhotos(rawDataItems: [makeSamplePNGData()], into: attachCoord)
        #expect(attachCoord.pendingPhotos.count == 1)
        #endif
    }

    // MARK: - SessionSidebarView Coverage

    @Test @MainActor func sessionSidebarViewAllStatesAndBuckets() {
        #if canImport(UIKit)
        // Empty sessions state
        let emptyCoord = makeCoordinator()
        emptyCoord.sessions = []
        emptyCoord.cloudAuthState = .signedOut
        renderInLiveWindow(
            SessionSidebarView(
                coordinator: emptyCoord,
                onClose: {},
                onSelectSession: { _ in },
                onNewSession: {},
                onOpenSettings: {},
                onOpenSignIn: {},
                onCloseDragChanged: { _ in },
                onCloseDragEnded: { _, _ in }
            ),
            size: CGSize(width: 340, height: 1200),
            colorScheme: .dark
        )

        // Authorizing state + populated sessions across Today, Yesterday, Previous 7 days, Earlier
        let richCoord = makeCoordinator(scene: .sessionDrawer)
        richCoord.cloudAuthState = .authorizing(
            userCode: "ABCD-1234",
            verificationURL: URL(string: "https://zdr.sh/device")!,
            expiresAt: Date().addingTimeInterval(300)
        )
        let now = Date()
        richCoord.sessions = [
            ConversationSession(
                id: "s-pinned",
                title: "Pinned architecture",
                targetName: "ZDR Cloud",
                updatedAt: now.addingTimeInterval(-3600 * 5),
                messages: [ChatMessage(role: .assistant, text: "Pinned summary")],
                isPinned: true
            ),
            ConversationSession(
                id: "s-now",
                title: "Active chat",
                targetName: "ZDR Cloud",
                updatedAt: now.addingTimeInterval(-10),
                messages: [ChatMessage(role: .assistant, text: "Just now reply")]
            ),
            ConversationSession(
                id: "s-min",
                title: "Minutes ago",
                targetName: "Mac Studio",
                targetIsHarness: true,
                harnessID: richCoord.pairedHarnesses.first?.id,
                updatedAt: now.addingTimeInterval(-1200),
                messages: []
            ),
            ConversationSession(
                id: "s-yest",
                title: "Yesterday build",
                targetName: "Linux Box",
                targetIsHarness: true,
                updatedAt: Calendar.current.date(byAdding: .day, value: -1, to: now) ?? now,
                messages: [ChatMessage(role: .user, text: "Run cargo test")]
            ),
            ConversationSession(
                id: "s-week",
                title: "Four days ago",
                targetName: "ZDR Cloud",
                updatedAt: Calendar.current.date(byAdding: .day, value: -4, to: now) ?? now,
                messages: [ChatMessage(role: .user, text: "Plan schema")]
            ),
            ConversationSession(
                id: "s-weeks",
                title: "Two weeks ago",
                targetName: "ZDR Cloud",
                updatedAt: Calendar.current.date(byAdding: .day, value: -16, to: now) ?? now,
                messages: [ChatMessage(role: .user, text: "Older note")]
            ),
            ConversationSession(
                id: "s-months",
                title: "Months ago",
                targetName: "ZDR Cloud",
                updatedAt: Calendar.current.date(byAdding: .day, value: -75, to: now) ?? now,
                messages: [ChatMessage(role: .user, text: "Archived discussion")]
            )
        ]
        richCoord.activeSessionID = "s-now"

        renderInLiveWindow(
            SessionSidebarView(
                coordinator: richCoord,
                onClose: {},
                onSelectSession: { _ in },
                onNewSession: {},
                onOpenSettings: {},
                onOpenSignIn: {},
                onCloseDragChanged: { _ in },
                onCloseDragEnded: { _, _ in }
            ),
            size: CGSize(width: 340, height: 1400),
            colorScheme: .dark
        )

        richCoord.cloudAuthState = .signedIn(email: "alessandro@zdr.sh", accountName: "Alessandro", balanceEur: 12.5)
        renderInLiveWindow(
            SessionSidebarView(
                coordinator: richCoord,
                onClose: {},
                onSelectSession: { _ in },
                onNewSession: {},
                onOpenSettings: {},
                onOpenSignIn: {},
                onCloseDragChanged: { _ in },
                onCloseDragEnded: { _, _ in }
            ),
            size: CGSize(width: 340, height: 1400),
            colorScheme: .light
        )

        // Empty search results state & active search bar clear button
        renderInLiveWindow(
            SessionSidebarView(
                coordinator: richCoord,
                onClose: {},
                onSelectSession: { _ in },
                onNewSession: {},
                onOpenSettings: {},
                onOpenSignIn: {},
                onCloseDragChanged: { _ in },
                onCloseDragEnded: { _, _ in },
                initialSearchQuery: "zzz-no-match"
            ),
            size: CGSize(width: 340, height: 1000),
            colorScheme: .dark
        )

        // Direct pure helper assertions for sidebar filtering, pinning, grouping & timestamps
        #expect(SessionSidebarView.filterSessions(richCoord.sessions, query: "").count == richCoord.sessions.count)
        #expect(SessionSidebarView.filterSessions(richCoord.sessions, query: "Pinned architecture").count == 1)
        #expect(SessionSidebarView.filterSessions(richCoord.sessions, query: "Mac Studio").count == 1)
        #expect(SessionSidebarView.filterSessions(richCoord.sessions, query: "cargo test").count == 1)
        #expect(SessionSidebarView.filterSessions(richCoord.sessions, query: "nonexistent-xyz").isEmpty)

        let groups = SessionSidebarView.groupSessions(richCoord.sessions, now: now)
        #expect(groups.first?.id == "pinned")
        #expect(groups.first?.title == "Pinned")
        #expect(groups.map(\.id) == ["pinned", "today", "yesterday", "previous7", "earlier"])

        #expect(SessionSidebarView.compactRelativeTimestamp(now.addingTimeInterval(-15), now: now) == "Now")
        #expect(SessionSidebarView.compactRelativeTimestamp(now.addingTimeInterval(-300), now: now) == "5m")
        #expect(SessionSidebarView.compactRelativeTimestamp(now.addingTimeInterval(-7200), now: now) == "2h")
        #expect(SessionSidebarView.compactRelativeTimestamp(now.addingTimeInterval(-86_400 * 3), now: now) == "3d")
        #expect(SessionSidebarView.compactRelativeTimestamp(now.addingTimeInterval(-86_400 * 14), now: now) == "2w")
        #expect(SessionSidebarView.compactRelativeTimestamp(now.addingTimeInterval(-86_400 * 65), now: now) == "2mo")
        #endif
    }

    // MARK: - SettingsSheetView, CloudModelPickerView, PairedDeviceDetailView Coverage

    @Test @MainActor func settingsModelPickerAndDeviceDetailAllStates() {
        #if canImport(UIKit)
        // Signed-in Settings (Dark, Light, AX2, all history policies)
        let signedIn = makeCoordinator(scene: .settings)
        for policy in SessionHistoryPolicy.allCases {
            signedIn.historyPolicy = policy
            renderInLiveWindow(
                SettingsSheetView(coordinator: signedIn),
                size: CGSize(width: 393, height: 2200),
                colorScheme: .dark
            )
        }
        renderInLiveWindow(
            SettingsSheetView(coordinator: signedIn),
            size: CGSize(width: 393, height: 2400),
            colorScheme: .light
        )
        renderInLiveWindow(
            SettingsSheetView(coordinator: signedIn),
            size: CGSize(width: 393, height: 2600),
            colorScheme: .dark,
            dynamicTypeSize: .accessibility2
        )

        // Signed-out Settings
        let signedOut = makeCoordinator()
        signedOut.cloudAuthState = .signedOut
        renderInLiveWindow(
            SettingsSheetView(coordinator: signedOut),
            size: CGSize(width: 393, height: 2200),
            colorScheme: .dark
        )

        // Authorizing Settings + securityAuthError + narrow ViewThatFits + helpers
        let authorizing = makeCoordinator()
        authorizing.cloudAuthState = .authorizing(
            userCode: "WXYZ-9876",
            verificationURL: URL(string: "https://zdr.sh/device")!,
            expiresAt: Date().addingTimeInterval(300)
        )
        renderInLiveWindow(
            SettingsSheetView(
                coordinator: authorizing,
                initialSecurityAuthError: "Face ID is required to disable this setting."
            ),
            size: CGSize(width: 260, height: 2200),
            colorScheme: .light
        )

        let settingsHelperView = SettingsSheetView(coordinator: signedIn)
        for policy in SessionHistoryPolicy.allCases {
            #expect(!settingsHelperView.historyPolicyMenuLabel(policy).isEmpty)
            #expect(!settingsHelperView.historyPolicyCompactValue(policy).isEmpty)
        }
        #expect(SettingsSheetView.SettingsAuthModal.deviceLogin.id == "deviceLogin")
        #expect(SettingsSheetView.SettingsAuthModal.apiKey.id == "apiKey")

        // Signed-in Settings with minimal email + default account name
        let symbolSeedCoord = makeCoordinator(scene: .settings)
        symbolSeedCoord.cloudAuthState = .signedIn(email: "member@zdr.sh", accountName: "zdr.sh", balanceEur: nil)
        renderInLiveWindow(
            SettingsSheetView(coordinator: symbolSeedCoord),
            size: CGSize(width: 393, height: 1800),
            colorScheme: .dark
        )

        // CloudModelPickerView (Dark, Light, AX2)
        renderInLiveWindow(
            NavigationStack { CloudModelPickerView(coordinator: signedIn) },
            size: CGSize(width: 393, height: 2200),
            colorScheme: .dark
        )
        renderInLiveWindow(
            NavigationStack { CloudModelPickerView(coordinator: signedIn) },
            size: CGSize(width: 393, height: 2400),
            colorScheme: .light,
            dynamicTypeSize: .accessibility2
        )
        #expect(CloudModelPickerView.compactContextLabel(1_048_576) == "1M")
        #expect(CloudModelPickerView.compactContextLabel(1_572_864) == "1.5M")
        #expect(CloudModelPickerView.compactContextLabel(262_144) == "262k")

        // PairedDeviceDetailView (Online + Offline + Missing)
        if let harnessID = signedIn.pairedHarnesses.first?.id {
            renderInLiveWindow(
                NavigationStack { PairedDeviceDetailView(coordinator: signedIn, harnessID: harnessID) },
                size: CGSize(width: 393, height: 1400),
                colorScheme: .dark
            )
            signedIn.pairedHarnesses[0].isOnline = false
            signedIn.pairedHarnesses[0].connectionLabel = "Offline"
            renderInLiveWindow(
                NavigationStack { PairedDeviceDetailView(coordinator: signedIn, harnessID: harnessID) },
                size: CGSize(width: 393, height: 1400),
                colorScheme: .light
            )
        }
        renderInLiveWindow(
            NavigationStack { PairedDeviceDetailView(coordinator: signedIn, harnessID: "missing") },
            size: CGSize(width: 393, height: 900),
            colorScheme: .dark
        )
        #endif
    }

    // MARK: - TargetsSheetView Coverage

    @Test @MainActor func targetsSheetViewAllStates() {
        #if canImport(UIKit)
        // Populated targets with nearby peers + selected non-top model
        let coord = makeCoordinator(scene: .harnessSwitcher)
        if let lastModel = coord.models.last(where: { !$0.isEmbedding }) {
            coord.selectedModelID = lastModel.id
        }
        coord.discoveredPeers = [
            DiscoveredHarnessPeer(
                harnessID: "unpaired-mac",
                harnessIDBase64URL: "dW5wYWlyZWQtbWFj",
                fingerprintPrefix8: "12345678",
                kind: .desktop,
                displayName: "MacBook Pro",
                serviceName: "macbook-pro",
                endpointDescription: "192.168.1.42:8443"
            )
        ]
        renderInLiveWindow(
            TargetsSheetView(coordinator: coord),
            size: CGSize(width: 393, height: 2000),
            colorScheme: .dark
        )
        renderInLiveWindow(
            TargetsSheetView(coordinator: coord, initialShowAllModels: true),
            size: CGSize(width: 393, height: 2400),
            colorScheme: .dark
        )
        renderInLiveWindow(
            TargetsSheetView(coordinator: coord),
            size: CGSize(width: 260, height: 2200),
            colorScheme: .light,
            dynamicTypeSize: .accessibility2
        )

        // Paired harness selected + empty paired harnesses
        if let harnessID = coord.pairedHarnesses.first?.id {
            coord.activeTarget = .pairedHarness(id: harnessID)
            renderInLiveWindow(
                TargetsSheetView(coordinator: coord),
                size: CGSize(width: 393, height: 2000),
                colorScheme: .dark
            )
        }

        let emptyTargets = makeCoordinator()
        emptyTargets.pairedHarnesses = []
        renderInLiveWindow(
            TargetsSheetView(coordinator: emptyTargets),
            size: CGSize(width: 393, height: 1600),
            colorScheme: .light
        )
        #endif
    }

    // MARK: - ApprovalSheetView Coverage

    @Test @MainActor func approvalSheetViewAllRiskTiersAndResolutionStates() {
        #if canImport(UIKit)
        // No pending approval empty state
        let emptyCoord = makeCoordinator()
        emptyCoord.pendingApproval = nil
        renderInLiveWindow(ApprovalSheetView(coordinator: emptyCoord), colorScheme: .dark)

        // Standard approval (with session rule menu)
        let standard = makeCoordinator(scene: .approvalStandard)
        renderInLiveWindow(ApprovalSheetView(coordinator: standard), colorScheme: .dark)
        renderInLiveWindow(
            ApprovalSheetView(coordinator: standard),
            size: CGSize(width: 320, height: 1200),
            colorScheme: .light,
            dynamicTypeSize: .accessibility2
        )

        // High risk approval + hidden characters warning + error message
        let destructive = makeCoordinator(scene: .approvalDestructive)
        destructive.approvalErrorMessage = "Biometric verification was cancelled."
        renderInLiveWindow(ApprovalSheetView(coordinator: destructive), colorScheme: .dark)

        // Critical risk with hidden bidi character and short expiration
        let criticalCoord = makeCoordinator()
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        criticalCoord.presentApproval(
            ApprovalChallenge(
                challengeID: "chg-crit",
                sessionID: "sess-1",
                toolCallID: "tc-1",
                toolName: "bash",
                consequenceHeadline: "Delete cache directory",
                commandPreview: "rm -rf \u{202E}/tmp/cache",
                cwd: "/Users/dev/project",
                riskTier: .critical,
                sandboxKind: .unsandboxedApproved,
                argsBlake3: "deadbeef",
                issuedAtMs: nowMs,
                expiresAtMs: nowMs + 30_000,
                minHoldMs: 1400,
                macHex: "001122"
            )
        )
        renderInLiveWindow(ApprovalSheetView(coordinator: criticalCoord), colorScheme: .dark)

        // Settled states: approved, denied, expired, authenticating, submitting
        let states: [ApprovalResolutionState] = [
            .authenticating,
            .submitting,
            .approved(label: "Allowed once"),
            .denied,
            .expired
        ]
        for state in states {
            criticalCoord.approvalState = state
            renderInLiveWindow(ApprovalSheetView(coordinator: criticalCoord), colorScheme: .dark)
        }

        // Low-risk non-shell tool showing session-rule grant menu button
        let allowedChallenge = ApprovalChallenge(
            challengeID: "c1",
            sessionID: "s1",
            toolCallID: "t1",
            toolName: "write_file",
            consequenceHeadline: "Write file",
            commandPreview: "write",
            cwd: "/Users/dev/zdr",
            riskTier: .low,
            sandboxKind: .seatbeltOrLandlock,
            argsBlake3: "deadbeef",
            issuedAtMs: nowMs,
            expiresAtMs: nowMs + 125_000,
            minHoldMs: 0,
            macHex: "001122"
        )
        criticalCoord.approvalState = .pending
        criticalCoord.presentApproval(allowedChallenge)
        renderInLiveWindow(ApprovalSheetView(coordinator: criticalCoord), colorScheme: .dark)

        // Expired timestamp
        criticalCoord.approvalState = .pending
        criticalCoord.presentApproval(
            ApprovalChallenge(
                challengeID: "chg-exp",
                sessionID: "sess-1",
                toolCallID: "tc-2",
                toolName: "write_file",
                consequenceHeadline: "Update notes.md",
                commandPreview: "write notes.md",
                cwd: "/Users/dev",
                riskTier: .low,
                sandboxKind: .seatbeltOrLandlock,
                argsBlake3: "deadbeef",
                issuedAtMs: nowMs - 10_000,
                expiresAtMs: nowMs - 5_000,
                minHoldMs: 0,
                macHex: "001122"
            )
        )
        renderInLiveWindow(ApprovalSheetView(coordinator: criticalCoord), colorScheme: .light)

        // Direct pure helper assertions on ApprovalSheetView
        let approvalView = ApprovalSheetView(coordinator: criticalCoord)
        let blockedChallenge = ApprovalChallenge(
            challengeID: "c2",
            sessionID: "s1",
            toolCallID: "t2",
            toolName: "bash",
            consequenceHeadline: "List files",
            commandPreview: "ls",
            cwd: "/var/tmp",
            riskTier: .low,
            sandboxKind: .seatbeltOrLandlock,
            argsBlake3: "deadbeef",
            issuedAtMs: nowMs - 2_000,
            expiresAtMs: nowMs - 1_000,
            minHoldMs: 0,
            macHex: "001122"
        )
        #expect(approvalView.allowsSessionRuleGrant(for: allowedChallenge) == true)
        #expect(approvalView.allowsSessionRuleGrant(for: blockedChallenge) == false)
        #expect(approvalView.remainingSeconds(for: allowedChallenge, at: Date()) > 0)
        #expect(approvalView.remainingSeconds(for: blockedChallenge, at: Date()) == 0)
        #expect(approvalView.formatRemaining(0) == "Expired")
        #expect(approvalView.formatRemaining(125) == "02:05 remaining")
        #expect(approvalView.abbreviateHome("/Users/dev/project/app") == "~/project/app")
        #expect(approvalView.abbreviateHome("/Users/dev") == "~")
        #expect(approvalView.abbreviateHome("/var/tmp") == "/var/tmp")
        #endif
    }

    // MARK: - PairingSheetView, DeviceLoginSheetView, ManualAPIKeySheetView, ImageLightboxView Coverage

    @Test @MainActor func pairingDeviceLoginAndLightboxAllStates() {
        #if canImport(UIKit)
        let coord = makeCoordinator()
        let pending = PendingPairingVerification(
            harnessID: "h-1",
            displayName: "Mac Studio",
            verificationCode: "482 917",
            connectionLabel: "Direct Wi-Fi",
            expiresAt: Date().addingTimeInterval(300)
        )
        let pairingStates: [PairingFlowState] = [
            .scanning,
            .manualEntry,
            .connecting,
            .verifying(pending),
            .confirming,
            .paired(deviceName: "Mac Studio"),
            .failed(message: "Pairing code expired.")
        ]
        for state in pairingStates {
            coord.pairingState = state
            renderInLiveWindow(PairingSheetView(coordinator: coord), colorScheme: .dark)
        }
        coord.pairingState = .verifying(pending)
        renderInLiveWindow(PairingSheetView(coordinator: coord), colorScheme: .light)
        renderInLiveWindow(PairingSheetView(coordinator: coord).cameraDeniedPlaceholder, colorScheme: .dark)
        let bracketsPath = ViewfinderCornerBrackets().path(in: CGRect(x: 0, y: 0, width: 200, height: 200))
        #expect(!bracketsPath.isEmpty)

        // DeviceLoginSheetView across signedOut (idle, starting, error), authorizing, signedIn
        let loginCoord = makeCoordinator()
        loginCoord.cloudAuthState = .signedOut
        renderInLiveWindow(DeviceLoginSheetView(coordinator: loginCoord), colorScheme: .dark)
        renderInLiveWindow(
            DeviceLoginSheetView(
                coordinator: loginCoord,
                initialIsStarting: true,
                initialErrorMessage: "Unable to reach ZDR Cloud."
            ),
            colorScheme: .light
        )

        loginCoord.cloudAuthState = .authorizing(
            userCode: "ZDR-4242",
            verificationURL: URL(string: "https://zdr.sh/device")!,
            expiresAt: Date().addingTimeInterval(300)
        )
        renderInLiveWindow(DeviceLoginSheetView(coordinator: loginCoord), colorScheme: .light)

        loginCoord.cloudAuthState = .signedIn(email: "user@zdr.sh", accountName: "User", balanceEur: nil)
        renderInLiveWindow(DeviceLoginSheetView(coordinator: loginCoord), colorScheme: .dark)

        // ManualAPIKeySheetView (empty, filled/saving/error)
        renderInLiveWindow(ManualAPIKeySheetView(coordinator: loginCoord), colorScheme: .dark)
        renderInLiveWindow(
            ManualAPIKeySheetView(
                coordinator: loginCoord,
                initialAPIKey: "zdr-test-key",
                initialIsSaving: true,
                initialErrorMessage: "Invalid API key."
            ),
            colorScheme: .light
        )

        // WebAuthSessionPresenter cleanup
        let presenter = WebAuthSessionPresenter()
        presenter.close()

        // ImageLightboxView (zoomed, hidden chrome, saved, saving, error, copied, invalid data)
        let png = makeSamplePNGData()
        let payloadWithRegen = LightboxImagePayload(
            id: "img-1",
            prompt: "Minimalist obsidian pebble on warm linen",
            styleLabel: "Illustration",
            imageData: png,
            messageID: "m-1",
            imageItemID: "img-1"
        )
        #expect(payloadWithRegen.canRegenerate == true)
        renderInLiveWindow(
            ImageLightboxView(payload: payloadWithRegen, onRegenerate: {}, photoSaver: { _ in .saved }),
            colorScheme: .dark
        )
        renderInLiveWindow(
            ImageLightboxView(
                payload: payloadWithRegen,
                onRegenerate: {},
                photoSaver: { _ in .saved },
                initialScale: 2.0,
                initialChromeVisible: true,
                initialSaveState: .saved,
                initialCopiedImage: true
            ),
            colorScheme: .dark
        )
        renderInLiveWindow(
            ImageLightboxView(
                payload: payloadWithRegen,
                onRegenerate: {},
                photoSaver: { _ in .saved },
                initialChromeVisible: true,
                initialSaveState: .saving
            ),
            colorScheme: .dark
        )
        renderInLiveWindow(
            ImageLightboxView(
                payload: payloadWithRegen,
                onRegenerate: {},
                photoSaver: { _ in .permissionDenied },
                initialChromeVisible: true,
                initialSaveState: .error("Allow photo library access in Settings to save pictures.")
            ),
            colorScheme: .dark
        )
        renderInLiveWindow(
            ImageLightboxView(
                payload: payloadWithRegen,
                onRegenerate: nil,
                initialChromeVisible: false
            ),
            colorScheme: .dark
        )

        let payloadPhoto = LightboxImagePayload(
            id: "img-2",
            prompt: "",
            styleLabel: "",
            imageData: Data(),
            messageID: nil,
            imageItemID: nil
        )
        #expect(payloadPhoto.canRegenerate == false)
        renderInLiveWindow(ImageLightboxView(payload: payloadPhoto, onRegenerate: nil), colorScheme: .dark)

        // ImageLightboxView pure transform math, pasteboard & save state mapping
        var tf = LightboxTransformState()
        let boxSize = CGSize(width: 200, height: 300)
        #expect(tf.effectiveScale == 1.0)
        #expect(tf.effectiveOffset == .zero)
        tf.handleMagnifyChanged(2.0)
        #expect(tf.effectiveScale == 2.0)
        tf.handleMagnifyEnded(2.0, containerSize: boxSize)
        #expect(tf.settledScale == 2.0)
        tf.handleDragChanged(CGSize(width: 40, height: 20))
        #expect(tf.effectiveOffset == CGSize(width: 40, height: 20))
        let dismissedWhenZoomed = tf.handleDragEnded(
            translation: CGSize(width: 500, height: -500),
            predictedEndTranslation: .zero,
            containerSize: boxSize
        )
        #expect(!dismissedWhenZoomed)
        #expect(tf.settledOffset == CGSize(width: 100, height: -150))
        tf.handleMagnifyEnded(0.25, containerSize: boxSize)
        #expect(tf.settledScale == 1.0)
        #expect(tf.settledOffset == .zero)

        // Unzoomed vertical drag (no dismiss vs dismiss)
        tf.handleDragChanged(CGSize(width: 10, height: 40))
        #expect(tf.liveDragOffset == CGSize(width: 0, height: 40))
        #expect(
            tf.handleDragEnded(
                translation: CGSize(width: 0, height: 40),
                predictedEndTranslation: CGSize(width: 0, height: 60),
                containerSize: boxSize
            ) == false
        )
        #expect(
            tf.handleDragEnded(
                translation: CGSize(width: 0, height: 150),
                predictedEndTranslation: CGSize(width: 0, height: 240),
                containerSize: boxSize
            ) == true
        )

        tf.toggleDoubleTapZoom()
        #expect(tf.settledScale == 2.0)
        tf.toggleDoubleTapZoom()
        #expect(tf.settledScale == 1.0)

        // Degenerate magnification values guarded cleanly & zoom clamping 1.0...4.0
        tf.handleMagnifyChanged(.nan)
        tf.handleMagnifyChanged(-2.0)
        tf.handleMagnifyChanged(0)
        #expect(tf.effectiveScale == 1.0)
        tf.handleMagnifyEnded(10.0, containerSize: boxSize)
        #expect(tf.settledScale == 4.0)
        tf.handleMagnifyEnded(.infinity, containerSize: boxSize)
        #expect(tf.settledScale == 4.0)
        tf.handleMagnifyEnded(0.1, containerSize: boxSize)
        #expect(tf.settledScale == 1.0)

        // Unzoomed drag down then back up past origin must reset liveDragOffset to zero (no stuck offset)
        tf.handleDragChanged(CGSize(width: 0, height: 60))
        #expect(tf.liveDragOffset == CGSize(width: 0, height: 60))
        tf.handleDragChanged(CGSize(width: 0, height: -20))
        #expect(tf.liveDragOffset == .zero)

        // Simultaneous pinch + drag while magnifying past 1.02x must pan and NEVER swipe-dismiss
        tf.handleMagnifyChanged(1.8)
        tf.handleDragChanged(CGSize(width: 25, height: 180))
        #expect(tf.liveDragOffset == CGSize(width: 25, height: 180))
        #expect(
            tf.handleDragEnded(
                translation: CGSize(width: 25, height: 180),
                predictedEndTranslation: CGSize(width: 25, height: 300),
                containerSize: boxSize
            ) == false
        )
        tf.handleMagnifyEnded(0.5, containerSize: boxSize)
        #expect(tf.settledScale == 1.0)
        #expect(tf.settledOffset == .zero)

        let clamped = ImageLightboxView.clampedOffset(
            CGSize(width: 500, height: -500),
            scale: 2.0,
            size: boxSize
        )
        #expect(clamped.width == 100)
        #expect(clamped.height == -150)
        #expect(ImageLightboxView.nextDoubleTapScale(from: 1.0) == 2.0)
        #expect(ImageLightboxView.nextDoubleTapScale(from: 2.0) == 1.0)
        #expect(ImageLightboxView.saveStateAfterResult(.saved) == .saved)
        #expect(
            ImageLightboxView.saveStateAfterResult(.permissionDenied)
                == .error("Allow photo library access in Settings to save pictures.")
        )
        #expect(
            ImageLightboxView.saveStateAfterResult(.failed)
                == .error("Could not save picture to Photos.")
        )
        #expect(ImageLightboxView.copyPNGToPasteboard(uiImage: UIImage(data: png), fallbackData: png) == true)
        #expect(ImageLightboxView.copyPNGToPasteboard(uiImage: nil, fallbackData: png) == true)
        #expect(ImageLightboxView.copyPNGToPasteboard(uiImage: nil, fallbackData: Data()) == false)

        // LightboxImagePayload factories
        let photoItem = AttachedPhotoItem(filename: "desk.jpg", jpegData: png)
        let photoPayload = LightboxImagePayload.forAttachedPhoto(photoItem)
        #expect(!photoPayload.canRegenerate)
        #expect(photoPayload.styleLabel == "Photo")

        let genWithData = GeneratedImageItem(prompt: "Pebble", style: .illustration, pngData: png, isGenerating: false)
        let genPayload = LightboxImagePayload.forGeneratedImage(genWithData, messageID: "msg-1")
        #expect(genPayload?.canRegenerate == true)
        let genWithoutData = GeneratedImageItem(prompt: "Pebble", style: .sketch, pngData: nil, isGenerating: true)
        #expect(LightboxImagePayload.forGeneratedImage(genWithoutData, messageID: "msg-1") == nil)
        #endif
    }

    @Test @MainActor func lightboxViewModelFullInteractionLifecycle() async {
        let png = makeSamplePNGData()
        #if canImport(UIKit)
        let uiImage = UIImage(data: png)
        #else
        let uiImage: UIImage? = nil
        #endif

        // 1. Save success + auto-reset after short delay
        let vm = LightboxViewModel(
            photoSaver: { _ in .saved },
            feedbackResetDelay: .milliseconds(25)
        )
        vm.toggleChrome()
        #expect(vm.chromeVisible == false)
        vm.toggleChrome()
        #expect(vm.chromeVisible == true)

        vm.toggleDoubleTapZoom()
        #expect(vm.transform.settledScale == 2.0)
        vm.toggleDoubleTapZoom()
        #expect(vm.transform.settledScale == 1.0)

        await vm.saveToPhotos(imageData: png)
        #expect(vm.saveState == .saved)
        #expect(vm.successHapticTick == 1)

        vm.copyImageToPasteboard(uiImage: uiImage, fallbackData: png)
        #expect(vm.copiedImage == true)
        for _ in 0..<40 where vm.saveState != .idle || vm.copiedImage {
            try? await Task.sleep(for: .milliseconds(20))
        }
        #expect(vm.saveState == .idle)
        #expect(vm.copiedImage == false)

        // Empty data copy is a no-op
        vm.copyImageToPasteboard(uiImage: nil, fallbackData: Data())
        #expect(vm.copiedImage == false)
        vm.cancelFeedbackReset()

        // 2. Permission denied & error dismiss
        let deniedVM = LightboxViewModel(photoSaver: { _ in .permissionDenied })
        await deniedVM.saveToPhotos(imageData: png)
        #expect(deniedVM.saveState == .error("Allow photo library access in Settings to save pictures."))
        deniedVM.dismissError()
        #expect(deniedVM.saveState == .idle)

        // 3. Save failure
        let failedVM = LightboxViewModel(photoSaver: { _ in .failed })
        await failedVM.saveToPhotos(imageData: png)
        #expect(failedVM.saveState == .error("Could not save picture to Photos."))

        // 4. LightboxViewModel transform delegation, close, regenerate, startSaveToPhotos & concurrent guard
        let boxSize = CGSize(width: 200, height: 300)
        let actionVM = LightboxViewModel(
            photoSaver: { _ in
                try? await Task.sleep(for: .milliseconds(30))
                return .saved
            },
            feedbackResetDelay: .seconds(5)
        )
        actionVM.handleMagnifyChanged(2.0)
        #expect(actionVM.transform.effectiveScale == 2.0)
        actionVM.handleMagnifyEnded(2.0, containerSize: boxSize)
        #expect(actionVM.transform.settledScale == 2.0)
        actionVM.handleDragChanged(CGSize(width: 30, height: 15))
        #expect(actionVM.handleDragEnded(
            translation: CGSize(width: 30, height: 15),
            predictedEndTranslation: .zero,
            containerSize: boxSize
        ) == false)
        actionVM.handleMagnifyEnded(0.5, containerSize: boxSize)
        #expect(actionVM.handleDragEnded(
            translation: CGSize(width: 0, height: 150),
            predictedEndTranslation: CGSize(width: 0, height: 220),
            containerSize: boxSize
        ) == true)

        var closed = false
        var regenerated = false
        actionVM.triggerClose { closed = true }
        #expect(closed)
        actionVM.triggerRegenerate(dismiss: { closed = false }, onRegenerate: { regenerated = true })
        #expect(!closed)
        #expect(regenerated)

        // Concurrent save guard + cancellation on disappear
        actionVM.startSaveToPhotos(imageData: png)
        try? await Task.sleep(for: .milliseconds(5))
        // Second call while saving is ignored cleanly
        actionVM.startSaveToPhotos(imageData: png)
        await actionVM.saveToPhotos(imageData: png)
        try? await Task.sleep(for: .milliseconds(45))
        #expect(actionVM.saveState == .saved)

        let cancelVM = LightboxViewModel(
            photoSaver: { _ in
                try? await Task.sleep(for: .milliseconds(200))
                return .saved
            }
        )
        cancelVM.startSaveToPhotos(imageData: png)
        try? await Task.sleep(for: .milliseconds(5))
        cancelVM.cancelFeedbackReset()
        try? await Task.sleep(for: .milliseconds(15))
        #expect(cancelVM.saveState != .saved)
    }

    @Test @MainActor func rootCanvasUIStateFullLifecycle() async {
        let coord = makeCoordinator(scene: .canvasEmpty)
        let ui = RootCanvasUIState()

        // modalSheet routing
        #expect(RootCanvasUIState.modalSheet(from: nil) == nil)
        #expect(RootCanvasUIState.modalSheet(from: .sessionDrawer) == nil)
        #expect(RootCanvasUIState.modalSheet(from: .settings) == .settings)

        RootCanvasUIState.applyModalSheet(.settings, to: coord)
        #expect(coord.activeSheet == .settings)
        RootCanvasUIState.applyModalSheet(nil, to: coord)
        #expect(coord.activeSheet == nil)
        coord.activeSheet = .sessionDrawer
        RootCanvasUIState.applyModalSheet(nil, to: coord)
        #expect(coord.activeSheet == .sessionDrawer)

        // open/close/settings sidebar + edge drags (open/cancel) + close drags (close/cancel)
        ui.closeSidebar(on: coord)
        #expect(coord.activeSheet == nil)

        _ = ui.sidebarDrag.updateEdgeOpenDrag(isSidebarOpen: false, hasActiveSheet: false, startX: 8, translation: CGSize(width: 20, height: 0), width: 320)
        #expect(ui.finishEdgeOpenDrag(on: coord, translationX: 20, predictedX: 20, width: 320) == false)

        _ = ui.sidebarDrag.updateEdgeOpenDrag(isSidebarOpen: false, hasActiveSheet: false, startX: 8, translation: CGSize(width: 150, height: 0), width: 320)
        #expect(ui.finishEdgeOpenDrag(on: coord, translationX: 150, predictedX: 200, width: 320) == true)
        #expect(coord.activeSheet == .sessionDrawer)

        ui.sidebarDrag.updateCloseDrag(isSidebarOpen: true, translationX: -20, width: 320)
        #expect(ui.finishCloseDrag(on: coord, translationX: -20, predictedX: -20, width: 320) == false)

        ui.sidebarDrag.updateCloseDrag(isSidebarOpen: true, translationX: -150, width: 320)
        #expect(ui.finishCloseDrag(on: coord, translationX: -150, predictedX: -200, width: 320) == true)
        #expect(coord.activeSheet == nil)

        ui.openSidebar(on: coord)
        ui.openSettingsFromSidebar(on: coord)
        #expect(coord.activeSheet == .settings)

        // expandDiff, photos, generated images, external URLs, copy reset
        let diff = FileDiffRecord(
            path: "App.swift",
            addedLines: 3,
            removedLines: 1,
            unifiedDiff: "+line",
            beforeBlake3: nil,
            afterBlake3: "abc"
        )
        ui.expandDiff(diff)
        #expect(ui.expandedDiff?.filePath == "App.swift")

        let png = makeSamplePNGData()
        let photo = AttachedPhotoItem(filename: "pic.jpg", jpegData: png)
        #expect(ui.presentAttachedPhoto(at: -1, in: [photo]) == false)
        #expect(ui.presentAttachedPhoto(at: 0, in: [photo]) == true)

        let genReady = GeneratedImageItem(prompt: "Rock", style: .illustration, pngData: png, isGenerating: false)
        let genLoading = GeneratedImageItem(prompt: "Rock", style: .illustration, pngData: nil, isGenerating: true)
        #expect(ui.presentGeneratedImage(genLoading, messageID: "m1") == false)
        #expect(ui.presentGeneratedImage(genReady, messageID: "m1") == true)

        ui.presentExternalURL(URL(string: "javascript:alert(1)")!)
        #expect(ui.pendingExternalURL == nil)
        ui.presentExternalURL(URL(string: "https://zdr.sh/docs")!)
        #expect(ui.pendingExternalURL?.displayHost == "zdr.sh")

        let msg = ChatMessage(id: "m-copy", role: .assistant, text: "Hello ZDR")
        ui.copyMessageText(msg, resetDelay: .milliseconds(25))
        #expect(ui.copiedMessageID == "m-copy")
        for _ in 0..<40 where ui.copiedMessageID != nil {
            try? await Task.sleep(for: .milliseconds(20))
        }
        #expect(ui.copiedMessageID == nil)
        ui.cancelCopyReset()

        // resetTransientOverlays clears every modal/copied state on session switch or burn
        ui.expandDiff(diff)
        _ = ui.presentAttachedPhoto(at: 0, in: [photo])
        ui.presentExternalURL(URL(string: "https://zdr.sh/docs")!)
        ui.copyMessageText(msg, resetDelay: .seconds(5))
        ui.resetTransientOverlays()
        #expect(ui.copiedMessageID == nil)
        #expect(ui.expandedDiff == nil)
        #expect(ui.lightboxImage == nil)
        #expect(ui.pendingExternalURL == nil)

        // Latched isolation flags & scroll-to-bottom token
        #expect(ui.hasMessages == false)
        ui.updateHasMessages(true)
        #expect(ui.hasMessages == true)
        ui.updateHasMessages(true)
        #expect(ui.hasMessages == true)
        ui.updateHasMessages(false)
        #expect(ui.hasMessages == false)

        #expect(ui.hasComposerDraft == false)
        ui.updateHasComposerDraft(true)
        #expect(ui.hasComposerDraft == true)
        ui.updateHasComposerDraft(true)
        ui.updateHasComposerDraft(false)
        #expect(ui.hasComposerDraft == false)

        let beforeToken = ui.scrollToBottomToken
        ui.requestScrollToBottom()
        #expect(ui.scrollToBottomToken == beforeToken &+ 1)

        let unlaunchedUI = RootCanvasUIState(hasLaunched: false)
        #expect(unlaunchedUI.hasLaunched == false)
        unlaunchedUI.markLaunched()
        #expect(unlaunchedUI.hasLaunched == true)
        unlaunchedUI.markLaunched()
        #expect(unlaunchedUI.hasLaunched == true)

        // Streaming milestone haptic tracker (first token once, none during tokens, completed once, reset)
        var tracker = StreamHapticMilestoneTracker()
        let emptyAssistant = ChatMessage(id: "s-1", role: .assistant, text: "", isStreaming: true)
        let firstTokenAssistant = ChatMessage(id: "s-1", role: .assistant, text: "Hello", isStreaming: true)
        let moreTokensAssistant = ChatMessage(id: "s-1", role: .assistant, text: "Hello world", isStreaming: true)
        let finishedAssistant = ChatMessage(id: "s-1", role: .assistant, text: "Hello world", isStreaming: false)
        #expect(tracker.evaluate(lastMessage: emptyAssistant, isGenerating: true) == .none)
        #expect(tracker.evaluate(lastMessage: firstTokenAssistant, isGenerating: true) == .firstToken)
        #expect(tracker.evaluate(lastMessage: moreTokensAssistant, isGenerating: true) == .none)
        #expect(tracker.evaluate(lastMessage: finishedAssistant, isGenerating: false) == .completed)
        #expect(tracker.evaluate(lastMessage: finishedAssistant, isGenerating: false) == .none)
        #expect(tracker.evaluate(lastMessage: firstTokenAssistant, isGenerating: true) == .firstToken)
        tracker.reset()
        #expect(tracker.evaluate(lastMessage: finishedAssistant, isGenerating: false) == .none)
    }

    @Test @MainActor func isolatedCanvasViewsAndSmoothAutoFollowStateMachine() {
        // 1. StreamScrollMetrics: non-scrollable vs scrollable at top, bottom, mid-scroll, and keyboard inset
        let shortMetrics = StreamScrollMetrics(
            contentHeight: 300,
            contentOffsetY: -110,
            containerHeight: 852,
            topInset: 110,
            bottomInset: 90
        )
        #expect(!shortMetrics.isScrollable)
        #expect(shortMetrics.distanceFromBottom == 0)

        let atBottom = StreamScrollMetrics(
            contentHeight: 2000,
            contentOffsetY: 1238,
            containerHeight: 852,
            topInset: 110,
            bottomInset: 90
        )
        #expect(atBottom.isScrollable)
        #expect(atBottom.distanceFromBottom == 0)

        let scrolledUp = StreamScrollMetrics(
            contentHeight: 2000,
            contentOffsetY: 1080,
            containerHeight: 852,
            topInset: 110,
            bottomInset: 90
        )
        #expect(scrolledUp.isScrollable)
        #expect(scrolledUp.distanceFromBottom == 158)

        let geometryMetrics = StreamScrollMetrics(
            geometry: ScrollGeometry(
                contentOffset: CGPoint(x: 0, y: 1200),
                contentSize: CGSize(width: 393, height: 2000),
                contentInsets: EdgeInsets(top: 110, leading: 0, bottom: 90, trailing: 0),
                containerSize: CGSize(width: 393, height: 852)
            )
        )
        #expect(geometryMetrics.isScrollable)
        #expect(geometryMetrics.distanceFromBottom == 38)

        // 2. StreamAutoFollowState: never flashes orb during streaming growth; detaches only on user drag
        var state = StreamAutoFollowState(isAutoFollowing: true)
        #expect(state.isAutoFollowing)
        #expect(!state.showScrollToBottomOrb)

        // Initial resting geometry at bottom -> no scroll needed
        #expect(state.handleGeometryChange(metrics: atBottom, isStreaming: true) == false)
        #expect(!state.showScrollToBottomOrb)

        // Streaming content grows by +40pt -> lags behind bottom by 40pt (> 6pt) -> smooth follow triggered, orb stays hidden!
        let grownWithLag = StreamScrollMetrics(
            contentHeight: 2040,
            contentOffsetY: 1238,
            containerHeight: 852,
            topInset: 110,
            bottomInset: 90
        )
        #expect(state.handleGeometryChange(metrics: grownWithLag, isStreaming: true) == true)
        #expect(state.isAutoFollowing)
        #expect(!state.showScrollToBottomOrb)

        // Even a huge 320pt code block jump during streaming does NOT flash the scroll-to-bottom orb!
        let hugeGrowth = StreamScrollMetrics(
            contentHeight: 2360,
            contentOffsetY: 1238,
            containerHeight: 852,
            topInset: 110,
            bottomInset: 90
        )
        #expect(state.handleGeometryChange(metrics: hugeGrowth, isStreaming: true) == true)
        #expect(state.isAutoFollowing)
        #expect(!state.showScrollToBottomOrb)

        // While animating follow scroll with unchanged height, do NOT re-trigger every frame
        state.handleScrollPhaseChange(to: .animating, distanceFromBottom: 20, isScrollable: true)
        #expect(state.isAnimatingScroll)
        let midGlide = StreamScrollMetrics(
            contentHeight: 2360,
            contentOffsetY: 1580,
            containerHeight: 852,
            topInset: 110,
            bottomInset: 90
        )
        #expect(state.handleGeometryChange(metrics: midGlide, isStreaming: true) == false)

        // Idle with remaining lag while still streaming -> catches up cleanly
        state.handleScrollPhaseChange(to: .idle, distanceFromBottom: 18, isScrollable: true)
        #expect(!state.isAnimatingScroll)
        #expect(state.handleGeometryChange(metrics: midGlide, isStreaming: true) == true)

        // User places finger down (.tracking) -> pauses auto-follow without detaching
        state.handleScrollPhaseChange(to: .tracking, distanceFromBottom: 0, isScrollable: true)
        #expect(state.isUserScrolling)
        #expect(state.handleGeometryChange(metrics: grownWithLag, isStreaming: true) == false)

        // User drags upward past 96pt threshold -> detaches & shows orb
        state.handleScrollPhaseChange(to: .interacting, distanceFromBottom: 158, isScrollable: true)
        #expect(!state.isAutoFollowing)
        #expect(state.showScrollToBottomOrb)

        // User coasts still above threshold -> stays detached
        state.handleScrollPhaseChange(to: .decelerating, distanceFromBottom: 120, isScrollable: true)
        #expect(!state.isAutoFollowing)
        #expect(state.showScrollToBottomOrb)

        // User lifts finger while detached -> stays detached and geometry growth does NOT yank scroll
        state.handleScrollPhaseChange(to: .idle, distanceFromBottom: 120, isScrollable: true)
        #expect(!state.isUserScrolling)
        #expect(!state.isAutoFollowing)
        #expect(state.showScrollToBottomOrb)
        #expect(state.handleGeometryChange(metrics: scrolledUp, isStreaming: true) == false)
        #expect(state.showScrollToBottomOrb)

        // User scrolls back down within 48pt threshold -> reattaches cleanly
        state.handleScrollPhaseChange(to: .interacting, distanceFromBottom: 32, isScrollable: true)
        #expect(state.isAutoFollowing)
        #expect(!state.showScrollToBottomOrb)

        // Non-scrollable shrink resets cleanly
        state.handleScrollPhaseChange(to: .interacting, distanceFromBottom: 0, isScrollable: false)
        #expect(state.isAutoFollowing)
        #expect(!state.showScrollToBottomOrb)
        state.handleScrollPhaseChange(to: .idle, distanceFromBottom: 0, isScrollable: false)
        #expect(state.handleGeometryChange(metrics: shortMetrics, isStreaming: false) == false)

        // Explicit pinToBottom and resetForSessionSwitch clear detached & stale content height state
        var detached = StreamAutoFollowState(isAutoFollowing: false)
        #expect(detached.showScrollToBottomOrb)
        #expect(detached.handleGeometryChange(metrics: shortMetrics, isStreaming: false) == false)
        #expect(detached.showScrollToBottomOrb)
        detached.lastContentHeight = 2400
        #expect(detached.handleGeometryChange(metrics: shortMetrics, isStreaming: false) == false)
        #expect(detached.isAutoFollowing)
        #expect(!detached.showScrollToBottomOrb)
        detached.isAutoFollowing = false
        detached.showScrollToBottomOrb = true
        detached.pinToBottom()
        #expect(detached.isAutoFollowing)
        #expect(!detached.showScrollToBottomOrb)
        detached.lastContentHeight = 1800
        detached.isAutoFollowing = false
        detached.showScrollToBottomOrb = true
        detached.resetForSessionSwitch()
        #expect(detached.isAutoFollowing)
        #expect(!detached.showScrollToBottomOrb)
        #expect(detached.lastContentHeight == 0)
        #expect(StreamScrollMetrics.zero.contentHeight == 0)
        #expect(!StreamScrollMetrics.zero.isScrollable)

        // 3. Direct rendering of IsolatedTopBarView, IsolatedComposerBarView, and IsolatedConversationStreamView
        #if canImport(UIKit)
        struct IsolatedHostHarness: View {
            @Bindable var coordinator: HarnessCoordinator
            let canvasState: RootCanvasUIState
            let initialIsNearBottom: Bool
            @FocusState private var focused: Bool

            var body: some View {
                VStack(spacing: 0) {
                    IsolatedTopBarView(
                        coordinator: coordinator,
                        canvasState: canvasState,
                        onOpenSidebar: {},
                        onSelectTarget: {},
                        onNewSession: {}
                    )
                    IsolatedConversationStreamView(
                        coordinator: coordinator,
                        canvasState: canvasState,
                        isComposerFocused: $focused,
                        initialIsNearBottom: initialIsNearBottom
                    )
                    IsolatedComposerBarView(
                        coordinator: coordinator,
                        canvasState: canvasState,
                        isComposerFocused: $focused,
                        onOpenDeviceLogin: {},
                        onOpenTargetSwitcher: {}
                    )
                }
            }
        }

        let liveCoord = makeCoordinator(scene: .canvasStreamingTools)
        liveCoord.isGenerating = true
        liveCoord.activeStatusVerb = "Thinking"
        liveCoord.thinkingElapsedSeconds = 5
        liveCoord.messages.append(
            ChatMessage(
                id: "stream-live-1",
                role: .assistant,
                text: "Streaming smoothly with zero composer flicker.",
                isStreaming: true
            )
        )
        let liveUIState = RootCanvasUIState(hasMessages: true, hasComposerDraft: false)
        renderInLiveWindow(
            IsolatedHostHarness(coordinator: liveCoord, canvasState: liveUIState, initialIsNearBottom: true),
            colorScheme: .dark
        )
        renderInLiveWindow(
            IsolatedHostHarness(coordinator: liveCoord, canvasState: liveUIState, initialIsNearBottom: false),
            colorScheme: .light,
            dynamicTypeSize: .accessibility2
        )

        // 4. Live streaming lifecycle mutation inside mounted window (exercises scroll-to-bottom,
        // first-token haptic, completion haptic, and session switch onChange hooks)
        if let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first {
            let streamCoord = makeCoordinator(scene: .canvasEmpty)
            let streamView = RootAgentView(coordinator: streamCoord, initialHasLaunched: false)
                .preferredColorScheme(.dark)
                .environment(\.colorScheme, .dark)
                .environment(\.zdrHapticsEnabled, true)
            let window = UIWindow(windowScene: scene)
            window.frame = CGRect(origin: .zero, size: CGSize(width: 393, height: 852))
            let host = UIHostingController(rootView: streamView)
            host.view.frame = window.bounds
            window.rootViewController = host
            window.isHidden = false
            window.makeKeyAndVisible()

            let pump: () -> Void = {
                host.view.setNeedsLayout()
                host.view.layoutIfNeeded()
                RunLoop.main.run(until: Date().addingTimeInterval(0.025))
            }

            pump()
            // User sends message -> empty canvas cross-fades to stream
            streamCoord.messages.append(ChatMessage(id: "u-live", role: .user, text: "Explain Swift 6 actors"))
            streamCoord.isGenerating = true
            streamCoord.activeStatusVerb = "Thinking"
            streamCoord.thinkingElapsedSeconds = 1
            pump()

            // Assistant placeholder with reasoning -> thinking row yields to live reasoning box
            streamCoord.messages.append(
                ChatMessage(
                    id: "a-live",
                    role: .assistant,
                    text: "",
                    reasoning: "Structuring isolation rules.",
                    reasoningDurationSeconds: 1,
                    isStreaming: true
                )
            )
            pump()

            // First prose token arrives -> first-token milestone haptic fires once
            streamCoord.messages[1].text = "Actors isolate mutable state."
            streamCoord.activeStatusVerb = nil
            pump()

            // Stream completes -> completion milestone haptic fires once
            streamCoord.messages[1].isStreaming = false
            streamCoord.isGenerating = false
            pump()

            // Switch session -> resets auto-follow, haptic tracker, and baseline IDs
            streamCoord.startNewSession()
            pump()

            // Dismissing .pairing sheet while .verifying cancels orphaned pairing cleanly
            streamCoord.pairingState = .verifying(
                PendingPairingVerification(
                    harnessID: "h-cancel",
                    displayName: "Mac Studio",
                    verificationCode: "123 456",
                    connectionLabel: "Direct Wi-Fi",
                    expiresAt: Date().addingTimeInterval(300)
                )
            )
            streamCoord.activeSheet = .pairing
            pump()
            streamCoord.activeSheet = nil
            pump()

            window.isHidden = true
            window.rootViewController = nil
        }

        // 5. Rapid New Chat during streaming & dictation, dictation error dismiss, photo/attachment edge cases
        let rapidCoord = makeCoordinator(scene: .canvasStreamingTools)
        rapidCoord.isGenerating = true
        rapidCoord.isDictating = true
        rapidCoord.dictationError = "Microphone unavailable."
        rapidCoord.addPhoto(filename: "p1.jpg", jpegData: makeSamplePNGData())
        rapidCoord.addAttachment(name: "notes.md", textContent: "# Notes")
        #expect(rapidCoord.pendingPhotos.count == 1)
        #expect(rapidCoord.pendingAttachments.count == 1)

        // Remove individual photo & attachment, dismiss dictation error
        if let firstPhoto = rapidCoord.pendingPhotos.first {
            rapidCoord.removePhoto(id: firstPhoto.id)
        }
        rapidCoord.removeAttachment("notes.md")
        rapidCoord.dictationError = nil
        #expect(rapidCoord.pendingPhotos.isEmpty)
        #expect(rapidCoord.pendingAttachments.isEmpty)
        #expect(rapidCoord.dictationError == nil)

        // Rapid New Chat cancels active generation & dictation cleanly and starts fresh session
        rapidCoord.addPhoto(filename: "p2.jpg", jpegData: makeSamplePNGData())
        let previousSessionID = rapidCoord.activeSessionID
        rapidCoord.startNewSession()
        #expect(rapidCoord.activeSessionID != previousSessionID)
        #expect(!rapidCoord.isGenerating)
        #expect(!rapidCoord.isDictating)
        #expect(rapidCoord.messages.isEmpty)
        #expect(rapidCoord.pendingPhotos.isEmpty)
        #endif
    }

    @Test @MainActor func photoSaverAndAuthHelpersAllBranches() async {
        // ZDRPhotoLibrarySaver all branches (authorized saved, limited saved, denied, write failure)
        struct SaveFailure: Error {}
        let png = makeSamplePNGData()
        let saved = await ZDRPhotoLibrarySaver.saveImageData(
            png,
            requestAuthorization: { .authorized },
            performWrite: { _ in }
        )
        #expect(saved == .saved)

        let limitedSaved = await ZDRPhotoLibrarySaver.saveImageData(
            png,
            requestAuthorization: { .limited },
            performWrite: { _ in }
        )
        #expect(limitedSaved == .saved)

        let denied = await ZDRPhotoLibrarySaver.saveImageData(
            png,
            requestAuthorization: { .denied },
            performWrite: { _ in }
        )
        #expect(denied == .permissionDenied)

        let failed = await ZDRPhotoLibrarySaver.saveImageData(
            png,
            requestAuthorization: { .authorized },
            performWrite: { _ in throw SaveFailure() }
        )
        #expect(failed == .failed)

        // ManualAPIKeySheetView.submitAPIKey error branch (empty key rejected locally)
        let coord = makeCoordinator()
        let keyError = await ManualAPIKeySheetView.submitAPIKey("   ", to: coord)
        #expect(keyError != nil)

        // DeviceLoginSheetView.startSignIn failure branch using offline mock transport
        final class OfflineURLProtocol: URLProtocol {
            override class func canInit(with request: URLRequest) -> Bool { true }
            override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
            override func startLoading() {
                client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
            }
            override func stopLoading() {}
        }
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [OfflineURLProtocol.self]
        if let offlineTransport = try? ZDRCloudTransport(session: URLSession(configuration: cfg)) {
            let offlineCoord = HarnessCoordinator(
                keychain: InMemoryKeychainStorage(),
                userDefaults: UserDefaults(suiteName: "zdr.test.offline.\(UUID().uuidString)") ?? .standard,
                cloudTransport: offlineTransport,
                allowLoopbackForTesting: true
            )
            let loginResult = await DeviceLoginSheetView.startSignIn(with: offlineCoord)
            if case .success = loginResult {
                Issue.record("Expected offline device login start to fail")
            }
        }

        // DeviceLoginSheetView.startSignIn & ManualAPIKeySheetView.submitAPIKey success branches
        final class SuccessAuthURLProtocol: URLProtocol {
            override class func canInit(with request: URLRequest) -> Bool { true }
            override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
            override func startLoading() {
                guard let url = request.url else { return }
                let body: String
                if url.path.contains("/device/token") || url.path.contains("/device/poll") {
                    body = """
                    {"error":"authorization_pending"}
                    """
                } else if url.path.contains("/device") {
                    body = """
                    {"device_code":"dc-123","user_code":"ZDR-7777","verification_uri":"https://zdr.sh/app/device","verification_uri_complete":"https://zdr.sh/app/device?code=ZDR-7777","expires_in":300,"interval":60}
                    """
                } else if url.path.contains("/models") {
                    body = """
                    {"data":[{"id":"zdr/claude-sonnet-4","name":"Claude Sonnet 4"}]}
                    """
                } else {
                    body = """
                    {"email":"tester@zdr.sh","account_name":"Tester","balance_eur":12.0}
                    """
                }
                let response = HTTPURLResponse(
                    url: url,
                    statusCode: 200,
                    httpVersion: "HTTP/1.1",
                    headerFields: ["Content-Type": "application/json"]
                )!
                client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: Data(body.utf8))
                client?.urlProtocolDidFinishLoading(self)
            }
            override func stopLoading() {}
        }
        let okCfg = URLSessionConfiguration.ephemeral
        okCfg.protocolClasses = [SuccessAuthURLProtocol.self]
        if let okTransport = try? ZDRCloudTransport(session: URLSession(configuration: okCfg)) {
            let okCoord = HarnessCoordinator(
                keychain: InMemoryKeychainStorage(),
                userDefaults: UserDefaults(suiteName: "zdr.test.okauth.\(UUID().uuidString)") ?? .standard,
                cloudTransport: okTransport,
                allowLoopbackForTesting: true
            )
            let startResult = await DeviceLoginSheetView.startSignIn(with: okCoord)
            if case .failure(let error) = startResult {
                Issue.record("Expected mock device login start to succeed: \(error)")
            }
            okCoord.cancelCloudDeviceLogin()

            let saveErr = await ManualAPIKeySheetView.submitAPIKey("zdr-valid-mock-key-1234", to: okCoord)
            #expect(saveErr == nil)
        }

        // WebAuthSessionPresenter anchor lookup
        #if canImport(UIKit)
        let presenter = WebAuthSessionPresenter()
        let dummySession = ASWebAuthenticationSession(
            url: URL(string: "https://zdr.sh/device")!,
            callbackURLScheme: "zdr"
        ) { _, _ in }
        let anchor = presenter.presentationAnchor(for: dummySession)
        #expect(anchor.windowScene != nil)
        presenter.close()
        #endif
    }

    // MARK: - Build 10: OnboardingSetupView & OnboardingFlowController Coverage

    @Test @MainActor func onboardingSetupViewAllStepsStatesAndAppearances() async {
        #if canImport(UIKit)
        // 1. Step 0 Welcome (Dark, Warm Paper Light, AX2, launch reveal false/true)
        let freshCoord = makeCoordinator()
        freshCoord.cloudAuthState = .signedOut
        freshCoord.pairedHarnesses = []
        renderInLiveWindow(
            OnboardingSetupView(
                coordinator: freshCoord,
                onPairComputer: {},
                onComplete: {},
                initialStep: .welcome,
                initialHasAppeared: false
            ),
            colorScheme: .dark
        )
        renderInLiveWindow(
            OnboardingSetupView(
                coordinator: freshCoord,
                onPairComputer: {},
                onComplete: {},
                initialStep: .welcome,
                initialHasAppeared: true
            ),
            colorScheme: .light
        )
        renderInLiveWindow(
            OnboardingSetupView(
                coordinator: freshCoord,
                onPairComputer: {},
                onComplete: {},
                initialStep: .welcome,
                initialHasAppeared: true
            ),
            colorScheme: .dark,
            dynamicTypeSize: .accessibility2
        )

        // 2. Step 1 Connect: choice stack, device login error, inline API key (empty, verifying, error), AX2
        renderInLiveWindow(
            OnboardingSetupView(
                coordinator: freshCoord,
                onPairComputer: {},
                onComplete: {},
                initialStep: .connect,
                initialHasAppeared: true,
                initialDeviceLoginError: "Unable to reach ZDR Cloud."
            ),
            colorScheme: .dark
        )
        renderInLiveWindow(
            OnboardingSetupView(
                coordinator: freshCoord,
                onPairComputer: {},
                onComplete: {},
                initialStep: .connect,
                initialHasAppeared: true,
                initialShowInlineAPIKey: true,
                initialAPIKey: "zdr-test-key",
                initialIsVerifyingAPIKey: true,
                initialAPIKeyError: "Invalid API key."
            ),
            colorScheme: .light
        )
        renderInLiveWindow(
            OnboardingSetupView(
                coordinator: freshCoord,
                onPairComputer: {},
                onComplete: {},
                initialStep: .connect,
                initialHasAppeared: true,
                initialShowInlineAPIKey: true
            ),
            colorScheme: .dark,
            dynamicTypeSize: .accessibility2
        )

        // 3. Step 1 Connect: inline Device Login authorizing state (Dark, Light, narrow 260pt stacked)
        let authCoord = makeCoordinator()
        authCoord.cloudAuthState = .authorizing(
            userCode: "ZDR-8842",
            verificationURL: URL(string: "https://zdr.sh/app/device")!,
            expiresAt: Date().addingTimeInterval(300)
        )
        renderInLiveWindow(
            OnboardingSetupView(
                coordinator: authCoord,
                onPairComputer: {},
                onComplete: {},
                initialStep: .connect,
                initialHasAppeared: true
            ),
            colorScheme: .dark
        )
        renderInLiveWindow(
            OnboardingSetupView(
                coordinator: authCoord,
                onPairComputer: {},
                onComplete: {},
                initialStep: .connect,
                initialHasAppeared: true
            ),
            size: CGSize(width: 260, height: 1100),
            colorScheme: .light,
            dynamicTypeSize: .accessibility2
        )

        // 4. Step 2 Ready: signed-in, skipped local pairing, paired harness, AX2, narrow 260pt
        let signedInCoord = makeCoordinator(scene: .settings)
        renderInLiveWindow(
            OnboardingSetupView(
                coordinator: signedInCoord,
                onPairComputer: {},
                onComplete: {},
                initialStep: .ready,
                initialHasAppeared: true
            ),
            colorScheme: .dark
        )
        renderInLiveWindow(
            OnboardingSetupView(
                coordinator: signedInCoord,
                onPairComputer: {},
                onComplete: {},
                initialStep: .ready,
                initialHasAppeared: true
            ),
            size: CGSize(width: 260, height: 1200),
            colorScheme: .light,
            dynamicTypeSize: .accessibility2
        )

        let skippedCoord = makeCoordinator()
        skippedCoord.cloudAuthState = .signedOut
        skippedCoord.pairedHarnesses = []
        renderInLiveWindow(
            OnboardingSetupView(
                coordinator: skippedCoord,
                onPairComputer: {},
                onComplete: {},
                initialStep: .ready,
                initialHasAppeared: true
            ),
            colorScheme: .light
        )

        let pairedOnlyCoord = makeCoordinator()
        pairedOnlyCoord.cloudAuthState = .signedOut
        pairedOnlyCoord.pairedHarnesses = [
            PairedHarnessStatus(id: "h-mac", displayName: "Mac Studio", kind: .desktop, isOnline: true, connectionLabel: "Direct Wi-Fi")
        ]
        renderInLiveWindow(
            OnboardingSetupView(
                coordinator: pairedOnlyCoord,
                onPairComputer: {},
                onComplete: {},
                initialStep: .ready,
                initialHasAppeared: true
            ),
            colorScheme: .dark
        )

        // 5. Mounted window state transitions (.onChange of cloudAuthState & pairedHarnesses.count)
        if let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first {
            let liveCoord = makeCoordinator()
            liveCoord.cloudAuthState = .signedOut
            liveCoord.pairedHarnesses = []
            let window = UIWindow(windowScene: scene)
            window.frame = CGRect(origin: .zero, size: CGSize(width: 393, height: 852))
            let host = UIHostingController(
                rootView: OnboardingSetupView(
                    coordinator: liveCoord,
                    onPairComputer: {},
                    onComplete: {},
                    initialStep: .connect,
                    initialHasAppeared: true
                )
            )
            host.view.frame = window.bounds
            window.rootViewController = host
            window.isHidden = false
            window.makeKeyAndVisible()

            let pump: () -> Void = {
                host.view.setNeedsLayout()
                host.view.layoutIfNeeded()
                RunLoop.main.run(until: Date().addingTimeInterval(0.025))
            }
            pump()
            liveCoord.pairedHarnesses.append(
                PairedHarnessStatus(id: "h-live", displayName: "Workstation", kind: .desktop, isOnline: true, connectionLabel: "Direct Wi-Fi")
            )
            pump()
            liveCoord.cloudAuthState = .signedIn(email: "alessandro@zdr.sh", accountName: "Alessandro", balanceEur: 15.0)
            pump()

            window.isHidden = true
            window.rootViewController = nil
        }

        // 6. Verify every SF Symbol referenced by OnboardingSetupView & slash commands resolves cleanly
        let onboardingSymbols = [
            "chevron.left", "lock.shield", "lock.iphone", "desktopcomputer",
            "key", "chevron.down", "qrcode.viewfinder", "chevron.right",
            "checkmark.shield.fill", "cpu", "chevron.up.chevron.down", "faceid",
            "doc.on.doc", "checkmark", "exclamationmark.triangle.fill",
            "wand.and.stars", "square.and.pencil", "list.bullet.clipboard", "hammer", "flame"
        ]
        for symbol in onboardingSymbols {
            #expect(UIImage(systemName: symbol) != nil, "Invalid SF Symbol: \(symbol)")
        }
        #endif

        // 7. Exhaustive OnboardingFlowController state machine & security hygiene verification
        final class OnboardingMockURLProtocol: URLProtocol {
            nonisolated(unsafe) static var shouldFail = false

            override class func canInit(with request: URLRequest) -> Bool { true }
            override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
            override func startLoading() {
                if Self.shouldFail {
                    client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
                    return
                }
                guard let url = request.url else { return }
                let body: String
                if url.path.contains("/device/token") || url.path.contains("/device/poll") {
                    body = #"{"error":"authorization_pending"}"#
                } else if url.path.contains("/device") {
                    body = #"{"device_code":"dc-onb","user_code":"ZDR-9090","verification_uri":"https://zdr.sh/app/device","verification_uri_complete":"https://zdr.sh/app/device?code=ZDR-9090","expires_in":300,"interval":60}"#
                } else if url.path.contains("/models") {
                    body = #"{"data":[{"id":"zdr/deepseek-v4.1-flash","name":"DeepSeek V4.1 Flash"}]}"#
                } else {
                    body = #"{"email":"alessandro@zdr.sh","account_name":"Alessandro","balance_eur":20.0}"#
                }
                let response = HTTPURLResponse(
                    url: url,
                    statusCode: 200,
                    httpVersion: "HTTP/1.1",
                    headerFields: ["Content-Type": "application/json"]
                )!
                client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: Data(body.utf8))
                client?.urlProtocolDidFinishLoading(self)
            }
            override func stopLoading() {}
        }

        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [OnboardingMockURLProtocol.self]
        let mockTransport = try? ZDRCloudTransport(session: URLSession(configuration: cfg))
        let coord = HarnessCoordinator(
            keychain: InMemoryKeychainStorage(),
            userDefaults: UserDefaults(suiteName: "zdr.test.onbflow.\(UUID().uuidString)") ?? .standard,
            cloudTransport: mockTransport,
            allowLoopbackForTesting: true
        )

        let flow = OnboardingFlowController()
        #expect(flow.step == .welcome)
        #expect(!flow.hasAppeared)
        flow.markAppeared()
        #expect(flow.hasAppeared)
        flow.markAppeared()

        // Step 0 -> Step 1 -> back -> Step 0 (and back on welcome is a safe no-op)
        flow.goBack(coordinator: coord)
        #expect(flow.step == .welcome)
        flow.goToConnect()
        #expect(flow.step == .connect)

        // Inline API key toggle, edit, paste, background wipe
        #expect(!flow.showInlineAPIKey)
        flow.toggleInlineAPIKey()
        #expect(flow.showInlineAPIKey)
        #expect(!flow.canVerifyAPIKey)
        #expect(!flow.pasteAPIKey(from: { nil }))
        #expect(!flow.pasteAPIKey(from: { "   \n " }))
        #expect(flow.pasteAPIKey(from: { "  zdr-secret-key \n" }))
        #expect(flow.apiKey == "zdr-secret-key")
        #expect(flow.canVerifyAPIKey)
        flow.apiKeyError = "Old error"
        flow.handleAPIKeyEdited()
        #expect(flow.apiKeyError == nil)

        // Scene phase .background wipes apiKey from RAM
        flow.handleScenePhaseChange(.active)
        #expect(flow.apiKey == "zdr-secret-key")
        flow.handleScenePhaseChange(.background)
        #expect(flow.apiKey.isEmpty)

        // Collapsing inline API key wipes input
        flow.apiKey = "zdr-temp"
        flow.toggleInlineAPIKey()
        #expect(!flow.showInlineAPIKey)
        #expect(flow.apiKey.isEmpty)

        // Offline device login error branch
        OnboardingMockURLProtocol.shouldFail = true
        await flow.runDeviceLoginStart(coordinator: coord, openBrowser: { _ in })
        #expect(flow.deviceLoginError != nil)
        #expect(!flow.isStartingDeviceLogin)

        // Successful device login start + copyUserCode reset + cancel
        OnboardingMockURLProtocol.shouldFail = false
        var openedURL: URL?
        await flow.runDeviceLoginStart(coordinator: coord, openBrowser: { openedURL = $0 })
        #expect(openedURL != nil)
        #expect(flow.deviceLoginError == nil)

        flow.copyUserCode("ZDR-9090", resetDelay: .milliseconds(25))
        #expect(flow.copiedUserCode)
        for _ in 0..<40 where flow.copiedUserCode {
            try? await Task.sleep(for: .milliseconds(20))
        }
        #expect(!flow.copiedUserCode)

        flow.cancelDeviceLogin(coordinator: coord)
        if case .signedOut = coord.cloudAuthState {
            // expected
        } else {
            Issue.record("Expected device login cancellation to return to signedOut")
        }

        // beginDeviceLogin wrapper & immediate cancel
        flow.beginDeviceLogin(coordinator: coord, openBrowser: { _ in })
        try? await Task.sleep(for: .milliseconds(25))
        flow.cancelDeviceLogin(coordinator: coord)

        // Inline API key verification error (blank key rejected) then success (wipes apiKey & advances to .ready)
        flow.apiKey = "   "
        flow.beginVerifyAPIKey(coordinator: coord) // guard rejects empty key
        let failedVerify = await flow.runVerifyAPIKey(coordinator: coord)
        #expect(!failedVerify)
        #expect(flow.apiKeyError != nil)
        #expect(flow.step == .connect)

        flow.apiKey = "zdr-valid-onboarding-key-1234"
        let okVerify = await flow.runVerifyAPIKey(coordinator: coord)
        #expect(okVerify)
        #expect(flow.apiKey.isEmpty)
        #expect(flow.step == .ready)
        #expect(flow.successHapticTick >= 1)

        // Back from .ready -> .connect -> .welcome
        flow.goBack(coordinator: coord)
        #expect(flow.step == .connect)
        flow.apiKey = "zdr-must-clear"
        flow.goBack(coordinator: coord)
        #expect(flow.step == .welcome)
        #expect(flow.apiKey.isEmpty)

        // handleCloudAuthStateChange & handlePairedHarnessCountChange auto-advance from .connect -> .ready
        flow.goToConnect()
        flow.apiKey = "zdr-clear-on-auth"
        flow.handleCloudAuthStateChange(.signedIn(email: "a@zdr.sh", accountName: "A", balanceEur: nil))
        #expect(flow.step == .ready)
        #expect(flow.apiKey.isEmpty)

        flow.goBack(coordinator: coord)
        flow.handlePairedHarnessCountChange(oldCount: 0, newCount: 1)
        #expect(flow.step == .ready)

        // continueWithoutSigningIn, skipToApp, finishSetup, cleanup
        flow.goBack(coordinator: coord)
        flow.apiKey = "zdr-clear-skip"
        flow.continueWithoutSigningIn(coordinator: coord)
        #expect(flow.step == .ready)
        #expect(flow.apiKey.isEmpty)

        var skippedCompleted = false
        flow.apiKey = "zdr-clear-skip2"
        flow.skipToApp(coordinator: coord) { skippedCompleted = true }
        #expect(skippedCompleted)
        #expect(flow.apiKey.isEmpty)

        var finishedSetup = false
        flow.finishSetup { finishedSetup = true }
        #expect(finishedSetup)
        flow.cleanup()
    }

    // MARK: - Build 10: Slash Commands & Bounded File Import Security Tests

    @Test @MainActor func slashCommandsAndBoundedFileImportSecurity() async throws {
        // 1. Slash command catalog & filtering (Cloud vs Paired Harness)
        let cloudCommands = RootAgentView.availableSlashCommands(isHarnessTarget: false)
        #expect(cloudCommands.map(\.id) == ["image", "new", "models", "burn"])

        let harnessCommands = RootAgentView.availableSlashCommands(isHarnessTarget: true)
        #expect(harnessCommands.map(\.id) == ["image", "new", "plan", "build", "models", "burn"])

        #expect(ZDRSlashCommandMatcher.filter(draft: "/", commands: cloudCommands).count == 4)
        #expect(ZDRSlashCommandMatcher.filter(draft: "/im", commands: cloudCommands).map(\.id) == ["image"])
        #expect(ZDRSlashCommandMatcher.filter(draft: "/pl", commands: harnessCommands).map(\.id) == ["plan"])
        #expect(ZDRSlashCommandMatcher.filter(draft: "/bu", commands: harnessCommands).map(\.id) == ["build", "burn"])
        #expect(ZDRSlashCommandMatcher.filter(draft: "/image cat", commands: cloudCommands).isEmpty)
        #expect(ZDRSlashCommandMatcher.filter(draft: "hello", commands: cloudCommands).isEmpty)

        #expect(RootAgentView.slashCommandRemainder(from: "/image alpine lake", command: "/image") == "alpine lake")
        #expect(RootAgentView.slashCommandRemainder(from: "/image", command: "/image") == "")
        #expect(RootAgentView.slashCommandRemainder(from: "/other", command: "/image") == "")

        // 2. Slash command execution across all 6 commands + unknown fallback
        let coord = makeCoordinator(scene: .canvasEmptyHarness)
        var openedTargets = false
        var requestedBurn = false

        coord.composerDraft = "/image monochrome canyon"
        let keepFocusImage = RootAgentView.executeSlashCommand(
            try #require(harnessCommands.first { $0.id == "image" }),
            on: coord,
            onOpenTargetSwitcher: { openedTargets = true },
            onRequestBurnConfirmation: { requestedBurn = true }
        )
        #expect(keepFocusImage)
        #expect(coord.isImageCreationMode)
        #expect(coord.composerDraft == "monochrome canyon")

        coord.composerDraft = "/plan"
        let keepFocusPlan = RootAgentView.executeSlashCommand(
            try #require(harnessCommands.first { $0.id == "plan" }),
            on: coord,
            onOpenTargetSwitcher: { openedTargets = true },
            onRequestBurnConfirmation: { requestedBurn = true }
        )
        #expect(!keepFocusPlan)
        #expect(coord.composerDraft.isEmpty)
        try? await Task.sleep(for: .milliseconds(25))
        #expect(coord.executionMode == .plan)

        coord.composerDraft = "/build"
        _ = RootAgentView.executeSlashCommand(
            try #require(harnessCommands.first { $0.id == "build" }),
            on: coord,
            onOpenTargetSwitcher: { openedTargets = true },
            onRequestBurnConfirmation: { requestedBurn = true }
        )
        #expect(coord.composerDraft.isEmpty)
        try? await Task.sleep(for: .milliseconds(25))
        #expect(coord.executionMode == .build)

        coord.composerDraft = "/models"
        _ = RootAgentView.executeSlashCommand(
            try #require(harnessCommands.first { $0.id == "models" }),
            on: coord,
            onOpenTargetSwitcher: { openedTargets = true },
            onRequestBurnConfirmation: { requestedBurn = true }
        )
        #expect(openedTargets)
        #expect(coord.composerDraft.isEmpty)

        coord.composerDraft = "/burn"
        _ = RootAgentView.executeSlashCommand(
            try #require(harnessCommands.first { $0.id == "burn" }),
            on: coord,
            onOpenTargetSwitcher: {},
            onRequestBurnConfirmation: { requestedBurn = true }
        )
        #expect(requestedBurn)
        #expect(coord.composerDraft.isEmpty)

        let prevSessionID = coord.activeSessionID
        coord.composerDraft = "/new"
        _ = RootAgentView.executeSlashCommand(
            try #require(harnessCommands.first { $0.id == "new" }),
            on: coord,
            onOpenTargetSwitcher: {},
            onRequestBurnConfirmation: {}
        )
        #expect(coord.activeSessionID != prevSessionID)
        #expect(coord.composerDraft.isEmpty)

        let unknownCmd = ZDRSlashCommandItem(id: "unknown", command: "/unknown", title: "Unknown", systemImage: "questionmark")
        coord.composerDraft = "/unknown"
        _ = RootAgentView.executeSlashCommand(unknownCmd, on: coord, onOpenTargetSwitcher: {}, onRequestBurnConfirmation: {})
        #expect(coord.composerDraft.isEmpty)

        // Render composer with active slash command bar (Dark, Light, AX2)
        #if canImport(UIKit)
        let slashCoord = makeCoordinator(scene: .canvasEmptyHarness)
        slashCoord.composerDraft = "/"
        renderInLiveWindow(RootAgentView(coordinator: slashCoord), colorScheme: .dark)
        slashCoord.composerDraft = "/im"
        renderInLiveWindow(RootAgentView(coordinator: slashCoord), colorScheme: .light, dynamicTypeSize: .accessibility2)
        #endif

        // 3. Pre-read bounded FileHandle import security tests
        let tmpRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("zdr-import-sec-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpRoot) }

        let subDir = tmpRoot.appendingPathComponent("folder", isDirectory: true)
        try FileManager.default.createDirectory(at: subDir, withIntermediateDirectories: true)

        let validURL = tmpRoot.appendingPathComponent("notes.md")
        try Data("# Private notes\nZero retention.".utf8).write(to: validURL)

        // 55 KiB of 2-byte UTF-8 ("é") so truncating at 48 KiB splits cleanly without failing UTF-8 decoding
        let largeValidUTF8URL = tmpRoot.appendingPathComponent("multibyte.txt")
        let multiByteChunk = String(repeating: "é", count: 28_000) // 56,000 bytes (> 48 KiB, < 2 MiB)
        try Data(multiByteChunk.utf8).write(to: largeValidUTF8URL)

        let oversizedURL = tmpRoot.appendingPathComponent("huge.log")
        try Data(repeating: 0x41, count: RootAgentView.maxAttachmentFileSizeBytes + 64).write(to: oversizedURL)

        let binaryURL = tmpRoot.appendingPathComponent("binary.dat")
        try Data([0x89, 0x50, 0x4E, 0x47, 0x00, 0x01]).write(to: binaryURL)

        let invalidUTF8URL = tmpRoot.appendingPathComponent("badutf8.txt")
        try Data([0xFF, 0xFE, 0xFD, 0xFC]).write(to: invalidUTF8URL)

        let emptyURL = tmpRoot.appendingPathComponent("empty.txt")
        try Data().write(to: emptyURL)

        let missingURL = tmpRoot.appendingPathComponent("does-not-exist.txt")

        #expect(RootAgentView.readValidatedTextAttachment(from: subDir) == .notRegularFile)
        #expect(RootAgentView.readValidatedTextAttachment(from: oversizedURL) == .fileTooLarge)
        #expect(RootAgentView.readValidatedTextAttachment(from: binaryURL) == .binaryOrUnreadable)
        #expect(RootAgentView.readValidatedTextAttachment(from: invalidUTF8URL) == .binaryOrUnreadable)
        #expect(RootAgentView.readValidatedTextAttachment(from: emptyURL) == .binaryOrUnreadable)
        #expect(RootAgentView.readValidatedTextAttachment(from: missingURL) == .binaryOrUnreadable)
        #expect(RootAgentView.readValidatedTextAttachment(from: validURL, maxFileSizeBytes: 0) == .binaryOrUnreadable)

        // Valid bounded truncation on 56 KB multi-byte UTF-8 file (test odd maxBytes so 2-byte char splits)
        if case .text(let truncated) = RootAgentView.readValidatedTextAttachment(from: largeValidUTF8URL, maxTextBytes: 49_151) {
            #expect(!truncated.isEmpty)
            #expect(truncated.utf8.count <= 49_151)
        } else {
            Issue.record("Expected multi-byte UTF-8 file to truncate cleanly without rejecting")
        }
        #expect(RootAgentView.decodeBoundedUTF8(Data([0xFF, 0xFE, 0xFD, 0xFC]), wasPossiblyTruncated: true) == nil)
        #expect(RootAgentView.decodeBoundedUTF8(Data([0xFF, 0xFE]), wasPossiblyTruncated: false) == nil)

        // Banner errors surfaced cleanly for every rejection case, never silently attaching bad files
        #expect(RootAgentView.bannerError(forAttachmentRejection: .text("ok")) == nil)
        #expect(RootAgentView.bannerError(forAttachmentRejection: .notRegularFile)?.message.contains("Folders") == true)
        #expect(RootAgentView.bannerError(forAttachmentRejection: .fileTooLarge)?.message.contains("2 MB") == true)
        #expect(RootAgentView.bannerError(forAttachmentRejection: .binaryOrUnreadable)?.message.contains("plain text") == true)

        let importCoord = makeCoordinator()
        RootAgentView.importAttachedFiles(from: [oversizedURL], into: importCoord)
        #expect(importCoord.pendingAttachments.isEmpty)
        #expect(importCoord.bannerError?.message.contains("2 MB") == true)

        RootAgentView.importAttachedFiles(from: [subDir], into: importCoord)
        #expect(importCoord.pendingAttachments.isEmpty)
        #expect(importCoord.bannerError?.message.contains("Folders") == true)

        RootAgentView.importAttachedFiles(from: [binaryURL], into: importCoord)
        #expect(importCoord.pendingAttachments.isEmpty)
        #expect(importCoord.bannerError?.message.contains("plain text") == true)

        // Valid import attaches cleanly and clears prior general banner error
        RootAgentView.importAttachedFiles(from: [validURL], into: importCoord)
        #expect(importCoord.pendingAttachments == ["notes.md"])
        #expect(importCoord.pendingAttachmentContents["notes.md"] == "# Private notes\nZero retention.")
        #expect(importCoord.bannerError == nil)
    }

    // MARK: - Build 11: Direct Slash Resolution, In-Conversation Find, Edit Pill, Clipboard Paste & Cache Wipe

    @Test @MainActor func build11DirectSlashCommandsFindEditPillPasteAndCacheWipe() {
        // 1. Direct Send-button slash command resolution prevents literal /burn or /models from reaching LLM
        #expect(
            RootAgentView.resolveDirectSlashCommand(for: "/new", isHarnessTarget: false, hasMessages: false)?.id == "new"
        )
        #expect(
            RootAgentView.resolveDirectSlashCommand(for: "/models", isHarnessTarget: false, hasMessages: false)?.id == "models"
        )
        #expect(
            RootAgentView.resolveDirectSlashCommand(for: "/burn", isHarnessTarget: false, hasMessages: false)?.id == "burn"
        )
        #expect(
            RootAgentView.resolveDirectSlashCommand(for: "/image", isHarnessTarget: false, hasMessages: false)?.id == "image"
        )
        // `/image <prompt>` returns nil so sendDraft routes straight to generateImage(prompt:)
        #expect(
            RootAgentView.resolveDirectSlashCommand(for: "/image obsidian monolith", isHarnessTarget: false, hasMessages: false) == nil
        )
        // `/plan` and `/build` resolve on harness targets only
        #expect(
            RootAgentView.resolveDirectSlashCommand(for: "/plan", isHarnessTarget: true, hasMessages: false)?.id == "plan"
        )
        #expect(
            RootAgentView.resolveDirectSlashCommand(for: "/plan", isHarnessTarget: false, hasMessages: false) == nil
        )
        #expect(
            RootAgentView.resolveDirectSlashCommand(for: "/build", isHarnessTarget: true, hasMessages: false)?.id == "build"
        )
        // `/find` resolves with or without inline query whenever messages exist
        #expect(
            RootAgentView.resolveDirectSlashCommand(for: "/find", isHarnessTarget: false, hasMessages: true)?.id == "find"
        )
        #expect(
            RootAgentView.resolveDirectSlashCommand(for: "/find RelayClient", isHarnessTarget: false, hasMessages: true)?.id == "find"
        )
        #expect(
            RootAgentView.resolveDirectSlashCommand(for: "/find RelayClient", isHarnessTarget: false, hasMessages: false) == nil
        )
        #expect(
            RootAgentView.resolveDirectSlashCommand(for: "/new extra prompt", isHarnessTarget: false, hasMessages: false) == nil
        )
        #expect(
            RootAgentView.resolveDirectSlashCommand(for: "hello world", isHarnessTarget: false, hasMessages: true) == nil
        )

        // 2. executeSlashCommand routes /find cleanly with trimmed query
        let coord = makeCoordinator(scene: .canvasStreamingTools)
        let findItem = RootAgentView.availableSlashCommands(isHarnessTarget: true, hasMessages: true)
            .first(where: { $0.id == "find" })!
        var capturedFindQuery: String?
        coord.composerDraft = "/find   RelayClient  "
        let keepFocus = RootAgentView.executeSlashCommand(
            findItem,
            on: coord,
            onOpenTargetSwitcher: {},
            onRequestBurnConfirmation: {},
            onRequestFindInConversation: { capturedFindQuery = $0 }
        )
        #expect(!keepFocus)
        #expect(capturedFindQuery == "RelayClient")
        #expect(coord.composerDraft.isEmpty)

        // 3. ManualAPIKeySheetView clipboard trim helper
        #expect(ManualAPIKeySheetView.trimmedClipboardKey(from: { "  zdr-key-12345  \n" }) == "zdr-key-12345")
        #expect(ManualAPIKeySheetView.trimmedClipboardKey(from: { "   " }) == nil)
        #expect(ManualAPIKeySheetView.trimmedClipboardKey(from: { nil }) == nil)

        // 4. ZDRIntentRouter.wipeVolatileCaches evicts ZDRDecodedImageCache.shared
        #if canImport(UIKit)
        let samplePNG = makeSamplePNGData()
        #expect(ZDRDecodedImageCache.shared.image(for: samplePNG) != nil)
        ZDRIntentRouter.wipeVolatileCaches()
        // Re-verify fresh decode works after wipe without crash
        #expect(ZDRDecodedImageCache.shared.image(for: samplePNG) != nil)
        ZDRIntentRouter.wipeVolatileCaches()

        // 5. Render Editing pill, Find bar highlight, ManualAPIKeySheetView Paste pill, and Settings Setup guide
        let editCoord = makeCoordinator(scene: .canvasStreamingTools)
        editCoord.isGenerating = false
        if let firstUser = editCoord.messages.first(where: { $0.role == .user }) {
            editCoord.beginEditingMessage(id: firstUser.id)
        }
        renderInLiveWindow(RootAgentView(coordinator: editCoord), colorScheme: .dark)
        renderInLiveWindow(RootAgentView(coordinator: editCoord), colorScheme: .light, dynamicTypeSize: .accessibility2)

        let manualKeyCoord = makeCoordinator(scene: .settings)
        renderInLiveWindow(ManualAPIKeySheetView(coordinator: manualKeyCoord), colorScheme: .dark)
        renderInLiveWindow(
            ManualAPIKeySheetView(coordinator: manualKeyCoord, initialErrorMessage: "Invalid key"),
            colorScheme: .light,
            dynamicTypeSize: .accessibility2
        )

        let settingsCoord = makeCoordinator(scene: .settings)
        renderInLiveWindow(SettingsSheetView(coordinator: settingsCoord), colorScheme: .dark)
        settingsCoord.presentOnboarding()
        #expect(settingsCoord.shouldPresentOnboarding)
        #endif
    }

    // MARK: - Build 12: Remote Agent Controls, Cloud Sandboxes, 2-Axis Targets & Craft

    @Test @MainActor func build12AgentControlsCloudSandboxesTargetsAndCraft() async throws {
        // 1. RootAgentView pure helpers: toolCommandPreview, toolSearchText, toolCallMatchesQuery, cloudSandboxState, plan/todo mapping
        let bashTool = ToolCallItem(
            id: "t-bash",
            name: "bash",
            title: "Ran swift test",
            summary: "Exit 0",
            argumentsPretty: "{\"command\": \"swift test --filter ZDRAppTests\"}",
            output: "Test run passed."
        )
        #expect(RootAgentView.toolCommandPreview(for: bashTool) == "swift test --filter ZDRAppTests")

        let pathTool = ToolCallItem(
            id: "t-path",
            name: "read_file",
            title: "Read WireTypes.swift",
            summary: "40 lines",
            argumentsPretty: "{\"file_path\": \"Sources/WireTypes.swift\"}"
        )
        #expect(RootAgentView.toolCommandPreview(for: pathTool) == "Sources/WireTypes.swift")

        let queriesTool = ToolCallItem(
            id: "t-search",
            name: "web_search",
            title: "Searched docs",
            summary: "3 results",
            argumentsPretty: "{\"queries\": [\"SwiftUI Liquid Glass\", \"iOS 26\"]}"
        )
        #expect(RootAgentView.toolCommandPreview(for: queriesTool) == "SwiftUI Liquid Glass, iOS 26")

        let emptyTool = ToolCallItem(id: "t-empty", name: "noop", title: "Noop", summary: "", argumentsPretty: "{}")
        #expect(RootAgentView.toolCommandPreview(for: emptyTool) == nil)
        let invalidJSONTool = ToolCallItem(id: "t-bad", name: "noop", title: "Bad", summary: "", argumentsPretty: "not-json")
        #expect(RootAgentView.toolCommandPreview(for: invalidJSONTool) == nil)
        let unknownKeyTool = ToolCallItem(id: "t-unk", name: "noop", title: "Unk", summary: "", argumentsPretty: "{\"foo\": 42}")
        #expect(RootAgentView.toolCommandPreview(for: unknownKeyTool) == nil)

        #expect(RootAgentView.toolSearchText(for: []) == nil)
        let searchText = RootAgentView.toolSearchText(for: [bashTool, pathTool])
        #expect(searchText?.contains("Ran swift test") == true)
        #expect(searchText?.contains("Test run passed.") == true)
        #expect(searchText?.contains("Sources/WireTypes.swift") == true)
        #expect(RootAgentView.toolCallMatchesQuery(bashTool, query: "passed"))
        #expect(RootAgentView.toolCallMatchesQuery(pathTool, query: "WireTypes"))
        #expect(!RootAgentView.toolCallMatchesQuery(bashTool, query: ""))
        #expect(!RootAgentView.toolCallMatchesQuery(emptyTool, query: "nonexistent"))

        #expect(RootAgentView.cloudSandboxState(for: nil) == .running)
        #expect(RootAgentView.cloudSandboxState(for: CloudSandboxSummary(id: "b1", name: "box", status: "running")) == .running)
        #expect(RootAgentView.cloudSandboxState(for: CloudSandboxSummary(id: "b1", name: "box", status: "starting")) == .starting)
        #expect(RootAgentView.cloudSandboxState(for: CloudSandboxSummary(id: "b1", name: "box", status: "stopping")) == .stopping)
        #expect(RootAgentView.cloudSandboxState(for: CloudSandboxSummary(id: "b1", name: "box", status: "failed")) == .failed(nil))
        #expect(RootAgentView.cloudSandboxState(for: CloudSandboxSummary(id: "b1", name: "box", status: "stopped")) == .stopped)

        let planCoord = makeCoordinator(scene: .canvasAgentPlan)
        let planSteps = RootAgentView.planStepDisplayItems(from: planCoord.activePlan)
        #expect(planSteps.count == 4)
        #expect(RootAgentView.planStepDisplayItems(from: nil).isEmpty)
        let todoItems = RootAgentView.todoDisplayItems(from: planCoord.todos)
        #expect(todoItems.count == 4)
        #expect(todoItems.contains(where: { $0.status == .completed }))
        #expect(todoItems.contains(where: { $0.status == .inProgress }))
        #expect(todoItems.contains(where: { $0.status == .pending }))

        // RootCanvasUIState session changes latching + reset
        let uiState = RootCanvasUIState()
        #expect(!uiState.hasSessionChanges)
        uiState.updateHasSessionChanges(true)
        #expect(uiState.hasSessionChanges)
        uiState.showSessionChanges = true
        uiState.resetTransientOverlays()
        #expect(!uiState.showSessionChanges)

        // 2. TargetsSheetView 2-axis helpers & active-target model switching preservation
        #expect(TargetsSheetView.displayedContextLabel(for: 1_048_576) == nil)
        #expect(TargetsSheetView.displayedContextLabel(for: 1_000_000) == nil)
        #expect(TargetsSheetView.displayedContextLabel(for: 262_144) == "262k")
        #expect(
            TargetsSheetView.sandboxDetailLine(
                for: CloudSandboxSummary(id: "s1", name: "dev", state: "running", size: "s", vcpus: 2, memMiB: 4096, image: "agent")
            ) == "Agent · 2 vCPU · 4 GB"
        )
        #expect(
            TargetsSheetView.sandboxDetailLine(
                for: CloudSandboxSummary(id: "s2", name: "dev", status: "stopped", image: nil, region: nil)
            ) == "Agent"
        )
        #expect(TargetsSheetView.modelSectionFooter(for: .zdrCloud, targetName: "ZDR Cloud").contains("ZDR Cloud"))
        #expect(
            TargetsSheetView.modelSectionFooter(for: .cloudSandbox(id: "b1", name: "dev-eu"), targetName: "dev-eu")
                .contains("dev-eu")
        )
        #expect(
            TargetsSheetView.modelSectionFooter(for: .pairedHarness(id: "h1"), targetName: "macbook-pro")
                .contains("macbook-pro")
        )

        // Selecting a model while on pairedHarness keeps activeTarget pinned to the harness
        let harnessTargetBefore = planCoord.activeTarget
        let targetsView = TargetsSheetView(coordinator: planCoord)
        if let altModel = planCoord.models.first(where: { !$0.isEmbedding && $0.id != planCoord.selectedModelID }) {
            targetsView.selectActiveTargetModelRow(altModel)
            await Task.yield()
            #expect(planCoord.activeTarget == harnessTargetBefore)
        }

        // 3. SessionSidebarView Build 12 remote session filtering & preview subtitle helpers
        #expect(SessionSidebarView.filterRemoteSessions(planCoord.remoteSessions, query: "").count == 3)
        #expect(SessionSidebarView.filterRemoteSessions(planCoord.remoteSessions, query: "reconnect").count == 1)
        #expect(SessionSidebarView.filterRemoteSessions(planCoord.remoteSessions, query: "glm-5.3").count == 1)
        #expect(SessionSidebarView.filterRemoteSessions(planCoord.remoteSessions, query: "no-match-xyz").isEmpty)

        let harnessSession = ConversationSession(
            id: "s-h1",
            title: "Build check",
            targetName: "macbook-pro",
            targetIsHarness: true,
            harnessID: "h1",
            modelID: "m1",
            messages: [ChatMessage(role: .user, text: "Run unit tests")]
        )
        #expect(SessionSidebarView.rowPreviewSubtitle(for: harnessSession).contains("macbook-pro"))
        #expect(SessionSidebarView.rowPreviewSubtitle(for: harnessSession).contains("Run unit tests"))

        let emptyHarnessSession = ConversationSession(
            id: "s-h2",
            title: "Fresh",
            targetName: "mac-studio",
            targetIsHarness: true,
            harnessID: "h2",
            modelID: "m1",
            messages: []
        )
        #expect(SessionSidebarView.rowPreviewSubtitle(for: emptyHarnessSession) == "mac-studio")

        let pendingRemote = SessionSummaryView(
            id: "r1", title: "T1", cwd: "~/dev/app", model: "m",
            messageCount: 1, hasPendingApproval: true, activeInMemory: true
        )
        #expect(SessionSidebarView.remoteSessionSubtitle(for: pendingRemote) == "Approval waiting")
        let activeRemote = SessionSummaryView(
            id: "r2", title: "T2", cwd: "~/dev/app", model: "m",
            messageCount: 1, hasPendingApproval: false, activeInMemory: true
        )
        #expect(SessionSidebarView.remoteSessionSubtitle(for: activeRemote) == "Active · 1 message")
        let archivedRemote = SessionSummaryView(
            id: "r3", title: "T3", cwd: "/Users/dev/zdr-ios", model: "m",
            messageCount: 4, hasPendingApproval: false, activeInMemory: false
        )
        #expect(SessionSidebarView.remoteSessionSubtitle(for: archivedRemote) == "~/zdr-ios · 4 messages")
        let homeOnlyRemote = SessionSummaryView(
            id: "r4", title: "T4", cwd: "~", model: "m",
            messageCount: 2, hasPendingApproval: false, activeInMemory: false
        )
        #expect(SessionSidebarView.remoteSessionSubtitle(for: homeOnlyRemote) == "2 messages")

        // 4. SessionChangesSheetView timestamp formatting
        let now = Date()
        let nowMs = Int64(now.timeIntervalSince1970 * 1000)
        #expect(SessionChangesSheetView.formattedCheckpointTime(createdAtMs: 0, now: now) == "Saved checkpoint")
        #expect(SessionChangesSheetView.formattedCheckpointTime(createdAtMs: nowMs - 15_000, now: now) == "Just now")
        #expect(SessionChangesSheetView.formattedCheckpointTime(createdAtMs: nowMs - 420_000, now: now) == "7m ago")
        #expect(SessionChangesSheetView.formattedCheckpointTime(createdAtMs: nowMs - 7_200_000, now: now) == "2h ago")
        #expect(SessionChangesSheetView.formattedCheckpointTime(createdAtMs: nowMs - 172_800_000, now: now) == "2d ago")

        // 5. DeviceLoginSheetView, WebAuthSessionPresenter, PairingSheetView, ApprovalSheetView, SettingsSheetView helpers
        let cancelErr = NSError(
            domain: ASWebAuthenticationSessionErrorDomain,
            code: ASWebAuthenticationSessionError.canceledLogin.rawValue
        )
        let otherAuthErr = NSError(
            domain: ASWebAuthenticationSessionErrorDomain,
            code: ASWebAuthenticationSessionError.presentationContextNotProvided.rawValue
        )
        #expect(WebAuthSessionPresenter.isUserCancellationError(cancelErr))
        #expect(!WebAuthSessionPresenter.isUserCancellationError(otherAuthErr))
        #expect(!WebAuthSessionPresenter.isUserCancellationError(nil))

        // Verify WebAuthSessionPresenter completion callback invokes onCancel only on user cancel
        let presenter = WebAuthSessionPresenter()
        var cancelInvocations = 0
        presenter.handleCompletion(error: cancelErr) {
            cancelInvocations += 1
        }
        #expect(cancelInvocations == 1)
        presenter.handleCompletion(error: otherAuthErr) {
            cancelInvocations += 1
        }
        #expect(cancelInvocations == 1)
        presenter.close()

        // DeviceLoginFlowController full lifecycle (copyCodeBriefly + reset, copyAndOpenBrowser, cancelSignIn, autoDismiss, beginSignIn error + success)
        let deviceFlow = DeviceLoginFlowController()
        deviceFlow.copyCodeBriefly("WXYZ-1234", resetDelay: .milliseconds(25))
        #expect(deviceFlow.copiedCode)
        for _ in 0..<15 where deviceFlow.copiedCode {
            try? await Task.sleep(for: .milliseconds(25))
        }
        #expect(!deviceFlow.copiedCode)

        var openedURLs: [URL] = []
        let deviceCoord = makeCoordinator(scene: .canvasEmpty)
        let verifyURL = URL(string: "https://zdr.sh/app/device")!
        deviceFlow.copyAndOpenBrowser(
            userCode: "ABCD-5678",
            verificationURL: verifyURL,
            coordinator: deviceCoord,
            openBrowser: { openedURLs.append($0) }
        )
        #expect(openedURLs == [verifyURL])
        deviceFlow.cancelSignIn(coordinator: deviceCoord)
        var didDismiss = false
        deviceFlow.scheduleAutoDismissIfSignedIn(
            state: .signedIn(email: "a@zdr.sh", accountName: "a", balanceEur: 10),
            delay: .milliseconds(20)
        ) {
            didDismiss = true
        }
        for _ in 0..<80 {
            if didDismiss { break }
            try? await Task.sleep(for: .milliseconds(15))
        }
        #expect(didDismiss)

        final class DeviceOfflineProto: URLProtocol {
            override class func canInit(with request: URLRequest) -> Bool { true }
            override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
            override func startLoading() {
                client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
            }
            override func stopLoading() {}
        }
        let offCfg = URLSessionConfiguration.ephemeral
        offCfg.protocolClasses = [DeviceOfflineProto.self]
        let offTransport = try ZDRCloudTransport(session: URLSession(configuration: offCfg))
        let offSuite = "zdr.b12.devicelogin.off.\(UUID().uuidString)"
        let offDefaults = UserDefaults(suiteName: offSuite) ?? .standard
        defer { offDefaults.removePersistentDomain(forName: offSuite) }
        let offCoord = HarnessCoordinator(
            keychain: InMemoryKeychainStorage(),
            userDefaults: offDefaults,
            cloudTransport: offTransport,
            allowLoopbackForTesting: true
        )
        await deviceFlow.beginSignIn(coordinator: offCoord, openBrowser: { openedURLs.append($0) })
        #expect(deviceFlow.errorMessage != nil)

        final class DeviceOKProto: URLProtocol {
            override class func canInit(with request: URLRequest) -> Bool { true }
            override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
            override func startLoading() {
                let url = request.url ?? URL(string: "https://zdr.sh/api/cli/device")!
                let body: String
                let statusCode: Int
                if url.path.contains("/device/token") {
                    statusCode = 428
                    body = "{\"error\":\"authorization_pending\"}"
                } else {
                    statusCode = 200
                    body = "{\"device_code\":\"dev-code-b12\",\"user_code\":\"B12X-9999\",\"verification_uri\":\"https://zdr.sh/app/device\",\"verification_uri_complete\":\"https://zdr.sh/app/device?code=B12X-9999\",\"expires_in\":300,\"interval\":60}"
                }
                let resp = HTTPURLResponse(
                    url: url,
                    statusCode: statusCode,
                    httpVersion: "HTTP/1.1",
                    headerFields: ["Content-Type": "application/json"]
                )!
                client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: Data(body.utf8))
                client?.urlProtocolDidFinishLoading(self)
            }
            override func stopLoading() {}
        }
        let okCfg = URLSessionConfiguration.ephemeral
        okCfg.protocolClasses = [DeviceOKProto.self]
        let okTransport = try ZDRCloudTransport(session: URLSession(configuration: okCfg))
        let okSuite = "zdr.b12.devicelogin.ok.\(UUID().uuidString)"
        let okDefaults = UserDefaults(suiteName: okSuite) ?? .standard
        defer { okDefaults.removePersistentDomain(forName: okSuite) }
        let okCoord = HarnessCoordinator(
            keychain: InMemoryKeychainStorage(),
            userDefaults: okDefaults,
            cloudTransport: okTransport,
            allowLoopbackForTesting: true
        )
        let priorOpened = openedURLs.count
        await deviceFlow.beginSignIn(coordinator: okCoord, openBrowser: { openedURLs.append($0) })
        #expect(openedURLs.count == priorOpened + 1)
        deviceFlow.startSignInTask(coordinator: offCoord)
        await Task.yield()
        deviceFlow.cancelSignIn(coordinator: okCoord)
        deviceFlow.cleanup()

        #expect(DeviceLoginSheetView.remainingSeconds(until: now.addingTimeInterval(272), at: now) == 272)
        #expect(DeviceLoginSheetView.remainingSeconds(until: now.addingTimeInterval(-10), at: now) == 0)
        #expect(DeviceLoginSheetView.formatRemaining(272) == "04:32 remaining")
        #expect(DeviceLoginSheetView.formatRemaining(0) == "Code expired")

        #expect(PairingSheetView.trimmedClipboardPairingURI(from: { "  zdr://pair/v1?pt=abc \n" }) == "zdr://pair/v1?pt=abc")
        #expect(PairingSheetView.trimmedClipboardPairingURI(from: { "   " }) == nil)
        #expect(PairingSheetView.trimmedClipboardPairingURI(from: { nil }) == nil)
        #expect(PairingSheetView.remainingSeconds(until: now.addingTimeInterval(102), at: now) == 102)
        #expect(PairingSheetView.formatRemaining(102) == "01:42 remaining")
        #expect(PairingSheetView.formatRemaining(0) == "Code expired")

        // ApprovalSheetView shell vs file-edit formatting & H10 safe prefix grants
        #expect(ApprovalSheetView.isShellTool("bash"))
        #expect(ApprovalSheetView.isShellTool("microvm_exec"))
        #expect(!ApprovalSheetView.isShellTool("edit"))
        #expect(!ApprovalSheetView.isShellTool("write_file"))
        #expect(ApprovalSheetView.formattedCommandText("cargo test", toolName: "bash") == "$ cargo test")
        #expect(ApprovalSheetView.formattedCommandText("Sources/App.swift", toolName: "edit") == "Sources/App.swift")

        let approvalView = ApprovalSheetView(coordinator: planCoord)
        let safeShellChallenge = ApprovalChallenge(
            challengeID: "c-safe-shell",
            sessionID: "s1",
            toolCallID: "t1",
            toolName: "bash",
            consequenceHeadline: "Run Cargo tests",
            commandPreview: "cargo test --workspace",
            cwd: "/Users/dev/project",
            riskTier: .low,
            sandboxKind: .seatbeltOrLandlock,
            argsBlake3: "abcd",
            issuedAtMs: nowMs,
            expiresAtMs: nowMs + 120_000,
            minHoldMs: 0,
            macHex: "1234"
        )
        #expect(!approvalView.allowsToolOnlyRuleGrant(for: safeShellChallenge))
        #expect(approvalView.suggestedCommandPrefixGrant(for: safeShellChallenge) == "cargo test")
        #expect(approvalView.allowsSessionRuleGrant(for: safeShellChallenge))

        let interpreterChallenge = ApprovalChallenge(
            challengeID: "c-py",
            sessionID: "s1",
            toolCallID: "t2",
            toolName: "bash",
            consequenceHeadline: "Run Python script",
            commandPreview: "python3 deploy.py",
            cwd: "/Users/dev/project",
            riskTier: .low,
            sandboxKind: .seatbeltOrLandlock,
            argsBlake3: "abcd",
            issuedAtMs: nowMs,
            expiresAtMs: nowMs + 120_000,
            minHoldMs: 0,
            macHex: "1234"
        )
        #expect(approvalView.suggestedCommandPrefixGrant(for: interpreterChallenge) == nil)
        #expect(!approvalView.allowsSessionRuleGrant(for: interpreterChallenge))

        let editChallenge = ApprovalChallenge(
            challengeID: "c-edit",
            sessionID: "s1",
            toolCallID: "t3",
            toolName: "edit",
            consequenceHeadline: "Update RelayClient.swift",
            commandPreview: "Sources/RelayClient.swift",
            cwd: "/Users/dev/project",
            riskTier: .low,
            sandboxKind: .seatbeltOrLandlock,
            argsBlake3: "abcd",
            issuedAtMs: nowMs,
            expiresAtMs: nowMs + 120_000,
            minHoldMs: 0,
            macHex: "1234"
        )
        #expect(approvalView.allowsToolOnlyRuleGrant(for: editChallenge))
        #expect(approvalView.suggestedCommandPrefixGrant(for: editChallenge) == nil)
        #expect(approvalView.allowsSessionRuleGrant(for: editChallenge))

        // SettingsSheetView read-only locale-aware credit balance formatting
        let expected2450 = "\(24.50.formatted(.currency(code: "EUR"))) credit"
        let expectedZero = "\(0.0.formatted(.currency(code: "EUR"))) credit"
        #expect(SettingsSheetView.formattedCreditBalance(24.50) == expected2450)
        #expect(SettingsSheetView.formattedCreditBalance(0) == expectedZero)
        #expect(SettingsSheetView.formattedCreditBalance(-5) == expectedZero)
        #expect(SettingsSheetView.formattedCreditBalance(nil) == nil)
        #expect(SettingsSheetView.formattedCreditBalance(.nan) == nil)
        #expect(SettingsSheetView.formattedCreditBalance(.infinity) == nil)

        // OnboardingFlowController Build 12 unified copy-and-open path
        let onboardingFlow = OnboardingFlowController(initialStep: .connect)
        let onboardingCoord = makeCoordinator(scene: .onboarding)
        onboardingFlow.openVerificationURL(URL(string: "https://zdr.sh/app/device")!)
        onboardingFlow.copyCodeAndOpenVerificationURL(
            userCode: "ABCD-EFGH",
            verificationURL: URL(string: "https://zdr.sh/app/device")!,
            coordinator: onboardingCoord
        )
        #expect(onboardingFlow.copiedUserCode)
        onboardingFlow.cleanup()

        // ZDRAppSessionController foreground active transition triggers pollDeviceLoginNow cleanly
        let activeCoord = makeCoordinator(scene: .canvasEmpty)
        let sessionController = ZDRAppSessionController(
            coordinator: activeCoord,
            overlayPresenter: { _, _ in },
            processArgumentsProvider: { [] }
        )
        sessionController.handleScenePhaseChange(.active)
        await Task.yield()

        // 6. Live-window renders covering all new Build 12 surfaces across Dark, Light, and AX2
        #if canImport(UIKit)
        // Canvas Agent Plan (ZDRAgentControlBar + ZDRPlanTasksStrip + @file autocomplete + Find match badge)
        renderInLiveWindow(RootAgentView(coordinator: planCoord), colorScheme: .dark)
        renderInLiveWindow(RootAgentView(coordinator: planCoord), colorScheme: .light, dynamicTypeSize: .accessibility2)
        planCoord.composerDraft = "Review @Rel"
        renderInLiveWindow(RootAgentView(coordinator: planCoord), colorScheme: .dark)
        planCoord.composerDraft = ""
        planCoord.activePlan = PlanDocument(
            title: "Stabilize reconnect recovery",
            summary: "Approved plan",
            steps: planCoord.activePlan?.steps ?? [],
            estimatedTokens: 1000,
            estimatedCostEur: 0.01,
            approved: true,
            reviewerFeedback: nil
        )
        renderInLiveWindow(RootAgentView(coordinator: planCoord), colorScheme: .dark)

        // Cloud Sandbox Canvas (active + empty with tailored starter grid + stopped sandbox state)
        let sandboxCoord = makeCoordinator(scene: .cloudSandbox)
        renderInLiveWindow(RootAgentView(coordinator: sandboxCoord), colorScheme: .dark)
        renderInLiveWindow(RootAgentView(coordinator: sandboxCoord), colorScheme: .light, dynamicTypeSize: .accessibility2)
        sandboxCoord.messages = []
        renderInLiveWindow(RootAgentView(coordinator: sandboxCoord), colorScheme: .dark)
        renderInLiveWindow(RootAgentView(coordinator: sandboxCoord), colorScheme: .light, dynamicTypeSize: .accessibility2)
        sandboxCoord.cloudSandboxes = [
            CloudSandboxSummary(id: "box-dev-sandbox-eu", name: "dev-sandbox-eu", status: "stopped")
        ]
        renderInLiveWindow(RootAgentView(coordinator: sandboxCoord), colorScheme: .dark)

        // SessionChangesSheetView (populated & empty)
        renderInLiveWindow(SessionChangesSheetView(coordinator: planCoord), colorScheme: .dark)
        renderInLiveWindow(SessionChangesSheetView(coordinator: planCoord), colorScheme: .light, dynamicTypeSize: .accessibility2)
        let emptyChangesCoord = makeCoordinator(scene: .canvasEmpty)
        renderInLiveWindow(SessionChangesSheetView(coordinator: emptyChangesCoord), colorScheme: .dark)

        // TargetsSheetView 2-axis with Cloud Sandboxes (running/stopped/empty beta), Paired, Nearby, Reasoning, and <1M context model
        let targetsCoord = makeCoordinator(scene: .harnessSwitcher)
        targetsCoord.models.append(
            ZdrModelInfo(
                id: "compact-reason-256k",
                displayName: "Compact Reason 256K",
                seriesColorHex: "#7C5CFF",
                contextWindow: 262_144,
                maxOutputTokens: 32_768,
                inputEurPer1m: 0.4,
                outputEurPer1m: 1.2,
                routeDescription: "Compact context reasoning route",
                isEmbedding: false,
                zeroDataRetention: true,
                supportedReasoningEfforts: ["low", "medium", "high"]
            )
        )
        targetsCoord.discoveredPeers = [
            DiscoveredHarnessPeer(
                harnessID: "hns-new-peer",
                harnessIDBase64URL: "aG5zLW5ldy1wZWVy",
                fingerprintPrefix8: "a1b2c3d4",
                kind: .desktop,
                displayName: "studio-mini",
                serviceName: "studio-mini._zdr-harness._tcp",
                endpointDescription: "studio-mini.local:47832",
                resolvedEndpoint: "192.168.1.99:47832"
            )
        ]
        renderInLiveWindow(TargetsSheetView(coordinator: targetsCoord), colorScheme: .dark)
        renderInLiveWindow(TargetsSheetView(coordinator: targetsCoord, initialShowAllModels: true), colorScheme: .light, dynamicTypeSize: .accessibility2)
        targetsCoord.activeTarget = .cloudSandbox(id: "box-dev-sandbox-eu", name: "dev-sandbox-eu")
        renderInLiveWindow(TargetsSheetView(coordinator: targetsCoord), colorScheme: .dark)
        targetsCoord.cloudSandboxes = []
        targetsCoord.cloudBetaEnabled = true
        renderInLiveWindow(TargetsSheetView(coordinator: targetsCoord), colorScheme: .dark)

        // SessionSidebarView with On <computer> remote sessions (populated + search + remote-only)
        renderInLiveWindow(
            SessionSidebarView(
                coordinator: planCoord,
                onClose: {},
                onSelectSession: { _ in },
                onSelectRemoteSession: { _ in },
                onNewSession: {},
                onOpenSettings: {},
                onOpenSignIn: {},
                onCloseDragChanged: { _ in },
                onCloseDragEnded: { _, _ in }
            ),
            colorScheme: .dark
        )
        renderInLiveWindow(
            SessionSidebarView(
                coordinator: planCoord,
                onClose: {},
                onSelectSession: { _ in },
                onNewSession: {},
                onOpenSettings: {},
                onOpenSignIn: {},
                onCloseDragChanged: { _ in },
                onCloseDragEnded: { _, _ in },
                initialSearchQuery: "reconnect"
            ),
            colorScheme: .light,
            dynamicTypeSize: .accessibility2
        )
        let remoteOnlyCoord = makeCoordinator(scene: .canvasAgentPlan)
        remoteOnlyCoord.sessions = []
        remoteOnlyCoord.remoteSessions = [
            SessionSummaryView(
                id: "rem-untitled",
                title: "",
                cwd: "~",
                model: "m",
                messageCount: 1,
                hasPendingApproval: false,
                activeInMemory: false,
                createdAtMs: 0,
                isPinned: false
            )
        ]
        renderInLiveWindow(
            SessionSidebarView(
                coordinator: remoteOnlyCoord,
                onClose: {},
                onSelectSession: { _ in },
                onNewSession: {},
                onOpenSettings: {},
                onOpenSignIn: {},
                onCloseDragChanged: { _ in },
                onCloseDragEnded: { _, _ in }
            ),
            colorScheme: .dark
        )

        // DeviceLoginSheetView with cloudAuthError + authorizing active/warning/expired countdown
        let authCoord = makeCoordinator(scene: .canvasEmpty)
        authCoord.cloudAuthState = .signedOut
        authCoord.cloudAuthError = "Sign-in expired. Please try again."
        renderInLiveWindow(DeviceLoginSheetView(coordinator: authCoord), colorScheme: .dark)
        authCoord.cloudAuthState = .authorizing(
            userCode: "WXYZ-1234",
            verificationURL: URL(string: "https://zdr.sh/app/device")!,
            expiresAt: now.addingTimeInterval(45)
        )
        renderInLiveWindow(DeviceLoginSheetView(coordinator: authCoord), colorScheme: .dark)
        authCoord.cloudAuthState = .authorizing(
            userCode: "WXYZ-1234",
            verificationURL: URL(string: "https://zdr.sh/app/device")!,
            expiresAt: now.addingTimeInterval(-10)
        )
        renderInLiveWindow(DeviceLoginSheetView(coordinator: authCoord), colorScheme: .light)

        // OnboardingSetupView with cloudAuthError + authorizing + Nearby on Wi-Fi discovered peers (desktop + cli)
        let obCoord = makeCoordinator(scene: .onboarding)
        obCoord.cloudAuthError = "Browser sign-in timed out."
        obCoord.pairedHarnesses = [
            PairedHarnessStatus(id: "hns-existing", displayName: "Existing Mac")
        ]
        obCoord.discoveredPeers = [
            DiscoveredHarnessPeer(
                harnessID: "hns-ob-1",
                harnessIDBase64URL: "aG5zLW9iLTE",
                fingerprintPrefix8: "11223344",
                kind: .desktop,
                displayName: "MacBook Pro",
                serviceName: "macbook._zdr-harness._tcp",
                endpointDescription: "macbook.local:47832",
                resolvedEndpoint: "192.168.1.50:47832"
            ),
            DiscoveredHarnessPeer(
                harnessID: "hns-ob-2",
                harnessIDBase64URL: "aG5zLW9iLTI",
                fingerprintPrefix8: "55667788",
                kind: .cli,
                displayName: "Linux Dev Box",
                serviceName: "linux._zdr-harness._tcp",
                endpointDescription: "linux.local:47832",
                resolvedEndpoint: "192.168.1.51:47832"
            )
        ]
        renderInLiveWindow(
            OnboardingSetupView(
                coordinator: obCoord,
                onPairComputer: {},
                onComplete: {},
                initialStep: .connect,
                initialHasAppeared: true
            ),
            colorScheme: .dark
        )
        obCoord.cloudAuthState = .authorizing(
            userCode: "ABCD-9876",
            verificationURL: URL(string: "https://zdr.sh/app/device")!,
            expiresAt: now.addingTimeInterval(180)
        )
        renderInLiveWindow(
            OnboardingSetupView(
                coordinator: obCoord,
                onPairComputer: {},
                onComplete: {},
                initialStep: .connect,
                initialHasAppeared: true
            ),
            colorScheme: .light,
            dynamicTypeSize: .accessibility2
        )

        // PairingSheetView scanning (tap-to-copy + Desktop tip), manualEntry (Paste pill), verifying (active + expired), paired
        let pairCoord = makeCoordinator(scene: .canvasEmpty)
        pairCoord.pairingState = .verifying(
            PendingPairingVerification(
                harnessID: "h-exp",
                displayName: "mac-studio",
                verificationCode: "482 910",
                connectionLabel: "Direct on Wi-Fi",
                expiresAt: now.addingTimeInterval(-5)
            )
        )
        renderInLiveWindow(PairingSheetView(coordinator: pairCoord), colorScheme: .dark)
        pairCoord.pairingState = .verifying(
            PendingPairingVerification(
                harnessID: "h-warn",
                displayName: "mac-studio",
                verificationCode: "482 910",
                connectionLabel: "Direct on Wi-Fi",
                expiresAt: now.addingTimeInterval(20)
            )
        )
        renderInLiveWindow(PairingSheetView(coordinator: pairCoord), colorScheme: .light)

        // ApprovalSheetView with safe shell command prefix + non-shell file edit
        let shellApprovalCoord = makeCoordinator(scene: .canvasAgentPlan)
        shellApprovalCoord.pendingApproval = safeShellChallenge
        shellApprovalCoord.approvalState = .pending
        renderInLiveWindow(ApprovalSheetView(coordinator: shellApprovalCoord), colorScheme: .dark)
        shellApprovalCoord.pendingApproval = editChallenge
        renderInLiveWindow(ApprovalSheetView(coordinator: shellApprovalCoord), colorScheme: .light)

        // SettingsSheetView with read-only credit balance (dark, light, AX2) and nil balance
        let creditSettingsCoord = makeCoordinator(scene: .settings)
        creditSettingsCoord.accountBalanceEur = 24.50
        renderInLiveWindow(SettingsSheetView(coordinator: creditSettingsCoord), colorScheme: .dark)
        renderInLiveWindow(SettingsSheetView(coordinator: creditSettingsCoord), colorScheme: .light, dynamicTypeSize: .accessibility2)
        creditSettingsCoord.accountBalanceEur = nil
        renderInLiveWindow(SettingsSheetView(coordinator: creditSettingsCoord), colorScheme: .dark)
        #endif
    }

    // MARK: - Build 13 Cloud Sandbox Manager, Create Sheet & Performance Overhaul Coverage

    @Test @MainActor func build13CloudSandboxHelpersTransferablesAndScrollTracker() async throws {
        // 1. RootCanvasUIState modal sheet routing for new Build 13 sheets
        #expect(RootCanvasUIState.modalSheet(from: .cloudSandboxDetail(boxID: "box-1")) == .cloudSandboxDetail(boxID: "box-1"))
        #expect(RootCanvasUIState.modalSheet(from: .createCloudSandbox) == .createCloudSandbox)

        // 2. Full 13-state mapping on RootAgentView.cloudSandboxState(for:)
        let stateCases: [(String, ZDRCloudSandboxState)] = [
            ("creating", .creating),
            ("starting", .starting),
            ("running", .running),
            ("suspending", .suspending),
            ("suspended", .suspended),
            ("resuming", .resuming),
            ("stopping", .stopping),
            ("stopped", .stopped),
            ("snapshotting", .snapshotting),
            ("forking", .forking),
            ("resizing", .resizing),
            ("deleting", .deleting),
            ("failed", .failed("host error"))
        ]
        for (raw, expected) in stateCases {
            let box = CloudSandboxSummary(id: "b-\(raw)", name: "box-\(raw)", state: raw, stopReason: raw == "failed" ? "host error" : nil)
            #expect(RootAgentView.cloudSandboxState(for: box) == expected)
            _ = TargetsSheetView.statusColor(for: expected)
        }

        // 3. CreateCloudSandboxSheetView pure helpers
        #expect(CreateCloudSandboxSheetView.isNameInputValid(""))
        #expect(CreateCloudSandboxSheetView.isNameInputValid("my-box-1"))
        #expect(!CreateCloudSandboxSheetView.isNameInputValid("Bad_Name"))
        #expect(!CreateCloudSandboxSheetView.isNameInputValid("-leading"))
        #expect(CreateCloudSandboxSheetView.sizeSpecDescription(for: .micro) == "1 vCPU · 2 GB RAM · 64 GB disk")
        #expect(CreateCloudSandboxSheetView.sizeSpecDescription(for: .s) == "2 vCPU · 4 GB RAM · 64 GB disk · Default")
        #expect(CreateCloudSandboxSheetView.sizeSpecDescription(for: .m) == "4 vCPU · 8 GB RAM · 64 GB disk")
        #expect(CreateCloudSandboxSheetView.sizeSpecDescription(for: .l) == "8 vCPU · 16 GB RAM · 64 GB disk")

        for image in CreateCloudSandboxSheetView.fallbackImages {
            #expect(!CreateCloudSandboxSheetView.iconName(for: image).isEmpty)
        }
        let now = Date()
        let iso = ISO8601DateFormatter()
        let snap1 = CloudSandboxSnapshot(
            id: "snap-1",
            name: "baseline",
            alias: "Baseline",
            createdAt: iso.string(from: now.addingTimeInterval(-120)),
            size: "m"
        )
        let snapSub = CreateCloudSandboxSheetView.snapshotSubtitle(for: snap1, now: now)
        #expect(snapSub.contains("Medium"))
        #expect(snapSub.contains("2m ago"))
        #expect(CreateCloudSandboxSheetView.relativeTimestamp(iso.string(from: now.addingTimeInterval(-10)), now: now) == "Just now")
        #expect(CreateCloudSandboxSheetView.relativeTimestamp(iso.string(from: now.addingTimeInterval(-7200)), now: now) == "2h ago")
        #expect(CreateCloudSandboxSheetView.relativeTimestamp(iso.string(from: now.addingTimeInterval(-172_800)), now: now) == "2d ago")
        #expect(CreateCloudSandboxSheetView.relativeTimestamp("invalid", now: now) == nil)
        #expect(CreateCloudSandboxSheetView.relativeTimestamp("", now: now) == nil)

        let imgReq = CreateCloudSandboxSheetView.buildCreateRequest(
            name: "dev-box",
            startingPoint: .image,
            imageName: "python",
            snapshotName: nil,
            size: .m,
            autoSleep: .fifteenMinutes,
            wakeOnStopped: true
        )
        #expect(imgReq.name == "dev-box")
        #expect(imgReq.image == "python")
        #expect(imgReq.size == .m)
        #expect(imgReq.fromSnapshot == nil)
        #expect(imgReq.keepAwake == false)
        #expect(imgReq.idleTimeoutSeconds == 900)
        #expect(imgReq.wakeOnStopped == true)

        let snapReq = CreateCloudSandboxSheetView.buildCreateRequest(
            name: "  ",
            startingPoint: .snapshot,
            imageName: "agent",
            snapshotName: "baseline",
            size: .l,
            autoSleep: .never,
            wakeOnStopped: false
        )
        #expect(snapReq.name == nil)
        #expect(snapReq.fromSnapshot == "baseline")
        #expect(snapReq.image == nil)
        #expect(snapReq.size == nil)
        #expect(snapReq.keepAwake == true)
        #expect(snapReq.idleTimeoutSeconds == nil)

        // 4. CloudSandboxDetailSheetView & Subview pure helpers
        #expect(CloudSandboxDetailSheetView.normalizedIdleTimeoutSelection(nil) == 300)
        #expect(CloudSandboxDetailSheetView.normalizedIdleTimeoutSelection(120) == 300)
        #expect(CloudSandboxDetailSheetView.normalizedIdleTimeoutSelection(900) == 900)
        #expect(CloudSandboxDetailSheetView.normalizedIdleTimeoutSelection(3600) == 3600)
        #expect(CloudSandboxDetailSheetView.formatDuration(seconds: 45) == "45s")
        #expect(CloudSandboxDetailSheetView.formatDuration(seconds: 180) == "3m")
        #expect(CloudSandboxDetailSheetView.formatDuration(seconds: 3600) == "1h")
        #expect(CloudSandboxDetailSheetView.formatDuration(seconds: 5400) == "1h 30m")
        #expect(!CloudSandboxDetailSheetView.formatByteCount(1_048_576).isEmpty)

        let metaBox = CloudSandboxSummary(
            id: "b-meta",
            name: "meta-box",
            state: "running",
            forkedFrom: "source-box",
            lastActiveAt: iso.string(from: now.addingTimeInterval(-300)),
            usage: CloudSandboxUsage(computeSeconds: 4200, storageGiB: 2.5, costEur: 0.05)
        )
        let metaLine = try #require(CloudSandboxDetailSheetView.quietMetadataLine(for: metaBox, now: now))
        #expect(metaLine.contains("Active 5m ago"))
        #expect(metaLine.contains("Forked from source-box"))
        let usageLine = try #require(CloudSandboxDetailSheetView.quietUsageLine(for: metaBox.usage))
        #expect(usageLine.contains("1h 10m"))
        #expect(usageLine.contains("2.5 GB stored"))
        #expect(!usageLine.contains("€"))
        #expect(CloudSandboxDetailSheetView.quietUsageLine(for: nil) == nil)

        // Shell, Files & Telemetry pure helpers
        let longChunk = String(repeating: "a", count: 100)
        #expect(SandboxShellSubView.appendingBoundedOutput(existing: "hi", chunk: "", maxBytes: 10) == "hi")
        #expect(SandboxShellSubView.appendingBoundedOutput(existing: "abc", chunk: longChunk, maxBytes: 32).utf8.count == 32)
        #expect(SandboxShellSubView.exitBadgeText(exitCode: 0, durationMs: 120, timedOut: false) == "Exit 0 · 120 ms")
        #expect(SandboxShellSubView.exitBadgeText(exitCode: 124, durationMs: 2500, timedOut: true) == "Timed out (exit 124) · 2.5s")
        let crumbs = SandboxFilesSubView.breadcrumbs(for: "/workspace/src/app")
        #expect(crumbs.map(\.path) == ["/", "/workspace", "/workspace/src", "/workspace/src/app"])
        #expect(SandboxFilesSubView.breadcrumbs(for: "/").count == 1)
        #expect(SandboxTelemetrySubView.clampedFraction(used: 50, total: 100) == 0.5)
        #expect(SandboxTelemetrySubView.clampedFraction(used: 200, total: 100) == 1.0)
        #expect(SandboxTelemetrySubView.clampedFraction(used: 10, total: 0) == 0.0)

        // 5. Lazy Transferable ShareLinks (`P0.1`)
        let shareCoord = makeCoordinator(scene: .canvasStreamingTools)
        let rawSecret = "Token zdr_secret_1234567890abcdef1234567890"
        let textTransfer = ZDRRedactedTextTransferable(rawText: rawSecret, coordinator: shareCoord)
        let exportedTextData = await textTransfer.exportData()
        let exportedText = String(decoding: exportedTextData, as: UTF8.self)
        #expect(!exportedText.contains("zdr_secret_1234567890abcdef1234567890"))

        if let firstSession = shareCoord.sessions.first {
            let mdTransfer = ZDRSessionMarkdownTransferable(
                sessionID: firstSession.id,
                sessionTitle: firstSession.title,
                coordinator: shareCoord
            )
            let exportedMDData = await mdTransfer.exportData()
            let exportedMD = String(decoding: exportedMDData, as: UTF8.self)
            #expect(exportedMD.contains(firstSession.title))
        }

        // 6. StreamScrollTracker (`P0.3`)
        let scrollTracker = StreamScrollTracker(isAutoFollowing: true)
        scrollTracker.latestMetrics = StreamScrollMetrics(
            contentHeight: 1200,
            contentOffsetY: 100,
            containerHeight: 700,
            topInset: 0,
            bottomInset: 0
        )
        scrollTracker.autoFollow.isAutoFollowing = false
        scrollTracker.hapticTracker.activeStreamMessageID = "msg-1"
        scrollTracker.resetForSessionSwitch()
        #expect(scrollTracker.latestMetrics == .zero)
        #expect(scrollTracker.autoFollow.isAutoFollowing)
        #expect(scrollTracker.hapticTracker.activeStreamMessageID == nil)

        // 7. Off-MainActor single-pass photo bounding & async file import (`P1.1`)
        let samplePNG = makeSamplePNGData()
        let boundedJPEG = RootAgentView.encodePickedPhotoJPEG(samplePNG)
        #expect(!boundedJPEG.isEmpty)
        #expect(boundedJPEG.count <= AttachedPhotoItem.maxJPEGBytes)

        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("zdr-b13-import-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let txtFile = tmpDir.appendingPathComponent("hello.swift")
        try "let x = 1\n".write(to: txtFile, atomically: true, encoding: .utf8)
        let asyncImportCoord = makeCoordinator(scene: .canvasEmpty)
        await RootAgentView.importAttachedFilesAsync(from: [txtFile], into: asyncImportCoord)
        #expect(asyncImportCoord.pendingAttachments.contains("hello.swift"))
    }

    @Test @MainActor func build13CloudSandboxSheetsAndStreamingLeafLiveWindowCoverage() {
        #if canImport(UIKit)
        // 1. CreateCloudSandboxSheetView (Image mode, Snapshot mode, Error banner, Fallback images, Dark/Light/AX2)
        let createCoord = makeCoordinator(scene: .createCloudSandbox)
        renderInLiveWindow(CreateCloudSandboxSheetView(coordinator: createCoord), colorScheme: .dark)
        renderInLiveWindow(
            CreateCloudSandboxSheetView(
                coordinator: createCoord,
                initialFromSnapshot: createCoord.cloudSandboxSnapshots.first,
                initialErrorMessage: "Quota limit reached for this account."
            ),
            colorScheme: .light,
            dynamicTypeSize: .accessibility2
        )
        let fallbackCreateCoord = makeCoordinator(scene: .canvasEmpty)
        fallbackCreateCoord.cloudBetaEnabled = true
        renderInLiveWindow(CreateCloudSandboxSheetView(coordinator: fallbackCreateCoord), colorScheme: .dark)

        // 2. CloudSandboxDetailSheetView across all lifecycle states + Desktop + missing box
        let detailCoord = makeCoordinator(scene: .cloudSandboxDetail)
        renderInLiveWindow(
            CloudSandboxDetailSheetView(
                coordinator: detailCoord,
                boxID: "box-dev-sandbox-eu",
                initialOperationError: "Temporary error",
                initialStatusBanner: "Updated power settings."
            ),
            colorScheme: .dark
        )
        renderInLiveWindow(
            CloudSandboxDetailSheetView(coordinator: detailCoord, boxID: "box-py-research-eu"),
            colorScheme: .light,
            dynamicTypeSize: .accessibility2
        )
        renderInLiveWindow(
            CloudSandboxDetailSheetView(coordinator: detailCoord, boxID: "box-build-runner-eu"),
            colorScheme: .dark
        )
        detailCoord.cloudSandboxes.append(
            CloudSandboxSummary(
                id: "box-desktop-qa",
                name: "desktop-qa",
                state: "resuming",
                size: "m",
                vcpus: 4,
                memMiB: 8192,
                diskGiB: 64,
                image: "desktop",
                desktop: true
            )
        )
        renderInLiveWindow(
            CloudSandboxDetailSheetView(coordinator: detailCoord, boxID: "box-desktop-qa"),
            colorScheme: .dark
        )
        renderInLiveWindow(
            CloudSandboxDetailSheetView(coordinator: detailCoord, boxID: "box-missing"),
            colorScheme: .light
        )

        // 3. Rename & Upgrade Size modal helpers (normal + error states)
        let errRenameVM = SandboxRenameViewModel(currentName: "dev-sandbox-eu") { _ in detailCoord.cloudSandboxes[0] }
        errRenameVM.draft = "BAD_NAME"
        errRenameVM.errorMessage = "Name already in use."
        renderInLiveWindow(SandboxRenameSheet(model: errRenameVM), colorScheme: .dark)
        renderInLiveWindow(
            SandboxRenameSheet(currentName: "dev-sandbox-eu") { _ in detailCoord.cloudSandboxes[0] },
            colorScheme: .light
        )
        renderInLiveWindow(
            SandboxUpgradeSizeSheet(currentBox: detailCoord.cloudSandboxes[0]) { _ in },
            colorScheme: .light
        )

        // 4. All 7 pushed inspection/management subviews (populated + error/loading/empty/running states)
        renderInLiveWindow(
            NavigationStack {
                SandboxShellSubView(
                    coordinator: detailCoord,
                    boxID: "box-dev-sandbox-eu",
                    initialCommand: "git status",
                    initialOutput: "On branch main\nnothing to commit",
                    initialExitCode: 0,
                    initialDurationMs: 85
                )
            },
            colorScheme: .dark
        )
        let runningShellVM = SandboxShellViewModel(coordinator: detailCoord, boxID: "box-dev-sandbox-eu")
        runningShellVM.isRunning = true
        runningShellVM.truncated = true
        runningShellVM.errorMessage = "Stream interrupted."
        renderInLiveWindow(NavigationStack { SandboxShellSubView(model: runningShellVM) }, colorScheme: .light)
        renderInLiveWindow(NavigationStack { SandboxShellSubView(coordinator: detailCoord, boxID: "box-dev-sandbox-eu") }, colorScheme: .dark)

        renderInLiveWindow(
            NavigationStack {
                SandboxFilesSubView(
                    coordinator: detailCoord,
                    boxID: "box-dev-sandbox-eu",
                    initialDirectory: "/workspace/src",
                    initialEntries: [
                        CloudSandboxFileEntry(name: "core", path: "/workspace/src/core", isDirectory: true),
                        CloudSandboxFileEntry(name: "main.rs", path: "/workspace/src/main.rs", isDirectory: false)
                    ]
                )
            },
            colorScheme: .light
        )
        let loadingFilesVM = SandboxFilesViewModel(coordinator: detailCoord, boxID: "box-dev-sandbox-eu")
        loadingFilesVM.isLoading = true
        loadingFilesVM.errorMessage = "Directory read failed."
        renderInLiveWindow(NavigationStack { SandboxFilesSubView(model: loadingFilesVM) }, colorScheme: .dark)
        let emptyFilesVM = SandboxFilesViewModel(coordinator: detailCoord, boxID: "box-dev-sandbox-eu")
        renderInLiveWindow(NavigationStack { SandboxFilesSubView(model: emptyFilesVM) }, colorScheme: .light)

        renderInLiveWindow(
            NavigationStack {
                SandboxFileEditorSubView(
                    coordinator: detailCoord,
                    boxID: "box-dev-sandbox-eu",
                    filePath: "/workspace/Cargo.toml",
                    initialReadResult: CloudSandboxFileReadResult(content: "[package]\nname = \"app\"", totalBytes: 24, isTruncated: false, isBinary: false)
                )
            },
            colorScheme: .dark
        )
        let editorAlertVM = SandboxFileEditorViewModel(
            coordinator: detailCoord,
            boxID: "box-dev-sandbox-eu",
            filePath: "/workspace/Cargo.toml",
            initialReadResult: CloudSandboxFileReadResult(content: "abc", totalBytes: 3, isTruncated: false, isBinary: false)
        )
        editorAlertVM.errorMessage = "Write failed."
        editorAlertVM.statusMessage = "Copied."
        editorAlertVM.isLoading = true
        renderInLiveWindow(NavigationStack { SandboxFileEditorSubView(model: editorAlertVM) }, colorScheme: .dark)
        renderInLiveWindow(
            NavigationStack {
                SandboxFileEditorSubView(
                    coordinator: detailCoord,
                    boxID: "box-dev-sandbox-eu",
                    filePath: "/workspace/blob.bin",
                    initialReadResult: CloudSandboxFileReadResult(content: "", totalBytes: 4096, isTruncated: true, isBinary: true)
                )
            },
            colorScheme: .light
        )
        let errNewFileVM = SandboxNewFileViewModel(directory: "/workspace") { _, _ in }
        errNewFileVM.errorMessage = "Invalid filename."
        renderInLiveWindow(SandboxNewFileSheet(model: errNewFileVM), colorScheme: .dark)
        renderInLiveWindow(SandboxNewFileSheet(directory: "/workspace") { _, _ in }, colorScheme: .light)

        renderInLiveWindow(
            NavigationStack {
                SandboxTelemetrySubView(
                    coordinator: detailCoord,
                    boxID: "box-dev-sandbox-eu",
                    initialStats: CloudSandboxStats(
                        boxID: "box-dev-sandbox-eu",
                        state: "running",
                        guest: CloudSandboxStats.GuestStats(
                            memoryUsedBytes: 1_500_000_000,
                            memoryTotalBytes: 4_294_967_296,
                            diskUsedBytes: 2_000_000_000,
                            processes: 22,
                            loadAvg1m: 0.35,
                            uptimeSeconds: 3660
                        )
                    ),
                    initialLogLines: ["boot ok", "agent listening"]
                )
            },
            colorScheme: .dark
        )
        let loadingTelemetryVM = SandboxTelemetryViewModel(coordinator: detailCoord, boxID: "box-dev-sandbox-eu")
        loadingTelemetryVM.isLoading = true
        loadingTelemetryVM.errorMessage = "Telemetry timeout."
        renderInLiveWindow(NavigationStack { SandboxTelemetrySubView(model: loadingTelemetryVM) }, colorScheme: .light)
        let emptyTelemetryVM = SandboxTelemetryViewModel(coordinator: detailCoord, boxID: "box-dev-sandbox-eu")
        renderInLiveWindow(NavigationStack { SandboxTelemetrySubView(model: emptyTelemetryVM) }, colorScheme: .dark)

        renderInLiveWindow(
            NavigationStack {
                SandboxDesktopPreviewSubView(
                    coordinator: detailCoord,
                    boxID: "box-desktop-qa",
                    initialPNGData: makeSamplePNGData()
                )
            },
            colorScheme: .dark
        )
        let errDesktopVM = SandboxDesktopPreviewViewModel(coordinator: detailCoord, boxID: "box-desktop-qa")
        errDesktopVM.isLoading = true
        errDesktopVM.errorMessage = "Desktop unavailable."
        renderInLiveWindow(NavigationStack { SandboxDesktopPreviewSubView(model: errDesktopVM) }, colorScheme: .light)
        renderInLiveWindow(
            NavigationStack {
                SandboxDesktopPreviewSubView(
                    coordinator: detailCoord,
                    boxID: "box-desktop-qa",
                    initialPNGData: nil
                )
            },
            colorScheme: .light
        )
        detailCoord.cloudSandboxSnapshots.append(
            CloudSandboxSnapshot(id: "snap-other-1", name: "other-snap", createdAt: "2026-12-07T11:00:00Z", size: "m", sourceBox: "other-box")
        )
        detailCoord.cloudSandboxGallerySnapshots = [
            CloudSandboxSnapshot(id: "gal-1", name: "gallery-py", gallery: true, createdAt: "2026-12-07T12:00:00Z", size: "s")
        ]
        let errSnapVM = SandboxSnapshotsViewModel(coordinator: detailCoord, boxID: "box-dev-sandbox-eu", boxName: "dev-sandbox-eu")
        errSnapVM.isWorking = true
        errSnapVM.errorMessage = "Snapshot limit reached."
        renderInLiveWindow(NavigationStack { SandboxSnapshotsSubView(model: errSnapVM) }, colorScheme: .dark)
        renderInLiveWindow(
            NavigationStack {
                SandboxSnapshotsSubView(
                    coordinator: detailCoord,
                    boxID: "box-empty-snaps",
                    boxName: "empty-snaps"
                )
            },
            colorScheme: .light
        )
        renderInLiveWindow(
            NavigationStack {
                SandboxPortsSubView(
                    coordinator: detailCoord,
                    boxID: "box-dev-sandbox-eu",
                    initialPorts: [
                        CloudSandboxPort(port: 3000, url: "https://3000-dev.box.zdr.sh", access: .public),
                        CloudSandboxPort(port: 5900, url: "https://5900-dev.box.zdr.sh", access: .private)
                    ]
                )
            },
            colorScheme: .dark
        )
        let loadingPortsVM = SandboxPortsViewModel(coordinator: detailCoord, boxID: "box-dev-sandbox-eu", initialPorts: [])
        loadingPortsVM.isLoading = true
        loadingPortsVM.errorMessage = "Port conflict."
        renderInLiveWindow(NavigationStack { SandboxPortsSubView(model: loadingPortsVM) }, colorScheme: .light)
        renderInLiveWindow(
            NavigationStack { SandboxPortsSubView(coordinator: detailCoord, boxID: "box-py-research-eu", initialPorts: []) },
            colorScheme: .dark
        )
        let errExposeVM = SandboxExposePortViewModel { _, _ in }
        errExposeVM.portText = "22"
        errExposeVM.errorMessage = "Port not allowed."
        renderInLiveWindow(SandboxExposePortSheet(model: errExposeVM), colorScheme: .dark)
        renderInLiveWindow(SandboxExposePortSheet { _, _ in }, colorScheme: .light)

        let alertNetVM = SandboxNetworkViewModel(
            coordinator: detailCoord,
            boxID: "box-dev-sandbox-eu",
            initialPolicy: CloudSandboxEgressPolicy(
                mode: .blockAll,
                allow: ["api.github.com"],
                deny: ["tracker.example"]
            )
        )
        alertNetVM.errorMessage = "Rule syntax invalid."
        alertNetVM.statusMessage = "Network rules saved."
        renderInLiveWindow(NavigationStack { SandboxNetworkSubView(model: alertNetVM) }, colorScheme: .dark)
        renderInLiveWindow(
            NavigationStack {
                SandboxNetworkSubView(
                    coordinator: detailCoord,
                    boxID: "box-dev-sandbox-eu",
                    initialPolicy: CloudSandboxEgressPolicy(mode: .allowAll, allow: [], deny: [])
                )
            },
            colorScheme: .light
        )

        // 5. LiveStreamingMessageRow & LiveThinkingContainerView via active StreamingDraftStore
        let streamCoord = makeCoordinator(scene: .cloudSandbox)
        let liveMsg = ChatMessage(
            id: "msg-live-b13",
            role: .assistant,
            text: "",
            toolCalls: [
                ToolCallItem(
                    id: "tc-live-1",
                    name: "run_command",
                    title: "Ran swift test",
                    summary: "Exit 0",
                    argumentsPretty: "{\"command\":\"swift test\"}",
                    output: "All tests passed",
                    isRunning: false,
                    diff: FileDiffRecord(
                        path: "App.swift",
                        addedLines: 2,
                        removedLines: 1,
                        unifiedDiff: "--- a/App.swift\n+++ b/App.swift\n@@ -1 +1 @@\n-old\n+new\n",
                        beforeBlake3: "aaa",
                        afterBlake3: "bbb"
                    ),
                    isExpanded: true
                )
            ],
            generatedImages: [
                GeneratedImageItem(
                    id: "img-live-1",
                    prompt: "Minimal studio workspace",
                    style: .illustration,
                    pngData: makeSamplePNGData(),
                    isGenerating: false
                )
            ],
            modelID: ZDRModelCatalog.defaultModelID,
            isStreaming: true
        )
        streamCoord.messages.append(liveMsg)
        streamCoord.isGenerating = true
        streamCoord.activeStatusVerb = "Writing code"
        streamCoord.streamingDraft.begin(
            messageID: liveMsg.id,
            initialText: "Streaming live tokens via isolated store.",
            initialReasoning: "Checking sandbox state before applying changes."
        )
        streamCoord.streamingDraft.thinkingElapsedSeconds = 3
        renderInLiveWindow(RootAgentView(coordinator: streamCoord), colorScheme: .dark)
        // Also test reasoning-only draft so LiveThinkingContainerView suppresses thinking row
        streamCoord.streamingDraft.begin(
            messageID: liveMsg.id,
            initialText: "",
            initialReasoning: "Reasoning before first prose token."
        )
        renderInLiveWindow(RootAgentView(coordinator: streamCoord), colorScheme: .light)
        streamCoord.streamingDraft.reset()
        streamCoord.isGenerating = false

        // 6. Suspended & transitioning Cloud Sandbox control bar + RootAgentView sheet presentations
        let suspendedCoord = makeCoordinator(scene: .cloudSandbox)
        suspendedCoord.activeTarget = .cloudSandbox(id: "box-py-research-eu", name: "py-research-eu")
        renderInLiveWindow(RootAgentView(coordinator: suspendedCoord), colorScheme: .dark)
        suspendedCoord.composerDraft = "Inspect @Cargo"
        renderInLiveWindow(RootAgentView(coordinator: suspendedCoord), colorScheme: .light)
        suspendedCoord.activeSheet = .cloudSandboxDetail(boxID: "box-py-research-eu")
        renderInLiveWindow(RootAgentView(coordinator: suspendedCoord), colorScheme: .dark)
        suspendedCoord.activeSheet = .createCloudSandbox
        renderInLiveWindow(RootAgentView(coordinator: suspendedCoord), colorScheme: .light)

        // 7. Live Find-in-conversation cache, match badge, session switch & scroll-to-bottom on IsolatedConversationStreamView
        struct IsolatedStreamTestHost: View {
            let coordinator: HarnessCoordinator
            let canvasState: RootCanvasUIState
            @FocusState private var isComposerFocused: Bool
            var body: some View {
                IsolatedConversationStreamView(
                    coordinator: coordinator,
                    canvasState: canvasState,
                    isComposerFocused: $isComposerFocused,
                    initialIsNearBottom: false
                )
            }
        }
        let findCoord = makeCoordinator(scene: .cloudSandbox)
        let findCanvas = RootCanvasUIState()
        if let windowScene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first {
            let findWindow = UIWindow(windowScene: windowScene)
            findWindow.frame = CGRect(x: 0, y: 0, width: 393, height: 852)
            let findHost = UIHostingController(
                rootView: IsolatedStreamTestHost(coordinator: findCoord, canvasState: findCanvas)
                    .preferredColorScheme(.dark)
            )
            findWindow.rootViewController = findHost
            findWindow.makeKeyAndVisible()
            findHost.view.layoutIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.03))
            // Trigger Find with a query matching existing sandbox messages (hits buildSearchableMessages & findMatchBadge)
            findCanvas.requestFindInConversation(initialQuery: "sandbox")
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            // Append a matching message while Find is active (hits messages.count onChange recompute)
            findCoord.messages.append(ChatMessage(id: "find-extra", role: .assistant, text: "Additional sandbox detail"))
            RunLoop.main.run(until: Date().addingTimeInterval(0.03))
            // Trigger scrollToBottom token & activeSessionID switch
            findCanvas.requestScrollToBottom()
            findCoord.activeSessionID = "sess-switch-b13"
            RunLoop.main.run(until: Date().addingTimeInterval(0.03))
            // Clear messages while Find is presented (hits closeAndWipe branch)
            findCoord.messages.removeAll()
            RunLoop.main.run(until: Date().addingTimeInterval(0.03))
            findWindow.isHidden = true
            findWindow.rootViewController = nil
        }
        #endif
    }

    @Test @MainActor func build13AllCloudSandboxViewModelsAndTargetsActionsEndToEnd() async throws {
        // Test Transferable CoreTransferable representations (`DataRepresentation`)
        let transferCoord = makeCoordinator(scene: .canvasStreamingTools)
        let textItem = ZDRRedactedTextTransferable(rawText: "Safe text", coordinator: transferCoord)
        let exportedText = try await textItem.exported(as: .utf8PlainText)
        #expect(String(decoding: exportedText, as: UTF8.self) == "Safe text")
        if let first = transferCoord.sessions.first {
            let mdItem = ZDRSessionMarkdownTransferable(sessionID: first.id, sessionTitle: first.title, coordinator: transferCoord)
            let exportedMD = try await mdItem.exported(as: .utf8PlainText)
            #expect(String(decoding: exportedMD, as: UTF8.self).contains(first.title))
        }

        // Mock HTTP session driving every Cloud Sandbox endpoint (success & error branches)
        let pngBytes = makeSamplePNGData()
        let failMode = ZDRAppTestAtomicFlag()
        let protoID = "b13-app-vm-\(UUID().uuidString)"
        ZDRAppMockURLProtocol.register(id: protoID) { req in
            let url = req.url!
            let path = url.path
            let method = req.httpMethod ?? "GET"
            let headers = ["Content-Type": "application/json", "X-ZDR-Retention": "0"]

            if failMode.value {
                let errBody = Data("{\"error\":\"Simulated gateway failure\",\"code\":\"conflict\"}".utf8)
                return (HTTPURLResponse(url: url, statusCode: 409, httpVersion: "HTTP/1.1", headerFields: headers)!, errBody)
            }

            let okBoxJSON = """
            {"id":"box-vm-1","name":"vm-box-1","hostname":"vm-box-1.box.zdr.sh","state":"running","size":"s","vcpus":2,"mem_mib":4096,"disk_gib":64,"image":"agent","keep_awake":true,"idle_timeout_s":900,"wake_on_stopped":true,"desktop":true,"ports":[{"port":3000,"url":"https://3000-vm.box.zdr.sh","access":"private"}]}
            """

            if path == "/v1/images" {
                let body = """
                {"images":[{"name":"agent","display_name":"Agent","description":"Coding image","desktop":false,"is_default":true,"sizes":["micro","s","m","l"],"warm_sizes":["s"]},{"name":"desktop","display_name":"Desktop","description":"GUI","desktop":true,"is_default":false,"sizes":["s","m","l"],"warm_sizes":["m"]}]}
                """
                return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: headers)!, Data(body.utf8))
            }
            if path == "/v1/snapshots" {
                let body = """
                {"snapshots":[{"id":"snap-1","name":"snap-v1","gallery":false,"created_at":"2026-12-07T12:00:00Z","size":"s","source_box":"vm-box-1"}],"gallery":[{"id":"gal-1","name":"gal-py","gallery":true,"created_at":"2026-12-07T10:00:00Z","size":"s"}]}
                """
                return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: headers)!, Data(body.utf8))
            }
            if path == "/v1/boxes" && method == "POST" {
                return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: headers)!, Data(okBoxJSON.utf8))
            }
            if path.hasSuffix("/fork") {
                let body = "{\"boxes\":[{\"id\":\"box-fork-1\",\"name\":\"vm-box-fork\",\"state\":\"running\",\"size\":\"s\",\"image\":\"agent\"}]}"
                return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: headers)!, Data(body.utf8))
            }
            if path.hasSuffix("/rename") && path.contains("/snapshots/") {
                let body = "{\"id\":\"snap-1\",\"name\":\"snap-v2\",\"gallery\":false,\"created_at\":\"2026-12-07T12:00:00Z\",\"size\":\"s\",\"source_box\":\"vm-box-1\"}"
                return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: headers)!, Data(body.utf8))
            }
            if path.contains("/snapshots/") && method == "DELETE" {
                return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: headers)!, Data("{}".utf8))
            }
            if path.hasSuffix("/snapshot") {
                let body = "{\"id\":\"snap-new\",\"name\":\"checkpoint-1\",\"gallery\":false,\"created_at\":\"2026-12-07T13:00:00Z\",\"size\":\"s\",\"source_box\":\"vm-box-1\"}"
                return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: headers)!, Data(body.utf8))
            }
            if path.hasSuffix("/exec/stream") {
                let sse = "event: stdout\ndata: {\"stream\":\"stdout\",\"data\":\"hello\\n\"}\n\nevent: stderr\ndata: {\"stream\":\"stderr\",\"data\":\"warn\\n\"}\n\nevent: exit\ndata: {\"exit_code\":0,\"timed_out\":false,\"duration_ms\":55,\"stdout_truncated\":false,\"stderr_truncated\":false}\n\n"
                let sseHeaders = ["Content-Type": "text/event-stream", "X-ZDR-Retention": "0"]
                return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: sseHeaders)!, Data(sse.utf8))
            }
            if path.hasSuffix("/exec") {
                let body = "{\"exit_code\":0,\"stdout\":\"src/\\nREADME.md\\n\",\"stderr\":\"\",\"timed_out\":false}"
                return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: headers)!, Data(body.utf8))
            }
            if path.hasSuffix("/files") && method == "GET" {
                let body = "{\"size\":11,\"offset\":0,\"bytes\":11,\"encoding\":\"utf-8\",\"content\":\"hello world\"}"
                return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: headers)!, Data(body.utf8))
            }
            if path.hasSuffix("/files") && method == "PUT" {
                let body = "{\"path\":\"/workspace/notes.md\",\"bytes\":5}"
                return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: headers)!, Data(body.utf8))
            }
            if path.hasSuffix("/stats") {
                let body = "{\"box_id\":\"box-vm-1\",\"state\":\"running\",\"guest\":{\"memory_used_bytes\":1000,\"memory_total_bytes\":4000,\"disk_used_bytes\":2000,\"processes\":10,\"load_avg_1m\":0.2,\"uptime_s\":120}}"
                return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: headers)!, Data(body.utf8))
            }
            if path.hasSuffix("/logs") {
                let body = "{\"lines\":[\"ready\",\"ok\"]}"
                return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: headers)!, Data(body.utf8))
            }
            if path.hasSuffix("/screenshot") {
                let pngHeaders = ["Content-Type": "image/png", "X-ZDR-Retention": "0"]
                return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: pngHeaders)!, pngBytes)
            }
            if path.hasSuffix("/ports") && method == "GET" {
                let body = "[{\"port\":3000,\"url\":\"https://3000-vm.box.zdr.sh\",\"access\":\"private\"}]"
                return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: headers)!, Data(body.utf8))
            }
            if path.contains("/ports/") && method == "PUT" {
                let body = "{\"port\":8080,\"url\":\"https://8080-vm.box.zdr.sh\",\"access\":\"public\"}"
                return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: headers)!, Data(body.utf8))
            }
            if path.contains("/ports/") && method == "DELETE" {
                return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: headers)!, Data("{}".utf8))
            }
            if path.hasSuffix("/egress") {
                let body = "{\"mode\":\"block_all\",\"allow\":[\"api.github.com\"],\"deny\":[\"bad.test\"]}"
                return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: headers)!, Data(body.utf8))
            }
            if path.hasSuffix("/events") {
                let sse = "id: 1:ev1\nevent: lifecycle\ndata: {\"id\":\"ev1\",\"at\":\"2026-12-07T12:00:00Z\",\"type\":\"resumed\"}\n\n"
                let sseHeaders = ["Content-Type": "text/event-stream", "X-ZDR-Retention": "0"]
                return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: sseHeaders)!, Data(sse.utf8))
            }
            if method == "DELETE" {
                return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: headers)!, Data("{}".utf8))
            }
            return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: headers)!, Data(okBoxJSON.utf8))
        }
        defer { ZDRAppMockURLProtocol.unregister(id: protoID) }

        let session = ZDRAppMockURLProtocol.makeSession(handlerID: protoID)
        let transport = try ZDRCloudTransport(apiKey: "zdr_test_b13_app_key_0123456789", session: session)
        let suite = "zdr.test.b13.vm.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite) ?? .standard
        defer { defaults.removePersistentDomain(forName: suite) }

        let coord = HarnessCoordinator(
            keychain: InMemoryKeychainStorage(),
            userDefaults: defaults,
            cloudTransport: transport,
            allowLoopbackForTesting: true
        )
        coord.cloudAuthState = .signedIn(email: "dev@zdr.sh", accountName: "dev", balanceEur: 10)
        coord.cloudBetaEnabled = true

        // 1. CreateCloudSandboxViewModel
        let createVM = CreateCloudSandboxViewModel(coordinator: coord)
        await createVM.loadCatalogIfNeeded()
        #expect(createVM.availableImages.count == 2)
        #expect(createVM.allSnapshots.count == 2)
        createVM.selectSize(.micro)
        createVM.selectImage("desktop")
        #expect(createVM.selectedSize == .s) // Desktop excludes micro
        createVM.selectSnapshot("snap-1")
        createVM.startingPoint = .image
        createVM.selectImage("agent")
        createVM.nameInput = "vm-box-1"
        let created = await createVM.submitCreate()
        #expect(created?.id == "box-vm-1")
        createVM.dismissError()

        failMode.value = true
        let failedCreate = await createVM.submitCreate()
        #expect(failedCreate == nil)
        #expect(createVM.errorMessage != nil)
        failMode.value = false

        // 2. CloudSandboxDetailViewModel
        let detailVM = CloudSandboxDetailViewModel(coordinator: coord, boxID: "box-vm-1")
        detailVM.copyHostname("vm-box-1.box.zdr.sh")
        #expect(detailVM.copiedHostname)
        await detailVM.refreshBox()
        await detailVM.subscribeToLifecycleEvents()
        await detailVM.triggerLifecycle(action: .suspend)
        await detailVM.applyPowerPatch(CloudSandboxPatchRequest(keepAwake: true))
        await detailVM.performResize(to: .m)
        #expect(detailVM.statusBannerMessage?.contains("Medium") == true)
        await detailVM.performFork()
        if let forked = detailVM.forkedBoxToSwitch {
            await detailVM.switchToForkedSandbox(forked)
        }
        // Error branches
        failMode.value = true
        await detailVM.applyPowerPatch(CloudSandboxPatchRequest(keepAwake: false))
        #expect(detailVM.operationError != nil)
        await detailVM.performResize(to: .l)
        await detailVM.performFork()
        #expect(await detailVM.performDelete() == false)
        failMode.value = false

        // 3. SandboxRenameViewModel & SandboxNewFileViewModel & SandboxExposePortViewModel
        let renameVM = SandboxRenameViewModel(currentName: "vm-box-1") { newName in
            try await coord.renameCloudSandbox(identifier: "box-vm-1", newName: newName)
        }
        renameVM.draft = "vm-box-renamed"
        #expect(renameVM.isValid)
        #expect(await renameVM.save() == true)
        failMode.value = true
        renameVM.draft = "vm-box-fail"
        #expect(await renameVM.save() == false)
        #expect(renameVM.errorMessage != nil)
        failMode.value = false

        let newFileVM = SandboxNewFileViewModel(directory: "/workspace") { name, body in
            try await coord.writeCloudSandboxFile(identifier: "box-vm-1", path: "/workspace/\(name)", content: body)
        }
        newFileVM.filename = "notes.md"
        newFileVM.fileContent = "hello"
        #expect(newFileVM.isValidName)
        #expect(await newFileVM.create() == true)
        failMode.value = true
        #expect(await newFileVM.create() == false)
        failMode.value = false

        let exposeVM = SandboxExposePortViewModel { port, access in
            _ = try await coord.setCloudSandboxPort(identifier: "box-vm-1", port: port, access: access)
        }
        exposeVM.portText = "5900"
        exposeVM.access = .public
        exposeVM.reconcilePrivateOnly()
        #expect(exposeVM.access == .private)
        exposeVM.portText = "8080"
        exposeVM.access = .public
        #expect(await exposeVM.submit() == true)
        failMode.value = true
        #expect(await exposeVM.submit() == false)
        failMode.value = false

        // 4. SandboxShellViewModel
        let shellVM = SandboxShellViewModel(coordinator: coord, boxID: "box-vm-1")
        await shellVM.executeStream(command: "echo hello")
        #expect(shellVM.outputText.contains("hello"))
        #expect(shellVM.exitCode == 0)
        shellVM.copyOutput()
        #expect(shellVM.copiedOutput)
        shellVM.run("ls -la")
        shellVM.cancel()

        // 5. SandboxFilesViewModel & SandboxFileEditorViewModel
        let filesVM = SandboxFilesViewModel(coordinator: coord, boxID: "box-vm-1")
        await filesVM.navigate(to: "/workspace")
        #expect(filesVM.entries.count == 2)
        try await filesVM.createNewFile(name: "notes.md", content: "hello")
        let editorVM = SandboxFileEditorViewModel(coordinator: coord, boxID: "box-vm-1", filePath: "/workspace/README.md")
        await editorVM.loadFile()
        #expect(editorVM.content == "hello world")
        editorVM.copyContent()
        editorVM.content = "updated"
        await editorVM.saveFile()
        #expect(editorVM.statusMessage == "File saved.")
        failMode.value = true
        await filesVM.loadDirectory("/workspace")
        await editorVM.loadFile()
        editorVM.content = "will fail"
        await editorVM.saveFile()
        failMode.value = false

        // 6. SandboxTelemetryViewModel & SandboxDesktopPreviewViewModel
        let telemetryVM = SandboxTelemetryViewModel(coordinator: coord, boxID: "box-vm-1")
        await telemetryVM.refreshTelemetry()
        #expect(telemetryVM.stats?.effectiveProcessCount == 10)
        #expect(telemetryVM.logLines == ["ready", "ok"])
        telemetryVM.logSearchQuery = "ok"
        #expect(telemetryVM.filteredLogLines == ["ok"])

        let desktopVM = SandboxDesktopPreviewViewModel(coordinator: coord, boxID: "box-vm-1")
        await desktopVM.refreshScreenshot()
        #expect(desktopVM.pngData == pngBytes)
        desktopVM.openZoomLightbox()
        #expect(desktopVM.lightboxPayload != nil)

        // 7. SandboxSnapshotsViewModel
        let snapVM = SandboxSnapshotsViewModel(coordinator: coord, boxID: "box-vm-1", boxName: "vm-box-1")
        await snapVM.loadSnapshotsIfNeeded()
        await snapVM.takeSnapshot(name: "bad name!!")
        #expect(snapVM.errorMessage != nil)
        await snapVM.takeSnapshot(name: "checkpoint-1")
        if let firstSnap = coord.cloudSandboxSnapshots.first {
            await snapVM.renameSnapshot(firstSnap, newName: "bad name!!")
            await snapVM.renameSnapshot(firstSnap, newName: "snap-v2")
            await snapVM.deleteSnapshot(firstSnap)
        }

        // 8. SandboxPortsViewModel
        let portsVM = SandboxPortsViewModel(coordinator: coord, boxID: "box-vm-1")
        await portsVM.refreshPorts()
        #expect(portsVM.ports.count == 1)
        portsVM.copyURL(for: portsVM.ports[0])
        try await portsVM.exposePort(8080, access: .public)
        await portsVM.updateAccess(for: portsVM.ports[0], makePublic: true)
        await portsVM.deletePort(8080)

        // 9. SandboxNetworkViewModel
        let netVM = SandboxNetworkViewModel(coordinator: coord, boxID: "box-vm-1")
        await netVM.loadPolicy()
        #expect(netVM.mode == .blockAll)
        netVM.newAllowEntry = "docs.zdr.sh"
        netVM.appendAllowEntry()
        netVM.newDenyEntry = "ads.test"
        netVM.appendDenyEntry()
        netVM.removeAllowEntry("docs.zdr.sh")
        netVM.removeDenyEntry("ads.test")
        await netVM.savePolicy()
        #expect(netVM.statusMessage == "Network rules saved.")

        // 10. TargetsSheetView static sandbox actions + final delete
        if let box = coord.cloudSandbox(forIdentifier: "box-vm-1") {
            let snapMsg = await TargetsSheetView.executeSandboxSnapshot(box, coordinator: coord)
            #expect(snapMsg.contains("Saved snapshot"))
            let forkMsg = await TargetsSheetView.executeSandboxFork(box, coordinator: coord)
            #expect(forkMsg?.contains("Forked") == true)
            let delErr = await TargetsSheetView.executeSandboxDelete(box, coordinator: coord)
            #expect(delErr == nil)
        }
        // Verify QA-scene branches of VMs as well
        let qaCoord = makeCoordinator(scene: .cloudSandboxDetail)
        let qaShellVM = SandboxShellViewModel(coordinator: qaCoord, boxID: "box-dev-sandbox-eu")
        qaShellVM.run("ls -la")
        #expect(qaShellVM.exitCode == 0)
        let qaFilesVM = SandboxFilesViewModel(coordinator: qaCoord, boxID: "box-dev-sandbox-eu")
        await qaFilesVM.loadDirectory("/workspace")
        try await qaFilesVM.createNewFile(name: "qa.txt", content: "qa")
        let qaEditorVM = SandboxFileEditorViewModel(coordinator: qaCoord, boxID: "box-dev-sandbox-eu", filePath: "/workspace/Cargo.toml")
        await qaEditorVM.loadFile()
        qaEditorVM.content = "edited"
        await qaEditorVM.saveFile()
        let qaTelemetryVM = SandboxTelemetryViewModel(coordinator: qaCoord, boxID: "box-dev-sandbox-eu")
        await qaTelemetryVM.refreshTelemetry()
        let qaNetVM = SandboxNetworkViewModel(coordinator: qaCoord, boxID: "box-dev-sandbox-eu")
        await qaNetVM.savePolicy()

        // Verify statusPillColors all tones
        for tone in [ZDRStatusTone.positive, .warning, .danger, .neutral] {
            _ = CloudSandboxDetailSheetView.statusPillColors(for: tone)
        }

        // Verify RootAgentView shared row action handler, primarySandboxLifecycleAction & file importer helpers
        #expect(RootAgentView.primarySandboxLifecycleAction(for: .running) == .suspend)
        #expect(RootAgentView.primarySandboxLifecycleAction(for: .suspended) == .resume)
        #expect(RootAgentView.primarySandboxLifecycleAction(for: .stopped) == .start)
        #expect(RootAgentView.primarySandboxLifecycleAction(for: .failed(nil)) == .start)
        #expect(RootAgentView.primarySandboxLifecycleAction(for: .starting) == nil)

        await RootAgentView.importPickedPhotoItems([], into: qaCoord)
        await RootAgentView.addPickedPhotosOffMainActor(
            [pngBytes],
            originSessionID: qaCoord.activeSessionID,
            into: qaCoord
        )
        #expect(!qaCoord.pendingPhotos.isEmpty)
        qaCoord.clearPhotos()
        RootAgentView.handleFileImporterResult(.failure(URLError(.cannotOpenFile)), into: qaCoord)
        #expect(qaCoord.bannerError?.kind == .general)
        RootAgentView.handleFileImporterResult(.success([]), into: qaCoord)

        // ApprovalSheetView session rule grant helper
        let ruleApprovalCoord = makeCoordinator(scene: .approvalStandard)
        let ruleSheet = ApprovalSheetView(coordinator: ruleApprovalCoord)
        ruleSheet.grantSessionRule(.commandPrefix(prefix: "swift test"))
        await Task.yield()

        // TargetsSheetView feedback notice + CloudSandboxDetailSheetView dialog/alert presentations
        #if canImport(UIKit)
        let feedbackTargetsCoord = makeCoordinator(scene: .harnessSwitcher)
        renderInLiveWindow(
            TargetsSheetView(coordinator: feedbackTargetsCoord, initialSandboxFeedback: "Saved snapshot dev-v1."),
            colorScheme: .dark
        )
        let dialogDetailVM = CloudSandboxDetailViewModel(coordinator: qaCoord, boxID: "box-dev-sandbox-eu")
        dialogDetailVM.pendingResizeTarget = .m
        dialogDetailVM.forkedBoxToSwitch = qaCoord.cloudSandboxes.first
        dialogDetailVM.showDeleteConfirmation = true
        renderInLiveWindow(CloudSandboxDetailSheetView(model: dialogDetailVM), colorScheme: .dark)
        #endif

        let rowCoord = makeCoordinator(scene: .canvasStreamingTools)
        let rowUI = RootCanvasUIState()
        var selectionTicks = 0
        var sendTicks = 0
        var focusCount = 0
        let handler = ConversationRowActionHandler(
            coordinator: rowCoord,
            canvasState: rowUI,
            onSelectionHaptic: { selectionTicks += 1 },
            onSendHaptic: { sendTicks += 1 },
            onFocusComposer: { focusCount += 1 },
            photoSaver: { _ in .permissionDenied }
        )
        let attachedPhoto = AttachedPhotoItem(filename: "p.jpg", jpegData: pngBytes)
        handler.tapAttachedPhoto(at: 0, in: [attachedPhoto])
        handler.copySensitiveText("copy me")
        if let firstUser = rowCoord.messages.first(where: { $0.role == .user }) {
            handler.beginEditingMessage(id: firstUser.id, reduceMotion: true)
        }
        if let firstAsst = rowCoord.messages.first(where: { $0.role == .assistant }) {
            handler.copyAssistantMessage(firstAsst)
            handler.regenerateAssistant(id: firstAsst.id)
            if let diff = firstAsst.toolCalls.compactMap(\.diff).first {
                handler.expandDiff(diff)
            }
            let genImg = GeneratedImageItem(id: "g1", prompt: "Test", style: .illustration, pngData: pngBytes, isGenerating: false)
            handler.tapGeneratedImage(genImg, messageID: firstAsst.id)
            await handler.saveGeneratedImage(pngBytes)
            handler.regenerateGeneratedImage(messageID: firstAsst.id, imageID: genImg.id)
        }
        handler.openSafeURL(URL(string: "https://zdr.sh/docs")!)
        #expect(selectionTicks >= 4)
        #expect(sendTicks >= 2)
        #expect(focusCount == 1)
        #expect(rowCoord.bannerError != nil)
        #expect(rowUI.expandedDiff != nil)
        #expect(rowUI.pendingExternalURL != nil)
    }

    // MARK: - Build 14: AccountHubView, HostedAgentSheetView, HostedAgentRunsView & NotificationRouter Coverage

    @Test @MainActor func accountHubViewAndSheetAllStatesCoverage() async throws {
        #expect(AccountHubView.AuthModal.deviceLogin.id == "deviceLogin")
        #expect(AccountHubView.AuthModal.apiKey.id == "apiKey")

        // Verify RootCanvasUIState modal sheet routing for Build 14 sheets
        #expect(RootCanvasUIState.modalSheet(from: .accountHub) == .accountHub)
        #expect(RootCanvasUIState.modalSheet(from: .hostedAgent) == nil)
        #expect(RootCanvasUIState.modalSheet(from: .sessionDrawer) == nil)
        #expect(RootCanvasUIState.modalSheet(from: nil) == nil)

        #if canImport(UIKit)
        // 1. Full QA Account Hub sheet (Dark + Warm Paper Light + AX2)
        let qaHubCoord = makeCoordinator(scene: .accountHub)
        renderInLiveWindow(AccountHubSheetView(coordinator: qaHubCoord), size: CGSize(width: 393, height: 1500), colorScheme: .dark)
        renderInLiveWindow(AccountHubSheetView(coordinator: qaHubCoord), size: CGSize(width: 393, height: 1500), colorScheme: .light)
        renderInLiveWindow(
            AccountHubSheetView(coordinator: qaHubCoord),
            size: CGSize(width: 393, height: 1800),
            colorScheme: .light,
            dynamicTypeSize: .accessibility2
        )

        // RootAgentView presenting .accountHub and .hostedAgent sheets
        renderInLiveWindow(RootAgentView(coordinator: qaHubCoord), colorScheme: .dark)
        let qaAgentCoord = makeCoordinator(scene: .hostedAgent)
        renderInLiveWindow(RootAgentView(coordinator: qaAgentCoord), colorScheme: .dark)

        // 2. Signed in with offline fallback usage + non-member / disabled beta (via mocked cloud transport)
        let protoID = "b14-accounthub-\(UUID().uuidString)"
        ZDRAppMockURLProtocol.register(id: protoID) { req in
            let url = req.url ?? URL(string: "https://api.zdr.sh/v1/usage")!
            let path = url.path
            let json: String
            if path.contains("/usage") {
                json = #"{"balance_eur":"10.00","today":{"spend_eur":"0.15","tokens":500,"requests":2},"offline_fallback":true}"#
            } else if path.contains("/account") {
                json = #"{"email":"dev@zdr.sh","slug":"dev","name":"Dev","balance_micros":10000000,"spent_micros":150000}"#
            } else if path.contains("/beta") {
                json = #"{"enabled":false,"member":false,"product":false,"tier":"free","beta_only":false,"microvm":false,"features":[]}"#
            } else if path.contains("/models") {
                json = #"{"data":[]}"#
            } else {
                json = #"{}"#
            }
            let resp = HTTPURLResponse(
                url: url,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "application/json"]
            )!
            return (resp, Data(json.utf8))
        }
        defer { ZDRAppMockURLProtocol.unregister(id: protoID) }

        let session = ZDRAppMockURLProtocol.makeSession(handlerID: protoID)
        let transport = try ZDRCloudTransport(apiKey: "zdr_test_b14_hub_0123456789", session: session)
        let hubSuite = "zdr.test.b14.hub.\(UUID().uuidString)"
        let hubDefaults = UserDefaults(suiteName: hubSuite) ?? .standard
        defer { hubDefaults.removePersistentDomain(forName: hubSuite) }
        let offlineCoord = HarnessCoordinator(
            keychain: InMemoryKeychainStorage(),
            userDefaults: hubDefaults,
            cloudTransport: transport,
            allowLoopbackForTesting: true
        )
        offlineCoord.completeOnboarding()
        offlineCoord.cloudAuthState = .signedIn(email: "dev@zdr.sh", accountName: "Dev", balanceEur: 10.00)
        await offlineCoord.refreshAccountAndUsage()
        #expect(offlineCoord.usageSummary?.offlineFallback == true)
        renderInLiveWindow(NavigationStack { AccountHubView(coordinator: offlineCoord) }, colorScheme: .dark)

        // 3. Signed in with nil usage ("Load usage") & nil beta status
        let noUsageCoord = makeCoordinator()
        noUsageCoord.completeOnboarding()
        noUsageCoord.cloudAuthState = .signedIn(email: "dev@zdr.sh", accountName: "Dev", balanceEur: nil)
        renderInLiveWindow(NavigationStack { AccountHubView(coordinator: noUsageCoord) }, colorScheme: .light)

        // 4. Authorizing state
        let authCoord = makeCoordinator()
        authCoord.completeOnboarding()
        authCoord.cloudAuthState = .authorizing(
            userCode: "ZDR-4821",
            verificationURL: URL(string: "https://zdr.sh/device")!,
            expiresAt: Date().addingTimeInterval(300)
        )
        renderInLiveWindow(NavigationStack { AccountHubView(coordinator: authCoord) }, colorScheme: .dark)

        // 5. Signed-out state (Dark + Warm Paper Light)
        let signedOutCoord = makeCoordinator()
        signedOutCoord.completeOnboarding()
        signedOutCoord.cloudAuthState = .signedOut
        renderInLiveWindow(NavigationStack { AccountHubView(coordinator: signedOutCoord) }, colorScheme: .dark)
        renderInLiveWindow(NavigationStack { AccountHubView(coordinator: signedOutCoord) }, colorScheme: .light)
        #endif
    }

    @Test @MainActor func hostedAgentViewsAllStatesRunsAndMarkdownCoverage() async {
        // Pure toolEventCaption coverage
        #expect(HostedAgentView.toolEventCaption(for: nil) == nil)
        #expect(
            HostedAgentView.toolEventCaption(
                for: HostedAgentToolEvent(kind: .toolCall, rawType: "tool_call", tool: "shell", subject: "swift test")
            ) == "shell · swift test"
        )
        #expect(
            HostedAgentView.toolEventCaption(
                for: HostedAgentToolEvent(kind: .fileChange, rawType: "file_change", subject: "README.md")
            ) == "README.md"
        )
        #expect(
            HostedAgentView.toolEventCaption(
                for: HostedAgentToolEvent(kind: .toolCall, rawType: "tool_call", tool: "grep")
            ) == "grep"
        )
        #expect(
            HostedAgentView.toolEventCaption(
                for: HostedAgentToolEvent(kind: .other, rawType: "other", message: "Checking status")
            ) == "Checking status"
        )
        #expect(
            HostedAgentView.toolEventCaption(
                for: HostedAgentToolEvent(kind: .other, rawType: "other")
            ) == nil
        )

        #if canImport(UIKit)
        // 1. QA Hosted Agent sheet (ready + high-risk approval + Markdown + runs + transitions, Dark + Light + AX2)
        let qaCoord = makeCoordinator(scene: .hostedAgent)
        let qaStore = qaCoord.hostedAgentStore()
        renderInLiveWindow(HostedAgentSheetView(store: qaStore), size: CGSize(width: 393, height: 1800), colorScheme: .dark)
        renderInLiveWindow(HostedAgentSheetView(store: qaStore), size: CGSize(width: 393, height: 1800), colorScheme: .light)
        renderInLiveWindow(
            HostedAgentSheetView(store: qaStore),
            size: CGSize(width: 393, height: 2200),
            colorScheme: .light,
            dynamicTypeSize: .accessibility2
        )

        // Agent settings (loaded values, zdrAgent runtime with no approval
        // contract: "ask" is filtered out and the default is allow).
        let settingsStore = HostedAgentStore(transport: CoverageMockHostedAgentTransport())
        let sampleSettings = HostedAgentSettings(
            model: HostedAgentSettingsModel(
                value: "glm-5.3",
                defaultValue: "glm-5.3",
                inEffect: "glm-5.3",
                options: [
                    HostedAgentModelOption(id: "glm-5.3", name: "GLM 5.3"),
                    HostedAgentModelOption(id: "kimi-k2", name: "Kimi K2"),
                ],
                appliesAt: "immediate"
            ),
            runtime: HostedAgentSettingsRuntime(
                kind: "zdr-agent",
                name: "zdrAgent",
                changeable: false,
                reason: "The runtime is fixed for this agent."
            ),
            externalEffects: HostedAgentExternalEffects(
                value: "allow",
                defaultValue: "allow",
                options: ["ask", "allow", "deny"],
                appliesAt: "next_turn"
            ),
            instructions: "Be brief.",
            reasoningEffort: "high",
            boxSize: "m",
            keepAwake: true,
            vaultID: "vault-1",
            applies: "next_rebuild"
        )
        settingsStore.applyQAPreviewState(
            agent: HostedAgent(id: "ag-settings", name: "Atlas", state: .ready, kind: "zdr-agent", health: .healthy),
            kinds: [
                HostedAgentKind(
                    id: "zdr-agent",
                    name: "zdrAgent",
                    available: true,
                    capabilities: ["agentkit.tools.v1", "shell", "file"]
                )
            ],
            defaultKind: "zdr-agent",
            settings: sampleSettings,
            connection: .ready
        )
        renderInLiveWindow(
            HostedAgentSettingsView(store: settingsStore),
            size: CGSize(width: 393, height: 1800),
            colorScheme: .dark
        )
        renderInLiveWindow(
            HostedAgentSettingsView(store: settingsStore),
            size: CGSize(width: 393, height: 2200),
            colorScheme: .light,
            dynamicTypeSize: .accessibility2
        )

        // Runs view populated (all run states + valid/invalid dates, Dark + Light + AX2)
        let runsStore = HostedAgentStore(transport: CoverageMockHostedAgentTransport())
        runsStore.applyQAPreviewState(
            agent: HostedAgent(id: "ag-runs", name: "Atlas", state: .ready, kind: "agent", health: .healthy),
            runs: [
                HostedAgentRun(id: "r1", startedAt: "2026-12-09T10:00:00Z", state: .running, inputTokens: 400, outputTokens: 120, toolCalls: 2),
                HostedAgentRun(id: "r2", startedAt: "2026-12-09T09:00:00.250Z", state: .ok, inputTokens: 800, outputTokens: 200, toolCalls: 1),
                HostedAgentRun(id: "r3", startedAt: "2026-12-09T08:00:00Z", state: .failed, inputTokens: 100, outputTokens: 0, error: "Command timed out.", toolCalls: 0),
                HostedAgentRun(id: "r4", startedAt: "", state: .stopped, inputTokens: 50, outputTokens: 10, toolCalls: 0),
                HostedAgentRun(id: "r5", startedAt: "invalid-date", state: .unknown, inputTokens: 0, outputTokens: 0, toolCalls: 0)
            ],
            connection: .ready
        )
        renderInLiveWindow(NavigationStack { HostedAgentRunsView(store: runsStore) }, colorScheme: .dark)
        renderInLiveWindow(NavigationStack { HostedAgentRunsView(store: runsStore) }, colorScheme: .light)
        renderInLiveWindow(
            NavigationStack { HostedAgentRunsView(store: runsStore) },
            colorScheme: .dark,
            dynamicTypeSize: .accessibility2
        )

        // Runs view empty (Dark + Warm Paper Light)
        let emptyRunsStore = HostedAgentStore(transport: CoverageMockHostedAgentTransport())
        emptyRunsStore.applyQAPreviewState(
            agent: HostedAgent(id: "ag-empty-runs", name: "Atlas", state: .ready, kind: "agent", health: .healthy),
            runs: [],
            connection: .ready
        )
        renderInLiveWindow(NavigationStack { HostedAgentRunsView(store: emptyRunsStore) }, colorScheme: .dark)
        renderInLiveWindow(NavigationStack { HostedAgentRunsView(store: emptyRunsStore) }, colorScheme: .light)

        // 2. Signed-out state
        let signedOutStore = HostedAgentStore(transport: CoverageMockHostedAgentTransport())
        signedOutStore.applyQAPreviewState(agent: nil, connection: .signedOut)
        renderInLiveWindow(HostedAgentSheetView(store: signedOutStore), colorScheme: .dark)

        // 3. Loading state (agent == nil, isLoading == true)
        let loadingTransport = CoverageMockHostedAgentTransport()
        await loadingTransport.setBlockFetchHome(true)
        let loadingStore = HostedAgentStore(transport: loadingTransport)
        let loadingTask = Task { await loadingStore.refreshAll() }
        await Task.yield()
        try? await Task.sleep(for: .milliseconds(25))
        renderInLiveWindow(HostedAgentView(store: loadingStore), colorScheme: .dark)
        await loadingTransport.resumeFetchHome()
        await loadingTask.value

        // 4. Offline & Failed (with requestID and without requestID) when agent == nil
        let offlineStore = HostedAgentStore(transport: CoverageMockHostedAgentTransport())
        offlineStore.applyQAPreviewState(agent: nil, connection: .offline)
        renderInLiveWindow(HostedAgentView(store: offlineStore), colorScheme: .dark)

        let failedWithReqStore = HostedAgentStore(transport: CoverageMockHostedAgentTransport())
        failedWithReqStore.applyQAPreviewState(agent: nil, connection: .failed("Gateway error", "req-991"))
        renderInLiveWindow(HostedAgentView(store: failedWithReqStore), colorScheme: .dark)

        let failedNoReqStore = HostedAgentStore(transport: CoverageMockHostedAgentTransport())
        failedNoReqStore.applyQAPreviewState(agent: nil, connection: .failed("Gateway error", nil))
        renderInLiveWindow(HostedAgentView(store: failedNoReqStore), colorScheme: .light)

        // 5. Empty account create view (idle + working)
        let createTransport = CoverageMockHostedAgentTransport()
        let createStore = HostedAgentStore(transport: createTransport)
        createStore.applyQAPreviewState(agent: nil, connection: .idle)
        renderInLiveWindow(HostedAgentView(store: createStore), colorScheme: .dark)
        await createTransport.setBlockCreateAgent(true)
        let createTask = Task { await createStore.createAgent(name: "Assistant", purpose: "Checks") }
        await Task.yield()
        try? await Task.sleep(for: .milliseconds(25))
        renderInLiveWindow(HostedAgentView(store: createStore), colorScheme: .light)
        await createTransport.resumeCreateAgent()
        await createTask.value
        #expect(createStore.agent != nil)

        // 6. Paused + billingSuspended + notAnswering + reconnecting + empty messages + lastCheckedAt + standard approval + activeRun
        let richStore = HostedAgentStore(transport: CoverageMockHostedAgentTransport())
        richStore.applyQAPreviewState(
            agent: HostedAgent(
                id: "ag-paused",
                name: "Nova",
                purpose: "",
                state: .paused,
                billingSuspended: true,
                kind: "",
                health: .notAnswering,
                lastCheckedAt: "2026-12-09T09:15:00Z"
            ),
            messages: [],
            runs: [
                HostedAgentRun(id: "r-live", startedAt: "2026-12-09T09:14:00Z", state: .running, toolCalls: 3)
            ],
            approvals: [
                HostedAgentApproval(
                    id: "ap-std",
                    tool: "write",
                    effect: "write",
                    summary: "Update changelog file",
                    command: "git status",
                    state: .pending
                ),
                HostedAgentApproval(
                    id: "ap-empty",
                    tool: "shell",
                    effect: "execute",
                    summary: "",
                    command: "",
                    state: .pending
                )
            ],
            transitions: [],
            connection: .reconnecting(attempt: 2, retryInSeconds: 4)
        )
        richStore.draft = "Check build"
        renderInLiveWindow(HostedAgentView(store: richStore), size: CGSize(width: 393, height: 1800), colorScheme: .dark)
        renderInLiveWindow(
            HostedAgentView(store: richStore),
            size: CGSize(width: 393, height: 2200),
            colorScheme: .light,
            dynamicTypeSize: .accessibility2
        )

        // 7. Starting + offline + failed messages + notice + unparseable transition + nil lastCheckedAt
        let edgeStore = HostedAgentStore(transport: CoverageMockHostedAgentTransport())
        edgeStore.applyQAPreviewState(
            agent: HostedAgent(
                id: "ag-start",
                name: "Orbit",
                purpose: "Monitoring",
                state: .starting,
                billingSuspended: false,
                kind: "custom",
                health: .unchecked,
                lastCheckedAt: nil
            ),
            messages: [
                HostedAgentMessage(id: "m-notice", role: .notice, text: "Agent started."),
                HostedAgentMessage(id: "m-fail-1", role: .assistant, text: "Turn interrupted.", state: .failed),
                HostedAgentMessage(id: "m-fail-2", role: .assistant, text: "", state: .failed),
                HostedAgentMessage(id: "m-stop-1", role: .assistant, text: "Partial work before stop.", state: .stopped),
                HostedAgentMessage(id: "m-stop-2", role: .assistant, text: "", state: .stopped)
            ],
            runs: [
                HostedAgentRun(id: "r-zero", startedAt: "2026-12-09T09:14:00Z", state: .running, toolCalls: 0)
            ],
            transitions: [
                HostedAgentTransition(at: "moments ago", state: "needs_attention")
            ],
            connection: .offline
        )
        renderInLiveWindow(HostedAgentView(store: edgeStore), size: CGSize(width: 393, height: 1600), colorScheme: .dark)

        edgeStore.applyQAPreviewState(
            agent: HostedAgent(id: "ag-fail", name: "Orbit", state: .ready, kind: "agent", health: .healthy, lastCheckedAt: nil),
            transitions: [],
            connection: .failed("Temporary issue", nil)
        )
        renderInLiveWindow(HostedAgentView(store: edgeStore), colorScheme: .light)

        // 8. Live streaming state: empty liveDraft + lastToolEvent, then non-empty Markdown liveDraft, plus resolving approval
        let streamTransport = CoverageMockHostedAgentTransport()
        let streamStore = HostedAgentStore(transport: streamTransport, notifier: RecordingHostedAgentNotifier())
        streamStore.applyQAPreviewState(
            agent: HostedAgent(id: "ag-stream", name: "Atlas", state: .ready, kind: "agent", conversationID: "conv-1", health: .healthy),
            conversationID: "conv-1",
            connection: .ready
        )

        // Turn A: emit tool event while liveDraft is empty
        await streamTransport.prepareManualTurnStream()
        streamStore.draft = "Run checks"
        let sendTaskA = Task { await streamStore.send() }
        await Task.yield()
        try? await Task.sleep(for: .milliseconds(30))
        await streamTransport.emitTurnEvent(
            .tool(HostedAgentToolEvent(kind: .toolCall, rawType: "tool_call", tool: "shell", subject: "xcodebuild test"))
        )
        try? await Task.sleep(for: .milliseconds(25))
        renderInLiveWindow(HostedAgentView(store: streamStore), size: CGSize(width: 393, height: 1600), colorScheme: .dark)
        await streamTransport.finishTurnStream()
        await sendTaskA.value

        // Turn B: emit Markdown text delta while streaming
        await streamTransport.prepareManualTurnStream()
        streamStore.draft = "Summarize"
        let sendTaskB = Task { await streamStore.send() }
        await Task.yield()
        try? await Task.sleep(for: .milliseconds(30))
        await streamTransport.emitTurnEvent(.text("## Build Summary\n\nAll tests **passed**."))
        try? await Task.sleep(for: .milliseconds(25))
        renderInLiveWindow(HostedAgentView(store: streamStore), size: CGSize(width: 393, height: 1600), colorScheme: .light)
        await streamTransport.finishTurnStream()
        await sendTaskB.value

        // Emit approval and hold decision to render isResolving state
        let liveApproval = HostedAgentApproval(id: "ap-live", tool: "shell", effect: "read", summary: "Read version", state: .pending)
        streamStore.applyQAPreviewState(
            agent: HostedAgent(id: "ag-stream", name: "Atlas", state: .ready, kind: "agent", conversationID: "conv-1", health: .healthy),
            conversationID: "conv-1",
            approvals: [liveApproval],
            connection: .ready
        )
        await streamTransport.setBlockDecideApproval(true)
        let resolveTask = Task { await streamStore.resolve(liveApproval, decision: .allow) }
        await Task.yield()
        try? await Task.sleep(for: .milliseconds(25))
        renderInLiveWindow(HostedAgentView(store: streamStore), size: CGSize(width: 393, height: 1600), colorScheme: .dark)
        await streamTransport.resumeDecideApproval()
        await resolveTask.value

        // Exercise store lifecycle operations cleanly
        await streamStore.setPaused(true)
        await streamStore.setPaused(false)
        await streamStore.rebuild()
        await streamStore.deleteAgent()
        #expect(streamStore.agent == nil)
        #endif
    }

    @Test @MainActor func hostedAgentNotificationRouterAndLockGuardCoverage() {
        #expect(HostedAgentNotificationRouter.foregroundPresentationOptions == [.banner, .list, .sound])
        #expect(HostedAgentNotificationRouter.isRetiredHostedAction(HostedAgentNotificationAction.allow))
        #expect(HostedAgentNotificationRouter.isRetiredHostedAction(HostedAgentNotificationAction.deny))
        #expect(HostedAgentNotificationRouter.isRetiredHostedAction(HostedAgentNotificationAction.open))
        #expect(!HostedAgentNotificationRouter.isRetiredHostedAction(UNNotificationDefaultActionIdentifier))

        #if canImport(UIKit)
        let delegate = ZDRAppNotificationDelegate()
        let launched = delegate.application(UIApplication.shared, didFinishLaunchingWithOptions: nil)
        #expect(launched)
        #endif

        let categories = HostedAgentNotificationRouter.allNotificationCategories()
        #expect(categories.count == 5)
        #expect(!categories.contains(where: { $0.identifier == LocalHostedAgentNotifier.approvalCategory }))
        #expect(!categories.contains(where: { $0.identifier == LocalHostedAgentNotifier.runCategory }))

        let router = HostedAgentNotificationRouter()
        let center = NotificationCenter()

        final class NotificationRecorder: @unchecked Sendable {
            private let lock = NSLock()
            private var _routes: [ZDRNotificationRoute] = []
            private var _retiredEvents = 0

            func recordRoute(_ route: ZDRNotificationRoute) {
                lock.withLock { _routes.append(route) }
            }

            func recordRetired() {
                lock.withLock { _retiredEvents += 1 }
            }

            var routes: [ZDRNotificationRoute] { lock.withLock { _routes } }
            var retiredEvents: Int { lock.withLock { _retiredEvents } }
        }

        let recorder = NotificationRecorder()
        let routeObserver = center.addObserver(
            forName: HostedAgentNotificationRouter.routeNotification,
            object: nil,
            queue: nil
        ) { note in
            if let route = note.userInfo?[HostedAgentNotificationRouter.routeKey] as? ZDRNotificationRoute {
                recorder.recordRoute(route)
            }
        }
        let decisionObserver = center.addObserver(
            forName: HostedAgentNotificationAction.decisionNotification,
            object: nil,
            queue: nil
        ) { _ in recorder.recordRetired() }
        let openObserver = center.addObserver(
            forName: HostedAgentNotificationAction.openAgentNotification,
            object: nil,
            queue: nil
        ) { _ in recorder.recordRetired() }
        defer {
            center.removeObserver(routeObserver)
            center.removeObserver(decisionObserver)
            center.removeObserver(openObserver)
        }

        // 1. Retired hosted Agent actions never enqueue decisions, never post
        // hosted notifications, and never open the hosted surface.
        for locked in [true, false] {
            router.isAppLockedProvider = { locked }
            for action in [
                HostedAgentNotificationAction.allow,
                HostedAgentNotificationAction.deny,
                HostedAgentNotificationAction.open
            ] {
                router.handleNotificationResponse(
                    actionIdentifier: action,
                    userInfo: [HostedAgentNotificationAction.approvalIDKey: "ap-retired-1"],
                    notificationCenter: center
                )
            }
        }
        #expect(recorder.retiredEvents == 0)
        #expect(recorder.routes.isEmpty)

        // 2. Stale hosted route is ignored; a session route still arrives.
        router.handleNotificationResponse(
            actionIdentifier: UNNotificationDefaultActionIdentifier,
            userInfo: [ZDRNotificationCategory.routeKey: "hosted_agent"],
            notificationCenter: center
        )
        #expect(recorder.routes.isEmpty)

        router.handleNotificationResponse(
            actionIdentifier: UNNotificationDefaultActionIdentifier,
            userInfo: [
                ZDRNotificationCategory.routeKey: "session",
                ZDRNotificationCategory.sessionIDKey: "session-router"
            ],
            notificationCenter: center
        )
        #expect(recorder.routes == [.session(id: "session-router")])

        // 3. Direct route handler receives general routes only.
        let handled = OSAllocatedUnfairLock<[ZDRNotificationRoute]>(initialState: [])
        router.routeHandler = { route in handled.withLock { $0.append(route) } }
        router.handleNotificationResponse(
            actionIdentifier: UNNotificationDefaultActionIdentifier,
            userInfo: [ZDRNotificationCategory.routeKey: "admin"],
            notificationCenter: center
        )
        router.handleNotificationResponse(
            actionIdentifier: UNNotificationDefaultActionIdentifier,
            userInfo: [ZDRNotificationCategory.routeKey: "hosted_agent"],
            notificationCenter: center
        )
        #expect(handled.withLock { $0 } == [.admin])
        router.routeHandler = nil
    }

    // MARK: - Build 16: Update Gate, Notification Routing, Voice Dictation, Lightbox, Settings & Hardening Coverage

    @Test @MainActor func build16AppUpdateRequiredViewAllStatesAndAppearances() {
        #if canImport(UIKit)
        // 1. Standard QA update-required gate in Dark, Warm Paper Light, and AX2
        let qaCoord = makeCoordinator(scene: .appUpdateRequired)
        #expect(qaCoord.isAppUpdateRequired)
        renderInLiveWindow(
            AppUpdateRequiredView(
                coordinator: qaCoord,
                currentVersion: ZDRAppVersion(shortVersion: "1.3.0", build: 16)
            ),
            size: CGSize(width: 393, height: 1200),
            colorScheme: .dark
        )
        renderInLiveWindow(
            AppUpdateRequiredView(
                coordinator: qaCoord,
                currentVersion: ZDRAppVersion(shortVersion: "1.3.0", build: 16)
            ),
            size: CGSize(width: 393, height: 1200),
            colorScheme: .light
        )
        renderInLiveWindow(
            AppUpdateRequiredView(
                coordinator: qaCoord,
                currentVersion: ZDRAppVersion(shortVersion: "1.3.0", build: 16)
            ),
            size: CGSize(width: 393, height: 1600),
            colorScheme: .dark,
            dynamicTypeSize: .accessibility2
        )

        // 2. Checking state + error notice + haptics disabled
        qaCoord.isCheckingForUpdates = true
        qaCoord.lastUpdateCheckError = "Could not check for updates right now."
        renderInLiveWindow(
            AppUpdateRequiredView(coordinator: qaCoord),
            size: CGSize(width: 393, height: 1200),
            colorScheme: .light,
            hapticsEnabled: false
        )

        // 3. Manifest with build == 0 and blank/nil release notes + default bundle version
        let minimalManifest = ZDRAppReleaseManifest(
            latestVersion: "1.5.0",
            latestBuild: 0,
            releaseNotes: "   \n  "
        )
        let minimalCoord = makeCoordinator()
        minimalCoord.appUpdateStatus = .updateRequired(
            manifest: minimalManifest,
            updateURL: ZDRAppReleasePolicy.defaultUpdateURL
        )
        renderInLiveWindow(
            AppUpdateRequiredView(
                coordinator: minimalCoord,
                currentVersion: ZDRAppVersion(shortVersion: "1.3.0", build: 0)
            ),
            size: CGSize(width: 393, height: 1200),
            colorScheme: .dark
        )

        // 4. Nil manifest fallback (.upToDate)
        let upToDateCoord = makeCoordinator()
        upToDateCoord.appUpdateStatus = .upToDate
        renderInLiveWindow(
            AppUpdateRequiredView(coordinator: upToDateCoord),
            size: CGSize(width: 393, height: 1200),
            colorScheme: .light
        )
        #endif
    }

    @Test @MainActor func build16SessionControllerNotificationRoutingAndBackgroundTurnTask() async {
        // 1. Locked deferral -> unlock drains .session(id:)
        let coord1 = makeCoordinator(scene: .sessionDrawer)
        let targetSession = ConversationSession(
            id: "s-route-target",
            title: "Build 16 Notification Target",
            targetName: "ZDR Cloud",
            messages: [ChatMessage(role: .assistant, text: "Ready to review.")]
        )
        coord1.sessions.insert(targetSession, at: 0)
        coord1.activeSheet = .settings
        coord1.lockWithFaceID = true

        let controller1 = ZDRAppSessionController(
            coordinator: coord1,
            intentRouter: ZDRIntentRouter(),
            appLockGate: CoverageMockBiometricGate(result: .success(true)),
            overlayPresenter: { _, _ in },
            processArgumentsProvider: { ["ZDRApp"] }
        )
        #expect(controller1.isAppLocked)

        controller1.handleNotificationRoute(.session(id: targetSession.id))
        #expect(controller1.pendingNotificationRoute == .session(id: targetSession.id))
        #expect(coord1.activeSheet == .settings)

        // Draining while still locked is a no-op
        controller1.drainPendingNotificationRouteIfUnlocked()
        #expect(controller1.pendingNotificationRoute == .session(id: targetSession.id))

        await controller1.unlockApp(scenePhase: .active)
        #expect(!controller1.isAppLocked)
        #expect(controller1.pendingNotificationRoute == nil)
        #expect(coord1.activeSessionID == targetSession.id)
        #expect(coord1.activeSheet == nil)

        // Unlocked immediate .session(id:) with missing ID clears activeSheet cleanly
        coord1.activeSheet = .settings
        controller1.handleNotificationRoute(.session(id: "non-existent-session"))
        #expect(coord1.activeSheet == nil)

        // 2. Locked deferral -> unlock drains the held route, but the retired
        // hosted Agent route presents nothing.
        controller1.handleScenePhaseChange(.background)
        #expect(controller1.isAppLocked)
        controller1.handleNotificationRoute(.hostedAgent)
        #expect(controller1.pendingNotificationRoute == .hostedAgent)
        await controller1.unlockApp(scenePhase: .active)
        #expect(coord1.activeSheet == nil)
        #expect(controller1.pendingNotificationRoute == nil)

        // 3. Locked deferral -> unlock drains .approval (active non-expired local approval)
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        let activeChallenge = ApprovalChallenge(
            challengeID: "ap-route-live",
            sessionID: targetSession.id,
            toolCallID: "tc-route",
            toolName: "shell",
            consequenceHeadline: "Run test suite",
            commandPreview: "swift test",
            cwd: "/workspace",
            riskTier: .low,
            sandboxKind: .seatbeltOrLandlock,
            argsBlake3: "abcd",
            issuedAtMs: nowMs,
            expiresAtMs: nowMs + 120_000,
            minHoldMs: 0,
            macHex: "0123"
        )
        coord1.pendingApproval = activeChallenge
        coord1.isApprovalMinimized = true
        coord1.activeSheet = nil
        controller1.handleScenePhaseChange(.background)
        controller1.handleNotificationRoute(.approval)
        await controller1.unlockApp(scenePhase: .active)
        #expect(coord1.isApprovalMinimized == false)
        #expect(coord1.activeSheet == .approval)

        // 4. Unlocked .approval with an expired local approval no longer falls
        // back to the retired hosted Agent, even if a hosted approval is pending
        let expiredChallenge = ApprovalChallenge(
            challengeID: "ap-route-expired",
            sessionID: targetSession.id,
            toolCallID: "tc-route-exp",
            toolName: "shell",
            consequenceHeadline: "Expired action",
            commandPreview: "ls",
            cwd: "/workspace",
            riskTier: .low,
            sandboxKind: .seatbeltOrLandlock,
            argsBlake3: "abcd",
            issuedAtMs: nowMs - 200_000,
            expiresAtMs: nowMs - 10_000,
            minHoldMs: 0,
            macHex: "0123"
        )
        coord1.pendingApproval = expiredChallenge
        coord1.isApprovalMinimized = true
        coord1.activeSheet = nil
        coord1.hostedAgentStore().applyQAPreviewState(
            agent: HostedAgent(id: "ag-route", name: "Atlas", state: .ready, kind: "agent", health: .healthy),
            approvals: [
                HostedAgentApproval(id: "hap-1", tool: "shell", effect: "execute", summary: "Run check", state: .pending)
            ],
            connection: .ready
        )
        controller1.handleNotificationRoute(.approval)
        #expect(coord1.activeSheet == nil)
        #expect(coord1.isApprovalMinimized == false)

        // 5. Unlocked .approval when local approval is expired & hosted approvals empty -> clears minimized flag
        coord1.hostedAgentStore().applyQAPreviewState(
            agent: HostedAgent(id: "ag-route", name: "Atlas", state: .ready, kind: "agent", health: .healthy),
            approvals: [],
            connection: .ready
        )
        coord1.activeSheet = nil
        coord1.isApprovalMinimized = true
        controller1.handleNotificationRoute(.approval)
        #expect(coord1.isApprovalMinimized == false)
        #expect(coord1.activeSheet == nil)

        // 6. Locked deferral -> unlock drains .appUpdate
        controller1.handleScenePhaseChange(.background)
        controller1.handleNotificationRoute(.appUpdate)
        #expect(controller1.pendingNotificationRoute == .appUpdate)
        await controller1.unlockApp(scenePhase: .active)
        #expect(coord1.activeSheet == .settings)
        #expect(controller1.pendingNotificationRoute == nil)

        // 7. Background turn completion task path (natural completion + early foreground cancel)
        let bgCoord = makeCoordinator()
        bgCoord.lockWithFaceID = false
        let bgController = ZDRAppSessionController(
            coordinator: bgCoord,
            intentRouter: ZDRIntentRouter(),
            overlayPresenter: { _, _ in },
            processArgumentsProvider: { ["ZDRApp"] }
        )
        bgCoord.isGenerating = true
        bgController.handleScenePhaseChange(.background)
        try? await Task.sleep(for: .milliseconds(60))
        bgCoord.isGenerating = false
        // Wait past one 500ms monitor check so completion branch flushes vault writes and ends background task
        try? await Task.sleep(for: .milliseconds(620))

        // Early cancel when returning to foreground while still generating
        bgCoord.isGenerating = true
        bgController.handleScenePhaseChange(.background)
        try? await Task.sleep(for: .milliseconds(40))
        bgController.handleScenePhaseChange(.active)
        bgCoord.isGenerating = false
        try? await Task.sleep(for: .milliseconds(30))
    }

    @Test @MainActor func build16NotificationRouterCategoriesAndRouteDispatch() {
        let categories = HostedAgentNotificationRouter.allNotificationCategories()
        let ids = Set(categories.map(\.identifier))
        #expect(ids.contains(ZDRNotificationCategory.reply))
        #expect(ids.contains(ZDRNotificationCategory.image))
        #expect(ids.contains(ZDRNotificationCategory.approval))
        #expect(ids.contains(ZDRNotificationCategory.update))
        #expect(ids.contains(ZDRNotificationCategory.admin))
        #expect(!ids.contains(LocalHostedAgentNotifier.approvalCategory))
        #expect(!ids.contains(LocalHostedAgentNotifier.runCategory))
        #expect(categories.count == 5)
        #expect(categories.first { $0.identifier == ZDRNotificationCategory.admin }?.actions.isEmpty == true)

        let router = HostedAgentNotificationRouter()
        let center = NotificationCenter()

        final class RouteRecorder: @unchecked Sendable {
            private let lock = NSLock()
            private var _routes: [ZDRNotificationRoute] = []
            private var _openCount = 0
            private var _decisionCount = 0

            func recordRoute(_ route: ZDRNotificationRoute) { lock.withLock { _routes.append(route) } }
            func recordOpen() { lock.withLock { _openCount += 1 } }
            func recordDecision() { lock.withLock { _decisionCount += 1 } }
            var routes: [ZDRNotificationRoute] { lock.withLock { _routes } }
            var openCount: Int { lock.withLock { _openCount } }
            var decisionCount: Int { lock.withLock { _decisionCount } }
        }

        let recorder = RouteRecorder()
        let routeObs = center.addObserver(forName: HostedAgentNotificationRouter.routeNotification, object: nil, queue: nil) { note in
            if let route = note.userInfo?[HostedAgentNotificationRouter.routeKey] as? ZDRNotificationRoute {
                recorder.recordRoute(route)
            }
        }
        let openObs = center.addObserver(forName: HostedAgentNotificationAction.openAgentNotification, object: nil, queue: nil) { _ in
            recorder.recordOpen()
        }
        let decisionObs = center.addObserver(forName: HostedAgentNotificationAction.decisionNotification, object: nil, queue: nil) { _ in
            recorder.recordDecision()
        }
        defer {
            center.removeObserver(routeObs)
            center.removeObserver(openObs)
            center.removeObserver(decisionObs)
        }

        // Retired hosted Agent actions are inert at every lock state and never
        // post openAgentNotification or decisionNotification.
        for locked in [true, false] {
            router.isAppLockedProvider = { locked }
            for action in [
                HostedAgentNotificationAction.allow,
                HostedAgentNotificationAction.deny,
                HostedAgentNotificationAction.open
            ] {
                router.handleNotificationResponse(
                    actionIdentifier: action,
                    userInfo: [HostedAgentNotificationAction.approvalIDKey: "ap-retired"],
                    notificationCenter: center
                )
            }
            // A stale hosted route is ignored too.
            router.handleNotificationResponse(
                actionIdentifier: UNNotificationDefaultActionIdentifier,
                userInfo: [ZDRNotificationCategory.routeKey: "hosted_agent"],
                notificationCenter: center
            )
        }
        #expect(recorder.openCount == 0)
        #expect(recorder.decisionCount == 0)
        #expect(recorder.routes.isEmpty)

        // General notifications still deliver session, approval, app update and admin routes.
        for userInfo: [AnyHashable: Any] in [
            [
                ZDRNotificationCategory.routeKey: "session",
                ZDRNotificationCategory.sessionIDKey: "sess-42"
            ],
            [ZDRNotificationCategory.routeKey: "approval"],
            [ZDRNotificationCategory.routeKey: "app_update"],
            [ZDRNotificationCategory.routeKey: "admin"]
        ] {
            router.handleNotificationResponse(
                actionIdentifier: UNNotificationDefaultActionIdentifier,
                userInfo: userInfo,
                notificationCenter: center
            )
        }
        #expect(recorder.openCount == 0)
        #expect(recorder.decisionCount == 0)
        #expect(recorder.routes == [.session(id: "sess-42"), .approval, .appUpdate, .admin])

        // Direct route handler receives general routes, never the retired one.
        let handled = OSAllocatedUnfairLock<[ZDRNotificationRoute]>(initialState: [])
        router.routeHandler = { route in handled.withLock { $0.append(route) } }
        router.handleNotificationResponse(
            actionIdentifier: UNNotificationDefaultActionIdentifier,
            userInfo: [ZDRNotificationCategory.routeKey: "admin"],
            notificationCenter: center
        )
        router.handleNotificationResponse(
            actionIdentifier: UNNotificationDefaultActionIdentifier,
            userInfo: [ZDRNotificationCategory.routeKey: "hosted_agent"],
            notificationCenter: center
        )
        #expect(handled.withLock { $0 } == [.admin])
        router.routeHandler = nil
    }

    @Test @MainActor func build16RootAgentViewVoiceDictationUpdateBannerPlanFeedbackAndAttachments() async {
        #if canImport(UIKit)
        struct Build16IsolatedHost: View {
            @Bindable var coordinator: HarnessCoordinator
            let canvasState: RootCanvasUIState
            @FocusState private var focused: Bool

            var body: some View {
                VStack(spacing: 0) {
                    IsolatedConversationStreamView(
                        coordinator: coordinator,
                        canvasState: canvasState,
                        isComposerFocused: $focused,
                        initialIsNearBottom: true
                    )
                    IsolatedComposerBarView(
                        coordinator: coordinator,
                        canvasState: canvasState,
                        isComposerFocused: $focused,
                        onOpenDeviceLogin: {},
                        onOpenTargetSwitcher: {}
                    )
                }
            }
        }

        // 1. Upgraded voice dictation: listening + multi-line scrollable preview + fixed language + settings error
        let voiceCoord = makeCoordinator(scene: .canvasEmpty)
        voiceCoord.setVoiceLanguage(.fixed("it-IT"))
        voiceCoord.isDictating = true
        voiceCoord.isDictationPaused = false
        voiceCoord.dictationAudioLevel = 0.72
        voiceCoord.dictationElapsedSeconds = 68
        voiceCoord.composerDraft = Array(repeating: "Verify end-to-end encrypted relay failover.", count: 8).joined(separator: " ")
        voiceCoord.dictationError = ZDRVoiceDictationError.microphonePermissionDenied.localizedDescription
        voiceCoord.dictationErrorRequiresSettings = true

        let voiceUI = RootCanvasUIState(hasMessages: false, hasComposerDraft: true)
        renderInLiveWindow(
            Build16IsolatedHost(coordinator: voiceCoord, canvasState: voiceUI),
            size: CGSize(width: 393, height: 1100),
            colorScheme: .dark
        )
        renderInLiveWindow(
            Build16IsolatedHost(coordinator: voiceCoord, canvasState: voiceUI),
            size: CGSize(width: 393, height: 1100),
            colorScheme: .light,
            dynamicTypeSize: .accessibility2
        )

        // 2. Paused dictation + non-settings dictation error + automatic language
        voiceCoord.setVoiceLanguage(.automatic)
        voiceCoord.isDictating = false
        voiceCoord.isDictationPaused = true
        voiceCoord.dictationElapsedSeconds = 125
        voiceCoord.dictationError = ZDRVoiceDictationError.audioSessionFailed.localizedDescription
        voiceCoord.dictationErrorRequiresSettings = false
        renderInLiveWindow(
            Build16IsolatedHost(coordinator: voiceCoord, canvasState: voiceUI),
            size: CGSize(width: 393, height: 1100),
            colorScheme: .dark
        )

        // 3. Soft .updateRecommended banner (with graceEndsAt deadline AND without graceEndsAt)
        let updateManifest = ZDRAppReleaseManifest(
            latestVersion: "1.4.2",
            latestBuild: 48,
            releaseNotes: "Stability and voice improvements."
        )
        let bannerCoord = makeCoordinator(scene: .canvasEmpty)
        bannerCoord.appUpdateStatus = .updateRecommended(
            manifest: updateManifest,
            graceEndsAt: Date().addingTimeInterval(3600 * 24),
            updateURL: ZDRAppReleasePolicy.defaultUpdateURL
        )
        bannerCoord.isUpdateBannerDismissed = false
        let bannerUI = RootCanvasUIState(hasMessages: false, hasComposerDraft: false)
        renderInLiveWindow(
            Build16IsolatedHost(coordinator: bannerCoord, canvasState: bannerUI),
            size: CGSize(width: 393, height: 1100),
            colorScheme: .dark
        )
        renderInLiveWindow(
            Build16IsolatedHost(coordinator: bannerCoord, canvasState: bannerUI),
            size: CGSize(width: 393, height: 1100),
            colorScheme: .light,
            dynamicTypeSize: .accessibility2
        )

        bannerCoord.appUpdateStatus = .updateRecommended(
            manifest: updateManifest,
            graceEndsAt: nil,
            updateURL: ZDRAppReleasePolicy.defaultUpdateURL
        )
        renderInLiveWindow(
            Build16IsolatedHost(coordinator: bannerCoord, canvasState: bannerUI),
            size: CGSize(width: 393, height: 1100),
            colorScheme: .light
        )

        // 4. Plan "Request changes" feedback banner + composer draft + resetTransientOverlays clears flag
        let planCoord = makeCoordinator(scene: .canvasAgentPlan)
        planCoord.composerDraft = "Split step 2 into separate read and write checks."
        let planUI = RootCanvasUIState(hasMessages: true, hasComposerDraft: true)
        planUI.isDraftingPlanFeedback = true
        renderInLiveWindow(
            Build16IsolatedHost(coordinator: planCoord, canvasState: planUI),
            size: CGSize(width: 393, height: 1200),
            colorScheme: .dark
        )
        planCoord.composerDraft = ""
        renderInLiveWindow(
            Build16IsolatedHost(coordinator: planCoord, canvasState: planUI),
            size: CGSize(width: 393, height: 1200),
            colorScheme: .light,
            dynamicTypeSize: .accessibility2
        )
        planUI.resetTransientOverlays()
        #expect(planUI.isDraftingPlanFeedback == false)

        // 5. File-only send (empty draft + pending attachment) + undecodable pending photo fallback + append mic button
        let attachCoord = makeCoordinator(scene: .canvasEmpty)
        attachCoord.composerDraft = ""
        attachCoord.addAttachment(name: "architecture.md", textContent: "# Architecture")
        attachCoord.addPhoto(filename: "corrupt-upload.jpg", jpegData: Data([0x01, 0x02, 0x03, 0x04]))
        attachCoord.addPhoto(filename: "valid-upload.jpg", jpegData: makeSampleJPEGData())
        let attachUI = RootCanvasUIState(hasMessages: false, hasComposerDraft: false)
        renderInLiveWindow(
            Build16IsolatedHost(coordinator: attachCoord, canvasState: attachUI),
            size: CGSize(width: 393, height: 1100),
            colorScheme: .dark
        )

        // 6. Offline paired harness + non-empty draft -> disabled Send button (not mic) + photo save Settings actionURL banner
        let offlineCoord = makeCoordinator(scene: .canvasAgentPlan)
        offlineCoord.connectionState = .disconnected
        offlineCoord.composerDraft = "Run git status once reconnected"
        let deniedPhotoBanner = RootAgentView.bannerError(forPhotoSaveResult: .permissionDenied)
        #expect(deniedPhotoBanner?.actionURL != nil)
        offlineCoord.bannerError = deniedPhotoBanner
        let offlineUI = RootCanvasUIState(hasMessages: true, hasComposerDraft: true)
        renderInLiveWindow(
            Build16IsolatedHost(coordinator: offlineCoord, canvasState: offlineUI),
            size: CGSize(width: 393, height: 1100),
            colorScheme: .light
        )

        // 7. ConversationRowActionHandler saveGeneratedImage Bool return + copyGeneratedImage + empty photo import
        await RootAgentView.importPickedPhotoItems([], into: attachCoord)
        var selectionHaptics = 0
        let savedHandler = ConversationRowActionHandler(
            coordinator: attachCoord,
            canvasState: attachUI,
            onSelectionHaptic: { selectionHaptics += 1 },
            photoSaver: { _ in .saved }
        )
        let png = makeSamplePNGData()
        let didSave = await savedHandler.saveGeneratedImage(png)
        #expect(didSave == true)
        savedHandler.copyGeneratedImage(png)
        #expect(selectionHaptics == 1)

        let deniedHandler = ConversationRowActionHandler(
            coordinator: attachCoord,
            canvasState: attachUI,
            photoSaver: { _ in .permissionDenied }
        )
        let deniedSave = await deniedHandler.saveGeneratedImage(png)
        #expect(deniedSave == false)
        #expect(attachCoord.bannerError?.actionURL != nil)

        // 8. Minimized approval floating overlay: non-expired vs expired
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        let approvalOverlayCoord = makeCoordinator(scene: .canvasAgentPlan)
        approvalOverlayCoord.isApprovalMinimized = true
        approvalOverlayCoord.pendingApproval = ApprovalChallenge(
            challengeID: "ap-min-live",
            sessionID: "s-1",
            toolCallID: "tc-1",
            toolName: "shell",
            consequenceHeadline: "Run tests",
            commandPreview: "swift test",
            cwd: "/workspace",
            riskTier: .low,
            sandboxKind: .seatbeltOrLandlock,
            argsBlake3: "abcd",
            issuedAtMs: nowMs,
            expiresAtMs: nowMs + 60_000,
            minHoldMs: 0,
            macHex: "1234"
        )
        renderInLiveWindow(
            Build16IsolatedHost(coordinator: approvalOverlayCoord, canvasState: RootCanvasUIState(hasMessages: true)),
            size: CGSize(width: 393, height: 1100),
            colorScheme: .dark
        )
        approvalOverlayCoord.pendingApproval = ApprovalChallenge(
            challengeID: "ap-min-exp",
            sessionID: "s-1",
            toolCallID: "tc-2",
            toolName: "shell",
            consequenceHeadline: "Expired",
            commandPreview: "ls",
            cwd: "/workspace",
            riskTier: .low,
            sandboxKind: .seatbeltOrLandlock,
            argsBlake3: "abcd",
            issuedAtMs: nowMs - 120_000,
            expiresAtMs: nowMs - 5_000,
            minHoldMs: 0,
            macHex: "1234"
        )
        renderInLiveWindow(
            Build16IsolatedHost(coordinator: approvalOverlayCoord, canvasState: RootCanvasUIState(hasMessages: true)),
            size: CGSize(width: 393, height: 1100),
            colorScheme: .light
        )
        #endif
    }

    @Test @MainActor func build16ImageLightboxJPEGPNGGeneratingNilImageAndDragClamp() async {
        let jpeg = makeSampleJPEGData()
        let png = makeSamplePNGData()

        let jpegPayload = LightboxImagePayload(
            id: "img-jpeg",
            prompt: "Morning light on basalt",
            styleLabel: "Photo",
            imageData: jpeg,
            messageID: "m-1",
            imageItemID: "i-1"
        )
        let pngPayload = LightboxImagePayload(
            id: "img-png",
            prompt: "Minimal ink sketch",
            styleLabel: "Sketch",
            imageData: png,
            messageID: "m-2",
            imageItemID: "i-2"
        )
        let corruptPayload = LightboxImagePayload(
            id: "img-corrupt",
            prompt: "Corrupt",
            styleLabel: "Picture",
            imageData: Data([0xDE, 0xAD, 0xBE, 0xEF]),
            messageID: nil,
            imageItemID: nil
        )

        #expect(jpegPayload.isJPEG == true)
        #expect(pngPayload.isJPEG == false)
        #expect(ZDRTransferableImage(pngData: jpeg, caption: "J", format: jpegPayload.isJPEG ? .jpeg : .png).contentType == .jpeg)
        #expect(ZDRTransferableImage(pngData: png, caption: "P", format: pngPayload.isJPEG ? .jpeg : .png).contentType == .png)

        // Live drag clamping while zoomed with containerSize vs nil containerSize vs unzoomed
        let vm = LightboxViewModel(photoSaver: { _ in .permissionDenied })
        let box = CGSize(width: 393, height: 852)
        vm.handleMagnifyEnded(2.5, containerSize: box)
        vm.handleDragChanged(CGSize(width: 2000, height: -2000), containerSize: box)
        let maxW = (box.width * (vm.transform.effectiveScale - 1)) / 2
        let maxH = (box.height * (vm.transform.effectiveScale - 1)) / 2
        #expect(abs(vm.transform.liveDragOffset.width) <= maxW + 0.5)
        #expect(abs(vm.transform.liveDragOffset.height) <= maxH + 0.5)

        vm.handleDragChanged(CGSize(width: 40, height: 25), containerSize: nil)
        #expect(vm.transform.liveDragOffset == CGSize(width: 40, height: 25))

        vm.handleMagnifyEnded(0.4, containerSize: box)
        vm.handleDragChanged(CGSize(width: 10, height: -50), containerSize: box)
        #expect(vm.transform.liveDragOffset == .zero)
        vm.handleDragChanged(CGSize(width: 10, height: 60), containerSize: box)
        #expect(vm.transform.liveDragOffset == CGSize(width: 0, height: 60))

        // Permission denied sets saveErrorRequiresSettings; dismissError resets it
        await vm.saveToPhotos(imageData: png)
        #expect(vm.saveErrorRequiresSettings == true)
        vm.dismissError()
        #expect(vm.saveErrorRequiresSettings == false)
        #expect(vm.saveState == .idle)

        // Failed save leaves saveErrorRequiresSettings == false
        let failVM = LightboxViewModel(photoSaver: { _ in .failed })
        await failVM.saveToPhotos(imageData: png)
        #expect(failVM.saveErrorRequiresSettings == false)

        // Initial permission-denied error infers saveErrorRequiresSettings
        let initDeniedVM = LightboxViewModel(
            initialSaveState: .error("Allow photo library access in Settings to save pictures.")
        )
        #expect(initDeniedVM.saveErrorRequiresSettings == true)

        #if canImport(UIKit)
        // Render JPEG payload with isGenerating == true + Settings error notice
        renderInLiveWindow(
            ImageLightboxView(
                payload: jpegPayload,
                isGenerating: true,
                onRegenerate: {},
                initialSaveState: .error("Allow photo library access in Settings to save pictures.")
            ),
            colorScheme: .dark
        )
        // Render PNG payload with non-settings error notice
        renderInLiveWindow(
            ImageLightboxView(
                payload: pngPayload,
                isGenerating: false,
                onRegenerate: {},
                initialSaveState: .error("Could not save picture to Photos.")
            ),
            colorScheme: .light
        )
        // Render undecodable payload (uiImage == nil -> disabled Save & Copy + fallback UI)
        renderInLiveWindow(
            ImageLightboxView(payload: corruptPayload, isGenerating: false),
            colorScheme: .dark
        )
        #endif
    }

    @Test @MainActor func build16HostedAgentDictationReasoningRetryAndDeniedNotifications() async {
        // 1. HostedAgentVoiceDictationController direct lifecycle tests
        let store = HostedAgentStore(transport: CoverageMockHostedAgentTransport())
        store.applyQAPreviewState(
            agent: HostedAgent(id: "ag-voice", name: "Atlas", state: .ready, kind: "agent", conversationID: "c-1", health: .healthy),
            conversationID: "c-1",
            connection: .ready
        )
        store.draft = "Prefix"

        let engine = CoverageMockVoiceDictationEngine()
        let controller = HostedAgentVoiceDictationController(
            engine: engine,
            candidatesProvider: { _ in [Locale(identifier: "en-US"), Locale(identifier: "it-IT")] }
        )
        #expect(!controller.isDictating)

        // Toggle -> start -> stream started, audioLevel, partial, final, stopped
        controller.toggle(into: store)
        #expect(controller.isDictating)
        for _ in 0..<60 {
            if await engine.startCallCount >= 1 { break }
            try? await Task.sleep(for: .milliseconds(15))
        }
        await engine.emit(.started)
        await engine.emit(.audioLevel(0.65))
        await engine.emit(.partialTranscript("check build"))
        await engine.emit(.finalTranscript("check build 16."))
        await engine.emit(.stopped)
        await engine.finish()
        for _ in 0..<80 {
            if !controller.isDictating && store.draft.contains("check build 16.") { break }
            try? await Task.sleep(for: .milliseconds(15))
        }
        #expect(!controller.isDictating)
        #expect(controller.audioLevel == 0)
        #expect(store.draft.contains("check build 16."))

        // Toggle start then toggle stop mid-stream
        store.draft = ""
        let startsBeforeSecond = await engine.startCallCount
        controller.toggle(into: store)
        for _ in 0..<60 {
            if await engine.startCallCount > startsBeforeSecond { break }
            try? await Task.sleep(for: .milliseconds(15))
        }
        await engine.emit(.partialTranscript("mid stream note"))
        for _ in 0..<60 {
            if store.draft.contains("mid stream note") { break }
            try? await Task.sleep(for: .milliseconds(15))
        }
        controller.toggle(into: store)
        for _ in 0..<80 {
            let stopCount = await engine.stopCallCount
            if !controller.isDictating && stopCount >= 1 { break }
            try? await Task.sleep(for: .milliseconds(15))
        }
        #expect(!controller.isDictating)
        #expect(await engine.stopCallCount >= 1)
        #expect(store.draft.contains("mid stream note"))

        // Cancel while dictating
        let startsBeforeCancel = await engine.startCallCount
        controller.start(into: store)
        for _ in 0..<60 {
            if await engine.startCallCount > startsBeforeCancel { break }
            try? await Task.sleep(for: .milliseconds(15))
        }
        controller.cancel()
        for _ in 0..<80 {
            let cancelCount = await engine.cancelCallCount
            if !controller.isDictating && cancelCount >= 1 { break }
            try? await Task.sleep(for: .milliseconds(15))
        }
        #expect(!controller.isDictating)
        #expect(await engine.cancelCallCount >= 1)
        // Idempotent cancel when idle
        controller.cancel()

        // Permission-denied error -> errorRequiresSettings == true
        await engine.setErrorToThrow(ZDRVoiceDictationError.microphonePermissionDenied)
        controller.start(into: store)
        for _ in 0..<80 {
            if controller.errorMessage != nil && controller.errorRequiresSettings { break }
            try? await Task.sleep(for: .milliseconds(15))
        }
        #expect(controller.errorMessage != nil)
        #expect(controller.errorRequiresSettings == true)

        // General error -> errorRequiresSettings == false
        await engine.setErrorToThrow(ZDRVoiceDictationError.audioSessionFailed)
        controller.start(into: store)
        for _ in 0..<80 {
            if !controller.isDictating && controller.errorMessage != nil && !controller.errorRequiresSettings { break }
            try? await Task.sleep(for: .milliseconds(15))
        }
        #expect(controller.errorMessage != nil)
        #expect(controller.errorRequiresSettings == false)

        // Cancelled error -> clears errorMessage
        await engine.setErrorToThrow(ZDRVoiceDictationError.cancelled)
        controller.start(into: store)
        for _ in 0..<80 {
            if !controller.isDictating && controller.errorMessage == nil { break }
            try? await Task.sleep(for: .milliseconds(15))
        }
        #expect(controller.errorMessage == nil)
        #expect(controller.errorRequiresSettings == false)

        #if canImport(UIKit)
        // 2. Signed-out HostedAgentView with onRequestSignIn ("Sign in" primary CTA) + without
        let signedOutStore = HostedAgentStore(transport: CoverageMockHostedAgentTransport())
        signedOutStore.applyQAPreviewState(agent: nil, connection: .signedOut)
        renderInLiveWindow(
            HostedAgentSheetView(store: signedOutStore, onRequestSignIn: {}),
            colorScheme: .dark
        )
        renderInLiveWindow(
            HostedAgentSheetView(store: signedOutStore, onRequestSignIn: {}),
            colorScheme: .light,
            dynamicTypeSize: .accessibility2
        )

        // 3. HostedAgentCreateView rendered via nil-agent transport (idle + working)
        let nilAgentTransport = CoverageNilAgentTransport()
        let createStore = HostedAgentStore(transport: nilAgentTransport)
        createStore.applyQAPreviewState(agent: nil, connection: .ready)
        renderInLiveWindow(
            HostedAgentSheetView(store: createStore),
            size: CGSize(width: 393, height: 1200),
            colorScheme: .dark,
            runLoopSeconds: 0.12
        )
        await nilAgentTransport.setBlockCreateAgent(true)
        let createWorkingTask = Task { await createStore.createAgent(name: "Orbit", purpose: "Checks") }
        await Task.yield()
        try? await Task.sleep(for: .milliseconds(25))
        renderInLiveWindow(
            HostedAgentSheetView(store: createStore),
            size: CGSize(width: 393, height: 1200),
            colorScheme: .light,
            runLoopSeconds: 0.12
        )
        await nilAgentTransport.resumeCreateAgent()
        await createWorkingTask.value

        // 4. Streaming with liveReasoning disclosure (empty liveDraft + non-empty liveDraft)
        let reasoningTransport = CoverageMockHostedAgentTransport()
        let reasoningStore = HostedAgentStore(transport: reasoningTransport, notifier: RecordingHostedAgentNotifier())
        reasoningStore.applyQAPreviewState(
            agent: HostedAgent(id: "ag-reason", name: "Atlas", state: .ready, kind: "agent", conversationID: "conv-r", health: .healthy),
            conversationID: "conv-r",
            messages: [
                HostedAgentMessage(id: "u-turn", sequence: 1, turnID: "t-1", role: .user, text: "Check latest deployment"),
                HostedAgentMessage(id: "a-fail-turn", sequence: 2, turnID: "t-1", role: .assistant, text: "Timed out while polling.", state: .failed),
                HostedAgentMessage(id: "u-prev", sequence: 3, role: .user, text: "Summarize recent changes"),
                HostedAgentMessage(id: "a-fail-prev", sequence: 4, role: .assistant, text: "", state: .failed)
            ],
            connection: .ready
        )

        await reasoningTransport.prepareManualTurnStream()
        reasoningStore.draft = "Inspect metrics"
        let reasoningTask = Task { await reasoningStore.send() }
        await Task.yield()
        try? await Task.sleep(for: .milliseconds(25))
        await reasoningTransport.emitTurnEvent(.reasoning("Checking deployment logs and latency percentiles."))
        try? await Task.sleep(for: .milliseconds(25))
        renderInLiveWindow(
            HostedAgentView(
                store: reasoningStore,
                initialSystemNotificationAuth: .denied
            ),
            size: CGSize(width: 393, height: 2200),
            colorScheme: .dark
        )
        await reasoningTransport.emitTurnEvent(.text("All metrics are nominal."))
        try? await Task.sleep(for: .milliseconds(25))
        renderInLiveWindow(
            HostedAgentView(
                store: reasoningStore,
                initialSystemNotificationAuth: .denied
            ),
            size: CGSize(width: 393, height: 2200),
            colorScheme: .light,
            dynamicTypeSize: .accessibility2
        )
        await reasoningTransport.finishTurnStream()
        await reasoningTask.value

        // 5. Composer bar with active dictation waveform, settings error notice, and non-settings error notice
        let dictatingCtrl = HostedAgentVoiceDictationController(engine: engine)
        dictatingCtrl.isDictating = true
        dictatingCtrl.audioLevel = 0.55
        dictatingCtrl.errorMessage = ZDRVoiceDictationError.speechPermissionDenied.localizedDescription
        dictatingCtrl.errorRequiresSettings = true
        renderInLiveWindow(
            HostedAgentView(
                store: reasoningStore,
                initialSystemNotificationAuth: .denied,
                initialDictation: dictatingCtrl
            ),
            size: CGSize(width: 393, height: 1000),
            colorScheme: .dark
        )

        let errCtrl = HostedAgentVoiceDictationController(engine: engine)
        errCtrl.isDictating = false
        errCtrl.errorMessage = ZDRVoiceDictationError.audioSessionFailed.localizedDescription
        errCtrl.errorRequiresSettings = false
        renderInLiveWindow(
            HostedAgentView(
                store: reasoningStore,
                initialDictation: errCtrl
            ),
            size: CGSize(width: 393, height: 1000),
            colorScheme: .light
        )
        #endif
    }

    @Test @MainActor func build16AccountHubSignedOutRefreshErrorAuthorizingAndSandboxes() async throws {
        #if canImport(UIKit)
        // 1. Signed-out hides Usage and Beta sections
        let signedOut = makeCoordinator()
        signedOut.completeOnboarding()
        signedOut.cloudAuthState = .signedOut
        renderInLiveWindow(
            AccountHubSheetView(coordinator: signedOut, onOpenTargets: {}),
            size: CGSize(width: 393, height: 1400),
            colorScheme: .dark
        )
        renderInLiveWindow(
            AccountHubSheetView(coordinator: signedOut, onOpenTargets: {}),
            size: CGSize(width: 393, height: 1400),
            colorScheme: .light
        )

        // 2. Refresh error row via failing mock cloud transport (.task calls performRefresh)
        let failProtoID = "b16-accounthub-fail-\(UUID().uuidString)"
        ZDRAppMockURLProtocol.register(id: failProtoID) { req in
            let url = req.url ?? URL(string: "https://api.zdr.sh/v1/account")!
            let resp = HTTPURLResponse(
                url: url,
                statusCode: 404,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "application/json"]
            )!
            return (resp, Data("{\"error\":\"not_found\"}".utf8))
        }
        defer { ZDRAppMockURLProtocol.unregister(id: failProtoID) }

        let failSession = ZDRAppMockURLProtocol.makeSession(handlerID: failProtoID)
        let failTransport = try ZDRCloudTransport(apiKey: "zdr_test_b16_fail_0123456789", session: failSession)
        let suite = "zdr.test.b16.hubfail.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite) ?? .standard
        defer { defaults.removePersistentDomain(forName: suite) }

        let failingCoord = HarnessCoordinator(
            keychain: InMemoryKeychainStorage(),
            userDefaults: defaults,
            cloudTransport: failTransport,
            allowLoopbackForTesting: true
        )
        failingCoord.completeOnboarding()
        failingCoord.cloudAuthState = .signedIn(email: "dev@zdr.sh", accountName: "Dev", balanceEur: 12.00)
        renderInLiveWindow(
            NavigationStack { AccountHubView(coordinator: failingCoord, onOpenTargets: {}) },
            size: CGSize(width: 393, height: 1600),
            colorScheme: .dark,
            runLoopSeconds: 0.25
        )

        // 3. Authorizing state renders Resume sign-in + Copy code + Cancel sign-in (Dark + Light + AX2)
        let authCoord = makeCoordinator()
        authCoord.completeOnboarding()
        authCoord.cloudAuthState = .authorizing(
            userCode: "B16-CODE",
            verificationURL: URL(string: "https://zdr.sh/device")!,
            expiresAt: Date().addingTimeInterval(300)
        )
        renderInLiveWindow(
            AccountHubSheetView(coordinator: authCoord),
            size: CGSize(width: 393, height: 1500),
            colorScheme: .dark
        )
        renderInLiveWindow(
            AccountHubSheetView(coordinator: authCoord),
            size: CGSize(width: 393, height: 1600),
            colorScheme: .light,
            dynamicTypeSize: .accessibility2
        )

        // 4. Signed-in with Cloud sandboxes tap callback
        var openedTargets = false
        let qaHub = makeCoordinator(scene: .accountHub)
        renderInLiveWindow(
            AccountHubSheetView(coordinator: qaHub, onOpenTargets: { openedTargets = true }),
            size: CGSize(width: 393, height: 1800),
            colorScheme: .dark
        )
        #expect(!openedTargets)
        #endif
    }

    @Test @MainActor func build16SettingsVoiceNotificationsUpdatesGuardsAndModelPicker() async {
        // 1. Destructive history downgrade helper across all 9 combinations
        #expect(SettingsSheetView.isDestructiveHistoryDowngrade(from: .encryptedOnDevice, to: .encryptedOnDevice) == false)
        #expect(SettingsSheetView.isDestructiveHistoryDowngrade(from: .encryptedOnDevice, to: .autoBurn24Hours) == true)
        #expect(SettingsSheetView.isDestructiveHistoryDowngrade(from: .encryptedOnDevice, to: .ephemeralRAMOnly) == true)
        #expect(SettingsSheetView.isDestructiveHistoryDowngrade(from: .autoBurn24Hours, to: .encryptedOnDevice) == false)
        #expect(SettingsSheetView.isDestructiveHistoryDowngrade(from: .autoBurn24Hours, to: .autoBurn24Hours) == false)
        #expect(SettingsSheetView.isDestructiveHistoryDowngrade(from: .autoBurn24Hours, to: .ephemeralRAMOnly) == true)
        #expect(SettingsSheetView.isDestructiveHistoryDowngrade(from: .ephemeralRAMOnly, to: .encryptedOnDevice) == false)
        #expect(SettingsSheetView.isDestructiveHistoryDowngrade(from: .ephemeralRAMOnly, to: .autoBurn24Hours) == false)
        #expect(SettingsSheetView.isDestructiveHistoryDowngrade(from: .ephemeralRAMOnly, to: .ephemeralRAMOnly) == false)

        // 2. Passcode-unavailable Face ID guard + passcode-available enable + biometric disable gate
        let guardCoord = makeCoordinator(scene: .settings)
        guardCoord.lockWithFaceID = false
        let noPasscodeView = SettingsSheetView(
            coordinator: guardCoord,
            biometricGate: CoverageMockBiometricGate(result: .success(true)),
            canEvaluateDeviceAuthentication: { false }
        )
        let blockedBinding = noPasscodeView.biometricToggleBinding(
            get: { guardCoord.lockWithFaceID },
            set: { guardCoord.lockWithFaceID = $0 },
            disableReason: "Confirm disabling Face ID app lock.",
            requireDevicePasscodeOnEnable: true
        )
        blockedBinding.wrappedValue = true
        #expect(guardCoord.lockWithFaceID == false)

        let passcodeView = SettingsSheetView(
            coordinator: guardCoord,
            biometricGate: CoverageMockBiometricGate(result: .success(true)),
            canEvaluateDeviceAuthentication: { true }
        )
        let allowedBinding = passcodeView.biometricToggleBinding(
            get: { guardCoord.lockWithFaceID },
            set: { guardCoord.lockWithFaceID = $0 },
            disableReason: "Confirm disabling Face ID app lock.",
            requireDevicePasscodeOnEnable: true
        )
        allowedBinding.wrappedValue = true
        #expect(guardCoord.lockWithFaceID == true)

        // Disable through biometric gate (success true, success false, failure)
        var disabledApplied = false
        await passcodeView.confirmDisableBiometricSetting(reason: "Disable") {
            disabledApplied = true
        }
        #expect(disabledApplied == true)

        let declineView = SettingsSheetView(
            coordinator: guardCoord,
            biometricGate: CoverageMockBiometricGate(result: .success(false))
        )
        var declineDisabled = false
        await declineView.confirmDisableBiometricSetting(reason: "Disable") {
            declineDisabled = true
        }
        #expect(declineDisabled == false)

        let errorView = SettingsSheetView(
            coordinator: guardCoord,
            biometricGate: CoverageMockBiometricGate(result: .failure(CoverageBuild16Error.biometricFailed))
        )
        var errorDisabled = false
        await errorView.confirmDisableBiometricSetting(reason: "Disable") {
            errorDisabled = true
        }
        #expect(errorDisabled == false)

        #if canImport(UIKit)
        // 3. Tall live-window rendering of ALL Settings sections (Voice & Dictation, Notifications, Updates, About)
        // State A: Notifications enabled + authorized, Voice automatic, Updates "Up to date"
        let fullCoord = makeCoordinator(scene: .settings)
        fullCoord.setVoiceLanguage(.automatic)
        fullCoord.notificationPreferences = ZDRNotificationPreferences(
            isEnabled: true,
            notifyOnReplyCompletion: true,
            notifyOnApprovals: true,
            notifyOnAppUpdates: true,
            showBriefPreviews: false
        )
        fullCoord.notificationAuthorizationState = .authorized
        fullCoord.appUpdateStatus = .upToDate
        renderInLiveWindow(
            SettingsSheetView(coordinator: fullCoord, initialDidCheckUpdatesUpToDate: true),
            size: CGSize(width: 393, height: 3600),
            colorScheme: .dark
        )
        renderInLiveWindow(
            SettingsSheetView(coordinator: fullCoord, initialDidCheckUpdatesUpToDate: true),
            size: CGSize(width: 393, height: 3600),
            colorScheme: .light
        )
        renderInLiveWindow(
            SettingsSheetView(coordinator: fullCoord, initialDidCheckUpdatesUpToDate: true),
            size: CGSize(width: 393, height: 4200),
            colorScheme: .dark,
            dynamicTypeSize: .accessibility2
        )

        // State B: Notifications disabled + system denied ("Open Settings"), Voice fixed known language, Update recommended
        fullCoord.setVoiceLanguage(.fixed("it-IT"))
        fullCoord.notificationPreferences.isEnabled = false
        fullCoord.notificationAuthorizationState = .denied
        fullCoord.appUpdateStatus = .updateRecommended(
            manifest: ZDRAppReleaseManifest(latestVersion: "1.4.5", latestBuild: 50),
            graceEndsAt: Date().addingTimeInterval(3600 * 12),
            updateURL: ZDRAppReleasePolicy.defaultUpdateURL
        )
        fullCoord.lastUpdateCheckError = "Could not verify latest release."
        renderInLiveWindow(
            SettingsSheetView(coordinator: fullCoord),
            size: CGSize(width: 393, height: 3600),
            colorScheme: .dark
        )
        renderInLiveWindow(
            SettingsSheetView(coordinator: fullCoord),
            size: CGSize(width: 393, height: 3600),
            colorScheme: .light,
            dynamicTypeSize: .accessibility2
        )

        // State C: Voice fixed unknown locale fallback + isCheckingForUpdates == true
        fullCoord.setVoiceLanguage(.fixed("eo-001"))
        fullCoord.appUpdateStatus = .upToDate
        fullCoord.isCheckingForUpdates = true
        fullCoord.lastUpdateCheckError = nil
        renderInLiveWindow(
            SettingsSheetView(coordinator: fullCoord),
            size: CGSize(width: 393, height: 3600),
            colorScheme: .light
        )

        // 4. CloudModelPickerView inline Reasoning menu (Dark, Light, AX2)
        renderInLiveWindow(
            NavigationStack { CloudModelPickerView(coordinator: fullCoord) },
            size: CGSize(width: 393, height: 2200),
            colorScheme: .dark
        )
        renderInLiveWindow(
            NavigationStack { CloudModelPickerView(coordinator: fullCoord) },
            size: CGSize(width: 393, height: 2600),
            colorScheme: .light,
            dynamicTypeSize: .accessibility2
        )
        #endif
    }

    @Test @MainActor func build16SandboxesPairingApprovalsChangesSidebarDeviceLoginAndOnboarding() async throws {
        // 1. CloudSandboxDetailViewModel resize deferral, copy auto-reset, and lifecycle/delete error surfacing
        let sandboxCoord = makeCoordinator(scene: .cloudSandboxDetail)
        let boxID = try #require(sandboxCoord.cloudSandboxes.first?.id)
        let detailVM = CloudSandboxDetailViewModel(coordinator: sandboxCoord, boxID: boxID)

        detailVM.showResizeSheet = true
        detailVM.queueResizeFromSheet(.l)
        #expect(detailVM.showResizeSheet == false)
        #expect(detailVM.deferredResizeTarget == .l)
        #expect(detailVM.pendingResizeTarget == nil)

        detailVM.handleResizeSheetDismissed()
        #expect(detailVM.deferredResizeTarget == nil)
        #expect(detailVM.pendingResizeTarget == .l)
        // Idempotent when nil
        detailVM.handleResizeSheetDismissed()
        #expect(detailVM.pendingResizeTarget == .l)

        detailVM.copyHostname("dev-sandbox-eu.zdr.sh", resetDelay: .milliseconds(20))
        #expect(detailVM.copiedHostname == true)
        for _ in 0..<40 where detailVM.copiedHostname {
            try? await Task.sleep(for: .milliseconds(20))
        }
        #expect(detailVM.copiedHostname == false)
        detailVM.copyHostname("dev-sandbox-eu.zdr.sh", resetDelay: .seconds(5))
        detailVM.cancelCopyReset()

        // Lifecycle error surfacing from coordinator bannerError using a failing mock transport
        let failBoxProtoID = "b16-box-fail-\(UUID().uuidString)"
        ZDRAppMockURLProtocol.register(id: failBoxProtoID) { req in
            let url = req.url ?? URL(string: "https://api.zdr.sh/v1/boxes/box-fail")!
            let resp = HTTPURLResponse(
                url: url,
                statusCode: 500,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "application/json"]
            )!
            return (resp, Data("{\"error\":\"sandbox busy\"}".utf8))
        }
        defer { ZDRAppMockURLProtocol.unregister(id: failBoxProtoID) }

        let failBoxTransport = try ZDRCloudTransport(
            apiKey: "zdr_test_b16_box_0123456789",
            session: ZDRAppMockURLProtocol.makeSession(handlerID: failBoxProtoID)
        )
        let boxSuite = "zdr.test.b16.boxfail.\(UUID().uuidString)"
        let boxDefaults = UserDefaults(suiteName: boxSuite) ?? .standard
        defer { boxDefaults.removePersistentDomain(forName: boxSuite) }
        let failBoxCoord = HarnessCoordinator(
            keychain: InMemoryKeychainStorage(),
            userDefaults: boxDefaults,
            cloudTransport: failBoxTransport,
            allowLoopbackForTesting: true
        )
        let sampleBox = CloudSandboxSummary(
            id: "box-fail",
            name: "box-fail",
            state: "running",
            hostname: "box-fail.zdr.sh",
            size: "s",
            image: "ubuntu",
            region: "eu-central"
        )
        failBoxCoord.cloudSandboxes = [sampleBox]
        let failDetailVM = CloudSandboxDetailViewModel(coordinator: failBoxCoord, boxID: sampleBox.id)
        await failDetailVM.triggerLifecycle(action: .stop)
        #expect(failDetailVM.operationError != nil)
        let deleted = await failDetailVM.performDelete()
        #expect(deleted == false)
        #expect(failDetailVM.operationError != nil)

        // 2. SandboxShellViewModel copy auto-reset
        let shellVM = SandboxShellViewModel(coordinator: sandboxCoord, boxID: boxID, initialOutput: "ok\n")
        shellVM.copyOutput(resetDelay: .milliseconds(20))
        #expect(shellVM.copiedOutput == true)
        for _ in 0..<40 where shellVM.copiedOutput {
            try? await Task.sleep(for: .milliseconds(20))
        }
        #expect(shellVM.copiedOutput == false)
        shellVM.cancel()

        // 3. SandboxFileEditorViewModel hasUnsavedChanges + discardChanges + live view rendering
        let editorVM = SandboxFileEditorViewModel(
            coordinator: sandboxCoord,
            boxID: boxID,
            filePath: "/workspace/main.swift",
            initialReadResult: CloudSandboxFileReadResult(
                content: "let v = 1",
                totalBytes: 9,
                isTruncated: false,
                isBinary: false
            )
        )
        #expect(editorVM.hasUnsavedChanges == false)
        #expect(editorVM.canSave == false)
        editorVM.content = "let v = 2"
        #expect(editorVM.hasUnsavedChanges == true)
        #expect(editorVM.canSave == true)
        editorVM.showDiscardConfirmation = true
        editorVM.discardChanges()
        #expect(editorVM.content == "let v = 1")
        #expect(editorVM.hasUnsavedChanges == false)
        #expect(editorVM.showDiscardConfirmation == false)

        // 4. SandboxNetworkViewModel commitPendingEntries
        let netVM = SandboxNetworkViewModel(
            coordinator: sandboxCoord,
            boxID: boxID,
            initialPolicy: CloudSandboxEgressPolicy(mode: .blockAll, allow: ["github.com"], deny: [])
        )
        netVM.newAllowEntry = "  pypi.org  "
        netVM.newDenyEntry = "  bad.example  "
        netVM.commitPendingEntries()
        #expect(netVM.allowEntries.contains("pypi.org"))
        #expect(netVM.denyEntries.contains("bad.example"))
        #expect(netVM.newAllowEntry.isEmpty)
        #expect(netVM.newDenyEntry.isEmpty)
        // Deduplicates existing entries cleanly
        netVM.newAllowEntry = "pypi.org"
        netVM.commitPendingEntries()
        #expect(netVM.allowEntries.filter { $0 == "pypi.org" }.count == 1)

        // 5. SandboxPortsViewModel copyURL auto-reset + SandboxPortsSubView (Public URL + Open + AX2 + Private only)
        let publicPort = CloudSandboxPort(port: 8080, url: "https://preview.zdr.sh", access: .public)
        let privatePort = CloudSandboxPort(port: 6080, url: "https://vnc.zdr.sh", access: .private)
        let portsVM = SandboxPortsViewModel(coordinator: sandboxCoord, boxID: boxID, initialPorts: [publicPort, privatePort])
        portsVM.copyURL(for: publicPort, resetDelay: .milliseconds(20))
        #expect(portsVM.copiedPort == 8080)
        for _ in 0..<40 where portsVM.copiedPort != nil {
            try? await Task.sleep(for: .milliseconds(20))
        }
        #expect(portsVM.copiedPort == nil)
        portsVM.cancelCopyReset()

        #if canImport(UIKit)
        renderInLiveWindow(
            NavigationStack { SandboxPortsSubView(model: portsVM) },
            size: CGSize(width: 393, height: 1200),
            colorScheme: .dark
        )
        renderInLiveWindow(
            NavigationStack { SandboxPortsSubView(model: portsVM) },
            size: CGSize(width: 393, height: 1400),
            colorScheme: .light,
            dynamicTypeSize: .accessibility2
        )

        editorVM.content = "let v = 3"
        renderInLiveWindow(
            NavigationStack { SandboxFileEditorSubView(model: editorVM) },
            size: CGSize(width: 393, height: 1000),
            colorScheme: .dark
        )
        editorVM.isSaving = true
        renderInLiveWindow(
            NavigationStack { SandboxFileEditorSubView(model: editorVM) },
            size: CGSize(width: 393, height: 1000),
            colorScheme: .light
        )

        let newFileVM = SandboxNewFileViewModel(directory: "/workspace") { _, _ in }
        newFileVM.filename = "notes.md"
        newFileVM.isSaving = true
        renderInLiveWindow(SandboxNewFileSheet(model: newFileVM), colorScheme: .dark)
        #endif

        // 6. PairingSheetView verificationIconName across all peer/harness/name branches
        let peerDesktop = DiscoveredHarnessPeer(
            harnessID: "h-desk",
            harnessIDBase64URL: "aC1kZXNr",
            fingerprintPrefix8: "11112222",
            kind: .desktop,
            displayName: "Studio Mac",
            serviceName: "studio-mac",
            endpointDescription: "192.168.1.10:8443"
        )
        let peerCLI = DiscoveredHarnessPeer(
            harnessID: "h-cli",
            harnessIDBase64URL: "aC1jbGk",
            fingerprintPrefix8: "33334444",
            kind: .cli,
            displayName: "Build Runner",
            serviceName: "build-runner",
            endpointDescription: "192.168.1.11:8443"
        )
        let pairedDesktop = PairedHarnessStatus(
            id: "p-desk",
            displayName: "Workstation",
            kind: .desktop,
            isOnline: true,
            connectionLabel: "LAN"
        )
        let pairedCLI = PairedHarnessStatus(
            id: "p-cli",
            displayName: "Agent Box",
            kind: .cli,
            isOnline: true,
            connectionLabel: "Relay"
        )
        func makePending(id: String, name: String) -> PendingPairingVerification {
            PendingPairingVerification(
                harnessID: id,
                displayName: name,
                verificationCode: "123 456",
                connectionLabel: "Local",
                expiresAt: Date().addingTimeInterval(60)
            )
        }
        #expect(PairingSheetView.verificationIconName(for: makePending(id: "h-desk", name: "Any"), discoveredPeers: [peerDesktop, peerCLI], pairedHarnesses: []) == "desktopcomputer")
        #expect(PairingSheetView.verificationIconName(for: makePending(id: "h-cli", name: "Any"), discoveredPeers: [peerDesktop, peerCLI], pairedHarnesses: []) == "terminal")
        #expect(PairingSheetView.verificationIconName(for: makePending(id: "p-desk", name: "Any"), discoveredPeers: [], pairedHarnesses: [pairedDesktop, pairedCLI]) == "desktopcomputer")
        #expect(PairingSheetView.verificationIconName(for: makePending(id: "p-cli", name: "Any"), discoveredPeers: [], pairedHarnesses: [pairedDesktop, pairedCLI]) == "terminal")
        #expect(PairingSheetView.verificationIconName(for: makePending(id: "u-1", name: "Ubuntu Linux Server"), discoveredPeers: [], pairedHarnesses: []) == "terminal")
        #expect(PairingSheetView.verificationIconName(for: makePending(id: "u-2", name: "Mac Studio"), discoveredPeers: [], pairedHarnesses: []) == "desktopcomputer")
        #expect(PairingSheetView.trimmedClipboardPairingURI(from: { nil }) == nil)
        #expect(PairingSheetView.trimmedClipboardPairingURI(from: { "   " }) == nil)

        // 7. ApprovalSheetView: Cloud Sandbox hides session rule grant + AX2 vertical stacking
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        let lowShellChallenge = ApprovalChallenge(
            challengeID: "ap-sandbox-rule",
            sessionID: "s-sb",
            toolCallID: "tc-sb",
            toolName: "shell",
            consequenceHeadline: "List workspace files",
            commandPreview: "git status",
            cwd: "/workspace",
            riskTier: .low,
            sandboxKind: .seatbeltOrLandlock,
            argsBlake3: "abcd",
            issuedAtMs: nowMs,
            expiresAtMs: nowMs + 90_000,
            minHoldMs: 0,
            macHex: "1234"
        )
        let sandboxApprovalCoord = makeCoordinator(scene: .cloudSandbox)
        sandboxApprovalCoord.pendingApproval = lowShellChallenge
        let sandboxApprovalView = ApprovalSheetView(coordinator: sandboxApprovalCoord)
        #expect(sandboxApprovalView.allowsToolOnlyRuleGrant(for: lowShellChallenge) == false)
        #expect(sandboxApprovalView.suggestedCommandPrefixGrant(for: lowShellChallenge) == nil)
        #expect(sandboxApprovalView.allowsSessionRuleGrant(for: lowShellChallenge) == false)

        let harnessApprovalCoord = makeCoordinator(scene: .approvalStandard)
        harnessApprovalCoord.pendingApproval = lowShellChallenge
        let harnessApprovalView = ApprovalSheetView(coordinator: harnessApprovalCoord)
        #expect(harnessApprovalView.allowsSessionRuleGrant(for: lowShellChallenge) == true)

        #if canImport(UIKit)
        renderInLiveWindow(
            ApprovalSheetView(coordinator: harnessApprovalCoord),
            size: CGSize(width: 393, height: 1400),
            colorScheme: .dark,
            dynamicTypeSize: .accessibility2
        )
        let destructiveCoord = makeCoordinator(scene: .approvalDestructive)
        renderInLiveWindow(
            ApprovalSheetView(coordinator: destructiveCoord),
            size: CGSize(width: 393, height: 1400),
            colorScheme: .light,
            dynamicTypeSize: .accessibility2
        )
        renderInLiveWindow(
            ApprovalSheetView(coordinator: sandboxApprovalCoord),
            size: CGSize(width: 393, height: 1200),
            colorScheme: .dark
        )

        // 8. SessionChangesSheetView: rewind error + rewinding spinner + AX2 stacking
        let changesCoord = makeCoordinator(scene: .canvasAgentPlan)
        renderInLiveWindow(
            SessionChangesSheetView(
                coordinator: changesCoord,
                initialIsRewinding: true,
                initialRewindError: "Could not restore checkpoint right now."
            ),
            size: CGSize(width: 393, height: 1500),
            colorScheme: .dark
        )
        renderInLiveWindow(
            SessionChangesSheetView(
                coordinator: changesCoord,
                initialIsRewinding: false,
                initialRewindError: "Workspace is busy."
            ),
            size: CGSize(width: 393, height: 1700),
            colorScheme: .light,
            dynamicTypeSize: .accessibility2
        )
        #endif

        // 9. SessionSidebarView: isCloudSandboxSession, iconName, deduplicateLocalSessions, rowPreviewSubtitle
        let cloudSession = ConversationSession(
            id: "s-cloud",
            title: "Cloud chat",
            targetName: "ZDR Cloud",
            targetIsHarness: false,
            harnessID: nil
        )
        let sandboxSession = ConversationSession(
            id: "s-box",
            title: "Sandbox chat",
            targetName: "dev-sandbox-eu",
            targetIsHarness: false,
            harnessID: "box-dev-sandbox-eu"
        )
        let desktopSession = ConversationSession(
            id: "s-desk",
            title: "Desktop chat",
            targetName: "Workstation",
            targetIsHarness: true,
            harnessID: "p-desk"
        )
        let cliSession = ConversationSession(
            id: "s-cli",
            title: "CLI chat",
            targetName: "Agent Box",
            targetIsHarness: true,
            harnessID: "p-cli"
        )
        #expect(SessionSidebarView.isCloudSandboxSession(cloudSession) == false)
        #expect(SessionSidebarView.isCloudSandboxSession(sandboxSession) == true)
        #expect(SessionSidebarView.isCloudSandboxSession(desktopSession) == false)

        #expect(SessionSidebarView.iconName(for: sandboxSession, pairedHarnesses: [pairedDesktop, pairedCLI]) == "cube.fill")
        #expect(SessionSidebarView.iconName(for: cloudSession, pairedHarnesses: [pairedDesktop, pairedCLI]) == "cloud")
        #expect(SessionSidebarView.iconName(for: desktopSession, pairedHarnesses: [pairedDesktop, pairedCLI]) == "desktopcomputer")
        #expect(SessionSidebarView.iconName(for: cliSession, pairedHarnesses: [pairedDesktop, pairedCLI]) == "terminal")

        #expect(SessionSidebarView.rowPreviewSubtitle(for: sandboxSession) == "dev-sandbox-eu")
        var sandboxWithMsg = sandboxSession
        sandboxWithMsg.messages = [ChatMessage(role: .user, text: "Check tests")]
        #expect(SessionSidebarView.rowPreviewSubtitle(for: sandboxWithMsg) == "dev-sandbox-eu · Check tests")

        let allLocal = [cloudSession, sandboxSession, desktopSession]
        #expect(SessionSidebarView.deduplicateLocalSessions(allLocal, excludingRemoteIDs: []).count == 3)
        let deduped = SessionSidebarView.deduplicateLocalSessions(allLocal, excludingRemoteIDs: ["s-desk"])
        #expect(deduped.map(\.id) == ["s-cloud", "s-box"])

        // 10. DeviceLoginFlowController.handleBrowserDismissed keeps .authorizing alive & polls
        let loginCoord = makeCoordinator()
        loginCoord.cloudAuthState = .authorizing(
            userCode: "KEEP-LIVE",
            verificationURL: URL(string: "https://zdr.sh/device")!,
            expiresAt: Date().addingTimeInterval(300)
        )
        let deviceFlow = DeviceLoginFlowController()
        deviceFlow.handleBrowserDismissed(coordinator: loginCoord)
        try? await Task.sleep(for: .milliseconds(30))
        if case .authorizing(let code, _, _) = loginCoord.cloudAuthState {
            #expect(code == "KEEP-LIVE")
        } else {
            Issue.record("handleBrowserDismissed must not cancel active device login")
        }
        deviceFlow.cleanup()

        #if canImport(UIKit)
        // Expired authorizing code in DeviceLoginSheetView
        let expiredLoginCoord = makeCoordinator()
        expiredLoginCoord.cloudAuthState = .authorizing(
            userCode: "OLD-CODE",
            verificationURL: URL(string: "https://zdr.sh/device")!,
            expiresAt: Date().addingTimeInterval(-30)
        )
        renderInLiveWindow(DeviceLoginSheetView(coordinator: expiredLoginCoord), colorScheme: .dark)
        #endif

        // 11. OnboardingFlowController: handleBrowserDismissed, setLockWithFaceID passcode + disable gate, clipboard empty, signed-in re-entry
        let onbCoord = makeCoordinator()
        onbCoord.cloudAuthState = .authorizing(
            userCode: "ONB-LIVE",
            verificationURL: URL(string: "https://zdr.sh/device")!,
            expiresAt: Date().addingTimeInterval(300)
        )

        let noPasscodeFlow = OnboardingFlowController(
            initialStep: .connect,
            biometricGate: CoverageMockBiometricGate(result: .success(true)),
            canEvaluateDevicePasscode: { false }
        )
        noPasscodeFlow.handleBrowserDismissed(coordinator: onbCoord)
        try? await Task.sleep(for: .milliseconds(30))
        if case .authorizing(let code, _, _) = onbCoord.cloudAuthState {
            #expect(code == "ONB-LIVE")
        } else {
            Issue.record("OnboardingFlowController.handleBrowserDismissed must keep authorizing state alive")
        }

        // Clipboard empty notice + clearing on edit
        #expect(noPasscodeFlow.pasteAPIKey(from: { nil }) == false)
        #expect(noPasscodeFlow.clipboardEmptyNotice == true)
        noPasscodeFlow.handleAPIKeyEdited()
        #expect(noPasscodeFlow.clipboardEmptyNotice == false)
        #expect(noPasscodeFlow.pasteAPIKey(from: { "   " }) == false)
        #expect(noPasscodeFlow.clipboardEmptyNotice == true)

        // Passcode unavailable prevents enabling Face ID lock and sets neutral info notice
        onbCoord.lockWithFaceID = false
        noPasscodeFlow.setLockWithFaceID(true, coordinator: onbCoord)
        #expect(onbCoord.lockWithFaceID == false)
        #expect(noPasscodeFlow.faceIDNoticeMessage != nil)
        #expect(noPasscodeFlow.faceIDNoticeIsError == false)
        noPasscodeFlow.apiKey = "zdr-invalid-b16"
        noPasscodeFlow.beginVerifyAPIKey(coordinator: onbCoord)
        try? await Task.sleep(for: .milliseconds(30))
        noPasscodeFlow.goToReady()
        #expect(noPasscodeFlow.step == .ready)
        noPasscodeFlow.cleanup()

        // Passcode available enables Face ID lock; disabling goes through biometric gate
        let allowPasscodeFlow = OnboardingFlowController(
            initialStep: .ready,
            biometricGate: CoverageMockBiometricGate(result: .success(true)),
            canEvaluateDevicePasscode: { true }
        )
        allowPasscodeFlow.setLockWithFaceID(true, coordinator: onbCoord)
        #expect(onbCoord.lockWithFaceID == true)
        #expect(allowPasscodeFlow.faceIDNoticeMessage == nil)
        allowPasscodeFlow.setLockWithFaceID(false, coordinator: onbCoord)
        for _ in 0..<80 {
            if !onbCoord.lockWithFaceID { break }
            try? await Task.sleep(for: .milliseconds(15))
        }
        #expect(onbCoord.lockWithFaceID == false)
        allowPasscodeFlow.cleanup()

        // Biometric decline keeps Face ID enabled
        onbCoord.lockWithFaceID = true
        let declineOnbFlow = OnboardingFlowController(
            initialStep: .ready,
            biometricGate: CoverageMockBiometricGate(result: .success(false)),
            canEvaluateDevicePasscode: { true }
        )
        let declinedDisable = await declineOnbFlow.confirmDisableFaceIDLock(coordinator: onbCoord)
        #expect(declinedDisable == false)
        #expect(onbCoord.lockWithFaceID == true)

        // Biometric throw keeps Face ID enabled & sets error notice
        let errorOnbFlow = OnboardingFlowController(
            initialStep: .ready,
            biometricGate: CoverageMockBiometricGate(result: .failure(CoverageBuild16Error.biometricFailed)),
            canEvaluateDevicePasscode: { true }
        )
        let erroredDisable = await errorOnbFlow.confirmDisableFaceIDLock(coordinator: onbCoord)
        #expect(erroredDisable == false)
        #expect(onbCoord.lockWithFaceID == true)
        #expect(errorOnbFlow.faceIDNoticeMessage != nil)
        #expect(errorOnbFlow.faceIDNoticeIsError == true)

        #if canImport(UIKit)
        // Render OnboardingSetupView signed-in re-entry at .connect (with & without nearbyPeers, Dark + Light + AX2)
        let signedInOnbCoord = makeCoordinator()
        signedInOnbCoord.cloudAuthState = .signedIn(email: "alessandro@zdr.sh", accountName: "Alessandro", balanceEur: 24.50)
        signedInOnbCoord.discoveredPeers = [peerDesktop]
        renderInLiveWindow(
            OnboardingSetupView(
                coordinator: signedInOnbCoord,
                onPairComputer: {},
                onComplete: {},
                initialStep: .connect,
                initialHasAppeared: true
            ),
            size: CGSize(width: 393, height: 1200),
            colorScheme: .dark
        )
        renderInLiveWindow(
            OnboardingSetupView(
                coordinator: signedInOnbCoord,
                onPairComputer: {},
                onComplete: {},
                initialStep: .connect,
                initialHasAppeared: true
            ),
            size: CGSize(width: 393, height: 1400),
            colorScheme: .light,
            dynamicTypeSize: .accessibility2
        )

        renderInLiveWindow(
            OnboardingSetupView(
                coordinator: signedInOnbCoord,
                onPairComputer: {},
                onComplete: {},
                initialStep: .ready,
                initialHasAppeared: true
            ),
            size: CGSize(width: 393, height: 1400),
            colorScheme: .dark
        )

        // Expired device code in OnboardingSetupView at .connect
        renderInLiveWindow(
            OnboardingSetupView(
                coordinator: expiredLoginCoord,
                onPairComputer: {},
                onComplete: {},
                initialStep: .connect,
                initialHasAppeared: true
            ),
            size: CGSize(width: 393, height: 1200),
            colorScheme: .dark
        )

        // TargetsSheetView.refreshAllTargets on QA + non-QA coordinators
        let qaTargetsCoord = makeCoordinator(scene: .harnessSwitcher)
        await TargetsSheetView(coordinator: qaTargetsCoord).refreshAllTargets()
        let liveTargetsCoord = makeCoordinator()
        await TargetsSheetView(coordinator: liveTargetsCoord).refreshAllTargets()
        #endif
    }
}

private enum CoverageBuild16Error: LocalizedError {
    case biometricFailed

    var errorDescription: String? {
        switch self {
        case .biometricFailed:
            return "Biometric check failed."
        }
    }
}

private struct CoverageMockBiometricGate: BiometricAuthenticating {
    let result: Result<Bool, Error>

    func confirmHighRiskApproval(reason: String) async throws -> Bool {
        switch result {
        case .success(let value):
            return value
        case .failure(let error):
            throw error
        }
    }
}

private actor CoverageMockVoiceDictationEngine: ZDRVoiceDictationEngine {
    nonisolated let isOnDeviceRecognitionAvailable = true
    private var continuation: AsyncThrowingStream<ZDRVoiceDictationEvent, Error>.Continuation?
    private var errorToThrow: Error?
    private(set) var startCallCount = 0
    private(set) var stopCallCount = 0
    private(set) var cancelCallCount = 0

    func setErrorToThrow(_ error: Error?) {
        errorToThrow = error
    }

    nonisolated func startDictation(locale: Locale) -> AsyncThrowingStream<ZDRVoiceDictationEvent, Error> {
        AsyncThrowingStream { continuation in
            Task {
                await self.attach(continuation: continuation)
            }
        }
    }

    private func attach(continuation: AsyncThrowingStream<ZDRVoiceDictationEvent, Error>.Continuation) {
        startCallCount += 1
        if let error = errorToThrow {
            errorToThrow = nil
            continuation.finish(throwing: error)
            return
        }
        self.continuation = continuation
    }

    func emit(_ event: ZDRVoiceDictationEvent) {
        continuation?.yield(event)
    }

    func finish() {
        continuation?.finish()
        continuation = nil
    }

    func stopDictation() async {
        stopCallCount += 1
        continuation?.finish()
        continuation = nil
    }

    func cancelDictation() async {
        cancelCallCount += 1
        continuation?.finish()
        continuation = nil
    }
}

private actor CoverageNilAgentTransport: HostedAgentTransport {
    private var blockCreateAgent = false
    private var createContinuations: [CheckedContinuation<Void, Never>] = []

    func setBlockCreateAgent(_ block: Bool) {
        blockCreateAgent = block
    }

    func resumeCreateAgent() {
        blockCreateAgent = false
        let pending = createContinuations
        createContinuations.removeAll()
        for cont in pending {
            cont.resume()
        }
    }

    func fetchHome() async throws -> HostedAgentHome {
        HostedAgentHome(
            agent: nil,
            product: HostedAgentProduct(feeEUR: "0.00", period: "month", model: "glm-5.3"),
            kinds: [HostedAgentKind(id: "agent", name: "Hosted agent")],
            defaultKind: "agent"
        )
    }
    func createAgent(name: String, purpose: String) async throws -> HostedAgentHome {
        if blockCreateAgent {
            await withCheckedContinuation { cont in
                if blockCreateAgent {
                    createContinuations.append(cont)
                } else {
                    cont.resume()
                }
            }
        }
        return HostedAgentHome(
            agent: HostedAgent(id: "ag-new", name: name, purpose: purpose, state: .ready, kind: "agent", health: .healthy),
            product: HostedAgentProduct(feeEUR: "0.00", period: "month", model: "glm-5.3"),
            kinds: [HostedAgentKind(id: "agent", name: "Hosted agent")],
            defaultKind: "agent"
        )
    }
    func bindConversation(agentID: String) async throws -> HostedAgentConversation {
        HostedAgentConversation(conversationID: "conv-nil")
    }
    func fetchRuns(agentID: String) async throws -> HostedAgentRunList {
        HostedAgentRunList(runs: [], nextBefore: nil)
    }
    func fetchTransitions(agentID: String) async throws -> [HostedAgentTransition] { [] }
    func fetchMessages(conversationID: String, after sequence: Int?) async throws -> HostedAgentMessagePage {
        HostedAgentMessagePage(messages: [], hasMore: false)
    }
    func decideApproval(agentID: String, approvalID: String, decision: HostedAgentApprovalDecision) async throws -> HostedAgentApproval {
        HostedAgentApproval(id: approvalID, state: .approved)
    }
    func setPaused(agentID: String, paused: Bool) async throws -> HostedAgentState { paused ? .paused : .ready }
    func rebuild(agentID: String, note: String) async throws -> HostedAgentHome {
        try await fetchHome()
    }
    func deleteAgent(agentID: String) async throws {}
    func turn(
        agentID: String,
        conversationID: String,
        model: String,
        turnID: String,
        text: String
    ) async -> HostedAgentTurnStream {
        let (stream, continuation) = AsyncThrowingStream<HostedAgentTurnEvent, Error>.makeStream()
        continuation.finish()
        return HostedAgentTurnStream(events: stream) { continuation.finish() }
    }
}

private actor CoverageMockHostedAgentTransport: HostedAgentTransport {
    private var blockFetchHome = false
    private var fetchHomeContinuations: [CheckedContinuation<Void, Never>] = []
    private var blockCreateAgent = false
    private var createAgentContinuations: [CheckedContinuation<Void, Never>] = []
    private var blockDecideApproval = false
    private var decideApprovalContinuations: [CheckedContinuation<Void, Never>] = []
    private var turnContinuation: AsyncThrowingStream<HostedAgentTurnEvent, Error>.Continuation?
    private var pendingStream: AsyncThrowingStream<HostedAgentTurnEvent, Error>?

    private var currentAgent: HostedAgent? = HostedAgent(
        id: "ag-mock",
        name: "Atlas",
        purpose: "Testing",
        state: .ready,
        kind: "agent",
        conversationID: "conv-1",
        health: .healthy
    )

    func setBlockFetchHome(_ block: Bool) { blockFetchHome = block }
    func resumeFetchHome() {
        blockFetchHome = false
        let pending = fetchHomeContinuations
        fetchHomeContinuations.removeAll()
        for continuation in pending {
            continuation.resume()
        }
    }

    func setBlockCreateAgent(_ block: Bool) { blockCreateAgent = block }
    func resumeCreateAgent() {
        blockCreateAgent = false
        let pending = createAgentContinuations
        createAgentContinuations.removeAll()
        for continuation in pending {
            continuation.resume()
        }
    }

    func setBlockDecideApproval(_ block: Bool) { blockDecideApproval = block }
    func resumeDecideApproval() {
        blockDecideApproval = false
        let pending = decideApprovalContinuations
        decideApprovalContinuations.removeAll()
        for continuation in pending {
            continuation.resume()
        }
    }

    func prepareManualTurnStream() {
        let (stream, continuation) = AsyncThrowingStream<HostedAgentTurnEvent, Error>.makeStream()
        pendingStream = stream
        turnContinuation = continuation
    }

    func emitTurnEvent(_ event: HostedAgentTurnEvent) {
        turnContinuation?.yield(event)
    }

    func finishTurnStream() {
        turnContinuation?.yield(.done)
        turnContinuation?.finish()
        turnContinuation = nil
    }

    func fetchHome() async throws -> HostedAgentHome {
        if blockFetchHome {
            await withCheckedContinuation { continuation in
                if blockFetchHome {
                    fetchHomeContinuations.append(continuation)
                } else {
                    continuation.resume()
                }
            }
        }
        return HostedAgentHome(
            agent: currentAgent,
            product: HostedAgentProduct(feeEUR: "0.00", period: "month", model: "glm-5.3"),
            kinds: [HostedAgentKind(id: "agent", name: "Hosted agent")],
            defaultKind: "agent"
        )
    }

    func createAgent(name: String, purpose: String) async throws -> HostedAgentHome {
        if blockCreateAgent {
            await withCheckedContinuation { continuation in
                if blockCreateAgent {
                    createAgentContinuations.append(continuation)
                } else {
                    continuation.resume()
                }
            }
        }
        let created = HostedAgent(
            id: "ag-created",
            name: name,
            purpose: purpose,
            state: .ready,
            kind: "agent",
            conversationID: "conv-created",
            health: .healthy
        )
        currentAgent = created
        return HostedAgentHome(
            agent: created,
            product: HostedAgentProduct(feeEUR: "0.00", period: "month", model: "glm-5.3"),
            kinds: [HostedAgentKind(id: "agent", name: "Hosted agent")],
            defaultKind: "agent"
        )
    }

    func bindConversation(agentID: String) async throws -> HostedAgentConversation {
        HostedAgentConversation(conversationID: currentAgent?.conversationID ?? "conv-1")
    }

    func fetchRuns(agentID: String) async throws -> HostedAgentRunList {
        HostedAgentRunList(runs: [], nextBefore: nil)
    }

    func fetchTransitions(agentID: String) async throws -> [HostedAgentTransition] { [] }

    func fetchMessages(conversationID: String, after sequence: Int?) async throws -> HostedAgentMessagePage {
        HostedAgentMessagePage(messages: [], hasMore: false)
    }

    func decideApproval(
        agentID: String,
        approvalID: String,
        decision: HostedAgentApprovalDecision
    ) async throws -> HostedAgentApproval {
        if blockDecideApproval {
            await withCheckedContinuation { continuation in
                if blockDecideApproval {
                    decideApprovalContinuations.append(continuation)
                } else {
                    continuation.resume()
                }
            }
        }
        return HostedAgentApproval(id: approvalID, state: decision == .deny ? .denied : .approved)
    }

    func setPaused(agentID: String, paused: Bool) async throws -> HostedAgentState {
        let next: HostedAgentState = paused ? .paused : .ready
        currentAgent?.state = next
        return next
    }

    func rebuild(agentID: String, note: String) async throws -> HostedAgentHome {
        try await fetchHome()
    }

    func deleteAgent(agentID: String) async throws {
        currentAgent = nil
    }

    func turn(
        agentID: String,
        conversationID: String,
        model: String,
        turnID: String,
        text: String
    ) async -> HostedAgentTurnStream {
        if let stream = pendingStream {
            pendingStream = nil
            return HostedAgentTurnStream(events: stream) { [weak self] in
                Task { await self?.finishTurnStream() }
            }
        }
        let (stream, continuation) = AsyncThrowingStream<HostedAgentTurnEvent, Error>.makeStream()
        continuation.yield(.text("Mock reply"))
        continuation.yield(.done)
        continuation.finish()
        return HostedAgentTurnStream(events: stream) { continuation.finish() }
    }
}

private final class ZDRAppTestAtomicFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var _value = false
    var value: Bool {
        get { lock.withLock { _value } }
        set { lock.withLock { _value = newValue } }
    }
}

private final class ZDRAppMockURLProtocol: URLProtocol {
    typealias Handler = @Sendable (URLRequest) throws -> (HTTPURLResponse, Data)
    private static let lock = NSLock()
    private nonisolated(unsafe) static var handlers: [String: Handler] = [:]

    static func register(id: String, handler: @escaping Handler) {
        lock.withLock { handlers[id] = handler }
    }

    static func unregister(id: String) {
        _ = lock.withLock { handlers.removeValue(forKey: id) }
    }

    static func makeSession(handlerID: String) -> URLSession {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [ZDRAppMockURLProtocol.self]
        cfg.httpAdditionalHeaders = ["X-ZDR-Mock-ID": handlerID]
        return URLSession(configuration: cfg)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let id = request.value(forHTTPHeaderField: "X-ZDR-Mock-ID") ?? ""
        let handler = Self.lock.withLock { Self.handlers[id] }
        guard let handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        do {
            let (response, data) = try handler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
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
