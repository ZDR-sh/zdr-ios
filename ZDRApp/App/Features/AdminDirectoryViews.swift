import SwiftUI
import ZDRDesignSystem
import ZDRProtocol

/// Inline "Create customer" form for the Customers tab. Creating an account is
/// an owner/admin step-up mutation (`POST /api/admin/customers`); the server
/// validates the password policy and email uniqueness and the password is
/// write-only. Shown inline so the step-up sheet can present over it without a
/// nested sheet conflict.
struct AdminCreateCustomerSection: View {
    @Bindable var store: AdminStore
    @Environment(\.colorScheme) private var colorScheme

    @State private var email = ""
    @State private var name = ""
    @State private var password = ""
    @State private var locale = "en"
    @State private var validationMessage: String?

    private var rowBackground: Color {
        colorScheme == .dark ? ZDRColor.surfaceElevated : ZDRColor.surface
    }

    var body: some View {
        Section {
            if let created = store.createdCustomer {
                VStack(alignment: .leading, spacing: 4) {
                    Label("Customer created", systemImage: "checkmark.circle")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(ZDRColor.positive)
                    Text(created.person.email)
                        .font(.subheadline)
                        .foregroundStyle(ZDRColor.inkPrimary)
                    if let createdPassword = store.createdCustomerPassword, !createdPassword.isEmpty {
                        Text("Password: \(createdPassword)")
                            .font(.callout.monospaced())
                            .foregroundStyle(ZDRColor.inkPrimary)
                            .textSelection(.enabled)
                            .accessibilityIdentifier("admin.customer.createdPassword")
                    }
                    Text("Hand the password over out of band. It is write-only and cannot be read again.")
                        .font(.caption)
                        .foregroundStyle(ZDRColor.inkSecondary)
                }
                .accessibilityIdentifier("admin.customer.createdSummary")
            }

            TextField("Email", text: $email)
                .keyboardType(.emailAddress)
                .textContentType(.emailAddress)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .accessibilityIdentifier("admin.createCustomer.emailField")

            TextField("Name", text: $name)
                .textContentType(.name)
                .accessibilityIdentifier("admin.createCustomer.nameField")

            TextField("Initial password", text: $password)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .font(.body.monospaced())
                .accessibilityIdentifier("admin.createCustomer.passwordField")

            Picker("Language", selection: $locale) {
                Text("English").tag("en")
                Text("Italian").tag("it")
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("admin.createCustomer.localePicker")

            Button("Generate password") {
                password = Self.generatePassword()
            }
            .accessibilityIdentifier("admin.createCustomer.generateButton")

            if let validationMessage, !validationMessage.isEmpty {
                Text(validationMessage)
                    .font(.footnote)
                    .foregroundStyle(ZDRColor.dangerText)
            }

            Button(action: performCreate) {
                HStack {
                    Text(store.isCreatingCustomer ? "Creating" : "Create customer")
                    Spacer()
                    if store.isCreatingCustomer {
                        ProgressView().controlSize(.small)
                    }
                }
            }
            .disabled(store.isCreatingCustomer || email.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || password.isEmpty)
            .accessibilityIdentifier("admin.createCustomer.submitButton")
        } header: {
            Text("Create customer")
        } footer: {
            Text("Creates a verified, active personal account with this password. The email is already treated as proven; the server enforces its sign-up password policy.")
        }
        .listRowBackground(rowBackground)
    }

    internal func performCreate() {
        let trimmedEmail = email.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmedEmail.contains("@"), trimmedName.count >= 1, trimmedName.count <= 200 else {
            validationMessage = "Enter an email address and a name of 1 to 200 characters."
            return
        }
        guard password.count >= 10 else {
            validationMessage = "Use a password of at least 10 characters."
            return
        }
        validationMessage = nil
        let submittedEmail = trimmedEmail
        let submittedName = trimmedName
        let submittedPassword = password
        let submittedLocale = locale
        Task {
            let created = await store.createCustomer(
                email: submittedEmail,
                name: submittedName,
                password: submittedPassword,
                locale: submittedLocale
            )
            if created {
                email = ""
                name = ""
                password = ""
            }
        }
    }

    /// Random 20 character password with upper, lower, digit and symbol so it
    /// clears the sign-up policy (length, not common, not built from the email).
    static func generatePassword() -> String {
        let upper = Array("ABCDEFGHJKLMNPQRSTUVWXYZ")
        let lower = Array("abcdefghijkmnpqrstuvwxyz")
        let digits = Array("23456789")
        let symbols = Array("!@#%+-")
        let all = upper + lower + digits + symbols
        var generator = SystemRandomNumberGenerator()
        var chars: [Character] = [
            upper.randomElement(using: &generator)!,
            lower.randomElement(using: &generator)!,
            digits.randomElement(using: &generator)!,
            symbols.randomElement(using: &generator)!
        ]
        while chars.count < 20 {
            chars.append(all.randomElement(using: &generator)!)
        }
        return String(chars.shuffled(using: &generator))
    }
}

/// Pending staff registration invitations (`/api/admin/invitations`): list,
/// create (owner/admin, step-up) and revoke (owner/admin, step-up).
struct AdminInvitationsSection: View {
    @Bindable var store: AdminStore
    @Environment(\.colorScheme) private var colorScheme

    @State private var email = ""
    @State private var name = ""
    @State private var invitationToRevoke: AdminInvitation?
    @State private var validationMessage: String?

    private var rowBackground: Color {
        colorScheme == .dark ? ZDRColor.surfaceElevated : ZDRColor.surface
    }

    var body: some View {
        Section {
            TextField("Email", text: $email)
                .keyboardType(.emailAddress)
                .textContentType(.emailAddress)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .accessibilityIdentifier("admin.invitation.emailField")

            TextField("Name (optional)", text: $name)
                .textContentType(.name)
                .accessibilityIdentifier("admin.invitation.nameField")

            if let validationMessage, !validationMessage.isEmpty {
                Text(validationMessage)
                    .font(.footnote)
                    .foregroundStyle(ZDRColor.dangerText)
            }

            Button(action: performInvite) {
                HStack {
                    Text(store.isPerformingInvitationAction ? "Sending" : "Send invitation")
                    Spacer()
                    if store.isPerformingInvitationAction {
                        ProgressView().controlSize(.small)
                    }
                }
            }
            .disabled(store.isPerformingInvitationAction || email.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            .accessibilityIdentifier("admin.invitation.sendButton")

            if let message = store.invitationStatusMessage, !message.isEmpty {
                Label(message, systemImage: "envelope.badge")
                    .font(.footnote)
                    .foregroundStyle(ZDRColor.positive)
                    .accessibilityIdentifier("admin.invitation.statusMessage")
            }
        } header: {
            Text("Invite a new customer")
        } footer: {
            Text("Sends a single-use registration link valid for seven days. The token is mailed and never returned here. Creating and revoking an invitation asks for identity confirmation.")
        }
        .listRowBackground(rowBackground)

        Section {
            if store.isLoadingInvitations, store.invitations.isEmpty {
                HStack(spacing: ZDRSpacing.sm) {
                    ProgressView().controlSize(.small)
                    Text("Loading invitations")
                        .font(.footnote)
                        .foregroundStyle(ZDRColor.inkSecondary)
                }
            } else if store.invitations.isEmpty {
                Text("No pending invitations.")
                    .font(.footnote)
                    .foregroundStyle(ZDRColor.inkSecondary)
            } else {
                ForEach(store.invitations) { invitation in
                    HStack(alignment: .firstTextBaseline, spacing: ZDRSpacing.sm) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(invitation.name.isEmpty ? invitation.email : invitation.name)
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(ZDRColor.inkPrimary)
                            Text(invitation.email)
                                .font(.caption)
                                .foregroundStyle(ZDRColor.inkSecondary)
                                .lineLimit(1)
                            if let expires = relative(invitation.expiresAt) {
                                Text("Expires \(expires)")
                                    .font(.caption2)
                                    .foregroundStyle(ZDRColor.inkTertiary)
                            }
                        }
                        Spacer(minLength: ZDRSpacing.xs)
                        Button("Revoke", role: .destructive) {
                            validationMessage = nil
                            invitationToRevoke = invitation
                        }
                        .font(.footnote.weight(.medium))
                        .accessibilityIdentifier("admin.invitation.revoke.\(invitation.id)")
                    }
                }
                if store.invitationsTruncated {
                    Text("Showing the newest 500 pending invitations.")
                        .font(.caption)
                        .foregroundStyle(ZDRColor.inkSecondary)
                }
            }

            Button("Refresh invitations") {
                Task { await store.loadInvitations() }
            }
            .disabled(store.isLoadingInvitations)
            .accessibilityIdentifier("admin.invitation.refreshButton")
        } header: {
            Text("Pending invitations")
        }
        .listRowBackground(rowBackground)
        .task { await store.loadInvitations() }
        .onChange(of: store.invitationStatusMessage) { _, message in
            if message?.hasPrefix("Invitation sent") == true {
                email = ""
                name = ""
                validationMessage = nil
            }
        }
        .confirmationDialog(
            "Revoke this invitation?",
            isPresented: Binding(
                get: { invitationToRevoke != nil },
                set: { if !$0 { invitationToRevoke = nil } }
            ),
            titleVisibility: .visible,
            presenting: invitationToRevoke
        ) { invitation in
            Button("Revoke invitation", role: .destructive) {
                let id = invitation.id
                invitationToRevoke = nil
                Task { await store.revokeInvitation(id: id) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { invitation in
            Text("\(invitation.email) will no longer be able to register with this link.")
        }
    }

    internal func performInvite() {
        let trimmed = email.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.contains("@"), trimmed.contains("."), !trimmed.hasPrefix("@"), !trimmed.hasSuffix("@") else {
            validationMessage = "Enter a valid email address."
            return
        }
        validationMessage = nil
        let submittedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let submittedEmail = trimmed
        Task {
            let sent = await store.createInvitation(email: submittedEmail, name: submittedName.isEmpty ? nil : submittedName)
            if sent {
                email = ""
                name = ""
            }
        }
    }

    private func relative(_ raw: String) -> String? {
        guard let date = HostedAgentDateParsing.parse(raw) else { return nil }
        return date.formatted(.relative(presentation: .named))
    }
}
