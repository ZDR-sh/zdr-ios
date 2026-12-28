import SwiftUI
import Testing
import UIKit
@testable import ZDRApp
import ZDRCrypto
import ZDRProtocol

@MainActor
private func hostAdminView<V: View>(_ view: V, scheme: ColorScheme = .dark, height: CGFloat = 1800) {
    let vc = UIHostingController(rootView: view.environment(\.colorScheme, scheme))
    vc.view.frame = CGRect(x: 0, y: 0, width: 390, height: height)
    let window = UIWindow(frame: vc.view.frame)
    window.rootViewController = vc
    window.makeKeyAndVisible()
    vc.view.setNeedsLayout()
    vc.view.layoutIfNeeded()
    RunLoop.main.run(until: Date().addingTimeInterval(0.02))
    window.isHidden = true
}

@Suite("Wave 125 Admin management UI")
struct Wave125AdminManagementAppTests {

    private static let detail = AdminCustomerDetail(
        person: AdminCustomerPerson(
            id: "usr-1",
            email: "alice@example.com",
            name: "Alice",
            staffRole: "user",
            status: "active",
            emailVerified: false
        ),
        account: AdminCustomerAccountDetail(
            id: "acct-1",
            name: "Alice",
            kind: "personal",
            accountStatus: "active",
            billingSuspended: false,
            wallet: AdminCustomerWallet(balanceEur: 12.5, holdsEur: 1),
            limits: AdminCustomerLimits(concurrency: 4, rpm: 60, dailyCapNano: 1_250_000_000, monthlyCapNano: nil),
            freeModels: ["free-a", "free-b"],
            subscription: AdminCustomerSubscription(
                id: "sub-1",
                planCode: "pro",
                priceEUR: "19.90",
                status: "active",
                periodStart: "2026-12-01T00:00:00Z",
                periodEnd: "2027-01-01T00:00:00Z",
                cancelAtPeriodEnd: false,
                creditAllowanceEUR: "5.00"
            )
        ),
        mfa: AdminCustomerMFA(totp: true, passkeys: 1),
        keys: AdminCustomerKeysSummary(total: 3, active: 2, revoked: 1),
        usage30d: AdminCustomerUsage(requests: 120, spendEur: 17.5, inTokens: 1000, outTokens: 500)
    )

    private static let summary = AdminCustomerSummary(
        userID: "usr-1",
        email: "alice@example.com",
        name: "Alice",
        planCode: "pro",
        balanceEur: 12.5,
        spend30dEur: 17.5,
        requests30d: 120
    )

    private static let endpoint = AdminWebhookEndpoint(
        url: "https://hooks.zdr.sh/admin",
        events: ["deposit_credited", "plan_activated"],
        enabled: true,
        verifyingKey: "dmVyaWZ5LWtleQ",
        keyID: "0123456789abcdef",
        hasSecret: true,
        consecutiveFailures: 2,
        lastSuccessAt: "2026-12-17T08:00:00Z",
        lastFailureAt: "2026-12-17T08:05:00Z",
        previousKeyID: "fedcba9876543210",
        previousExpiresAt: "2026-12-18T08:00:00Z",
        updatedAt: "2026-12-17T07:00:00Z"
    )

    private static let deliveries = [
        AdminWebhookDelivery(id: "d1", eventID: 42, eventKind: "deposit_credited", status: "delivered", attempts: 1, lastError: "", createdAt: "2026-12-17T08:00:00Z"),
        AdminWebhookDelivery(id: "d2", eventID: 43, eventKind: "plan_activated", status: "failed", attempts: 3, lastError: "HTTP 500", createdAt: "2026-12-17T08:30:00Z")
    ]

    private static let invitations = [
        AdminInvitation(id: "inv-1", email: "invitee@example.com", name: "Invitee", createdAt: "2026-12-17T08:00:00Z", expiresAt: "2026-12-24T08:00:00Z")
    ]

    @Test @MainActor func searchBarAppearsOnlyForAuthorizedConsole() {
        let suite = "zdr.test.adminsearch.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let coord = HarnessCoordinator(keychain: InMemoryKeychainStorage(), userDefaults: defaults, allowLoopbackForTesting: true)
        let signedOut = coord.adminStore()
        let signedOutView = AdminConsoleView(store: signedOut)
        #expect(!signedOut.isAuthorizedAdmin)
        #expect(signedOutView.showsCustomerSearch == false)
        hostAdminView(NavigationStack { signedOutView }, scheme: .light)

        coord.applyQAScene(.admin)
        let authorized = coord.adminStore()
        let authorizedView = AdminConsoleView(store: authorized)
        #expect(authorizedView.showsCustomerSearch == true)
        hostAdminView(NavigationStack { authorizedView }, scheme: .dark)
    }

    @Test @MainActor func webhookTabRendersConfiguredAndEmptyStates() {
        let store = AdminStore.preview(
            webhook: Self.endpoint,
            webhookDeliveries: Self.deliveries,
            webhookSecret: "hmac-secret-once",
            enrolledPasskeyCount: 1
        )
        for tab in AdminConsoleView.SectionTab.allCases {
            hostAdminView(AdminConsoleView(store: store, initialTab: tab), scheme: .dark)
        }
        hostAdminView(AdminConsoleView(store: store, initialTab: .webhook), scheme: .light)

        let emptyStore = AdminStore.preview()
        hostAdminView(AdminConsoleView(store: emptyStore, initialTab: .webhook), scheme: .light)
        #expect(AdminConsoleView.SectionTab.webhook.title == "Webhook")
    }

    @Test @MainActor func customerManagementEditorsRenderForOwnerAndAdmin() {
        let ownerStore = AdminStore.preview(
            customers: [Self.summary],
            selectedCustomerDetail: Self.detail,
            selectedCustomerID: "usr-1",
            enrolledPasskeyCount: 1
        )
        hostAdminView(
            NavigationStack { AdminCustomerDetailView(store: ownerStore, summary: Self.summary) },
            scheme: .dark
        )
        hostAdminView(
            NavigationStack { AdminCustomerDetailView(store: ownerStore, summary: Self.summary) },
            scheme: .light
        )

        // Admin role: owner-only sections are hidden, limits editor remains.
        let adminStore = AdminStore.preview(
            identity: AdminVerifiedIdentity(userID: "admin-1", email: "admin@zdr.sh", name: "Admin", role: .admin),
            selectedCustomerDetail: Self.detail,
            selectedCustomerID: "usr-1"
        )
        hostAdminView(
            NavigationStack { AdminCustomerDetailView(store: adminStore, summary: Self.summary) },
            scheme: .dark
        )

        // Deleted customer: close form hidden, erase still available.
        var deleted = Self.detail
        deleted = AdminCustomerDetail(
            person: AdminCustomerPerson(id: "usr-1", email: "alice@example.com", name: "Alice", staffRole: "user", status: "deleted", emailVerified: true),
            account: Self.detail.account,
            mfa: AdminCustomerMFA(totp: false, passkeys: 0),
            keys: AdminCustomerKeysSummary(total: 0, active: 0, revoked: 0),
            usage30d: AdminCustomerUsage()
        )
        let deletedStore = AdminStore.preview(selectedCustomerDetail: deleted, selectedCustomerID: "usr-1")
        hostAdminView(
            NavigationStack { AdminCustomerDetailView(store: deletedStore, summary: Self.summary) },
            scheme: .light
        )
    }

    @Test @MainActor func customerDirectorySectionAndInvitationsRender() {
        let store = AdminStore.preview(
            customers: [Self.summary],
            invitations: Self.invitations
        )
        hostAdminView(
            List {
                AdminCreateCustomerSection(store: store)
                AdminInvitationsSection(store: store)
            },
            scheme: .dark
        )
        hostAdminView(
            List {
                AdminCreateCustomerSection(store: store)
                AdminInvitationsSection(store: store)
            },
            scheme: .light
        )
        hostAdminView(AdminConsoleView(store: store, initialTab: .customers), scheme: .dark)
        hostAdminView(AdminWebhookSections(store: store), scheme: .dark)
    }

    @Test func generatedPasswordsMeetTheSignupPolicy() {
        for _ in 0..<8 {
            let password = AdminCreateCustomerSection.generatePassword()
            #expect(password.count == 20)
            #expect(password.contains(where: { $0.isUppercase }))
            #expect(password.contains(where: { $0.isLowercase }))
            #expect(password.contains(where: { $0.isNumber }))
            #expect(password.contains(where: { "!@#%+-".contains($0) }))
            // The signup policy checks length and character classes; uniqueness is
            // not a policy requirement. A >= 15 bound was flaky for random 20-char
            // passwords (the alphabet is 63 characters).
            #expect(Set(password).count >= 10)
        }
        #expect(AdminCreateCustomerSection.generatePassword() != AdminCreateCustomerSection.generatePassword())
    }
}
