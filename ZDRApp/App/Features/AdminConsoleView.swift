import SwiftUI
import ZDRDesignSystem
import ZDRProtocol

/// Modal sheet wrapper for `AdminConsoleView`.
struct AdminConsoleSheetView: View {
    @Bindable var store: AdminStore
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            AdminConsoleView(store: store)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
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

/// Admin-only console backed by an isolated interactive session (email, password, and MFA).
/// Regular `user`, `support`, and `viewer` accounts are rejected after `GET /api/auth/me`
/// and never see the console sections or trigger polling.
struct AdminConsoleView: View {
    enum SectionTab: String, CaseIterable, Identifiable {
        case pulse
        case events
        case customers
        case pricing
        case webhook

        var id: String { rawValue }

        var title: String {
            switch self {
            case .pulse: return "Pulse"
            case .events: return "Events"
            case .customers: return "Customers"
            case .pricing: return "Pricing"
            case .webhook: return "Webhook"
            }
        }
    }

    @Bindable var store: AdminStore
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.scenePhase) private var scenePhase

    @State private var selectedTab: SectionTab
    @State private var email: String = ""
    @State private var password: String = ""
    @State private var mfaCode: String = ""
    @State private var useRecoveryCode = false
    @State private var premiumInput: String = ""
    @State private var showSignOutConfirm = false
    @State private var showApplyPricingConfirm = false
    @State private var stepUpSecret: String = ""
    @State private var stepUpMode: StepUpMode = .code
    @State private var customerSearchText: String = ""
    @State private var selectedCustomer: AdminCustomerSummary?
    @State private var showCreateCustomerForm = false
    @State private var showInvitations = false

    enum StepUpMode: String, CaseIterable, Identifiable {
        case code
        case recovery

        var id: String { rawValue }
        var label: String {
            switch self {
            case .code: return "Code"
            case .recovery: return "Recovery"
            }
        }
    }

    init(
        store: AdminStore,
        initialTab: SectionTab = .pulse,
        initialEmail: String = "",
        initialPassword: String = "",
        initialMFACode: String = "",
        initialUseRecoveryCode: Bool = false,
        initialPremiumInput: String = "",
        initialStepUpMode: StepUpMode = .code,
        initialStepUpSecret: String = ""
    ) {
        self.store = store
        _selectedTab = State(initialValue: initialTab)
        _email = State(initialValue: initialEmail)
        _password = State(initialValue: initialPassword)
        _mfaCode = State(initialValue: initialMFACode)
        _useRecoveryCode = State(initialValue: initialUseRecoveryCode)
        _premiumInput = State(initialValue: initialPremiumInput)
        _stepUpMode = State(initialValue: initialStepUpMode)
        _stepUpSecret = State(initialValue: initialStepUpSecret)
    }

    private var groupedListBackground: Color {
        colorScheme == .dark ? ZDRColor.canvas : ZDRColor.rail
    }

    private var groupedRowBackground: Color {
        colorScheme == .dark ? ZDRColor.surfaceElevated : ZDRColor.surface
    }

    var body: some View {
        Group {
            if showsCustomerSearch {
                consoleList
                    .searchable(
                        text: $customerSearchText,
                        placement: .navigationBarDrawer(displayMode: .always),
                        prompt: Text("Search name or email")
                    )
                    .onSubmit(of: .search) {
                        Task { await store.searchCustomers(customerSearchText) }
                    }
                    .onChange(of: customerSearchText) { _, next in
                        if next.isEmpty {
                            Task { await store.searchCustomers("") }
                        }
                    }
            } else {
                consoleList
            }
        }
        .listStyle(.insetGrouped)
        .listSectionSpacing(ZDRSpacing.md)
        .scrollContentBackground(.hidden)
        .background(groupedListBackground)
        .navigationTitle(store.isAuthorizedAdmin ? "Admin" : "Operator sign-in")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if store.isAuthorizedAdmin {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button(action: performRefresh) {
                        Image(systemName: "arrow.clockwise")
                    }
                    .disabled(store.isLoading)
                    .accessibilityLabel(Text("Refresh admin data"))

                    Button(role: .destructive, action: performRequestSignOut) {
                        Image(systemName: "rectangle.portrait.and.arrow.right")
                    }
                    .accessibilityLabel(Text("Sign out of admin"))
                }
            }
        }
        .refreshable {
            await store.refreshAll()
        }
        .task {
            syncPremiumInputFromStore()
            if store.isAuthorizedAdmin {
                store.startRealtimeIfEligible()
                if store.pulse == nil {
                    await store.refreshAll()
                    syncPremiumInputFromStore()
                }
            }
        }
        .task(id: selectedTab) {
            await loadSelectedTab()
        }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase != .active {
                wipeTransientSecrets()
            }
        }
        .onChange(of: store.overview?.premiumPct) { _, _ in
            if premiumInput.isEmpty {
                syncPremiumInputFromStore()
            }
        }
        .onChange(of: store.isAuthorizedAdmin) { _, authorized in
            if !authorized {
                customerSearchText = ""
            }
        }
        .onDisappear {
            wipeTransientSecrets()
        }
        .confirmationDialog(
            "Sign out of the admin session?",
            isPresented: $showSignOutConfirm,
            titleVisibility: .visible
        ) {
            Button("Sign out", role: .destructive, action: performConfirmSignOut)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This clears the admin session cookies and saved event cursor on this device.")
        }
        .confirmationDialog(
            "Apply updated pricing now?",
            isPresented: $showApplyPricingConfirm,
            titleVisibility: .visible
        ) {
            Button("Apply pricing", role: .destructive, action: performConfirmApplyPricing)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Applies the active floor and premium policy to eligible catalog models.")
        }
        .sheet(item: $store.pendingStepUpAction) { _ in
            stepUpSheet
        }
        .sheet(item: $selectedCustomer, onDismiss: { store.clearCustomerDetail() }) { customer in
            NavigationStack {
                AdminCustomerDetailView(store: store, summary: customer)
            }
            .presentationDetents([.large])
            .presentationDragIndicator(.visible)
        }
    }

    /// The customer search field only belongs to the authorized console; the
    /// sign-in screen must not show a dead search bar above the email form.
    internal var showsCustomerSearch: Bool { store.isAuthorizedAdmin }

    private var consoleList: some View {
        List {
            if let identity = store.verifiedIdentity {
                consoleContent(identity: identity)
            } else {
                signInContent
            }
        }
    }

    private func loadSelectedTab() async {
        guard store.isAuthorizedAdmin else { return }
        if selectedTab == .webhook {
            await store.loadWebhook()
        }
    }

    internal func performRefresh() {
        Task { await store.refreshAll() }
    }

    internal func performRequestSignOut() {
        showSignOutConfirm = true
    }

    internal func performConfirmSignOut() {
        Task { await store.signOut() }
    }

    internal func performConfirmApplyPricing() {
        Task { await store.applyPricing() }
    }

    internal func performSubmitMFA() {
        let submitted = mfaCode
        let recovery = useRecoveryCode
        mfaCode = ""
        Task {
            await store.submitMFA(code: recovery ? nil : submitted, recoveryCode: recovery ? submitted : nil)
            syncPremiumInputFromStore()
        }
    }

    internal func performSignIn() {
        let submittedEmail = email
        let submittedPassword = password
        password = ""
        Task {
            await store.signIn(email: submittedEmail, password: submittedPassword)
            syncPremiumInputFromStore()
        }
    }

    internal func performPasskeySignIn() {
        Task { await store.signInWithPasskey() }
    }

    internal func performStepUpWithPasskey() {
        Task { await store.completeStepUpWithPasskey() }
    }

    internal func performSavePolicy() {
        guard let value = Double(premiumInput.trimmingCharacters(in: .whitespacesAndNewlines)),
              value.isFinite, value >= 0 else {
            store.errorMessage = "Enter a non-negative premium in percentage points."
            return
        }
        Task { await store.updatePricingPolicy(premiumPct: value) }
    }

    internal func performLoadMoreCustomers() {
        Task { await store.refreshCustomers(reset: false) }
    }

    internal func performStepUpConfirm() {
        let secret = stepUpSecret
        let mode = stepUpMode
        stepUpSecret = ""
        Task {
            await store.completeStepUp(
                password: nil,
                code: mode == .code ? secret : nil,
                recoveryCode: mode == .recovery ? secret : nil
            )
        }
    }

    internal func performStepUpCancel() {
        stepUpSecret = ""
        store.pendingStepUpAction = nil
    }

    internal func wipeTransientSecrets() {
        password = ""
        mfaCode = ""
        stepUpSecret = ""
    }

    private func syncPremiumInputFromStore() {
        if let pct = store.overview?.premiumPct ?? store.economics?.constants?.premiumPct {
            premiumInput = String(format: "%.1f", pct)
        }
    }

    // MARK: - Interactive Sign-In & MFA

    @ViewBuilder
    private var signInContent: some View {
        if let error = store.errorMessage, !error.isEmpty {
            Section {
                Label(error, systemImage: "exclamationmark.triangle")
                    .font(.footnote)
                    .foregroundStyle(ZDRColor.dangerText)
            }
            .listRowBackground(groupedRowBackground)
        }

        switch store.authState {
        case .mfaRequired(let pendingEmail, _, let passkeyCount):
            Section {
                Text("Verification required for \(pendingEmail).")
                    .font(.footnote)
                    .foregroundStyle(ZDRColor.inkSecondary)

                Picker("Method", selection: $useRecoveryCode) {
                    Text("Authenticator code").tag(false)
                    Text("Recovery code").tag(true)
                }
                .pickerStyle(.segmented)

                if useRecoveryCode {
                    TextField("Recovery code", text: $mfaCode)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .font(.body.monospaced())
                        .accessibilityIdentifier("admin.mfaCodeField")
                } else {
                    TextField("6-digit code", text: $mfaCode)
                        .keyboardType(.numberPad)
                        .textContentType(.oneTimeCode)
                        .font(.body.monospacedDigit())
                        .accessibilityIdentifier("admin.mfaCodeField")
                }

                Button(action: performSubmitMFA) {
                    HStack {
                        Text(store.isSubmittingAuth ? "Verifying" : "Verify and sign in")
                        Spacer()
                        if store.isSubmittingAuth {
                            ProgressView().controlSize(.small)
                        }
                    }
                }
                .disabled(store.isSubmittingAuth || mfaCode.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .accessibilityIdentifier("admin.mfaSubmitButton")

                if passkeyCount > 0 {
                    Button(action: performPasskeySignIn) {
                        Label("Use a passkey instead", systemImage: "key.horizontal")
                    }
                    .disabled(store.isSubmittingAuth)
                    .accessibilityIdentifier("admin.mfaPasskeyButton")
                }
            } header: {
                Text("Multi-factor verification")
            }
            .listRowBackground(groupedRowBackground)

        case .signedOut, .authorized:
            Section {
                TextField("Email", text: $email)
                    .keyboardType(.emailAddress)
                    .textContentType(.username)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .accessibilityIdentifier("admin.emailField")

                SecureField("Password", text: $password)
                    .textContentType(.password)
                    .accessibilityIdentifier("admin.passwordField")

                Button(action: performSignIn) {
                    HStack {
                        Text(store.isSubmittingAuth ? "Signing in" : "Continue")
                        Spacer()
                        if store.isSubmittingAuth {
                            ProgressView().controlSize(.small)
                        }
                    }
                }
                .disabled(store.isSubmittingAuth || email.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || password.isEmpty)
                .accessibilityIdentifier("admin.signInButton")

                Button(action: performPasskeySignIn) {
                    Label("Sign in with a passkey", systemImage: "key.horizontal")
                }
                .disabled(store.isSubmittingAuth)
                .accessibilityIdentifier("admin.passkeySignInButton")
            } header: {
                Text("Interactive session")
            } footer: {
                Text("Restricted to owner and admin accounts with multi-factor authentication enabled. Passkey-only staff can sign in with a passkey. Stored separately from API keys.")
            }
            .listRowBackground(groupedRowBackground)
        }
    }

    // MARK: - Authorized Console

    @ViewBuilder
    private func consoleContent(identity: AdminVerifiedIdentity) -> some View {
        Section {
            Picker("Section", selection: $selectedTab) {
                ForEach(SectionTab.allCases) { tab in
                    Text(tab.title).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .listRowInsets(EdgeInsets(top: 8, leading: 12, bottom: 8, trailing: 12))
            .accessibilityIdentifier("admin.sectionPicker")

            HStack(spacing: ZDRSpacing.sm) {
                Circle()
                    .fill(socketDotColor)
                    .frame(width: 8, height: 8)
                Text(store.socketState.displayLabel)
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(ZDRColor.inkPrimary)
                Spacer()
                Text("\(identity.role.displayName) · \(identity.email)")
                    .font(.caption)
                    .foregroundStyle(ZDRColor.inkSecondary)
                    .lineLimit(1)
            }
        }
        .listRowBackground(groupedRowBackground)

        if let error = store.errorMessage, !error.isEmpty {
            Section {
                Label(error, systemImage: "exclamationmark.triangle")
                    .font(.footnote)
                    .foregroundStyle(ZDRColor.dangerText)
            }
            .listRowBackground(groupedRowBackground)
        }

        switch selectedTab {
        case .pulse:
            pulseSections
        case .events:
            eventsSection
        case .customers:
            customersSection
        case .pricing:
            pricingSections
        case .webhook:
            AdminWebhookSections(store: store)
        }
    }

    internal static func socketDotColor(for state: AdminSocketState) -> Color {
        switch state {
        case .connected: return ZDRColor.positive
        case .connecting, .reconnecting: return ZDRColor.warning
        case .disconnected, .revoked: return ZDRColor.inkTertiary
        }
    }

    private var socketDotColor: Color { Self.socketDotColor(for: store.socketState) }

    // MARK: Pulse

    @ViewBuilder
    private var pulseSections: some View {
        Section {
            Picker(
                "Window",
                selection: Binding(
                    get: { store.selectedWindow },
                    set: { next in Task { await store.selectWindow(next) } }
                )
            ) {
                ForEach(AdminPulseWindow.allCases) { win in
                    Text(win.displayLabel).tag(win)
                }
            }
            .pickerStyle(.segmented)
        }
        .listRowBackground(groupedRowBackground)

        if let pulse = store.pulse {
            if !pulse.degraded.isEmpty {
                Section("Degraded subsystems") {
                    Text(pulse.degraded.joined(separator: ", "))
                        .font(.footnote)
                        .foregroundStyle(ZDRColor.warning)
                }
                .listRowBackground(groupedRowBackground)
            }

            if !pulse.warnings.isEmpty {
                Section("Warnings") {
                    ForEach(pulse.warnings) { warning in
                        VStack(alignment: .leading, spacing: 2) {
                            Label(warning.title, systemImage: "exclamationmark.triangle")
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(warning.severity == "critical" || warning.severity == "error" ? ZDRColor.dangerText : ZDRColor.warning)
                            if !warning.detail.isEmpty {
                                Text(warning.detail)
                                    .font(.caption)
                                    .foregroundStyle(ZDRColor.inkSecondary)
                            }
                        }
                    }
                }
                .listRowBackground(groupedRowBackground)
            }

            Section("Totals") {
                metricRow("Revenue 24h", formatEUR(pulse.totals.revenue24hEur))
                metricRow("Cost 24h", formatEUR(pulse.totals.cost24hEur))
                metricRow("Margin 24h", formatPct(pulse.totals.margin24hPct))
                metricRow("Revenue 30d", formatEUR(pulse.totals.revenue30dEur))
                metricRow("Cost 30d", formatEUR(pulse.totals.cost30dEur))
                metricRow("Margin 30d", formatPct(pulse.totals.margin30dPct))
                metricRow("Requests 24h", pulse.totals.requests24h.formatted(.number))
                metricRow("Error rate 24h", formatPct(pulse.totals.errorRate24hPct))
                metricRow("Active accounts", "\(pulse.totals.activeAccounts)")
                metricRow("Active users 24h", "\(pulse.totals.activeUsers24h)")
                metricRow("New accounts 7d", "\(pulse.totals.newAccounts7d)")
                metricRow("Active subscriptions", "\(pulse.totals.activeSubscriptions)")
                metricRow("Running sandboxes", "\(pulse.totals.runningSandboxes)")
                metricRow("Prepaid liability", formatEUR(pulse.totals.prepaidLiabilityEur))
            }
            .listRowBackground(groupedRowBackground)

            Section {
                statusRow("Card deposits", open: pulse.rails.depositsOpen)
                statusRow("Monero", open: pulse.rails.moneroOpen)
                metricRow(
                    "Trocador",
                    pulse.rails.trocadorOpen ? "Open (A/B)" : "Closed",
                    tint: pulse.rails.trocadorOpen ? ZDRColor.positive : ZDRColor.inkSecondary
                )
                statusRow("Any rail open", open: pulse.rails.anyOpen)
                if let height = pulse.rails.moneroHeight {
                    metricRow("Monero height", "\(height)")
                }
                if let rate = pulse.rails.moneroRateEur {
                    metricRow("Monero rate", formatEUR(rate))
                }
                metricRow("Monero pending", "\(pulse.rails.moneroPendingCount)")
                if let daemon = pulse.rails.moneroDaemon, !daemon.isEmpty {
                    metricRow("Daemon", daemon)
                }
                if let err = pulse.rails.moneroLastError, !err.isEmpty {
                    Text(err)
                        .font(.caption)
                        .foregroundStyle(ZDRColor.dangerText)
                }
            } header: {
                Text("Payment rails")
            } footer: {
                Text("Trocador is locked to A and B verified providers.")
            }
            .listRowBackground(groupedRowBackground)

            Section("Monero treasury") {
                metricRow("Status", pulse.moneroTreasury.status.capitalized)
                if let balance = pulse.moneroTreasury.balanceXMR {
                    metricRow("Balance", String(format: "%.6f XMR", balance))
                }
                if let unlocked = pulse.moneroTreasury.unlockedXMR {
                    metricRow("Unlocked", String(format: "%.6f XMR", unlocked))
                }
                if let eur = pulse.moneroTreasury.balanceEur {
                    metricRow("Value", formatEUR(eur))
                }
            }
            .listRowBackground(groupedRowBackground)

            if !pulse.providerBalances.isEmpty {
                Section("Provider balances") {
                    ForEach(pulse.providerBalances) { provider in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(provider.name)
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(ZDRColor.inkPrimary)
                                if let detail = providerDetailText(provider) {
                                    Text(detail)
                                        .font(.caption)
                                        .foregroundStyle(provider.enabled ? ZDRColor.inkSecondary : ZDRColor.warning)
                                }
                            }
                            Spacer()
                            Text(providerBalanceText(provider))
                                .font(.subheadline.monospacedDigit())
                                .foregroundStyle(provider.status == "unsupported" ? ZDRColor.inkTertiary : ZDRColor.inkPrimary)
                        }
                    }
                }
                .listRowBackground(groupedRowBackground)
            }

            if !pulse.recentSales.isEmpty {
                Section("Recent sales") {
                    ForEach(pulse.recentSales.prefix(10)) { sale in
                        VStack(alignment: .leading, spacing: 2) {
                            HStack {
                                Text(sale.accountName.isEmpty ? sale.ownerEmail : sale.accountName)
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(ZDRColor.inkPrimary)
                                Spacer()
                                Text(formatEUR(sale.amountEur))
                                    .font(.subheadline.monospacedDigit())
                                    .foregroundStyle(ZDRColor.positive)
                            }
                            let meta = [sale.kind, sale.rail, sale.status, sale.planCode]
                                .compactMap { $0?.isEmpty == false ? $0 : nil }
                                .joined(separator: " · ")
                            Text(meta)
                                .font(.caption)
                                .foregroundStyle(ZDRColor.inkSecondary)
                        }
                    }
                }
                .listRowBackground(groupedRowBackground)
            }

            if !pulse.topUsers.isEmpty {
                Section("Top accounts") {
                    ForEach(pulse.topUsers.prefix(10)) { user in
                        VStack(alignment: .leading, spacing: 2) {
                            HStack {
                                Text(user.accountName.isEmpty ? user.ownerEmail : user.accountName)
                                    .font(.subheadline.weight(.medium))
                                Spacer()
                                Text(formatEUR(user.spendEur))
                                    .font(.subheadline.monospacedDigit())
                            }
                            Text("Bal \(formatEUR(user.balanceEur)) · \(user.requests.formatted(.number)) req · \(user.planCode ?? "payg")")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(ZDRColor.inkSecondary)
                        }
                    }
                }
                .listRowBackground(groupedRowBackground)
            }
        } else {
            Section {
                HStack {
                    ProgressView().controlSize(.small)
                    Text(store.isLoading ? "Loading pulse" : "Pull to load pulse.")
                        .font(.footnote)
                        .foregroundStyle(ZDRColor.inkSecondary)
                }
            }
            .listRowBackground(groupedRowBackground)
        }
    }

    // MARK: Events

    @ViewBuilder
    private var eventsSection: some View {
        Section("Live events") {
            if store.events.isEmpty {
                Text("No events recorded yet.")
                    .font(.footnote)
                    .foregroundStyle(ZDRColor.inkSecondary)
            } else {
                ForEach(store.events) { event in
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(alignment: .firstTextBaseline) {
                            Text(event.title)
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(severityColor(event.severity))
                            Spacer()
                            if let amount = event.amountEur {
                                Text(formatEUR(amount))
                                    .font(.footnote.monospacedDigit())
                                    .foregroundStyle(ZDRColor.inkPrimary)
                            }
                        }
                        if !event.detail.isEmpty {
                            Text(event.detail)
                                .font(.caption)
                                .foregroundStyle(ZDRColor.inkSecondary)
                        }
                        let meta = [
                            event.accountName,
                            event.rail,
                            event.planCode,
                            relativeTimestamp(event.createdAt)
                        ].compactMap { $0?.isEmpty == false ? $0 : nil }.joined(separator: " · ")
                        if !meta.isEmpty {
                            Text(meta)
                                .font(.caption2)
                                .foregroundStyle(ZDRColor.inkTertiary)
                        }
                    }
                }
            }
        }
        .listRowBackground(groupedRowBackground)
    }

    // MARK: Customers

    @ViewBuilder
    private var customersSection: some View {
        Section {
            Picker(
                "Sort",
                selection: Binding(
                    get: { store.customerSort },
                    set: { next in Task { await store.selectCustomerSort(next) } }
                )
            ) {
                ForEach(AdminCustomerSort.allCases) { sort in
                    Text(sort.displayLabel).tag(sort)
                }
            }
            .pickerStyle(.segmented)
        }
        .listRowBackground(groupedRowBackground)

        Section {
            Button {
                showCreateCustomerForm.toggle()
            } label: {
                Label(showCreateCustomerForm ? "Hide new customer form" : "New customer", systemImage: "person.badge.plus")
            }
            .accessibilityIdentifier("admin.customer.newButton")

            Button {
                showInvitations.toggle()
            } label: {
                Label(showInvitations ? "Hide invitations" : "Invitations", systemImage: "envelope.badge")
            }
            .accessibilityIdentifier("admin.customer.invitationsButton")
        } footer: {
            Text("Create a verified account or invite an address to register. Both actions are audited and ask for identity confirmation.")
        }
        .listRowBackground(groupedRowBackground)

        if showCreateCustomerForm {
            AdminCreateCustomerSection(store: store)
        }
        if showInvitations {
            AdminInvitationsSection(store: store)
        }

        Section("Customers") {
            if store.customers.isEmpty {
                Text(
                    store.isLoadingCustomers
                        ? "Loading customers"
                        : (store.customerSearchQuery.isEmpty ? "No customers found." : "No customers match this search.")
                )
                    .font(.footnote)
                    .foregroundStyle(ZDRColor.inkSecondary)
            } else {
                ForEach(store.customers) { customer in
                    Button {
                        store.clearCustomerDetail()
                        selectedCustomer = customer
                    } label: {
                        HStack(spacing: ZDRSpacing.sm) {
                            VStack(alignment: .leading, spacing: 2) {
                                HStack {
                                    Text(customer.name.isEmpty ? customer.email : customer.name)
                                        .font(.subheadline.weight(.medium))
                                    Spacer()
                                    Text(formatEUR(customer.spend30dEur))
                                        .font(.subheadline.monospacedDigit())
                                }
                                Text("\(customer.email) · \(customer.planCode ?? "payg")")
                                    .font(.caption)
                                    .foregroundStyle(ZDRColor.inkSecondary)
                                    .lineLimit(1)
                                Text("Bal \(formatEUR(customer.balanceEur)) · \(customer.requests30d.formatted(.number)) req 30d")
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(ZDRColor.inkTertiary)
                            }
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(ZDRColor.inkTertiary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("admin.customer.\(customer.userID)")
                }
                if store.customerSort.supportsCursorPagination, store.customersNextCursor != nil {
                    Button(action: performLoadMoreCustomers) {
                        Text(store.isLoadingCustomers ? "Loading" : "Load more")
                    }
                    .disabled(store.isLoadingCustomers)
                }
            }
        }
        .listRowBackground(groupedRowBackground)
    }

    // MARK: Pricing & Economics

    @ViewBuilder
    private var pricingSections: some View {
        let floor = store.overview?.floorMarginPct ?? store.economics?.constants?.floorPct ?? 30.0
        let premium = store.overview?.premiumPct ?? store.economics?.constants?.premiumPct
        let target = store.overview?.targetMarginPct ?? store.economics?.constants?.targetMarginPct

        Section {
            metricRow("Floor margin", formatPct(floor))
            if let premium {
                metricRow("Variable premium", String(format: "%.1f pt", premium))
            }
            if let target {
                metricRow("Target gross margin", formatPct(target))
            }
            if let mode = store.overview?.pricingMode, !mode.isEmpty {
                metricRow("Pricing mode", mode)
            }
            if let below = store.overview?.belowFloorModels {
                metricRow("Below floor models", "\(below)", tint: below > 0 ? ZDRColor.warning : ZDRColor.inkSecondary)
            }
            if let live = store.economics?.live {
                if let rev = live.usageRevenue30dEur {
                    metricRow("Usage revenue 30d", formatEUR(rev))
                }
                if let cost = live.upstreamCost30dEur {
                    metricRow("Upstream cost 30d", formatEUR(cost))
                }
                if let margin = live.contributionMargin30dPct {
                    metricRow("Contribution margin", formatPct(margin))
                }
            }
        } header: {
            Text("Dynamic economics")
        } footer: {
            Text("Fixed off-platform overhead is excluded from dynamic unit economics.")
        }
        .listRowBackground(groupedRowBackground)

        Section("Policy controls") {
            if store.isOwner {
                HStack {
                    Text("Premium (pt)")
                    Spacer()
                    TextField("16.0", text: $premiumInput)
                        .keyboardType(.decimalPad)
                        .multilineTextAlignment(.trailing)
                        .font(.body.monospacedDigit())
                        .frame(maxWidth: 100)
                        .accessibilityIdentifier("admin.premiumInput")
                }

                Button(action: performSavePolicy) {
                    Text(store.isUpdatingPricing ? "Saving" : "Save policy")
                }
                .disabled(store.isUpdatingPricing)
                .accessibilityIdentifier("admin.savePolicyButton")

                Button(role: .destructive) {
                    showApplyPricingConfirm = true
                } label: {
                    Text("Apply pricing")
                }
                .disabled(store.isUpdatingPricing)
                .accessibilityIdentifier("admin.applyPricingButton")
            } else {
                Text("Owner access is required to change pricing policy.")
                    .font(.footnote)
                    .foregroundStyle(ZDRColor.inkSecondary)
                    .accessibilityIdentifier("admin.ownerOnlyPricingNote")
            }

            if let status = store.pricingStatusMessage, !status.isEmpty {
                Text(status)
                    .font(.footnote)
                    .foregroundStyle(ZDRColor.positive)
            }
        }
        .listRowBackground(groupedRowBackground)
    }

    // MARK: Step-Up Verification Sheet

    internal var stepUpSheet: some View {
        NavigationStack {
            List {
                Section {
                    if store.pendingStepUpRequiresReauth {
                        Text("Your recent sign-in expired. Verify again to continue.")
                            .font(.footnote)
                            .foregroundStyle(ZDRColor.warning)
                            .accessibilityIdentifier("admin.stepUp.reauthNote")
                    }

                    Picker("Method", selection: $stepUpMode) {
                        ForEach(StepUpMode.allCases) { mode in
                            Text(mode.label).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)

                    if stepUpMode == .recovery {
                        TextField("Recovery code", text: $stepUpSecret)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .font(.body.monospaced())
                    } else {
                        TextField("6-digit code", text: $stepUpSecret)
                            .keyboardType(.numberPad)
                            .textContentType(.oneTimeCode)
                            .font(.body.monospacedDigit())
                    }

                    Button("Confirm", action: performStepUpConfirm)
                        .disabled(stepUpBusy || stepUpSecret.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .accessibilityIdentifier("admin.stepUp.confirmButton")

                    if store.enrolledPasskeyCount > 0 {
                        Button(action: performStepUpWithPasskey) {
                            Label("Use a passkey", systemImage: "key.horizontal")
                        }
                        .disabled(stepUpBusy)
                        .accessibilityIdentifier("admin.stepUp.passkeyButton")
                    }

                    if let error = store.errorMessage, !error.isEmpty {
                        Label(error, systemImage: "exclamationmark.triangle")
                            .font(.footnote)
                            .foregroundStyle(ZDRColor.dangerText)
                    }
                } footer: {
                    Text(stepUpFooterText)
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle(store.pendingStepUpAction?.displayTitle ?? "Confirm identity")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Cancel", action: performStepUpCancel)
                        .accessibilityIdentifier("admin.stepUp.cancelButton")
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private var stepUpBusy: Bool {
        store.isCompletingStepUp || store.isUpdatingPricing
    }

    private var stepUpFooterText: String {
        let base: String
        if store.pendingStepUpRequiresReauth {
            base = "A fresh strong-factor proof refreshes your recent sign-in and confirms this change."
        } else {
            base = "Enter an authenticator or recovery code to confirm this change. Owner-only actions also require the owner role."
        }
        if store.enrolledPasskeyCount > 0 {
            return base + " Passkey-only accounts can confirm with a passkey."
        }
        return base
    }

    // MARK: Formatting Helpers

    private func metricRow(_ title: String, _ value: String, tint: Color = ZDRColor.inkSecondary) -> some View {
        HStack {
            Text(title)
                .font(.subheadline)
                .foregroundStyle(ZDRColor.inkPrimary)
            Spacer()
            Text(value)
                .font(.subheadline.monospacedDigit())
                .foregroundStyle(tint)
                .lineLimit(1)
        }
    }

    private func statusRow(_ title: String, open: Bool) -> some View {
        metricRow(title, open ? "Open" : "Closed", tint: open ? ZDRColor.positive : ZDRColor.inkSecondary)
    }

    private func formatEUR(_ value: Double) -> String {
        value.formatted(.currency(code: "EUR"))
    }

    private func formatPct(_ value: Double) -> String {
        String(format: "%.1f%%", value)
    }

    private func providerBalanceText(_ provider: AdminProviderBalance) -> String {
        if provider.status == "unsupported" {
            return "Unsupported"
        }
        if let balance = provider.balanceUSD {
            return balance.formatted(.currency(code: provider.currency.isEmpty ? "USD" : provider.currency))
        }
        return provider.status.capitalized
    }

    private func providerDetailText(_ provider: AdminProviderBalance) -> String? {
        if !provider.enabled {
            return provider.disabledReason?.isEmpty == false ? provider.disabledReason : "Disabled"
        }
        if let err = provider.error, !err.isEmpty {
            return err
        }
        return provider.kind.isEmpty ? nil : provider.kind
    }

    private func severityColor(_ severity: String) -> Color {
        switch severity.lowercased() {
        case "critical", "error": return ZDRColor.dangerText
        case "warning", "warn": return ZDRColor.warning
        default: return ZDRColor.inkPrimary
        }
    }

    private func relativeTimestamp(_ raw: String) -> String? {
        guard let date = HostedAgentDateParsing.parse(raw) else { return nil }
        return date.formatted(.relative(presentation: .named))
    }
}
