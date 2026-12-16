import Foundation
import Observation
import ZDRCrypto

public enum AdminAuthState: Sendable, Equatable {
    case signedOut
    case mfaRequired(email: String, totpAvailable: Bool, passkeyCount: Int)
    case authorized(AdminVerifiedIdentity)
}

public enum AdminSocketState: Sendable, Equatable {
    case disconnected
    case connecting
    case connected
    case reconnecting
    case revoked

    public var displayLabel: String {
        switch self {
        case .disconnected: return "Offline"
        case .connecting: return "Connecting"
        case .connected: return "Live"
        case .reconnecting: return "Reconnecting"
        case .revoked: return "Session ended"
        }
    }
}

public enum AdminPendingStepUpAction: String, Sendable, Equatable, Identifiable {
    case updatePricingPolicy
    case applyPricing

    public var id: String { rawValue }
}

/// Admin-only console state, strict RBAC/MFA session lifecycle, real-time WebSocket stream,
/// and background event polling with cursor deduplication.
@MainActor
@Observable
public final class AdminStore {
    public static let maxStoredEvents = 200
    public static let maxNotificationsPerBackgroundWake = 10

    public private(set) var authState: AdminAuthState = .signedOut
    public private(set) var socketState: AdminSocketState = .disconnected
    public var selectedWindow: AdminPulseWindow = .hours24
    public var customerSort: AdminCustomerSort = .created

    public private(set) var pulse: AdminPulseResponse?
    public private(set) var overview: AdminOverview?
    public private(set) var economics: AdminEconomics?
    public private(set) var events: [AdminEvent] = []
    public private(set) var customers: [AdminCustomerSummary] = []
    public private(set) var customersNextCursor: String?

    public private(set) var isLoading = false
    public private(set) var isSubmittingAuth = false
    public private(set) var isUpdatingPricing = false
    public private(set) var isLoadingCustomers = false
    public var errorMessage: String?
    public var pricingStatusMessage: String?
    public var pendingStepUpAction: AdminPendingStepUpAction?
    public private(set) var lastUpdatedAt: Date?

    @ObservationIgnored public var onEventNotification: ((AdminEvent) -> Void)?
    @ObservationIgnored public var onAuthorizationChanged: ((Bool) -> Void)?

    @ObservationIgnored private let transport: any AdminTransport
    @ObservationIgnored private let sessionStore: AdminSessionStore
    @ObservationIgnored private let reconnectDelays: [Duration]
    @ObservationIgnored private let isPreview: Bool
    @ObservationIgnored private var isSceneActive = true
    @ObservationIgnored private var socketTask: Task<Void, Never>?
    @ObservationIgnored private var activeSocketLink: (any AdminWebSocketLink)?
    @ObservationIgnored private var socketGeneration: UInt64 = 0
    @ObservationIgnored private var pendingLoginEmail = ""
    @ObservationIgnored private var pendingPremiumPct: Double?

    public init(
        transport: any AdminTransport,
        sessionStore: AdminSessionStore,
        reconnectDelays: [Duration] = [.seconds(2), .seconds(4), .seconds(8), .seconds(16), .seconds(30)],
        isPreview: Bool = false
    ) {
        self.transport = transport
        self.sessionStore = sessionStore
        self.reconnectDelays = reconnectDelays.isEmpty ? [.seconds(2)] : reconnectDelays
        self.isPreview = isPreview
    }

    public static func preview(
        identity: AdminVerifiedIdentity = AdminVerifiedIdentity(
            userID: "usr-admin-1",
            email: "admin@zdr.sh",
            name: "Operator",
            role: .owner
        ),
        pulse: AdminPulseResponse? = nil,
        overview: AdminOverview? = nil,
        economics: AdminEconomics? = nil,
        events: [AdminEvent] = [],
        customers: [AdminCustomerSummary] = []
    ) -> AdminStore {
        let store = AdminStore(
            transport: PreviewAdminTransport(),
            sessionStore: AdminSessionStore(
                keychain: InMemoryKeychainStorage(),
                userDefaults: UserDefaults(suiteName: "zdr.preview.admin") ?? .standard
            ),
            isPreview: true
        )
        store.authState = .authorized(identity)
        store.socketState = .connected
        store.pulse = pulse
        store.overview = overview
        store.economics = economics
        store.events = events
        store.customers = customers
        store.lastUpdatedAt = Date()
        return store
    }

    public var verifiedIdentity: AdminVerifiedIdentity? {
        if case .authorized(let identity) = authState, identity.role.isAdminCapable {
            return identity
        }
        return nil
    }

    public var isAuthorizedAdmin: Bool {
        verifiedIdentity != nil
    }

    public var isOwner: Bool {
        verifiedIdentity?.role == .owner
    }

    // MARK: - Scene Lifecycle

    public func setSceneActive(_ active: Bool) {
        isSceneActive = active
        if active {
            if isAuthorizedAdmin {
                startRealtimeIfEligible()
            }
        } else {
            stopRealtime()
        }
    }

    // MARK: - Interactive Auth & RBAC

    public func restoreSessionIfAvailable() async {
        guard !isPreview else { return }
        guard sessionStore.loadCredentials() != nil else {
            transitionToSignedOut(clearPersisted: false, message: nil)
            return
        }
        await verifySessionAndActivate(isRestore: true)
    }

    public func signIn(email: String, password: String) async {
        let trimmedEmail = email.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedEmail.isEmpty, !password.isEmpty else {
            errorMessage = "Enter your email and password."
            return
        }
        isSubmittingAuth = true
        errorMessage = nil
        pendingLoginEmail = trimmedEmail
        defer { isSubmittingAuth = false }

        do {
            let response = try await transport.login(email: trimmedEmail, password: password)
            if response.mfaRequired {
                authState = .mfaRequired(
                    email: trimmedEmail,
                    totpAvailable: response.mfa?.totp ?? true,
                    passkeyCount: response.mfa?.passkeys ?? 0
                )
                return
            }
            await verifySessionAndActivate(isRestore: false)
        } catch let error as AdminError {
            if case .mfaRequired = error {
                authState = .mfaRequired(email: trimmedEmail, totpAvailable: true, passkeyCount: 0)
            } else {
                errorMessage = error.errorDescription
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func submitMFA(code: String?, recoveryCode: String?) async {
        let cleanCode = code?.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanRecovery = recoveryCode?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (cleanCode?.isEmpty == false) || (cleanRecovery?.isEmpty == false) else {
            errorMessage = "Enter a verification code or recovery code."
            return
        }
        isSubmittingAuth = true
        errorMessage = nil
        defer { isSubmittingAuth = false }

        do {
            _ = try await transport.submitMFA(code: cleanCode, recoveryCode: cleanRecovery)
            await verifySessionAndActivate(isRestore: false)
        } catch let error as AdminError {
            errorMessage = error.errorDescription
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func verifySessionAndActivate(isRestore: Bool) async {
        do {
            let me = try await transport.fetchMe()
            switch me.verifyAdminAccess() {
            case .success(let identity):
                let wasAuthorized = isAuthorizedAdmin
                authState = .authorized(identity)
                errorMessage = nil
                if !wasAuthorized {
                    onAuthorizationChanged?(true)
                }
                await seedEventCursorIfNeeded()
                await refreshAll()
                startRealtimeIfEligible()

            case .failure(.mfaRequired):
                if isRestore {
                    await transport.resetLocalCookies()
                    transitionToSignedOut(clearPersisted: true, message: nil)
                } else {
                    authState = .mfaRequired(
                        email: me.user?.email ?? pendingLoginEmail,
                        totpAvailable: me.mfa?.totp ?? true,
                        passkeyCount: me.mfa?.passkeys ?? 0
                    )
                }

            case .failure(let rejection):
                // Immediately revoke non-admin or non-MFA sessions so cookies never linger.
                if rejection == .notAdminRole || rejection == .mfaNotEnrolled {
                    await transport.logout()
                } else {
                    await transport.resetLocalCookies()
                }
                transitionToSignedOut(
                    clearPersisted: true,
                    message: isRestore ? nil : rejection.errorDescription
                )
            }
        } catch let error as AdminError {
            if error.isSessionInvalidated {
                await transport.resetLocalCookies()
                transitionToSignedOut(clearPersisted: true, message: isRestore ? nil : error.errorDescription)
            } else {
                // Fail-closed: never expose admin console without a verified role and MFA check.
                transitionToSignedOut(clearPersisted: false, message: isRestore ? nil : error.errorDescription)
            }
        } catch {
            transitionToSignedOut(clearPersisted: false, message: isRestore ? nil : error.localizedDescription)
        }
    }

    public func signOut() async {
        stopRealtime()
        await transport.logout()
        transitionToSignedOut(clearPersisted: true, message: nil)
    }

    public func resetForBurn() {
        stopRealtime()
        let transportToReset = transport
        Task { await transportToReset.resetLocalCookies() }
        transitionToSignedOut(clearPersisted: true, message: nil)
    }

    private func transitionToSignedOut(clearPersisted: Bool, message: String?, revoked: Bool = false) {
        let wasAuthorized = isAuthorizedAdmin
        stopRealtime()
        if clearPersisted {
            sessionStore.clearAll()
        }
        authState = .signedOut
        socketState = revoked ? .revoked : .disconnected
        pulse = nil
        overview = nil
        economics = nil
        events = []
        customers = []
        customersNextCursor = nil
        pendingStepUpAction = nil
        pendingPremiumPct = nil
        pricingStatusMessage = nil
        lastUpdatedAt = nil
        errorMessage = message
        if wasAuthorized {
            onAuthorizationChanged?(false)
        }
    }

    // MARK: - Data Loading

    public func refreshAll() async {
        guard isAuthorizedAdmin, !isPreview else { return }
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }

        let window = selectedWindow
        let sort = customerSort
        let transportRef = transport

        async let pulseResult: Result<AdminPulseResponse, Error> = {
            do { return .success(try await transportRef.fetchPulse(window: window)) }
            catch { return .failure(error) }
        }()
        async let overviewResult: Result<AdminOverview, Error> = {
            do { return .success(try await transportRef.fetchOverview()) }
            catch { return .failure(error) }
        }()
        async let economicsResult: Result<AdminEconomics, Error> = {
            do { return .success(try await transportRef.fetchEconomics()) }
            catch { return .failure(error) }
        }()
        async let eventsResult: Result<[AdminEvent], Error> = {
            do { return .success(try await transportRef.fetchEvents(sinceID: 0, limit: 50)) }
            catch { return .failure(error) }
        }()
        async let customersResult: Result<AdminCustomerPage, Error> = {
            do { return .success(try await transportRef.fetchCustomers(sort: sort, cursor: nil)) }
            catch { return .failure(error) }
        }()

        let (p, o, e, ev, cu) = await (pulseResult, overviewResult, economicsResult, eventsResult, customersResult)
        guard isAuthorizedAdmin else { return }

        var firstError: Error?
        switch p {
        case .success(let val): pulse = val
        case .failure(let err): firstError = firstError ?? err
        }
        switch o {
        case .success(let val): overview = val
        case .failure(let err): firstError = firstError ?? err
        }
        switch e {
        case .success(let val): economics = val
        case .failure(let err): firstError = firstError ?? err
        }
        switch ev {
        case .success(let val):
            mergeEvents(val, notifyNew: false)
        case .failure(let err): firstError = firstError ?? err
        }
        switch cu {
        case .success(let page):
            customers = page.customers
            customersNextCursor = sort.supportsCursorPagination ? page.nextCursor : nil
        case .failure(let err): firstError = firstError ?? err
        }

        if let firstError {
            handleDataError(firstError)
        } else {
            lastUpdatedAt = Date()
        }
    }

    public func selectWindow(_ window: AdminPulseWindow) async {
        selectedWindow = window
        guard isAuthorizedAdmin, !isPreview else { return }
        do {
            pulse = try await transport.fetchPulse(window: window)
            lastUpdatedAt = Date()
            errorMessage = nil
        } catch {
            handleDataError(error)
        }
    }

    public func selectCustomerSort(_ sort: AdminCustomerSort) async {
        customerSort = sort
        await refreshCustomers(reset: true)
    }

    public func refreshCustomers(reset: Bool = true) async {
        guard isAuthorizedAdmin, !isPreview else { return }
        let sort = customerSort
        let cursor = (reset || !sort.supportsCursorPagination) ? nil : customersNextCursor
        if !reset && cursor == nil { return }
        isLoadingCustomers = true
        defer { isLoadingCustomers = false }
        do {
            let page = try await transport.fetchCustomers(sort: sort, cursor: cursor)
            guard isAuthorizedAdmin else { return }
            if reset {
                customers = page.customers
            } else {
                var existing = Set(customers.map(\.userID))
                for row in page.customers where existing.insert(row.userID).inserted {
                    customers.append(row)
                }
            }
            customersNextCursor = sort.supportsCursorPagination ? page.nextCursor : nil
            errorMessage = nil
        } catch {
            handleDataError(error)
        }
    }

    // MARK: - Pricing Policy & Step-Up Auth

    public func updatePricingPolicy(premiumPct: Double) async {
        guard isAuthorizedAdmin, !isPreview else { return }
        isUpdatingPricing = true
        pricingStatusMessage = nil
        errorMessage = nil
        pendingPremiumPct = premiumPct
        defer { isUpdatingPricing = false }
        do {
            let updated = try await transport.updatePricingPolicy(premiumPct: premiumPct)
            let targetText = updated.targetMarginPct.map { String(format: " (target %.1f%%)", $0) } ?? ""
            pricingStatusMessage = String(format: "Saved %.1f pt premium%@.", updated.premiumPct ?? premiumPct, targetText)
            pendingPremiumPct = nil
            await refreshPricingContext()
        } catch let error as AdminError {
            if error == .stepUpRequired || error == .reauthRequired {
                pendingStepUpAction = .updatePricingPolicy
            } else {
                handleDataError(error)
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func applyPricing() async {
        guard isAuthorizedAdmin, !isPreview else { return }
        isUpdatingPricing = true
        pricingStatusMessage = nil
        errorMessage = nil
        defer { isUpdatingPricing = false }
        do {
            let result = try await transport.applyPricing()
            if let message = result.message, !message.isEmpty {
                pricingStatusMessage = message
            } else if let count = result.appliedCount {
                pricingStatusMessage = "Applied pricing to \(count) models."
            } else {
                pricingStatusMessage = "Pricing changes applied."
            }
            await refreshPricingContext()
        } catch let error as AdminError {
            if error == .stepUpRequired || error == .reauthRequired {
                pendingStepUpAction = .applyPricing
            } else {
                handleDataError(error)
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func completeStepUp(password: String?, code: String?, recoveryCode: String?) async {
        guard isAuthorizedAdmin, let action = pendingStepUpAction else { return }
        isUpdatingPricing = true
        errorMessage = nil
        do {
            try await transport.stepUp(password: password, code: code, recoveryCode: recoveryCode)
            pendingStepUpAction = nil
            isUpdatingPricing = false
            switch action {
            case .updatePricingPolicy:
                if let premium = pendingPremiumPct {
                    await updatePricingPolicy(premiumPct: premium)
                }
            case .applyPricing:
                await applyPricing()
            }
        } catch {
            isUpdatingPricing = false
            handleDataError(error)
        }
    }

    private func refreshPricingContext() async {
        if let updatedOverview = try? await transport.fetchOverview() {
            overview = updatedOverview
        }
        if let updatedEconomics = try? await transport.fetchEconomics() {
            economics = updatedEconomics
        }
    }

    // MARK: - Event Cursor, Real-Time WebSocket & Background Refresh

    private func seedEventCursorIfNeeded() async {
        guard !sessionStore.hasSeededCursor() else { return }
        if let initial = try? await transport.fetchEvents(sinceID: 0, limit: 50) {
            let maxID = initial.map(\.id).max() ?? 0
            sessionStore.seedCursor(maxID: maxID, knownIDs: initial.map(\.id))
            mergeEvents(initial, notifyNew: false)
        }
    }

    private func mergeEvents(_ incoming: [AdminEvent], notifyNew: Bool) {
        let maxID = incoming.map(\.id).max() ?? 0
        var newlyInserted: [AdminEvent] = []
        for event in incoming {
            if sessionStore.recordSeenEventID(event.id) {
                newlyInserted.append(event)
            }
        }
        if maxID > 0 {
            sessionStore.advanceMaxSeenEventID(maxID)
        }

        var byID = Dictionary(uniqueKeysWithValues: events.map { ($0.id, $0) })
        for event in incoming {
            byID[event.id] = event
        }
        events = Array(byID.values.sorted { $0.id > $1.id }.prefix(Self.maxStoredEvents))

        if notifyNew && isAuthorizedAdmin {
            for event in newlyInserted.sorted(by: { $0.id < $1.id }) {
                onEventNotification?(event)
            }
        }
    }

    public func startRealtimeIfEligible() {
        guard isAuthorizedAdmin, isSceneActive, !isPreview, socketTask == nil else { return }
        socketGeneration &+= 1
        let gen = socketGeneration
        socketState = .connecting
        socketTask = Task { @MainActor [weak self] in
            await self?.runRealtimeLoop(generation: gen)
        }
    }

    public func stopRealtime() {
        socketGeneration &+= 1
        socketTask?.cancel()
        socketTask = nil
        if let link = activeSocketLink {
            activeSocketLink = nil
            Task { await link.close() }
        }
        if socketState != .revoked {
            socketState = .disconnected
        }
    }

    private func runRealtimeLoop(generation: UInt64) async {
        var attempt = 0
        while !Task.isCancelled && socketGeneration == generation && isAuthorizedAdmin && isSceneActive {
            socketState = attempt == 0 ? .connecting : .reconnecting
            do {
                let link = try await transport.openEventStream()
                guard !Task.isCancelled && socketGeneration == generation else {
                    await link.close()
                    return
                }
                activeSocketLink = link
                attempt = 0

                while !Task.isCancelled && socketGeneration == generation && isAuthorizedAdmin {
                    let text = try await link.receiveText()
                    let frame = AdminWebSocketFrame.decode(from: text)
                    await handleWebSocketFrame(frame)
                }
                await link.close()
                activeSocketLink = nil
            } catch is CancellationError {
                return
            } catch let error as AdminError {
                activeSocketLink = nil
                if error.isSessionInvalidated {
                    await transport.resetLocalCookies()
                    transitionToSignedOut(clearPersisted: true, message: error.errorDescription, revoked: true)
                    return
                }
                // 1013 (store temporarily unavailable) and transient drops backoff cleanly.
                let delay = reconnectDelays[min(attempt, reconnectDelays.count - 1)]
                attempt += 1
                socketState = .reconnecting
                try? await Task.sleep(for: delay)
                if !Task.isCancelled && socketGeneration == generation && isAuthorizedAdmin {
                    await catchUpAfterGap(notifyNew: true)
                }
            } catch {
                activeSocketLink = nil
                let delay = reconnectDelays[min(attempt, reconnectDelays.count - 1)]
                attempt += 1
                socketState = .reconnecting
                try? await Task.sleep(for: delay)
            }
        }
    }

    private func handleWebSocketFrame(_ frame: AdminWebSocketFrame) async {
        switch frame {
        case .subscribed(let channel):
            if channel == "admin" {
                socketState = .connected
            }
        case .adminEvent(let event):
            mergeEvents([event], notifyNew: true)
        case .lag:
            await catchUpAfterGap(notifyNew: true)
        case .error(let code, let message):
            let mapped = AdminError.forbidden(code: code, message: message)
            if mapped.isSessionInvalidated {
                await transport.resetLocalCookies()
                transitionToSignedOut(clearPersisted: true, message: mapped.errorDescription, revoked: true)
            } else {
                errorMessage = message
            }
        case .ignored:
            break
        }
    }

    private func catchUpAfterGap(notifyNew: Bool) async {
        let sinceID = sessionStore.maxSeenEventID()
        if let missed = try? await transport.fetchEvents(sinceID: sinceID, limit: 100) {
            mergeEvents(missed, notifyNew: notifyNew)
        }
        if let refreshedPulse = try? await transport.fetchPulse(window: selectedWindow) {
            pulse = refreshedPulse
            lastUpdatedAt = Date()
        }
    }

    /// Executes one bounded `BGAppRefreshTask` event poll.
    /// Re-verifies owner/admin role + MFA before polling or posting notifications,
    /// advances `maxSeenEventID` to the max ID returned (responses are newest-first),
    /// and deduplicates against WS-delivered IDs.
    @discardableResult
    public func pollEventsInBackground(
        deliverer: any ZDRNotificationDelivering,
        preferences: ZDRNotificationPreferences
    ) async -> Bool {
        guard sessionStore.loadCredentials() != nil else { return false }
        do {
            let me = try await transport.fetchMe()
            switch me.verifyAdminAccess() {
            case .success:
                break
            case .failure:
                await transport.resetLocalCookies()
                transitionToSignedOut(clearPersisted: true, message: nil)
                return false
            }

            if !sessionStore.hasSeededCursor() {
                let initial = try await transport.fetchEvents(sinceID: 0, limit: 50)
                let maxID = initial.map(\.id).max() ?? 0
                sessionStore.seedCursor(maxID: maxID, knownIDs: initial.map(\.id))
                return true
            }

            let sinceID = sessionStore.maxSeenEventID()
            let fetched = try await transport.fetchEvents(sinceID: sinceID, limit: 100)
            guard !fetched.isEmpty else { return true }

            let maxID = fetched.map(\.id).max() ?? sinceID
            let unseen = fetched
                .filter { $0.id > sinceID && !sessionStore.hasSeenEventID($0.id) }
                .sorted { $0.id < $1.id }

            for event in unseen.prefix(Self.maxNotificationsPerBackgroundWake) {
                let notification = ZDRAppNotificationEvent.adminEvent(
                    id: event.id,
                    kind: event.kind.rawValue,
                    severity: event.severity,
                    title: event.title,
                    detail: event.detail,
                    amountEur: event.amountEur,
                    rail: event.rail
                )
                await deliverer.deliver(notification, preferences: preferences)
            }
            for event in fetched {
                sessionStore.recordSeenEventID(event.id)
            }
            sessionStore.advanceMaxSeenEventID(maxID)
            if isAuthorizedAdmin {
                mergeEvents(fetched, notifyNew: false)
            }
            return true
        } catch let error as AdminError {
            if error.isSessionInvalidated {
                await transport.resetLocalCookies()
                transitionToSignedOut(clearPersisted: true, message: nil)
            }
            return false
        } catch {
            return false
        }
    }

    private func handleDataError(_ error: Error) {
        if let adminError = error as? AdminError {
            if adminError.isSessionInvalidated {
                let transportToReset = transport
                Task { await transportToReset.resetLocalCookies() }
                transitionToSignedOut(clearPersisted: true, message: adminError.errorDescription)
                return
            }
            errorMessage = adminError.errorDescription
        } else {
            errorMessage = error.localizedDescription
        }
    }
}

// MARK: - Preview Stub

internal struct PreviewAdminTransport: AdminTransport {
    var appOrigin: URL { ZDRCloudTransport.defaultAppOrigin }
    func login(email: String, password: String) async throws -> AdminAuthLoginResponse { AdminAuthLoginResponse() }
    func submitMFA(code: String?, recoveryCode: String?) async throws -> AdminAuthLoginResponse { AdminAuthLoginResponse() }
    func stepUp(password: String?, code: String?, recoveryCode: String?) async throws {}
    func fetchMe() async throws -> AdminAuthMeResponse { AdminAuthMeResponse() }
    func logout() async {}
    func fetchPulse(window: AdminPulseWindow) async throws -> AdminPulseResponse { AdminPulseResponse() }
    func fetchEvents(sinceID: Int64, limit: Int) async throws -> [AdminEvent] { [] }
    func fetchOverview() async throws -> AdminOverview { AdminOverview() }
    func fetchEconomics() async throws -> AdminEconomics { AdminEconomics() }
    func fetchCustomers(sort: AdminCustomerSort, cursor: String?) async throws -> AdminCustomerPage { AdminCustomerPage(customers: []) }
    func updatePricingPolicy(premiumPct: Double) async throws -> AdminPricingPolicyResponse { AdminPricingPolicyResponse() }
    func applyPricing() async throws -> AdminPricingApplyResponse { AdminPricingApplyResponse() }
    func openEventStream() async throws -> any AdminWebSocketLink { throw AdminError.offline(nil) }
    func resetLocalCookies() async {}
}
