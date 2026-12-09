import SwiftUI
import ZDRCrypto
import ZDRDesignSystem
import ZDRProtocol

/// Account, usage and beta surfaces in one place. This is the product
/// navigation the app was missing: the account the user pays with, what they
/// have used this period, and the beta client state, without a dashboard of
/// decorative metrics.
struct AccountHubView: View {
    @Bindable var coordinator: HarnessCoordinator

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.openURL) private var openURL

    @State private var activeAuthModal: AuthModal?
    @State private var showSignOutConfirmation = false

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
            usageSection
            betaSection
            agentSection
        }
        .listStyle(.insetGrouped)
        .listSectionSpacing(ZDRSpacing.lg)
        .scrollContentBackground(.hidden)
        .background(groupedListBackground)
        .navigationTitle("Account")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable {
            await coordinator.refreshAccountAndUsage()
        }
        .task {
            await coordinator.refreshAccountAndUsage()
        }
        .sheet(item: $activeAuthModal) { modal in
            switch modal {
            case .deviceLogin:
                DeviceLoginSheetView(coordinator: coordinator)
            case .apiKey:
                ManualAPIKeySheetView(coordinator: coordinator)
            }
        }
        .confirmationDialog(
            "Sign out of ZDR.sh?",
            isPresented: $showSignOutConfirmation,
            titleVisibility: .visible
        ) {
            Button("Sign out", role: .destructive) {
                Task { await coordinator.signOutCloud() }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The agent keeps running. This iPhone forgets the account key until you sign in again.")
        }
    }

    // MARK: Account

    @ViewBuilder
    private var accountSection: some View {
        Section {
            switch coordinator.cloudAuthState {
            case .signedIn(let email, let accountName, _):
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
                .padding(.vertical, 2)

                if let balance = coordinator.accountBalanceEur {
                    HStack {
                        Label("Balance", systemImage: "creditcard")
                        Spacer()
                        Text(balance, format: .currency(code: "EUR"))
                            .monospacedDigit()
                            .foregroundStyle(ZDRColor.inkPrimary)
                    }
                    .accessibilityIdentifier("account.balanceRow")
                }

                Button(role: .destructive) {
                    showSignOutConfirmation = true
                } label: {
                    Label("Sign out", systemImage: "rectangle.portrait.and.arrow.right")
                }
                .accessibilityIdentifier("account.signOutButton")

            case .authorizing(let code, _, _):
                HStack {
                    ProgressView()
                    Text("Waiting for \(code) to be confirmed")
                        .font(.subheadline)
                }
                Button("Cancel sign-in", role: .destructive) {
                    coordinator.cancelCloudDeviceLogin()
                }

            case .signedOut:
                Button {
                    activeAuthModal = .deviceLogin
                } label: {
                    Label("Sign in with ZDR.sh", systemImage: "person.crop.circle.badge.plus")
                }
                .accessibilityIdentifier("account.signInButton")

                Button {
                    activeAuthModal = .apiKey
                } label: {
                    Label("Enter API key", systemImage: "key")
                }
                .accessibilityIdentifier("account.apiKeyButton")
            }
        } header: {
            sectionHeader("Account")
        } footer: {
            Text("The account your iPhone talks to ZDR with. Zero retention is enforced per request.")
        }
        .listRowBackground(groupedRowBackground)
    }

    // MARK: Usage

    @ViewBuilder
    private var usageSection: some View {
        Section {
            if let usage = coordinator.usageSummary {
                usageRow("Requests today", value: "\(usage.today.requests)")
                usageRow("Tokens today", value: "\(usage.today.tokens)")
                if let spend = Double(usage.today.spendEur) {
                    usageRow("Spend today", value: spend.formatted(.currency(code: "EUR")))
                }
                if let plan = usage.plan, plan.allowance.limit > 0 {
                    usageRow(
                        "Plan allowance",
                        value: "\(plan.allowance.used) / \(plan.allowance.limit)"
                    )
                    if !plan.allowance.resetAt.isEmpty {
                        Text("Resets \(plan.allowance.resetAt)")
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
                Button {
                    Task { await coordinator.refreshAccountAndUsage() }
                } label: {
                    Label("Load usage", systemImage: "arrow.clockwise")
                }
            } else {
                Text("Sign in to see usage.")
                    .font(.footnote)
                    .foregroundStyle(ZDRColor.inkSecondary)
            }

            Button {
                openURL(URL(string: "https://zdr.sh/app")!)
            } label: {
                HStack {
                    Label("Open the full dashboard", systemImage: "arrow.up.right.square")
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(ZDRColor.inkTertiary)
                }
            }
        } header: {
            sectionHeader("Usage")
        } footer: {
            Text("Counts are the account's own usage, not estimates.")
        }
        .listRowBackground(groupedRowBackground)
    }

    private func usageRow(_ title: String, value: String) -> some View {
        HStack {
            Text(title)
                .font(.body)
                .foregroundStyle(ZDRColor.inkPrimary)
            Spacer()
            Text(value)
                .font(.body.monospacedDigit())
                .foregroundStyle(ZDRColor.inkSecondary)
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: Beta

    @ViewBuilder
    private var betaSection: some View {
        Section {
            if let beta = coordinator.cloudBetaStatus {
                HStack {
                    Label("Beta program", systemImage: "testtube.2")
                    Spacer()
                    Text(beta.member ? "Member" : "Not a member")
                        .font(.subheadline)
                        .foregroundStyle(beta.member ? ZDRColor.positive : ZDRColor.inkSecondary)
                }
                HStack {
                    Label("Feature switch", systemImage: "switch.2")
                    Spacer()
                    Text(beta.product && beta.enabled ? "On" : "Off")
                        .font(.subheadline)
                        .foregroundStyle(beta.product && beta.enabled ? ZDRColor.positive : ZDRColor.inkSecondary)
                }
                if let features = beta.features.isEmpty ? nil : beta.features.joined(separator: ", ") {
                    Text(features)
                        .font(.caption.monospaced())
                        .foregroundStyle(ZDRColor.inkTertiary)
                }
            } else {
                Text("Beta state is not available yet.")
                    .font(.footnote)
                    .foregroundStyle(ZDRColor.inkSecondary)
            }

            if coordinator.cloudBetaEnabled {
                HStack {
                    Label("MicroVM boxes", systemImage: "shippingbox")
                    Spacer()
                    Text("\(coordinator.cloudSandboxes.count)")
                        .monospacedDigit()
                        .foregroundStyle(ZDRColor.inkSecondary)
                }
            }
        } header: {
            sectionHeader("Beta client")
        } footer: {
            Text("Beta features are enabled per account. A switch that is off is not a bug.")
        }
        .listRowBackground(groupedRowBackground)
    }

    // MARK: Agent

    private var agentSection: some View {
        Section {
            NavigationLink {
                HostedAgentView(store: coordinator.hostedAgentStore())
                    .navigationTitle("Hosted agent")
                    .navigationBarTitleDisplayMode(.inline)
            } label: {
                Label {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(hostedAgentTitle)
                            .font(.body)
                            .foregroundStyle(ZDRColor.inkPrimary)
                        Text(hostedAgentSubtitle)
                            .font(.footnote)
                            .foregroundStyle(ZDRColor.inkSecondary)
                    }
                } icon: {
                    ZDRSettingIcon(systemImage: "sparkles", tone: .neutral)
                }
            }
            .accessibilityIdentifier("account.hostedAgentRow")
        } header: {
            sectionHeader("Hosted agent")
        } footer: {
            Text("Your agent's runs, approvals and conversation in one place.")
        }
        .listRowBackground(groupedRowBackground)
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

    private func sectionHeader(_ title: String) -> some View {
        Text(title)
            .font(.footnote)
            .foregroundStyle(ZDRColor.inkSecondary)
            .textCase(nil)
    }
}
