import Foundation
import os
import Testing
import ZDRCrypto
@testable import ZDRProtocol

// MARK: - URL protocol for request-shape assertions

private final class Wave125URLProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var handler: ((URLRequest) throws -> (HTTPURLResponse, Data))?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let handler = Self.handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        do {
            var req = request
            if req.httpBody == nil, let stream = req.httpBodyStream {
                stream.open()
                defer { stream.close() }
                var data = Data()
                var buf = [UInt8](repeating: 0, count: 4096)
                while stream.hasBytesAvailable {
                    let n = stream.read(&buf, maxLength: buf.count)
                    if n <= 0 { break }
                    data.append(buf, count: n)
                }
                req.httpBody = data
            }
            let (response, data) = try handler(req)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

private func makeMockSession() -> URLSession {
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [Wave125URLProtocol.self]
    return URLSession(configuration: config)
}

private func makeHTTP(_ url: URL, _ status: Int, _ headers: [String: String] = [:]) -> HTTPURLResponse {
    HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
}

private func makeIsolatedDefaults() -> (UserDefaults, String) {
    let suite = "zdr.test.wave125.\(UUID().uuidString)"
    return (UserDefaults(suiteName: suite)!, suite)
}

private struct CapturedRequest {
    let method: String
    let url: URL
    let cookie: String?
    let csrf: String?
    let body: Data?

    var json: [String: Any] {
        guard let body, let object = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else { return [:] }
        return object
    }
}

// MARK: - Passkey authorizer fake

@MainActor
private final class FakePasskeyAuthorizer: AdminPasskeyAuthorizing, @unchecked Sendable {
    var result: Result<AdminPasskeyCredential, Error>
    private(set) var authorizeCalls: [AdminPasskeyBeginResponse] = []

    init(result: Result<AdminPasskeyCredential, Error>) {
        self.result = result
    }

    func authorize(passkeyBegin: AdminPasskeyBeginResponse) async throws -> AdminPasskeyCredential {
        authorizeCalls.append(passkeyBegin)
        return try result.get()
    }
}

private let samplePasskeyCredential = AdminPasskeyCredential(
    id: "cred-1",
    rawID: "cred-1",
    type: "public-key",
    response: AdminPasskeyCredential.AssertionResponse(
        clientDataJSON: "Y2xpZW50",
        authenticatorData: "YXV0aA",
        signature: "c2lnbmF0dXJl",
        userHandle: "dXNlci0x"
    )
)

// MARK: - Fixtures

private func makeDetail(
    id: String = "usr-1",
    staffRole: String = "user",
    status: String = "active",
    emailVerified: Bool = true,
    totp: Bool = true,
    passkeys: Int = 0,
    hasAccount: Bool = true,
    accountStatus: String = "active",
    billingSuspended: Bool = false,
    planCode: String = "pro",
    freeModels: [String] = ["free-a"],
    subscription: AdminCustomerSubscription? = nil
) -> AdminCustomerDetail {
    AdminCustomerDetail(
        person: AdminCustomerPerson(
            id: id,
            email: "alice@example.com",
            name: "Alice",
            staffRole: staffRole,
            status: status,
            emailVerified: emailVerified
        ),
        account: hasAccount ? AdminCustomerAccountDetail(
            id: "acct-1",
            name: "Alice",
            kind: "personal",
            accountStatus: accountStatus,
            billingSuspended: billingSuspended,
            wallet: AdminCustomerWallet(balanceEur: 12.5, holdsEur: 1),
            limits: AdminCustomerLimits(concurrency: 2, rpm: 30, dailyCapNano: 1_000_000_000, monthlyCapNano: 20_000_000_000),
            freeModels: freeModels,
            subscription: subscription
        ) : nil,
        mfa: AdminCustomerMFA(totp: totp, passkeys: passkeys),
        keys: AdminCustomerKeysSummary(total: 2, active: 1, revoked: 1),
        usage30d: AdminCustomerUsage(requests: 10, spendEur: 2.5, inTokens: 100, outTokens: 50)
    )
}

private func actionBody(_ action: AdminCustomerAction) throws -> [String: Any] {
    let data = try #require(try action.body())
    return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
}

// MARK: - Tests

@Suite("Wave 125 Admin webhook, customer management, invitations & passkeys", .serialized)
struct Wave125AdminManagementTests {

    // MARK: Webhook wire contracts and draft validation

    @Test("Webhook event set, answer, endpoint, deliveries and draft normalization follow the v7.123 contract")
    func webhookContracts() throws {
        let dec = JSONDecoder()

        // The closed set of 8 event kinds is exactly the server's adminwebhook.Events.
        #expect(AdminWebhookEvent.allCases.map(\.rawValue) == [
            "deposit_detected", "deposit_credited", "plan_activated", "plan_renewed",
            "plan_canceled", "payment_refunded", "payment_disputed", "provider_warning"
        ])
        for event in AdminWebhookEvent.allCases {
            #expect(!event.displayLabel.isEmpty)
            #expect(event.id == event.rawValue)
            #expect(AdminWebhookEvent.label(for: event.rawValue) == event.displayLabel)
        }
        #expect(AdminWebhookEvent.label(for: "future_kind") == "future_kind")

        // GET /api/admin/webhook with no endpoint answers {}.
        let empty = try dec.decode(AdminWebhookAnswer.self, from: Data("{}".utf8))
        #expect(empty.endpoint == nil && empty.hmacSecret == nil && empty.verifyingKey == nil)

        let answerJSON = #"""
        {
          "endpoint": {
            "url": "https://hooks.zdr.sh/admin",
            "events": ["deposit_credited", "provider_warning"],
            "enabled": true,
            "verifying_key": "verify-key",
            "key_id": "0123456789abcdef",
            "has_secret": true,
            "consecutive_failures": 2,
            "last_success_at": "2026-12-17T08:00:00Z",
            "last_failure_at": "2026-12-17T08:05:00Z",
            "previous_verifying_key": "previous-key",
            "previous_key_id": "fedcba9876543210",
            "previous_expires_at": "2026-12-18T08:00:00Z",
            "updated_at": "2026-12-17T07:00:00Z"
          },
          "hmac_secret": "hmac-secret",
          "verifying_key": "verify-key"
        }
        """#
        let answer = try dec.decode(AdminWebhookAnswer.self, from: Data(answerJSON.utf8))
        let endpoint = try #require(answer.endpoint)
        #expect(endpoint.url == "https://hooks.zdr.sh/admin")
        #expect(endpoint.events == ["deposit_credited", "provider_warning"])
        #expect(endpoint.enabled && endpoint.hasSecret)
        #expect(endpoint.verifyingKey == "verify-key" && endpoint.keyID == "0123456789abcdef")
        #expect(endpoint.consecutiveFailures == 2)
        #expect(endpoint.lastSuccessAt == "2026-12-17T08:00:00Z")
        #expect(endpoint.lastFailureAt == "2026-12-17T08:05:00Z")
        #expect(endpoint.previousVerifyingKey == "previous-key")
        #expect(endpoint.previousKeyID == "fedcba9876543210")
        #expect(endpoint.previousExpiresAt == "2026-12-18T08:00:00Z")
        #expect(endpoint.updatedAt == "2026-12-17T07:00:00Z")
        #expect(answer.hmacSecret == "hmac-secret" && answer.verifyingKey == "verify-key")
        // Additive fields never break decoding.
        let additive = try dec.decode(AdminWebhookEndpoint.self, from: Data(#"{"url":"https://x.zdr.sh/h","events":[],"enabled":false,"unknown_future":42}"#.utf8))
        #expect(additive.url == "https://x.zdr.sh/h" && additive.enabled == false && additive.events.isEmpty)

        // POST /api/admin/webhook/test answer.
        let test = try dec.decode(AdminWebhookTestAnswer.self, from: Data(#"{"status":"failed","detail":"HTTP 500","attempts":3}"#.utf8))
        #expect(test.status == "failed" && test.detail == "HTTP 500" && test.attempts == 3)
        #expect(!test.isDelivered)
        #expect(AdminWebhookTestAnswer(status: "delivered").isDelivered)
        #expect(try dec.decode(AdminWebhookTestAnswer.self, from: Data("{}".utf8)).attempts == 0)

        // GET /api/admin/webhook/deliveries rows.
        let deliveriesJSON = #"""
        {"deliveries":[
          {"id":"d1","event_id":42,"event_kind":"deposit_credited","status":"delivered","attempts":1,"created_at":"2026-12-17T08:00:00Z"},
          {"id":"d2","event_id":"43","event_kind":"provider_warning","status":"failed","attempts":5,"last_error":"timeout","next_at":"2026-12-17T09:00:00Z","created_at":"2026-12-17T08:30:00Z"}
        ]}
        """#
        let deliveryData = Data(deliveriesJSON.utf8)
        let object = try #require(try JSONSerialization.jsonObject(with: deliveryData) as? [String: Any])
        let rows = try #require(object["deliveries"] as? [[String: Any]])
        #expect(rows.count == 2)
        let d1 = try dec.decode(AdminWebhookDelivery.self, from: Data(#"{"id":"d1","event_id":42,"event_kind":"deposit_credited","status":"delivered","attempts":1,"created_at":"2026-12-17T08:00:00Z"}"#.utf8))
        #expect(d1.id == "d1" && d1.eventID == 42 && d1.eventKind == "deposit_credited" && d1.status == "delivered" && d1.attempts == 1 && d1.lastError.isEmpty)
        let d2 = try dec.decode(AdminWebhookDelivery.self, from: Data(#"{"id":"d2","event_id":"43","event_kind":"provider_warning","status":"failed","attempts":5,"last_error":"timeout","next_at":"2026-12-17T09:00:00Z"}"#.utf8))
        #expect(d2.eventID == 43 && d2.lastError == "timeout" && d2.nextAt == "2026-12-17T09:00:00Z")
        #expect(try dec.decode(AdminWebhookDelivery.self, from: Data("{}".utf8)).attempts == 0)

        // Draft normalization and preflight.
        let draft = AdminWebhookDraft(
            url: "  https://hooks.zdr.sh/admin  ",
            events: ["plan_activated", "plan_activated", "deposit_credited"],
            enabled: false
        ).normalized
        #expect(draft.url == "https://hooks.zdr.sh/admin")
        #expect(draft.events == ["plan_activated", "deposit_credited"])
        #expect(draft.enabled == false)
        #expect(AdminWebhookDraft(endpoint: endpoint).url == endpoint.url)
        #expect(AdminWebhookDraft(endpoint: endpoint).events == endpoint.events)
        #expect(AdminWebhookDraft().validationMessage == "Enter the webhook URL.")
        #expect(AdminWebhookDraft(url: "http://hooks.zdr.sh/a", events: ["plan_activated"]).validationMessage == "The webhook URL must start with https://.")
        #expect(AdminWebhookDraft(url: "https://hooks.zdr.sh/a", events: []).validationMessage == "Select at least one event.")
        #expect(AdminWebhookDraft(url: "https://hooks.zdr.sh/a", events: ["plan_activated"]).validationMessage == nil)
    }

    // MARK: Customer action request shapes and permission matrix

    @Test("Customer management actions encode the exact method, path and body and hide owner-only actions")
    func customerActionShapesAndPermissions() throws {
        // Close account: POST .../close {confirm, reason, close_with_credit}.
        let close = AdminCustomerAction.close(confirm: "alice@example.com", reason: "requested", closeWithCredit: true)
        #expect(close.method == "POST")
        #expect(close.path(userID: "usr-1") == "/api/admin/customers/usr-1/close")
        let closeBody = try actionBody(close)
        #expect(closeBody["confirm"] as? String == "alice@example.com")
        #expect(closeBody["reason"] as? String == "requested")
        #expect(closeBody["close_with_credit"] as? Bool == true)

        // Delete/erase: DELETE /api/admin/customers/{id} with the same body shape.
        let erase = AdminCustomerAction.delete(confirm: "alice@example.com", reason: "", closeWithCredit: false)
        #expect(erase.method == "DELETE")
        #expect(erase.path(userID: "usr-1") == "/api/admin/customers/usr-1")
        let eraseBody = try actionBody(erase)
        #expect(eraseBody["confirm"] as? String == "alice@example.com")
        #expect(eraseBody["close_with_credit"] as? Bool == false)

        // Free models: PUT .../free-models {models:[...]}.
        let free = AdminCustomerAction.setFreeModels(models: ["free-a", "free-b"])
        #expect(free.method == "PUT")
        #expect(free.path(userID: "usr-1") == "/api/admin/customers/usr-1/free-models")
        #expect(try actionBody(free)["models"] as? [String] == ["free-a", "free-b"])
        #expect(try actionBody(.setFreeModels(models: []))["models"] as? [String] == [])

        // Subscription: grant/cancel/expire shapes.
        let grant = AdminCustomerAction.setSubscription(AdminSubscriptionMutation(
            action: .grant, accountID: "acct-1", planCode: "pro", months: 3, grantBeta: true, note: "goodwill"
        ))
        #expect(grant.method == "PUT")
        #expect(grant.path(userID: "usr-1") == "/api/admin/customers/usr-1/subscription")
        let grantBody = try actionBody(grant)
        #expect(grantBody["action"] as? String == "grant")
        #expect(grantBody["account_id"] as? String == "acct-1")
        #expect(grantBody["plan_code"] as? String == "pro")
        #expect(grantBody["months"] as? Int == 3)
        #expect(grantBody["grant_beta"] as? Bool == true)
        #expect(grantBody["note"] as? String == "goodwill")
        #expect(grantBody["period_start"] == nil && grantBody["period_end"] == nil)

        let cancel = AdminCustomerAction.setSubscription(AdminSubscriptionMutation(action: .cancel, accountID: "acct-1"))
        let cancelBody = try actionBody(cancel)
        #expect(cancelBody["action"] as? String == "cancel")
        #expect(cancelBody["account_id"] as? String == "acct-1")
        #expect(cancelBody["grant_beta"] == nil)
        #expect(cancelBody["plan_code"] == nil)
        #expect(cancelBody["months"] == nil)

        let expire = AdminCustomerAction.setSubscription(AdminSubscriptionMutation(action: .expire, accountID: "acct-1"))
        #expect(try actionBody(expire)["action"] as? String == "expire")

        let explicitPeriod = AdminSubscriptionMutation(
            action: .grant, accountID: "acct-1", planCode: "max", months: 1, grantBeta: false,
            note: nil, periodStart: "2026-12-17T00:00:00Z", periodEnd: "2027-01-17T00:00:00Z"
        )
        let periodBody = try #require(try JSONSerialization.jsonObject(with: try explicitPeriod.body()) as? [String: Any])
        #expect(periodBody["period_start"] as? String == "2026-12-17T00:00:00Z")
        #expect(periodBody["period_end"] as? String == "2027-01-17T00:00:00Z")
        #expect(periodBody["months"] == nil)

        // unsuspend-account: POST .../unsuspend-account {reason, account_id?}.
        let unsuspendAccount = AdminCustomerAction.unsuspendAccount(reason: "paid", accountID: "acct-1")
        #expect(unsuspendAccount.method == "POST")
        #expect(unsuspendAccount.path(userID: "usr-1") == "/api/admin/customers/usr-1/unsuspend-account")
        let unsuspendBody = try actionBody(unsuspendAccount)
        #expect(unsuspendBody["reason"] as? String == "paid")
        #expect(unsuspendBody["account_id"] as? String == "acct-1")
        #expect(try actionBody(.unsuspendAccount(reason: "paid", accountID: nil))["account_id"] == nil)

        // Limits: PUT replaces every field and sends explicit nulls for cleared ones.
        let limits = AdminCustomerAction.setLimits(concurrency: 4, rpm: nil, dailyCapNano: 1_000_000_000, monthlyCapNano: nil)
        #expect(limits.method == "PUT")
        #expect(limits.path(userID: "usr-1") == "/api/admin/customers/usr-1/limits")
        let limitsBody = try actionBody(limits)
        #expect(limitsBody["concurrency"] as? Int == 4)
        #expect(limitsBody["daily_cap_nano"] as? Int == 1_000_000_000)
        #expect(limitsBody["rpm"] is NSNull)
        #expect(limitsBody["monthly_cap_nano"] is NSNull)
        let cleared = try actionBody(.setLimits(concurrency: nil, rpm: nil, dailyCapNano: nil, monthlyCapNano: nil))
        #expect(cleared["concurrency"] is NSNull && cleared["rpm"] is NSNull)
        #expect(cleared["daily_cap_nano"] is NSNull && cleared["monthly_cap_nano"] is NSNull)

        // Existing actions stay byte-compatible.
        #expect(try actionBody(.suspend(reason: "abuse"))["reason"] as? String == "abuse")
        #expect(try actionBody(.resetFactors(reason: "lost", acknowledgeNoNotice: true))["acknowledge_no_notice"] as? Bool == true)
        #expect(try actionBody(.setRole(role: "support"))["role"] as? String == "support")
        #expect(AdminCustomerAction.unsuspend.method == "POST")
        #expect(try AdminCustomerAction.unsuspend.body() == nil)

        // Role and step-up classification.
        #expect(AdminCustomerAction.setRole(role: "support").requiresOwner)
        #expect(AdminCustomerAction.setFreeModels(models: []).requiresOwner)
        #expect(AdminCustomerAction.setSubscription(AdminSubscriptionMutation(action: .cancel)).requiresOwner)
        #expect(!AdminCustomerAction.suspend(reason: "x").requiresOwner)
        #expect(!AdminCustomerAction.setLimits(concurrency: nil, rpm: nil, dailyCapNano: nil, monthlyCapNano: nil).requiresOwner)
        #expect(AdminCustomerAction.setLimits(concurrency: nil, rpm: nil, dailyCapNano: nil, monthlyCapNano: nil).requiresStepUp == false)
        #expect(AdminCustomerAction.suspend(reason: "x").requiresStepUp == false)
        #expect(AdminCustomerAction.delete(confirm: "a", reason: "", closeWithCredit: false).requiresStepUp)
        #expect(AdminCustomerAction.close(confirm: "a", reason: "r", closeWithCredit: false).requiresStepUp)
        #expect(AdminCustomerAction.setRole(role: "admin").requiresStepUp)
        #expect(AdminCustomerAction.resendVerification.allowsSelfTarget)
        #expect(!AdminCustomerAction.suspend(reason: "x").allowsSelfTarget)
        #expect(!AdminCustomerAction.logoutAll.allowsSelfTarget)

        // Permission matrix.
        let owner = AdminCustomerActionPermissions(role: .owner, viewerUserID: "admin-1", detail: makeDetail())
        #expect(owner.isOwner && owner.isManage && !owner.isSelfTarget)
        #expect(owner.canSuspend && !owner.canUnsuspend)
        #expect(owner.canSignOutEverywhere && owner.canResetSecondFactors)
        #expect(!owner.canResendVerification && !owner.canVerifyEmail)
        #expect(owner.canChangeStaffRole && owner.canEditLimits && owner.canEditFreeModels && owner.canManageSubscription)
        #expect(owner.canCloseAccount && owner.canDeleteCustomer && owner.canCreateCustomer)
        #expect(owner.canManageInvitations && owner.canReadWebhook && owner.canWriteWebhook)
        #expect(!owner.canUnsuspendBilling)

        let unverified = AdminCustomerActionPermissions(role: .owner, viewerUserID: "admin-1", detail: makeDetail(emailVerified: false, totp: false, passkeys: 0))
        #expect(unverified.canResendVerification && unverified.canVerifyEmail)
        #expect(!unverified.canResetSecondFactors)

        let suspended = AdminCustomerActionPermissions(role: .admin, viewerUserID: "admin-1", detail: makeDetail(status: "suspended", emailVerified: false))
        #expect(suspended.canUnsuspend && !suspended.canSuspend && !suspended.canCloseAccount)
        #expect(!suspended.canResendVerification && suspended.canVerifyEmail)

        let deleted = AdminCustomerActionPermissions(role: .owner, viewerUserID: "admin-1", detail: makeDetail(status: "deleted", emailVerified: false))
        #expect(!deleted.canSuspend && !deleted.canUnsuspend && !deleted.canSignOutEverywhere && !deleted.canResendVerification)
        #expect(!deleted.canChangeStaffRole && !deleted.canEditLimits && !deleted.canEditFreeModels && !deleted.canCloseAccount)
        #expect(deleted.canDeleteCustomer)

        let admin = AdminCustomerActionPermissions(role: .admin, viewerUserID: "admin-1", detail: makeDetail())
        #expect(admin.isManage && !admin.isOwner)
        #expect(admin.canSuspend && admin.canSignOutEverywhere && admin.canResetSecondFactors && admin.canEditLimits)
        #expect(admin.canCloseAccount && admin.canDeleteCustomer && admin.canCreateCustomer && admin.canManageInvitations)
        #expect(!admin.canChangeStaffRole && !admin.canEditFreeModels && !admin.canManageSubscription)
        #expect(admin.canReadWebhook && !admin.canWriteWebhook)

        let adminOnStaff = AdminCustomerActionPermissions(role: .admin, viewerUserID: "admin-1", detail: makeDetail(staffRole: "support", emailVerified: false))
        #expect(adminOnStaff.isTargetStaff && !adminOnStaff.mayActOnTarget)
        #expect(!adminOnStaff.canSuspend && !adminOnStaff.canEditLimits && !adminOnStaff.canDeleteCustomer)
        #expect(adminOnStaff.canResendVerification)
        #expect(adminOnStaff.canVerifyEmail == false)

        let ownerOnOwner = AdminCustomerActionPermissions(role: .owner, viewerUserID: "admin-1", detail: makeDetail(staffRole: "owner"))
        #expect(ownerOnOwner.canSuspend && ownerOnOwner.canChangeStaffRole && !ownerOnOwner.canDeleteCustomer)

        let selfTarget = AdminCustomerActionPermissions(role: .owner, viewerUserID: "usr-1", detail: makeDetail(emailVerified: false))
        #expect(selfTarget.isSelfTarget && !selfTarget.mayActOnTarget)
        #expect(!selfTarget.canSuspend && !selfTarget.canSignOutEverywhere && !selfTarget.canEditLimits && !selfTarget.canChangeStaffRole)
        #expect(!selfTarget.canCloseAccount && !selfTarget.canDeleteCustomer)
        #expect(selfTarget.canManageSubscription)
        #expect(selfTarget.canResendVerification)

        let viewer = AdminCustomerActionPermissions(role: .viewer, viewerUserID: "v1", detail: makeDetail())
        #expect(!viewer.isManage && !viewer.canSuspend && !viewer.canCreateCustomer && !viewer.canReadWebhook)

        let noAccount = AdminCustomerActionPermissions(role: .owner, viewerUserID: "admin-1", detail: makeDetail(hasAccount: false))
        #expect(!noAccount.canEditLimits && !noAccount.canEditFreeModels && !noAccount.canManageSubscription && !noAccount.canCloseAccount)
        #expect(noAccount.canDeleteCustomer)

        let billingHold = AdminCustomerActionPermissions(role: .admin, viewerUserID: "admin-1", detail: makeDetail(billingSuspended: true))
        #expect(billingHold.canUnsuspendBilling)
        let accountSuspended = AdminCustomerActionPermissions(role: .admin, viewerUserID: "admin-1", detail: makeDetail(accountStatus: "suspended"))
        #expect(accountSuspended.canUnsuspendBilling)
    }

    // MARK: Limits text <-> nano EUR

    @Test("Limits draft converts euro text to whole nano-euros without float drift and validates bounds")
    func limitsDraftParsing() throws {
        // Seed from wire values.
        let seeded = AdminCustomerLimitsDraft(limits: AdminCustomerLimits(concurrency: 4, rpm: 60, dailyCapNano: 1_250_000_000, monthlyCapNano: 100_000 * 1_000_000_000))
        #expect(seeded.concurrency == "4" && seeded.rpm == "60")
        #expect(seeded.dailyCap == "1.25")
        #expect(seeded.monthlyCap == "100000")
        #expect(AdminCustomerLimitsDraft.euroText(fromNano: nil) == "")
        #expect(AdminCustomerLimitsDraft.euroText(fromNano: 0) == "")
        #expect(AdminCustomerLimitsDraft.euroText(fromNano: 1) == "0.000000001")
        #expect(AdminCustomerLimitsDraft.euroText(fromNano: 10_000_000_000) == "10")

        // Empty fields clear the override.
        let cleared = try AdminCustomerLimitsDraft().buildAction()
        #expect(cleared == .setLimits(concurrency: nil, rpm: nil, dailyCapNano: nil, monthlyCapNano: nil))

        let action = try AdminCustomerLimitsDraft(concurrency: " 8 ", rpm: "120", dailyCap: "25.5", monthlyCap: "0.000000001").buildAction()
        #expect(action == .setLimits(concurrency: 8, rpm: 120, dailyCapNano: 25_500_000_000, monthlyCapNano: 1))
        let body = try actionBody(action)
        #expect(body["concurrency"] as? Int == 8 && body["rpm"] as? Int == 120)
        #expect(body["daily_cap_nano"] as? Int == 25_500_000_000)
        #expect(body["monthly_cap_nano"] as? Int == 1)

        // Comma decimal and exact boundaries.
        #expect(try AdminCustomerLimitsDraft(concurrency: "10000", rpm: "10000000", dailyCap: "100000", monthlyCap: "0").buildAction()
            == .setLimits(concurrency: 10_000, rpm: 10_000_000, dailyCapNano: 100_000 * 1_000_000_000, monthlyCapNano: nil))
        #expect(try AdminCustomerLimitsDraft(dailyCap: "12,50").buildAction()
            == .setLimits(concurrency: nil, rpm: nil, dailyCapNano: 12_500_000_000, monthlyCapNano: nil))
        #expect(try AdminCustomerLimitsDraft(dailyCap: "0.0").buildAction()
            == .setLimits(concurrency: nil, rpm: nil, dailyCapNano: nil, monthlyCapNano: nil))

        // Invalid inputs throw their field's message.
        let invalidConcurrency = ["0", "10001", "abc", "1.5", "-2", "1 2"]
        for text in invalidConcurrency {
            #expect(throws: AdminCustomerLimitsDraft.ValidationError.invalidConcurrency) {
                _ = try AdminCustomerLimitsDraft(concurrency: text).buildAction()
            }
        }
        for text in ["0", "10000001", "x", "2.5"] {
            #expect(throws: AdminCustomerLimitsDraft.ValidationError.invalidRPM) {
                _ = try AdminCustomerLimitsDraft(rpm: text).buildAction()
            }
        }
        for text in ["abc", "1.0000000001", "100000.000000001", "-1", ".5", "1.", "1e3", " " ] {
            if text == " " { continue }
            #expect(throws: AdminCustomerLimitsDraft.ValidationError.invalidDailyCap) {
                _ = try AdminCustomerLimitsDraft(dailyCap: text).buildAction()
            }
        }
        #expect(throws: AdminCustomerLimitsDraft.ValidationError.invalidMonthlyCap) {
            _ = try AdminCustomerLimitsDraft(monthlyCap: "not money").buildAction()
        }
        #expect(AdminCustomerLimitsDraft(concurrency: "0").validationMessage() == "Concurrency must be a whole number from 1 to 10000.")
        #expect(AdminCustomerLimitsDraft(dailyCap: "x").validationMessage()?.contains("Daily cap") == true)
        #expect(AdminCustomerLimitsDraft(concurrency: "4").validationMessage() == nil)
    }

    // MARK: HTTP transport request shapes

    @Test("AdminHTTPTransport sends the webhook, customer, invitation and passkey requests the gateway expects")
    func transportRequestShapes() async throws {
        let kc = InMemoryKeychainStorage()
        let (defaults, suite) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite); Wave125URLProtocol.handler = nil }
        let sessionStore = AdminSessionStore(keychain: kc, userDefaults: defaults)
        sessionStore.saveCredentials(AdminSessionCredentials(sessionCookie: "sess-1", csrfCookie: "csrf-1"))

        let transport = try AdminHTTPTransport(
            appOrigin: URL(string: "https://zdr.sh")!,
            sessionStore: sessionStore,
            session: makeMockSession()
        )

        let captured = OSAllocatedUnfairLock<[CapturedRequest]>(initialState: [])
        let webhookEndpoint = AdminWebhookEndpoint(
            url: "https://hooks.zdr.sh/admin",
            events: ["deposit_credited"],
            enabled: true,
            verifyingKey: "verify-1",
            keyID: "key-1",
            hasSecret: true
        )

        Wave125URLProtocol.handler = { req in
            let url = req.url!
            var body = req.httpBody
            if body == nil, let stream = req.httpBodyStream {
                stream.open()
                defer { stream.close() }
                var data = Data()
                var buf = [UInt8](repeating: 0, count: 4096)
                while stream.hasBytesAvailable {
                    let n = stream.read(&buf, maxLength: buf.count)
                    if n <= 0 { break }
                    data.append(buf, count: n)
                }
                body = data
            }
            let capturedBody = body
            captured.withLock {
                $0.append(CapturedRequest(
                    method: req.httpMethod ?? "",
                    url: url,
                    cookie: req.value(forHTTPHeaderField: "Cookie"),
                    csrf: req.value(forHTTPHeaderField: "X-CSRF-Token"),
                    body: capturedBody
                ))
            }
            switch (req.httpMethod, url.path) {
            case ("GET", "/api/admin/webhook"):
                return (makeHTTP(url, 200), Data(#"{"endpoint":{"url":"https://hooks.zdr.sh/admin","events":["deposit_credited"],"enabled":true,"verifying_key":"verify-1","key_id":"key-1","has_secret":true,"consecutive_failures":0},"verifying_key":"verify-1"}"#.utf8))
            case ("PUT", "/api/admin/webhook"):
                return (makeHTTP(url, 200), Data(#"{"endpoint":{"url":"https://hooks.zdr.sh/admin","events":["plan_activated"],"enabled":false,"verifying_key":"verify-2","key_id":"key-2","has_secret":true},"hmac_secret":"hmac-1","verifying_key":"verify-2"}"#.utf8))
            case ("POST", "/api/admin/webhook/rotate"):
                return (makeHTTP(url, 200), Data(#"{"endpoint":{"url":"https://hooks.zdr.sh/admin","events":["plan_activated"],"enabled":false,"verifying_key":"verify-3","key_id":"key-3","has_secret":true},"hmac_secret":"hmac-2","verifying_key":"verify-3"}"#.utf8))
            case ("POST", "/api/admin/webhook/test"):
                return (makeHTTP(url, 200), Data(#"{"status":"delivered","detail":"","attempts":1}"#.utf8))
            case ("DELETE", "/api/admin/webhook"):
                return (makeHTTP(url, 204), Data())
            case ("GET", "/api/admin/webhook/deliveries"):
                return (makeHTTP(url, 200), Data(#"{"deliveries":[{"id":"d1","event_id":9,"event_kind":"plan_activated","status":"delivered","attempts":1,"created_at":"2026-12-17T08:00:00Z"}]}"#.utf8))
            case ("POST", "/api/admin/customers"):
                return (makeHTTP(url, 201), Data(#"{"person":{"id":"usr-9","email":"new@example.com","name":"New","role":"user","staff_role":"user","status":"active","email_verified":true},"account_id":"acct-9"}"#.utf8))
            case ("GET", "/api/admin/invitations"):
                return (makeHTTP(url, 200), Data(#"{"invitations":[{"id":"inv-1","email":"invitee@example.com","name":"Invitee","created_at":"2026-12-17T08:00:00Z","expires_at":"2026-12-24T08:00:00Z"}],"truncated":false}"#.utf8))
            case ("POST", "/api/admin/invitations"):
                return (makeHTTP(url, 201), Data(#"{"invitation":{"id":"inv-2","email":"invitee@example.com","name":"Invitee","created_at":"2026-12-17T08:00:00Z","expires_at":"2026-12-24T08:00:00Z"}}"#.utf8))
            case ("DELETE", "/api/admin/invitations/inv-1"):
                return (makeHTTP(url, 204), Data())
            case ("POST", "/api/auth/passkeys/login/begin"):
                return (makeHTTP(url, 200), Data(#"{"challenge_id":"ch-login","publicKey":{"challenge":"Y2hhbGxlbmdl","rpId":"zdr.sh","timeout":60000,"userVerification":"required"}}"#.utf8))
            case ("POST", "/api/auth/passkeys/login/finish"):
                return (makeHTTP(url, 200), Data(#"{"user":{"id":"u1","email":"owner@zdr.sh","name":"Owner","role":"owner"},"mfa_required":false}"#.utf8))
            case ("POST", "/api/auth/stepup/passkey/begin"):
                return (makeHTTP(url, 200), Data(#"{"challenge_id":"ch-stepup","publicKey":{"challenge":"c3RlcHVw","rpId":"zdr.sh","timeout":60000,"userVerification":"preferred"}}"#.utf8))
            case ("POST", "/api/auth/stepup/passkey/finish"):
                return (makeHTTP(url, 204), Data())
            case ("POST", "/api/admin/push/devices"):
                return (makeHTTP(url, 201), Data())
            case ("DELETE", "/api/admin/push/devices/abc123"):
                return (makeHTTP(url, 204), Data())
            default:
                return (makeHTTP(url, 404), Data())
            }
        }

        // Webhook GET / PUT / rotate / test / delete / deliveries.
        let fetched = try await transport.fetchWebhook()
        #expect(fetched.endpoint?.url == "https://hooks.zdr.sh/admin")
        #expect(fetched.endpoint?.keyID == "key-1")
        #expect(fetched.verifyingKey == "verify-1")

        let saved = try await transport.saveWebhook(AdminWebhookDraft(url: " https://hooks.zdr.sh/admin ", events: ["plan_activated"], enabled: false))
        #expect(saved.hmacSecret == "hmac-1" && saved.endpoint?.enabled == false)
        let rotate = try await transport.rotateWebhook()
        #expect(rotate.hmacSecret == "hmac-2" && rotate.endpoint?.keyID == "key-3")
        let testAnswer = try await transport.testWebhook()
        #expect(testAnswer.status == "delivered" && testAnswer.attempts == 1)
        try await transport.deleteWebhook()
        let deliveries = try await transport.fetchWebhookDeliveries()
        #expect(deliveries.map(\.id) == ["d1"] && deliveries.first?.eventID == 9)

        // Create customer, invitations.
        let created = try await transport.createCustomer(email: " new@example.com ", name: " New ", password: "correct horse battery", locale: "it")
        #expect(created.person.id == "usr-9" && created.accountID == "acct-9")
        let page = try await transport.fetchInvitations()
        #expect(page.invitations.map(\.id) == ["inv-1"] && page.truncated == false)
        let invitation = try await transport.createInvitation(email: "invitee@example.com", name: "Invitee")
        #expect(invitation.id == "inv-2")
        try await transport.revokeInvitation(id: "inv-1")

        // Passkey login and step-up ceremonies.
        let loginBegin = try await transport.passkeyLoginBegin()
        #expect(loginBegin.challengeID == "ch-login")
        #expect(loginBegin.publicKey.challenge == "Y2hhbGxlbmdl")
        #expect(loginBegin.publicKey.rpID == "zdr.sh")
        #expect(loginBegin.publicKey.userVerification == "required")
        let loginFinish = try await transport.passkeyLoginFinish(challengeID: "ch-login", credential: samplePasskeyCredential)
        #expect(loginFinish.mfaRequired == false && loginFinish.user?.role == "owner")
        let stepUpBegin = try await transport.passkeyStepUpBegin()
        #expect(stepUpBegin.challengeID == "ch-stepup")
        try await transport.passkeyStepUpFinish(challengeID: "ch-stepup", credential: samplePasskeyCredential)

        // APNs device registration for admin sale/deposit push.
        try await transport.registerPushDevice(
            token: "abc123",
            environment: "production",
            deviceName: "Alessandro's iPhone"
        )
        try await transport.unregisterPushDevice(token: "abc123")

        let requests = captured.withLock { $0 }
        func request(_ method: String, _ path: String) -> CapturedRequest? {
            requests.first { $0.method == method && $0.url.path == path }
        }

        let webhookGet = try #require(request("GET", "/api/admin/webhook"))
        #expect(webhookGet.cookie == "__Host-rd_session=sess-1; __Host-rd_csrf=csrf-1")
        #expect(webhookGet.csrf == nil)
        let webhookPut = try #require(request("PUT", "/api/admin/webhook"))
        #expect(webhookPut.csrf == "csrf-1")
        #expect(webhookPut.cookie?.contains("__Host-rd_session=sess-1") == true)
        #expect(webhookPut.json["url"] as? String == "https://hooks.zdr.sh/admin")
        #expect(webhookPut.json["events"] as? [String] == ["plan_activated"])
        #expect(webhookPut.json["enabled"] as? Bool == false)
        #expect(try #require(request("POST", "/api/admin/webhook/rotate")).csrf == "csrf-1")
        #expect(try #require(request("POST", "/api/admin/webhook/test")).csrf == "csrf-1")
        #expect(try #require(request("DELETE", "/api/admin/webhook")).csrf == "csrf-1")
        #expect(try #require(request("GET", "/api/admin/webhook/deliveries")).csrf == nil)

        let createReq = try #require(request("POST", "/api/admin/customers"))
        #expect(createReq.json["email"] as? String == "new@example.com")
        #expect(createReq.json["name"] as? String == "New")
        #expect(createReq.json["password"] as? String == "correct horse battery")
        #expect(createReq.json["locale"] as? String == "it")
        #expect(createReq.csrf == "csrf-1")

        #expect(try #require(request("GET", "/api/admin/invitations")).csrf == nil)
        let inviteReq = try #require(request("POST", "/api/admin/invitations"))
        #expect(inviteReq.json["email"] as? String == "invitee@example.com")
        #expect(inviteReq.json["name"] as? String == "Invitee")
        #expect(inviteReq.csrf == "csrf-1")
        #expect(try #require(request("DELETE", "/api/admin/invitations/inv-1")).csrf == "csrf-1")

        // Passkey ceremonies: begin has no body; finish carries the challenge in
        // the query and the WebAuthn assertion JSON in the body.
        let loginBeginReq = try #require(request("POST", "/api/auth/passkeys/login/begin"))
        #expect(loginBeginReq.body == nil)
        let loginFinishReq = try #require(request("POST", "/api/auth/passkeys/login/finish"))
        #expect(loginFinishReq.url.query?.contains("challenge=ch-login") == true)
        let finishBody = loginFinishReq.json
        #expect(finishBody["id"] as? String == "cred-1")
        #expect(finishBody["rawId"] as? String == "cred-1")
        #expect(finishBody["type"] as? String == "public-key")
        let response = try #require(finishBody["response"] as? [String: Any])
        #expect(response["clientDataJSON"] as? String == "Y2xpZW50")
        #expect(response["authenticatorData"] as? String == "YXV0aA")
        #expect(response["signature"] as? String == "c2lnbmF0dXJl")
        #expect(response["userHandle"] as? String == "dXNlci0x")
        #expect((finishBody["clientExtensionResults"] as? [String: Any])?.isEmpty == true)

        let stepBeginReq = try #require(request("POST", "/api/auth/stepup/passkey/begin"))
        #expect(stepBeginReq.body == nil)
        let stepFinishReq = try #require(request("POST", "/api/auth/stepup/passkey/finish"))
        #expect(stepFinishReq.url.query?.contains("challenge=ch-stepup") == true)
        #expect(stepFinishReq.json["id"] as? String == "cred-1")

        let pushReq = try #require(request("POST", "/api/admin/push/devices"))
        #expect(pushReq.csrf == "csrf-1")
        #expect(pushReq.json["token"] as? String == "abc123")
        #expect(pushReq.json["environment"] as? String == "production")
        #expect(pushReq.json["device_name"] as? String == "Alessandro's iPhone")
        #expect(try #require(request("DELETE", "/api/admin/push/devices/abc123")).csrf == "csrf-1")

        // Error mapping: a step-up refusal stays distinct from a reauth or a
        // plain forbidden, and the rate limit keeps its Retry-After.
        Wave125URLProtocol.handler = { req in
            (makeHTTP(req.url!, 403, ["Retry-After": "9"]), Data(#"{"error":{"code":"stepup_required","message":"Confirm."}}"#.utf8))
        }
        await #expect(throws: AdminError.stepUpRequired) { _ = try await transport.rotateWebhook() }
        Wave125URLProtocol.handler = { req in
            (makeHTTP(req.url!, 429, ["Retry-After": "9"]), Data(#"{"error":{"code":"rate_limited","message":"slow"}}"#.utf8))
        }
        await #expect(throws: AdminError.rateLimited(retryAfterSeconds: 9)) { _ = try await transport.testWebhook() }
    }

    // MARK: Store: webhook owner flow

    @Test("AdminStore webhook lifecycle uses step-up, owner gating, one-time secret and delivery refresh")
    @MainActor
    func webhookStoreFlow() async throws {
        let kc = InMemoryKeychainStorage()
        let (defaults, suite) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let transport = FakeAdminTransport()
        let sessionStore = AdminSessionStore(keychain: kc, userDefaults: defaults)
        let authorizer = FakePasskeyAuthorizer(result: .failure(AdminPasskeyAuthorizationError.unavailable))
        let store = AdminStore(transport: transport, sessionStore: sessionStore, reconnectDelays: [.seconds(60)], passkeyAuthorizer: authorizer)
        sessionStore.saveCredentials(AdminSessionCredentials(sessionCookie: "s", csrfCookie: "c"))
        await store.signIn(email: "o@zdr.sh", password: "pw")
        #expect(store.isAuthorizedAdmin && store.isOwner)

        let endpoint = AdminWebhookEndpoint(
            url: "https://hooks.zdr.sh/admin",
            events: ["deposit_credited"],
            enabled: true,
            verifyingKey: "verify-1",
            keyID: "key-1",
            hasSecret: true,
            consecutiveFailures: 1
        )
        let delivery = AdminWebhookDelivery(id: "d1", eventID: 42, eventKind: "deposit_credited", status: "delivered", attempts: 1, createdAt: "2026-12-17T08:00:00Z")
        await transport.setWebhook(AdminWebhookAnswer(endpoint: endpoint), deliveries: [delivery])
        await store.loadWebhook()
        #expect(store.webhookEndpoint == endpoint)
        #expect(store.webhookDeliveries.map(\.id) == ["d1"])
        #expect(store.webhookVerifyingKey == "verify-1")

        // Client-side validation sends nothing.
        #expect(await store.saveWebhook(url: "   ", events: ["plan_activated"], enabled: true) == false)
        #expect(store.errorMessage == "Enter the webhook URL.")
        #expect(await transport.webhookSaveCalls.isEmpty)
        #expect(await store.saveWebhook(url: "https://hooks.zdr.sh/admin", events: [], enabled: true) == false)
        #expect(store.errorMessage == "Select at least one event.")
        #expect(await transport.webhookSaveCalls.isEmpty)

        // Save hits step-up: the draft is kept and retried after the proof.
        await transport.setWebhook(AdminWebhookAnswer(endpoint: endpoint), error: AdminError.stepUpRequired, deliveries: [delivery])
        let firstSave = await store.saveWebhook(url: " https://hooks.zdr.sh/admin ", events: ["plan_activated", "plan_activated", "deposit_credited"], enabled: false)
        #expect(firstSave == false)
        #expect(store.pendingStepUpAction == .webhookSave)
        #expect(!store.pendingStepUpRequiresReauth)
        #expect(store.webhookEndpoint == endpoint)
        #expect(await transport.webhookSaveCalls.count == 1)
        #expect(await transport.webhookSaveCalls.first?.events == ["plan_activated", "deposit_credited"])

        let savedEndpoint = AdminWebhookEndpoint(url: "https://hooks.zdr.sh/admin", events: ["plan_activated", "deposit_credited"], enabled: false, verifyingKey: "verify-2", keyID: "key-2", hasSecret: true)
        await transport.setWebhook(AdminWebhookAnswer(endpoint: savedEndpoint, hmacSecret: "hmac-1", verifyingKey: "verify-2"), deliveries: [delivery])
        await store.completeStepUp(password: nil, code: "123456", recoveryCode: nil)
        #expect(store.pendingStepUpAction == nil)
        #expect(await transport.webhookSaveCalls.count == 2)
        #expect(store.webhookEndpoint == savedEndpoint)
        #expect(store.webhookHMACSecret == "hmac-1")
        #expect(store.webhookVerifyingKey == "verify-2")
        #expect(store.webhookStatusMessage?.contains("saved") == true)

        // Rotate: reauth_required is surfaced and the proof is retried.
        let rotated = AdminWebhookEndpoint(url: "https://hooks.zdr.sh/admin", events: ["plan_activated", "deposit_credited"], enabled: false, verifyingKey: "verify-3", keyID: "key-3", hasSecret: true)
        await transport.setWebhook(AdminWebhookAnswer(endpoint: rotated), error: AdminError.reauthRequired)
        #expect(await store.rotateWebhook() == false)
        #expect(store.pendingStepUpAction == .webhookRotate)
        #expect(store.pendingStepUpRequiresReauth)
        await transport.setWebhook(AdminWebhookAnswer(endpoint: rotated, hmacSecret: "hmac-2", verifyingKey: "verify-3"), deliveries: [delivery])
        await store.completeStepUp(password: "pw", code: nil, recoveryCode: nil)
        #expect(store.pendingStepUpAction == nil && !store.pendingStepUpRequiresReauth)
        #expect(store.webhookHMACSecret == "hmac-2")
        #expect(store.webhookVerifyingKey == "verify-3")
        #expect(store.webhookStatusMessage?.contains("rotated") == true)
        #expect(await transport.webhookRotateCalls == 2)

        // Test delivery: result, detail and refreshed log.
        await transport.setWebhook(AdminWebhookAnswer(endpoint: rotated), error: AdminError.stepUpRequired)
        await transport.setWebhookTestAnswer(AdminWebhookTestAnswer(status: "failed", detail: "HTTP 500", attempts: 2))
        #expect(await store.testWebhook() == false)
        #expect(store.pendingStepUpAction == .webhookTest)
        await transport.setWebhook(AdminWebhookAnswer(endpoint: rotated), deliveries: [delivery, AdminWebhookDelivery(id: "d2", eventKind: "test", status: "failed", attempts: 2, lastError: "HTTP 500")])
        await store.completeStepUp(password: nil, code: "111111", recoveryCode: nil)
        #expect(store.pendingStepUpAction == nil)
        #expect(store.webhookTestResult?.status == "failed")
        #expect(store.webhookTestResult?.detail == "HTTP 500")
        #expect(store.webhookStatusMessage?.contains("HTTP 500") == true)
        #expect(store.webhookDeliveries.count == 2)
        #expect(await transport.webhookTestCalls == 2)

        // Delete: owner + step-up, then local state is cleared.
        await transport.setWebhook(AdminWebhookAnswer(endpoint: rotated), error: AdminError.stepUpRequired)
        #expect(await store.deleteWebhook() == false)
        #expect(store.pendingStepUpAction == .webhookDelete)
        await transport.setWebhook(AdminWebhookAnswer(endpoint: rotated))
        await store.completeStepUp(password: nil, code: "222222", recoveryCode: nil)
        #expect(store.pendingStepUpAction == nil)
        #expect(store.webhookEndpoint == nil)
        #expect(store.webhookDeliveries.isEmpty)
        #expect(store.webhookHMACSecret == nil)
        #expect(store.webhookVerifyingKey == nil)
        #expect(store.webhookStatusMessage?.contains("removed") == true)

        // No endpoint: mutate methods refuse client-side.
        #expect(await store.testWebhook() == false)
        #expect(store.errorMessage == "Configure the admin webhook first.")
        #expect(await store.deleteWebhook() == false)
        #expect(store.errorMessage == "No admin webhook is configured.")

        // Load failure surfaces the transport error.
        await transport.setWebhook(AdminWebhookAnswer(), error: AdminError.offline("down"))
        await store.loadWebhook()
        #expect(store.errorMessage == "down")
        store.resetForBurn()
    }

    @Test("Admin webhook is readable by admins but mutations are owner-only")
    @MainActor
    func webhookAdminGating() async throws {
        let kc = InMemoryKeychainStorage()
        let (defaults, suite) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let transport = FakeAdminTransport()
        let authorizer = FakePasskeyAuthorizer(result: .failure(AdminPasskeyAuthorizationError.unavailable))
        let store = AdminStore(transport: transport, sessionStore: AdminSessionStore(keychain: kc, userDefaults: defaults), reconnectDelays: [.seconds(60)], passkeyAuthorizer: authorizer)
        await transport.setMe(AdminAuthMeResponse(
            user: AdminAuthUser(id: "a1", email: "admin@zdr.sh", name: "Admin", role: "admin"),
            mfa: AdminAuthMFAStatus(totp: true, passkeys: 0)
        ))
        await store.signIn(email: "admin@zdr.sh", password: "pw")
        #expect(store.isAuthorizedAdmin && !store.isOwner)

        let endpoint = AdminWebhookEndpoint(url: "https://hooks.zdr.sh/admin", events: ["plan_activated"], enabled: true, verifyingKey: "verify-1", keyID: "key-1", hasSecret: true)
        await transport.setWebhook(AdminWebhookAnswer(endpoint: endpoint))
        await store.loadWebhook()
        #expect(store.webhookEndpoint == endpoint)

        #expect(await store.saveWebhook(url: "https://hooks.zdr.sh/admin", events: ["provider_warning"], enabled: true) == false)
        #expect(store.errorMessage == "Owner access is required to change the admin webhook.")
        #expect(store.pendingStepUpAction == nil)
        #expect(await store.rotateWebhook() == false)
        #expect(store.errorMessage == "Owner access is required to rotate the admin webhook keys.")
        #expect(await store.testWebhook() == false)
        #expect(store.errorMessage == "Owner access is required to send a test delivery.")
        #expect(await store.deleteWebhook() == false)
        #expect(store.errorMessage == "Owner access is required to remove the admin webhook.")
        #expect(await transport.webhookSaveCalls.isEmpty)
        #expect(await transport.webhookRotateCalls == 0)
        #expect(await transport.webhookTestCalls == 0)
        #expect(await transport.webhookDeleteCalls == 0)

        // Role gating mirrors the customer actions for an admin store.
        #expect(store.canPerformCustomerAction(.suspend(reason: "x")))
        #expect(!store.canPerformCustomerAction(.setRole(role: "support")))
        #expect(!store.canPerformCustomerAction(.setFreeModels(models: [])))
        #expect(!store.canPerformCustomerAction(.setSubscription(AdminSubscriptionMutation(action: .cancel))))
        store.resetForBurn()
    }

    // MARK: Store: customer management

    @Test("AdminStore customer create, limits, free models, subscription, close, erase and invitations")
    @MainActor
    func customerManagementFlow() async throws {
        let kc = InMemoryKeychainStorage()
        let (defaults, suite) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let transport = FakeAdminTransport()
        let authorizer = FakePasskeyAuthorizer(result: .failure(AdminPasskeyAuthorizationError.unavailable))
        let sessionStore = AdminSessionStore(keychain: kc, userDefaults: defaults)
        let store = AdminStore(transport: transport, sessionStore: sessionStore, reconnectDelays: [.seconds(60)], passkeyAuthorizer: authorizer)
        await transport.setCustomerPages([AdminCustomerPage(customers: [AdminCustomerSummary(userID: "usr-1", email: "alice@example.com", name: "Alice")], nextCursor: nil)])
        let detail = makeDetail()
        await transport.setCustomerDetail(detail)
        await store.signIn(email: "o@zdr.sh", password: "pw")
        #expect(store.isAuthorizedAdmin && store.isOwner)

        await store.loadCustomerDetail(userID: "usr-1")
        #expect(store.selectedCustomerDetail?.account?.id == "acct-1")
        #expect(store.selectedCustomerDetail?.account?.freeModels == ["free-a"])

        // Limits via the draft, exactly as the editor builds them.
        let limitsAction = try AdminCustomerLimitsDraft(concurrency: "8", rpm: "120", dailyCap: "25.5", monthlyCap: "500").buildAction()
        #expect(await store.performCustomerAction(userID: "usr-1", action: limitsAction))
        #expect(store.customerActionMessage == "Account limits updated.")
        #expect(await transport.customerActionRequests.last?.1 == limitsAction)

        // Free models: grant then revoke.
        #expect(await store.performCustomerAction(userID: "usr-1", action: .setFreeModels(models: ["free-a", "free-b"])))
        #expect(store.customerActionMessage == "Free models updated: free-a, free-b.")
        #expect(await store.performCustomerAction(userID: "usr-1", action: .setFreeModels(models: [])))
        #expect(store.customerActionMessage == "Free-model entitlement cleared.")

        // Subscription grant / cancel / expire.
        let grant = AdminSubscriptionMutation(action: .grant, accountID: "acct-1", planCode: "pro", months: 3, grantBeta: true, note: "goodwill")
        #expect(await store.performCustomerAction(userID: "usr-1", action: .setSubscription(grant)))
        #expect(store.customerActionMessage == "Subscription granted and beta access enabled.")
        #expect(await store.performCustomerAction(userID: "usr-1", action: .setSubscription(AdminSubscriptionMutation(action: .cancel, accountID: "acct-1"))))
        #expect(store.customerActionMessage == "Subscription canceled at period end.")
        #expect(await store.performCustomerAction(userID: "usr-1", action: .setSubscription(AdminSubscriptionMutation(action: .expire, accountID: "acct-1"))))
        #expect(store.customerActionMessage == "Subscription ended.")

        // Close and erase messages come from the actual answer shape.
        await transport.setCustomerActionResult(AdminCustomerActionResult(notice: "queued", sessionsRevoked: 4, mailQueued: true))
        #expect(await store.performCustomerAction(userID: "usr-1", action: .close(confirm: "alice@example.com", reason: "requested", closeWithCredit: false)))
        #expect(store.customerActionMessage == "Account closed. 4 sessions revoked.")
        await transport.setCustomerActionResult(AdminCustomerActionResult(notice: "queued", message: "Accounts closed and agent disposal is finishing.", deleted: true, erasurePending: true))
        #expect(await store.performCustomerAction(userID: "usr-1", action: .delete(confirm: "alice@example.com", reason: "", closeWithCredit: false)))
        #expect(store.customerActionMessage == "Accounts closed and agent disposal is finishing.")
        await transport.setCustomerActionResult(AdminCustomerActionResult(notice: "queued", deleted: true, erasurePending: false))
        #expect(await store.performCustomerAction(userID: "usr-1", action: .delete(confirm: "alice@example.com", reason: "", closeWithCredit: false)))
        #expect(store.customerActionMessage == "Customer erased.")
        #expect(await store.performCustomerAction(userID: "usr-1", action: .unsuspendAccount(reason: "paid", accountID: "acct-1")))
        #expect(store.customerActionMessage == "Account billing hold cleared.")
        await transport.setCustomerActionResult(AdminCustomerActionResult(notice: "queued"))

        // A step-up refusal on any customer action is retried after the proof.
        await transport.setCustomerAction(error: AdminError.stepUpRequired)
        let before = await transport.customerActionRequests.count
        #expect(await store.performCustomerAction(userID: "usr-1", action: .suspend(reason: "abuse")) == false)
        #expect(store.pendingStepUpAction == .customerAction)
        #expect(!store.pendingStepUpRequiresReauth)
        #expect(store.customerActionMessage == nil)
        await transport.setCustomerAction(error: nil)
        await store.completeStepUp(password: nil, code: "123456", recoveryCode: nil)
        #expect(store.pendingStepUpAction == nil)
        #expect(store.customerActionMessage == "Customer suspended.")
        #expect(await transport.customerActionRequests.count == before + 2)
        #expect(await transport.customerActionRequests.last?.1 == .suspend(reason: "abuse"))

        // Role gating: non-owner actions and self targets are refused before
        // any request leaves the app.
        await transport.setCustomerAction(error: nil)
        await transport.setCustomerActionResult(AdminCustomerActionResult(notice: "queued"))
        let ownerRequests = await transport.customerActionRequests.count
        #expect(await store.performCustomerAction(userID: "u1", action: .suspend(reason: "x")) == false)
        #expect(store.errorMessage == "You cannot perform this action on your own account.")
        #expect(await transport.customerActionRequests.count == ownerRequests)
        #expect(await store.performCustomerAction(userID: "u1", action: .resendVerification))
        #expect(await transport.customerActionRequests.count == ownerRequests + 1)

        // Customer creation with a step-up retry.
        let adminMe = AdminAuthMeResponse(
            user: AdminAuthUser(id: "a1", email: "admin@zdr.sh", name: "Admin", role: "admin"),
            mfa: AdminAuthMFAStatus(totp: true, passkeys: 0)
        )
        await transport.setMe(adminMe)
        await transport.setCreateCustomerError(AdminError.reauthRequired)
        #expect(await store.createCustomer(email: " new@example.com ", name: " New Customer ", password: "correct horse battery") == false)
        #expect(store.pendingStepUpAction == .createCustomer)
        #expect(store.pendingStepUpRequiresReauth)
        #expect(store.isOwner) // role only changes on a fresh /me verification
        await transport.setCreateCustomerError(nil)
        await store.completeStepUp(password: nil, code: "654321", recoveryCode: nil)
        #expect(store.pendingStepUpAction == nil && !store.pendingStepUpRequiresReauth)
        #expect(store.createdCustomer?.person.id == "usr-new")
        #expect(store.createdCustomer?.accountID == "acct-new")
        #expect(store.createdCustomerPassword == "correct horse battery")
        #expect(store.customerDirectoryMessage == "Customer created. Hand over the password out of band.")
        #expect(await transport.createCustomerCalls.count == 2)
        #expect(await transport.createCustomerCalls.last?.0 == "new@example.com")
        #expect(await transport.createCustomerCalls.last?.1 == "New Customer")
        #expect(await transport.createCustomerCalls.last?.2 == "correct horse battery")
        #expect(await transport.createCustomerCalls.last?.3 == "en")

        // Empty create fields are refused client-side.
        #expect(await store.createCustomer(email: " ", name: "", password: "") == false)
        #expect(store.errorMessage == "Enter an email, a name and a password.")

        // Invitations: load (invalid rows dropped), create with step-up, revoke.
        await transport.setInvitations(AdminInvitationPage(
            invitations: [
                AdminInvitation(id: "inv-1", email: "invitee@example.com", name: "Invitee", createdAt: "2026-12-17T08:00:00Z", expiresAt: "2026-12-24T08:00:00Z"),
                AdminInvitation(id: "", email: "", name: "", createdAt: "", expiresAt: "")
            ],
            truncated: true
        ))
        await store.loadInvitations()
        #expect(store.invitations.map(\.id) == ["inv-1"])
        #expect(store.invitationsTruncated)

        #expect(await store.createInvitation(email: "bad", name: nil) == false)
        #expect(store.errorMessage == "Enter a valid email address.")
        await transport.setInvitationCreateError(AdminError.stepUpRequired)
        #expect(await store.createInvitation(email: "new@example.com", name: "New Person") == false)
        #expect(store.pendingStepUpAction == .invitationCreate)
        await transport.setInvitationCreateError(nil)
        await store.completeStepUp(password: "pw", code: nil, recoveryCode: nil)
        #expect(store.pendingStepUpAction == nil)
        #expect(store.invitationStatusMessage?.contains("Invitation sent to new@example.com") == true)
        #expect(await transport.invitationCreateCalls.count == 2)
        #expect(await transport.invitationCreateCalls.last?.0 == "new@example.com")
        #expect(await transport.invitationCreateCalls.last?.1 == "New Person")

        await transport.setInvitationRevokeError(AdminError.stepUpRequired)
        #expect(await store.revokeInvitation(id: "inv-1") == false)
        #expect(store.pendingStepUpAction == .invitationRevoke)
        await transport.setInvitationRevokeError(nil)
        await store.completeStepUp(password: nil, code: "123456", recoveryCode: nil)
        #expect(store.pendingStepUpAction == nil)
        #expect(store.invitationStatusMessage == "Invitation revoked.")
        #expect(await transport.invitationRevokeCalls == ["inv-1", "inv-1"])

        // Admin store: owner-only actions refuse before sending, quotas allowed.
        let adminTransport = FakeAdminTransport()
        let (adminDefaults, adminSuite) = makeIsolatedDefaults()
        defer { adminDefaults.removePersistentDomain(forName: adminSuite) }
        let adminStore = AdminStore(
            transport: adminTransport,
            sessionStore: AdminSessionStore(keychain: kc, userDefaults: adminDefaults),
            reconnectDelays: [.seconds(60)],
            passkeyAuthorizer: FakePasskeyAuthorizer(result: .failure(AdminPasskeyAuthorizationError.unavailable))
        )
        await adminTransport.setMe(adminMe)
        await adminStore.signIn(email: "admin@zdr.sh", password: "pw")
        #expect(adminStore.isAuthorizedAdmin && !adminStore.isOwner)
        #expect(!adminStore.canPerformCustomerAction(.setRole(role: "support")))
        #expect(await adminStore.performCustomerAction(userID: "usr-1", action: .setRole(role: "support")) == false)
        #expect(adminStore.errorMessage == "Owner access is required for this action.")
        #expect(await adminTransport.customerActionRequests.isEmpty)
        #expect(await adminStore.performCustomerAction(userID: "usr-1", action: .setLimits(concurrency: 2, rpm: nil, dailyCapNano: nil, monthlyCapNano: nil)))
        #expect(await adminTransport.customerActionRequests.count == 1)
        #expect(await adminStore.createCustomer(email: "x@example.com", name: "X", password: "correct horse battery"))
        #expect(await adminTransport.createCustomerCalls.count == 1)
        #expect(await adminStore.createInvitation(email: "y@example.com", name: nil))
        #expect(await adminStore.revokeInvitation(id: "inv-1"))
        adminStore.resetForBurn()
        store.resetForBurn()
    }

    // MARK: Passkey state machine

    @Test("Passkey sign-in and step-up drive the begin/authorize/finish state machine with an injected authorizer")
    @MainActor
    func passkeyStateMachine() async throws {
        let kc = InMemoryKeychainStorage()
        let (defaults, suite) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let transport = FakeAdminTransport()
        let sessionStore = AdminSessionStore(keychain: kc, userDefaults: defaults)
        let authorizer = FakePasskeyAuthorizer(result: .success(samplePasskeyCredential))
        let store = AdminStore(transport: transport, sessionStore: sessionStore, reconnectDelays: [.seconds(60)], passkeyAuthorizer: authorizer)

        await transport.setMe(AdminAuthMeResponse(
            user: AdminAuthUser(id: "u1", email: "passkey@zdr.sh", name: "Passkey", role: "owner"),
            mfa: AdminAuthMFAStatus(totp: false, passkeys: 1)
        ))
        await store.signInWithPasskey()
        #expect(store.isAuthorizedAdmin)
        #expect(store.enrolledPasskeyCount == 1)
        #expect(authorizer.authorizeCalls.count == 1)
        #expect(authorizer.authorizeCalls.first?.challengeID == "ch-login")
        #expect(authorizer.authorizeCalls.first?.publicKey.challenge == "Y2hhbGxlbmdl")
        #expect(await transport.passkeyLoginFinishCalls.count == 1)
        #expect(await transport.passkeyLoginFinishCalls.first?.0 == "ch-login")
        #expect(await transport.passkeyLoginFinishCalls.first?.1 == samplePasskeyCredential)

        // A step-up refusal on a pricing change is completed by the passkey.
        await transport.setPolicy(error: AdminError.stepUpRequired)
        await store.updatePricingPolicy(premiumPct: 17)
        #expect(store.pendingStepUpAction == .updatePricingPolicy)
        await transport.setPolicy(error: nil, response: AdminPricingPolicyResponse(premiumPct: 17, targetMarginPct: 45, floorMarginPct: 30))
        await store.completeStepUpWithPasskey()
        #expect(await transport.passkeyStepUpBeginCalls == 1)
        #expect(await transport.passkeyStepUpFinishCalls.count == 1)
        #expect(await transport.passkeyStepUpFinishCalls.first?.0 == "ch-stepup")
        #expect(await transport.passkeyStepUpFinishCalls.first?.1 == samplePasskeyCredential)
        #expect(authorizer.authorizeCalls.count == 2)
        #expect(authorizer.authorizeCalls.last?.challengeID == "ch-stepup")
        #expect(store.pendingStepUpAction == nil)
        #expect((store.pricingStatusMessage ?? "").contains("17.0"))

        // A failed passkey finish keeps the pending operation for another try.
        await transport.setApply(error: AdminError.stepUpRequired)
        await store.applyPricing()
        #expect(store.pendingStepUpAction == .applyPricing)
        await transport.setApply(error: nil)
        await transport.setPasskeyStepUpFinishError(AdminError.forbidden(code: "passkey_invalid", message: "Passkey sign-in failed."))
        await store.completeStepUpWithPasskey()
        #expect(store.pendingStepUpAction == .applyPricing)
        #expect(store.errorMessage == "Passkey sign-in failed.")
        await transport.setPasskeyStepUpFinishError(nil)
        await store.completeStepUpWithPasskey()
        #expect(store.pendingStepUpAction == nil)
        #expect(store.pricingStatusMessage?.contains("8") == true)

        // Cancellation leaves the session signed out and never posts a finish.
        let cancelTransport = FakeAdminTransport()
        let (cancelledDefaults, cancelledSuite) = makeIsolatedDefaults()
        defer { cancelledDefaults.removePersistentDomain(forName: cancelledSuite) }
        let cancelledAuthorizer = FakePasskeyAuthorizer(result: .failure(AdminPasskeyAuthorizationError.cancelled))
        let cancelledStore = AdminStore(
            transport: cancelTransport,
            sessionStore: AdminSessionStore(keychain: kc, userDefaults: cancelledDefaults),
            reconnectDelays: [.seconds(60)],
            passkeyAuthorizer: cancelledAuthorizer
        )
        await cancelTransport.setMe(AdminAuthMeResponse(
            user: AdminAuthUser(id: "u1", email: "passkey@zdr.sh", name: "Passkey", role: "owner"),
            mfa: AdminAuthMFAStatus(totp: false, passkeys: 1)
        ))
        await cancelledStore.signInWithPasskey()
        #expect(!cancelledStore.isAuthorizedAdmin)
        #expect(cancelledStore.errorMessage == "Passkey verification was canceled.")
        #expect(await cancelTransport.passkeyLoginFinishCalls.isEmpty)

        // A begin failure and a finish refusal surface their mapped errors.
        let failingTransport = FakeAdminTransport()
        let (failingDefaults, failingSuite) = makeIsolatedDefaults()
        defer { failingDefaults.removePersistentDomain(forName: failingSuite) }
        let failingStore = AdminStore(
            transport: failingTransport,
            sessionStore: AdminSessionStore(keychain: kc, userDefaults: failingDefaults),
            reconnectDelays: [.seconds(60)],
            passkeyAuthorizer: FakePasskeyAuthorizer(result: .success(samplePasskeyCredential))
        )
        await failingTransport.setMe(AdminAuthMeResponse(
            user: AdminAuthUser(id: "u1", email: "passkey@zdr.sh", name: "Passkey", role: "owner"),
            mfa: AdminAuthMFAStatus(totp: false, passkeys: 1)
        ))
        await failingTransport.setPasskeyLoginBeginError(AdminError.rateLimited(retryAfterSeconds: 30))
        await failingStore.signInWithPasskey()
        #expect(failingStore.errorMessage?.contains("30") == true)
        await failingTransport.setPasskeyLoginBeginError(nil)
        await failingTransport.setPasskeyLoginFinishError(AdminError.forbidden(code: "passkey_invalid", message: "Passkey sign-in failed."))
        await failingStore.signInWithPasskey()
        #expect(!failingStore.isAuthorizedAdmin)
        #expect(failingStore.errorMessage == "Passkey sign-in failed.")

        // A step-up begin failure is surfaced without clearing the pending action.
        await transport.setStepUpBeginError(AdminError.offline("offline"))
        await transport.setApply(error: AdminError.stepUpRequired)
        await store.applyPricing()
        await store.completeStepUpWithPasskey()
        #expect(store.pendingStepUpAction == .applyPricing)
        #expect(store.errorMessage == "offline")

        store.resetForBurn()
        cancelledStore.resetForBurn()
        failingStore.resetForBurn()
    }
}
