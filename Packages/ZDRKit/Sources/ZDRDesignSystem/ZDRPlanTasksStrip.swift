import SwiftUI

// MARK: - Plan & Tasks Display Models

/// Pure display model for a single execution plan step rendered inside `ZDRPlanTasksStrip`.
public struct ZDRPlanStepDisplayItem: Identifiable, Equatable, Hashable, Sendable {
    public let id: Int
    public let title: String
    public let completed: Bool
    public let files: [String]

    public init(
        id: Int,
        title: String,
        completed: Bool,
        files: [String] = []
    ) {
        self.id = id
        self.title = title
        self.completed = completed
        self.files = files
    }
}

/// Execution state for an agent todo item rendered inside `ZDRPlanTasksStrip`.
public enum ZDRTodoStatus: String, Equatable, Hashable, Sendable, CaseIterable {
    case pending
    case inProgress
    case completed
}

/// Pure display model for a live agent task item rendered inside `ZDRPlanTasksStrip`.
public struct ZDRTodoDisplayItem: Identifiable, Equatable, Hashable, Sendable {
    public let id: String
    public let title: String
    public let status: ZDRTodoStatus

    public init(
        id: String,
        title: String,
        status: ZDRTodoStatus
    ) {
        self.id = id
        self.title = title
        self.status = status
    }
}

// MARK: - Pure Plan & Tasks Progress Formatting

/// Deterministic summary calculations for `ZDRPlanTasksStrip`.
public enum ZDRPlanTasksSummary: Sendable {
    public static func progressLabel(
        steps: [ZDRPlanStepDisplayItem],
        todos: [ZDRTodoDisplayItem],
        awaitingApproval: Bool
    ) -> String {
        if awaitingApproval {
            return "Plan ready for review"
        }
        if !steps.isEmpty {
            let doneCount = steps.filter(\.completed).count
            let noun = steps.count == 1 ? "step" : "steps"
            return "\(doneCount) of \(steps.count) \(noun)"
        }
        if !todos.isEmpty {
            let doneCount = todos.filter { $0.status == .completed }.count
            let noun = todos.count == 1 ? "task" : "tasks"
            return "\(doneCount) of \(todos.count) \(noun)"
        }
        return ""
    }

    public static func activeHeadline(
        planTitle: String?,
        steps: [ZDRPlanStepDisplayItem],
        todos: [ZDRTodoDisplayItem],
        awaitingApproval: Bool
    ) -> String? {
        let trimmedPlanTitle = planTitle?.trimmingCharacters(in: .whitespacesAndNewlines)
        if awaitingApproval {
            if let trimmedPlanTitle, !trimmedPlanTitle.isEmpty {
                return trimmedPlanTitle
            }
            if let firstStep = steps.first?.title.trimmingCharacters(in: .whitespacesAndNewlines), !firstStep.isEmpty {
                return firstStep
            }
        }

        if let nextIncompleteStep = steps.first(where: { !$0.completed }) {
            let trimmed = nextIncompleteStep.title.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                return trimmed
            }
        }

        if let runningTodo = todos.first(where: { $0.status == .inProgress }) {
            let trimmed = runningTodo.title.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                return trimmed
            }
        }

        if let pendingTodo = todos.first(where: { $0.status == .pending }) {
            let trimmed = pendingTodo.title.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                return trimmed
            }
        }

        if let trimmedPlanTitle, !trimmedPlanTitle.isEmpty {
            return trimmedPlanTitle
        }

        if let lastStep = steps.last?.title.trimmingCharacters(in: .whitespacesAndNewlines), !lastStep.isEmpty {
            return lastStep
        }

        if let lastTodo = todos.last?.title.trimmingCharacters(in: .whitespacesAndNewlines), !lastTodo.isEmpty {
            return lastTodo
        }

        return nil
    }

    public static func activeStepID(
        in steps: [ZDRPlanStepDisplayItem],
        isActive: Bool,
        awaitingApproval: Bool
    ) -> Int? {
        guard isActive, !awaitingApproval else { return nil }
        return steps.first(where: { !$0.completed })?.id
    }

    public static func isAllCompleted(
        steps: [ZDRPlanStepDisplayItem],
        todos: [ZDRTodoDisplayItem],
        awaitingApproval: Bool
    ) -> Bool {
        guard !awaitingApproval, !steps.isEmpty || !todos.isEmpty else {
            return false
        }
        let stepsDone = steps.allSatisfy(\.completed)
        let todosDone = todos.allSatisfy { $0.status == .completed }
        return stepsDone && todosDone
    }

    public static func compactFileChipLabel(for path: String) -> String {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        let components = trimmed.split(separator: "/", omittingEmptySubsequences: true)
        if let last = components.last {
            return String(last)
        }
        return trimmed
    }
}

// MARK: - Collapsible Plan & Tasks Strip (Layer 1 Opaque Surface)

/// Calm, single-line collapsible Layer-1 opaque card surfacing the active agent plan
/// and task checklist with optional native review actions (`Approve and build` /
/// `Request changes`). Strictly opaque (`ZDRColor.surface` + 1px hairline), zero glass.
public struct ZDRPlanTasksStrip: View {
    public let planTitle: String?
    public let planSummary: String?
    public let steps: [ZDRPlanStepDisplayItem]
    public let todos: [ZDRTodoDisplayItem]
    public let awaitingApproval: Bool
    public let isActive: Bool
    public let onApprove: (() -> Void)?
    public let onRequestChanges: (() -> Void)?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.zdrHapticsEnabled) private var hapticsEnabled

    @State private var isExpanded: Bool
    @State private var actionTick = 0

    public init(
        planTitle: String? = nil,
        planSummary: String? = nil,
        steps: [ZDRPlanStepDisplayItem] = [],
        todos: [ZDRTodoDisplayItem] = [],
        awaitingApproval: Bool = false,
        isActive: Bool = false,
        initiallyExpanded: Bool? = nil,
        onApprove: (() -> Void)? = nil,
        onRequestChanges: (() -> Void)? = nil
    ) {
        self.planTitle = planTitle
        self.planSummary = planSummary
        self.steps = steps
        self.todos = todos
        self.awaitingApproval = awaitingApproval
        self.isActive = isActive
        self._isExpanded = State(initialValue: initiallyExpanded ?? awaitingApproval)
        self.onApprove = onApprove
        self.onRequestChanges = onRequestChanges
    }

    private var hasItems: Bool {
        !steps.isEmpty || !todos.isEmpty
    }

    private var progressText: String {
        ZDRPlanTasksSummary.progressLabel(
            steps: steps,
            todos: todos,
            awaitingApproval: awaitingApproval
        )
    }

    private var headlineText: String? {
        ZDRPlanTasksSummary.activeHeadline(
            planTitle: planTitle,
            steps: steps,
            todos: todos,
            awaitingApproval: awaitingApproval
        )
    }

    private var activeStepID: Int? {
        ZDRPlanTasksSummary.activeStepID(
            in: steps,
            isActive: isActive,
            awaitingApproval: awaitingApproval
        )
    }

    private var allCompleted: Bool {
        ZDRPlanTasksSummary.isAllCompleted(
            steps: steps,
            todos: todos,
            awaitingApproval: awaitingApproval
        )
    }

    private var showsApprovalActions: Bool {
        awaitingApproval && (onApprove != nil || onRequestChanges != nil)
    }

    private var trimmedSummary: String? {
        guard let planSummary else { return nil }
        let trimmed = planSummary.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private var expandedScrollMaxHeight: CGFloat {
        dynamicTypeSize.isAccessibilitySize ? 156 : 248
    }

    private var usesStackedHeaderLayout: Bool {
        awaitingApproval || dynamicTypeSize.isAccessibilitySize
    }

    public var body: some View {
        if hasItems {
            let shape = RoundedRectangle(cornerRadius: ZDRRadius.tool, style: .continuous)
            VStack(alignment: .leading, spacing: 0) {
                headerButton
                    .layoutPriority(2)

                if isExpanded {
                    ZDRHairlineDivider()
                    ViewThatFits(in: .vertical) {
                        expandedScrollBody
                            .fixedSize(horizontal: false, vertical: true)

                        ScrollView(.vertical, showsIndicators: true) {
                            expandedScrollBody
                        }
                        .scrollBounceBehavior(.basedOnSize)
                        .scrollEdgeEffectStyle(.soft, for: .vertical)
                        .frame(height: expandedScrollMaxHeight)
                    }
                    .frame(maxHeight: expandedScrollMaxHeight)
                    .layoutPriority(1)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .top)))

                    if showsApprovalActions {
                        ZDRHairlineDivider()
                        approvalActionRow
                            .padding(.horizontal, ZDRSpacing.sm)
                            .padding(.vertical, ZDRSpacing.xs + 2)
                            .layoutPriority(2)
                    }
                }
            }
            .background(ZDRColor.surface, in: shape)
            .clipShape(shape)
            .zdrHairlineBorder(
                in: shape,
                color: awaitingApproval ? ZDRColor.brandAccent.opacity(0.45) : ZDRColor.hairline,
                strongColor: awaitingApproval ? ZDRColor.brandAccent : ZDRColor.hairlineStrong
            )
            .onChange(of: awaitingApproval) { _, isWaiting in
                if isWaiting {
                    withAnimation(ZDRMotion.snappy(reduceMotion: reduceMotion)) {
                        isExpanded = true
                    }
                }
            }
            .zdrSensoryFeedback(.selection, trigger: isExpanded, enabled: hapticsEnabled)
            .zdrSensoryFeedback(.impact(weight: .light), trigger: actionTick, enabled: hapticsEnabled)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("agent.planStrip")
        }
    }

    private var headerButton: some View {
        Button(action: performToggleExpanded) {
            HStack(spacing: ZDRSpacing.xs) {
                leadingMark

                if usesStackedHeaderLayout {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(progressText)
                            .font(ZDRTypography.micro.weight(.medium).monospacedDigit())
                            .foregroundStyle(progressColor)
                            .fixedSize(horizontal: false, vertical: true)
                        if let headlineText {
                            Text(headlineText)
                                .font(ZDRTypography.control)
                                .foregroundStyle(ZDRColor.inkPrimary)
                                .lineLimit(2)
                                .minimumScaleFactor(0.82)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    Text(progressText)
                        .font(ZDRTypography.micro.weight(.medium).monospacedDigit())
                        .foregroundStyle(progressColor)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)

                    if let headlineText {
                        Text(headlineText)
                            .font(ZDRTypography.control)
                            .foregroundStyle(ZDRColor.inkPrimary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        Spacer(minLength: 0)
                    }
                }

                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(ZDRColor.inkTertiary)
                    .rotationEffect(.degrees(isExpanded ? 90 : 0))
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, ZDRSpacing.sm)
            .padding(.vertical, usesStackedHeaderLayout ? ZDRSpacing.xs + 2 : 0)
            .frame(minHeight: ZDRSpacing.minTouchTarget)
            .fixedSize(horizontal: false, vertical: true)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(headerAccessibilityLabel))
        .accessibilityValue(Text(isExpanded ? "Expanded" : "Collapsed"))
        .accessibilityHint(Text(isExpanded ? "Double tap to collapse plan details." : "Double tap to expand plan details."))
    }

    @ViewBuilder
    private var leadingMark: some View {
        if isActive && !awaitingApproval {
            ZDRThinkingPulseMark(size: 12, tint: ZDRColor.inkPrimary, isActive: true)
                .frame(width: 18, height: 18)
        } else {
            Image(systemName: "list.bullet.clipboard")
                .font(.footnote.weight(.medium))
                .foregroundStyle(leadingIconColor)
                .frame(width: 18, height: 18)
                .accessibilityHidden(true)
        }
    }

    private var leadingIconColor: Color {
        if awaitingApproval {
            return ZDRColor.brandAccentText
        }
        if allCompleted {
            return ZDRColor.positive
        }
        return ZDRColor.inkSecondary
    }

    private var progressColor: Color {
        if awaitingApproval {
            return ZDRColor.brandAccentText
        }
        if allCompleted {
            return ZDRColor.positive
        }
        return ZDRColor.inkSecondary
    }

    private var headerAccessibilityLabel: String {
        if let headlineText {
            return "\(progressText), \(headlineText)"
        }
        return progressText
    }

    private var expandedScrollBody: some View {
        VStack(
            alignment: .leading,
            spacing: dynamicTypeSize.isAccessibilitySize ? ZDRSpacing.xs : ZDRSpacing.sm
        ) {
            if let trimmedSummary {
                Text(trimmedSummary)
                    .font(ZDRTypography.metadata)
                    .foregroundStyle(ZDRColor.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if !steps.isEmpty {
                VStack(alignment: .leading, spacing: ZDRSpacing.xs) {
                    ForEach(steps) { step in
                        stepRow(step)
                    }
                }
            }

            if !todos.isEmpty {
                if !steps.isEmpty {
                    ZDRHairlineDivider()
                    Text("Tasks")
                        .font(ZDRTypography.micro.weight(.medium))
                        .foregroundStyle(ZDRColor.inkTertiary)
                        .accessibilityAddTraits(.isHeader)
                }

                VStack(alignment: .leading, spacing: ZDRSpacing.xs) {
                    ForEach(todos) { todo in
                        todoRow(todo)
                    }
                }
            }
        }
        .padding(.horizontal, ZDRSpacing.sm)
        .padding(.vertical, dynamicTypeSize.isAccessibilitySize ? ZDRSpacing.xs : ZDRSpacing.sm)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func stepRow(_ step: ZDRPlanStepDisplayItem) -> some View {
        let isCurrentStep = activeStepID == step.id
        let cleanFiles = step.files
            .map { ZDRPlanTasksSummary.compactFileChipLabel(for: $0) }
            .filter { !$0.isEmpty }

        return HStack(alignment: .top, spacing: ZDRSpacing.xs) {
            stepStatusSymbol(completed: step.completed, isCurrent: isCurrentStep)
                .padding(.top, 2)

            VStack(alignment: .leading, spacing: ZDRSpacing.xxs) {
                Text(step.title)
                    .font(ZDRTypography.metadata.weight(isCurrentStep ? .medium : .regular))
                    .foregroundStyle(step.completed ? ZDRColor.inkTertiary : ZDRColor.inkPrimary)
                    .fixedSize(horizontal: false, vertical: true)

                if !cleanFiles.isEmpty {
                    if dynamicTypeSize.isAccessibilitySize {
                        VStack(alignment: .leading, spacing: ZDRSpacing.xxs) {
                            ForEach(Array(cleanFiles.enumerated()), id: \.offset) { _, fileLabel in
                                fileChip(fileLabel)
                            }
                        }
                    } else {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: ZDRSpacing.xxs) {
                                ForEach(Array(cleanFiles.enumerated()), id: \.offset) { _, fileLabel in
                                    fileChip(fileLabel)
                                }
                            }
                            .padding(.trailing, ZDRSpacing.xs)
                        }
                        .scrollEdgeEffectStyle(.soft, for: .horizontal)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text(stepAccessibilityLabel(step, isCurrent: isCurrentStep)))
    }

    private func fileChip(_ fileLabel: String) -> some View {
        Text(fileLabel)
            .font(ZDRTypography.micro.monospaced())
            .foregroundStyle(ZDRColor.inkSecondary)
            .lineLimit(1)
            .truncationMode(.middle)
            .padding(.horizontal, ZDRSpacing.xs)
            .padding(.vertical, 2)
            .background(ZDRColor.codeWell, in: Capsule())
            .zdrHairlineBorder(in: Capsule())
    }

    private func todoRow(_ todo: ZDRTodoDisplayItem) -> some View {
        HStack(alignment: .top, spacing: ZDRSpacing.xs) {
            stepStatusSymbol(
                completed: todo.status == .completed,
                isCurrent: todo.status == .inProgress
            )
            .padding(.top, 2)

            Text(todo.title)
                .font(ZDRTypography.metadata.weight(todo.status == .inProgress ? .medium : .regular))
                .foregroundStyle(todo.status == .completed ? ZDRColor.inkTertiary : ZDRColor.inkPrimary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text(todoAccessibilityLabel(todo)))
    }

    @ViewBuilder
    private func stepStatusSymbol(completed: Bool, isCurrent: Bool) -> some View {
        if completed {
            Image(systemName: "checkmark.circle.fill")
                .font(.caption.weight(.medium))
                .foregroundStyle(ZDRColor.positive)
                .frame(width: 16, height: 16)
                .accessibilityHidden(true)
        } else if isCurrent {
            Image(systemName: "circle.inset.filled")
                .font(.caption.weight(.medium))
                .foregroundStyle(ZDRColor.inkPrimary)
                .frame(width: 16, height: 16)
                .accessibilityHidden(true)
        } else {
            Image(systemName: "circle")
                .font(.caption.weight(.regular))
                .foregroundStyle(ZDRColor.inkTertiary)
                .frame(width: 16, height: 16)
                .accessibilityHidden(true)
        }
    }

    private func stepAccessibilityLabel(_ step: ZDRPlanStepDisplayItem, isCurrent: Bool) -> String {
        let state = step.completed ? "Completed" : (isCurrent ? "In progress" : "Pending")
        return "\(state): \(step.title)"
    }

    private func todoAccessibilityLabel(_ todo: ZDRTodoDisplayItem) -> String {
        let state: String = switch todo.status {
        case .completed: "Completed"
        case .inProgress: "In progress"
        case .pending: "Pending"
        }
        return "\(state): \(todo.title)"
    }

    @ViewBuilder
    private var approvalActionRow: some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(spacing: ZDRSpacing.xs) {
                approveButton
                requestChangesButton
            }
        } else {
            HStack(spacing: ZDRSpacing.xs) {
                approveButton
                requestChangesButton
            }
        }
    }

    @ViewBuilder
    private var approveButton: some View {
        if onApprove != nil {
            Button(action: performApprove) {
                Text("Approve and build")
                    .font(ZDRTypography.control.weight(.semibold))
                    .foregroundStyle(ZDRColor.primaryActionInk)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, ZDRSpacing.md)
                    .frame(maxWidth: .infinity, minHeight: ZDRSpacing.minTouchTarget)
                    .background(ZDRColor.primaryActionFill, in: Capsule())
                    .contentShape(Capsule())
            }
            .buttonStyle(ZDRPressScaleButtonStyle())
            .accessibilityIdentifier("agent.planApproveButton")
        }
    }

    @ViewBuilder
    private var requestChangesButton: some View {
        if onRequestChanges != nil {
            Button(action: performRequestChanges) {
                Text("Request changes")
                    .font(ZDRTypography.control)
                    .foregroundStyle(ZDRColor.inkPrimary)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, ZDRSpacing.md)
                    .frame(maxWidth: .infinity, minHeight: ZDRSpacing.minTouchTarget)
                    .background(ZDRColor.surfaceElevated, in: Capsule())
                    .zdrHairlineBorder(
                        in: Capsule(),
                        color: ZDRColor.hairlineStrong,
                        strongColor: ZDRColor.hairlineStrong
                    )
                    .contentShape(Capsule())
            }
            .buttonStyle(ZDRPressScaleButtonStyle())
            .accessibilityIdentifier("agent.planReviseButton")
        }
    }

    internal func performToggleExpanded() {
        withAnimation(ZDRMotion.snappy(reduceMotion: reduceMotion)) {
            isExpanded.toggle()
        }
    }

    internal func performApprove() {
        guard let onApprove else { return }
        actionTick += 1
        onApprove()
    }

    internal func performRequestChanges() {
        guard let onRequestChanges else { return }
        actionTick += 1
        onRequestChanges()
    }
}
