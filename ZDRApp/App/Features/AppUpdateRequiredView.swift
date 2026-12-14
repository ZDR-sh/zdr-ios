import SwiftUI
import ZDRDesignSystem
import ZDRProtocol

/// Full-screen, calm editorial update gate shown only after a release manifest's
/// required-version grace period expires. Keeps local data erasure accessible at
/// all times and strictly avoids Layer-1 glass bleed or decorative gradients.
struct AppUpdateRequiredView: View {
    @Bindable var coordinator: HarnessCoordinator
    private let currentVersion: ZDRAppVersion

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.openURL) private var openURL
    @Environment(\.zdrHapticsEnabled) private var hapticsEnabled

    @State private var showBurnConfirmation = false
    @State private var selectionHapticTick = 0
    @State private var burnHapticTick = 0

    init(
        coordinator: HarnessCoordinator,
        currentVersion: ZDRAppVersion = .currentBundleVersion
    ) {
        self.coordinator = coordinator
        self.currentVersion = currentVersion
    }

    private var manifest: ZDRAppReleaseManifest? {
        coordinator.appUpdateStatus.manifest
    }

    internal var updateURL: URL {
        coordinator.appUpdateStatus.updateURL ?? ZDRAppReleasePolicy.defaultUpdateURL
    }

    internal func handleConfirmBurnAllLocalData() {
        burnHapticTick += 1
        Task {
            await coordinator.burnAllSessions()
            ZDRIntentRouter.wipeVolatileCaches()
        }
    }

    internal func handleOpenUpdateURL() { handleOpenUpdateURL(urlOpener: nil) }
    internal func handleOpenUpdateURL(urlOpener: ((URL) -> Void)?) {
        selectionHapticTick += 1
        ZDRURLOpening.open(updateURL, using: openURL, override: urlOpener)
    }

    @ViewBuilder
    internal var burnConfirmationDialogActions: some View {
        Button("Burn all local data", role: .destructive, action: handleConfirmBurnAllLocalData)
        Button("Cancel", role: .cancel) {}
    }

    private var latestVersionDisplay: String? {
        guard let manifest else { return nil }
        if manifest.latestBuild > 0 {
            return "\(manifest.latestVersion) (\(manifest.latestBuild))"
        }
        return manifest.latestVersion
    }

    private var cleanedReleaseNotes: String? {
        guard let raw = manifest?.releaseNotes?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else {
            return nil
        }
        return raw
    }

    var body: some View {
        ZStack {
            ZDRColor.canvas
                .ignoresSafeArea()

            ScrollView(.vertical, showsIndicators: true) {
                VStack(alignment: .leading, spacing: ZDRSpacing.lg) {
                    headerSection
                    versionCard

                    if let error = coordinator.lastUpdateCheckError, !error.isEmpty {
                        ZDRSectionNotice(
                            systemImage: "exclamationmark.triangle",
                            message: error,
                            tone: .warning
                        )
                        .accessibilityIdentifier("updateGate.errorNotice")
                    }

                    actionsSection
                }
                .frame(maxWidth: ZDRSpacing.proseMaxWidth, alignment: .leading)
                .padding(.horizontal, ZDRSpacing.screenMargin)
                .padding(.vertical, ZDRSpacing.xl)
                .frame(maxWidth: .infinity)
            }
            .scrollBounceBehavior(.basedOnSize)
            .zdrSoftScrollEdge()
        }
        .confirmationDialog(
            "Erase all local data on this device?",
            isPresented: $showBurnConfirmation,
            titleVisibility: .visible
        ) {
            burnConfirmationDialogActions
        } message: {
            Text("This permanently erases all locally stored conversations and memory buffers.")
        }
        .zdrSensoryFeedback(.selection, trigger: selectionHapticTick, enabled: hapticsEnabled)
        .zdrSensoryFeedback(.impact(weight: .heavy, intensity: 0.78), trigger: burnHapticTick, enabled: hapticsEnabled)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("updateGate.root")
    }

    private var headerSection: some View {
        VStack(alignment: .leading, spacing: ZDRSpacing.sm) {
            ZDRWordmark(size: .large)
                .accessibilityIdentifier("updateGate.wordmark")

            Text("Update ZDR.sh to continue")
                .font(ZDRTypography.sheetTitle)
                .foregroundStyle(ZDRColor.inkPrimary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("updateGate.title")

            Text("This version of ZDR.sh is no longer supported. Install the latest version to keep using private zero-retention chat.")
                .font(ZDRTypography.prose)
                .foregroundStyle(ZDRColor.inkSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var versionCard: some View {
        let shape = RoundedRectangle(cornerRadius: ZDRRadius.card, style: .continuous)
        return VStack(alignment: .leading, spacing: ZDRSpacing.sm) {
            versionRow(
                title: "Installed version",
                value: currentVersion.displayString,
                valueColor: ZDRColor.inkSecondary
            )

            if let latestVersionDisplay {
                ZDRHairlineDivider()
                versionRow(
                    title: "Latest version",
                    value: latestVersionDisplay,
                    valueColor: ZDRColor.inkPrimary
                )
            }

            if let notes = cleanedReleaseNotes {
                ZDRHairlineDivider()
                VStack(alignment: .leading, spacing: ZDRSpacing.xxs) {
                    Text("Release notes")
                        .font(ZDRTypography.micro.weight(.medium))
                        .foregroundStyle(ZDRColor.inkTertiary)
                    Text(notes)
                        .font(ZDRTypography.metadata)
                        .foregroundStyle(ZDRColor.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(ZDRSpacing.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ZDRColor.surface, in: shape)
        .zdrHairlineBorder(in: shape, color: ZDRColor.hairline)
        .accessibilityIdentifier("updateGate.versionCard")
    }

    @ViewBuilder
    private func versionRow(title: String, value: String, valueColor: Color) -> some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.subheadline)
                        .foregroundStyle(ZDRColor.inkSecondary)
                    Text(value)
                        .font(.subheadline.weight(.medium).monospacedDigit())
                        .foregroundStyle(valueColor)
                }
            } else {
                HStack(alignment: .firstTextBaseline, spacing: ZDRSpacing.sm) {
                    Text(title)
                        .font(.subheadline)
                        .foregroundStyle(ZDRColor.inkSecondary)
                    Spacer(minLength: ZDRSpacing.sm)
                    Text(value)
                        .font(.subheadline.weight(.medium).monospacedDigit())
                        .foregroundStyle(valueColor)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var actionsSection: some View {
        VStack(spacing: ZDRSpacing.sm) {
            Button(action: handleOpenUpdateURL) {
                Text("Update ZDR.sh")
                    .font(ZDRTypography.control.weight(.semibold))
                    .foregroundStyle(ZDRColor.primaryActionInk)
                    .padding(.horizontal, ZDRSpacing.lg)
                    .frame(maxWidth: .infinity, minHeight: 50)
                    .background(ZDRColor.primaryActionFill, in: Capsule())
                    .contentShape(Capsule())
            }
            .buttonStyle(ZDRPressScaleButtonStyle())
            .accessibilityIdentifier("updateGate.updateButton")

            Button {
                selectionHapticTick += 1
                Task { await coordinator.checkForAppUpdates(force: true) }
            } label: {
                HStack(spacing: ZDRSpacing.xs) {
                    if coordinator.isCheckingForUpdates {
                        ProgressView()
                            .controlSize(.small)
                            .tint(ZDRColor.inkPrimary)
                            .accessibilityHidden(true)
                    }
                    Text(coordinator.isCheckingForUpdates ? "Checking for updates" : "Check again")
                        .font(ZDRTypography.control)
                        .foregroundStyle(ZDRColor.inkPrimary)
                }
                .padding(.horizontal, ZDRSpacing.lg)
                .frame(maxWidth: .infinity, minHeight: ZDRSpacing.minTouchTarget)
                .background(ZDRColor.surface, in: Capsule())
                .zdrHairlineBorder(in: Capsule(), color: ZDRColor.hairlineStrong)
                .contentShape(Capsule())
            }
            .buttonStyle(ZDRPressScaleButtonStyle())
            .disabled(coordinator.isCheckingForUpdates)
            .opacity(coordinator.isCheckingForUpdates ? 0.65 : 1.0)
            .accessibilityIdentifier("updateGate.recheckButton")

            Button(role: .destructive) {
                selectionHapticTick += 1
                showBurnConfirmation = true
            } label: {
                HStack(spacing: ZDRSpacing.xs) {
                    Image(systemName: "flame")
                        .font(.subheadline.weight(.medium))
                        .accessibilityHidden(true)
                    Text("Burn local data")
                        .font(ZDRTypography.metadata.weight(.medium))
                }
                .foregroundStyle(ZDRColor.dangerText)
                .padding(.horizontal, ZDRSpacing.md)
                .frame(minHeight: ZDRSpacing.minTouchTarget)
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .padding(.top, ZDRSpacing.xs)
            .accessibilityIdentifier("updateGate.burnButton")

            Text("Local data on this device remains under your control and can be erased at any time.")
                .font(.footnote)
                .foregroundStyle(ZDRColor.inkTertiary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
