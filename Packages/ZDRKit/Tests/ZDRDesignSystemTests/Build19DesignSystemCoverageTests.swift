import Foundation
import SwiftUI
import Testing
#if canImport(UIKit)
import UIKit
#endif
@testable import ZDRDesignSystem

@Suite("Build 19 DesignSystem Interactive & Edge-Case Coverage")
struct Build19DesignSystemCoverageTests {
    #if canImport(UIKit)
    @MainActor
    private func renderInWindow<V: View>(
        _ view: V,
        size: CGSize = CGSize(width: 393, height: 600),
        colorScheme: ColorScheme = .dark,
        dynamicTypeSize: DynamicTypeSize = .large,
        runLoopSeconds: TimeInterval = 0.04
    ) {
        let bounds = CGRect(origin: .zero, size: size)
        let window: UIWindow
        if let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first {
            let win = UIWindow(windowScene: scene)
            win.frame = bounds
            window = win
        } else {
            let windowClass: UIView.Type = UIWindow.self
            guard let win = windowClass.init(frame: bounds) as? UIWindow else {
                fatalError("Unable to create UIWindow")
            }
            window = win
        }
        let host = UIHostingController(
            rootView: view
                .environment(\.colorScheme, colorScheme)
                .environment(\.dynamicTypeSize, dynamicTypeSize)
        )
        host.view.frame = window.bounds
        window.rootViewController = host
        window.makeKeyAndVisible()
        host.view.setNeedsLayout()
        host.view.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(runLoopSeconds))
        window.isHidden = true
        window.rootViewController = nil
    }

    private func makePNGData(color: UIColor = .systemIndigo, size: CGSize = CGSize(width: 32, height: 32)) -> Data {
        let renderer = UIGraphicsImageRenderer(size: size)
        return renderer.pngData { ctx in
            color.setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
        }
    }
    #endif

    @Test("Interactive actions on ZDRComponents, ZDRAgentControlBar, ZDRConversationFindBar, ZDRPlanTasksStrip, ZDRImageCreationView, ZDREditorialMarkdown, ZDRStreamingText")
    @MainActor
    func interactiveDesignSystemActionsAndEdgeCases() async {
        // 1. UnifiedDiffWell copy
        var copiedDiff: String?
        let diffWell = UnifiedDiffWell(
            filePath: "Sources/App.swift",
            unifiedDiff: "@@ -1,2 +1,2 @@\n-old\n+new\n",
            onCopy: { copiedDiff = $0 },
            onExpand: {}
        )
        diffWell.performCopyDiff()
        #expect(copiedDiff == "@@ -1,2 +1,2 @@\n-old\n+new\n")

        // 2. CollapsibleToolRow toggle & copy command/output (with and without commandPreview)
        var copiedToolTexts: [String] = []
        let toolRow = CollapsibleToolRow(
            systemImage: "terminal",
            title: "Run tests",
            status: .completed(summary: "0.4s"),
            commandPreview: "  swift test  ",
            output: "All passed",
            onCopy: { copiedToolTexts.append($0) }
        )
        toolRow.performToggleExpanded()
        toolRow.performCopyCommand(formattedText: "$ swift test")
        toolRow.performCopyOutput("All passed")
        #expect(copiedToolTexts == ["swift test", "All passed"])

        let emptyPreviewTool = CollapsibleToolRow(
            systemImage: "doc.text",
            title: "Read file",
            status: .completed(summary: "12 lines"),
            commandPreview: "   ",
            output: nil,
            onCopy: { copiedToolTexts.append($0) }
        )
        emptyPreviewTool.performToggleExpanded()
        emptyPreviewTool.performCopyCommand(formattedText: "cat README.md")
        #expect(copiedToolTexts.last == "cat README.md")

        // 3. ZDRReasoningDisclosure toggle & copy
        var copiedReasoning: String?
        let reasoning = ZDRReasoningDisclosure(
            durationSeconds: 3,
            reasoningText: "Checked cache invalidation order.",
            isStreaming: false,
            onCopy: { copiedReasoning = $0 }
        )
        reasoning.performToggleExpanded()
        reasoning.performCopyReasoning()
        #expect(copiedReasoning == "Checked cache invalidation order.")

        // 4. ZDRVoiceWaveformView actions
        var stoppedCount = 0
        var selectedLang: String?
        var actionCount = 0
        let waveform = ZDRVoiceWaveformView(
            audioLevel: 0.45,
            isListening: true,
            isPaused: false,
            elapsedSeconds: 12,
            languageBadge: "EN",
            languageOptions: [("auto", "Automatic", true), ("it-IT", "Italian", false)],
            onSelectLanguage: { selectedLang = $0 },
            canSend: true,
            onTogglePause: { actionCount += 1 },
            onDiscard: { actionCount += 1 },
            onSend: { actionCount += 1 },
            onStop: { stoppedCount += 1 }
        )
        waveform.performStop()
        waveform.performSelectLanguage("it-IT")
        waveform.triggerAction { actionCount += 1 }
        #if canImport(UIKit)
        renderInWindow(VStack { waveform.languageMenuContent() }, runLoopSeconds: 0.03)
        #endif
        #expect(stoppedCount == 1)
        #expect(selectedLang == "it-IT")
        #expect(actionCount == 1)

        // 5. ZDRAgentControlBar + ZDRWorkspaceFileBar actions
        var managedSandbox = false
        var chosenExecMode: ZDRAgentExecutionMode?
        var chosenPermMode: ZDRAgentPermissionMode?
        var barTriggered = 0
        let controlBar = ZDRAgentControlBar(
            context: .cloudSandbox(name: "dev-eu", state: .running),
            executionMode: .build,
            permissionMode: .workspaceWrite,
            changedFilesCount: 2,
            checkpointsCount: 1,
            onSelectExecutionMode: { chosenExecMode = $0 },
            onSelectPermissionMode: { chosenPermMode = $0 },
            onTapChanges: { barTriggered += 1 },
            onPrimaryAction: { barTriggered += 1 },
            onSecondaryStopAction: { barTriggered += 1 },
            onManageSandbox: { managedSandbox = true }
        )
        controlBar.performManageSandbox()
        controlBar.selectExecutionMode(.plan) { chosenExecMode = $0 }
        controlBar.selectPermissionMode(.readOnly) { chosenPermMode = $0 }
        controlBar.triggerAction { barTriggered += 1 }
        #if canImport(UIKit)
        renderInWindow(
            VStack {
                controlBar.executionModeMenuContent(onSelect: { chosenExecMode = $0 })
                controlBar.permissionModeMenuContent(onSelect: { chosenPermMode = $0 })
            },
            runLoopSeconds: 0.03
        )
        #endif
        #expect(managedSandbox)
        #expect(chosenExecMode == .plan)
        #expect(chosenPermMode == .readOnly)
        #expect(barTriggered == 1)

        let noManageBar = ZDRAgentControlBar(
            context: .pairedComputer(workspacePath: "~/repo", gitBranch: "main", isGitDirty: true),
            executionMode: .plan,
            permissionMode: .readOnly
        )
        noManageBar.performManageSandbox()

        var selectedFile: ZDRWorkspaceFileItem?
        let fileItem = ZDRWorkspaceFileItem(path: "Sources/Main.swift")
        let fileBar = ZDRWorkspaceFileBar(files: [fileItem], onSelect: { selectedFile = $0 })
        fileBar.performSelectFile(fileItem)
        #expect(selectedFile == fileItem)

        // 6. ZDRSlashCommandBar action
        var selectedSlash: ZDRSlashCommandItem?
        let slashItem = ZDRSlashCommandItem(id: "new", command: "/new", title: "New chat", subtitle: "Start fresh", systemImage: "square.and.pencil")
        let slashBar = ZDRSlashCommandBar(commands: [slashItem], onSelect: { selectedSlash = $0 })
        slashBar.performSelectCommand(slashItem)
        #expect(selectedSlash == slashItem)

        // 7. ZDRConversationFindBar actions
        var queryValue = "hello"
        let queryBinding = Binding(get: { queryValue }, set: { queryValue = $0 })
        @FocusState var findFocused: Bool
        var prevCount = 0
        var nextCount = 0
        var closeCount = 0
        let findBar = ZDRConversationFindBar(
            query: queryBinding,
            matchCounterLabel: "1 of 3",
            hasMatches: true,
            disableKeyboardLearning: true,
            isFocused: $findFocused,
            onPrevious: { prevCount += 1 },
            onNext: { nextCount += 1 },
            onClose: { closeCount += 1 }
        )
        findBar.performSubmit()
        findBar.performPrevious()
        findBar.performNext()
        findBar.performClose()
        findBar.performClearQuery()
        #expect(prevCount == 1)
        #expect(nextCount == 2)
        #expect(closeCount == 1)
        #expect(queryValue.isEmpty)

        // 8. ZDRPlanTasksStrip actions (with and without callbacks)
        var approvedPlan = false
        var requestedChanges = false
        let planStrip = ZDRPlanTasksStrip(
            planTitle: "Refactor transport",
            planSummary: "Preserve reconnect state across handoffs.",
            steps: [
                ZDRPlanStepDisplayItem(id: 1, title: "Track sequence", completed: true, files: ["Sources/Relay.swift"]),
                ZDRPlanStepDisplayItem(id: 2, title: "Replay buffer", completed: false, files: [])
            ],
            todos: [],
            awaitingApproval: true,
            onApprove: { approvedPlan = true },
            onRequestChanges: { requestedChanges = true }
        )
        planStrip.performToggleExpanded()
        planStrip.performApprove()
        planStrip.performRequestChanges()
        #expect(approvedPlan)
        #expect(requestedChanges)

        let passiveStrip = ZDRPlanTasksStrip(planTitle: "Passive", steps: [], todos: [], awaitingApproval: false)
        passiveStrip.performApprove()
        passiveStrip.performRequestChanges()

        // 9. ZDRGeneratedImageCard actions + async off-main decode + decode failure fallback
        var imageSaved = false
        var imageCopied = false
        var imageTapped = false
        let validPNG: Data
        #if canImport(UIKit)
        validPNG = makePNGData()
        #else
        validPNG = Data([0x89, 0x50, 0x4E, 0x47])
        #endif
        let imageCard = ZDRGeneratedImageCard(
            imageID: "b19-img-1",
            prompt: "Monochrome courtyard",
            styleLabel: "Sketch",
            pngData: validPNG,
            isGenerating: false,
            createdAt: Date().addingTimeInterval(-30),
            onTapImage: { imageTapped = true },
            onSave: { imageSaved = true },
            onCopy: { imageCopied = true },
            onRegenerate: {}
        )
        imageCard.performSaveAction()
        imageCard.performCopyAction()
        imageCard.performTapImage()
        #expect(imageSaved)
        #expect(imageCopied)
        #expect(imageTapped)

        let noCopyCard = ZDRGeneratedImageCard(
            prompt: "No copy",
            styleLabel: "Sketch",
            pngData: nil,
            isGenerating: false
        )
        noCopyCard.performCopyAction()

        #if canImport(UIKit)
        ZDRDecodedImageCache.shared.clearAll()
        // Fresh cache miss -> async off-main decode completes and reveals card
        renderInWindow(imageCard, runLoopSeconds: 0.12)
        #expect(ZDRDecodedImageCache.shared.cachedImage(forKey: "b19-img-1", data: validPNG, bucket: .card768) != nil)
        // Cache hit fast path
        renderInWindow(imageCard, runLoopSeconds: 0.04)
        // Corrupt PNG -> async decode fails cleanly and shows decodeFallbackNotice
        let badCard = ZDRGeneratedImageCard(
            imageID: "b19-bad-img",
            prompt: "Corrupt bytes",
            styleLabel: "Sketch",
            pngData: Data("not-a-valid-png".utf8),
            isGenerating: false,
            onRegenerate: {}
        )
        renderInWindow(badCard, runLoopSeconds: 0.12)
        // Transition from generating -> completed
        let generatingCard = ZDRGeneratedImageCard(
            imageID: "b19-gen-img",
            prompt: "Generating",
            styleLabel: "Sketch",
            pngData: nil,
            isGenerating: true
        )
        renderInWindow(generatingCard, runLoopSeconds: 0.04)
        // Error notice card
        let errorCard = ZDRGeneratedImageCard(
            imageID: "b19-err-img",
            prompt: "Error case",
            styleLabel: "Sketch",
            pngData: nil,
            isGenerating: false,
            errorMessage: "Service temporarily busy.",
            onRegenerate: {}
        )
        renderInWindow(errorCard, runLoopSeconds: 0.04)
        #endif

        // 10. ZDREditorialMarkdown actions (MathFormulaCard, CodeBlockWell, FullScreenCodeViewerSheet)
        var copiedMath: String?
        let mathCard = MathFormulaCard(tex: "E = mc^2", onCopy: { copiedMath = $0 })
        mathCard.performCopyTeX()
        #expect(copiedMath == "E = mc^2")

        var copiedCode: String?
        let codeWell = CodeBlockWell(
            language: "swift",
            code: "let answer = 42\nprint(answer)",
            onCopy: { copiedCode = $0 }
        )
        codeWell.performToggleWrap()
        codeWell.performExpandFullScreen()
        codeWell.performCopyCode()
        #expect(copiedCode == "let answer = 42\nprint(answer)")

        var copiedFullScreen: String?
        let fullScreenSheet = FullScreenCodeViewerSheet(
            language: "swift",
            code: "struct Demo {}",
            initialWrapped: false,
            onCopy: { copiedFullScreen = $0 }
        )
        fullScreenSheet.performToggleWrap()
        fullScreenSheet.performCopyCode()
        fullScreenSheet.performDismiss()
        #expect(copiedFullScreen == "struct Demo {}")

        // 11. StreamingTextRevealView syncReveal across streaming/reducedMotion/scenePhase states
        let revealView = StreamingTextRevealView(
            attributedText: AttributedString("Streaming tokens smoothly."),
            isStreaming: true
        )
        #if canImport(UIKit)
        renderInWindow(revealView, runLoopSeconds: 0.05)
        #endif
        revealView.syncReveal(totalLength: 26, isStreaming: true, reduceMotion: false, isSceneActive: true)
        revealView.syncReveal(totalLength: 26, isStreaming: true, reduceMotion: true, isSceneActive: false)
        revealView.syncReveal(totalLength: 26, isStreaming: false, reduceMotion: false, isSceneActive: true)

        // 12. HoldToConfirmCapsule live countdown TimelineView while actively holding
        #if canImport(UIKit)
        let holdCtrl = ZDRHoldToConfirmController()
        holdCtrl.startHold(holdDurationMs: 1200, clockHeadroomMs: 120, reduceMotion: false) {}
        let holdCapsule = HoldToConfirmCapsule(
            title: "Hold to allow",
            holdDurationMs: 1200,
            isDestructive: true,
            systemImage: "checkmark",
            controller: holdCtrl,
            onComplete: {}
        )
        renderInWindow(holdCapsule, colorScheme: .dark, dynamicTypeSize: .large, runLoopSeconds: 0.15)
        renderInWindow(holdCapsule, colorScheme: .light, dynamicTypeSize: .accessibility2, runLoopSeconds: 0.15)
        holdCtrl.cancelHold(showHint: true, reduceMotion: true)
        renderInWindow(holdCapsule, colorScheme: .dark, dynamicTypeSize: .large, runLoopSeconds: 0.04)
        holdCtrl.cancelTasks()

        let completedHoldCtrl = ZDRHoldToConfirmController()
        completedHoldCtrl.startHold(holdDurationMs: 0, clockHeadroomMs: 0, reduceMotion: true) {}
        let completedCapsule = HoldToConfirmCapsule(
            title: "Hold to allow",
            holdDurationMs: 0,
            isDestructive: false,
            systemImage: "checkmark",
            useLayer1OpaqueSurface: true,
            controller: completedHoldCtrl,
            onComplete: {}
        )
        renderInWindow(completedCapsule, colorScheme: .dark, dynamicTypeSize: .accessibility2, runLoopSeconds: 0.06)
        completedHoldCtrl.cancelTasks()
        #endif
    }
}
