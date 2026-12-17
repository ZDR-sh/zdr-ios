import SwiftUI
import ZDRDesignSystem
import ZDRProtocol

// MARK: - Shared row

private struct AdminInfoRow: View {
    let title: String
    let value: String
    var tint: Color = ZDRColor.inkSecondary

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title)
                .font(.subheadline)
                .foregroundStyle(ZDRColor.inkPrimary)
            Spacer(minLength: ZDRSpacing.sm)
            Text(value)
                .font(.subheadline)
                .foregroundStyle(tint)
                .multilineTextAlignment(.trailing)
        }
    }
}

// MARK: - Limits editor (PUT /api/admin/customers/{id}/limits)

/// Dedicated limits editor for the fields `PUT .../limits` replaces: the
/// concurrency and rpm overrides plus the daily and monthly spend caps in
/// nano-euros. The server accepts a whole count or null and a whole nano-euro
/// cap or null; the two cap fields are edited as decimal EUR text here.
struct AdminCustomerLimitsSection: View {
    @Bindable var store: AdminStore
    let userID: String
    let detail: AdminCustomerDetail
    let canEdit: Bool
    @Environment(\.colorScheme) private var colorScheme

    @State private var draft = AdminCustomerLimitsDraft()
    @State private var validationMessage: String?
    @State private var seededAccountID: String?

    private var rowBackground: Color {
        colorScheme == .dark ? ZDRColor.surfaceElevated : ZDRColor.surface
    }

    var body: some View {
        if let account = detail.account {
            Section {
                AdminInfoRow(title: "Concurrency", value: account.limits.concurrency.map { "\($0) \($0 == 1 ? "request" : "requests")" } ?? "Plan default")
                AdminInfoRow(title: "Rate limit", value: account.limits.rpm.map { "\($0) rpm" } ?? "Plan default")
                AdminInfoRow(title: "Daily cap", value: euroText(account.limits.dailyCapNano))
                AdminInfoRow(title: "Monthly cap", value: euroText(account.limits.monthlyCapNano))

                if canEdit {
                    TextField("Concurrency (1 to 10000)", text: $draft.concurrency)
                        .keyboardType(.numberPad)
                        .accessibilityIdentifier("admin.customer.limits.concurrencyField")
                    TextField("Requests per minute (1 to 10000000)", text: $draft.rpm)
                        .keyboardType(.numberPad)
                        .accessibilityIdentifier("admin.customer.limits.rpmField")
                    TextField("Daily cap in EUR", text: $draft.dailyCap)
                        .keyboardType(.decimalPad)
                        .accessibilityIdentifier("admin.customer.limits.dailyCapField")
                    TextField("Monthly cap in EUR", text: $draft.monthlyCap)
                        .keyboardType(.decimalPad)
                        .accessibilityIdentifier("admin.customer.limits.monthlyCapField")

                    if let validationMessage, !validationMessage.isEmpty {
                        Text(validationMessage)
                            .font(.footnote)
                            .foregroundStyle(ZDRColor.dangerText)
                            .accessibilityIdentifier("admin.customer.limits.validationMessage")
                    }

                    Button(action: save) {
                        HStack {
                            Text(store.isPerformingCustomerAction ? "Saving" : "Save limits")
                            Spacer()
                            if store.isPerformingCustomerAction {
                                ProgressView().controlSize(.small)
                            }
                        }
                    }
                    .disabled(store.isPerformingCustomerAction)
                    .accessibilityIdentifier("admin.customer.limits.saveButton")
                } else {
                    Text("Owner access is required to edit this staff account.")
                        .font(.footnote)
                        .foregroundStyle(ZDRColor.inkSecondary)
                        .accessibilityIdentifier("admin.customer.limits.readOnlyNote")
                }
            } header: {
                Text("Account limits")
            } footer: {
                if canEdit {
                    Text("Leave a field empty to clear that override. Caps are entered in euro and sent as whole nano-euros. Saving replaces all four values; zero caps clear the cap.")
                } else {
                    Text("Plan defaults apply where no override is set.")
                }
            }
            .listRowBackground(rowBackground)
            .onAppear { seed(account) }
            .onChange(of: account.id) { _, _ in seed(account) }
            .onChange(of: account.limits) { _, limits in
                draft = AdminCustomerLimitsDraft(limits: limits)
                validationMessage = nil
            }
        }
    }

    private func seed(_ account: AdminCustomerAccountDetail) {
        guard seededAccountID != account.id else { return }
        seededAccountID = account.id
        draft = AdminCustomerLimitsDraft(limits: account.limits)
    }

    private func save() {
        do {
            let action = try draft.buildAction()
            validationMessage = nil
            Task { await store.performCustomerAction(userID: userID, action: action) }
        } catch let error as AdminCustomerLimitsDraft.ValidationError {
            validationMessage = error.errorDescription
        } catch {
            validationMessage = error.localizedDescription
        }
    }

    private func euroText(_ nano: Int64?) -> String {
        guard let nano else { return "Plan default" }
        let text = AdminCustomerLimitsDraft.euroText(fromNano: nano)
        return text.isEmpty ? "No cap" : "EUR \(text)"
    }
}

// MARK: - Free models editor (PUT /api/admin/customers/{id}/free-models)

struct AdminCustomerFreeModelsSection: View {
    @Bindable var store: AdminStore
    let userID: String
    let detail: AdminCustomerDetail
    let permissions: AdminCustomerActionPermissions
    @Environment(\.colorScheme) private var colorScheme

    @State private var draftText = ""
    @State private var seededAccountID: String?

    private var rowBackground: Color {
        colorScheme == .dark ? ZDRColor.surfaceElevated : ZDRColor.surface
    }

    var body: some View {
        if let account = detail.account, permissions.isOwner || !account.freeModels.isEmpty {
            Section {
                if account.freeModels.isEmpty {
                    Text("No free-model entitlement.")
                        .font(.footnote)
                        .foregroundStyle(ZDRColor.inkSecondary)
                } else {
                    ForEach(account.freeModels, id: \.self) { slug in
                        Text(slug)
                            .font(.callout.monospaced())
                            .foregroundStyle(ZDRColor.inkPrimary)
                    }
                }

                if permissions.canEditFreeModels {
                    TextField("model-slug, another-slug", text: $draftText)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .font(.body.monospaced())
                        .accessibilityIdentifier("admin.customer.freeModels.field")
                    Button(action: save) {
                        HStack {
                            Text(store.isPerformingCustomerAction ? "Saving" : "Save free models")
                            Spacer()
                            if store.isPerformingCustomerAction {
                                ProgressView().controlSize(.small)
                            }
                        }
                    }
                    .disabled(store.isPerformingCustomerAction)
                    .accessibilityIdentifier("admin.customer.freeModels.saveButton")
                } else if permissions.isOwner == false {
                    Text("Owner access is required to edit the free-model entitlement.")
                        .font(.footnote)
                        .foregroundStyle(ZDRColor.inkSecondary)
                        .accessibilityIdentifier("admin.customer.freeModels.ownerOnlyNote")
                }
            } header: {
                Text("Free models")
            } footer: {
                if permissions.canEditFreeModels {
                    Text("Comma separated catalog model slugs. Saving replaces the whole list; leave it empty to revoke every grant. The server refuses unknown slugs. Owner only; the change asks for identity confirmation.")
                } else {
                    Text("Unpaid access to these catalog models. Owner only.")
                }
            }
            .listRowBackground(rowBackground)
            .onAppear { seed(account) }
            .onChange(of: account.id) { _, _ in seed(account) }
            .onChange(of: account.freeModels) { _, models in
                guard seededAccountID == account.id else { return }
                draftText = models.joined(separator: ", ")
            }
        }
    }

    private func seed(_ account: AdminCustomerAccountDetail) {
        guard seededAccountID != account.id else { return }
        seededAccountID = account.id
        draftText = account.freeModels.joined(separator: ", ")
    }

    private var parsedModels: [String] {
        var seen = Set<String>()
        return draftText
            .components(separatedBy: CharacterSet(charactersIn: ",\n"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    private func save() {
        let models = parsedModels
        Task { await store.performCustomerAction(userID: userID, action: .setFreeModels(models: models)) }
    }
}

// MARK: - Subscription editor (PUT /api/admin/customers/{id}/subscription)

struct AdminCustomerSubscriptionSection: View {
    @Bindable var store: AdminStore
    let userID: String
    let detail: AdminCustomerDetail
    let permissions: AdminCustomerActionPermissions
    @Environment(\.colorScheme) private var colorScheme

    @State private var plan = "starter"
    @State private var months = "1"
    @State private var note = ""
    @State private var grantBeta = false
    @State private var validationMessage: String?
    @State private var showCancelConfirm = false
    @State private var showExpireConfirm = false

    private let plans = ["starter", "pro", "max"]

    private var rowBackground: Color {
        colorScheme == .dark ? ZDRColor.surfaceElevated : ZDRColor.surface
    }

    var body: some View {
        if let account = detail.account, permissions.canManageSubscription {
            Section {
                if let subscription = account.subscription {
                    AdminInfoRow(title: "Plan", value: subscription.planCode.capitalized)
                    AdminInfoRow(title: "Status", value: subscription.status.capitalized)
                    if let price = subscription.priceEUR, !price.isEmpty {
                        AdminInfoRow(title: "Price", value: "EUR \(price)")
                    }
                    if let start = subscription.periodStart.flatMap(relative) {
                        AdminInfoRow(title: "Started", value: start)
                    }
                    if let end = subscription.periodEnd.flatMap(relative) {
                        AdminInfoRow(title: "Period ends", value: end)
                    }
                    if subscription.cancelAtPeriodEnd {
                        AdminInfoRow(title: "Renewal", value: "Cancels at period end", tint: ZDRColor.warning)
                    }
                } else {
                    Text("No live subscription.")
                        .font(.footnote)
                        .foregroundStyle(ZDRColor.inkSecondary)
                }

                Picker("Plan", selection: $plan) {
                    ForEach(plans, id: \.self) { code in
                        Text(code.capitalized).tag(code)
                    }
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("admin.customer.subscription.planPicker")

                TextField("Months (1 to 12)", text: $months)
                    .keyboardType(.numberPad)
                    .accessibilityIdentifier("admin.customer.subscription.monthsField")

                TextField("Note for the audit trail (optional)", text: $note)
                    .accessibilityIdentifier("admin.customer.subscription.noteField")

                Toggle("Grant beta membership", isOn: $grantBeta)
                    .accessibilityIdentifier("admin.customer.subscription.betaToggle")

                if let validationMessage, !validationMessage.isEmpty {
                    Text(validationMessage)
                        .font(.footnote)
                        .foregroundStyle(ZDRColor.dangerText)
                        .accessibilityIdentifier("admin.customer.subscription.validationMessage")
                }

                Button(action: grant) {
                    HStack {
                        Text(store.isPerformingCustomerAction ? "Saving" : "Grant subscription")
                        Spacer()
                        if store.isPerformingCustomerAction {
                            ProgressView().controlSize(.small)
                        }
                    }
                }
                .disabled(store.isPerformingCustomerAction)
                .accessibilityIdentifier("admin.customer.subscription.grantButton")

                if let subscription = account.subscription, subscription.status != "expired" {
                    if !subscription.cancelAtPeriodEnd, subscription.status != "canceled" {
                        Button("Cancel at period end") {
                            showCancelConfirm = true
                        }
                        .disabled(store.isPerformingCustomerAction)
                        .accessibilityIdentifier("admin.customer.subscription.cancelButton")
                    }
                    Button("End subscription now", role: .destructive) {
                        showExpireConfirm = true
                    }
                    .disabled(store.isPerformingCustomerAction)
                    .accessibilityIdentifier("admin.customer.subscription.expireButton")
                }
            } header: {
                Text("Subscription")
            } footer: {
                Text("Offline subscription lifecycle management. Grant, cancel and end are owner-only and ask for identity confirmation. A grant defaults to one calendar month and accepts 1 to 12 months.")
            }
            .listRowBackground(rowBackground)
            .confirmationDialog(
                "Cancel this subscription at period end?",
                isPresented: $showCancelConfirm,
                titleVisibility: .visible
            ) {
                Button("Cancel at period end") { dispatch(.cancel) }
                Button("Keep subscription", role: .cancel) {}
            } message: {
                Text("The customer keeps access until the current period ends and is not renewed.")
            }
            .confirmationDialog(
                "End this subscription now?",
                isPresented: $showExpireConfirm,
                titleVisibility: .visible
            ) {
                Button("End subscription", role: .destructive) { dispatch(.expire) }
                Button("Keep subscription", role: .cancel) {}
            } message: {
                Text("The plan ends immediately instead of at the period end.")
            }
        }
    }

    private func grant() {
        let parsed = Int(months.trimmingCharacters(in: .whitespacesAndNewlines)) ?? -1
        guard (1...12).contains(parsed) else {
            validationMessage = "Months must be a whole number from 1 to 12."
            return
        }
        validationMessage = nil
        let trimmedNote = note.trimmingCharacters(in: .whitespacesAndNewlines)
        dispatch(.grant, months: parsed, note: trimmedNote.isEmpty ? nil : trimmedNote)
    }

    private func dispatch(_ action: AdminSubscriptionMutation.Action, months: Int? = nil, note: String? = nil) {
        guard let accountID = detail.account?.id, !accountID.isEmpty else {
            validationMessage = "This customer has no account to attach a subscription to."
            return
        }
        let mutation = AdminSubscriptionMutation(
            action: action,
            accountID: accountID,
            planCode: action == .grant ? plan : nil,
            months: action == .grant ? (months ?? 1) : nil,
            grantBeta: action == .grant ? grantBeta : false,
            note: note
        )
        Task { await store.performCustomerAction(userID: userID, action: .setSubscription(mutation)) }
    }

    private func relative(_ raw: String) -> String? {
        guard let date = HostedAgentDateParsing.parse(raw) else { return nil }
        return date.formatted(.relative(presentation: .named))
    }
}

// MARK: - Close / erase lifecycle

struct AdminCustomerLifecycleSection: View {
    @Bindable var store: AdminStore
    let userID: String
    let detail: AdminCustomerDetail
    let permissions: AdminCustomerActionPermissions
    @Environment(\.colorScheme) private var colorScheme

    @State private var showCloseForm = false
    @State private var closeConfirm = ""
    @State private var closeReason = ""
    @State private var closeWithCredit = false
    @State private var closeValidation: String?

    @State private var showEraseForm = false
    @State private var eraseConfirm = ""
    @State private var eraseReason = ""
    @State private var eraseWithCredit = false
    @State private var eraseValidation: String?

    private var rowBackground: Color {
        colorScheme == .dark ? ZDRColor.surfaceElevated : ZDRColor.surface
    }

    private var email: String { detail.person.email }

    var body: some View {
        if permissions.canCloseAccount || permissions.canDeleteCustomer {
            Section {
                if permissions.canCloseAccount {
                    if showCloseForm {
                        closeForm
                    } else {
                        Button("Close account", role: .destructive) {
                            closeValidation = nil
                            showCloseForm = true
                        }
                        .accessibilityIdentifier("admin.customer.closeButton")
                    }
                }

                if permissions.canDeleteCustomer {
                    if showEraseForm {
                        eraseForm
                    } else {
                        Button("Delete and erase customer", role: .destructive) {
                            eraseValidation = nil
                            showEraseForm = true
                        }
                        .accessibilityIdentifier("admin.customer.eraseButton")
                    }
                }
            } header: {
                Text("Close or erase")
            } footer: {
                Text("Closing ends an active account and starts its ninety-day record window. Erasing closes every account the person owns and removes their personal data now while keeping financial records. Both ask for identity confirmation.")
            }
            .listRowBackground(rowBackground)
        }
    }

    @ViewBuilder
    private var closeForm: some View {
        VStack(alignment: .leading, spacing: ZDRSpacing.xs) {
            Text("Type \(email) to confirm closing the account.")
                .font(.footnote)
                .foregroundStyle(ZDRColor.inkSecondary)
            TextField("Customer email", text: $closeConfirm)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.emailAddress)
                .accessibilityIdentifier("admin.customer.closeConfirmField")
            TextField("Reason (required)", text: $closeReason)
                .accessibilityIdentifier("admin.customer.closeReasonField")
            Toggle("Credit settled out of band", isOn: $closeWithCredit)
                .accessibilityIdentifier("admin.customer.closeCreditToggle")
            if let closeValidation, !closeValidation.isEmpty {
                Text(closeValidation)
                    .font(.footnote)
                    .foregroundStyle(ZDRColor.dangerText)
                    .accessibilityIdentifier("admin.customer.closeValidationMessage")
            }
            HStack(spacing: ZDRSpacing.sm) {
                Button("Confirm close", role: .destructive) { submitClose() }
                    .disabled(store.isPerformingCustomerAction)
                    .accessibilityIdentifier("admin.customer.closeSubmitButton")
                Button("Cancel") {
                    showCloseForm = false
                    closeConfirm = ""
                    closeReason = ""
                    closeWithCredit = false
                }
                .accessibilityIdentifier("admin.customer.closeCancelButton")
            }
        }
    }

    @ViewBuilder
    private var eraseForm: some View {
        VStack(alignment: .leading, spacing: ZDRSpacing.xs) {
            Text("Type \(email) to confirm the permanent erasure. This cannot be undone.")
                .font(.footnote)
                .foregroundStyle(ZDRColor.inkSecondary)
            TextField("Customer email", text: $eraseConfirm)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.emailAddress)
                .accessibilityIdentifier("admin.customer.eraseConfirmField")
            TextField("Reason (optional)", text: $eraseReason)
                .accessibilityIdentifier("admin.customer.eraseReasonField")
            Toggle("Credit settled out of band", isOn: $eraseWithCredit)
                .accessibilityIdentifier("admin.customer.eraseCreditToggle")
            if let eraseValidation, !eraseValidation.isEmpty {
                Text(eraseValidation)
                    .font(.footnote)
                    .foregroundStyle(ZDRColor.dangerText)
                    .accessibilityIdentifier("admin.customer.eraseValidationMessage")
            }
            HStack(spacing: ZDRSpacing.sm) {
                Button("Erase customer", role: .destructive) { submitErase() }
                    .disabled(store.isPerformingCustomerAction)
                    .accessibilityIdentifier("admin.customer.eraseSubmitButton")
                Button("Cancel") {
                    showEraseForm = false
                    eraseConfirm = ""
                    eraseReason = ""
                    eraseWithCredit = false
                }
                .accessibilityIdentifier("admin.customer.eraseCancelButton")
            }
        }
    }

    private func submitClose() {
        let confirm = closeConfirm.trimmingCharacters(in: .whitespacesAndNewlines)
        let reason = closeReason.trimmingCharacters(in: .whitespacesAndNewlines)
        guard confirm.caseInsensitiveCompare(email) == .orderedSame else {
            closeValidation = "Type the customer's email address to confirm."
            return
        }
        guard !reason.isEmpty else {
            closeValidation = "Enter a reason for closing the account."
            return
        }
        closeValidation = nil
        Task {
            await store.performCustomerAction(
                userID: userID,
                action: .close(confirm: confirm, reason: reason, closeWithCredit: closeWithCredit)
            )
        }
    }

    private func submitErase() {
        let confirm = eraseConfirm.trimmingCharacters(in: .whitespacesAndNewlines)
        let reason = eraseReason.trimmingCharacters(in: .whitespacesAndNewlines)
        if detail.person.status != "deleted", confirm.caseInsensitiveCompare(email) != .orderedSame {
            eraseValidation = "Type the customer's email address to confirm."
            return
        }
        eraseValidation = nil
        Task {
            await store.performCustomerAction(
                userID: userID,
                action: .delete(confirm: confirm, reason: reason, closeWithCredit: eraseWithCredit)
            )
        }
    }
}
