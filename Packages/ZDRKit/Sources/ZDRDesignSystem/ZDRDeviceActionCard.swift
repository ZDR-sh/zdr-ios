import SwiftUI

/// Lifecycle state for an inline Layer-1 device action card (for example, saving
/// a reminder or calendar event suggested by the assistant).
public enum ZDRDeviceActionCardState: Equatable, Sendable {
    case idle
    case working
    case completed(String)
    case failed(String, canOpenSettings: Bool)
}

/// Opaque Layer-1 inline action card for on-device proposals (reminders, calendar events,
/// and other explicit user-confirmed local actions).
///
/// Strictly obeys ZDR.sh 2-layer separation: opaque `ZDRColor.surface` fill, hairline
/// border, bare 16pt SF Symbol, zero Liquid Glass, zero decorative gradients, and clean
/// vertical stacking under Accessibility Dynamic Type sizes.
public struct ZDRDeviceActionCard: View {
    public let systemImage: String
    public let title: String
    public let subtitle: String?
    public let notes: String?
    public let actionTitle: String
    public let state: ZDRDeviceActionCardState
    public let onAction: () -> Void
    public let onOpenSettings: (() -> Void)?

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.zdrHapticsEnabled) private var hapticsEnabled

    public init(
        systemImage: String,
        title: String,
        subtitle: String? = nil,
        notes: String? = nil,
        actionTitle: String,
        state: ZDRDeviceActionCardState = .idle,
        onAction: @escaping () -> Void,
        onOpenSettings: (() -> Void)? = nil
    ) {
        self.systemImage = systemImage
        self.title = title
        self.subtitle = subtitle
        self.notes = notes
        self.actionTitle = actionTitle
        self.state = state
        self.onAction = onAction
        self.onOpenSettings = onOpenSettings
    }

    private var trimmedSubtitle: String? {
        guard let subtitle else { return nil }
        let trimmed = subtitle.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private var trimmedNotes: String? {
        guard let notes else { return nil }
        let trimmed = notes.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private var iconTint: Color {
        switch state {
        case .idle, .working:
            return ZDRColor.inkSecondary
        case .completed:
            return ZDRColor.positive
        case .failed:
            return ZDRColor.warning
        }
    }

    private var shouldStackActionBelowHeader: Bool {
        if dynamicTypeSize.isAccessibilitySize {
            return true
        }
        if case .failed = state {
            return true
        }
        return false
    }

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: ZDRRadius.card, style: .continuous)

        Group {
            if shouldStackActionBelowHeader {
                VStack(alignment: .leading, spacing: ZDRSpacing.sm) {
                    headerBlock
                    stateContent
                }
            } else {
                HStack(alignment: .center, spacing: ZDRSpacing.sm) {
                    headerBlock
                    Spacer(minLength: ZDRSpacing.xs)
                    stateContent
                }
            }
        }
        .padding(ZDRSpacing.md)
        .frame(maxWidth: ZDRSpacing.proseMaxWidth, alignment: .leading)
        .background(ZDRColor.surface, in: shape)
        .clipShape(shape)
        .zdrHairlineBorder(in: shape)
        .sensoryFeedback(trigger: state) { _, nextState in
            guard hapticsEnabled else { return nil }
            switch nextState {
            case .completed:
                return .success
            case .failed:
                return .warning
            case .idle, .working:
                return nil
            }
        }
    }

    private var headerBlock: some View {
        HStack(alignment: .top, spacing: ZDRSpacing.sm) {
            Image(systemName: systemImage)
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(iconTint)
                .frame(width: 20, height: 20, alignment: .center)
                .padding(.top, 1)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: ZDRSpacing.xxs) {
                Text(title)
                    .font(ZDRTypography.assistantHeading2)
                    .foregroundStyle(ZDRColor.inkPrimary)
                    .fixedSize(horizontal: false, vertical: true)

                if let subtitle = trimmedSubtitle {
                    Text(subtitle)
                        .font(ZDRTypography.metadata)
                        .foregroundStyle(ZDRColor.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if let notes = trimmedNotes {
                    Text(notes)
                        .font(ZDRTypography.metadata)
                        .foregroundStyle(ZDRColor.inkTertiary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    @ViewBuilder
    private var stateContent: some View {
        switch state {
        case .idle:
            Button {
                triggerPrimaryAction()
            } label: {
                Text(actionTitle)
                    .font(ZDRTypography.control)
                    .foregroundStyle(ZDRColor.primaryActionInk)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, ZDRSpacing.md)
                    .padding(.vertical, ZDRSpacing.xs)
                    .frame(
                        maxWidth: dynamicTypeSize.isAccessibilitySize ? .infinity : nil,
                        minHeight: ZDRSpacing.minTouchTarget
                    )
                    .background(ZDRColor.primaryActionFill, in: Capsule())
                    .contentShape(Capsule())
            }
            .buttonStyle(ZDRPressScaleButtonStyle())
            .accessibilityLabel(Text(actionTitle))
            .accessibilityIdentifier("deviceActionCard.actionButton")

        case .working:
            HStack(spacing: ZDRSpacing.xs) {
                ProgressView()
                    .controlSize(.small)
                    .tint(ZDRColor.inkSecondary)
                Text(actionTitle)
                    .font(ZDRTypography.control)
                    .foregroundStyle(ZDRColor.inkSecondary)
                    .lineLimit(1)
            }
            .padding(.horizontal, ZDRSpacing.md)
            .padding(.vertical, ZDRSpacing.xs)
            .frame(
                maxWidth: dynamicTypeSize.isAccessibilitySize ? .infinity : nil,
                minHeight: ZDRSpacing.minTouchTarget
            )
            .background(ZDRColor.surfaceElevated, in: Capsule())
            .zdrHairlineBorder(in: Capsule())
            .accessibilityElement(children: .combine)
            .accessibilityLabel(Text("\(actionTitle), in progress"))
            .accessibilityIdentifier("deviceActionCard.workingIndicator")

        case let .completed(message):
            HStack(spacing: ZDRSpacing.xs) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(ZDRColor.positive)
                    .accessibilityHidden(true)

                Text(message)
                    .font(ZDRTypography.metadata.weight(.medium))
                    .foregroundStyle(ZDRColor.positive)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, ZDRSpacing.sm)
            .padding(.vertical, ZDRSpacing.xs)
            .frame(
                maxWidth: dynamicTypeSize.isAccessibilitySize ? .infinity : nil,
                minHeight: ZDRSpacing.minTouchTarget,
                alignment: .leading
            )
            .background(ZDRColor.positiveTint, in: Capsule())
            .zdrHairlineBorder(in: Capsule(), color: ZDRColor.positive.opacity(0.28))
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("deviceActionCard.completedBadge")

        case let .failed(message, canOpenSettings):
            VStack(alignment: .leading, spacing: ZDRSpacing.xs) {
                HStack(alignment: .firstTextBaseline, spacing: ZDRSpacing.xxs) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(ZDRColor.warning)
                        .accessibilityHidden(true)

                    Text(message)
                        .font(ZDRTypography.metadata)
                        .foregroundStyle(ZDRColor.warning)
                        .fixedSize(horizontal: false, vertical: true)
                }

                failedActionsRow(canOpenSettings: canOpenSettings)
            }
        }
    }

    @ViewBuilder
    private func failedActionsRow(canOpenSettings: Bool) -> some View {
        let showSettings = canOpenSettings && onOpenSettings != nil

        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: ZDRSpacing.xs) {
                retryButton
                if showSettings {
                    openSettingsButton
                }
            }
        } else {
            HStack(spacing: ZDRSpacing.xs) {
                retryButton
                if showSettings {
                    openSettingsButton
                }
            }
        }
    }

    private var retryButton: some View {
        Button {
            triggerPrimaryAction()
        } label: {
            Text("Retry")
                .font(ZDRTypography.control)
                .foregroundStyle(ZDRColor.inkPrimary)
                .lineLimit(1)
                .padding(.horizontal, ZDRSpacing.md)
                .padding(.vertical, ZDRSpacing.xs)
                .frame(
                    maxWidth: dynamicTypeSize.isAccessibilitySize ? .infinity : nil,
                    minHeight: ZDRSpacing.minTouchTarget
                )
                .background(ZDRColor.surfaceElevated, in: Capsule())
                .zdrHairlineBorder(in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(ZDRPressScaleButtonStyle())
        .accessibilityLabel(Text("Retry"))
        .accessibilityIdentifier("deviceActionCard.retryButton")
    }

    private var openSettingsButton: some View {
        Button {
            triggerOpenSettings()
        } label: {
            Text("Open Settings")
                .font(ZDRTypography.control)
                .foregroundStyle(ZDRColor.primaryActionInk)
                .lineLimit(1)
                .padding(.horizontal, ZDRSpacing.md)
                .padding(.vertical, ZDRSpacing.xs)
                .frame(
                    maxWidth: dynamicTypeSize.isAccessibilitySize ? .infinity : nil,
                    minHeight: ZDRSpacing.minTouchTarget
                )
                .background(ZDRColor.primaryActionFill, in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(ZDRPressScaleButtonStyle())
        .accessibilityLabel(Text("Open Settings"))
        .accessibilityIdentifier("deviceActionCard.openSettingsButton")
    }

    internal func triggerPrimaryAction() {
        onAction()
    }

    internal func triggerOpenSettings() {
        onOpenSettings?()
    }
}
