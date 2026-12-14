import SwiftUI
import ZDRCrypto
import ZDRDesignSystem
import ZDRProtocol

/// Modal sheet wrapper for `AccountHubView`, used by `ActiveCoordinatorSheet.accountHub`
/// and `--qa-scene account-hub`.
struct AccountHubSheetView: View {
    @Bindable var coordinator: HarnessCoordinator
    var onOpenTargets: (() -> Void)? = nil
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            AccountHubView(coordinator: coordinator, onOpenTargets: onOpenTargets)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button(action: dismiss.callAsFunction) {
                            Image(systemName: "xmark")
                        }
                        .accessibilityLabel(Text("Close"))
                    }
                }
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
    }
}

/// Account, read-only usage, beta access, and hosted agent entry point in one calm
/// native iOS grouped list.
struct AccountHubView: View {
    @Bindable var coordinator: HarnessCoordinator
    var onOpenTargets: (() -> Void)? = nil

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    @ScaledMetric(relativeTo: .body) private var iconColumnWidth: CGFloat = 24

    @State private var activeAuthModal: AuthModal?
    @State private var showSignOutConfirmation = false
    @State private var isRefreshingAccount: Bool
    @State private var refreshErrorMessage: String?
    @State private var didCopyDeviceCode: Bool
    @State private var copyResetTask: Task<Void, Never>?

    init(
        coordinator: HarnessCoordinator,
        onOpenTargets: (() -> Void)? = nil,
        initialIsRefreshingAccount: Bool = false,
        initialRefreshErrorMessage: String? = nil,
        initialDidCopyDeviceCode: Bool = false
    ) {
        self.coordinator = coordinator
        self.onOpenTargets = onOpenTargets
        _isRefreshingAccount = State(initialValue: initialIsRefreshingAccount)
        _refreshErrorMessage = State(initialValue: initialRefreshErrorMessage)
        _didCopyDeviceCode = State(initialValue: initialDidCopyDeviceCode)
    }

    enum AuthModal: String, Identifiable {
        case deviceLogin
        case apiKey

        var id: String { rawValue }
    }

    private var groupedListBackground: Color {
        colorScheme == .dark ? ZDRColor.canvas : ZDRColor.rail
    }

    private var groupedRowBackground: Color {
        colorScheme == .dark ? ZDRColor.surfaceElevated : ZDRColor.surface
    }

    var body: some View {
        List {
            accountSection
            if coordinator.isCloudSignedIn {
                usageSection
                betaSection
            }
            agentSection
        }
        .listStyle(.insetGrouped)
        .listSectionSpacing(ZDRSpacing.lg)
        .scrollContentBackground(.hidden)
        .background(groupedListBackground)
        .zdrSoftScrollEdge()
        .navigationTitle("Account")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable(action: performRefresh)
        .task {
            await performRefresh()
        }
        .onDisappear {
            copyResetTask?.cancel()
            copyResetTask = nil
        }
        .sheet(item: $activeAuthModal) { modal in
            authModalSheetView(for: modal)
        }
        .confirmationDialog(
            "Sign out of ZDR.sh?",
            isPresented: $showSignOutConfirmation,
            titleVisibility: .visible
        ) {
            signOutConfirmationActions
        } message: {
            Text("The agent keeps running. This device forgets the account key until you sign in again.")
        }
    }

    @ViewBuilder
    internal func authModalSheetView(for modal: AuthModal) -> some View {
        switch modal {
        case .deviceLogin:
            DeviceLoginSheetView(coordinator: coordinator)
        case .apiKey:
            ManualAPIKeySheetView(coordinator: coordinator)
        }
    }

    @ViewBuilder
    internal var signOutConfirmationActions: some View {
        Button("Sign out", role: .destructive, action: performConfirmSignOut)
        Button("Cancel", role: .cancel) {}
    }

    // MARK: Account

    @ViewBuilder
    private var accountSection: some View {
        Section {
            switch coordinator.cloudAuthState {
            case .signedIn(let email, let accountName, _):
                HStack(alignment: .center, spacing: ZDRSpacing.sm) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(accountName)
                            .font(.headline)
                            .foregroundStyle(ZDRColor.inkPrimary)
                        Text(email)
                            .font(.subheadline)
                            .foregroundStyle(ZDRColor.inkSecondary)
                        if let profile = coordinator.accountProfile, !profile.slug.isEmpty {
                            Text(profile.slug)
                                .font(.caption)
                                .foregroundStyle(ZDRColor.inkTertiary)
                        }
                    }
                    Spacer(minLength: 0)
                    if isRefreshingAccount {
                        ProgressView()
                            .controlSize(.small)
                            .accessibilityLabel(Text("Refreshing account"))
                    }
                }
                .padding(.vertical, 2)

                if let balance = coordinator.accountBalanceEur {
                    labeledMetricRow(
                        icon: "creditcard",
                        title: "Balance",
                        value: balance.formatted(.currency(code: "EUR")),
                        valueColor: ZDRColor.inkPrimary,
                        monospacedDigits: true
                    )
                    .accessibilityIdentifier("account.balanceRow")
                }

                if let refreshErrorMessage {
                    HStack(alignment: .top, spacing: ZDRSpacing.sm) {
                        rowIcon("exclamationmark.circle", color: ZDRColor.warning)
                            .padding(.top, 2)
                        Text(refreshErrorMessage)
                            .font(.footnote)
                            .foregroundStyle(ZDRColor.inkSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .accessibilityIdentifier("account.refreshErrorRow")
                }

                Button(role: .destructive, action: performRequestSignOut) {
                    HStack(spacing: ZDRSpacing.sm) {
                        rowIcon("rectangle.portrait.and.arrow.right", color: ZDRColor.danger)
                        Text("Sign out")
                            .font(.body)
                            .foregroundStyle(ZDRColor.dangerText)
                    }
                }
                .accessibilityIdentifier("account.signOutButton")

            case .authorizing(let code, _, _):
                HStack(spacing: ZDRSpacing.sm) {
                    ProgressView()
                    Text("Waiting for \(code) to be confirmed")
                        .font(.subheadline)
                        .foregroundStyle(ZDRColor.inkPrimary)
                }

                Button(action: performOpenDeviceLogin) {
                    HStack(spacing: ZDRSpacing.sm) {
                        rowIcon("arrow.right.circle", color: ZDRColor.inkPrimary)
                        Text("Resume sign-in")
                            .font(.body.weight(.medium))
                            .foregroundStyle(ZDRColor.inkPrimary)
                    }
                }
                .accessibilityIdentifier("account.resumeSignInButton")

                Button { copyDeviceCode(code) } label: {
                    HStack(spacing: ZDRSpacing.sm) {
                        rowIcon(didCopyDeviceCode ? "checkmark" : "doc.on.doc", color: didCopyDeviceCode ? ZDRColor.positive : ZDRColor.inkSecondary)
                        Text(didCopyDeviceCode ? "Code copied" : "Copy code")
                            .font(.body)
                            .foregroundStyle(didCopyDeviceCode ? ZDRColor.positive : ZDRColor.inkPrimary)
                    }
                }
                .accessibilityIdentifier("account.copyCodeButton")

                Button("Cancel sign-in", role: .destructive, action: performCancelDeviceLogin)

            case .signedOut:
                Button(action: performOpenDeviceLogin) {
                    HStack(spacing: ZDRSpacing.sm) {
                        rowIcon("arrow.right.circle", color: ZDRColor.inkPrimary)
                        Text("Sign in with ZDR.sh")
                            .font(.body.weight(.medium))
                            .foregroundStyle(ZDRColor.inkPrimary)
                    }
                }
                .accessibilityIdentifier("account.signInButton")

                Button(action: performOpenAPIKeyModal) {
                    HStack(spacing: ZDRSpacing.sm) {
                        rowIcon("key")
                        Text("Enter API key")
                            .font(.body)
                            .foregroundStyle(ZDRColor.inkPrimary)
                    }
                }
                .accessibilityIdentifier("account.apiKeyButton")
            }
        } header: {
            sectionHeader("Account")
        } footer: {
            Text("The account your device talks to ZDR with. Zero retention is enforced per request.")
        }
        .listRowBackground(groupedRowBackground)
        .listRowSeparatorTint(ZDRColor.hairline)
    }

    // MARK: Usage

    @ViewBuilder
    private var usageSection: some View {
        Section {
            if let usage = coordinator.usageSummary {
                usageRow("Requests today", value: usage.today.requests.formatted(.number))
                    .accessibilityIdentifier("account.requestsTodayRow")
                usageRow("Tokens today", value: usage.today.tokens.formatted(.number))
                    .accessibilityIdentifier("account.tokensTodayRow")
                if let spend = Double(usage.today.spendEur) {
                    usageRow("Spend today", value: spend.formatted(.currency(code: "EUR")))
                        .accessibilityIdentifier("account.spendTodayRow")
                }
                if let plan = usage.plan, plan.allowance.limit > 0 {
                    usageRow(
                        "Plan allowance",
                        value: "\(plan.allowance.used.formatted(.number)) / \(plan.allowance.limit.formatted(.number))"
                    )
                    .accessibilityIdentifier("account.planAllowanceRow")
                    if !plan.allowance.resetAt.isEmpty {
                        Text(Self.formattedResetLabel(plan.allowance.resetAt))
                            .font(.caption)
                            .foregroundStyle(ZDRColor.inkTertiary)
                    }
                }
                if usage.offlineFallback {
                    Label("Live usage is unavailable. Showing the last known values.", systemImage: "wifi.slash")
                        .font(.footnote)
                        .foregroundStyle(ZDRColor.warning)
                }
            } else if coordinator.isCloudSignedIn {
                Button { Task { await performRefresh() } } label: {
                    HStack(spacing: ZDRSpacing.sm) {
                        if isRefreshingAccount {
                            ProgressView()
                                .controlSize(.small)
                                .frame(width: iconColumnWidth, alignment: .center)
                        } else {
                            rowIcon("arrow.clockwise")
                        }
                        Text(isRefreshingAccount ? "Loading usage" : "Load usage")
                            .font(.body)
                            .foregroundStyle(ZDRColor.inkPrimary)
                    }
                }
                .disabled(isRefreshingAccount)
            } else {
                Text("Sign in to see usage.")
                    .font(.footnote)
                    .foregroundStyle(ZDRColor.inkSecondary)
            }
        } header: {
            sectionHeader("Usage")
        } footer: {
            Text("Counts are the account's own usage, not estimates.")
        }
        .listRowBackground(groupedRowBackground)
        .listRowSeparatorTint(ZDRColor.hairline)
    }

    @ViewBuilder
    private func usageRow(_ title: String, value: String) -> some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.body)
                        .foregroundStyle(ZDRColor.inkPrimary)
                    Text(value)
                        .font(.body.monospacedDigit())
                        .foregroundStyle(ZDRColor.inkSecondary)
                }
            } else {
                HStack {
                    Text(title)
                        .font(.body)
                        .foregroundStyle(ZDRColor.inkPrimary)
                    Spacer()
                    Text(value)
                        .font(.body.monospacedDigit())
                        .foregroundStyle(ZDRColor.inkSecondary)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: Beta

    @ViewBuilder
    private var betaSection: some View {
        Section {
            if let beta = coordinator.cloudBetaStatus {
                labeledMetricRow(
                    icon: "testtube.2",
                    title: "Beta program",
                    value: beta.member ? "Member" : "Not a member",
                    valueColor: beta.member ? ZDRColor.positive : ZDRColor.inkSecondary
                )
                labeledMetricRow(
                    icon: "switch.2",
                    title: "Feature switch",
                    value: beta.product && beta.enabled ? "On" : "Off",
                    valueColor: beta.product && beta.enabled ? ZDRColor.positive : ZDRColor.inkSecondary
                )
                if !beta.features.isEmpty {
                    let features = beta.displayFeatures.joined(separator: ", ")
                    Text(features)
                        .font(.caption)
                        .foregroundStyle(ZDRColor.inkTertiary)
                }
            } else {
                Text("Beta state is not available yet.")
                    .font(.footnote)
                    .foregroundStyle(ZDRColor.inkSecondary)
            }

            if coordinator.cloudBetaEnabled {
                Button {
                    if let onOpenTargets {
                        onOpenTargets()
                    } else {
                        coordinator.activeSheet = .harnessSwitcher
                    }
                } label: {
                    HStack(spacing: ZDRSpacing.sm) {
                        labeledMetricRow(
                            icon: "shippingbox",
                            title: "Cloud sandboxes",
                            value: "\(coordinator.cloudSandboxes.count)",
                            valueColor: ZDRColor.inkSecondary,
                            monospacedDigits: true
                        )
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(ZDRColor.inkTertiary)
                            .accessibilityHidden(true)
                    }
                }
                .accessibilityIdentifier("account.cloudSandboxesRow")
            }
        } header: {
            sectionHeader("Beta client")
        } footer: {
            Text("Beta features are enabled per account. A switch that is off is not a bug.")
        }
        .listRowBackground(groupedRowBackground)
        .listRowSeparatorTint(ZDRColor.hairline)
    }

    // MARK: Agent

    private var agentSection: some View {
        Section {
            NavigationLink {
                HostedAgentView(
                    store: coordinator.hostedAgentStore(),
                    onRequestSignIn: { activeAuthModal = .deviceLogin },
                    disableKeyboardLearning: coordinator.disableKeyboardLearning
                )
                .navigationTitle("Hosted agent")
                .navigationBarTitleDisplayMode(.inline)
            } label: {
                HStack(alignment: .center, spacing: ZDRSpacing.sm) {
                    rowIcon("sparkles")
                    VStack(alignment: .leading, spacing: 2) {
                        Text(hostedAgentTitle)
                            .font(.body)
                            .foregroundStyle(ZDRColor.inkPrimary)
                        Text(hostedAgentSubtitle)
                            .font(.footnote)
                            .foregroundStyle(ZDRColor.inkSecondary)
                    }
                }
            }
            .accessibilityIdentifier("account.hostedAgentRow")
        } header: {
            sectionHeader("Hosted agent")
        } footer: {
            Text("Your agent's runs, approvals and conversation in one place.")
        }
        .listRowBackground(groupedRowBackground)
        .listRowSeparatorTint(ZDRColor.hairline)
    }

    private var hostedAgentTitle: String {
        if coordinator.isCloudSignedIn {
            return "Open your agent"
        }
        return "Sign in to reach your agent"
    }

    private var hostedAgentSubtitle: String {
        if coordinator.isCloudSignedIn {
            return "Runs, approvals and the conversation."
        }
        return "Your agent runs on the account above."
    }

    // MARK: Row helpers

    @ViewBuilder
    private func labeledMetricRow(
        icon: String,
        title: String,
        value: String,
        valueColor: Color,
        monospacedDigits: Bool = false
    ) -> some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                HStack(alignment: .top, spacing: ZDRSpacing.sm) {
                    rowIcon(icon)
                        .padding(.top, 2)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title)
                            .font(.body)
                            .foregroundStyle(ZDRColor.inkPrimary)
                        Text(value)
                            .font(monospacedDigits ? .subheadline.monospacedDigit() : .subheadline)
                            .foregroundStyle(valueColor)
                    }
                }
            } else {
                HStack(spacing: ZDRSpacing.sm) {
                    rowIcon(icon)
                    Text(title)
                        .font(.body)
                        .foregroundStyle(ZDRColor.inkPrimary)
                    Spacer()
                    Text(value)
                        .font(monospacedDigits ? .subheadline.monospacedDigit() : .subheadline)
                        .foregroundStyle(valueColor)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func rowIcon(_ systemName: String, color: Color = ZDRColor.inkSecondary) -> some View {
        Image(systemName: systemName)
            .font(.body)
            .foregroundStyle(color)
            .frame(width: iconColumnWidth, alignment: .center)
            .accessibilityHidden(true)
    }

    private func sectionHeader(_ title: String) -> some View {
        Text(title)
            .font(.footnote.weight(.medium))
            .foregroundStyle(ZDRColor.inkSecondary)
            .textCase(nil)
    }

    internal func performRequestSignOut() {
        showSignOutConfirmation = true
    }

    internal func performConfirmSignOut() {
        Task { await coordinator.signOutCloud() }
    }

    internal func performOpenDeviceLogin() {
        activeAuthModal = .deviceLogin
    }

    internal func performOpenAPIKeyModal() {
        activeAuthModal = .apiKey
    }

    internal func performCancelDeviceLogin() {
        coordinator.cancelCloudDeviceLogin()
    }

    internal func performRefresh() async {
        guard coordinator.isCloudSignedIn, !coordinator.isRunningQAScene else { return }
        guard !isRefreshingAccount else { return }
        isRefreshingAccount = true
        refreshErrorMessage = nil
        defer { isRefreshingAccount = false }
        await coordinator.refreshAccountAndUsage()
        if coordinator.accountProfile == nil && coordinator.usageSummary == nil {
            refreshErrorMessage = "Could not refresh account details right now. Pull down to try again."
        }
    }

    internal func copyDeviceCode(_ code: String, resetDelay: Duration = .seconds(1.8)) {
        SafePasteboard.copySensitive(code)
        didCopyDeviceCode = true
        copyResetTask?.cancel()
        copyResetTask = Task { @MainActor in
            try? await Task.sleep(for: resetDelay)
            guard !Task.isCancelled else { return }
            didCopyDeviceCode = false
        }
    }

    nonisolated static func formattedResetLabel(_ raw: String) -> String {
        if let date = HostedAgentDateParsing.parse(raw) {
            return "Resets \(date.formatted(date: .abbreviated, time: .omitted))"
        }
        return "Resets \(raw)"
    }
}
