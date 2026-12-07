import SwiftUI
import ZDRCrypto
import ZDRDesignSystem
import ZDRProtocol

/// Screen 6: Focused 4-Section Native Settings Sheet.
/// Strictly limited to Paired devices, Privacy and retention, ZDR Cloud, and App.
struct SettingsSheetView: View {
    @Bindable var coordinator: HarnessCoordinator

    @Environment(\.dismiss) private var dismiss
    @Environment(\.zdrHapticsEnabled) private var hapticsEnabled

    @State private var showBurnLocalConfirmation = false
    @State private var showAPIKeySheet = false
    @State private var showDeviceLoginSheet = false
    @State private var securityAuthError: String?
    @State private var isAuthenticatingToggle = false
    @State private var burnHapticTick = 0

    private let biometricGate = BiometricApprovalGate()

    var body: some View {
        NavigationStack {
            List {
                // Section 1: Paired devices
                Section("Paired devices") {
                    ForEach(coordinator.pairedHarnesses) { harness in
                        NavigationLink {
                            PairedDeviceDetailView(coordinator: coordinator, harnessID: harness.id)
                        } label: {
                            HStack(spacing: ZDRSpacing.sm) {
                                Image(systemName: harness.kind == .desktop ? "desktopcomputer" : "terminal")
                                    .font(.subheadline)
                                    .foregroundStyle(ZDRColor.inkSecondary)
                                    .frame(width: 22)
                                    .accessibilityHidden(true)

                                VStack(alignment: .leading, spacing: 2) {
                                    Text(harness.displayName)
                                        .font(ZDRTypography.listTitle)
                                        .foregroundStyle(ZDRColor.inkPrimary)
                                    Text(harness.connectionLabel)
                                        .font(ZDRTypography.metadata)
                                        .foregroundStyle(harness.isOnline ? ZDRColor.positive : ZDRColor.inkSecondary)
                                }
                            }
                            .padding(.vertical, 2)
                        }
                        .listRowBackground(ZDRColor.surface)
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button("Revoke", role: .destructive) {
                                Task { await coordinator.revokePairedHarness(id: harness.id) }
                            }
                            .tint(ZDRColor.danger)
                        }
                    }

                    Button {
                        coordinator.beginPairingSheet()
                    } label: {
                        Label("Pair new device", systemImage: "qrcode.viewfinder")
                            .font(ZDRTypography.listTitle)
                            .foregroundStyle(ZDRColor.inkPrimary)
                    }
                    .listRowBackground(ZDRColor.surface)
                    .accessibilityIdentifier("settings.pairNewDeviceButton")
                }

                // Section 2: Privacy and retention
                Section("Privacy and retention") {
                    Picker("Session history", selection: $coordinator.historyPolicy) {
                        ForEach(SessionHistoryPolicy.allCases, id: \.self) { policy in
                            Text(policy.displayName).tag(policy)
                        }
                    }
                    .listRowBackground(ZDRColor.surface)

                    Toggle(
                        "Lock with Face ID",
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
                        )
                    )
                    .disabled(isAuthenticatingToggle)
                    .listRowBackground(ZDRColor.surface)

                    Toggle(
                        "Require Face ID for high-risk approvals",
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
                        )
                    )
                    .disabled(isAuthenticatingToggle)
                    .listRowBackground(ZDRColor.surface)

                    if let securityAuthError, !securityAuthError.isEmpty {
                        Text(securityAuthError)
                            .font(ZDRTypography.micro)
                            .foregroundStyle(ZDRColor.dangerText)
                            .listRowBackground(ZDRColor.surface)
                    }

                    Toggle("Private keyboard input", isOn: $coordinator.disableKeyboardLearning)
                        .listRowBackground(ZDRColor.surface)

                    Button(role: .destructive) {
                        showBurnLocalConfirmation = true
                    } label: {
                        Label("Burn all local data", systemImage: "flame")
                            .foregroundStyle(ZDRColor.dangerText)
                    }
                    .listRowBackground(ZDRColor.surface)
                    .accessibilityIdentifier("settings.burnAllDataButton")
                }

                // Section 3: ZDR Cloud
                Section("ZDR Cloud") {
                    switch coordinator.cloudAuthState {
                    case .signedOut:
                        Button {
                            showDeviceLoginSheet = true
                        } label: {
                            Label("Sign in with zdr.sh", systemImage: "person.crop.circle")
                                .font(ZDRTypography.listTitle)
                                .foregroundStyle(ZDRColor.inkPrimary)
                        }
                        .listRowBackground(ZDRColor.surface)
                        .accessibilityIdentifier("settings.signInButton")

                        Button {
                            showAPIKeySheet = true
                        } label: {
                            Label("Enter API key", systemImage: "key")
                                .foregroundStyle(ZDRColor.inkSecondary)
                        }
                        .listRowBackground(ZDRColor.surface)

                    case .authorizing(let userCode, _, _):
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Waiting for browser confirmation")
                                    .font(ZDRTypography.listTitle)
                                    .foregroundStyle(ZDRColor.inkPrimary)
                                Text("Code: \(userCode)")
                                    .font(ZDRTypography.metadata.monospaced())
                                    .foregroundStyle(ZDRColor.inkSecondary)
                            }
                            Spacer()
                            ProgressView()
                        }
                        .listRowBackground(ZDRColor.surface)

                        Button("Cancel sign-in", role: .destructive) {
                            coordinator.cancelCloudDeviceLogin()
                        }
                        .listRowBackground(ZDRColor.surface)

                    case .signedIn(let email, _, _):
                        VStack(alignment: .leading, spacing: 2) {
                            Text(email)
                                .font(ZDRTypography.listTitle)
                                .foregroundStyle(ZDRColor.inkPrimary)
                            Text("Zero retention active")
                                .font(ZDRTypography.metadata)
                                .foregroundStyle(ZDRColor.positive)
                        }
                        .padding(.vertical, 2)
                        .listRowBackground(ZDRColor.surface)

                        NavigationLink {
                            CloudModelPickerView(coordinator: coordinator)
                        } label: {
                            HStack {
                                Text("Default model")
                                    .foregroundStyle(ZDRColor.inkPrimary)
                                Spacer()
                                Text(coordinator.activeModelDisplayName)
                                    .font(ZDRTypography.metadata)
                                    .foregroundStyle(ZDRColor.inkSecondary)
                                    .lineLimit(1)
                            }
                        }
                        .listRowBackground(ZDRColor.surface)

                        Button("Sign out", role: .destructive) {
                            Task { await coordinator.signOutCloud() }
                        }
                        .foregroundStyle(ZDRColor.dangerText)
                        .listRowBackground(ZDRColor.surface)
                    }
                }

                // Section 4: App
                Section {
                    Picker("Appearance", selection: $coordinator.appearance) {
                        ForEach(AppAppearancePreference.allCases, id: \.self) { pref in
                            Text(pref.displayName).tag(pref)
                        }
                    }
                    .listRowBackground(ZDRColor.surface)

                    Toggle("Haptic feedback", isOn: $coordinator.hapticsEnabled)
                        .listRowBackground(ZDRColor.surface)
                } header: {
                    Text("App")
                } footer: {
                    Text("zdr.sh · Version 1.0 · Private by default")
                        .font(ZDRTypography.micro)
                        .foregroundStyle(ZDRColor.inkTertiary)
                        .padding(.top, ZDRSpacing.xs)
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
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
            .sheet(isPresented: $showDeviceLoginSheet) {
                DeviceLoginSheetView(coordinator: coordinator)
            }
            .sheet(isPresented: $showAPIKeySheet) {
                ManualAPIKeySheetView(coordinator: coordinator)
            }
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .sensoryFeedback(trigger: burnHapticTick) {
            hapticsEnabled ? .impact(weight: .heavy, intensity: 0.75) : nil
        }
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
        List {
            if let harness {
                Section("Device") {
                    LabeledContent("Name", value: harness.displayName)
                        .listRowBackground(ZDRColor.surface)

                    LabeledContent("Status") {
                        StatusPillBadge(
                            systemImage: harness.isOnline ? "lock.shield.fill" : "wifi.slash",
                            label: harness.connectionLabel,
                            tone: harness.isOnline ? .positive : .neutral
                        )
                    }
                    .listRowBackground(ZDRColor.surface)

                    if let lastSeen = harness.lastSeenAt {
                        LabeledContent("Last seen") {
                            Text(lastSeen, style: .relative)
                                .font(ZDRTypography.metadata.monospacedDigit())
                                .foregroundStyle(ZDRColor.inkSecondary)
                        }
                        .listRowBackground(ZDRColor.surface)
                    }
                }

                Section("Connection") {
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
                    .listRowBackground(ZDRColor.surface)
                }

                Section {
                    Button(role: .destructive) {
                        showRevokeConfirmation = true
                    } label: {
                        Text("Revoke device")
                            .foregroundStyle(ZDRColor.dangerText)
                            .frame(maxWidth: .infinity, alignment: .center)
                    }
                    .listRowBackground(ZDRColor.surface)
                } footer: {
                    Text("Revoking removes this device from your iPhone and terminates its remote access immediately.")
                        .font(ZDRTypography.micro)
                        .foregroundStyle(ZDRColor.inkTertiary)
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(ZDRColor.rail)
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

// MARK: - Cloud Model Picker

struct CloudModelPickerView: View {
    @Bindable var coordinator: HarnessCoordinator
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        List {
            Section {
                ForEach(coordinator.models.filter { !$0.isEmbedding }) { model in
                    Button {
                        Task { await coordinator.selectModel(model.id) }
                        dismiss()
                    } label: {
                        HStack(spacing: ZDRSpacing.sm) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(model.displayName)
                                    .font(ZDRTypography.listTitle)
                                    .foregroundStyle(ZDRColor.inkPrimary)
                                Text(modelSubtitle(model))
                                    .font(ZDRTypography.metadata)
                                    .foregroundStyle(ZDRColor.inkSecondary)
                            }
                            Spacer()
                            if model.id == coordinator.selectedModelID {
                                Image(systemName: "checkmark")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(ZDRColor.inkPrimary)
                            }
                        }
                        .padding(.vertical, 2)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .listRowBackground(ZDRColor.surface)
                }
            } footer: {
                Text("Every route enforces zero data retention unconditionally.")
                    .font(ZDRTypography.micro)
                    .foregroundStyle(ZDRColor.inkTertiary)
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(ZDRColor.rail)
        .navigationTitle("Default model")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func modelSubtitle(_ model: ZdrModelInfo) -> String {
        let contextText: String
        if model.contextWindow >= 1_000_000 {
            let millions = Double(model.contextWindow) / 1_048_576.0
            let rounded = (millions * 10).rounded() / 10
            if abs(rounded - rounded.rounded()) < 0.05 {
                contextText = "\(Int(rounded.rounded()))M context"
            } else {
                contextText = String(format: "%.1fM context", rounded)
            }
        } else {
            let kTokens = max(1, model.contextWindow / 1000)
            contextText = "\(kTokens)k context"
        }
        return "\(contextText) · Zero retention"
    }
}
