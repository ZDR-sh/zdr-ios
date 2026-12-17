import SwiftUI
import ZDRDesignSystem
import ZDRProtocol

/// Operator customer profile and management actions backed by the zdr.sh admin
/// API. Reads the live detail record and performs audited customer actions.
struct AdminCustomerDetailView: View {
    @Bindable var store: AdminStore
    let summary: AdminCustomerSummary
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dismiss) private var dismiss

    @State private var reason = ""
    @State private var showSuspendAlert = false
    @State private var showVerifyAlert = false
    @State private var showResetFactorsAlert = false
    @State private var showLogoutConfirm = false

    private let roles = ["user", "support", "admin", "viewer", "owner"]

    private var groupedBackground: Color {
        colorScheme == .dark ? ZDRColor.canvas : ZDRColor.rail
    }

    private var rowBackground: Color {
        colorScheme == .dark ? ZDRColor.surfaceElevated : ZDRColor.surface
    }

    var body: some View {
        List {
            if let message = store.customerActionMessage, !message.isEmpty {
                Section {
                    Label(message, systemImage: "checkmark.circle")
                        .font(.footnote)
                        .foregroundStyle(ZDRColor.positive)
                        .accessibilityIdentifier("admin.customer.actionMessage")
                }
                .listRowBackground(rowBackground)
            }
            if let error = store.errorMessage, !error.isEmpty {
                Section {
                    Label(error, systemImage: "exclamationmark.triangle")
                        .font(.footnote)
                        .foregroundStyle(ZDRColor.dangerText)
                }
                .listRowBackground(rowBackground)
            }

            if let detail = store.selectedCustomerDetail {
                let permissions = permissions(for: detail)
                personSection(detail)
                accountSection(detail)
                securitySection(detail)
                usageSection(detail)
                AdminCustomerLimitsSection(
                    store: store,
                    userID: summary.userID,
                    detail: detail,
                    canEdit: permissions.canEditLimits
                )
                AdminCustomerFreeModelsSection(
                    store: store,
                    userID: summary.userID,
                    detail: detail,
                    permissions: permissions
                )
                AdminCustomerSubscriptionSection(
                    store: store,
                    userID: summary.userID,
                    detail: detail,
                    permissions: permissions
                )
                AdminCustomerLifecycleSection(
                    store: store,
                    userID: summary.userID,
                    detail: detail,
                    permissions: permissions
                )
                actionsSection(detail, permissions: permissions)
            } else if store.isLoadingCustomerDetail {
                Section {
                    HStack(spacing: ZDRSpacing.sm) {
                        ProgressView()
                        Text("Loading customer")
                            .font(.footnote)
                            .foregroundStyle(ZDRColor.inkSecondary)
                    }
                }
                .listRowBackground(rowBackground)
            } else {
                Section {
                    Text("Customer details are not available.")
                        .font(.footnote)
                        .foregroundStyle(ZDRColor.inkSecondary)
                }
                .listRowBackground(rowBackground)
            }
        }
        .listStyle(.insetGrouped)
        .listSectionSpacing(ZDRSpacing.md)
        .scrollContentBackground(.hidden)
        .background(groupedBackground)
        .navigationTitle(summary.name.isEmpty ? summary.email : summary.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button(action: dismiss.callAsFunction) {
                    Image(systemName: "xmark")
                }
                .accessibilityLabel(Text("Close"))
            }
        }
        .refreshable {
            await store.loadCustomerDetail(userID: summary.userID)
        }
        .task(id: summary.userID) {
            await store.loadCustomerDetail(userID: summary.userID)
        }
        .alert("Suspend customer", isPresented: $showSuspendAlert) {
            TextField("Reason", text: $reason)
            Button("Cancel", role: .cancel) { reason = "" }
            Button("Suspend", role: .destructive) {
                let text = reason
                reason = ""
                Task { await store.performCustomerAction(userID: summary.userID, action: .suspend(reason: text)) }
            }
            .disabled(reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        } message: {
            Text("The customer will be signed out and cannot sign in until reactivated.")
        }
        .alert("Mark email verified", isPresented: $showVerifyAlert) {
            TextField("Reason", text: $reason)
            Button("Cancel", role: .cancel) { reason = "" }
            Button("Verify") {
                let text = reason
                reason = ""
                Task { await store.performCustomerAction(userID: summary.userID, action: .verify(reason: text)) }
            }
            .disabled(reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        } message: {
            Text("Records the reason in the operator audit trail and issues a password reset link.")
        }
        .alert("Reset second factors", isPresented: $showResetFactorsAlert) {
            TextField("Reason", text: $reason)
            Button("Cancel", role: .cancel) { reason = "" }
            Button("Reset", role: .destructive) {
                let text = reason
                reason = ""
                Task {
                    await store.performCustomerAction(
                        userID: summary.userID,
                        action: .resetFactors(reason: text, acknowledgeNoNotice: true)
                    )
                }
            }
            .disabled(reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        } message: {
            Text("Removes authenticator enrollment, passkeys, recovery codes, and active sessions.")
        }
        .confirmationDialog(
            "Sign this customer out everywhere?",
            isPresented: $showLogoutConfirm,
            titleVisibility: .visible
        ) {
            Button("Sign out everywhere", role: .destructive) {
                Task { await store.performCustomerAction(userID: summary.userID, action: .logoutAll) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Every active browser and API session for this customer is revoked immediately.")
        }
    }

    @ViewBuilder
    private func personSection(_ detail: AdminCustomerDetail) -> some View {
        Section("Customer") {
            row("Name", detail.person.name.isEmpty ? "Not set" : detail.person.name)
            row("Email", detail.person.email)
            row("Role", detail.person.staffRole.capitalized)
            row("Account status", detail.person.status.capitalized)
            row("Email verified", detail.person.emailVerified ? "Yes" : "No")
            if !detail.person.createdAt.isEmpty {
                row("Joined", relative(detail.person.createdAt) ?? detail.person.createdAt)
            }
            if let seen = detail.person.lastSeenAt.flatMap(relative) {
                row("Last seen", seen)
            }
        }
        .listRowBackground(rowBackground)
    }

    @ViewBuilder
    private func accountSection(_ detail: AdminCustomerDetail) -> some View {
        if let account = detail.account {
            Section("Account") {
                row("Name", account.name.isEmpty ? "Unnamed" : account.name)
                row("Kind", account.kind.capitalized)
                row("Status", account.accountStatus.capitalized)
                if account.billingSuspended {
                    row("Billing hold", "Suspended", tint: ZDRColor.warning)
                }
                if account.disputedPayments > 0 {
                    row("Disputed payments", "\(account.disputedPayments)", tint: ZDRColor.dangerText)
                }
                row("Balance", currency(account.wallet.balanceEur))
                row("Held", currency(account.wallet.holdsEur))
                if let subscription = account.subscription {
                    row("Subscription", "\(subscription.planCode) · \(subscription.status)")
                    if let end = subscription.periodEnd.flatMap(relative) {
                        row("Period ends", end)
                    }
                } else {
                    row("Subscription", "None")
                }
                row("Free models", account.freeModels.isEmpty ? "None" : account.freeModels.joined(separator: ", "))
                row("Concurrency limit", limitText(account.limits.concurrency))
                row("Rate limit", account.limits.rpm.map { "\($0) rpm" } ?? "Plan default")
            }
            .listRowBackground(rowBackground)
        }
    }

    @ViewBuilder
    private func securitySection(_ detail: AdminCustomerDetail) -> some View {
        Section("Security and API keys") {
            row("Authenticator", detail.mfa.totp ? "Enrolled" : "Not enrolled")
            row("Passkeys", "\(detail.mfa.passkeys)")
            row("API keys", "\(detail.keys.active) active · \(detail.keys.total) total")
            if detail.keys.revoked > 0 {
                row("Revoked keys", "\(detail.keys.revoked)")
            }
        }
        .listRowBackground(rowBackground)
    }

    @ViewBuilder
    private func usageSection(_ detail: AdminCustomerDetail) -> some View {
        Section("Usage, 30 days") {
            row("Requests", detail.usage30d.requests.formatted(.number))
            row("Spend", currency(detail.usage30d.spendEur))
            row("Input tokens", detail.usage30d.inTokens.formatted(.number))
            row("Output tokens", detail.usage30d.outTokens.formatted(.number))
        }
        .listRowBackground(rowBackground)
    }

    private func permissions(for detail: AdminCustomerDetail) -> AdminCustomerActionPermissions {
        AdminCustomerActionPermissions(
            role: store.verifiedIdentity?.role ?? .unknown,
            viewerUserID: store.verifiedIdentity?.userID ?? "",
            detail: detail
        )
    }

    @ViewBuilder
    private func actionsSection(_ detail: AdminCustomerDetail, permissions: AdminCustomerActionPermissions) -> some View {
        Section {
            if permissions.canUnsuspend {
                Button("Reactivate customer") {
                    Task { await store.performCustomerAction(userID: summary.userID, action: .unsuspend) }
                }
                .accessibilityIdentifier("admin.customer.unsuspendButton")
            } else if permissions.canSuspend {
                Button("Suspend customer", role: .destructive) {
                    reason = ""
                    showSuspendAlert = true
                }
                .accessibilityIdentifier("admin.customer.suspendButton")
            }
            if permissions.canSignOutEverywhere {
                Button("Sign out everywhere", role: .destructive) {
                    showLogoutConfirm = true
                }
                .accessibilityIdentifier("admin.customer.logoutAllButton")
            }
            if permissions.canResendVerification {
                Button("Resend verification email") {
                    Task { await store.performCustomerAction(userID: summary.userID, action: .resendVerification) }
                }
                .accessibilityIdentifier("admin.customer.resendVerificationButton")
            }
            if permissions.canVerifyEmail {
                Button("Mark email verified") {
                    reason = ""
                    showVerifyAlert = true
                }
                .accessibilityIdentifier("admin.customer.verifyEmailButton")
            }
            if permissions.canResetSecondFactors {
                Button("Reset second factors", role: .destructive) {
                    reason = ""
                    showResetFactorsAlert = true
                }
                .accessibilityIdentifier("admin.customer.resetFactorsButton")
            }
            if permissions.canChangeStaffRole {
                Menu("Change staff role") {
                    ForEach(roles, id: \.self) { role in
                        Button(role.capitalized) {
                            Task { await store.performCustomerAction(userID: summary.userID, action: .setRole(role: role)) }
                        }
                    }
                }
                .accessibilityIdentifier("admin.customer.roleMenu")
            }
            if !store.isOwner {
                Text("Owner access is required to change staff roles, free models, and subscriptions.")
                    .font(.footnote)
                    .foregroundStyle(ZDRColor.inkSecondary)
                    .accessibilityIdentifier("admin.customer.ownerOnlyNote")
            }
        } header: {
            Text("Operator actions")
        } footer: {
            Text(permissions.isOwner
                ? "Actions are audited server-side. Sensitive actions ask for identity confirmation before they run."
                : "Actions are audited server-side. Owner-only actions are hidden for your role.")
        }
        .listRowBackground(rowBackground)
        .disabled(store.isPerformingCustomerAction)
    }

    private func row(_ title: String, _ value: String, tint: Color = ZDRColor.inkSecondary) -> some View {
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

    private func currency(_ value: Double) -> String {
        value.formatted(.currency(code: "EUR"))
    }

    private func limitText(_ value: Int64?) -> String {
        guard let value else { return "Plan default" }
        return "\(value)"
    }

    private func relative(_ raw: String) -> String? {
        guard let date = HostedAgentDateParsing.parse(raw) else { return nil }
        return date.formatted(.relative(presentation: .named))
    }
}
