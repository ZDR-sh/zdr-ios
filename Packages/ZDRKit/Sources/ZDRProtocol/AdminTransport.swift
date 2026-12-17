import Foundation
import os
import ZDRCrypto

// MARK: - Separate Admin Session & Cursor Store

/// Dedicated persistence store for interactive admin session cookies and the event cursor.
/// Strictly isolated from API-key credentials, the hosted agent transport, and shared cookie jars.
public final class AdminSessionStore: @unchecked Sendable {
    public static let credentialsAccount = "session-cookies"
    public static let backgroundRefreshTaskIdentifier = "sh.zdr.ios.admin.events-refresh"

    private static let maxSeenIDKey = "zdr.admin.events.maxSeenID"
    private static let seededKey = "zdr.admin.events.seeded"
    private static let recentIDsKey = "zdr.admin.events.recentIDs"
    private static let maxRecentIDs = 256

    private let keychain: any KeychainStorage
    private let userDefaults: UserDefaults
    private let lock = OSAllocatedUnfairLock()
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    public init(
        keychain: any KeychainStorage = SystemKeychainStorage(),
        userDefaults: UserDefaults = .standard
    ) {
        self.keychain = keychain
        self.userDefaults = userDefaults
    }

    public func loadCredentials() -> AdminSessionCredentials? {
        lock.withLock {
            guard var data = try? keychain.load(service: ZDRKeychainService.adminSession, account: Self.credentialsAccount) else {
                return nil
            }
            defer { zeroize(&data) }
            guard let creds = try? decoder.decode(AdminSessionCredentials.self, from: data),
                  !creds.sessionCookie.isEmpty else {
                return nil
            }
            return creds
        }
    }

    public func saveCredentials(_ credentials: AdminSessionCredentials) {
        lock.withLock {
            guard !credentials.sessionCookie.isEmpty else {
                try? keychain.delete(service: ZDRKeychainService.adminSession, account: Self.credentialsAccount)
                return
            }
            guard var data = try? encoder.encode(credentials) else { return }
            defer { zeroize(&data) }
            try? keychain.save(data, service: ZDRKeychainService.adminSession, account: Self.credentialsAccount)
        }
    }

    public func clearCredentials() {
        lock.withLock {
            try? keychain.delete(service: ZDRKeychainService.adminSession, account: Self.credentialsAccount)
        }
    }

    public func hasSeededCursor() -> Bool {
        lock.withLock {
            userDefaults.bool(forKey: Self.seededKey)
        }
    }

    public func maxSeenEventID() -> Int64 {
        lock.withLock {
            Int64(userDefaults.integer(forKey: Self.maxSeenIDKey))
        }
    }

    public func seedCursor(maxID: Int64, knownIDs: [Int64]) {
        lock.withLock {
            let current = Int64(userDefaults.integer(forKey: Self.maxSeenIDKey))
            let next = max(current, maxID)
            userDefaults.set(next, forKey: Self.maxSeenIDKey)
            userDefaults.set(true, forKey: Self.seededKey)
            var set = Set(loadRecentIDsLocked())
            for id in knownIDs where id > 0 { set.insert(id) }
            saveRecentIDsLocked(set)
        }
    }

    /// Returns `true` when `eventID` has not been seen before and records it atomically.
    @discardableResult
    public func recordSeenEventID(_ eventID: Int64) -> Bool {
        lock.withLock {
            var set = Set(loadRecentIDsLocked())
            let inserted = set.insert(eventID).inserted
            if inserted {
                saveRecentIDsLocked(set)
            }
            let current = Int64(userDefaults.integer(forKey: Self.maxSeenIDKey))
            if eventID > current {
                userDefaults.set(eventID, forKey: Self.maxSeenIDKey)
            }
            userDefaults.set(true, forKey: Self.seededKey)
            return inserted
        }
    }

    public func hasSeenEventID(_ eventID: Int64) -> Bool {
        lock.withLock {
            Set(loadRecentIDsLocked()).contains(eventID)
        }
    }

    public func advanceMaxSeenEventID(_ maxID: Int64) {
        lock.withLock {
            let current = Int64(userDefaults.integer(forKey: Self.maxSeenIDKey))
            if maxID > current {
                userDefaults.set(maxID, forKey: Self.maxSeenIDKey)
            }
            userDefaults.set(true, forKey: Self.seededKey)
        }
    }

    /// Wipes stored admin cookies, event cursor, seeded flag, and deduplication history.
    public func clearAll() {
        lock.withLock {
            try? keychain.deleteAll(service: ZDRKeychainService.adminSession)
            userDefaults.removeObject(forKey: Self.maxSeenIDKey)
            userDefaults.removeObject(forKey: Self.seededKey)
            userDefaults.removeObject(forKey: Self.recentIDsKey)
        }
    }

    private func loadRecentIDsLocked() -> [Int64] {
        (userDefaults.array(forKey: Self.recentIDsKey) as? [NSNumber])?.map(\.int64Value) ?? []
    }

    private func saveRecentIDsLocked(_ set: Set<Int64>) {
        let trimmed = Array(set.sorted().suffix(Self.maxRecentIDs)).map(NSNumber.init(value:))
        userDefaults.set(trimmed, forKey: Self.recentIDsKey)
    }
}

// MARK: - Transport & WebSocket Seams

public protocol AdminWebSocketLink: Sendable {
    func sendText(_ text: String) async throws
    func receiveText() async throws -> String
    func close() async
}

public protocol AdminWebSocketConnector: Sendable {
    func connect(url: URL, cookieHeader: String, requiresTLS13: Bool) async throws -> any AdminWebSocketLink
}

public protocol AdminTransport: Sendable {
    var appOrigin: URL { get }
    func login(email: String, password: String) async throws -> AdminAuthLoginResponse
    func submitMFA(code: String?, recoveryCode: String?) async throws -> AdminAuthLoginResponse
    func stepUp(password: String?, code: String?, recoveryCode: String?) async throws
    func fetchMe() async throws -> AdminAuthMeResponse
    func logout() async
    func fetchPulse(window: AdminPulseWindow) async throws -> AdminPulseResponse
    func fetchEvents(sinceID: Int64, limit: Int) async throws -> [AdminEvent]
    func fetchOverview() async throws -> AdminOverview
    func fetchEconomics() async throws -> AdminEconomics
    func fetchCustomers(sort: AdminCustomerSort, cursor: String?) async throws -> AdminCustomerPage
    func searchCustomers(sort: AdminCustomerSort, cursor: String?, query: String?) async throws -> AdminCustomerPage
    func fetchCustomerDetail(userID: String) async throws -> AdminCustomerDetail
    func performCustomerAction(userID: String, action: AdminCustomerAction) async throws -> AdminCustomerActionResult
    func updatePricingPolicy(premiumPct: Double) async throws -> AdminPricingPolicyResponse
    func applyPricing() async throws -> AdminPricingApplyResponse
    func openEventStream() async throws -> any AdminWebSocketLink
    func resetLocalCookies() async
    // Outbound admin webhook (`/api/admin/webhook*`, v7.123)
    func fetchWebhook() async throws -> AdminWebhookAnswer
    func saveWebhook(_ draft: AdminWebhookDraft) async throws -> AdminWebhookAnswer
    func rotateWebhook() async throws -> AdminWebhookAnswer
    func testWebhook() async throws -> AdminWebhookTestAnswer
    func deleteWebhook() async throws
    func fetchWebhookDeliveries() async throws -> [AdminWebhookDelivery]
    // Customer creation and staff invitations (v7.17, v7.27)
    func createCustomer(email: String, name: String, password: String, locale: String?) async throws -> AdminCustomerCreated
    func fetchInvitations() async throws -> AdminInvitationPage
    func createInvitation(email: String, name: String?) async throws -> AdminInvitation
    func revokeInvitation(id: String) async throws
    // Passkey login and step-up (gateway/internal/identity passkeys routes)
    func passkeyLoginBegin() async throws -> AdminPasskeyBeginResponse
    func passkeyLoginFinish(challengeID: String, credential: AdminPasskeyCredential) async throws -> AdminAuthLoginResponse
    func passkeyStepUpBegin() async throws -> AdminPasskeyBeginResponse
    func passkeyStepUpFinish(challengeID: String, credential: AdminPasskeyCredential) async throws
    // APNs device registration for real-time admin sale/deposit alerts.
    func registerPushDevice(token: String, environment: String, deviceName: String?) async throws
    func unregisterPushDevice(token: String) async throws
}

public extension AdminTransport {
    func searchCustomers(sort: AdminCustomerSort, cursor: String?, query: String?) async throws -> AdminCustomerPage {
        try await fetchCustomers(sort: sort, cursor: cursor)
    }

    func fetchCustomerDetail(userID: String) async throws -> AdminCustomerDetail {
        throw AdminError.offline("Customer details are unavailable.")
    }

    func performCustomerAction(userID: String, action: AdminCustomerAction) async throws -> AdminCustomerActionResult {
        throw AdminError.offline("Customer actions are unavailable.")
    }

    func fetchWebhook() async throws -> AdminWebhookAnswer {
        throw AdminError.offline("Admin webhook settings are unavailable.")
    }

    func saveWebhook(_ draft: AdminWebhookDraft) async throws -> AdminWebhookAnswer {
        throw AdminError.offline("Admin webhook settings are unavailable.")
    }

    func rotateWebhook() async throws -> AdminWebhookAnswer {
        throw AdminError.offline("Admin webhook settings are unavailable.")
    }

    func testWebhook() async throws -> AdminWebhookTestAnswer {
        throw AdminError.offline("Admin webhook settings are unavailable.")
    }

    func deleteWebhook() async throws {
        throw AdminError.offline("Admin webhook settings are unavailable.")
    }

    func fetchWebhookDeliveries() async throws -> [AdminWebhookDelivery] {
        throw AdminError.offline("Admin webhook deliveries are unavailable.")
    }

    func createCustomer(email: String, name: String, password: String, locale: String?) async throws -> AdminCustomerCreated {
        throw AdminError.offline("Customer creation is unavailable.")
    }

    func fetchInvitations() async throws -> AdminInvitationPage {
        throw AdminError.offline("Invitations are unavailable.")
    }

    func createInvitation(email: String, name: String?) async throws -> AdminInvitation {
        throw AdminError.offline("Invitations are unavailable.")
    }

    func revokeInvitation(id: String) async throws {
        throw AdminError.offline("Invitations are unavailable.")
    }

    func passkeyLoginBegin() async throws -> AdminPasskeyBeginResponse {
        throw AdminError.offline("Passkey sign-in is unavailable.")
    }

    func passkeyLoginFinish(
        challengeID: String,
        credential: AdminPasskeyCredential
    ) async throws -> AdminAuthLoginResponse {
        throw AdminError.offline("Passkey sign-in is unavailable.")
    }

    func passkeyStepUpBegin() async throws -> AdminPasskeyBeginResponse {
        throw AdminError.offline("Passkey verification is unavailable.")
    }

    func passkeyStepUpFinish(challengeID: String, credential: AdminPasskeyCredential) async throws {
        throw AdminError.offline("Passkey verification is unavailable.")
    }

    func registerPushDevice(token: String, environment: String, deviceName: String?) async throws {}
    func unregisterPushDevice(token: String) async throws {}
}

// MARK: - HTTP + WebSocket Implementation

/// Interactive admin API client for `https://zdr.sh`.
/// Authenticates strictly via interactive login + MFA cookies (`__Host-rd_session` / `__Host-rd_csrf`)
/// with `X-CSRF-Token` double-submit on writes. Never exchanges API keys or sends bearer tokens.
public actor AdminHTTPTransport: AdminTransport {
    public static let sessionCookieName = "__Host-rd_session"
    public static let csrfCookieName = "__Host-rd_csrf"
    public static let csrfHeaderName = "X-CSRF-Token"

    public nonisolated let appOrigin: URL
    private let sessionStore: AdminSessionStore
    private let session: URLSession
    private let ownsSession: Bool
    private let wsConnector: any AdminWebSocketConnector
    private let allowLoopbackForTesting: Bool
    private let decoder = JSONDecoder()
    private let encoder = JSONEncoder()
    private var inMemorySessionCookie: String?
    private var inMemoryCSRFCookie: String?

    public init(
        appOrigin: URL = ZDRCloudTransport.defaultAppOrigin,
        sessionStore: AdminSessionStore,
        session: URLSession? = nil,
        wsConnector: (any AdminWebSocketConnector)? = nil,
        allowLoopbackForTesting: Bool = false
    ) throws {
        try ZDRCloudTransport.validateOriginURL(appOrigin, allowLoopback: allowLoopbackForTesting)
        self.appOrigin = appOrigin
        self.sessionStore = sessionStore
        self.allowLoopbackForTesting = allowLoopbackForTesting
        self.wsConnector = wsConnector ?? URLSessionAdminWebSocketConnector()
        if let session {
            self.session = session
            self.ownsSession = false
        } else {
            self.session = HostedAgentHTTPTransport.makeSession()
            self.ownsSession = true
        }
        if let saved = sessionStore.loadCredentials() {
            self.inMemorySessionCookie = saved.sessionCookie
            self.inMemoryCSRFCookie = saved.csrfCookie.isEmpty ? nil : saved.csrfCookie
        }
    }

    deinit {
        if ownsSession {
            session.invalidateAndCancel()
        }
    }

    public func resetLocalCookies() {
        inMemorySessionCookie = nil
        inMemoryCSRFCookie = nil
    }

    // MARK: Auth Routes

    public func login(email: String, password: String) async throws -> AdminAuthLoginResponse {
        struct Body: Encodable {
            let email: String
            let password: String
        }
        let body = try encoder.encode(Body(email: email.trimmingCharacters(in: .whitespacesAndNewlines), password: password))
        let data = try await perform(path: "/api/auth/login", method: "POST", body: body)
        if data.isEmpty { return AdminAuthLoginResponse() }
        guard let decoded = try? decoder.decode(AdminAuthLoginResponse.self, from: data) else {
            throw AdminError.invalidResponse
        }
        return decoded
    }

    public func submitMFA(code: String?, recoveryCode: String?) async throws -> AdminAuthLoginResponse {
        let payload: [String: String]
        if let recovery = recoveryCode?.trimmingCharacters(in: .whitespacesAndNewlines), !recovery.isEmpty {
            payload = ["recovery_code": recovery]
        } else {
            payload = ["code": (code ?? "").trimmingCharacters(in: .whitespacesAndNewlines)]
        }
        let body = try encoder.encode(payload)
        // Live zdr.sh v7.122.0 serves MFA verification at POST /api/auth/login/mfa.
        let data = try await perform(path: "/api/auth/login/mfa", method: "POST", body: body)
        if data.isEmpty { return AdminAuthLoginResponse() }
        guard let decoded = try? decoder.decode(AdminAuthLoginResponse.self, from: data) else {
            throw AdminError.invalidResponse
        }
        return decoded
    }

    public func stepUp(password: String?, code: String?, recoveryCode: String?) async throws {
        let payload: [String: String]
        if let password, !password.isEmpty {
            payload = ["password": password]
        } else if let recovery = recoveryCode?.trimmingCharacters(in: .whitespacesAndNewlines), !recovery.isEmpty {
            payload = ["recovery_code": recovery]
        } else {
            payload = ["code": (code ?? "").trimmingCharacters(in: .whitespacesAndNewlines)]
        }
        let body = try encoder.encode(payload)
        _ = try await perform(path: "/api/auth/stepup", method: "POST", body: body)
    }

    public func fetchMe() async throws -> AdminAuthMeResponse {
        let data = try await perform(path: "/api/auth/me", method: "GET")
        guard let decoded = try? decoder.decode(AdminAuthMeResponse.self, from: data) else {
            throw AdminError.invalidResponse
        }
        return decoded
    }

    public func logout() async {
        _ = try? await perform(path: "/api/auth/logout", method: "POST", body: nil)
        resetLocalCookies()
        sessionStore.clearCredentials()
    }

    // MARK: Admin Data Routes

    public func fetchPulse(window: AdminPulseWindow) async throws -> AdminPulseResponse {
        let data = try await perform(
            path: "/api/admin/pulse",
            method: "GET",
            query: [URLQueryItem(name: "window", value: window.rawValue)]
        )
        guard let decoded = try? decoder.decode(AdminPulseResponse.self, from: data) else {
            throw AdminError.invalidResponse
        }
        return decoded
    }

    public func fetchEvents(sinceID: Int64, limit: Int) async throws -> [AdminEvent] {
        let clampedSince = max(0, sinceID)
        let clampedLimit = min(max(1, limit), 100)
        let data = try await perform(
            path: "/api/admin/events",
            method: "GET",
            query: [
                URLQueryItem(name: "since_id", value: String(clampedSince)),
                URLQueryItem(name: "limit", value: String(clampedLimit))
            ]
        )
        guard let decoded = try? decoder.decode(AdminEventsEnvelope.self, from: data) else {
            throw AdminError.invalidResponse
        }
        return decoded.events
    }

    public func fetchOverview() async throws -> AdminOverview {
        let data = try await perform(path: "/api/admin/overview", method: "GET")
        guard let decoded = try? decoder.decode(AdminOverview.self, from: data) else {
            throw AdminError.invalidResponse
        }
        return decoded
    }

    public func fetchEconomics() async throws -> AdminEconomics {
        let data = try await perform(path: "/api/admin/economics", method: "GET")
        guard let decoded = try? decoder.decode(AdminEconomics.self, from: data) else {
            throw AdminError.invalidResponse
        }
        return decoded
    }

    public func fetchCustomers(sort: AdminCustomerSort, cursor: String?) async throws -> AdminCustomerPage {
        var query = [URLQueryItem(name: "sort", value: sort.rawValue)]
        if sort.supportsCursorPagination,
           let trimmed = cursor?.trimmingCharacters(in: .whitespacesAndNewlines),
           !trimmed.isEmpty {
            query.append(URLQueryItem(name: "cursor", value: trimmed))
        }
        let data = try await perform(path: "/api/admin/customers", method: "GET", query: query)
        guard let decoded = try? decoder.decode(AdminCustomerPage.self, from: data) else {
            throw AdminError.invalidResponse
        }
        return decoded
    }

    public func searchCustomers(
        sort: AdminCustomerSort,
        cursor: String?,
        query: String?
    ) async throws -> AdminCustomerPage {
        var items = [URLQueryItem(name: "sort", value: sort.rawValue)]
        if sort.supportsCursorPagination,
           let trimmed = cursor?.trimmingCharacters(in: .whitespacesAndNewlines),
           !trimmed.isEmpty {
            items.append(URLQueryItem(name: "cursor", value: trimmed))
        }
        if let text = query?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
            items.append(URLQueryItem(name: "q", value: text))
        }
        let data = try await perform(path: "/api/admin/customers", method: "GET", query: items)
        guard let decoded = try? decoder.decode(AdminCustomerPage.self, from: data) else {
            throw AdminError.invalidResponse
        }
        return decoded
    }

    public func fetchCustomerDetail(userID: String) async throws -> AdminCustomerDetail {
        let encoded = userID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? userID
        let data = try await perform(path: "/api/admin/customers/\(encoded)", method: "GET")
        guard let decoded = try? decoder.decode(AdminCustomerDetail.self, from: data) else {
            throw AdminError.invalidResponse
        }
        return decoded
    }

    public func performCustomerAction(
        userID: String,
        action: AdminCustomerAction
    ) async throws -> AdminCustomerActionResult {
        let data = try await perform(
            path: action.path(userID: userID),
            method: action.method,
            body: try action.body()
        )
        if data.isEmpty { return AdminCustomerActionResult() }
        // Some customer actions answer a person record rather than the action
        // envelope. Only optional notice/reset fields are read here; a missing
        // shape is not an error once the server has returned 2xx.
        return (try? decoder.decode(AdminCustomerActionResult.self, from: data)) ?? AdminCustomerActionResult()
    }

    public func updatePricingPolicy(premiumPct: Double) async throws -> AdminPricingPolicyResponse {
        struct Body: Encodable {
            let premiumPct: Double
            private enum CodingKeys: String, CodingKey {
                case premiumPct = "premium_pct"
            }
        }
        let body = try encoder.encode(Body(premiumPct: premiumPct))
        let data = try await perform(path: "/api/admin/pricing/policy", method: "PUT", body: body)
        if data.isEmpty { return AdminPricingPolicyResponse(premiumPct: premiumPct) }
        guard let decoded = try? decoder.decode(AdminPricingPolicyResponse.self, from: data) else {
            throw AdminError.invalidResponse
        }
        return decoded
    }

    public func applyPricing() async throws -> AdminPricingApplyResponse {
        let data = try await perform(path: "/api/admin/pricing/apply", method: "POST", body: nil)
        if data.isEmpty { return AdminPricingApplyResponse(status: "ok") }
        guard let decoded = try? decoder.decode(AdminPricingApplyResponse.self, from: data) else {
            throw AdminError.invalidResponse
        }
        return decoded
    }

    // MARK: Admin Webhook Routes

    public func fetchWebhook() async throws -> AdminWebhookAnswer {
        let data = try await perform(path: "/api/admin/webhook", method: "GET")
        guard let decoded = try? decoder.decode(AdminWebhookAnswer.self, from: data) else {
            throw AdminError.invalidResponse
        }
        return decoded
    }

    public func saveWebhook(_ draft: AdminWebhookDraft) async throws -> AdminWebhookAnswer {
        let normalized = draft.normalized
        // `enabled` is a pointer on the server: always send the switch the
        // operator chose rather than letting an absent field keep the old one.
        let body = try JSONSerialization.data(withJSONObject: [
            "url": normalized.url,
            "events": normalized.events,
            "enabled": normalized.enabled
        ], options: [.sortedKeys])
        let data = try await perform(path: "/api/admin/webhook", method: "PUT", body: body)
        guard let decoded = try? decoder.decode(AdminWebhookAnswer.self, from: data) else {
            throw AdminError.invalidResponse
        }
        return decoded
    }

    public func rotateWebhook() async throws -> AdminWebhookAnswer {
        let data = try await perform(path: "/api/admin/webhook/rotate", method: "POST", body: nil)
        guard let decoded = try? decoder.decode(AdminWebhookAnswer.self, from: data) else {
            throw AdminError.invalidResponse
        }
        return decoded
    }

    public func testWebhook() async throws -> AdminWebhookTestAnswer {
        let data = try await perform(path: "/api/admin/webhook/test", method: "POST", body: nil)
        if data.isEmpty { return AdminWebhookTestAnswer() }
        guard let decoded = try? decoder.decode(AdminWebhookTestAnswer.self, from: data) else {
            throw AdminError.invalidResponse
        }
        return decoded
    }

    public func deleteWebhook() async throws {
        _ = try await perform(path: "/api/admin/webhook", method: "DELETE", body: nil)
    }

    public func fetchWebhookDeliveries() async throws -> [AdminWebhookDelivery] {
        let data = try await perform(path: "/api/admin/webhook/deliveries", method: "GET")
        guard let decoded = try? decoder.decode(AdminWebhookDeliveriesEnvelope.self, from: data) else {
            throw AdminError.invalidResponse
        }
        return decoded.deliveries
    }

    // MARK: Customer Creation & Invitation Routes

    public func createCustomer(
        email: String,
        name: String,
        password: String,
        locale: String?
    ) async throws -> AdminCustomerCreated {
        var object: [String: Any] = [
            "email": email.trimmingCharacters(in: .whitespacesAndNewlines),
            "name": name.trimmingCharacters(in: .whitespacesAndNewlines),
            "password": password
        ]
        if let locale = locale?.trimmingCharacters(in: .whitespacesAndNewlines), !locale.isEmpty {
            object["locale"] = locale
        }
        let body = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        let data = try await perform(path: "/api/admin/customers", method: "POST", body: body)
        guard let decoded = try? decoder.decode(AdminCustomerCreated.self, from: data) else {
            throw AdminError.invalidResponse
        }
        return decoded
    }

    public func fetchInvitations() async throws -> AdminInvitationPage {
        let data = try await perform(path: "/api/admin/invitations", method: "GET")
        guard let decoded = try? decoder.decode(AdminInvitationPage.self, from: data) else {
            throw AdminError.invalidResponse
        }
        return decoded
    }

    public func createInvitation(email: String, name: String?) async throws -> AdminInvitation {
        var object: [String: Any] = ["email": email.trimmingCharacters(in: .whitespacesAndNewlines)]
        if let name = name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
            object["name"] = name
        }
        let body = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        let data = try await perform(path: "/api/admin/invitations", method: "POST", body: body)
        guard let decoded = try? decoder.decode(AdminInvitationEnvelope.self, from: data) else {
            throw AdminError.invalidResponse
        }
        return decoded.invitation
    }

    public func revokeInvitation(id: String) async throws {
        let encoded = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? id
        _ = try await perform(path: "/api/admin/invitations/\(encoded)", method: "DELETE", body: nil)
    }

    // MARK: Passkey Auth Routes

    public func passkeyLoginBegin() async throws -> AdminPasskeyBeginResponse {
        let data = try await perform(path: "/api/auth/passkeys/login/begin", method: "POST", body: nil)
        guard let decoded = try? decoder.decode(AdminPasskeyBeginResponse.self, from: data) else {
            throw AdminError.invalidResponse
        }
        return decoded
    }

    public func passkeyLoginFinish(
        challengeID: String,
        credential: AdminPasskeyCredential
    ) async throws -> AdminAuthLoginResponse {
        let body = try encoder.encode(credential)
        let data = try await perform(
            path: "/api/auth/passkeys/login/finish",
            method: "POST",
            query: [URLQueryItem(name: "challenge", value: challengeID)],
            body: body
        )
        if data.isEmpty { return AdminAuthLoginResponse() }
        guard let decoded = try? decoder.decode(AdminAuthLoginResponse.self, from: data) else {
            throw AdminError.invalidResponse
        }
        return decoded
    }

    public func passkeyStepUpBegin() async throws -> AdminPasskeyBeginResponse {
        let data = try await perform(path: "/api/auth/stepup/passkey/begin", method: "POST", body: nil)
        guard let decoded = try? decoder.decode(AdminPasskeyBeginResponse.self, from: data) else {
            throw AdminError.invalidResponse
        }
        return decoded
    }

    public func passkeyStepUpFinish(challengeID: String, credential: AdminPasskeyCredential) async throws {
        let body = try encoder.encode(credential)
        _ = try await perform(
            path: "/api/auth/stepup/passkey/finish",
            method: "POST",
            query: [URLQueryItem(name: "challenge", value: challengeID)],
            body: body
        )
    }

    public func registerPushDevice(token: String, environment: String, deviceName: String?) async throws {
        struct Body: Encodable {
            let token: String
            let environment: String
            let deviceName: String?

            private enum CodingKeys: String, CodingKey {
                case token, environment
                case deviceName = "device_name"
            }
        }
        let body = try encoder.encode(Body(token: token, environment: environment, deviceName: deviceName))
        _ = try await perform(path: "/api/admin/push/devices", method: "POST", body: body)
    }

    public func unregisterPushDevice(token: String) async throws {
        _ = try await perform(path: "/api/admin/push/devices/\(token)", method: "DELETE")
    }

    // MARK: WebSocket

    public func openEventStream() async throws -> any AdminWebSocketLink {
        syncCookiesFromStoreIfNeeded()
        guard let cookieHeader = currentCookieHeader(), !cookieHeader.isEmpty,
              let sessionCookie = inMemorySessionCookie, !sessionCookie.isEmpty else {
            throw AdminError.unauthorized
        }
        let wsURL = try Self.makeWebSocketURL(from: appOrigin, allowLoopback: allowLoopbackForTesting)
        let requiresTLS13 = wsURL.scheme?.lowercased() == "wss"
        let link = try await wsConnector.connect(url: wsURL, cookieHeader: cookieHeader, requiresTLS13: requiresTLS13)
        do {
            try await link.sendText(#"{"op":"sub","ch":"admin"}"#)
        } catch {
            await link.close()
            throw error
        }
        return link
    }

    internal nonisolated static func makeWebSocketURL(from origin: URL, allowLoopback: Bool) throws -> URL {
        try ZDRCloudTransport.validateOriginURL(origin, allowLoopback: allowLoopback)
        guard var components = URLComponents(url: origin, resolvingAgainstBaseURL: false),
              let scheme = components.scheme?.lowercased() else {
            throw AdminError.invalidResponse
        }
        if scheme == "https" {
            components.scheme = "wss"
        } else if scheme == "http", allowLoopback {
            components.scheme = "ws"
        } else {
            throw AdminError.invalidResponse
        }
        let basePath = components.percentEncodedPath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        components.percentEncodedPath = basePath.isEmpty ? "/api/ws" : "/\(basePath)/api/ws"
        components.query = nil
        components.fragment = nil
        guard let url = components.url else { throw AdminError.invalidResponse }
        return url
    }

    // MARK: Request Execution

    private func perform(
        path: String,
        method: String,
        query: [URLQueryItem] = [],
        body: Data? = nil,
        retryOnCSRF: Bool = true
    ) async throws -> Data {
        syncCookiesFromStoreIfNeeded()
        let req = try buildRequest(path: path, method: method, query: query, body: body)
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: req)
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError {
            throw AdminError.offline(error.localizedDescription)
        } catch {
            throw AdminError.offline(error.localizedDescription)
        }
        guard let http = response as? HTTPURLResponse else {
            throw AdminError.invalidResponse
        }
        rememberCookies(from: http)

        if (200..<300).contains(http.statusCode) {
            return data
        }

        let errEnvelope = try? decoder.decode(ErrorEnvelope.self, from: data)
        let code = errEnvelope?.error?.code ?? errEnvelope?.code ?? ""
        let message = errEnvelope?.error?.message ?? errEnvelope?.message ?? ""

        if http.statusCode == 403, retryOnCSRF, code == "csrf",
           let csrf = inMemoryCSRFCookie, !csrf.isEmpty {
            return try await perform(path: path, method: method, query: query, body: body, retryOnCSRF: false)
        }

        throw Self.mapHTTPStatus(http.statusCode, code: code, message: message, headers: http)
    }

    private func buildRequest(
        path: String,
        method: String,
        query: [URLQueryItem],
        body: Data?
    ) throws -> URLRequest {
        guard var components = URLComponents(url: appOrigin, resolvingAgainstBaseURL: false) else {
            throw AdminError.invalidResponse
        }
        let basePath = components.percentEncodedPath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let trimmed = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        components.percentEncodedPath = basePath.isEmpty ? "/\(trimmed)" : "/\(basePath)/\(trimmed)"
        components.queryItems = query.isEmpty ? nil : query
        guard let url = components.url else { throw AdminError.invalidResponse }

        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = 30
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("ios", forHTTPHeaderField: "X-ZDR-Client")
        if let cookieHeader = currentCookieHeader() {
            request.setValue(cookieHeader, forHTTPHeaderField: "Cookie")
        }
        if method != "GET", method != "HEAD" {
            if let body {
                request.httpBody = body
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            }
            if let csrf = inMemoryCSRFCookie, !csrf.isEmpty {
                request.setValue(csrf, forHTTPHeaderField: Self.csrfHeaderName)
            }
        }
        return request
    }

    private func syncCookiesFromStoreIfNeeded() {
        if inMemorySessionCookie == nil, let saved = sessionStore.loadCredentials() {
            inMemorySessionCookie = saved.sessionCookie
            if inMemoryCSRFCookie == nil, !saved.csrfCookie.isEmpty {
                inMemoryCSRFCookie = saved.csrfCookie
            }
        }
    }

    private func currentCookieHeader() -> String? {
        var parts: [String] = []
        if let session = inMemorySessionCookie, !session.isEmpty {
            parts.append("\(Self.sessionCookieName)=\(session)")
        }
        if let csrf = inMemoryCSRFCookie, !csrf.isEmpty {
            parts.append("\(Self.csrfCookieName)=\(csrf)")
        }
        return parts.isEmpty ? nil : parts.joined(separator: "; ")
    }

    private func rememberCookies(from http: HTTPURLResponse) {
        var changed = false
        if let sessionVal = HostedAgentHTTPTransport.extractSetCookieValue(named: Self.sessionCookieName, from: http) {
            if inMemorySessionCookie != sessionVal {
                inMemorySessionCookie = sessionVal
                changed = true
            }
        } else if Self.headerClearsCookie(named: Self.sessionCookieName, from: http), inMemorySessionCookie != nil {
            inMemorySessionCookie = nil
            changed = true
        }
        if let csrfVal = HostedAgentHTTPTransport.extractSetCookieValue(named: Self.csrfCookieName, from: http) {
            if inMemoryCSRFCookie != csrfVal {
                inMemoryCSRFCookie = csrfVal
                changed = true
            }
        }
        if changed {
            if let session = inMemorySessionCookie, !session.isEmpty {
                sessionStore.saveCredentials(
                    AdminSessionCredentials(sessionCookie: session, csrfCookie: inMemoryCSRFCookie ?? "")
                )
            } else {
                sessionStore.clearCredentials()
            }
        }
    }

    private nonisolated static func headerClearsCookie(named name: String, from http: HTTPURLResponse) -> Bool {
        let marker = "\(name)=;"
        return http.allHeaderFields.contains { key, value in
            (key as? String)?.caseInsensitiveCompare("Set-Cookie") == .orderedSame
                && (value as? String)?.contains(marker) == true
        }
    }

    private nonisolated static func mapHTTPStatus(
        _ status: Int,
        code: String,
        message: String,
        headers: HTTPURLResponse
    ) -> AdminError {
        switch code {
        case "mfa_required":
            return .mfaRequired
        case "stepup_required":
            return .stepUpRequired
        case "reauth_required":
            return .reauthRequired
        default:
            break
        }
        switch status {
        case 401:
            return .unauthorized
        case 403:
            return .forbidden(code: code.isEmpty ? "forbidden" : code, message: message)
        case 400, 422:
            return .invalidRequest(code: code.isEmpty ? "invalid_request" : code, message: message)
        case 429:
            let retry = headers.value(forHTTPHeaderField: "Retry-After").flatMap(Int.init)
            return .rateLimited(retryAfterSeconds: retry)
        default:
            return .serverError(status, message.isEmpty ? nil : message)
        }
    }

    private struct ErrorEnvelope: Decodable {
        struct Inner: Decodable {
            let code: String?
            let message: String?
        }
        let error: Inner?
        let code: String?
        let message: String?

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            error = try? c.decodeIfPresent(Inner.self, forKey: .error)
            code = try? c.decodeIfPresent(String.self, forKey: .code)
            if let msg = try? c.decodeIfPresent(String.self, forKey: .message) {
                message = msg
            } else {
                message = try? c.decodeIfPresent(String.self, forKey: .error)
            }
        }

        private enum CodingKeys: String, CodingKey {
            case error, code, message
        }
    }
}

// MARK: - Admin Envelopes

private struct AdminWebhookDeliveriesEnvelope: Decodable {
    let deliveries: [AdminWebhookDelivery]

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        deliveries = (try? c.decodeIfPresent([AdminWebhookDelivery].self, forKey: .deliveries)) ?? []
    }

    private enum CodingKeys: String, CodingKey {
        case deliveries
    }
}

private struct AdminInvitationEnvelope: Decodable {
    let invitation: AdminInvitation

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        invitation = (try? c.decodeIfPresent(AdminInvitation.self, forKey: .invitation)) ?? AdminInvitation()
    }

    private enum CodingKeys: String, CodingKey {
        case invitation
    }
}

// MARK: - URLSession WebSocket Connector

internal final class URLSessionAdminWebSocketDelegate: NSObject, URLSessionWebSocketDelegate, @unchecked Sendable {
    private let state = OSAllocatedUnfairLock<(code: Int?, reason: String?)>(initialState: (nil, nil))

    func recordClose(code: Int, reason: String?) {
        state.withLock { $0 = (code, reason) }
    }

    var lastClose: (code: Int?, reason: String?) {
        state.withLock { $0 }
    }

    func urlSession(
        _ session: URLSession,
        webSocketTask: URLSessionWebSocketTask,
        didCloseWith closeCode: URLSessionWebSocketTask.CloseCode,
        reason: Data?
    ) {
        let text = reason.flatMap { String(data: $0, encoding: .utf8) }
        recordClose(code: closeCode.rawValue, reason: text)
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest
    ) async -> URLRequest? {
        nil
    }
}

internal final class URLSessionAdminWebSocketLink: AdminWebSocketLink, @unchecked Sendable {
    private let session: URLSession
    private let task: URLSessionWebSocketTask
    private let delegate: URLSessionAdminWebSocketDelegate

    init(session: URLSession, task: URLSessionWebSocketTask, delegate: URLSessionAdminWebSocketDelegate) {
        self.session = session
        self.task = task
        self.delegate = delegate
    }

    func sendText(_ text: String) async throws {
        try await task.send(.string(text))
    }

    func receiveText() async throws -> String {
        do {
            let msg = try await task.receive()
            switch msg {
            case .string(let text):
                return text
            case .data(let data):
                return String(data: data, encoding: .utf8) ?? ""
            @unknown default:
                return ""
            }
        } catch {
            let close = delegate.lastClose
            if let code = close.code, code != URLSessionWebSocketTask.CloseCode.invalid.rawValue {
                throw AdminError.socketClosed(code: code, reason: close.reason)
            }
            if task.closeCode != .invalid {
                let reason = task.closeReason.flatMap { String(data: $0, encoding: .utf8) }
                throw AdminError.socketClosed(code: task.closeCode.rawValue, reason: reason)
            }
            throw error
        }
    }

    func close() async {
        task.cancel(with: .normalClosure, reason: nil)
        session.invalidateAndCancel()
    }
}

public struct URLSessionAdminWebSocketConnector: AdminWebSocketConnector, Sendable {
    public init() {}

    public func connect(url: URL, cookieHeader: String, requiresTLS13: Bool) async throws -> any AdminWebSocketLink {
        let config = URLSessionConfiguration.ephemeral
        if requiresTLS13 {
            config.tlsMinimumSupportedProtocolVersion = .TLSv13
        }
        config.urlCache = nil
        config.httpCookieAcceptPolicy = .never
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        let delegate = URLSessionAdminWebSocketDelegate()
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        var request = URLRequest(url: url)
        request.timeoutInterval = 30
        request.setValue(cookieHeader, forHTTPHeaderField: "Cookie")
        request.setValue("ios", forHTTPHeaderField: "X-ZDR-Client")
        // The gateway requires a same-origin Origin header on the WebSocket
        // handshake; native URLSession does not consistently synthesize it.
        if let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
           let scheme = components.scheme?.lowercased(),
           let host = components.host {
            let originScheme = scheme == "wss" ? "https" : "http"
            let hostPart = host.contains(":") ? "[\(host)]" : host
            let portPart = components.port.map { ":\($0)" } ?? ""
            request.setValue("\(originScheme)://\(hostPart)\(portPart)", forHTTPHeaderField: "Origin")
        }
        let task = session.webSocketTask(with: request)
        task.resume()
        return URLSessionAdminWebSocketLink(session: session, task: task, delegate: delegate)
    }
}
