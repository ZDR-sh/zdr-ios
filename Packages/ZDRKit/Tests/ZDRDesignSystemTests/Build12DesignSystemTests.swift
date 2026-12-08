import Foundation
import SwiftUI
import Testing
#if canImport(UIKit)
import UIKit
#endif
@testable import ZDRDesignSystem

#if canImport(UIKit)
@Observable
@MainActor
private final class PlanStripTransitionModel {
    var awaitingApproval: Bool = false
    var isActive: Bool = true
    var commandCopy = ZDRTransientFeedbackState()
    var outputCopy = ZDRTransientFeedbackState()
}

private struct PlanAndToolDynamicHost: View {
    let model: PlanStripTransitionModel

    var body: some View {
        VStack(spacing: 12) {
            ZDRPlanTasksStrip(
                planTitle: "Build 12 agent controls",
                planSummary: "Surface live plan review, workspace controls, and file mentions cleanly.",
                steps: [
                    ZDRPlanStepDisplayItem(id: 1, title: "Add plan strip", completed: true, files: ["ZDRPlanTasksStrip.swift"]),
                    ZDRPlanStepDisplayItem(id: 2, title: "Add agent control bar", completed: false, files: ["Sources/ZDRAgentControlBar.swift", "Tests/Build12Tests.swift"])
                ],
                todos: [
                    ZDRTodoDisplayItem(id: "td1", title: "Verify Dark and Light", status: .completed),
                    ZDRTodoDisplayItem(id: "td2", title: "Verify AX2 layout", status: .inProgress),
                    ZDRTodoDisplayItem(id: "td3", title: "Report coverage", status: .pending)
                ],
                awaitingApproval: model.awaitingApproval,
                isActive: model.isActive,
                initiallyExpanded: false,
                onApprove: {},
                onRequestChanges: {}
            )

            CollapsibleToolRow(
                systemImage: "terminal",
                title: "Run Swift tests",
                status: .completed(summary: "42 passed"),
                commandPreview: "swift test --filter Build12DesignSystemTests",
                output: "Test Suite passed in 0.41s",
                diffFilePath: "ZDRComponents.swift",
                unifiedDiff: "@@ -1,2 +1,2 @@\n-ProgressView()\n+ZDRThinkingPulseMark(size: 12)",
                initiallyExpanded: true,
                copyFeedback: model.outputCopy,
                commandCopyFeedback: model.commandCopy,
                onCopy: { _ in },
                onExpandDiff: {}
            )
        }
        .padding()
    }
}

private struct FindBarRenderHost: View {
    @State var query: String
    let counter: String?
    let hasMatches: Bool
    @FocusState var focused: Bool

    var body: some View {
        ZDRConversationFindBar(
            query: $query,
            matchCounterLabel: counter,
            hasMatches: hasMatches,
            isFocused: $focused,
            onPrevious: {},
            onNext: {},
            onClose: {}
        )
        .padding()
    }
}
#endif

@Suite("Build 12 Agent Design System", .serialized)
struct Build12DesignSystemTests {
    // MARK: - ZDRPlanTasksStrip Logic

    @Test func planTasksSummaryFormatsProgressHeadlinesAndChips() {
        // Empty state
        #expect(ZDRPlanTasksSummary.progressLabel(steps: [], todos: [], awaitingApproval: false).isEmpty)
        #expect(ZDRPlanTasksSummary.activeHeadline(planTitle: nil, steps: [], todos: [], awaitingApproval: false) == nil)
        #expect(!ZDRPlanTasksSummary.isAllCompleted(steps: [], todos: [], awaitingApproval: false))
        #expect(ZDRPlanTasksSummary.activeStepID(in: [], isActive: true, awaitingApproval: false) == nil)

        // Awaiting approval state
        let steps: [ZDRPlanStepDisplayItem] = [
            ZDRPlanStepDisplayItem(id: 1, title: "Update wire types", completed: true, files: ["Packages/ZDRKit/Sources/ZDRProtocol/WireTypes.swift"]),
            ZDRPlanStepDisplayItem(id: 2, title: "Add plan strip view", completed: false, files: ["ZDRPlanTasksStrip.swift", "  "]),
            ZDRPlanStepDisplayItem(id: 3, title: "Run full test suite", completed: false)
        ]

        #expect(
            ZDRPlanTasksSummary.progressLabel(steps: steps, todos: [], awaitingApproval: true)
                == "Plan ready for review"
        )
        #expect(
            ZDRPlanTasksSummary.activeHeadline(
                planTitle: "Remote agent control",
                steps: steps,
                todos: [],
                awaitingApproval: true
            ) == "Remote agent control"
        )
        #expect(
            ZDRPlanTasksSummary.activeHeadline(
                planTitle: "   ",
                steps: steps,
                todos: [],
                awaitingApproval: true
            ) == "Update wire types"
        )
        #expect(ZDRPlanTasksSummary.activeStepID(in: steps, isActive: true, awaitingApproval: true) == nil)

        // Active building state
        #expect(
            ZDRPlanTasksSummary.progressLabel(steps: steps, todos: [], awaitingApproval: false)
                == "1 of 3 steps"
        )
        #expect(
            ZDRPlanTasksSummary.progressLabel(steps: [steps[0]], todos: [], awaitingApproval: false)
                == "1 of 1 step"
        )
        #expect(
            ZDRPlanTasksSummary.activeHeadline(planTitle: "Ignored", steps: steps, todos: [], awaitingApproval: false)
                == "Add plan strip view"
        )
        #expect(ZDRPlanTasksSummary.activeStepID(in: steps, isActive: true, awaitingApproval: false) == 2)
        #expect(ZDRPlanTasksSummary.activeStepID(in: steps, isActive: false, awaitingApproval: false) == nil)
        #expect(!ZDRPlanTasksSummary.isAllCompleted(steps: steps, todos: [], awaitingApproval: false))

        // Completed steps
        let doneSteps = steps.map { ZDRPlanStepDisplayItem(id: $0.id, title: $0.title, completed: true, files: $0.files) }
        #expect(ZDRPlanTasksSummary.isAllCompleted(steps: doneSteps, todos: [], awaitingApproval: false))
        #expect(!ZDRPlanTasksSummary.isAllCompleted(steps: doneSteps, todos: [], awaitingApproval: true))
        #expect(
            ZDRPlanTasksSummary.activeHeadline(planTitle: "Shipped plan", steps: doneSteps, todos: [], awaitingApproval: false)
                == "Shipped plan"
        )
        #expect(
            ZDRPlanTasksSummary.activeHeadline(planTitle: nil, steps: doneSteps, todos: [], awaitingApproval: false)
                == "Run full test suite"
        )

        // Todos only
        let todos: [ZDRTodoDisplayItem] = [
            ZDRTodoDisplayItem(id: "t1", title: "Audit workspace", status: .completed),
            ZDRTodoDisplayItem(id: "t2", title: "Apply patch", status: .inProgress),
            ZDRTodoDisplayItem(id: "t3", title: "Verify coverage", status: .pending)
        ]
        #expect(ZDRPlanTasksSummary.progressLabel(steps: [], todos: todos, awaitingApproval: false) == "1 of 3 tasks")
        #expect(ZDRPlanTasksSummary.progressLabel(steps: [], todos: [todos[0]], awaitingApproval: false) == "1 of 1 task")
        #expect(ZDRPlanTasksSummary.activeHeadline(planTitle: nil, steps: [], todos: todos, awaitingApproval: false) == "Apply patch")
        #expect(
            ZDRPlanTasksSummary.activeHeadline(planTitle: nil, steps: [], todos: [todos[0], todos[2]], awaitingApproval: false)
                == "Verify coverage"
        )
        #expect(
            ZDRPlanTasksSummary.activeHeadline(planTitle: nil, steps: [], todos: [todos[0]], awaitingApproval: false)
                == "Audit workspace"
        )
        #expect(ZDRPlanTasksSummary.isAllCompleted(steps: [], todos: [todos[0]], awaitingApproval: false))

        // Compact file chips
        #expect(ZDRPlanTasksSummary.compactFileChipLabel(for: "Packages/ZDRKit/Sources/ZDRTokens.swift") == "ZDRTokens.swift")
        #expect(ZDRPlanTasksSummary.compactFileChipLabel(for: "README.md") == "README.md")
        #expect(ZDRPlanTasksSummary.compactFileChipLabel(for: "/") == "/")
        #expect(ZDRPlanTasksSummary.compactFileChipLabel(for: "   ").isEmpty)
    }

    // MARK: - ZDRAgentControlBar Logic

    @Test func agentControlModesSandboxStatesAndHelpers() {
        #expect(ZDRAgentExecutionMode.build.displayName == "Build")
        #expect(ZDRAgentExecutionMode.build.systemImage == "hammer")
        #expect(ZDRAgentExecutionMode.plan.displayName == "Plan")
        #expect(ZDRAgentExecutionMode.plan.systemImage == "list.bullet.clipboard")

        #expect(ZDRAgentPermissionMode.readOnly.displayName == "Read only")
        #expect(ZDRAgentPermissionMode.readOnly.systemImage == "lock")
        #expect(ZDRAgentPermissionMode.workspaceWrite.displayName == "Workspace write")
        #expect(ZDRAgentPermissionMode.workspaceWrite.systemImage == "pencil.line")

        // Plan mode always projects Read only effective permissions
        #expect(ZDRAgentControlBar.effectivePermissionMode(executionMode: .plan, permissionMode: .workspaceWrite) == .readOnly)
        #expect(ZDRAgentControlBar.effectivePermissionMode(executionMode: .plan, permissionMode: .readOnly) == .readOnly)
        #expect(ZDRAgentControlBar.effectivePermissionMode(executionMode: .build, permissionMode: .workspaceWrite) == .workspaceWrite)
        #expect(ZDRAgentControlBar.effectivePermissionMode(executionMode: .build, permissionMode: .readOnly) == .readOnly)

        // Compact workspace paths
        #expect(ZDRAgentControlBar.compactWorkspacePath("") == "~")
        #expect(ZDRAgentControlBar.compactWorkspacePath("  ") == "~")
        #expect(ZDRAgentControlBar.compactWorkspacePath("~") == "~")
        #expect(ZDRAgentControlBar.compactWorkspacePath("~/dev/zdr-ios") == "~/dev/zdr-ios")
        #expect(ZDRAgentControlBar.compactWorkspacePath("/Users/alice/dev/zdr-ios") == "~/dev/zdr-ios")
        #expect(ZDRAgentControlBar.compactWorkspacePath("/Users/alice") == "~")
        #expect(ZDRAgentControlBar.compactWorkspacePath("/Users/alice/") == "~")
        #expect(ZDRAgentControlBar.compactWorkspacePath("/home/dev/work/app") == "~/work/app")
        #expect(ZDRAgentControlBar.compactWorkspacePath("/opt/workspace") == "/opt/workspace")

        // Changes button titles
        #expect(ZDRAgentControlBar.changesButtonTitle(changedFilesCount: 0, checkpointsCount: 0) == nil)
        #expect(ZDRAgentControlBar.changesButtonTitle(changedFilesCount: 4, checkpointsCount: 0) == "Changes (4)")
        #expect(ZDRAgentControlBar.changesButtonTitle(changedFilesCount: 2, checkpointsCount: 5) == "Changes (2)")
        #expect(ZDRAgentControlBar.changesButtonTitle(changedFilesCount: 0, checkpointsCount: 3) == "Checkpoints (3)")

        // Menu options reflect active mode and lock Workspace write while in Plan mode
        let buildModeOptions = ZDRAgentControlBar.executionModeMenuOptions(current: .build)
        #expect(buildModeOptions.count == 2)
        #expect(buildModeOptions.first(where: { $0.id == .build })?.systemImage == "checkmark")
        #expect(buildModeOptions.first(where: { $0.id == .plan })?.systemImage == "list.bullet.clipboard")

        let planPermOptions = ZDRAgentControlBar.permissionModeMenuOptions(
            executionMode: .plan,
            permissionMode: .workspaceWrite
        )
        #expect(planPermOptions.first(where: { $0.id == .readOnly })?.systemImage == "checkmark")
        #expect(planPermOptions.first(where: { $0.id == .readOnly })?.isEnabled == true)
        #expect(planPermOptions.first(where: { $0.id == .workspaceWrite })?.isEnabled == false)
        #expect(planPermOptions.first(where: { $0.id == .workspaceWrite })?.title.contains("Build mode") == true)

        let buildPermOptions = ZDRAgentControlBar.permissionModeMenuOptions(
            executionMode: .build,
            permissionMode: .workspaceWrite
        )
        let allBuildEnabled = buildPermOptions.allSatisfy(\.isEnabled)
        #expect(allBuildEnabled)
        #expect(buildPermOptions.first(where: { $0.id == .workspaceWrite })?.systemImage == "checkmark")

        // Cloud Sandbox states
        let allStates: [ZDRCloudSandboxState] = [.running, .suspended, .stopped, .starting, .stopping, .failed("Timeout")]
        #expect(allStates.map(\.statusLabel) == ["Running", "Suspended", "Stopped", "Starting", "Stopping", "Failed"])
        #expect(ZDRCloudSandboxState.running.lifecycleActionLabel == "Suspend")
        #expect(ZDRCloudSandboxState.running.lifecycleActionSymbol == "pause.fill")
        #expect(ZDRCloudSandboxState.suspended.lifecycleActionLabel == "Resume")
        #expect(ZDRCloudSandboxState.suspended.lifecycleActionSymbol == "play.fill")
        #expect(ZDRCloudSandboxState.stopped.lifecycleActionLabel == "Start")
        #expect(ZDRCloudSandboxState.stopped.lifecycleActionSymbol == "play.fill")
        #expect(ZDRCloudSandboxState.failed(nil).lifecycleActionLabel == "Start")
        #expect(ZDRCloudSandboxState.failed(nil).lifecycleActionSymbol == "arrow.clockwise")
        #expect(ZDRCloudSandboxState.starting.isTransitioning)
        #expect(ZDRCloudSandboxState.stopping.isTransitioning)
        #expect(!ZDRCloudSandboxState.running.isTransitioning)
        #expect(!ZDRCloudSandboxState.suspended.isTransitioning)
        #expect(ZDRCloudSandboxState.starting.lifecycleActionLabel == nil)
        #expect(ZDRCloudSandboxState.stopping.lifecycleActionSymbol == nil)
        #expect(ZDRCloudSandboxState.running.statusSymbol == "checkmark.circle.fill")
        #expect(ZDRCloudSandboxState.suspended.statusSymbol == "pause.circle.fill")
        #expect(ZDRCloudSandboxState.stopped.statusSymbol == "stop.circle")
        #expect(ZDRCloudSandboxState.starting.statusSymbol == "circle.dotted")
        #expect(ZDRCloudSandboxState.failed(nil).statusSymbol == "exclamationmark.triangle.fill")
        #expect(ZDRCloudSandboxState.running.tone == .positive)
        #expect(ZDRCloudSandboxState.suspended.tone == .warning)
        #expect(ZDRCloudSandboxState.stopped.tone == .neutral)
        #expect(ZDRCloudSandboxState.starting.tone == .neutral)
        #expect(ZDRCloudSandboxState.failed(nil).tone == .danger)
    }

    // MARK: - @file Workspace File Matcher Logic

    @Test func workspaceFileItemSymbolsAndMatcherRanking() {
        let swiftFile = ZDRWorkspaceFileItem(path: "Packages/ZDRKit/Sources/ZDRDesignSystem/ZDRTokens.swift", sizeBytes: 12_000)
        let rustFile = ZDRWorkspaceFileItem(path: "crates/zdr-remote/src/server.rs")
        let mdFile = ZDRWorkspaceFileItem(path: "README.md")
        let jsonFile = ZDRWorkspaceFileItem(path: "config/settings.json")
        let imgFile = ZDRWorkspaceFileItem(path: "assets/logo.png")
        let lockFile = ZDRWorkspaceFileItem(path: "Cargo.lock")
        let otherFile = ZDRWorkspaceFileItem(path: ".gitignore")
        let dirItem = ZDRWorkspaceFileItem(path: "Packages/ZDRKit/", isDirectory: true)
        let rootSlash = ZDRWorkspaceFileItem(path: "/", isDirectory: true)

        #expect(swiftFile.id == swiftFile.path)
        #expect(swiftFile.fileName == "ZDRTokens.swift")
        #expect(swiftFile.directoryPath == "Packages/ZDRKit/Sources/ZDRDesignSystem")
        #expect(swiftFile.fileExtension == "swift")
        #expect(swiftFile.systemImage == "swift")

        #expect(rustFile.systemImage == "chevron.left.forwardslash.chevron.right")
        #expect(mdFile.directoryPath == nil)
        #expect(mdFile.systemImage == "doc.text")
        #expect(jsonFile.systemImage == "curlybraces")
        #expect(imgFile.systemImage == "photo")
        #expect(lockFile.systemImage == "lock.doc")
        #expect(otherFile.fileExtension.isEmpty)
        #expect(otherFile.systemImage == "doc")
        #expect(dirItem.fileName == "ZDRKit")
        #expect(dirItem.directoryPath == "Packages")
        #expect(dirItem.fileExtension.isEmpty)
        #expect(dirItem.systemImage == "folder")
        #expect(rootSlash.fileName == "/")

        #expect(ZDRWorkspaceFileBar.rowAccessibilityLabel(for: swiftFile) == "ZDRTokens.swift, in Packages/ZDRKit/Sources/ZDRDesignSystem")
        #expect(ZDRWorkspaceFileBar.rowAccessibilityLabel(for: mdFile) == "README.md")

        // activeQuery extraction
        #expect(ZDRWorkspaceFileMatcher.activeQuery(in: "") == nil)
        #expect(ZDRWorkspaceFileMatcher.activeQuery(in: "Review the code") == nil)
        #expect(ZDRWorkspaceFileMatcher.activeQuery(in: "user@example.com") == nil)
        #expect(ZDRWorkspaceFileMatcher.activeQuery(in: "@") == "")
        #expect(ZDRWorkspaceFileMatcher.activeQuery(in: "Inspect @") == "")
        #expect(ZDRWorkspaceFileMatcher.activeQuery(in: "Inspect @ZDR") == "ZDR")
        #expect(ZDRWorkspaceFileMatcher.activeQuery(in: "Inspect @Sources/ZDRTokens.swift") == "Sources/ZDRTokens.swift")
        #expect(ZDRWorkspaceFileMatcher.activeQuery(in: "Inspect @ZDRTokens.swift ") == nil)
        #expect(ZDRWorkspaceFileMatcher.activeQuery(in: "Inspect @ZDRTokens.swift\n") == nil)
        #expect(ZDRWorkspaceFileMatcher.activeQuery(in: "Compare @A.swift and @serv") == "serv")
        #expect(ZDRWorkspaceFileMatcher.activeQuery(in: "Line 1\n@README") == "README")
        #expect(ZDRWorkspaceFileMatcher.activeQuery(in: "@@double") == nil)

        // Ranking priority: filename prefix > path prefix > filename substring > path substring
        let corpus: [ZDRWorkspaceFileItem] = [
            ZDRWorkspaceFileItem(path: "docs/guide/my_token_notes.md"),         // filename substring
            ZDRWorkspaceFileItem(path: "archive/token-history/overview.md"),    // path substring only
            ZDRWorkspaceFileItem(path: "token/readme.md"),                      // path prefix
            ZDRWorkspaceFileItem(path: "Sources/MyTokenHelper.swift"),          // filename substring
            ZDRWorkspaceFileItem(path: "Sources/TokenStore.swift"),             // filename prefix
            ZDRWorkspaceFileItem(path: "./Sources/Extra.swift"),
            ZDRWorkspaceFileItem(path: "/etc/hosts")
        ]

        #expect(ZDRWorkspaceFileMatcher.filter(query: "token", files: [], limit: 5).isEmpty)
        #expect(ZDRWorkspaceFileMatcher.filter(query: "token", files: corpus, limit: 0).isEmpty)
        #expect(ZDRWorkspaceFileMatcher.filter(query: "", files: corpus, limit: 2).count == 2)

        let ranked = ZDRWorkspaceFileMatcher.filter(query: "token", files: corpus, limit: 6)
        #expect(ranked.map(\.path) == [
            "Sources/TokenStore.swift",
            "token/readme.md",
            "docs/guide/my_token_notes.md",
            "Sources/MyTokenHelper.swift",
            "archive/token-history/overview.md"
        ])

        // Leading ./ and / normalization in query and paths
        #expect(ZDRWorkspaceFileMatcher.filter(query: "./Sources/Extra", files: corpus).first?.path == "./Sources/Extra.swift")
        #expect(ZDRWorkspaceFileMatcher.filter(query: "/etc/ho", files: corpus).first?.path == "/etc/hosts")

        // Applying selection
        #expect(ZDRWorkspaceFileMatcher.applyingSelection("Sources/TokenStore.swift", to: "@") == "@Sources/TokenStore.swift ")
        #expect(ZDRWorkspaceFileMatcher.applyingSelection("Sources/TokenStore.swift", to: "Inspect @Tok") == "Inspect @Sources/TokenStore.swift ")
        #expect(
            ZDRWorkspaceFileMatcher.applyingSelection("Sources/B.swift", to: "Compare @A.swift and @B")
                == "Compare @A.swift and @Sources/B.swift "
        )
        #expect(ZDRWorkspaceFileMatcher.applyingSelection("README.md", to: "Line 1\n@RE") == "Line 1\n@README.md ")
        #expect(ZDRWorkspaceFileMatcher.applyingSelection("   ", to: "Inspect @Tok") == "Inspect @Tok")
        #expect(ZDRWorkspaceFileMatcher.applyingSelection("README.md", to: "") == "@README.md ")
        #expect(ZDRWorkspaceFileMatcher.applyingSelection("README.md", to: "Check ") == "Check @README.md ")
        #expect(ZDRWorkspaceFileMatcher.applyingSelection("README.md", to: "Check") == "Check @README.md ")
    }

    // MARK: - CollapsibleToolRow Command Preview & FindBar Tool Text Logic

    @Test func collapsibleToolRowCommandPreviewFormatting() {
        #expect(CollapsibleToolRow.formattedCommandPreview(nil, systemImage: "terminal") == nil)
        #expect(CollapsibleToolRow.formattedCommandPreview("   \n ", systemImage: "terminal") == nil)
        #expect(
            CollapsibleToolRow.formattedCommandPreview("swift test --filter ZDRDesignSystemTests", systemImage: "terminal")
                == "$ swift test --filter ZDRDesignSystemTests"
        )
        #expect(
            CollapsibleToolRow.formattedCommandPreview("$ cargo test --workspace", systemImage: "terminal")
                == "$ cargo test --workspace"
        )
        #expect(
            CollapsibleToolRow.formattedCommandPreview("read_file Packages/ZDRKit/Package.swift", systemImage: "doc.text")
                == "read_file Packages/ZDRKit/Package.swift"
        )
    }

    @Test func conversationFindMatchesToolTextAndPreservesCompatibility() {
        let messages: [ZDRSearchableMessage] = [
            ZDRSearchableMessage(id: "m1", text: "Checking build logs"),
            ZDRSearchableMessage(
                id: "m2",
                text: "Ran unit tests.",
                reasoning: "Verifying Swift 6 concurrency",
                toolText: "xcodebuild test -scheme ZDRKit-Package"
            ),
            ZDRSearchableMessage(
                id: "m3",
                text: "Patched diff.",
                toolText: "+let retryDelay = 250 // xcodebuild verified"
            )
        ]

        #expect(ZDRConversationFindMatcher.matchingMessageIDs(query: "xcodebuild", in: messages) == ["m2", "m3"])
        #expect(ZDRConversationFindMatcher.matchingMessageIDs(query: "retryDelay", in: messages) == ["m3"])
        #expect(ZDRConversationFindMatcher.matchingMessageIDs(query: "concurrency", in: messages) == ["m2"])

        var state = ZDRConversationFindState()
        state.open(initialQuery: "xcodebuild", in: messages)
        #expect(state.matchedMessageIDs == ["m2", "m3"])
        #expect(state.activeMatchMessageID == "m3")
        #expect(state.stepPrevious() == "m2")
    }

    // MARK: - Live UIWindow Rendering Tests

    #if canImport(UIKit)
    @Test @MainActor func renderAllBuild12ComponentsAcrossThemesContrastAndAX2() {
        let bounds = CGRect(x: 0, y: 0, width: 393, height: 852)
        let window: UIWindow
        if let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first {
            window = UIWindow(windowScene: scene)
            window.frame = bounds
        } else {
            let windowClass: UIView.Type = UIWindow.self
            guard let fallback = windowClass.init(frame: bounds) as? UIWindow else {
                Issue.record("Unable to create UIWindow for Build 12 rendering")
                return
            }
            window = fallback
        }
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
        }

        let steps = [
            ZDRPlanStepDisplayItem(id: 1, title: "Inspect existing components", completed: true, files: ["ZDRTokens.swift"]),
            ZDRPlanStepDisplayItem(id: 2, title: "Build Layer-1 agent surfaces", completed: false, files: ["Packages/ZDRKit/Sources/ZDRDesignSystem/ZDRAgentControlBar.swift"]),
            ZDRPlanStepDisplayItem(id: 3, title: "Verify coverage >= 97.5%", completed: false)
        ]
        let allDoneSteps = steps.map { ZDRPlanStepDisplayItem(id: $0.id, title: $0.title, completed: true, files: $0.files) }
        let todos = [
            ZDRTodoDisplayItem(id: "1", title: "Wire plan review", status: .completed),
            ZDRTodoDisplayItem(id: "2", title: "Check touch targets", status: .inProgress),
            ZDRTodoDisplayItem(id: "3", title: "Confirm copy hygiene", status: .pending)
        ]
        let sampleFiles = [
            ZDRWorkspaceFileItem(path: "Packages/ZDRKit/Sources/ZDRDesignSystem/ZDRPlanTasksStrip.swift"),
            ZDRWorkspaceFileItem(path: "crates/zdr-remote/src/server.rs"),
            ZDRWorkspaceFileItem(path: "README.md"),
            ZDRWorkspaceFileItem(path: "Packages/ZDRKit/", isDirectory: true)
        ]

        let showcase = ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                // Empty strip & empty file bar (no-op rendering branches)
                ZDRPlanTasksStrip(steps: [], todos: [])
                ZDRWorkspaceFileBar(files: [], onSelect: { _ in })

                // Plan strips across collapsed, active, completed, todos-only, and awaiting approval states
                ZDRPlanTasksStrip(
                    planTitle: "Remote agent controls",
                    steps: steps,
                    awaitingApproval: false,
                    isActive: true,
                    initiallyExpanded: false
                )
                ZDRPlanTasksStrip(
                    planTitle: "Remote agent controls",
                    planSummary: "Review the proposed edits before applying them on your Mac.",
                    steps: steps,
                    todos: todos,
                    awaitingApproval: true,
                    isActive: false,
                    onApprove: {},
                    onRequestChanges: {}
                )
                ZDRPlanTasksStrip(
                    steps: allDoneSteps,
                    awaitingApproval: false,
                    isActive: false,
                    initiallyExpanded: true
                )
                ZDRPlanTasksStrip(
                    steps: [],
                    todos: todos,
                    awaitingApproval: false,
                    isActive: true,
                    initiallyExpanded: true
                )
                ZDRPlanTasksStrip(
                    steps: [ZDRPlanStepDisplayItem(id: 1, title: "   ", completed: false)],
                    awaitingApproval: false,
                    isActive: false,
                    initiallyExpanded: false
                )
                ZDRPlanTasksStrip(
                    steps: [],
                    todos: [todos[1]],
                    awaitingApproval: false,
                    isActive: true,
                    initiallyExpanded: true
                )

                // Agent control bars: paired computer (Build, Plan, minimal) & Cloud Sandbox (all 5 states)
                ZDRAgentControlBar(
                    context: .pairedComputer(workspacePath: "/Users/alice/dev/zdr-ios", gitBranch: "main", isGitDirty: true),
                    executionMode: .build,
                    permissionMode: .workspaceWrite,
                    changedFilesCount: 4,
                    checkpointsCount: 2,
                    onSelectExecutionMode: { _ in },
                    onSelectPermissionMode: { _ in },
                    onTapChanges: {}
                )
                ZDRAgentControlBar(
                    context: .pairedComputer(workspacePath: "~/dev/zdr-ios", gitBranch: "feat/b12", isGitDirty: false),
                    executionMode: .plan,
                    permissionMode: .workspaceWrite,
                    changedFilesCount: 0,
                    checkpointsCount: 3,
                    onSelectExecutionMode: { _ in },
                    onSelectPermissionMode: { _ in },
                    onTapChanges: {}
                )
                ZDRAgentControlBar(
                    context: .pairedComputer(workspacePath: "/opt/repo", gitBranch: nil, isGitDirty: false)
                )
                ZDRAgentControlBar(
                    context: .cloudSandbox(name: "box-swift", state: .running),
                    executionMode: .build,
                    permissionMode: .workspaceWrite,
                    onSelectExecutionMode: { _ in },
                    onSelectPermissionMode: { _ in },
                    onToggleSandboxLifecycle: {}
                )
                ZDRAgentControlBar(
                    context: .cloudSandbox(name: "box-swift", state: .stopped),
                    onToggleSandboxLifecycle: {}
                )
                ZDRAgentControlBar(
                    context: .cloudSandbox(name: "", state: .starting),
                    onToggleSandboxLifecycle: {}
                )
                ZDRAgentControlBar(
                    context: .cloudSandbox(name: "box-swift", state: .stopping),
                    onToggleSandboxLifecycle: {}
                )
                ZDRAgentControlBar(
                    context: .cloudSandbox(name: "box-swift", state: .failed("Offline")),
                    onToggleSandboxLifecycle: {}
                )

                // @file workspace file autocomplete bar
                ZDRWorkspaceFileBar(files: sampleFiles, maxVisibleRows: 4, onSelect: { _ in })

                // Enhanced CollapsibleToolRow variants
                CollapsibleToolRow(
                    systemImage: "terminal",
                    title: "Running test suite",
                    status: .running,
                    commandPreview: "xcodebuild test -scheme ZDRKit-Package"
                )
                CollapsibleToolRow(
                    systemImage: "terminal",
                    title: "Check git status",
                    status: .completed(summary: "0.2s"),
                    commandPreview: "git status --short",
                    initiallyExpanded: true,
                    onCopy: { _ in }
                )
                CollapsibleToolRow(
                    systemImage: "doc.text",
                    title: "Read Package.swift",
                    status: .completed(summary: "58 lines"),
                    commandPreview: "read_file Packages/ZDRKit/Package.swift",
                    output: "// swift-tools-version: 6.0",
                    initiallyExpanded: true,
                    onCopy: { _ in }
                )

                // FindBar with full 44pt buttons and AX2 adaptive layout
                FindBarRenderHost(query: "xcodebuild", counter: "2 of 3", hasMatches: true)
                FindBarRenderHost(query: "missing", counter: "0 of 0", hasMatches: false)
            }
            .padding()
        }

        let configs: [(ColorScheme, ColorSchemeContrast, DynamicTypeSize)] = [
            (.dark, .standard, .large),
            (.light, .standard, .large),
            (.dark, .increased, .accessibility2),
            (.light, .increased, .accessibility2)
        ]

        for (scheme, contrast, dt) in configs {
            let wrapped = showcase
                .environment(\.colorScheme, scheme)
                .environment(\.dynamicTypeSize, dt)
                .environment(\.zdrHapticsEnabled, false)
            let host = UIHostingController(rootView: wrapped)
            host.overrideUserInterfaceStyle = scheme == .dark ? .dark : .light
            if contrast == .increased {
                host.traitOverrides.accessibilityContrast = .high
            }
            window.rootViewController = host
            host.loadViewIfNeeded()
            host.view.frame = bounds
            host.view.setNeedsLayout()
            host.view.layoutIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.03))
            #expect(host.view.bounds.width > 0)
        }

        // Dynamic state transitions: awaitingApproval false -> true & commandCopyFeedback active
        let dynamicModel = PlanStripTransitionModel()
        let dynamicHost = UIHostingController(
            rootView: PlanAndToolDynamicHost(model: dynamicModel)
                .environment(\.colorScheme, .dark)
                .environment(\.zdrHapticsEnabled, false)
        )
        window.rootViewController = dynamicHost
        dynamicHost.loadViewIfNeeded()
        dynamicHost.view.frame = bounds
        dynamicHost.view.setNeedsLayout()
        dynamicHost.view.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.03))

        dynamicModel.awaitingApproval = true
        dynamicModel.commandCopy.trigger(duration: 0.2)
        dynamicModel.outputCopy.trigger(duration: 0.2)
        RunLoop.main.run(until: Date().addingTimeInterval(0.04))
        #expect(dynamicModel.commandCopy.isActive)
        #expect(dynamicModel.outputCopy.isActive)

        dynamicModel.commandCopy.cancel()
        dynamicModel.outputCopy.cancel()
    }
    #endif

    // MARK: - Anti-Slop & Layer-1 Static Compliance Guard

    @Test func newAndModifiedDesignSystemFilesObeyAntiSlopRules() throws {
        let packageRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let dsRoot = packageRoot.appendingPathComponent("Sources/ZDRDesignSystem")

        let filesToAudit = [
            "ZDRPlanTasksStrip.swift",
            "ZDRAgentControlBar.swift",
            "ZDRComponents.swift",
            "ZDRConversationFindBar.swift"
        ]

        let forbiddenTokens = [
            "LinearGradient",
            "AngularGradient",
            "MeshGradient",
            ".glassEffect",
            ".zdrGlassChrome",
            "\u{2014}",
            "\u{2192}"
        ]

        for name in filesToAudit {
            let url = dsRoot.appendingPathComponent(name)
            let source = try String(contentsOf: url, encoding: .utf8)
            for token in forbiddenTokens {
                #expect(!source.contains(token), "Forbidden token '\(token)' found in \(name)")
            }
            for scalar in source.unicodeScalars {
                let isEmoji = scalar.properties.isEmojiPresentation || (0x1F300...0x1FAFF).contains(scalar.value)
                #expect(!isEmoji, "Forbidden emoji U+\(String(scalar.value, radix: 16)) found in \(name)")
            }
        }
    }
}
