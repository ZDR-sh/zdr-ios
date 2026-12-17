import Foundation
import os
import Testing
import ZDRCrypto
@testable import ZDRProtocol

// MARK: - Helpers

private final class Wave124URLProtocol: URLProtocol, @unchecked Sendable {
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
    config.protocolClasses = [Wave124URLProtocol.self]
    return URLSession(configuration: config)
}

private func makeHTTP(_ url: URL, _ status: Int, _ headers: [String: String] = [:]) -> HTTPURLResponse {
    HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
}

private func makeIsolatedDefaults() -> (UserDefaults, String) {
    let suite = "zdr.test.wave124.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    return (defaults, suite)
}

final class FakeAdminWSLink: AdminWebSocketLink, @unchecked Sendable {
    let state: OSAllocatedUnfairLock<(sent: [String], incoming: [Result<String, Error>], closed: Bool)>
    let onClose: (@Sendable () -> Void)?

    init(incoming: [Result<String, Error>], onClose: (@Sendable () -> Void)? = nil) {
        self.state = OSAllocatedUnfairLock(initialState: ([], incoming, false))
        self.onClose = onClose
    }

    var sentMessages: [String] { state.withLock(\.sent) }
    var isClosed: Bool { state.withLock(\.closed) }

    func sendText(_ text: String) async throws {
        state.withLock { $0.sent.append(text) }
    }

    func receiveText() async throws -> String {
        while !Task.isCancelled {
            let next: Result<String, Error>? = state.withLock { s in
                guard !s.incoming.isEmpty else { return nil }
                return s.incoming.removeFirst()
            }
            if let next {
                return try next.get()
            }
            try await Task.sleep(for: .milliseconds(5))
        }
        throw CancellationError()
    }

    func close() async {
        state.withLock { $0.closed = true }
        onClose?()
    }
}

private final class FakeAdminWSConnector: AdminWebSocketConnector, @unchecked Sendable {
    let state: OSAllocatedUnfairLock<(calls: [(URL, String, Bool)], links: [FakeAdminWSLink])>

    init(links: [FakeAdminWSLink]) {
        self.state = OSAllocatedUnfairLock(initialState: ([], links))
    }

    var calls: [(URL, String, Bool)] { state.withLock(\.calls) }

    func connect(url: URL, cookieHeader: String, requiresTLS13: Bool) async throws -> any AdminWebSocketLink {
        state.withLock { s in
            s.calls.append((url, cookieHeader, requiresTLS13))
            if !s.links.isEmpty {
                return s.links.removeFirst()
            }
            return FakeAdminWSLink(incoming: [.failure(AdminError.offline("end"))])
        }
    }
}

actor FakeAdminTransport: AdminTransport {
    nonisolated let appOrigin = URL(string: "https://zdr.sh")!
    var loginResponse = AdminAuthLoginResponse()
    var loginError: Error?
    var mfaError: Error?
    var stepUpError: Error?
    var meResponse = AdminAuthMeResponse(
        user: AdminAuthUser(id: "u1", email: "owner@zdr.sh", name: "Owner", role: "owner"),
        mfa: AdminAuthMFAStatus(totp: true, passkeys: 1)
    )
    var meError: Error?
    var logoutCount = 0
    var resetCookiesCount = 0
    var pulseResponse = AdminPulseResponse()
    var pulseError: Error?
    var overviewResponse = AdminOverview(moneroOpen: true, trocadorOpen: true, anyDepositsOpen: true, premiumPct: 16, targetMarginPct: 46, floorMarginPct: 30)
    var overviewError: Error?
    var economicsResponse = AdminEconomics(
        live: AdminEconomicsLive(usageRevenue30dEur: 1000, upstreamCost30dEur: 540, contributionMargin30dPct: 46, activeSandboxes: 5, fixedOpexExcluded: true),
        constants: AdminEconomicsConstants(floorPct: 30, premiumPct: 16, targetMarginPct: 46, fixedOpexExcluded: true)
    )
    var economicsError: Error?
    var eventsResponses: [[AdminEvent]] = [[]]
    var eventsRequests: [(Int64, Int)] = []
    var eventsError: Error?
    var customerPages: [AdminCustomerPage] = [AdminCustomerPage(customers: [], nextCursor: nil)]
    var customerRequests: [(AdminCustomerSort, String?)] = []
    var customerSearchRequests: [(AdminCustomerSort, String?, String?)] = []
    var customerError: Error?
    var customerDetailResponse = AdminCustomerDetail(
        person: AdminCustomerPerson(id: "u1", email: "alice@example.com", name: "Alice", staffRole: "user", status: "active", emailVerified: true)
    )
    var customerDetailError: Error?
    var customerActionRequests: [(String, AdminCustomerAction)] = []
    var customerActionError: Error?
    var customerActionResult = AdminCustomerActionResult(notice: "queued")
    var policyError: Error?
    var policyResponse = AdminPricingPolicyResponse(premiumPct: 18, targetMarginPct: 48, floorMarginPct: 30)
    var applyError: Error?
    var applyResponse = AdminPricingApplyResponse(status: "ok", appliedCount: 8, message: nil)
    var streamLinks: [FakeAdminWSLink] = []
    var streamOpenCount = 0
    var streamError: Error?

    // Wave 125 admin management: webhook, customer creation, invitations, passkeys.
    var webhookAnswer = AdminWebhookAnswer()
    var webhookError: Error?
    var webhookSaveCalls: [AdminWebhookDraft] = []
    var webhookRotateCalls = 0
    var webhookTestCalls = 0
    var webhookDeleteCalls = 0
    var webhookDeliveries: [AdminWebhookDelivery] = []
    var webhookDeliveriesError: Error?
    var webhookTestAnswer = AdminWebhookTestAnswer(status: "delivered", attempts: 1)
    var webhookTestError: Error?
    var createdCustomer = AdminCustomerCreated(
        person: AdminCustomerPerson(id: "usr-new", email: "new@example.com", name: "New Customer"),
        accountID: "acct-new"
    )
    var createCustomerError: Error?
    var createCustomerCalls: [(String, String, String, String?)] = []
    var invitationPage = AdminInvitationPage()
    var invitationsError: Error?
    var invitationCreateError: Error?
    var invitationRevokeError: Error?
    var invitationCreateCalls: [(String, String?)] = []
    var invitationRevokeCalls: [String] = []
    var invitationToCreate = AdminInvitation(id: "inv-2", email: "invitee@example.com", name: "Invitee")
    var passkeyLoginBeginResponse = AdminPasskeyBeginResponse(
        challengeID: "ch-login",
        publicKey: AdminPasskeyRequestOptions(challenge: "Y2hhbGxlbmdl", rpID: "zdr.sh", timeout: 60000, userVerification: "required")
    )
    var passkeyLoginBeginError: Error?
    var passkeyLoginFinishError: Error?
    var passkeyLoginFinishCalls: [(String, AdminPasskeyCredential)] = []
    var passkeyStepUpBeginResponse = AdminPasskeyBeginResponse(
        challengeID: "ch-stepup",
        publicKey: AdminPasskeyRequestOptions(challenge: "c3RlcHVw", rpID: "zdr.sh", timeout: 60000, userVerification: "preferred")
    )
    var passkeyStepUpBeginError: Error?
    var passkeyStepUpFinishError: Error?
    var passkeyStepUpBeginCalls = 0
    var passkeyStepUpFinishCalls: [(String, AdminPasskeyCredential)] = []

    func setLogin(_ r: AdminAuthLoginResponse, error: Error? = nil) { loginResponse = r; loginError = error }
    func setMFAError(_ e: Error?) { mfaError = e }
    func setStepUpError(_ e: Error?) { stepUpError = e }
    func setMe(_ r: AdminAuthMeResponse, error: Error? = nil) { meResponse = r; meError = error }
    func setPulse(_ r: AdminPulseResponse, error: Error? = nil) { pulseResponse = r; pulseError = error }
    func setDataErrors(overview: Error? = nil, economics: Error? = nil, events: Error? = nil, customers: Error? = nil) {
        overviewError = overview; economicsError = economics; eventsError = events; customerError = customers
    }
    func setEventsQueue(_ q: [[AdminEvent]]) { eventsResponses = q }
    func setCustomerPages(_ p: [AdminCustomerPage]) { customerPages = p }
    func setCustomerDetail(_ detail: AdminCustomerDetail, error: Error? = nil) {
        customerDetailResponse = detail
        customerDetailError = error
    }
    func setCustomerAction(error: Error? = nil) { customerActionError = error }
    func setPolicy(error: Error? = nil, response: AdminPricingPolicyResponse? = nil) {
        policyError = error
        if let response { policyResponse = response }
    }
    func setApply(error: Error? = nil, response: AdminPricingApplyResponse? = nil) {
        applyError = error
        if let response { applyResponse = response }
    }
    func setStreamLinks(_ links: [FakeAdminWSLink], error: Error? = nil) { streamLinks = links; streamError = error }

    func login(email: String, password: String) async throws -> AdminAuthLoginResponse {
        if let loginError { throw loginError }
        return loginResponse
    }
    func submitMFA(code: String?, recoveryCode: String?) async throws -> AdminAuthLoginResponse {
        if let mfaError { throw mfaError }
        return AdminAuthLoginResponse()
    }
    func stepUp(password: String?, code: String?, recoveryCode: String?) async throws {
        if let stepUpError { throw stepUpError }
    }
    func fetchMe() async throws -> AdminAuthMeResponse {
        if let meError { throw meError }
        return meResponse
    }
    func logout() async { logoutCount += 1 }
    func fetchPulse(window: AdminPulseWindow) async throws -> AdminPulseResponse {
        if let pulseError { throw pulseError }
        return pulseResponse
    }
    func fetchEvents(sinceID: Int64, limit: Int) async throws -> [AdminEvent] {
        eventsRequests.append((sinceID, limit))
        if let eventsError { throw eventsError }
        if eventsResponses.count > 1 { return eventsResponses.removeFirst() }
        return eventsResponses.first ?? []
    }
    func fetchOverview() async throws -> AdminOverview {
        if let overviewError { throw overviewError }
        return overviewResponse
    }
    func fetchEconomics() async throws -> AdminEconomics {
        if let economicsError { throw economicsError }
        return economicsResponse
    }
    func fetchCustomers(sort: AdminCustomerSort, cursor: String?) async throws -> AdminCustomerPage {
        customerRequests.append((sort, cursor))
        if let customerError { throw customerError }
        if customerPages.count > 1 { return customerPages.removeFirst() }
        return customerPages.first ?? AdminCustomerPage(customers: [])
    }
    func searchCustomers(sort: AdminCustomerSort, cursor: String?, query: String?) async throws -> AdminCustomerPage {
        customerSearchRequests.append((sort, cursor, query))
        if let customerError { throw customerError }
        if customerPages.count > 1 { return customerPages.removeFirst() }
        return customerPages.first ?? AdminCustomerPage(customers: [])
    }
    func fetchCustomerDetail(userID: String) async throws -> AdminCustomerDetail {
        if let customerDetailError { throw customerDetailError }
        return customerDetailResponse
    }
    func performCustomerAction(userID: String, action: AdminCustomerAction) async throws -> AdminCustomerActionResult {
        customerActionRequests.append((userID, action))
        if let customerActionError { throw customerActionError }
        return customerActionResult
    }
    func updatePricingPolicy(premiumPct: Double) async throws -> AdminPricingPolicyResponse {
        if let policyError { throw policyError }
        return policyResponse
    }
    func applyPricing() async throws -> AdminPricingApplyResponse {
        if let applyError { throw applyError }
        return applyResponse
    }
    func openEventStream() async throws -> any AdminWebSocketLink {
        streamOpenCount += 1
        if let streamError { throw streamError }
        if !streamLinks.isEmpty { return streamLinks.removeFirst() }
        return FakeAdminWSLink(incoming: [])
    }
    func resetLocalCookies() async { resetCookiesCount += 1 }

    func setWebhook(_ answer: AdminWebhookAnswer, error: Error? = nil, deliveries: [AdminWebhookDelivery] = []) {
        webhookAnswer = answer
        webhookError = error
        webhookDeliveries = deliveries
    }
    func fetchWebhook() async throws -> AdminWebhookAnswer {
        if let webhookError { throw webhookError }
        return webhookAnswer
    }
    func saveWebhook(_ draft: AdminWebhookDraft) async throws -> AdminWebhookAnswer {
        webhookSaveCalls.append(draft)
        if let webhookError { throw webhookError }
        return webhookAnswer
    }
    func rotateWebhook() async throws -> AdminWebhookAnswer {
        webhookRotateCalls += 1
        if let webhookError { throw webhookError }
        return webhookAnswer
    }
    func testWebhook() async throws -> AdminWebhookTestAnswer {
        webhookTestCalls += 1
        if let webhookTestError { throw webhookTestError }
        if let webhookError { throw webhookError }
        return webhookTestAnswer
    }
    func deleteWebhook() async throws {
        webhookDeleteCalls += 1
        if let webhookError { throw webhookError }
    }
    func fetchWebhookDeliveries() async throws -> [AdminWebhookDelivery] {
        if let webhookDeliveriesError { throw webhookDeliveriesError }
        return webhookDeliveries
    }
    func createCustomer(email: String, name: String, password: String, locale: String?) async throws -> AdminCustomerCreated {
        createCustomerCalls.append((email, name, password, locale))
        if let createCustomerError { throw createCustomerError }
        return createdCustomer
    }
    func fetchInvitations() async throws -> AdminInvitationPage {
        if let invitationsError { throw invitationsError }
        return invitationPage
    }
    func createInvitation(email: String, name: String?) async throws -> AdminInvitation {
        invitationCreateCalls.append((email, name))
        if let invitationCreateError { throw invitationCreateError }
        return AdminInvitation(id: invitationToCreate.id, email: email, name: name ?? "", createdAt: "2026-12-17T09:00:00Z", expiresAt: "2026-12-24T09:00:00Z")
    }
    func revokeInvitation(id: String) async throws {
        invitationRevokeCalls.append(id)
        if let invitationRevokeError { throw invitationRevokeError }
    }
    func passkeyLoginBegin() async throws -> AdminPasskeyBeginResponse {
        if let passkeyLoginBeginError { throw passkeyLoginBeginError }
        return passkeyLoginBeginResponse
    }
    func passkeyLoginFinish(challengeID: String, credential: AdminPasskeyCredential) async throws -> AdminAuthLoginResponse {
        passkeyLoginFinishCalls.append((challengeID, credential))
        if let passkeyLoginFinishError { throw passkeyLoginFinishError }
        return AdminAuthLoginResponse(mfaRequired: false, user: AdminAuthUser(id: "u1", email: "o@zdr.sh", name: "Owner", role: "owner"))
    }
    func passkeyStepUpBegin() async throws -> AdminPasskeyBeginResponse {
        passkeyStepUpBeginCalls += 1
        if let passkeyStepUpBeginError { throw passkeyStepUpBeginError }
        return passkeyStepUpBeginResponse
    }
    func passkeyStepUpFinish(challengeID: String, credential: AdminPasskeyCredential) async throws {
        passkeyStepUpFinishCalls.append((challengeID, credential))
        if let passkeyStepUpFinishError { throw passkeyStepUpFinishError }
    }

    func setCreateCustomerError(_ error: Error?) { createCustomerError = error }
    func setInvitations(_ page: AdminInvitationPage, error: Error? = nil) {
        invitationPage = page
        invitationsError = error
    }
    func setInvitationCreateError(_ error: Error?) { invitationCreateError = error }
    func setInvitationRevokeError(_ error: Error?) { invitationRevokeError = error }
    func setPasskeyLoginBeginError(_ error: Error?) { passkeyLoginBeginError = error }
    func setPasskeyLoginFinishError(_ error: Error?) { passkeyLoginFinishError = error }
    func setStepUpBeginError(_ error: Error?) { passkeyStepUpBeginError = error }
    func setPasskeyStepUpFinishError(_ error: Error?) { passkeyStepUpFinishError = error }
    func setWebhookTestAnswer(_ answer: AdminWebhookTestAnswer) { webhookTestAnswer = answer }
    func setCustomerActionResult(_ result: AdminCustomerActionResult) { customerActionResult = result }
}

// MARK: - Tests

@Suite("Wave 124 Admin, MicroVM GA, Catalog & Trocador", .serialized)
struct Wave124AdminAndGATests {

    @Test("RBAC, MFA, Trocador rating, catalog, and CloudBetaStatus GA contracts")
    func rbacCatalogAndGAContracts() throws {
        // Roles
        for (raw, expected, capable, label) in [
            ("owner", AdminRole.owner, true, "Owner"),
            ("ADMIN", AdminRole.admin, true, "Admin"),
            ("user", AdminRole.user, false, "User"),
            ("support", AdminRole.support, false, "Support"),
            ("viewer", AdminRole.viewer, false, "Viewer"),
            ("member", AdminRole.member, false, "User"),
            ("other", AdminRole.unknown, false, "Unknown"),
            (nil, AdminRole.unknown, false, "Unknown")
        ] as [(String?, AdminRole, Bool, String)] {
            let role = AdminRole(rawRole: raw)
            #expect(role == expected)
            #expect(role.isAdminCapable == capable)
            #expect(role.displayName == label)
        }

        // verifyAdminAccess matrix
        let owner = AdminAuthUser(id: "1", email: "o@zdr.sh", name: "", role: "owner")
        let admin = AdminAuthUser(id: "2", email: "a@zdr.sh", name: "Alice", role: "admin", totpEnabled: true)
        #expect(throws: Never.self) {
            if case .success(let id) = AdminAuthMeResponse(user: owner, mfa: AdminAuthMFAStatus(totp: true)).verifyAdminAccess() {
                #expect(id.name == "o@zdr.sh")
                #expect(id.role == .owner)
            } else { Issue.record("Expected owner success") }
        }
        if case .success(let id) = AdminAuthMeResponse(user: owner, mfa: AdminAuthMFAStatus(passkeys: 1)).verifyAdminAccess() {
            #expect(id.role == .owner)
        } else { Issue.record("Expected passkey success") }
        if case .success = AdminAuthMeResponse(user: admin, mfa: nil).verifyAdminAccess() {} else { Issue.record("Expected totpEnabled success") }
        if case .success = AdminAuthMeResponse(user: owner, mfa: AdminAuthMFAStatus(enrolled: true)).verifyAdminAccess() {} else { Issue.record("Expected enrolled success") }
        if case .success = AdminAuthMeResponse(user: owner, mfa: AdminAuthMFAStatus(enabled: true)).verifyAdminAccess() {} else { Issue.record("Expected enabled success") }
        if case .success = AdminAuthMeResponse(user: owner, mfa: AdminAuthMFAStatus(verified: true)).verifyAdminAccess() {} else { Issue.record("Expected verified success") }
        if case .success = AdminAuthMeResponse(user: owner, mfa: AdminAuthMFAStatus(passed: true)).verifyAdminAccess() {} else { Issue.record("Expected passed success") }

        #expect(AdminAuthMeResponse(user: owner, mfa: AdminAuthMFAStatus(totp: true), keyExchanged: true).verifyAdminAccess() == .failure(.keyExchangedSessionRejected))
        #expect(AdminAuthMeResponse(user: owner, mfa: AdminAuthMFAStatus(totp: true), session: AdminAuthSessionInfo(keyExchanged: true)).verifyAdminAccess() == .failure(.keyExchangedSessionRejected))
        #expect(AdminAuthMeResponse(user: owner, mfa: AdminAuthMFAStatus(totp: true), mfaRequired: true).verifyAdminAccess() == .failure(.mfaRequired))
        #expect(AdminAuthMeResponse(user: owner, mfa: AdminAuthMFAStatus(required: true, totp: true)).verifyAdminAccess() == .failure(.mfaRequired))
        #expect(AdminAuthMeResponse(user: nil).verifyAdminAccess() == .failure(.unauthorized))
        for nonAdmin in ["user", "support", "viewer", "member"] {
            let u = AdminAuthUser(id: "x", email: "x@zdr.sh", role: nonAdmin)
            #expect(AdminAuthMeResponse(user: u, mfa: AdminAuthMFAStatus(totp: true)).verifyAdminAccess() == .failure(.notAdminRole))
        }
        #expect(AdminAuthMeResponse(user: owner, mfa: AdminAuthMFAStatus(totp: false, passkeys: 0)).verifyAdminAccess() == .failure(.mfaNotEnrolled))
        #expect(AdminAuthMeResponse(user: owner, mfa: AdminAuthMFAStatus(totp: true, verified: false)).verifyAdminAccess() == .failure(.mfaNotEnrolled))
        #expect(AdminAuthMeResponse(user: owner, mfa: AdminAuthMFAStatus(totp: true, passed: false)).verifyAdminAccess() == .failure(.mfaNotEnrolled))
        #expect(AdminAuthMeResponse(user: owner, mfa: nil).verifyAdminAccess() == .failure(.mfaNotEnrolled))

        // Trocador KYC ratings
        #expect(TrocadorKYCRating.validated(nil) == .b)
        #expect(TrocadorKYCRating.validated("  ") == .b)
        #expect(TrocadorKYCRating.validated("a") == .a)
        #expect(TrocadorKYCRating.validated("B") == .b)
        #expect(TrocadorKYCRating.validated("C") == nil)
        #expect(TrocadorKYCRating.validated("D") == nil)

        // Catalog updates
        let ids = Set(ZDRModelCatalog.builtinModels.map(\.id))
        #expect(!ids.contains("deepseek-v4-flash"))
        #expect(ids.contains("kimi-k3.1-pro-abliterated"))
        #expect(ids.contains("qwen4-35b-abliterated"))
        #expect(ZDRModelCatalog.normalizedModelID("deepseek-v4-flash") == ZDRModelCatalog.defaultModelID)
        #expect(ZDRModelCatalog.normalizedModelID("  ") == ZDRModelCatalog.defaultModelID)
        #expect(ZDRModelCatalog.normalizedModelID("kimi-k3.1-pro-abliterated") == "kimi-k3.1-pro-abliterated")

        // CloudBetaStatus GA & boxes
        let dec = JSONDecoder()
        let ga = try dec.decode(CloudBetaStatus.self, from: Data(#"{"member":true,"product":true,"tier":"pro","enabled":true,"beta_only":false,"microvm":true,"boxes":true}"#.utf8))
        #expect(ga.isSandboxesAvailable && ga.boxes && ga.microvm && !ga.betaOnly)
        let encodedGA = try JSONEncoder().encode(ga)
        #expect(try dec.decode(CloudBetaStatus.self, from: encodedGA) == ga)
        let profile = try dec.decode(ZdrAccountProfile.self, from: Data(#"{"email":"a@b.c","role":"owner"}"#.utf8))
        #expect(profile.role == "owner")
    }

    @Test("Admin models decode numeric and string decimals, WS frames, and error descriptions")
    func adminModelsAndFrames() throws {
        let dec = JSONDecoder()
        let pulseJSON = #"""
        {
          "generated_at": "2026-12-16T20:00:00Z",
          "window": "7d",
          "rails": {
            "deposits_open": true, "monero_open": true, "trocador_open": false,
            "monero_height": "3350000", "monero_daemon": "d1", "monero_last_error": "",
            "monero_rate_eur": "182.5", "monero_pending_count": "2"
          },
          "totals": {
            "revenue_24h_eur": "100.50", "cost_24h_eur": 54.0, "margin_24h_pct": "46.2",
            "revenue_30d_eur": 2000, "cost_30d_eur": "1080", "margin_30d_pct": 46,
            "requests_24h": "1234", "error_rate_24h_pct": 0.5,
            "active_accounts": 10, "active_users_24h": 5, "new_accounts_7d": 2,
            "active_subscriptions": 4, "running_microvms": 3, "prepaid_liability_eur": "500.0"
          },
          "top_users": [{"account_id":"a1","account_name":"A","owner_email":"a@x.com","plan_code":"pro","balance_eur":"12.5","spend_eur":9.0,"requests":40,"tokens":"1000"}],
          "recent_sales": [{"id":"s1","kind":"deposit","rail":"monero","status":"confirming","amount_eur":"25.0","asset":"XMR","plan_code":null,"account_name":"A","owner_email":"a@x.com","created_at":"2026-12-16T19:00:00Z"}],
          "provider_balances": [{"provider_id":"lutheos","name":"Lutheos","kind":"inference","enabled":true,"balance_usd":null,"currency":"USD","status":"unsupported"}],
          "monero_treasury": {"balance_xmr":"2.5","unlocked_xmr":2.0,"balance_eur":"450","status":"ok"},
          "warnings": [{"id":"w1","severity":"warning","code":"all_deposits_closed","title":"Closed","detail":"None open","created_at":"2026-12-16T19:00:00Z"}],
          "degraded": ["monero"]
        }
        """#
        let pulse = try dec.decode(AdminPulseResponse.self, from: Data(pulseJSON.utf8))
        #expect(pulse.window == "7d" && pulse.rails.anyOpen && pulse.rails.moneroHeight == 3_350_000)
        #expect(pulse.totals.revenue24hEur == 100.5 && pulse.totals.runningSandboxes == 3)
        #expect(pulse.topUsers.first?.id == "a1" && pulse.providerBalances.first?.status == "unsupported")
        #expect(pulse.moneroTreasury.balanceXMR == 2.5 && pulse.warnings.count == 1 && pulse.degraded == ["monero"])
        let emptyPulse = try dec.decode(AdminPulseResponse.self, from: Data("{}".utf8))
        #expect(emptyPulse.window == "24h" && !emptyPulse.rails.anyOpen)

        // Empty-JSON default branch coverage for all Wave 124 DTOs
        let emptyObj = Data("{}".utf8)
        _ = try dec.decode(AdminAuthUser.self, from: emptyObj)
        _ = try dec.decode(AdminAuthLoginResponse.self, from: emptyObj)
        _ = try dec.decode(AdminAuthMeResponse.self, from: emptyObj)
        let emptyRails = try dec.decode(AdminRailsStatus.self, from: emptyObj)
        #expect(!emptyRails.anyOpen)
        _ = try dec.decode(AdminPulseTotals.self, from: emptyObj)
        _ = try dec.decode(AdminTopUser.self, from: emptyObj)
        _ = try dec.decode(AdminRecentSale.self, from: emptyObj)
        let emptyProv = try dec.decode(AdminProviderBalance.self, from: emptyObj)
        #expect(!emptyProv.id.isEmpty)
        _ = try dec.decode(AdminMoneroTreasury.self, from: emptyObj)
        _ = try dec.decode(AdminWarning.self, from: emptyObj)
        _ = try dec.decode(AdminEventKind.self, from: Data("123".utf8))
        _ = try dec.decode(AdminEvent.self, from: emptyObj)
        _ = try dec.decode(AdminOverview.self, from: emptyObj)
        _ = try dec.decode(AdminEconomicsLive.self, from: emptyObj)
        _ = try dec.decode(AdminEconomicsConstants.self, from: emptyObj)
        _ = try dec.decode(AdminEconomics.self, from: emptyObj)
        _ = try dec.decode(AdminCustomerAccount.self, from: emptyObj)
        _ = AdminCustomerAccount(id: "a", name: "A", planCode: "pro", balanceEur: 1, spend30dEur: 2, requests30d: 3)
        let emptyCust = try dec.decode(AdminCustomerSummary.self, from: emptyObj)
        #expect(!emptyCust.id.isEmpty)
        _ = try dec.decode(AdminCustomerPage.self, from: emptyObj)
        _ = try dec.decode(AdminPricingPolicyResponse.self, from: emptyObj)
        _ = try dec.decode(AdminPricingApplyResponse.self, from: emptyObj)
        #expect(AdminWebSocketFrame.decode(from: #"{"type":"subscribed"}"#) == .subscribed(channel: ""))
        #expect(AdminWebSocketFrame.decode(from: #"{"type":"error"}"#) == .error(code: "error", message: "Stream error."))

        // All event kinds
        for raw in ["deposit_detected", "deposit_credited", "plan_activated", "plan_renewed", "plan_canceled", "payment_refunded", "payment_disputed", "provider_warning", "custom_kind"] {
            let kind = AdminEventKind(rawValue: raw)
            #expect(kind.rawValue == raw)
            #expect(!kind.displayTitle.isEmpty)
            let data = try JSONEncoder().encode(kind)
            #expect(try dec.decode(AdminEventKind.self, from: data) == kind)
        }
        let evEnv = try dec.decode(AdminEventsEnvelope.self, from: Data(#"{"events":[{"id":"42","kind":"deposit_credited","severity":"info","title":"Dep","detail":"OK","amount_eur":"10"}]}"#.utf8))
        #expect(evEnv.events.first?.id == 42 && evEnv.events.first?.amountEur == 10)
        #expect(try dec.decode(AdminEventsEnvelope.self, from: Data("{}".utf8)).events.isEmpty)

        // Overview, economics, customers, pricing
        let ov = try dec.decode(AdminOverview.self, from: Data(#"{"deposits_open":true,"monero_open":false,"trocador_open":true,"premium_pct":16,"target_margin_pct":46,"floor_margin_pct":30}"#.utf8))
        #expect(ov.anyDepositsOpen && ov.trocadorOpen && ov.premiumPct == 16)
        let ec = try dec.decode(AdminEconomics.self, from: Data(#"{"live":{"usage_revenue_30d_eur":"10","active_microvms":2,"fixed_opex_excluded":true},"constants":{"floor_pct":30,"premium_pct":16,"target_margin_pct":46,"fixed_opex_excluded":true},"missing":["x"]}"#.utf8))
        #expect(ec.isDegraded && ec.live?.activeSandboxes == 2 && ec.constants?.fixedOpexExcluded == true)
        let page = try dec.decode(AdminCustomerPage.self, from: Data(#"{"customers":[{"user_id":"u1","email":"e@x.com","name":"E","account":{"plan_code":"pro","balance_eur":"5","spend_30d_eur":"20","requests_30d":"99"}}],"next_cursor":"c1"}"#.utf8))
        #expect(page.nextCursor == "c1" && page.customers.first?.planCode == "pro" && page.customers.first?.spend30dEur == 20)
        _ = try JSONEncoder().encode(page.customers[0])
        let pol = try dec.decode(AdminPricingPolicyResponse.self, from: Data(#"{"premium_pct":"16","target_margin_pct":46}"#.utf8))
        #expect(pol.premiumPct == 16)
        let app = try dec.decode(AdminPricingApplyResponse.self, from: Data(#"{"status":"ok","applied_count":3,"message":"done"}"#.utf8))
        #expect(app.appliedCount == 3)

        // WS frames
        #expect(AdminWebSocketFrame.decode(from: #"{"type":"subscribed","ch":"admin","ts":1}"#) == .subscribed(channel: "admin"))
        if case .adminEvent(let ev) = AdminWebSocketFrame.decode(from: #"{"type":"admin_event","ch":"admin","data":{"id":7,"kind":"plan_activated","title":"Pro"},"ts":2}"#) {
            #expect(ev.id == 7)
        } else { Issue.record("Expected adminEvent") }
        #expect(AdminWebSocketFrame.decode(from: #"{"type":"admin_event","ch":"other","data":{"id":7}}"#) == .ignored)
        #expect(AdminWebSocketFrame.decode(from: #"{"type":"lag","ch":"","ts":3}"#) == .lag)
        #expect(AdminWebSocketFrame.decode(from: #"{"type":"error","data":{"code":"rate_limited","message":"Slow down"}}"#) == .error(code: "rate_limited", message: "Slow down"))
        #expect(AdminWebSocketFrame.decode(from: #"{"type":"pong"}"#) == .ignored)
        #expect(AdminWebSocketFrame.decode(from: "not-json") == .ignored)

        // Query options & socket labels & errors
        for w in AdminPulseWindow.allCases { #expect(!w.displayLabel.isEmpty && !w.id.isEmpty) }
        for s in AdminCustomerSort.allCases {
            #expect(!s.displayLabel.isEmpty && !s.id.isEmpty)
            #expect(s.supportsCursorPagination == (s == .created))
        }
        for st in [AdminSocketState.disconnected, .connecting, .connected, .reconnecting, .revoked] {
            #expect(!st.displayLabel.isEmpty)
        }
        let allErrors: [AdminError] = [
            .unauthorized, .forbidden(code: "forbidden", message: ""), .forbidden(code: "other", message: "No"),
            .mfaRequired, .stepUpRequired, .reauthRequired,
            .rateLimited(retryAfterSeconds: 5), .rateLimited(retryAfterSeconds: nil),
            .invalidRequest(code: "bad", message: ""), .invalidRequest(code: "bad", message: "Bad"),
            .notAdminRole, .mfaNotEnrolled, .keyExchangedSessionRejected,
            .offline(nil), .offline("down"), .invalidResponse,
            .serverError(500, nil), .serverError(502, "bad gw"),
            .socketClosed(code: 1008, reason: nil), .socketClosed(code: 1013, reason: "retry"), .socketClosed(code: 1006, reason: nil)
        ]
        for err in allErrors {
            #expect((err.errorDescription ?? "").isEmpty == false)
        }
        #expect(AdminError.socketClosed(code: 1008, reason: nil).isSessionInvalidated)
        #expect(!AdminError.socketClosed(code: 1013, reason: nil).isSessionInvalidated)
        #expect(!AdminError.forbidden(code: "other", message: "").isSessionInvalidated)
    }

    @Test("AdminSessionStore persists separately, deduplicates, trims, and clears")
    func sessionStoreLifecycle() {
        let kc = InMemoryKeychainStorage()
        let (defaults, suite) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = AdminSessionStore(keychain: kc, userDefaults: defaults)
        #expect(store.loadCredentials() == nil)
        store.saveCredentials(AdminSessionCredentials(sessionCookie: "sess-1", csrfCookie: "csrf-1"))
        #expect(store.loadCredentials() == AdminSessionCredentials(sessionCookie: "sess-1", csrfCookie: "csrf-1"))
        #expect((try? kc.listAccounts(service: ZDRKeychainService.cloudCredentials))?.isEmpty == true)

        store.saveCredentials(AdminSessionCredentials(sessionCookie: "", csrfCookie: ""))
        #expect(store.loadCredentials() == nil)

        store.saveCredentials(AdminSessionCredentials(sessionCookie: "sess-2", csrfCookie: "csrf-2"))
        #expect(!store.hasSeededCursor())
        store.seedCursor(maxID: 10, knownIDs: [9, 10])
        #expect(store.hasSeededCursor() && store.maxSeenEventID() == 10 && store.hasSeenEventID(9))
        #expect(!store.recordSeenEventID(10))
        #expect(store.recordSeenEventID(11))
        #expect(store.maxSeenEventID() == 11)
        for i in Int64(12)...Int64(290) { store.recordSeenEventID(i) }
        #expect(store.maxSeenEventID() == 290)
        store.advanceMaxSeenEventID(300)
        #expect(store.maxSeenEventID() == 300)
        store.clearAll()
        #expect(store.loadCredentials() == nil && !store.hasSeededCursor() && store.maxSeenEventID() == 0)
    }

    @Test("AdminHTTPTransport enforces CSRF, interactive cookies, no Authorization header, and WS subscribe")
    func httpTransportAndWS() async throws {
        let kc = InMemoryKeychainStorage()
        let (defaults, suite) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite); Wave124URLProtocol.handler = nil }

        let sessionStore = AdminSessionStore(keychain: kc, userDefaults: defaults)
        let link = FakeAdminWSLink(incoming: [])
        let connector = FakeAdminWSConnector(links: [link])
        let transport = try AdminHTTPTransport(
            appOrigin: URL(string: "https://zdr.sh")!,
            sessionStore: sessionStore,
            session: makeMockSession(),
            wsConnector: connector
        )

        // Without session cookie, openEventStream throws unauthorized
        await #expect(throws: AdminError.unauthorized) {
            _ = try await transport.openEventStream()
        }

        let loginAttempts = OSAllocatedUnfairLock(initialState: 0)
        let seenRequests = OSAllocatedUnfairLock<[(String, String, String?, String?, String?)]>(initialState: [])

        Wave124URLProtocol.handler = { req in
            let url = req.url!
            let path = url.path
            let method = req.httpMethod ?? "GET"
            let auth = req.value(forHTTPHeaderField: "Authorization")
            let cookie = req.value(forHTTPHeaderField: "Cookie")
            let csrf = req.value(forHTTPHeaderField: "X-CSRF-Token")
            seenRequests.withLock { $0.append((method, url.absoluteString, auth, cookie, csrf)) }
            #expect(auth == nil)

            switch (method, path) {
            case ("POST", "/api/auth/login"):
                let n = loginAttempts.withLock { $0 += 1; return $0 }
                if n == 1 {
                    return (makeHTTP(url, 403, ["Set-Cookie": "__Host-rd_csrf=c1; Path=/; Secure"]), Data(#"{"error":{"code":"csrf","message":"missing"}}"#.utf8))
                }
                #expect(csrf == "c1")
                return (makeHTTP(url, 200, ["Set-Cookie": "__Host-rd_session=s1; Path=/; HttpOnly; Secure"]), Data(#"{"mfa_required":true}"#.utf8))
            case ("POST", "/api/auth/login/mfa"):
                return (makeHTTP(url, 200), Data("{}".utf8))
            case ("POST", "/api/auth/stepup"):
                return (makeHTTP(url, 204), Data())
            case ("GET", "/api/auth/me"):
                return (makeHTTP(url, 200), Data(#"{"user":{"id":"1","email":"o@zdr.sh","role":"owner"},"mfa":{"totp":true}}"#.utf8))
            case ("GET", "/api/admin/pulse"):
                return (makeHTTP(url, 200), Data(#"{"window":"24h"}"#.utf8))
            case ("GET", "/api/admin/events"):
                return (makeHTTP(url, 200), Data(#"{"events":[{"id":5,"kind":"deposit_credited","title":"Dep"}]}"#.utf8))
            case ("GET", "/api/admin/overview"):
                return (makeHTTP(url, 200), Data(#"{"monero_open":true,"trocador_open":true,"any_deposits_open":true}"#.utf8))
            case ("GET", "/api/admin/economics"):
                return (makeHTTP(url, 200), Data(#"{"constants":{"fixed_opex_excluded":true}}"#.utf8))
            case ("GET", "/api/admin/customers"):
                return (makeHTTP(url, 200), Data(#"{"customers":[],"next_cursor":"abc"}"#.utf8))
            case ("PUT", "/api/admin/pricing/policy"):
                return (makeHTTP(url, 200), Data(#"{"premium_pct":16}"#.utf8))
            case ("POST", "/api/admin/pricing/apply"):
                return (makeHTTP(url, 200), Data())
            case ("POST", "/api/auth/logout"):
                return (makeHTTP(url, 204, ["Set-Cookie": "__Host-rd_session=; Max-Age=0"]), Data())
            default:
                return (makeHTTP(url, 404), Data())
            }
        }

        let loginRes = try await transport.login(email: "o@zdr.sh", password: "pw")
        #expect(loginRes.mfaRequired)
        #expect(sessionStore.loadCredentials()?.sessionCookie == "s1")
        _ = try await transport.submitMFA(code: "123456", recoveryCode: nil)
        _ = try await transport.submitMFA(code: nil, recoveryCode: "REC-1")
        try await transport.stepUp(password: "pw", code: nil, recoveryCode: nil)
        try await transport.stepUp(password: nil, code: "123456", recoveryCode: nil)
        try await transport.stepUp(password: nil, code: nil, recoveryCode: "REC-1")
        let me = try await transport.fetchMe()
        #expect(me.user?.role == "owner")
        _ = try await transport.fetchPulse(window: .hours24)
        let evs = try await transport.fetchEvents(sinceID: -5, limit: 500)
        #expect(evs.count == 1)
        _ = try await transport.fetchOverview()
        _ = try await transport.fetchEconomics()
        _ = try await transport.fetchCustomers(sort: .created, cursor: "cur1")
        _ = try await transport.fetchCustomers(sort: .spend30d, cursor: "should-be-omitted")
        _ = try await transport.updatePricingPolicy(premiumPct: 16)
        let applied = try await transport.applyPricing()
        #expect(applied.status == "ok")

        let eventsURL = seenRequests.withLock { $0.first(where: { $0.1.contains("/api/admin/events") })?.1 ?? "" }
        #expect(eventsURL.contains("since_id=0") && eventsURL.contains("limit=100"))
        let spendURL = seenRequests.withLock { $0.first(where: { $0.1.contains("sort=spend_30d") })?.1 ?? "" }
        #expect(!spendURL.contains("cursor="))
        let createdURL = seenRequests.withLock { $0.first(where: { $0.1.contains("sort=created") })?.1 ?? "" }
        #expect(createdURL.contains("cursor=cur1"))

        let opened = try await transport.openEventStream()
        #expect(connector.calls.first?.0.absoluteString == "wss://zdr.sh/api/ws")
        #expect(connector.calls.first?.2 == true)
        #expect(link.sentMessages == [#"{"op":"sub","ch":"admin"}"#])
        await opened.close()

        // Error mappings
        for (status, body, headers, expected) in [
            (401, "{}", [:], AdminError.unauthorized),
            (403, #"{"error":{"code":"forbidden","message":"nope"}}"#, [:], AdminError.forbidden(code: "forbidden", message: "nope")),
            (403, #"{"error":{"code":"stepup_required"}}"#, [:], AdminError.stepUpRequired),
            (403, #"{"error":{"code":"reauth_required"}}"#, [:], AdminError.reauthRequired),
            (403, #"{"error":{"code":"mfa_required"}}"#, [:], AdminError.mfaRequired),
            (400, #"{"error":{"code":"invalid_window","message":"bad"}}"#, [:], AdminError.invalidRequest(code: "invalid_window", message: "bad")),
            (429, "{}", ["Retry-After": "12"], AdminError.rateLimited(retryAfterSeconds: 12)),
            (500, #"{"error":"boom"}"#, [:], AdminError.serverError(500, "boom"))
        ] as [(Int, String, [String: String], AdminError)] {
            Wave124URLProtocol.handler = { req in (makeHTTP(req.url!, status, headers), Data(body.utf8)) }
            await #expect(throws: expected) { _ = try await transport.fetchOverview() }
        }
        Wave124URLProtocol.handler = { req in (makeHTTP(req.url!, 200), Data("bad".utf8)) }
        await #expect(throws: AdminError.invalidResponse) { _ = try await transport.fetchOverview() }
        Wave124URLProtocol.handler = { _ in throw URLError(.notConnectedToInternet) }
        do {
            _ = try await transport.fetchOverview()
            Issue.record("Expected offline error")
        } catch let err as AdminError {
            if case .offline = err {} else { Issue.record("Unexpected \(err)") }
        }

        // Loopback ws URL helper
        let wsLocal = try AdminHTTPTransport.makeWebSocketURL(from: URL(string: "http://127.0.0.1:8080/sub")!, allowLoopback: true)
        #expect(wsLocal.absoluteString == "ws://127.0.0.1:8080/sub/api/ws")

        // Restore handler to verify Set-Cookie clearing on logout + empty-200 paths + default init
        Wave124URLProtocol.handler = { req in
            let url = req.url!
            if url.path == "/api/auth/logout" {
                return (makeHTTP(url, 204, ["Set-Cookie": "__Host-rd_session=; Max-Age=0"]), Data())
            }
            return (makeHTTP(url, 200), Data())
        }
        _ = try await transport.login(email: "o@zdr.sh", password: "pw")
        _ = try await transport.updatePricingPolicy(premiumPct: 16)
        await transport.logout()
        #expect(sessionStore.loadCredentials() == nil)

        // Default session init & invalid JSON paths across all decoders
        sessionStore.saveCredentials(AdminSessionCredentials(sessionCookie: "s9", csrfCookie: "c9"))
        let defaultTransport = try AdminHTTPTransport(appOrigin: URL(string: "https://zdr.sh")!, sessionStore: sessionStore)
        await defaultTransport.resetLocalCookies()

        Wave124URLProtocol.handler = { req in (makeHTTP(req.url!, 200), Data("bad".utf8)) }
        await #expect(throws: AdminError.invalidResponse) { _ = try await transport.fetchMe() }
        await #expect(throws: AdminError.invalidResponse) { _ = try await transport.fetchPulse(window: .hours24) }
        await #expect(throws: AdminError.invalidResponse) { _ = try await transport.fetchEvents(sinceID: 0, limit: 10) }
        await #expect(throws: AdminError.invalidResponse) { _ = try await transport.fetchEconomics() }
        await #expect(throws: AdminError.invalidResponse) { _ = try await transport.fetchCustomers(sort: .created, cursor: nil) }

        await #expect(throws: Error.self) {
            _ = try AdminHTTPTransport.makeWebSocketURL(from: URL(string: "http://zdr.sh")!, allowLoopback: false)
        }
        await #expect(throws: Error.self) {
            _ = try AdminHTTPTransport.makeWebSocketURL(from: URL(string: "ftp://zdr.sh")!, allowLoopback: true)
        }
        let wsRoot = try AdminHTTPTransport.makeWebSocketURL(from: URL(string: "https://zdr.sh")!, allowLoopback: false)
        #expect(wsRoot.absoluteString == "wss://zdr.sh/api/ws")

        // WebSocket delegate + connector error/close paths
        let wsDelegate = URLSessionAdminWebSocketDelegate()
        let dummyURL = URL(string: "wss://zdr.sh/api/ws")!
        let dummySess = URLSession(configuration: .ephemeral)
        let dummyTask = dummySess.webSocketTask(with: dummyURL)
        wsDelegate.urlSession(dummySess, webSocketTask: dummyTask, didCloseWith: .policyViolation, reason: Data("revoked".utf8))
        #expect(wsDelegate.lastClose.code == 1008 && wsDelegate.lastClose.reason == "revoked")
        let redirect = await wsDelegate.urlSession(dummySess, task: dummyTask, willPerformHTTPRedirection: makeHTTP(dummyURL, 302), newRequest: URLRequest(url: dummyURL))
        #expect(redirect == nil)
        let realConnector = URLSessionAdminWebSocketConnector()
        let realLink = try await realConnector.connect(url: URL(string: "ws://127.0.0.1:1/api/ws")!, cookieHeader: "__Host-rd_session=x", requiresTLS13: false)
        do { try await realLink.sendText("hi") } catch {}
        await realLink.close()
        do { _ = try await realLink.receiveText() } catch {}
        dummySess.invalidateAndCancel()
    }

    @Test("AdminStore auth, RBAC rejection, WS lag/1013/1008, pricing step-up, and background poll dedup")
    @MainActor
    func adminStoreLifecycle() async throws {
        let kc = InMemoryKeychainStorage()
        let (defaults, suite) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let sessionStore = AdminSessionStore(keychain: kc, userDefaults: defaults)
        let transport = FakeAdminTransport()
        let store = AdminStore(transport: transport, sessionStore: sessionStore, reconnectDelays: [.milliseconds(10)])

        var notified: [Int64] = []
        var authChanges: [Bool] = []
        store.onEventNotification = { notified.append($0.id) }
        store.onAuthorizationChanged = { authChanges.append($0) }

        // Empty input validation
        await store.signIn(email: "", password: "")
        #expect(store.errorMessage != nil && !store.isAuthorizedAdmin)
        await store.submitMFA(code: "", recoveryCode: "")
        #expect(store.errorMessage != nil)

        // Reject support role and logout
        sessionStore.saveCredentials(AdminSessionCredentials(sessionCookie: "s", csrfCookie: "c"))
        await transport.setMe(AdminAuthMeResponse(
            user: AdminAuthUser(id: "u2", email: "sup@zdr.sh", role: "support"),
            mfa: AdminAuthMFAStatus(totp: true)
        ))
        await store.signIn(email: "sup@zdr.sh", password: "pw")
        #expect(!store.isAuthorizedAdmin)
        #expect(await transport.logoutCount == 1)
        #expect(sessionStore.loadCredentials() == nil)

        // Reject key-exchanged session
        await transport.setMe(AdminAuthMeResponse(
            user: AdminAuthUser(id: "u1", email: "o@zdr.sh", role: "owner"),
            mfa: AdminAuthMFAStatus(totp: true),
            keyExchanged: true
        ))
        await store.signIn(email: "o@zdr.sh", password: "pw")
        #expect(!store.isAuthorizedAdmin)

        // MFA flow -> owner authorized -> seeds cursor without notifying!
        let wsLink1 = FakeAdminWSLink(incoming: [
            .success(#"{"type":"subscribed","ch":"admin"}"#),
            .success(#"{"type":"admin_event","ch":"admin","data":{"id":20,"kind":"deposit_credited","title":"Dep 20"}}"#),
            .success(#"{"type":"admin_event","ch":"admin","data":{"id":20,"kind":"deposit_credited","title":"Dep 20"}}"#),
            .success(#"{"type":"lag","ch":""}"#),
            .success(#"{"type":"error","data":{"code":"rate_limited","message":"Slow"}}"#),
            .failure(AdminError.socketClosed(code: 1013, reason: "retry"))
        ])
        let wsLink2 = FakeAdminWSLink(incoming: [
            .success(#"{"type":"subscribed","ch":"admin"}"#),
            .failure(AdminError.socketClosed(code: 1008, reason: "revoked"))
        ])
        await transport.setStreamLinks([wsLink1, wsLink2])
        await transport.setLogin(AdminAuthLoginResponse(mfaRequired: true))
        // First-factor login only reports mfa_required. The passkey capability
        // arrives from GET /me, which the store must fetch before showing the
        // MFA screen.
        await transport.setMe(AdminAuthMeResponse(
            user: AdminAuthUser(id: "u1", email: "o@zdr.sh", role: "owner"),
            mfa: AdminAuthMFAStatus(totp: false, passkeys: 2),
            mfaRequired: true
        ))
        await transport.setEventsQueue([
            [AdminEvent(id: 10, kind: .planActivated, title: "Historical")], // seed (no notify)
            [AdminEvent(id: 10, kind: .planActivated, title: "Historical")], // refreshAll (no notify)
            [AdminEvent(id: 21, kind: .planRenewed, title: "Missed 21")],    // lag catch-up
            []                                                                // reconnect catch-up
        ])
        await transport.setCustomerPages([
            AdminCustomerPage(customers: [AdminCustomerSummary(userID: "c1", email: "c1@x.com", name: "C1")], nextCursor: "n2"),
            AdminCustomerPage(customers: [AdminCustomerSummary(userID: "c2", email: "c2@x.com", name: "C2")], nextCursor: nil)
        ])

        await store.signIn(email: "o@zdr.sh", password: "pw")
        if case .mfaRequired(_, let totpAvailable, let passkeyCount) = store.authState {
            #expect(totpAvailable == false)
            #expect(passkeyCount == 2)
        } else {
            Issue.record("Expected mfaRequired")
        }
        await transport.setMe(AdminAuthMeResponse(
            user: AdminAuthUser(id: "u1", email: "o@zdr.sh", role: "owner"),
            mfa: AdminAuthMFAStatus(totp: true)
        ))
        sessionStore.saveCredentials(AdminSessionCredentials(sessionCookie: "s-ok", csrfCookie: "c-ok"))
        await store.submitMFA(code: "123456", recoveryCode: nil)

        // Wait for WS 1008 revocation to finish (bounded)
        for _ in 0..<200 where store.socketState != .revoked {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(!store.isAuthorizedAdmin)
        #expect(store.socketState == .revoked)
        // Historical 10 was not notified and duplicate 20 was deduped. Catch-up
        // can surface the newer 21 before the live duplicate 20, so order is
        // not significant for this cross-path delivery assertion.
        #expect(notified.sorted() == [20, 21])
        #expect(authChanges == [true, false])
        #expect(sessionStore.loadCredentials() == nil && sessionStore.maxSeenEventID() == 0)

        // Re-sign-in without WS termination to test window, sort, pagination, pricing step-up, sign-out
        await transport.setLogin(AdminAuthLoginResponse(mfaRequired: false))
        await transport.setStreamLinks([FakeAdminWSLink(incoming: [.success(#"{"type":"subscribed","ch":"admin"}"#)])])
        await transport.setEventsQueue([[]])
        await transport.setCustomerPages([
            AdminCustomerPage(customers: [AdminCustomerSummary(userID: "c1", email: "c1@x.com", name: "C1")], nextCursor: "n2"),
            AdminCustomerPage(customers: [AdminCustomerSummary(userID: "c2", email: "c2@x.com", name: "C2")], nextCursor: nil),
            AdminCustomerPage(customers: [AdminCustomerSummary(userID: "c3", email: "c3@x.com", name: "C3")], nextCursor: "ignored")
        ])
        sessionStore.saveCredentials(AdminSessionCredentials(sessionCookie: "s2", csrfCookie: "c2"))
        await store.signIn(email: "o@zdr.sh", password: "pw")
        #expect(store.isAuthorizedAdmin && store.isOwner)
        await store.selectWindow(.days30)
        #expect(store.selectedWindow == .days30)
        await store.refreshCustomers(reset: false)
        #expect(store.customers.count == 2)
        await store.selectCustomerSort(.spend30d)
        #expect(store.customersNextCursor == nil)

        // Pricing policy step-up flow
        await transport.setPolicy(error: AdminError.stepUpRequired)
        await store.updatePricingPolicy(premiumPct: 18)
        #expect(store.pendingStepUpAction == .updatePricingPolicy)
        await transport.setPolicy(error: nil)
        await store.completeStepUp(password: nil, code: "123456", recoveryCode: nil)
        #expect(store.pendingStepUpAction == nil && (store.pricingStatusMessage ?? "").contains("18.0"))

        await transport.setApply(error: AdminError.reauthRequired)
        await store.applyPricing()
        #expect(store.pendingStepUpAction == .applyPricing)
        await transport.setApply(error: nil)
        await store.completeStepUp(password: "pw", code: nil, recoveryCode: nil)
        #expect((store.pricingStatusMessage ?? "").contains("8"))

        // Background poll dedup & newest-first maxSeenID advance
        let deliverer = RecordingZDRNotificationDeliverer(initialStatus: .authorized)
        let prefs = ZDRNotificationPreferences(isEnabled: true, notifyOnAdminEvents: true, showBriefPreviews: true)
        sessionStore.seedCursor(maxID: 100, knownIDs: [100, 102]) // 102 already delivered via WS
        await transport.setEventsQueue([[
            AdminEvent(id: 103, kind: .paymentDisputed, severity: "critical", title: "Dispute", detail: "Card", amountEur: 50, rail: "card"),
            AdminEvent(id: 102, kind: .depositCredited, severity: "info", title: "Dup", detail: "Dup"),
            AdminEvent(id: 101, kind: .depositDetected, severity: "info", title: "New", detail: "XMR")
        ]])
        let ok = await store.pollEventsInBackground(deliverer: deliverer, preferences: prefs)
        #expect(ok && sessionStore.maxSeenEventID() == 103)
        let delivered = await deliverer.deliveredEvents
        #expect(delivered.count == 2)
        #expect(delivered.map(\.dedupIdentifier) == ["sh.zdr.admin.event.101", "sh.zdr.admin.event.103"])

        // Background poll demotion clears session & never notifies
        await transport.setMe(AdminAuthMeResponse(user: AdminAuthUser(id: "u1", email: "o@zdr.sh", role: "viewer"), mfa: AdminAuthMFAStatus(totp: true)))
        let demoted = await store.pollEventsInBackground(deliverer: deliverer, preferences: prefs)
        #expect(!demoted && !store.isAuthorizedAdmin && sessionStore.loadCredentials() == nil)
        #expect(await store.pollEventsInBackground(deliverer: deliverer, preferences: prefs) == false)

        // Scene lifecycle & signOut & resetForBurn
        store.setSceneActive(false)
        store.setSceneActive(true)
        await store.signOut()
        store.resetForBurn()

        // Preview stub & branch coverage
        let preview = AdminStore.preview()
        #expect(preview.isAuthorizedAdmin)
        let stub = PreviewAdminTransport()
        #expect(stub.appOrigin == ZDRCloudTransport.defaultAppOrigin)
        _ = try await stub.login(email: "", password: "")
        _ = try await stub.submitMFA(code: nil, recoveryCode: nil)
        try await stub.stepUp(password: nil, code: nil, recoveryCode: nil)
        _ = try await stub.fetchMe()
        await stub.logout()
        _ = try await stub.fetchPulse(window: .hours24)
        _ = try await stub.fetchEvents(sinceID: 0, limit: 1)
        _ = try await stub.fetchOverview()
        _ = try await stub.fetchEconomics()
        _ = try await stub.fetchCustomers(sort: .created, cursor: nil)
        _ = try await stub.updatePricingPolicy(premiumPct: 10)
        _ = try await stub.applyPricing()
        await #expect(throws: AdminError.self) { _ = try await stub.openEventStream() }
        await stub.resetLocalCookies()

        // Restore & error branches
        let store2 = AdminStore(transport: transport, sessionStore: sessionStore, reconnectDelays: [.milliseconds(5)])
        await store2.restoreSessionIfAvailable()
        sessionStore.saveCredentials(AdminSessionCredentials(sessionCookie: "s", csrfCookie: "c"))
        await transport.setMe(AdminAuthMeResponse(user: AdminAuthUser(id: "1", email: "o@zdr.sh", role: "owner"), mfa: AdminAuthMFAStatus(totp: true), mfaRequired: true))
        await store2.restoreSessionIfAvailable()
        #expect(!store2.isAuthorizedAdmin)
        sessionStore.saveCredentials(AdminSessionCredentials(sessionCookie: "s", csrfCookie: "c"))
        await transport.setMe(AdminAuthMeResponse(), error: AdminError.offline("net"))
        await store2.restoreSessionIfAvailable()
        #expect(!store2.isAuthorizedAdmin)
        await transport.setMe(AdminAuthMeResponse(), error: AdminError.unauthorized)
        await store2.restoreSessionIfAvailable()
        #expect(sessionStore.loadCredentials() == nil)

        await transport.setLogin(AdminAuthLoginResponse(), error: AdminError.mfaRequired)
        await store2.signIn(email: "o@zdr.sh", password: "pw")
        await transport.setMFAError(AdminError.unauthorized)
        await store2.submitMFA(code: nil, recoveryCode: "REC")
        await transport.setMFAError(nil)
        await transport.setLogin(AdminAuthLoginResponse(), error: AdminError.offline("down"))
        await store2.signIn(email: "o@zdr.sh", password: "pw")
        await transport.setLogin(AdminAuthLoginResponse(), error: NSError(domain: "t", code: 1))
        await store2.signIn(email: "o@zdr.sh", password: "pw")
        await transport.setLogin(AdminAuthLoginResponse(), error: nil)

        // Authorize with failing data endpoints & WS forbidden error frame
        await transport.setMe(AdminAuthMeResponse(user: AdminAuthUser(id: "1", email: "o@zdr.sh", role: "owner"), mfa: AdminAuthMFAStatus(totp: true)))
        await transport.setPulse(AdminPulseResponse(), error: AdminError.serverError(500, "p"))
        await transport.setDataErrors(overview: AdminError.offline("o"), economics: AdminError.offline("e"), events: AdminError.offline("ev"), customers: AdminError.offline("c"))
        await transport.setStreamLinks([FakeAdminWSLink(incoming: [.success(#"{"type":"error","data":{"code":"forbidden","message":"gone"}}"#)])])
        sessionStore.saveCredentials(AdminSessionCredentials(sessionCookie: "s", csrfCookie: "c"))
        await store2.signIn(email: "o@zdr.sh", password: "pw")
        for _ in 0..<200 where store2.socketState != .revoked {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(store2.socketState == .revoked)

        // Pricing generic errors + message + unseeded background poll + error background poll
        await transport.setPulse(AdminPulseResponse(), error: nil)
        await transport.setDataErrors()
        await transport.setStreamLinks([FakeAdminWSLink(incoming: [])])
        sessionStore.saveCredentials(AdminSessionCredentials(sessionCookie: "s", csrfCookie: "c"))
        await store2.signIn(email: "o@zdr.sh", password: "pw")
        await store2.refreshCustomers(reset: false) // nil cursor early return
        await transport.setPolicy(error: AdminError.forbidden(code: "only_owner", message: "owner only"))
        await store2.updatePricingPolicy(premiumPct: 12)
        await transport.setPolicy(error: NSError(domain: "t", code: 2))
        await store2.updatePricingPolicy(premiumPct: 12)
        await transport.setApply(error: nil, response: AdminPricingApplyResponse(status: "ok", appliedCount: nil, message: "Custom msg"))
        await store2.applyPricing()
        await transport.setApply(error: nil, response: AdminPricingApplyResponse(status: "ok", appliedCount: nil, message: nil))
        await store2.applyPricing()
        await transport.setApply(error: NSError(domain: "t", code: 3))
        await store2.applyPricing()
        await transport.setPolicy(error: AdminError.stepUpRequired)
        await store2.updatePricingPolicy(premiumPct: 14)
        await transport.setStepUpError(AdminError.forbidden(code: "bad", message: "bad"))
        await store2.completeStepUp(password: nil, code: nil, recoveryCode: "R")
        #expect(AdminPendingStepUpAction.updatePricingPolicy.id == "updatePricingPolicy")
        #expect(AdminPendingStepUpAction.applyPricing.id == "applyPricing")
        await transport.setPulse(AdminPulseResponse(), error: AdminError.unauthorized)
        await store2.selectWindow(.days7)
        #expect(!store2.isAuthorizedAdmin)

        // Unseeded & failing background poll
        sessionStore.clearAll()
        sessionStore.saveCredentials(AdminSessionCredentials(sessionCookie: "s", csrfCookie: "c"))
        await transport.setEventsQueue([[AdminEvent(id: 77, kind: .planActivated, title: "Seed")]])
        let d2 = RecordingZDRNotificationDeliverer(initialStatus: .authorized)
        #expect(await store2.pollEventsInBackground(deliverer: d2, preferences: prefs) == true)
        #expect(sessionStore.maxSeenEventID() == 77)
        #expect(await d2.deliveredEvents.isEmpty)
        await transport.setEventsQueue([[]])
        #expect(await store2.pollEventsInBackground(deliverer: d2, preferences: prefs) == true)
        await transport.setMe(AdminAuthMeResponse(), error: AdminError.unauthorized)
        #expect(await store2.pollEventsInBackground(deliverer: d2, preferences: prefs) == false)
        sessionStore.saveCredentials(AdminSessionCredentials(sessionCookie: "s", csrfCookie: "c"))
        await transport.setMe(AdminAuthMeResponse(), error: NSError(domain: "t", code: 4))
        #expect(await store2.pollEventsInBackground(deliverer: d2, preferences: prefs) == false)
        store2.resetForBurn()
    }

    @Test("Notification service renders adminEvent and HarnessCoordinator clears admin on sign-out/burn")
    @MainActor
    func notificationAndCoordinatorIntegration() async {
        #expect(ZDRNotificationRoute.from(userInfo: [ZDRNotificationCategory.routeKey: "admin"]) == .admin)
        let ev = ZDRAppNotificationEvent.adminEvent(
            id: 99,
            kind: "payment_disputed",
            severity: "critical",
            title: "Dispute",
            detail: "Check zdr_secret_token_123456789012345",
            amountEur: 50,
            rail: "card"
        )
        #expect(ev.route == .admin && ev.categoryIdentifier == ZDRNotificationCategory.admin)
        #expect(!ev.isPermitted(by: ZDRNotificationPreferences(isEnabled: false)))
        #expect(!ev.isPermitted(by: ZDRNotificationPreferences(isEnabled: true, notifyOnAdminEvents: false)))
        let hidden = ev.render(preferences: ZDRNotificationPreferences(isEnabled: true, notifyOnAdminEvents: true, showBriefPreviews: false))
        #expect(!hidden.body.contains("zdr_secret") && hidden.isTimeSensitive)
        let shown = ev.render(preferences: ZDRNotificationPreferences(isEnabled: true, notifyOnAdminEvents: true, showBriefPreviews: true))
        #expect(!shown.body.contains("zdr_secret_token_123456789012345") && shown.body.contains("EUR 50.00"))

        let kc = InMemoryKeychainStorage()
        let (defaults, suite) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("deepseek-v4-flash", forKey: "zdr.pref.selectedModelID")

        let coord = HarnessCoordinator(keychain: kc, userDefaults: defaults, allowLoopbackForTesting: true)
        #expect(coord.selectedModelID == ZDRModelCatalog.defaultModelID)
        #expect(ActiveCoordinatorSheet.admin.id == "admin")
        #expect(ZDRQAScene.fromArguments(["app", "--qa-scene", "admin"]) == .admin)
        #expect(coord.canShowOperatorSignIn == true)

        let adminSession = AdminSessionStore(keychain: kc, userDefaults: defaults)
        adminSession.saveCredentials(AdminSessionCredentials(sessionCookie: "s", csrfCookie: "c"))
        adminSession.seedCursor(maxID: 55, knownIDs: [55])
        await coord.signOutCloud()
        #expect(adminSession.loadCredentials() == nil && adminSession.maxSeenEventID() == 0)

        coord.applyQAScene(.admin)
        #expect(coord.isAdminAuthorized && coord.activeSheet == .admin)
        await coord.burnAllSessions()
        #expect(!coord.isAdminAuthorized)
        await coord.restoreAdminSessionIfStored()
        #expect(await coord.pollAdminEventsInBackground() == false)
    }

    @Test("Background poll drains more than ten pending admin events across wakes without skipping")
    @MainActor
    func backgroundPollDrainsBacklogAcrossWakes() async {
        let kc = InMemoryKeychainStorage()
        let (defaults, suite) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let transport = FakeAdminTransport()
        let events = (101...112).reversed().map {
            AdminEvent(id: Int64($0), kind: .depositCredited, title: "Event \($0)")
        }
        await transport.setEventsQueue([events])
        let sessionStore = AdminSessionStore(keychain: kc, userDefaults: defaults)
        sessionStore.saveCredentials(AdminSessionCredentials(sessionCookie: "s", csrfCookie: "c"))
        sessionStore.seedCursor(maxID: 100, knownIDs: [100])
        let store = AdminStore(transport: transport, sessionStore: sessionStore, reconnectDelays: [.seconds(60)])
        let deliverer = RecordingZDRNotificationDeliverer(initialStatus: .authorized)
        let prefs = ZDRNotificationPreferences(isEnabled: true, notifyOnAdminEvents: true)

        #expect(await store.pollEventsInBackground(deliverer: deliverer, preferences: prefs))
        #expect(await deliverer.deliveredEvents.count == 10)
        #expect(sessionStore.maxSeenEventID() == 110)
        #expect(!sessionStore.hasSeenEventID(111))
        #expect(!sessionStore.hasSeenEventID(112))

        #expect(await store.pollEventsInBackground(deliverer: deliverer, preferences: prefs))
        #expect(await deliverer.deliveredEvents.count == 12)
        #expect(sessionStore.maxSeenEventID() == 112)
        let requests = await transport.eventsRequests
        #expect(requests.count == 2)
        #expect(requests[0].0 == 100)
        #expect(requests[1].0 == 110)
        store.resetForBurn()
    }

    @Test("Foreground resume catches up missed admin events and refreshes pulse")
    @MainActor
    func foregroundResumeCatchesUpMissedEventsAndPulse() async {
        let kc = InMemoryKeychainStorage()
        let (defaults, suite) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let transport = FakeAdminTransport()
        await transport.setEventsQueue([[AdminEvent(id: 10, kind: .depositCredited, title: "Seed")]])
        let sessionStore = AdminSessionStore(keychain: kc, userDefaults: defaults)
        let store = AdminStore(transport: transport, sessionStore: sessionStore, reconnectDelays: [.seconds(60)])
        await store.signIn(email: "o@zdr.sh", password: "pw")
        #expect(store.isAuthorizedAdmin)
        #expect(store.events.map(\.id) == [10])

        await transport.setEventsQueue([[
            AdminEvent(id: 12, kind: .paymentDisputed, title: "Newest"),
            AdminEvent(id: 11, kind: .depositCredited, title: "Missed"),
            AdminEvent(id: 10, kind: .depositCredited, title: "Seed")
        ]])
        await transport.setPulse(AdminPulseResponse(window: "7d-refreshed"))

        store.setSceneActive(false)
        store.setSceneActive(true)
        for _ in 0..<300 where !(store.events.contains(where: { $0.id == 12 })
            && store.pulse?.window == "7d-refreshed") {
            try? await Task.sleep(for: .milliseconds(5))
        }
        #expect(Array(store.events.map(\.id).prefix(3)) == [12, 11, 10])
        #expect(store.pulse?.window == "7d-refreshed")
        let requests = await transport.eventsRequests
        #expect(requests.contains(where: { $0.0 == 10 && $0.1 == 100 }))
        store.resetForBurn()
    }

    @Test("Customer directory search, detail loading, and operator management actions")
    @MainActor
    func customerDirectorySearchDetailAndActions() async {
        let kc = InMemoryKeychainStorage()
        let (defaults, suite) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let transport = FakeAdminTransport()
        let summary = AdminCustomerSummary(
            userID: "usr-1",
            email: "alice@example.com",
            name: "Alice",
            planCode: "pro",
            balanceEur: 42,
            spend30dEur: 17.5,
            requests30d: 120
        )
        await transport.setCustomerPages([AdminCustomerPage(customers: [summary], nextCursor: "next")])
        await transport.setCustomerDetail(AdminCustomerDetail(
            person: AdminCustomerPerson(
                id: "usr-1",
                email: "alice@example.com",
                name: "Alice",
                staffRole: "user",
                status: "active",
                emailVerified: true
            ),
            account: AdminCustomerAccountDetail(
                name: "Alice",
                kind: "personal",
                accountStatus: "active",
                wallet: AdminCustomerWallet(balanceEur: 42, holdsEur: 1),
                limits: AdminCustomerLimits(concurrency: 4, rpm: 60, dailyCapNano: nil, monthlyCapNano: nil)
            ),
            mfa: AdminCustomerMFA(totp: true, passkeys: 1),
            keys: AdminCustomerKeysSummary(total: 3, active: 2, revoked: 1),
            usage30d: AdminCustomerUsage(requests: 120, spendEur: 17.5, inTokens: 1000, outTokens: 500)
        ))
        let store = AdminStore(transport: transport, sessionStore: AdminSessionStore(keychain: kc, userDefaults: defaults), reconnectDelays: [.seconds(60)])
        await store.signIn(email: "o@zdr.sh", password: "pw")

        await store.searchCustomers("  alice  ")
        #expect(store.customerSearchQuery == "alice")
        #expect(store.customers.map(\.userID) == ["usr-1"])
        #expect(await transport.customerSearchRequests.last?.2 == "alice")

        await store.loadCustomerDetail(userID: "usr-1")
        #expect(store.selectedCustomerDetail?.person.email == "alice@example.com")
        #expect(store.selectedCustomerDetail?.account?.wallet.balanceEur == 42)
        #expect(store.selectedCustomerDetail?.keys.active == 2)
        #expect(store.selectedCustomerDetail?.usage30d.requests == 120)

        #expect(await store.performCustomerAction(userID: "usr-1", action: .suspend(reason: "abuse")))
        #expect(store.customerActionMessage == "Customer suspended.")
        #expect(await store.performCustomerAction(userID: "usr-1", action: .unsuspend))
        #expect(await store.performCustomerAction(userID: "usr-1", action: .logoutAll))
        #expect(await store.performCustomerAction(userID: "usr-1", action: .resendVerification))
        #expect(await store.performCustomerAction(userID: "usr-1", action: .verify(reason: "checked")))
        #expect(await store.performCustomerAction(userID: "usr-1", action: .resetFactors(reason: "lost", acknowledgeNoNotice: true)))
        #expect(await store.performCustomerAction(userID: "usr-1", action: .setRole(role: "support")))
        #expect(await store.performCustomerAction(
            userID: "usr-1",
            action: .setLimits(concurrency: 4, rpm: 60, dailyCapNano: nil, monthlyCapNano: nil)
        ))
        let recorded = await transport.customerActionRequests
        #expect(recorded.count == 8)
        #expect(recorded[0].0 == "usr-1")
        #expect(recorded[0].1 == .suspend(reason: "abuse"))
        #expect(recorded[7].1.method == "PUT")
        #expect(recorded[7].1.path(userID: "usr-1") == "/api/admin/customers/usr-1/limits")

        await transport.setCustomerAction(error: AdminError.forbidden(code: "stepup_required", message: "Confirm your identity."))
        #expect(await store.performCustomerAction(userID: "usr-1", action: .unsuspend) == false)
        #expect(store.errorMessage == "Confirm your identity.")
        store.resetForBurn()
    }
}
