import SwiftUI
import ZDRCrypto
import ZDRDesignSystem
import ZDRProtocol

/// Screen 6: Handcrafted 5-Section Curated Settings Experience.
/// Uses custom hairline-grouped surfaces on `ZDRColor.rail`, uniform icon badges,
/// inline segmented appearance switching, biometric safety gates, and App Store legal links.
struct SettingsSheetView: View {
    @Bindable var coordinator: HarnessCoordinator

    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.openURL) private var openURL
    @Environment(\.zdrHapticsEnabled) private var hapticsEnabled

    private enum SettingsAuthModal: Identifiable {
        case deviceLogin
        case apiKey

        var id: String {
            switch self {
            case .deviceLogin: return "deviceLogin"
            case .apiKey: return "apiKey"
            }
        }
    }

    @State private var showBurnLocalConfirmation = false
    @State private var activeAuthModal: SettingsAuthModal?
    @State private var securityAuthError: String?
    @State private var isAuthenticatingToggle = false
    @State private var burnHapticTick = 0
    @State private var selectionHapticTick = 0

    private let biometricGate = BiometricApprovalGate()

    private var appShortVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.1.0"
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: ZDRSpacing.xl) {
                    accountAndModelSection
                    pairedDevicesSection
                    privacyAndSecuritySection
                    appearanceAndFeelSection
                    aboutAndLegalSection

                    Text("zdr.sh · Version \(appShortVersion)")
                        .font(ZDRTypography.micro.monospacedDigit())
                        .foregroundStyle(ZDRColor.inkTertiary)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.top, ZDRSpacing.xxs)
                        .padding(.bottom, ZDRSpacing.lg)
                }
                .padding(.horizontal, ZDRSpacing.screenMargin)
                .padding(.top, ZDRSpacing.md)
            }
            .background(ZDRColor.rail)
            .zdrSoftScrollEdge()
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                    }
                    .accessibilityLabel(Text("Close"))
                }
            }
            .confirmationDialog(
                "Erase all local data on this iPhone?",
                isPresented: $showBurnLocalConfirmation,
                titleVisibility: .visible
            ) {
                Button("Burn all local data", role: .destructive) {
                    burnHapticTick += 1
                    Task { await coordinator.burnAllSessions() }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("This permanently erases all locally stored conversations and memory buffers.")
            }
            .sheet(item: $activeAuthModal) { modal in
                switch modal {
                case .deviceLogin:
                    DeviceLoginSheetView(coordinator: coordinator)
                case .apiKey:
                    ManualAPIKeySheetView(coordinator: coordinator)
                }
            }
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .sensoryFeedback(trigger: burnHapticTick) {
            hapticsEnabled ? .impact(weight: .heavy, intensity: 0.78) : nil
        }
        .sensoryFeedback(trigger: selectionHapticTick) {
            hapticsEnabled ? .selection : nil
        }
    }

    // MARK: - Section 1: Account & Model

    private var accountAndModelSection: some View {
        VStack(alignment: .leading, spacing: ZDRSpacing.xs) {
            Text("Account and model")
                .font(ZDRTypography.metadata.weight(.medium))
                .foregroundStyle(ZDRColor.inkSecondary)
                .padding(.leading, ZDRSpacing.xxs)
                .accessibilityAddTraits(.isHeader)

            ZDRGroupedCard {
                switch coordinator.cloudAuthState {
                case .signedIn(let email, let accountName, _):
                    let seed = accountName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        || accountName.lowercased() == "zdr.sh"
                        ? email
                        : accountName
                    if dynamicTypeSize.isAccessibilitySize {
                        VStack(alignment: .leading, spacing: ZDRSpacing.sm) {
                            ZDRMonogramAvatar(text: seed, size: 48)
                            Text(email)
                                .font(.body.weight(.semibold))
                                .foregroundStyle(ZDRColor.inkPrimary)
                                .lineLimit(2)
                                .fixedSize(horizontal: false, vertical: true)
                            StatusPillBadge(
                                systemImage: "lock.shield.fill",
                                label: "Zero retention active",
                                tone: .positive
                            )
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(14)
                    } else {
                        HStack(spacing: ZDRSpacing.sm) {
                            ZDRMonogramAvatar(text: seed, size: 48)

                            VStack(alignment: .leading, spacing: 6) {
                                Text(email)
                                    .font(.body.weight(.semibold))
                                    .foregroundStyle(ZDRColor.inkPrimary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)

                                StatusPillBadge(
                                    systemImage: "lock.shield.fill",
                                    label: "Zero retention active",
                                    tone: .positive
                                )
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .padding(14)
                    }

                case .authorizing(let userCode, _, _):
                    VStack(alignment: .leading, spacing: ZDRSpacing.sm) {
                        HStack(spacing: ZDRSpacing.sm) {
                            ZDRSettingIcon(systemImage: "person.badge.clock", size: 44, cornerRadius: 22)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Waiting for browser confirmation")
                                    .font(ZDRTypography.listTitle)
                                    .foregroundStyle(ZDRColor.inkPrimary)
                                Text("Code: \(userCode)")
                                    .font(ZDRTypography.metadata.monospaced())
                                    .foregroundStyle(ZDRColor.inkSecondary)
                            }
                            Spacer(minLength: ZDRSpacing.xs)
                            ProgressView()
                                .tint(ZDRColor.inkSecondary)
                        }

                        Button {
                            selectionHapticTick += 1
                            coordinator.cancelCloudDeviceLogin()
                        } label: {
                            Text("Cancel sign-in")
                                .font(ZDRTypography.control)
                                .foregroundStyle(ZDRColor.dangerText)
                                .frame(maxWidth: .infinity, minHeight: 44)
                                .background(ZDRColor.dangerTint, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                                .zdrHairlineBorder(
                                    in: RoundedRectangle(cornerRadius: 12, style: .continuous),
                                    color: ZDRColor.danger.opacity(0.28),
                                    strongColor: ZDRColor.danger
                                )
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(14)

                case .signedOut:
                    VStack(alignment: .leading, spacing: ZDRSpacing.sm) {
                        HStack(spacing: ZDRSpacing.sm) {
                            ZDRSettingIcon(systemImage: "cloud", size: 48, cornerRadius: 24)

                            VStack(alignment: .leading, spacing: 2) {
                                Text("ZDR Cloud")
                                    .font(.body.weight(.semibold))
                                    .foregroundStyle(ZDRColor.inkPrimary)
                                Text("Sign in for zero-retention cloud chat")
                                    .font(ZDRTypography.metadata)
                                    .foregroundStyle(ZDRColor.inkSecondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }

                        HStack(spacing: ZDRSpacing.xs) {
                            Button {
                                selectionHapticTick += 1
                                activeAuthModal = .deviceLogin
                            } label: {
                                Text("Sign in")
                                    .font(ZDRTypography.control)
                                    .foregroundStyle(ZDRColor.primaryActionInk)
                                    .frame(maxWidth: .infinity, minHeight: 44)
                                    .background(ZDRColor.primaryActionFill, in: Capsule())
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("settings.signInButton")

                            Button {
                                selectionHapticTick += 1
                                activeAuthModal = .apiKey
                            } label: {
                                Text("Enter API key")
                                    .font(ZDRTypography.control)
                                    .foregroundStyle(ZDRColor.inkPrimary)
                                    .frame(maxWidth: .infinity, minHeight: 44)
                                    .background(ZDRColor.surfaceElevated, in: Capsule())
                                    .zdrHairlineBorder(in: Capsule())
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("settings.apiKeyButton")
                        }
                    }
                    .padding(14)
                }
            }

            ZDRGroupedCard {
                NavigationLink {
                    CloudModelPickerView(coordinator: coordinator)
                } label: {
                    settingsValueRowLayout(
                        icon: "cpu",
                        title: "Default model",
                        subtitle: modelEffortSubtitle,
                        value: coordinator.activeModelDisplayName,
                        indicatorSymbol: "chevron.right"
                    )
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("settings.defaultModelRow")
            }
            .padding(.top, 2)
        }
    }

    private var modelEffortSubtitle: String {
        let supported = coordinator.activeModelSupportedReasoningEfforts
        if !supported.isEmpty {
            let effective = coordinator.effectiveCloudReasoningEffort(for: coordinator.selectedModelID)
            return "Reasoning: \(effective.displayName)"
        }
        return "Zero retention on every route"
    }

    // MARK: - Section 2: Paired Devices

    private var pairedDevicesSection: some View {
        ZDRGroupedSection("Paired devices") {
            ForEach(Array(coordinator.pairedHarnesses.enumerated()), id: \.element.id) { index, harness in
                if index > 0 {
                    ZDRHairlineDivider(leadingInset: 54)
                }

                NavigationLink {
                    PairedDeviceDetailView(coordinator: coordinator, harnessID: harness.id)
                } label: {
                    settingsRowLayout(
                        icon: harness.kind == .desktop ? "desktopcomputer" : "terminal",
                        iconTone: harness.isOnline ? .positive : .neutral,
                        title: harness.displayName,
                        subtitle: harness.connectionLabel,
                        subtitleColor: harness.isOnline ? ZDRColor.positive : ZDRColor.inkSecondary
                    ) {
                        Image(systemName: "chevron.right")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(ZDRColor.inkTertiary)
                            .accessibilityHidden(true)
                    }
                }
                .buttonStyle(.plain)
                .contextMenu {
                    Button(role: .destructive) {
                        Task { await coordinator.revokePairedHarness(id: harness.id) }
                    } label: {
                        Label("Revoke device", systemImage: "trash")
                    }
                }
            }

            if !coordinator.pairedHarnesses.isEmpty {
                ZDRHairlineDivider(leadingInset: 54)
            }

            Button {
                selectionHapticTick += 1
                coordinator.beginPairingSheet()
            } label: {
                settingsRowLayout(
                    icon: "qrcode.viewfinder",
                    title: "Pair new device",
                    subtitle: "Connect a Mac or Linux terminal"
                ) {
                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(ZDRColor.inkTertiary)
                        .accessibilityHidden(true)
                }
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("settings.pairNewDeviceButton")
        }
    }

    // MARK: - Section 3: Privacy & Security

    private var privacyAndSecuritySection: some View {
        ZDRGroupedSection("Privacy and security") {
            // Session history mode
            Menu {
                ForEach(SessionHistoryPolicy.allCases, id: \.self) { policy in
                    Button {
                        selectionHapticTick += 1
                        coordinator.historyPolicy = policy
                    } label: {
                        if coordinator.historyPolicy == policy {
                            Label(policy.displayName, systemImage: "checkmark")
                        } else {
                            Text(policy.displayName)
                        }
                    }
                }
            } label: {
                settingsValueRowLayout(
                    icon: "clock.arrow.circlepath",
                    title: "Session history",
                    subtitle: coordinator.historyPolicy.postureSummary,
                    value: coordinator.historyPolicy.displayName,
                    indicatorSymbol: "chevron.up.chevron.down"
                )
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("settings.historyPolicyPicker")

            ZDRHairlineDivider(leadingInset: 54)

            // Lock with Face ID (preserves F-07 biometric gate when disabling)
            settingsToggleRow(
                icon: "faceid",
                title: "Lock with Face ID",
                subtitle: "Require Face ID when reopening",
                isOn: Binding(
                    get: { coordinator.lockWithFaceID },
                    set: { newValue in
                        if newValue {
                            securityAuthError = nil
                            coordinator.lockWithFaceID = true
                        } else {
                            Task {
                                await confirmDisableBiometricSetting(
                                    reason: "Confirm disabling Face ID app lock."
                                ) {
                                    coordinator.lockWithFaceID = false
                                }
                            }
                        }
                    }
                ),
                disabled: isAuthenticatingToggle
            )

            ZDRHairlineDivider(leadingInset: 54)

            // Face ID for high-risk approvals (preserves F-07 biometric gate when disabling)
            settingsToggleRow(
                icon: "checkmark.shield",
                title: "Approve with Face ID",
                subtitle: "Verify destructive remote commands",
                isOn: Binding(
                    get: { coordinator.requireBiometricsForHighRisk },
                    set: { newValue in
                        if newValue {
                            securityAuthError = nil
                            coordinator.requireBiometricsForHighRisk = true
                        } else {
                            Task {
                                await confirmDisableBiometricSetting(
                                    reason: "Confirm disabling Face ID for high-risk approvals."
                                ) {
                                    coordinator.requireBiometricsForHighRisk = false
                                }
                            }
                        }
                    }
                ),
                disabled: isAuthenticatingToggle
            )

            if let securityAuthError, !securityAuthError.isEmpty {
                ZDRHairlineDivider(leadingInset: 54)
                Text(securityAuthError)
                    .font(ZDRTypography.micro)
                    .foregroundStyle(ZDRColor.dangerText)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 54)
                    .padding(.trailing, 14)
                    .padding(.vertical, 10)
            }

            ZDRHairlineDivider(leadingInset: 54)

            // Private keyboard input
            settingsToggleRow(
                icon: "keyboard",
                title: "Private keyboard input",
                subtitle: "Disable predictive keyboard learning",
                isOn: $coordinator.disableKeyboardLearning
            )

            ZDRHairlineDivider(leadingInset: 54)

            // Burn all local data
            Button(role: .destructive) {
                selectionHapticTick += 1
                showBurnLocalConfirmation = true
            } label: {
                settingsRowLayout(
                    icon: "flame",
                    iconTone: .danger,
                    title: "Burn all local data",
                    titleColor: ZDRColor.dangerText,
                    subtitle: "Erase local sessions and memory buffers"
                ) {
                    EmptyView()
                }
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("settings.burnAllDataButton")
        }
    }

    // MARK: - Section 4: Appearance & Feel

    private var appearanceAndFeelSection: some View {
        ZDRGroupedSection("Appearance and feel") {
            VStack(alignment: .leading, spacing: ZDRSpacing.sm) {
                HStack(spacing: 10) {
                    ZDRSettingIcon(systemImage: "circle.lefthalf.filled")
                    Text("Appearance")
                        .font(ZDRTypography.listTitle)
                        .foregroundStyle(ZDRColor.inkPrimary)
                }

                Picker("Appearance", selection: $coordinator.appearance) {
                    ForEach(AppAppearancePreference.allCases, id: \.self) { pref in
                        Text(pref.displayName).tag(pref)
                    }
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("settings.appearancePicker")
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)

            ZDRHairlineDivider(leadingInset: 54)

            settingsToggleRow(
                icon: "waveform",
                title: "Haptic feedback",
                subtitle: "Tactile cues for actions and approvals",
                isOn: $coordinator.hapticsEnabled
            )
        }
    }

    // MARK: - Section 5: About & Legal (App Store Guidelines 5.1.1 & 5.1.1(v))

    private var aboutAndLegalSection: some View {
        ZDRGroupedSection("About and legal") {
            legalLinkRow(
                icon: "hand.raised",
                title: "Privacy policy",
                urlString: "https://zdr.sh/privacy"
            )

            ZDRHairlineDivider(leadingInset: 54)

            legalLinkRow(
                icon: "doc.text",
                title: "Terms of service",
                urlString: "https://zdr.sh/terms"
            )

            ZDRHairlineDivider(leadingInset: 54)

            legalLinkRow(
                icon: "questionmark.circle",
                title: "Support",
                urlString: "https://zdr.sh"
            )

            if coordinator.isCloudSignedIn {
                ZDRHairlineDivider(leadingInset: 54)

                legalLinkRow(
                    icon: "person.crop.circle",
                    title: "Manage or delete account",
                    urlString: "https://zdr.sh/app/settings"
                )

                ZDRHairlineDivider(leadingInset: 54)

                Button(role: .destructive) {
                    selectionHapticTick += 1
                    Task { await coordinator.signOutCloud() }
                } label: {
                    settingsRowLayout(
                        icon: "rectangle.portrait.and.arrow.right",
                        iconTone: .danger,
                        title: "Sign out",
                        titleColor: ZDRColor.dangerText
                    ) {
                        EmptyView()
                    }
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("settings.signOutButton")
            }
        }
    }

    // MARK: - Precision Row Builders (54 pt Text Leading Margin)

    private func settingsValueRowLayout(
        icon: String,
        title: String,
        subtitle: String? = nil,
        value: String,
        indicatorSymbol: String
    ) -> some View {
        HStack(spacing: 10) {
            ZDRSettingIcon(systemImage: icon)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(ZDRTypography.listTitle)
                    .foregroundStyle(ZDRColor.inkPrimary)
                    .fixedSize(horizontal: false, vertical: true)

                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(ZDRTypography.micro)
                        .foregroundStyle(ZDRColor.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if dynamicTypeSize.isAccessibilitySize {
                    Text(value)
                        .font(ZDRTypography.metadata.weight(.medium))
                        .foregroundStyle(ZDRColor.inkPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: 5) {
                if !dynamicTypeSize.isAccessibilitySize {
                    Text(value)
                        .font(ZDRTypography.metadata)
                        .foregroundStyle(ZDRColor.inkSecondary)
                        .lineLimit(1)
                }
                Image(systemName: indicatorSymbol)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(ZDRColor.inkTertiary)
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .frame(minHeight: 52)
        .contentShape(Rectangle())
    }

    private func settingsRowLayout<Trailing: View>(
        icon: String,
        iconTone: ZDRStatusTone = .neutral,
        title: String,
        titleColor: Color = ZDRColor.inkPrimary,
        subtitle: String? = nil,
        subtitleColor: Color = ZDRColor.inkSecondary,
        @ViewBuilder trailing: () -> Trailing
    ) -> some View {
        HStack(spacing: 10) {
            ZDRSettingIcon(systemImage: icon, tone: iconTone)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(ZDRTypography.listTitle)
                    .foregroundStyle(titleColor)
                    .fixedSize(horizontal: false, vertical: true)

                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(ZDRTypography.micro)
                        .foregroundStyle(subtitleColor)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            trailing()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .frame(minHeight: 52)
        .contentShape(Rectangle())
    }

    private func settingsToggleRow(
        icon: String,
        title: String,
        subtitle: String? = nil,
        isOn: Binding<Bool>,
        disabled: Bool = false
    ) -> some View {
        HStack(spacing: 10) {
            ZDRSettingIcon(systemImage: icon)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(ZDRTypography.listTitle)
                    .foregroundStyle(ZDRColor.inkPrimary)
                    .fixedSize(horizontal: false, vertical: true)

                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(ZDRTypography.micro)
                        .foregroundStyle(ZDRColor.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Toggle(title, isOn: isOn)
                .labelsHidden()
                .tint(ZDRColor.positive)
                .disabled(disabled)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(minHeight: 52)
    }

    private func legalLinkRow(icon: String, title: String, urlString: String) -> some View {
        Button {
            selectionHapticTick += 1
            if let validated = SafeURLValidator.validateExternalLink(urlString) {
                openURL(validated.url)
            }
        } label: {
            settingsRowLayout(icon: icon, title: title) {
                Image(systemName: "arrow.up.right")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(ZDRColor.inkTertiary)
                    .accessibilityHidden(true)
            }
        }
        .buttonStyle(.plain)
    }

    @MainActor
    private func confirmDisableBiometricSetting(
        reason: String,
        applyDisable: @MainActor () -> Void
    ) async {
        guard !isAuthenticatingToggle else { return }
        isAuthenticatingToggle = true
        securityAuthError = nil
        defer { isAuthenticatingToggle = false }

        do {
            let confirmed = try await biometricGate.confirmHighRiskApproval(reason: reason)
            if confirmed {
                applyDisable()
            }
        } catch {
            securityAuthError = error.localizedDescription
        }
    }
}

// MARK: - Paired Device Detail & Revocation

struct PairedDeviceDetailView: View {
    @Bindable var coordinator: HarnessCoordinator
    let harnessID: String

    @Environment(\.dismiss) private var dismiss
    @State private var showRevokeConfirmation = false

    private var harness: PairedHarnessStatus? {
        coordinator.pairedHarnesses.first(where: { $0.id == harnessID })
    }

    var body: some View {
        ScrollView {
            if let harness {
                VStack(alignment: .leading, spacing: ZDRSpacing.xl) {
                    ZDRGroupedSection("Device") {
                        detailRow(label: "Name") {
                            Text(harness.displayName)
                                .font(ZDRTypography.metadata)
                                .foregroundStyle(ZDRColor.inkPrimary)
                        }

                        ZDRHairlineDivider(leadingInset: 14)

                        detailRow(label: "Status") {
                            StatusPillBadge(
                                systemImage: harness.isOnline ? "lock.shield.fill" : "wifi.slash",
                                label: harness.connectionLabel,
                                tone: harness.isOnline ? .positive : .neutral
                            )
                        }

                        if let location = harness.locationLine {
                            ZDRHairlineDivider(leadingInset: 14)
                            detailRow(label: "Workspace") {
                                Text(location)
                                    .font(ZDRTypography.metadata.monospaced())
                                    .foregroundStyle(ZDRColor.inkSecondary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                        }

                        if let lastSeen = harness.lastSeenAt {
                            ZDRHairlineDivider(leadingInset: 14)
                            detailRow(label: "Last seen") {
                                Text(lastSeen, style: .relative)
                                    .font(ZDRTypography.metadata.monospacedDigit())
                                    .foregroundStyle(ZDRColor.inkSecondary)
                            }
                        }
                    }

                    ZDRGroupedSection("Connection") {
                        VStack(alignment: .leading, spacing: ZDRSpacing.sm) {
                            Text("Connection preference")
                                .font(ZDRTypography.listTitle)
                                .foregroundStyle(ZDRColor.inkPrimary)

                            Picker(
                                "Preference",
                                selection: Binding(
                                    get: { harness.connectionPreference },
                                    set: { coordinator.setConnectionPreference($0, forHarnessID: harness.id) }
                                )
                            ) {
                                ForEach(RemoteConnectionPreference.allCases, id: \.self) { pref in
                                    Text(pref.displayName).tag(pref)
                                }
                            }
                            .pickerStyle(.segmented)
                        }
                        .padding(14)
                    }

                    ZDRGroupedSection(
                        footer: "Revoking removes this device from your iPhone and terminates its remote access immediately."
                    ) {
                        Button(role: .destructive) {
                            showRevokeConfirmation = true
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: "trash")
                                    .font(.subheadline.weight(.medium))
                                Text("Revoke device")
                                    .font(ZDRTypography.control)
                            }
                            .foregroundStyle(ZDRColor.dangerText)
                            .frame(maxWidth: .infinity, minHeight: 50)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, ZDRSpacing.screenMargin)
                .padding(.top, ZDRSpacing.md)
                .padding(.bottom, ZDRSpacing.xl)
            }
        }
        .background(ZDRColor.rail)
        .zdrSoftScrollEdge()
        .navigationTitle(harness?.displayName ?? "Device")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog(
            "Revoke access for \(harness?.displayName ?? "this device")?",
            isPresented: $showRevokeConfirmation,
            titleVisibility: .visible
        ) {
            Button("Revoke device", role: .destructive) {
                Task {
                    await coordinator.revokePairedHarness(id: harnessID)
                    dismiss()
                }
            }
            Button("Cancel", role: .cancel) {}
        }
    }

    private func detailRow<Value: View>(label: String, @ViewBuilder value: () -> Value) -> some View {
        HStack(spacing: ZDRSpacing.sm) {
            Text(label)
                .font(ZDRTypography.listTitle)
                .foregroundStyle(ZDRColor.inkPrimary)
            Spacer(minLength: ZDRSpacing.xs)
            value()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(minHeight: 48)
    }
}

// MARK: - Curated Model & Reasoning Picker

struct CloudModelPickerView: View {
    @Bindable var coordinator: HarnessCoordinator

    @Environment(\.dismiss) private var dismiss
    @Environment(\.zdrHapticsEnabled) private var hapticsEnabled
    @State private var selectionHapticTick = 0

    private var chatModels: [ZdrModelInfo] {
        coordinator.models.filter { !$0.isEmbedding }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: ZDRSpacing.xl) {
                let supportedEfforts = coordinator.activeModelSupportedReasoningEfforts
                if !supportedEfforts.isEmpty {
                    ZDRGroupedSection(
                        "Reasoning effort",
                        footer: "Controls how much time the model spends thinking before answering."
                    ) {
                        VStack(alignment: .leading, spacing: ZDRSpacing.xs) {
                            Picker(
                                "Reasoning effort",
                                selection: Binding(
                                    get: { coordinator.effectiveCloudReasoningEffort(for: coordinator.selectedModelID) },
                                    set: { newEffort in
                                        selectionHapticTick += 1
                                        Task { await coordinator.setReasoningEffort(newEffort) }
                                    }
                                )
                            ) {
                                ForEach(supportedEfforts, id: \.self) { effort in
                                    Text(effort.displayName).tag(effort)
                                }
                            }
                            .pickerStyle(.segmented)
                        }
                        .padding(14)
                    }
                }

                ZDRGroupedSection(
                    "ZDR Cloud models",
                    footer: "Every route enforces zero data retention unconditionally."
                ) {
                    ForEach(Array(chatModels.enumerated()), id: \.element.id) { index, model in
                        if index > 0 {
                            ZDRHairlineDivider(leadingInset: 14)
                        }
                        modelRow(model)
                    }
                }
            }
            .padding(.horizontal, ZDRSpacing.screenMargin)
            .padding(.top, ZDRSpacing.md)
            .padding(.bottom, ZDRSpacing.xl)
        }
        .background(ZDRColor.rail)
        .zdrSoftScrollEdge()
        .navigationTitle("Models")
        .navigationBarTitleDisplayMode(.inline)
        .sensoryFeedback(trigger: selectionHapticTick) {
            hapticsEnabled ? .selection : nil
        }
    }

    private func modelRow(_ model: ZdrModelInfo) -> some View {
        let isSelected = model.id == coordinator.selectedModelID
        let contextLabel = Self.compactContextLabel(model.contextWindow)
        let supportsReasoning = !model.supportedReasoningEfforts.isEmpty

        return Button {
            selectionHapticTick += 1
            Task { await coordinator.selectModel(model.id) }
            dismiss()
        } label: {
            HStack(alignment: .center, spacing: ZDRSpacing.sm) {
                VStack(alignment: .leading, spacing: 5) {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 6) {
                            Text(model.displayName)
                                .font(ZDRTypography.listTitle)
                                .foregroundStyle(ZDRColor.inkPrimary)
                                .lineLimit(1)
                            ZDRMicroBadge(contextLabel)
                            if supportsReasoning {
                                ZDRMicroBadge("Reasoning", tone: .positive)
                            }
                        }

                        VStack(alignment: .leading, spacing: 4) {
                            Text(model.displayName)
                                .font(ZDRTypography.listTitle)
                                .foregroundStyle(ZDRColor.inkPrimary)
                                .fixedSize(horizontal: false, vertical: true)
                            HStack(spacing: 6) {
                                ZDRMicroBadge(contextLabel)
                                if supportsReasoning {
                                    ZDRMicroBadge("Reasoning", tone: .positive)
                                }
                            }
                        }
                    }

                    Text(model.routeDescription)
                        .font(ZDRTypography.metadata)
                        .foregroundStyle(ZDRColor.inkSecondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(ZDRColor.inkPrimary)
                        .accessibilityLabel(Text("Selected"))
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .frame(minHeight: 62)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    static func compactContextLabel(_ tokens: UInt64) -> String {
        if tokens >= 1_000_000 {
            let millions = Double(tokens) / 1_048_576.0
            let rounded = (millions * 10).rounded() / 10
            if abs(rounded - rounded.rounded()) < 0.05 {
                return "\(Int(rounded.rounded()))M"
            }
            return String(format: "%.1fM", rounded)
        }
        let kTokens = max(1, tokens / 1000)
        return "\(kTokens)k"
    }
}
