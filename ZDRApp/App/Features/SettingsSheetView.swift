import LocalAuthentication
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif
import ZDRCrypto
import ZDRDesignSystem
import ZDRProtocol

/// Screen 6: Authentic Native iOS Settings Experience.
/// Uses native `List(.insetGrouped)` with adaptive elevation, borderless SF Symbols,
/// single-line scannable rows, plain-English section footers, and biometric safety gates.
struct SettingsSheetView: View {
    @Bindable var coordinator: HarnessCoordinator

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.zdrHapticsEnabled) private var hapticsEnabled

    @ScaledMetric(relativeTo: .body) private var iconColumnWidth: CGFloat = 24

    enum SettingsAuthModal: String, Identifiable {
        case deviceLogin
        case apiKey
        case adminSignIn

        var id: String { rawValue }
    }

    @State private var showBurnLocalConfirmation = false
    @State private var showSignOutConfirmation = false
    @State private var harnessPendingRevoke: PairedHarnessStatus?
    @State private var pendingHistoryPolicyDowngrade: SessionHistoryPolicy?
    @State private var didCheckUpdatesUpToDate = false
    @State private var activeAuthModal: SettingsAuthModal?
    @State private var securityAuthError: String?
    @State private var isAuthenticatingToggle = false
    @State private var biometricAuthTask: Task<Void, Never>?
    @State private var availableVoiceLanguages: [ZDRVoiceLanguageOption] = []
    @State private var systemLiveActivitiesEnabled: Bool
    @State private var burnHapticTick = 0
    @State private var selectionHapticTick = 0

    private let biometricGate: any BiometricAuthenticating
    private let canEvaluateDeviceAuthentication: @MainActor () -> Bool
    private let areSystemLiveActivitiesEnabledProvider: @MainActor () -> Bool
    private let onRequestSheetTransition: ((ActiveCoordinatorSheet) -> Void)?

    init(
        coordinator: HarnessCoordinator,
        biometricGate: any BiometricAuthenticating = BiometricApprovalGate(),
        initialSecurityAuthError: String? = nil,
        initialDidCheckUpdatesUpToDate: Bool = false,
        initialAvailableVoiceLanguages: [ZDRVoiceLanguageOption] = [],
        initialHarnessPendingRevoke: PairedHarnessStatus? = nil,
        initialPendingHistoryPolicyDowngrade: SessionHistoryPolicy? = nil,
        canEvaluateDeviceAuthentication: @escaping @MainActor () -> Bool = {
            LAContext().canEvaluatePolicy(.deviceOwnerAuthentication, error: nil)
        },
        areSystemLiveActivitiesEnabledProvider: @escaping @MainActor () -> Bool = {
            SystemZDRLiveActivityDriver().areActivitiesEnabled
        },
        onRequestSheetTransition: ((ActiveCoordinatorSheet) -> Void)? = nil
    ) {
        self.coordinator = coordinator
        self.biometricGate = biometricGate
        self.canEvaluateDeviceAuthentication = canEvaluateDeviceAuthentication
        self.areSystemLiveActivitiesEnabledProvider = areSystemLiveActivitiesEnabledProvider
        self.onRequestSheetTransition = onRequestSheetTransition
        _securityAuthError = State(initialValue: initialSecurityAuthError)
        _didCheckUpdatesUpToDate = State(initialValue: initialDidCheckUpdatesUpToDate)
        _availableVoiceLanguages = State(initialValue: initialAvailableVoiceLanguages)
        _harnessPendingRevoke = State(initialValue: initialHarnessPendingRevoke)
        _pendingHistoryPolicyDowngrade = State(initialValue: initialPendingHistoryPolicyDowngrade)
        _systemLiveActivitiesEnabled = State(initialValue: areSystemLiveActivitiesEnabledProvider())
    }

    private var appShortVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.1.0"
    }

    private var groupedListBackground: Color {
        colorScheme == .dark ? ZDRColor.canvas : ZDRColor.rail
    }

    private var groupedRowBackground: Color {
        colorScheme == .dark ? ZDRColor.surfaceElevated : ZDRColor.surface
    }

    private var iconSeparatorInset: CGFloat {
        iconColumnWidth + ZDRSpacing.sm
    }

    var body: some View {
        NavigationStack {
            List {
                accountAndModelSection
                productNavigationSection
                pairedDevicesSection
                privacyAndSecuritySection
                voiceAndDictationSection
                notificationsSection
                appearanceSection
                aboutSection
            }
            .listStyle(.insetGrouped)
            .listSectionSpacing(ZDRSpacing.lg)
            .scrollContentBackground(.hidden)
            .background(groupedListBackground)
            .zdrSoftScrollEdge()
            .refreshable(action: performPullToRefresh)
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(action: dismiss.callAsFunction) {
                        Image(systemName: "xmark")
                    }
                    .accessibilityLabel(Text("Close"))
                }
            }
            .confirmationDialog(
                "Erase all local data on this device?",
                isPresented: $showBurnLocalConfirmation,
                titleVisibility: .visible
            ) {
                Button("Burn all local data", role: .destructive, action: performConfirmBurnLocalData)
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("This permanently erases all locally stored conversations and memory buffers.")
            }
            .confirmationDialog(
                "Sign out of ZDR.sh?",
                isPresented: $showSignOutConfirmation,
                titleVisibility: .visible
            ) {
                Button("Sign out", role: .destructive, action: performConfirmSignOut)
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("This device forgets the account key until you sign in again.")
            }
            .confirmationDialog(
                "Revoke access for \(harnessPendingRevoke?.displayName ?? "this device")?",
                isPresented: Binding(
                    get: { harnessPendingRevoke != nil },
                    set: { if !$0 { harnessPendingRevoke = nil } }
                ),
                titleVisibility: .visible
            ) {
                Button("Revoke device", role: .destructive, action: performConfirmRevokeHarness)
                Button("Cancel", role: .cancel, action: performCancelRevokeHarness)
            } message: {
                Text("Revoking removes this paired computer from this device and ends its remote access immediately.")
            }
            .confirmationDialog(
                historyDowngradeDialogTitle,
                isPresented: Binding(
                    get: { pendingHistoryPolicyDowngrade != nil },
                    set: { if !$0 { pendingHistoryPolicyDowngrade = nil } }
                ),
                titleVisibility: .visible
            ) {
                if let targetPolicy = pendingHistoryPolicyDowngrade {
                    Button(historyDowngradeConfirmLabel(for: targetPolicy), role: .destructive) { performConfirmHistoryDowngrade(targetPolicy) }
                }
                Button("Cancel", role: .cancel, action: performCancelHistoryDowngrade)
            } message: {
                Text(historyDowngradeDialogMessage)
            }
            .sheet(item: $activeAuthModal, content: authModalSheetView)
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .task {
            async let vaultCheck: Void = coordinator.refreshVaultProtectionStatus()
            async let notificationCheck: Void = coordinator.refreshNotificationAuthorizationStatus()
            async let voiceLanguages = ZDRVoiceLanguageCatalog.loadAvailableOnDeviceOptionsAsync()
            let loadedLanguages = await voiceLanguages
            _ = await (vaultCheck, notificationCheck)
            guard !Task.isCancelled else { return }
            availableVoiceLanguages = loadedLanguages.isEmpty ? coordinator.availableVoiceLanguages : loadedLanguages
        }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase == .active {
                systemLiveActivitiesEnabled = areSystemLiveActivitiesEnabledProvider()
                Task { await coordinator.refreshNotificationAuthorizationStatus() }
            }
        }
        .onChange(of: coordinator.appearance) { _, _ in
            selectionHapticTick += 1
        }
        .zdrSensoryFeedback(.impact(weight: .heavy, intensity: 0.78), trigger: burnHapticTick, enabled: hapticsEnabled)
        .zdrSensoryFeedback(.selection, trigger: selectionHapticTick, enabled: hapticsEnabled)
        .onDisappear {
            biometricAuthTask?.cancel()
            biometricAuthTask = nil
        }
    }

    // MARK: - Section 0: Product Navigation (Account, Usage, Agent)

    private var productNavigationSection: some View {
        Section {
            NavigationLink {
                AccountHubView(
                    coordinator: coordinator,
                    onOpenTargets: performOpenTargetsFromAccountHub
                )
            } label: {
                HStack(spacing: ZDRSpacing.sm) {
                    rowIcon("chart.bar")
                    Text("Account and usage")
                        .font(.body)
                        .foregroundStyle(ZDRColor.inkPrimary)
                }
            }
            .settingsIconSeparatorInset(iconSeparatorInset)
            .accessibilityIdentifier("settings.accountHubRow")

            NavigationLink {
                HostedAgentView(
                    store: coordinator.hostedAgentStore(),
                    onRequestSignIn: performOpenDeviceLoginModal,
                    disableKeyboardLearning: coordinator.disableKeyboardLearning,
                    isSignedInWithAccountKey: coordinator.isCloudSignedIn
                )
                .navigationTitle("Hosted agent")
                .navigationBarTitleDisplayMode(.inline)
            } label: {
                HStack(spacing: ZDRSpacing.sm) {
                    rowIcon("sparkles")
                    Text("Hosted agent")
                        .font(.body)
                        .foregroundStyle(ZDRColor.inkPrimary)
                }
            }
            .settingsIconSeparatorInset(iconSeparatorInset)
            .accessibilityIdentifier("settings.hostedAgentRow")

            if coordinator.isAdminAuthorized {
                NavigationLink {
                    AdminConsoleView(store: coordinator.adminStore())
                } label: {
                    HStack(spacing: ZDRSpacing.sm) {
                        rowIcon("shield.lefthalf.filled")
                        Text("Admin console")
                            .font(.body)
                            .foregroundStyle(ZDRColor.inkPrimary)
                    }
                }
                .settingsIconSeparatorInset(iconSeparatorInset)
                .accessibilityIdentifier("settings.adminConsoleRow")
            }
        } header: {
            sectionHeader("ZDR")
        }
        .listRowBackground(groupedRowBackground)
        .listRowSeparatorTint(ZDRColor.hairline)
    }

    // MARK: - Section 1: Account & Model (Headerless Apple-ID Style Hero Card)

    private var accountAndModelSection: some View {
        Section {
            switch coordinator.cloudAuthState {
            case .signedIn(let email, _, _):
                signedInHeroRow(email: email)

            case .authorizing(let userCode, _, _):
                authorizingHeroRow(userCode: userCode)

                Button(role: .destructive, action: performCancelDeviceLogin) {
                    HStack(spacing: ZDRSpacing.sm) {
                        rowIcon("xmark.circle", color: ZDRColor.danger)
                        Text("Cancel sign-in")
                            .font(.body)
                            .foregroundStyle(ZDRColor.dangerText)
                    }
                }
                .settingsIconSeparatorInset(iconSeparatorInset)

            case .signedOut:
                signedOutHeroRow

                Button(action: performOpenDeviceLoginModal) {
                    HStack(spacing: ZDRSpacing.sm) {
                        rowIcon("arrow.right.circle", color: ZDRColor.inkPrimary)
                        Text("Sign in with ZDR.sh")
                            .font(.body.weight(.medium))
                            .foregroundStyle(ZDRColor.inkPrimary)
                    }
                }
                .settingsIconSeparatorInset(iconSeparatorInset)
                .accessibilityIdentifier("settings.signInButton")

                Button(action: performOpenAPIKeyModal) {
                    HStack(spacing: ZDRSpacing.sm) {
                        rowIcon("key")
                        Text("Enter API key")
                            .font(.body)
                            .foregroundStyle(ZDRColor.inkPrimary)
                    }
                }
                .settingsIconSeparatorInset(iconSeparatorInset)
                .accessibilityIdentifier("settings.apiKeyButton")
            }

            NavigationLink {
                CloudModelPickerView(coordinator: coordinator)
            } label: {
                modelNavigationRowLabel
            }
            .settingsIconSeparatorInset(iconSeparatorInset)
            .accessibilityIdentifier("settings.defaultModelRow")

            let supportedEfforts = coordinator.activeModelSupportedReasoningEfforts
            if !supportedEfforts.isEmpty {
                reasoningPickerRow(supportedEfforts: supportedEfforts)
                    .settingsIconSeparatorInset(iconSeparatorInset)
            }
        }
        .listRowBackground(groupedRowBackground)
        .listRowSeparatorTint(ZDRColor.hairline)
    }

    private func signedInHeroRow(email: String) -> some View {
        let creditLabel = Self.formattedCreditBalance(coordinator.accountBalanceEur)

        return VStack(alignment: .leading, spacing: dynamicTypeSize.isAccessibilitySize ? ZDRSpacing.xxs : 2) {
            Text(email)
                .font(.headline)
                .foregroundStyle(ZDRColor.inkPrimary)
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
                .minimumScaleFactor(dynamicTypeSize.isAccessibilitySize ? 0.72 : 1.0)
                .allowsTightening(true)
                .truncationMode(.middle)
                .fixedSize(horizontal: false, vertical: dynamicTypeSize.isAccessibilitySize)

            if let creditLabel {
                if dynamicTypeSize.isAccessibilitySize {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Zero retention active")
                            .font(.footnote)
                            .foregroundStyle(ZDRColor.positive)
                        Text(creditLabel)
                            .font(.footnote.monospacedDigit())
                            .foregroundStyle(ZDRColor.inkSecondary)
                            .accessibilityIdentifier("settings.creditBalanceLabel")
                    }
                } else {
                    HStack(spacing: 5) {
                        Text("Zero retention active")
                            .foregroundStyle(ZDRColor.positive)
                            .lineLimit(1)
                        Text("·")
                            .foregroundStyle(ZDRColor.inkTertiary)
                            .accessibilityHidden(true)
                        Text(creditLabel)
                            .foregroundStyle(ZDRColor.inkSecondary)
                            .monospacedDigit()
                            .lineLimit(1)
                            .accessibilityIdentifier("settings.creditBalanceLabel")
                    }
                    .font(.footnote)
                }
            } else {
                Text("Zero retention active")
                    .font(.footnote)
                    .foregroundStyle(ZDRColor.positive)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("settings.accountHeroRow")
    }

    nonisolated static func formattedCreditBalance(_ balanceEur: Double?) -> String? {
        guard let balanceEur, balanceEur.isFinite else { return nil }
        let formatted = max(0, balanceEur).formatted(.currency(code: "EUR"))
        return "\(formatted) credit"
    }

    private func authorizingHeroRow(userCode: String) -> some View {
        HStack(spacing: ZDRSpacing.sm) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Waiting for browser confirmation")
                    .font(.headline)
                    .foregroundStyle(ZDRColor.inkPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                Text("Code: \(userCode)")
                    .font(.footnote.monospaced())
                    .foregroundStyle(ZDRColor.inkSecondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            ProgressView()
                .tint(ZDRColor.inkSecondary)
        }
        .padding(.vertical, 4)
    }

    private var signedOutHeroRow: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("ZDR Cloud")
                .font(.headline)
                .foregroundStyle(ZDRColor.inkPrimary)
            Text("Sign in for zero-retention chat")
                .font(.footnote)
                .foregroundStyle(ZDRColor.inkSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var modelNavigationRowLabel: some View {
        if dynamicTypeSize.isAccessibilitySize {
            HStack(alignment: .top, spacing: ZDRSpacing.sm) {
                rowIcon("cpu")
                    .padding(.top, 2)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Model")
                        .font(.body)
                        .foregroundStyle(ZDRColor.inkPrimary)
                    Text(coordinator.activeModelDisplayName)
                        .font(.subheadline)
                        .foregroundStyle(ZDRColor.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        } else {
            HStack(spacing: ZDRSpacing.xs) {
                HStack(spacing: ZDRSpacing.sm) {
                    rowIcon("cpu")
                    Text("Model")
                        .font(.body)
                        .foregroundStyle(ZDRColor.inkPrimary)
                        .lineLimit(1)
                }
                .layoutPriority(1)
                Spacer(minLength: 0)
                Text(coordinator.activeModelDisplayName)
                    .font(.subheadline)
                    .foregroundStyle(ZDRColor.inkSecondary)
                    .lineLimit(1)
            }
        }
    }

    @ViewBuilder
    internal func authModalSheetView(for modal: SettingsAuthModal) -> some View {
        switch modal {
        case .deviceLogin:
            DeviceLoginSheetView(coordinator: coordinator)
        case .apiKey:
            ManualAPIKeySheetView(coordinator: coordinator)
        case .adminSignIn:
            AdminConsoleSheetView(store: coordinator.adminStore())
        }
    }

    @ViewBuilder
    internal func reasoningEffortMenuContent(supportedEfforts: [ReasoningEffort], currentEffort: ReasoningEffort) -> some View {
        ForEach(supportedEfforts, id: \.self) { effort in
            Button {
                selectionHapticTick += 1
                Task { await coordinator.setReasoningEffort(effort) }
            } label: {
                if currentEffort == effort {
                    Label(effort.displayName, systemImage: "checkmark")
                } else {
                    Text(effort.displayName)
                }
            }
        }
    }

    private func reasoningPickerRow(supportedEfforts: [ReasoningEffort]) -> some View {
        let currentEffort = coordinator.effectiveCloudReasoningEffort(for: coordinator.selectedModelID)
        return Menu {
            reasoningEffortMenuContent(supportedEfforts: supportedEfforts, currentEffort: currentEffort)
        } label: {
            menuValueRowLabel(
                icon: "lightbulb",
                title: "Reasoning",
                value: currentEffort.displayName
            )
        }
        .accessibilityIdentifier("settings.reasoningPicker")
    }

    // MARK: - Section 2: Paired Devices

    private var pairedDevicesSection: some View {
        Section {
            ForEach(coordinator.pairedHarnesses) { harness in
                NavigationLink {
                    PairedDeviceDetailView(coordinator: coordinator, harnessID: harness.id)
                } label: {
                    pairedDeviceRowLabel(harness)
                }
                .settingsIconSeparatorInset(iconSeparatorInset)
                .accessibilityIdentifier("settings.pairedDevice.\(harness.id)")
                .contextMenu {
                    Button(role: .destructive) { harnessPendingRevoke = harness } label: {
                        Label("Revoke device", systemImage: "trash")
                    }
                }
            }

            Button(action: performOpenPairNewDevice) {
                HStack(spacing: ZDRSpacing.sm) {
                    rowIcon("qrcode.viewfinder")
                    Text("Pair new device")
                        .font(.body)
                        .foregroundStyle(ZDRColor.inkPrimary)
                }
            }
            .settingsIconSeparatorInset(iconSeparatorInset)
            .accessibilityIdentifier("settings.pairNewDeviceButton")
        } header: {
            sectionHeader("Paired devices")
        } footer: {
            sectionFooter("Control ZDR on your Mac or Linux computer over an end-to-end encrypted connection.")
        }
        .listRowBackground(groupedRowBackground)
        .listRowSeparatorTint(ZDRColor.hairline)
    }

    @ViewBuilder
    private func pairedDeviceRowLabel(_ harness: PairedHarnessStatus) -> some View {
        let iconName = harness.kind == .desktop ? "desktopcomputer" : "terminal"
        let iconColor = harness.isOnline ? ZDRColor.positive : ZDRColor.inkSecondary
        let statusColor = harness.isOnline ? ZDRColor.positive : ZDRColor.inkTertiary

        if dynamicTypeSize.isAccessibilitySize {
            HStack(alignment: .top, spacing: ZDRSpacing.sm) {
                rowIcon(iconName, color: iconColor)
                    .padding(.top, 2)
                VStack(alignment: .leading, spacing: 2) {
                    Text(harness.displayName)
                        .font(.body)
                        .foregroundStyle(ZDRColor.inkPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(harness.connectionLabel)
                        .font(.subheadline)
                        .foregroundStyle(statusColor)
                }
            }
        } else {
            HStack(spacing: ZDRSpacing.xs) {
                HStack(spacing: ZDRSpacing.sm) {
                    rowIcon(iconName, color: iconColor)
                    Text(harness.displayName)
                        .font(.body)
                        .foregroundStyle(ZDRColor.inkPrimary)
                        .lineLimit(1)
                }
                .layoutPriority(1)
                Spacer(minLength: 0)
                Text(harness.connectionLabel)
                    .font(.subheadline)
                    .foregroundStyle(statusColor)
                    .lineLimit(1)
            }
        }
    }

    // MARK: - Section 3: Privacy & Security

    internal func performSelectHistoryPolicy(_ policy: SessionHistoryPolicy) {
        if Self.isDestructiveHistoryDowngrade(from: coordinator.historyPolicy, to: policy) {
            selectionHapticTick += 1
            pendingHistoryPolicyDowngrade = policy
        } else {
            selectionHapticTick += 1
            coordinator.historyPolicy = policy
        }
    }

    @ViewBuilder
    internal var historyPolicyMenuContent: some View {
        ForEach(SessionHistoryPolicy.allCases, id: \.self) { policy in
            Button {
                performSelectHistoryPolicy(policy)
            } label: {
                if coordinator.historyPolicy == policy {
                    Label(historyPolicyMenuLabel(policy), systemImage: "checkmark")
                } else {
                    Text(historyPolicyMenuLabel(policy))
                }
            }
        }
    }

    private var privacyAndSecuritySection: some View {
        Section {
            Menu {
                historyPolicyMenuContent
            } label: {
                menuValueRowLabel(
                    icon: "clock.arrow.circlepath",
                    title: "Session history",
                    value: historyPolicyCompactValue(coordinator.historyPolicy)
                )
            }
            .settingsIconSeparatorInset(iconSeparatorInset)
            .accessibilityIdentifier("settings.historyPolicyPicker")

            // Lock with Face ID (requires device passcode when enabling; preserves F-07 biometric gate when disabling)
            Toggle(
                isOn: biometricToggleBinding(
                    get: { coordinator.lockWithFaceID },
                    set: { coordinator.lockWithFaceID = $0 },
                    disableReason: "Confirm disabling Face ID app lock.",
                    requireDevicePasscodeOnEnable: true
                )
            ) {
                HStack(spacing: ZDRSpacing.sm) {
                    rowIcon("faceid")
                    Text("Lock with Face ID")
                        .font(.body)
                        .foregroundStyle(ZDRColor.inkPrimary)
                }
            }
            .tint(ZDRColor.positive)
            .disabled(isAuthenticatingToggle)
            .settingsIconSeparatorInset(iconSeparatorInset)
            .accessibilityIdentifier("settings.lockWithFaceIDToggle")

            // Approve with Face ID (preserves F-07 biometric gate when disabling)
            Toggle(
                isOn: biometricToggleBinding(
                    get: { coordinator.requireBiometricsForHighRisk },
                    set: { coordinator.requireBiometricsForHighRisk = $0 },
                    disableReason: "Confirm disabling Face ID for high-risk approvals."
                )
            ) {
                HStack(spacing: ZDRSpacing.sm) {
                    rowIcon("checkmark.shield")
                    Text("Approve with Face ID")
                        .font(.body)
                        .foregroundStyle(ZDRColor.inkPrimary)
                }
            }
            .tint(ZDRColor.positive)
            .disabled(isAuthenticatingToggle)
            .settingsIconSeparatorInset(iconSeparatorInset)

            if let securityAuthError, !securityAuthError.isEmpty {
                HStack(alignment: .top, spacing: ZDRSpacing.sm) {
                    rowIcon("exclamationmark.triangle", color: ZDRColor.danger)
                    Text(securityAuthError)
                        .font(.footnote)
                        .foregroundStyle(ZDRColor.dangerText)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .settingsIconSeparatorInset(iconSeparatorInset)
            }

            Toggle(isOn: $coordinator.disableKeyboardLearning) {
                HStack(spacing: ZDRSpacing.sm) {
                    rowIcon("keyboard")
                    Text("Private keyboard")
                        .font(.body)
                        .foregroundStyle(ZDRColor.inkPrimary)
                }
            }
            .tint(ZDRColor.positive)
            .settingsIconSeparatorInset(iconSeparatorInset)

            errorDiagnosticsRow
                .settingsIconSeparatorInset(iconSeparatorInset)

            Button(role: .destructive) {
                selectionHapticTick += 1
                showBurnLocalConfirmation = true
            } label: {
                HStack(spacing: ZDRSpacing.sm) {
                    rowIcon("flame", color: ZDRColor.danger)
                    Text("Burn all local data")
                        .font(.body)
                        .foregroundStyle(ZDRColor.dangerText)
                }
            }
            .settingsIconSeparatorInset(iconSeparatorInset)
            .accessibilityIdentifier("settings.burnAllDataButton")
        } header: {
            sectionHeader("Privacy and security")
        } footer: {
            sectionFooter(privacyFooterCopy)
        }
        .listRowBackground(groupedRowBackground)
        .listRowSeparatorTint(ZDRColor.hairline)
    }

    func historyPolicyMenuLabel(_ policy: SessionHistoryPolicy) -> String {
        switch policy {
        case .encryptedOnDevice:
            return "On-device encrypted"
        case .autoBurn24Hours:
            return "Auto-burn after 24 hours"
        case .ephemeralRAMOnly:
            return "Temporary (RAM only)"
        }
    }

    func historyPolicyCompactValue(_ policy: SessionHistoryPolicy) -> String {
        switch policy {
        case .encryptedOnDevice:
            return "Encrypted"
        case .autoBurn24Hours:
            return "24 hours"
        case .ephemeralRAMOnly:
            return "Temporary"
        }
    }

    nonisolated static func isDestructiveHistoryDowngrade(
        from current: SessionHistoryPolicy,
        to next: SessionHistoryPolicy
    ) -> Bool {
        guard current != next else { return false }
        switch (current, next) {
        case (.encryptedOnDevice, .autoBurn24Hours),
             (.encryptedOnDevice, .ephemeralRAMOnly),
             (.autoBurn24Hours, .ephemeralRAMOnly):
            return true
        default:
            return false
        }
    }

    internal var historyDowngradeDialogTitle: String {
        switch pendingHistoryPolicyDowngrade {
        case .ephemeralRAMOnly:
            return "Switch to temporary session history?"
        case .autoBurn24Hours:
            return "Auto-burn sessions after 24 hours?"
        case .encryptedOnDevice, .none:
            return "Change session history?"
        }
    }

    internal var historyDowngradeDialogMessage: String {
        switch pendingHistoryPolicyDowngrade {
        case .ephemeralRAMOnly:
            return "Saved conversations on this device will be erased now. Future chats stay in temporary memory only."
        case .autoBurn24Hours:
            return "Conversations older than 24 hours on this device will be erased automatically."
        case .encryptedOnDevice, .none:
            return ""
        }
    }

    internal func historyDowngradeConfirmLabel(for policy: SessionHistoryPolicy) -> String {
        switch policy {
        case .ephemeralRAMOnly:
            return "Use Temporary"
        case .autoBurn24Hours:
            return "Use 24 hours"
        case .encryptedOnDevice:
            return "Use Encrypted"
        }
    }

    @ViewBuilder
    private var errorDiagnosticsRow: some View {
        if coordinator.isTelemetryRequiredByPolicy {
            if dynamicTypeSize.isAccessibilitySize {
                HStack(alignment: .top, spacing: ZDRSpacing.sm) {
                    rowIcon("waveform.path.ecg")
                        .padding(.top, 2)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Error diagnostics")
                            .font(.body)
                            .foregroundStyle(ZDRColor.inkPrimary)
                        Text("Required for beta")
                            .font(.subheadline)
                            .foregroundStyle(ZDRColor.inkSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("settings.telemetryRequiredRow")
            } else {
                HStack(spacing: ZDRSpacing.xs) {
                    HStack(spacing: ZDRSpacing.sm) {
                        rowIcon("waveform.path.ecg")
                        Text("Error diagnostics")
                            .font(.body)
                            .foregroundStyle(ZDRColor.inkPrimary)
                            .lineLimit(1)
                    }
                    .layoutPriority(1)
                    Spacer(minLength: 0)
                    Text("Required for beta")
                        .font(.subheadline)
                        .foregroundStyle(ZDRColor.inkSecondary)
                        .lineLimit(1)
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("settings.telemetryRequiredRow")
            }
        } else {
            Toggle(isOn: $coordinator.telemetryEnabled) {
                HStack(spacing: ZDRSpacing.sm) {
                    rowIcon("waveform.path.ecg")
                    Text("Error diagnostics")
                        .font(.body)
                        .foregroundStyle(ZDRColor.inkPrimary)
                }
            }
            .tint(ZDRColor.positive)
            .accessibilityIdentifier("settings.telemetryToggle")
        }
    }

    private var privacyFooterCopy: String {
        let baseCopy: String
        switch coordinator.historyPolicy {
        case .encryptedOnDevice:
            if coordinator.isVaultHardwareProtected {
                baseCopy = "Conversations are encrypted on this device using hardware security and never backed up to iCloud."
            } else {
                baseCopy = "Conversations are encrypted on this device and never backed up to iCloud."
            }
        case .autoBurn24Hours:
            if coordinator.isVaultHardwareProtected {
                baseCopy = "Conversations are encrypted on this device using hardware security, never backed up to iCloud, and erased after 24 hours."
            } else {
                baseCopy = "Conversations are encrypted on this device, never backed up to iCloud, and erased after 24 hours."
            }
        case .ephemeralRAMOnly:
            baseCopy = "Conversations stay in temporary memory only and are erased when you close ZDR."
        }
        if coordinator.isTelemetryRequiredByPolicy {
            return baseCopy + " Beta builds send scrubbed crash and error diagnostics without prompts, replies, keys, or files."
        }
        if coordinator.telemetryEnabled {
            return baseCopy + " Error diagnostics send scrubbed crash and error codes without prompts, replies, keys, or files."
        }
        return baseCopy
    }

    // MARK: - Section 3b: Voice and Dictation

    private var selectedVoiceLanguageTitle: String {
        switch coordinator.voiceLanguageSelection {
        case .automatic:
            return "Automatic (All languages)"
        case .fixed(let id):
            if let match = availableVoiceLanguages.first(where: {
                $0.id.caseInsensitiveCompare(id) == .orderedSame
            }) {
                return match.displayName
            }
            return ZDRVoiceLanguageOption(locale: Locale(identifier: id)).displayName
        }
    }

    @ViewBuilder
    internal func voiceLanguageMenuContent() -> some View {
        Button {
            performSelectVoiceLanguage(.automatic)
        } label: {
            if coordinator.voiceLanguageSelection == .automatic {
                Label("Automatic (All languages)", systemImage: "checkmark")
            } else {
                Text("Automatic (All languages)")
            }
        }

        ForEach(availableVoiceLanguages) { option in
            Button { performSelectVoiceLanguage(.fixed(option.id)) } label: {
                if coordinator.voiceLanguageSelection == .fixed(option.id) {
                    Label(option.displayName, systemImage: "checkmark")
                } else {
                    Text(option.displayName)
                }
            }
        }
    }

    private var voiceAndDictationSection: some View {
        Section {
            Menu {
                voiceLanguageMenuContent()
            } label: {
                menuValueRowLabel(
                    icon: "mic",
                    title: "Dictation language",
                    value: selectedVoiceLanguageTitle
                )
            }
            .settingsIconSeparatorInset(iconSeparatorInset)
            .accessibilityIdentifier("settings.voiceLanguagePicker")
        } header: {
            sectionHeader("Voice and dictation")
        } footer: {
            sectionFooter("Automatically detects your spoken language across all languages installed on this device. Audio stays on your device.")
        }
        .listRowBackground(groupedRowBackground)
        .listRowSeparatorTint(ZDRColor.hairline)
    }

    // MARK: - Section 3c: Notifications

    internal func handleNotificationsEnabledToggle(_ newValue: Bool) {
        selectionHapticTick += 1
        Task { await coordinator.setNotificationsEnabled(newValue) }
    }

    private var notificationsSection: some View {
        Section {
            Toggle(
                isOn: Binding(
                    get: { coordinator.notificationPreferences.isEnabled },
                    set: handleNotificationsEnabledToggle
                )
            ) {
                HStack(spacing: ZDRSpacing.sm) {
                    rowIcon("bell")
                    Text("Notifications")
                        .font(.body)
                        .foregroundStyle(ZDRColor.inkPrimary)
                }
            }
            .tint(ZDRColor.positive)
            .settingsIconSeparatorInset(iconSeparatorInset)
            .accessibilityIdentifier("settings.notificationsToggle")

            if coordinator.notificationAuthorizationState == .denied {
                systemDisabledNoticeRow(
                    icon: "bell.slash",
                    message: "Notifications are turned off in Settings.",
                    buttonIdentifier: "settings.openNotificationSettingsButton"
                )
                .settingsIconSeparatorInset(iconSeparatorInset)
            }

            if coordinator.notificationPreferences.isEnabled {
                Toggle(isOn: $coordinator.notificationPreferences.notifyOnReplyCompletion) {
                    HStack(spacing: ZDRSpacing.sm) {
                        rowIcon("text.bubble")
                        Text("Background replies and images")
                            .font(.body)
                            .foregroundStyle(ZDRColor.inkPrimary)
                    }
                }
                .tint(ZDRColor.positive)
                .settingsIconSeparatorInset(iconSeparatorInset)
                .accessibilityIdentifier("settings.notifyRepliesToggle")

                Toggle(isOn: $coordinator.notificationPreferences.notifyOnApprovals) {
                    HStack(spacing: ZDRSpacing.sm) {
                        rowIcon("hand.raised")
                        Text("Approvals and attention")
                            .font(.body)
                            .foregroundStyle(ZDRColor.inkPrimary)
                    }
                }
                .tint(ZDRColor.positive)
                .settingsIconSeparatorInset(iconSeparatorInset)
                .accessibilityIdentifier("settings.notifyApprovalsToggle")

                Toggle(isOn: $coordinator.notificationPreferences.notifyOnAppUpdates) {
                    HStack(spacing: ZDRSpacing.sm) {
                        rowIcon("arrow.down.circle")
                        Text("App updates")
                            .font(.body)
                            .foregroundStyle(ZDRColor.inkPrimary)
                    }
                }
                .tint(ZDRColor.positive)
                .settingsIconSeparatorInset(iconSeparatorInset)
                .accessibilityIdentifier("settings.notifyUpdatesToggle")

                if coordinator.isAdminAuthorized {
                    Toggle(isOn: $coordinator.notificationPreferences.notifyOnAdminEvents) {
                        HStack(spacing: ZDRSpacing.sm) {
                            rowIcon("shield")
                            Text("Sales, deposits & admin alerts")
                                .font(.body)
                                .foregroundStyle(ZDRColor.inkPrimary)
                        }
                    }
                    .tint(ZDRColor.positive)
                    .settingsIconSeparatorInset(iconSeparatorInset)
                    .accessibilityIdentifier("settings.notifyAdminToggle")
                }

                Toggle(isOn: $coordinator.notificationPreferences.showBriefPreviews) {
                    HStack(spacing: ZDRSpacing.sm) {
                        rowIcon("eye")
                        Text("Brief lock screen previews")
                            .font(.body)
                            .foregroundStyle(ZDRColor.inkPrimary)
                    }
                }
                .tint(ZDRColor.positive)
                .settingsIconSeparatorInset(iconSeparatorInset)
                .accessibilityIdentifier("settings.notifyPreviewsToggle")
            }

            Toggle(isOn: $coordinator.liveActivitiesEnabled) {
                HStack(spacing: ZDRSpacing.sm) {
                    rowIcon("rectangle.topthird.inset.filled")
                    Text("Live Activities")
                        .font(.body)
                        .foregroundStyle(ZDRColor.inkPrimary)
                }
            }
            .tint(ZDRColor.positive)
            .settingsIconSeparatorInset(iconSeparatorInset)
            .accessibilityIdentifier("settings.liveActivitiesToggle")

            if coordinator.liveActivitiesEnabled && !systemLiveActivitiesEnabled {
                systemDisabledNoticeRow(
                    icon: "rectangle.slash",
                    message: "Live Activities are turned off in Settings.",
                    buttonIdentifier: "settings.openLiveActivitySettingsButton"
                )
                .settingsIconSeparatorInset(iconSeparatorInset)
                .accessibilityIdentifier("settings.liveActivitiesDisabledNotice")
            }
        } header: {
            sectionHeader("Notifications")
        } footer: {
            if coordinator.notificationPreferences.isEnabled {
                sectionFooter("Local notifications only. Lock screen previews are off by default so message content stays hidden on the lock screen. Active replies, Hosted Agent runs, and approvals appear on the Lock Screen and Dynamic Island while backgrounded and clear automatically when idle.")
            } else {
                sectionFooter("Local alerts notify you on this device when replies finish, approvals wait, or updates are available. Active replies, Hosted Agent runs, and approvals appear on the Lock Screen and Dynamic Island while backgrounded and clear automatically when idle.")
            }
        }
        .listRowBackground(groupedRowBackground)
        .listRowSeparatorTint(ZDRColor.hairline)
    }

    @ViewBuilder
    private func systemDisabledNoticeRow(
        icon: String,
        message: String,
        buttonIdentifier: String
    ) -> some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: ZDRSpacing.xs) {
                HStack(alignment: .top, spacing: ZDRSpacing.sm) {
                    rowIcon(icon, color: ZDRColor.warning)
                        .padding(.top, 2)
                    Text(message)
                        .font(.footnote)
                        .foregroundStyle(ZDRColor.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                #if canImport(UIKit)
                Button("Open Settings", action: performOpenSystemAppSettings)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(ZDRColor.inkPrimary)
                    .accessibilityIdentifier(buttonIdentifier)
                #endif
            }
            .padding(.vertical, 2)
        } else {
            HStack(alignment: .center, spacing: ZDRSpacing.sm) {
                rowIcon(icon, color: ZDRColor.warning)
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(ZDRColor.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: ZDRSpacing.xs)
                #if canImport(UIKit)
                Button("Open Settings", action: performOpenSystemAppSettings)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(ZDRColor.inkPrimary)
                    .accessibilityIdentifier(buttonIdentifier)
                #endif
            }
        }
    }

    // MARK: - Section 4: Appearance

    private var appearanceSection: some View {
        Section {
            Picker("Appearance", selection: $coordinator.appearance) {
                ForEach(AppAppearancePreference.allCases, id: \.self) { pref in
                    Text(pref.displayName).tag(pref)
                }
            }
            .pickerStyle(.segmented)
            .padding(.vertical, 2)
            .accessibilityIdentifier("settings.appearancePicker")

            Toggle(isOn: $coordinator.hapticsEnabled) {
                HStack(spacing: ZDRSpacing.sm) {
                    rowIcon("waveform")
                    Text("Haptic feedback")
                        .font(.body)
                        .foregroundStyle(ZDRColor.inkPrimary)
                }
            }
            .tint(ZDRColor.positive)
            .settingsIconSeparatorInset(iconSeparatorInset)
        } header: {
            sectionHeader("Appearance")
        }
        .listRowBackground(groupedRowBackground)
        .listRowSeparatorTint(ZDRColor.hairline)
    }

    // MARK: - Section 5: About (App Store Guidelines 5.1.1 & 5.1.1(v))

    private var aboutSection: some View {
        Section {
            updatesStatusRow

            if let updateError = coordinator.lastUpdateCheckError, !updateError.isEmpty {
                HStack(alignment: .top, spacing: ZDRSpacing.sm) {
                    rowIcon("exclamationmark.triangle", color: ZDRColor.warning)
                    Text(updateError)
                        .font(.footnote)
                        .foregroundStyle(ZDRColor.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .settingsIconSeparatorInset(iconSeparatorInset)
            }

            externalLinkRow(
                icon: "hand.raised",
                title: "Privacy policy",
                urlString: "https://zdr.sh/legal/privacy"
            )

            externalLinkRow(
                icon: "doc.text",
                title: "Terms of service",
                urlString: "https://zdr.sh/legal/terms"
            )

            externalLinkRow(
                icon: "questionmark.circle",
                title: "Support",
                urlString: "https://zdr.sh/docs"
            )

            Button {
                selectionHapticTick += 1
                dismiss()
                coordinator.presentOnboarding()
            } label: {
                HStack(spacing: ZDRSpacing.sm) {
                    rowIcon("sparkles")
                    Text("Setup guide")
                        .font(.body)
                        .foregroundStyle(ZDRColor.inkPrimary)
                    Spacer(minLength: ZDRSpacing.xs)
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(ZDRColor.inkTertiary)
                        .accessibilityHidden(true)
                }
            }
            .settingsIconSeparatorInset(iconSeparatorInset)
            .accessibilityIdentifier("settings.setupGuideButton")

            if !coordinator.isAdminAuthorized && coordinator.canShowOperatorSignIn {
                Button {
                    selectionHapticTick += 1
                    activeAuthModal = .adminSignIn
                } label: {
                    HStack(spacing: ZDRSpacing.sm) {
                        rowIcon("lock.shield")
                        Text("Operator sign-in")
                            .font(.body)
                            .foregroundStyle(ZDRColor.inkPrimary)
                        Spacer(minLength: ZDRSpacing.xs)
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(ZDRColor.inkTertiary)
                            .accessibilityHidden(true)
                    }
                }
                .settingsIconSeparatorInset(iconSeparatorInset)
                .accessibilityIdentifier("settings.operatorSignInButton")
            }

            if coordinator.isCloudSignedIn {
                externalLinkRow(
                    icon: "slider.horizontal.3",
                    title: "Manage or delete account",
                    urlString: "https://zdr.sh/app/settings?tab=privacy"
                )

                Button(role: .destructive) {
                    selectionHapticTick += 1
                    showSignOutConfirmation = true
                } label: {
                    HStack(spacing: ZDRSpacing.sm) {
                        rowIcon("rectangle.portrait.and.arrow.right", color: ZDRColor.danger)
                        Text("Sign out")
                            .font(.body)
                            .foregroundStyle(ZDRColor.dangerText)
                    }
                }
                .settingsIconSeparatorInset(iconSeparatorInset)
                .accessibilityIdentifier("settings.signOutButton")
            }
        } header: {
            sectionHeader("About")
        } footer: {
            Text("ZDR.sh · Version \(appShortVersion)")
                .font(.footnote.monospacedDigit())
                .foregroundStyle(ZDRColor.inkTertiary)
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.top, ZDRSpacing.sm)
                .padding(.bottom, ZDRSpacing.md)
        }
        .listRowBackground(groupedRowBackground)
        .listRowSeparatorTint(ZDRColor.hairline)
    }

    // MARK: - Native Row Helpers

    private func sectionHeader(_ title: String) -> some View {
        Text(title)
            .font(.footnote.weight(.medium))
            .foregroundStyle(ZDRColor.inkSecondary)
            .textCase(nil)
    }

    private func sectionFooter(_ text: String) -> some View {
        Text(text)
            .font(.footnote)
            .foregroundStyle(ZDRColor.inkTertiary)
    }

    @ViewBuilder
    private func menuValueRowLabel(icon: String, title: String, value: String) -> some View {
        let stacked = HStack(alignment: .top, spacing: ZDRSpacing.sm) {
            rowIcon(icon)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.body)
                    .foregroundStyle(ZDRColor.inkPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 4) {
                    Text(value)
                        .font(.subheadline)
                        .foregroundStyle(ZDRColor.inkSecondary)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(ZDRColor.inkTertiary)
                        .accessibilityHidden(true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .contentShape(Rectangle())

        if dynamicTypeSize.isAccessibilitySize {
            stacked
        } else {
            HStack(spacing: ZDRSpacing.xs) {
                HStack(spacing: ZDRSpacing.sm) {
                    rowIcon(icon)
                    Text(title)
                        .font(.body)
                        .foregroundStyle(ZDRColor.inkPrimary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.88)
                }
                Spacer(minLength: ZDRSpacing.sm)
                HStack(spacing: 4) {
                    Text(value)
                        .font(.subheadline)
                        .foregroundStyle(ZDRColor.inkSecondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(ZDRColor.inkTertiary)
                        .accessibilityHidden(true)
                }
            }
            .contentShape(Rectangle())
        }
    }

    private func rowIcon(_ systemName: String, color: Color = ZDRColor.inkSecondary) -> some View {
        Image(systemName: systemName)
            .font(.body)
            .foregroundStyle(color)
            .frame(width: iconColumnWidth, alignment: .center)
            .accessibilityHidden(true)
    }

    private func externalLinkRow(icon: String, title: String, urlString: String) -> some View {
        Button { performOpenExternalLink(urlString) } label: {
            HStack(spacing: ZDRSpacing.sm) {
                rowIcon(icon)
                Text(title)
                    .font(.body)
                    .foregroundStyle(ZDRColor.inkPrimary)
                Spacer(minLength: ZDRSpacing.xs)
                Image(systemName: "arrow.up.right")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(ZDRColor.inkTertiary)
                    .accessibilityHidden(true)
            }
        }
        .settingsIconSeparatorInset(iconSeparatorInset)
    }

    internal func performConfirmBurnLocalData() {
        burnHapticTick += 1
        Task {
            await coordinator.burnAllSessions()
            ZDRIntentRouter.wipeVolatileCaches()
        }
    }

    internal func performConfirmSignOut() {
        selectionHapticTick += 1
        Task { await coordinator.signOutCloud() }
    }

    internal func performConfirmRevokeHarness() {
        if let harness = harnessPendingRevoke {
            selectionHapticTick += 1
            Task { await coordinator.revokePairedHarness(id: harness.id) }
        }
        harnessPendingRevoke = nil
    }

    internal func performCancelRevokeHarness() {
        harnessPendingRevoke = nil
    }

    internal func performConfirmHistoryDowngrade(_ targetPolicy: SessionHistoryPolicy) {
        selectionHapticTick += 1
        coordinator.historyPolicy = targetPolicy
        pendingHistoryPolicyDowngrade = nil
    }

    internal func performCancelHistoryDowngrade() {
        pendingHistoryPolicyDowngrade = nil
    }

    internal func performOpenTargetsFromAccountHub() {
        if let onRequestSheetTransition {
            onRequestSheetTransition(.harnessSwitcher)
        } else {
            dismiss()
            coordinator.activeSheet = .harnessSwitcher
        }
    }

    internal func performCancelDeviceLogin() {
        selectionHapticTick += 1
        coordinator.cancelCloudDeviceLogin()
    }

    internal func performPullToRefresh() async {
        await coordinator.refreshAccountAndUsage()
    }

    internal func performOpenDeviceLoginModal() {
        selectionHapticTick += 1
        activeAuthModal = .deviceLogin
    }

    internal func performOpenAPIKeyModal() {
        selectionHapticTick += 1
        activeAuthModal = .apiKey
    }

    internal func performOpenPairNewDevice() {
        selectionHapticTick += 1
        if let onRequestSheetTransition {
            onRequestSheetTransition(.pairing)
        } else {
            coordinator.beginPairingSheet()
        }
    }

    internal func performSelectVoiceLanguage(_ selection: ZDRVoiceLanguageSelection) {
        selectionHapticTick += 1
        coordinator.setVoiceLanguage(selection)
    }

    internal func performOpenSystemAppSettings() { performOpenSystemAppSettings(urlOpener: nil) }
    internal func performOpenSystemAppSettings(urlOpener: ((URL) -> Void)?) {
        selectionHapticTick += 1
        #if canImport(UIKit)
        if let settingsURL = URL(string: UIApplication.openSettingsURLString) {
            ZDRURLOpening.open(settingsURL, using: openURL, override: urlOpener)
        }
        #endif
    }

    internal func performOpenExternalLink(_ urlString: String, urlOpener: ((URL) -> Void)? = nil) {
        selectionHapticTick += 1
        if let validated = SafeURLValidator.validateExternalLink(urlString) {
            ZDRURLOpening.open(validated.url, using: openURL, override: urlOpener)
        }
    }

    internal func performUpdatesStatusAction() { performUpdatesStatusAction(urlOpener: nil) }
    internal func performUpdatesStatusAction(urlOpener: ((URL) -> Void)?) {
        selectionHapticTick += 1
        if let updateURL = coordinator.appUpdateStatus.updateURL {
            ZDRURLOpening.open(updateURL, using: openURL, override: urlOpener)
        } else {
            didCheckUpdatesUpToDate = false
            Task {
                await coordinator.checkForAppUpdates(force: true)
                if coordinator.appUpdateStatus == .upToDate && coordinator.lastUpdateCheckError == nil {
                    didCheckUpdatesUpToDate = true
                }
            }
        }
    }

    private var updatesStatusRow: some View {
        let updateManifest = coordinator.appUpdateStatus.manifest
        let updateURL = coordinator.appUpdateStatus.updateURL
        let title = updateManifest.map { "Update available · \($0.latestVersion)" } ?? "Check for updates"

        return Button(action: performUpdatesStatusAction) {
            HStack(spacing: ZDRSpacing.sm) {
                rowIcon(
                    "arrow.down.circle",
                    color: updateManifest != nil ? ZDRColor.brandAccentText : ZDRColor.inkSecondary
                )
                Text(title)
                    .font(.body)
                    .foregroundStyle(ZDRColor.inkPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: ZDRSpacing.xs)
                if coordinator.isCheckingForUpdates {
                    ProgressView()
                        .controlSize(.small)
                } else if updateURL != nil {
                    Image(systemName: "arrow.up.right")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(ZDRColor.inkTertiary)
                        .accessibilityHidden(true)
                } else if didCheckUpdatesUpToDate {
                    Text("Up to date")
                        .font(.footnote)
                        .foregroundStyle(ZDRColor.inkTertiary)
                }
            }
        }
        .disabled(coordinator.isCheckingForUpdates)
        .settingsIconSeparatorInset(iconSeparatorInset)
        .accessibilityIdentifier("settings.checkForUpdatesRow")
    }

    func biometricToggleBinding(
        get: @escaping @MainActor @Sendable () -> Bool,
        set: @escaping @MainActor @Sendable (Bool) -> Void,
        disableReason: String,
        requireDevicePasscodeOnEnable: Bool = false
    ) -> Binding<Bool> {
        Binding(
            get: { get() },
            set: { newValue in
                if newValue {
                    if requireDevicePasscodeOnEnable && !canEvaluateDeviceAuthentication() {
                        securityAuthError = "Set a device passcode in Settings before turning on Face ID lock."
                        return
                    }
                    securityAuthError = nil
                    set(true)
                } else {
                    biometricAuthTask?.cancel()
                    biometricAuthTask = Task {
                        await confirmDisableBiometricSetting(reason: disableReason) {
                            set(false)
                        }
                    }
                }
            }
        )
    }

    @MainActor
    static func authenticateBiometricDisable(
        using gate: any BiometricAuthenticating,
        reason: String
    ) async -> Result<Bool, Error> {
        do {
            return .success(try await gate.confirmHighRiskApproval(reason: reason))
        } catch {
            return .failure(error)
        }
    }

    @MainActor
    func confirmDisableBiometricSetting(
        reason: String,
        applyDisable: @MainActor () -> Void
    ) async {
        guard !isAuthenticatingToggle else { return }
        isAuthenticatingToggle = true
        securityAuthError = nil
        defer { isAuthenticatingToggle = false }

        switch await Self.authenticateBiometricDisable(using: biometricGate, reason: reason) {
        case .success(let confirmed):
            guard !Task.isCancelled else { return }
            if confirmed {
                applyDisable()
            }
        case .failure(let error):
            guard !Task.isCancelled else { return }
            securityAuthError = error.localizedDescription
        }
    }
}

// MARK: - Paired Device Detail & Revocation

struct PairedDeviceDetailView: View {
    @Bindable var coordinator: HarnessCoordinator
    let harnessID: String

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dismiss) private var dismiss
    @State private var showRevokeConfirmation = false

    private var harness: PairedHarnessStatus? {
        coordinator.pairedHarnesses.first(where: { $0.id == harnessID })
    }

    private var groupedListBackground: Color {
        colorScheme == .dark ? ZDRColor.canvas : ZDRColor.rail
    }

    private var groupedRowBackground: Color {
        colorScheme == .dark ? ZDRColor.surfaceElevated : ZDRColor.surface
    }

    var body: some View {
        List {
            if let harness {
                Section {
                    LabeledContent("Name") {
                        Text(harness.displayName)
                            .foregroundStyle(ZDRColor.inkSecondary)
                    }

                    LabeledContent("Status") {
                        HStack(spacing: 5) {
                            Image(systemName: harness.isOnline ? "checkmark.circle.fill" : "wifi.slash")
                                .font(.footnote)
                                .accessibilityHidden(true)
                            Text(harness.connectionLabel)
                        }
                        .foregroundStyle(harness.isOnline ? ZDRColor.positive : ZDRColor.inkSecondary)
                    }

                    if let location = harness.locationLine {
                        LabeledContent("Workspace") {
                            Text(location)
                                .font(.footnote.monospaced())
                                .foregroundStyle(ZDRColor.inkSecondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    }

                    if let lastSeen = harness.lastSeenAt {
                        LabeledContent("Last seen") {
                            Text(lastSeen, style: .relative)
                                .font(.footnote.monospacedDigit())
                                .foregroundStyle(ZDRColor.inkSecondary)
                        }
                    }
                } header: {
                    Text("Device")
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(ZDRColor.inkSecondary)
                        .textCase(nil)
                }
                .listRowBackground(groupedRowBackground)
                .listRowSeparatorTint(ZDRColor.hairline)

                Section {
                    Picker(
                        "Connection preference",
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
                    .padding(.vertical, 2)
                } header: {
                    Text("Connection")
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(ZDRColor.inkSecondary)
                        .textCase(nil)
                } footer: {
                    Text("Choose how this device connects when this computer is reachable.")
                        .font(.footnote)
                        .foregroundStyle(ZDRColor.inkTertiary)
                }
                .listRowBackground(groupedRowBackground)
                .listRowSeparatorTint(ZDRColor.hairline)

                Section {
                    Button(role: .destructive) {
                        showRevokeConfirmation = true
                    } label: {
                        HStack(spacing: ZDRSpacing.sm) {
                            Image(systemName: "trash")
                                .font(.body)
                                .foregroundStyle(ZDRColor.danger)
                                .frame(width: 24, alignment: .center)
                                .accessibilityHidden(true)
                            Text("Revoke device")
                                .font(.body)
                                .foregroundStyle(ZDRColor.dangerText)
                        }
                    }
                } footer: {
                    Text("Revoking removes this paired computer from this device and terminates its remote access immediately.")
                        .font(.footnote)
                        .foregroundStyle(ZDRColor.inkTertiary)
                }
                .listRowBackground(groupedRowBackground)
                .listRowSeparatorTint(ZDRColor.hairline)
            } else {
                ContentUnavailableView(
                    "Device removed",
                    systemImage: "desktopcomputer.trianglebadge.exclamationmark",
                    description: Text("This paired computer is no longer available.")
                )
                .listRowBackground(Color.clear)
            }
        }
        .listStyle(.insetGrouped)
        .listSectionSpacing(ZDRSpacing.lg)
        .scrollContentBackground(.hidden)
        .background(groupedListBackground)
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
}

// MARK: - Curated Model & Reasoning Picker

struct CloudModelPickerView: View {
    @Bindable var coordinator: HarnessCoordinator

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.zdrHapticsEnabled) private var hapticsEnabled
    @State private var selectionHapticTick = 0
    @State private var searchText = ""
    @State private var filter: CloudModelFilter = .all

    private var chatModels: [ZdrModelInfo] {
        coordinator.models.filter { !$0.isEmbedding }
    }

    private var selectedModel: ZdrModelInfo? {
        chatModels.first(where: { $0.id == coordinator.selectedModelID })
    }

    private var filteredModels: [ZdrModelInfo] {
        chatModels.filter { filter.matches($0) && CloudModelCatalogPresentation.matches($0, query: searchText) }
    }

    private var modelGroups: [CloudModelFamilyGroup] {
        CloudModelCatalogPresentation.groups(filteredModels)
    }

    private var groupedListBackground: Color {
        colorScheme == .dark ? ZDRColor.canvas : ZDRColor.rail
    }

    private var groupedRowBackground: Color {
        colorScheme == .dark ? ZDRColor.surfaceElevated : ZDRColor.surface
    }

    @ViewBuilder
    internal func reasoningEffortMenuContent(supportedEfforts: [ReasoningEffort], currentEffort: ReasoningEffort) -> some View {
        ForEach(supportedEfforts, id: \.self) { effort in
            Button {
                selectionHapticTick += 1
                Task { await coordinator.setReasoningEffort(effort) }
            } label: {
                if currentEffort == effort {
                    Label(effort.displayName, systemImage: "checkmark")
                } else {
                    Text(effort.displayName)
                }
            }
        }
    }

    var body: some View {
        List {
            let supportedEfforts = coordinator.activeModelSupportedReasoningEfforts
            Section {
                if let selectedModel {
                    selectedModelSummary(selectedModel)
                }
                if !supportedEfforts.isEmpty {
                    let currentEffort = coordinator.effectiveCloudReasoningEffort(for: coordinator.selectedModelID)
                    Menu {
                        reasoningEffortMenuContent(supportedEfforts: supportedEfforts, currentEffort: currentEffort)
                    } label: {
                        reasoningMenuRowLabel(value: currentEffort.displayName)
                    }
                    .accessibilityIdentifier("modelPicker.reasoningMenu")
                }
            } header: {
                Text("ZDR Cloud models")
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(ZDRColor.inkSecondary)
                    .textCase(nil)
            } footer: {
                Text("Zero data retention is enforced on every route. Prices are EUR per 1M tokens, input / output.")
                    .font(.footnote)
                    .foregroundStyle(ZDRColor.inkTertiary)
            }
            .listRowBackground(groupedRowBackground)
            .listRowSeparatorTint(ZDRColor.hairline)

            if filteredModels.isEmpty {
                Section {
                    VStack(spacing: ZDRSpacing.xs) {
                        Image(systemName: "magnifyingglass")
                            .font(.title3.weight(.medium))
                            .foregroundStyle(ZDRColor.inkTertiary)
                            .accessibilityHidden(true)
                        Text("No matching models")
                            .font(.headline)
                            .foregroundStyle(ZDRColor.inkPrimary)
                        Text("Try a different name or clear the capability filter.")
                            .font(.subheadline)
                            .foregroundStyle(ZDRColor.inkSecondary)
                            .multilineTextAlignment(.center)
                        Button("Show all models") {
                            searchText = ""
                            filter = .all
                        }
                        .font(.subheadline.weight(.medium))
                        .padding(.top, ZDRSpacing.xxs)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, ZDRSpacing.lg)
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                }
            } else {
                ForEach(modelGroups) { group in
                    Section {
                        ForEach(group.models) { model in
                            modelRow(model)
                        }
                    } header: {
                        Text(group.title)
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(ZDRColor.inkSecondary)
                            .textCase(nil)
                    }
                    .listRowBackground(groupedRowBackground)
                    .listRowSeparatorTint(ZDRColor.hairline)
                }
            }
        }
        .listStyle(.insetGrouped)
        .listSectionSpacing(ZDRSpacing.lg)
        .scrollContentBackground(.hidden)
        .background(groupedListBackground)
        .zdrSoftScrollEdge()
        .searchable(
            text: $searchText,
            placement: .navigationBarDrawer(displayMode: .always),
            prompt: "Search models"
        )
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                filterMenu
            }
        }
        .navigationTitle("Models")
        .navigationBarTitleDisplayMode(.inline)
        .zdrSensoryFeedback(.selection, trigger: selectionHapticTick, enabled: hapticsEnabled)
    }

    private var filterMenu: some View {
        Menu {
            ForEach(CloudModelFilter.allCases) { option in
                Button {
                    filter = option
                } label: {
                    if filter == option {
                        Label(option.title, systemImage: "checkmark")
                    } else {
                        Label(option.title, systemImage: option.systemImage)
                    }
                }
            }
        } label: {
            Image(systemName: filter == .all ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
        }
        .accessibilityLabel(Text("Filter models"))
        .accessibilityHint(Text("Filter by reasoning, vision or tool support."))
        .accessibilityIdentifier("modelPicker.filterMenu")
    }

    private func selectedModelSummary(_ model: ZdrModelInfo) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: ZDRSpacing.xs) {
                Text(model.displayName)
                    .font(.headline)
                    .foregroundStyle(ZDRColor.inkPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: ZDRSpacing.xs)
                Image(systemName: "checkmark.circle.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(ZDRColor.positive)
                    .accessibilityLabel(Text("Selected"))
            }
            Text(model.routeDescription)
                .font(.subheadline)
                .foregroundStyle(ZDRColor.inkSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Text(CloudModelCatalogPresentation.metadataLine(for: model))
                .font(.caption.monospacedDigit())
                .foregroundStyle(ZDRColor.inkTertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("modelPicker.currentModel")
    }

    @ViewBuilder
    private func reasoningMenuRowLabel(value: String) -> some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 2) {
                Text("Reasoning")
                    .font(.body)
                    .foregroundStyle(ZDRColor.inkPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 4) {
                    Text(value)
                        .font(.subheadline)
                        .foregroundStyle(ZDRColor.inkSecondary)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(ZDRColor.inkTertiary)
                        .accessibilityHidden(true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        } else {
            HStack(spacing: ZDRSpacing.xs) {
                Text("Reasoning")
                    .font(.body)
                    .foregroundStyle(ZDRColor.inkPrimary)
                Spacer(minLength: ZDRSpacing.sm)
                HStack(spacing: 4) {
                    Text(value)
                        .font(.subheadline)
                        .foregroundStyle(ZDRColor.inkSecondary)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(ZDRColor.inkTertiary)
                        .accessibilityHidden(true)
                }
            }
            .contentShape(Rectangle())
        }
    }

    private func modelRow(_ model: ZdrModelInfo) -> some View {
        let isSelected = model.id == coordinator.selectedModelID

        return Button {
            selectionHapticTick += 1
            Task { await coordinator.selectModelForActiveTarget(model.id) }
            dismiss()
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: ZDRSpacing.xs) {
                    Text(model.displayName)
                        .font(.body.weight(isSelected ? .medium : .regular))
                        .foregroundStyle(ZDRColor.inkPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                    if isSelected {
                        Image(systemName: "checkmark")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(ZDRColor.positive)
                            .accessibilityLabel(Text("Selected"))
                    }
                }
                Text(model.routeDescription)
                    .font(.footnote)
                    .foregroundStyle(ZDRColor.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                Text(CloudModelCatalogPresentation.metadataLine(for: model))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(ZDRColor.inkTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 2)
            .contentShape(Rectangle())
        }
        .accessibilityIdentifier("settings.model.\(model.id)")
    }

    nonisolated static func compactContextLabel(_ tokens: UInt64) -> String {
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

private extension View {
    func settingsIconSeparatorInset(_ inset: CGFloat) -> some View {
        alignmentGuide(.listRowSeparatorLeading) { dimensions in
            dimensions[.leading] + inset
        }
    }
}
