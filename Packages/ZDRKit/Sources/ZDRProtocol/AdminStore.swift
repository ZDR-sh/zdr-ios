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

public enum AdminPendingStepUpAction: String, Sendable, Equatable, Identifiable, CaseIterable {
    case updatePricingPolicy
    case applyPricing
    case customerAction
    case createCustomer
    case webhookSave
    case webhookRotate
    case webhookTest
    case webhookDelete
    case invitationCreate
    case invitationRevoke

    public var id: String { rawValue }

    public var displayTitle: String {
        switch self {
        case .updatePricingPolicy: return "Confirm pricing policy change"
        case .applyPricing: return "Confirm pricing repricing"
        case .customerAction: return "Confirm customer action"
        case .createCustomer: return "Confirm new customer"
        case .webhookSave: return "Confirm webhook change"
        case .webhookRotate: return "Confirm key rotation"
        case .webhookTest: return "Confirm test delivery"
        case .webhookDelete: return "Confirm webhook removal"
        case .invitationCreate: return "Confirm invitation"
        case .invitationRevoke: return "Confirm invitation revoke"
        }
    }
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
    public var customerSearchQuery: String = ""
    public private(set) var selectedCustomerDetail: AdminCustomerDetail?
    public private(set) var selectedCustomerID: String?

    public private(set) var isLoading = false
    public private(set) var isSubmittingAuth = false
    public private(set) var isUpdatingPricing = false
    public private(set) var isLoadingCustomers = false
    public private(set) var isLoadingCustomerDetail = false
    public private(set) var isPerformingCustomerAction = false
    public private(set) var isCreatingCustomer = false
    public private(set) var createdCustomer: AdminCustomerCreated?
    /// The password the operator just set, kept only until the next creation or
    /// sign-out so the sheet can show it once for the hand-off.
    public private(set) var createdCustomerPassword: String?
    public var customerDirectoryMessage: String?
    public private(set) var webhookEndpoint: AdminWebhookEndpoint?
    public private(set) var webhookDeliveries: [AdminWebhookDelivery] = []
    public private(set) var webhookHMACSecret: String?
    public private(set) var webhookVerifyingKey: String?
    public private(set) var webhookTestResult: AdminWebhookTestAnswer?
    public private(set) var isLoadingWebhook = false
    public private(set) var isLoadingWebhookDeliveries = false
    public private(set) var isUpdatingWebhook = false
    public private(set) var isTestingWebhook = false
    public var webhookStatusMessage: String?
    public private(set) var invitations: [AdminInvitation] = []
    public private(set) var invitationsTruncated = false
    public private(set) var isLoadingInvitations = false
    public private(set) var isPerformingInvitationAction = false
    public var invitationStatusMessage: String?
    public private(set) var isCompletingStepUp = false
    public private(set) var pendingStepUpRequiresReauth = false
    public private(set) var enrolledPasskeyCount = 0
    public var errorMessage: String?
    public var pricingStatusMessage: String?
    public var customerActionMessage: String?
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
    @ObservationIgnored private var refreshAllGeneration: UInt64 = 0
    @ObservationIgnored private var pulseGeneration: UInt64 = 0
    @ObservationIgnored private var customerGeneration: UInt64 = 0
    @ObservationIgnored private var pendingLoginEmail = ""
    @ObservationIgnored private var pendingPremiumPct: Double?
    @ObservationIgnored private var pendingCustomerAction: (userID: String, action: AdminCustomerAction)?
    @ObservationIgnored private var pendingCustomerCreation: PendingCustomerCreation?
    @ObservationIgnored private var pendingWebhookDraft: AdminWebhookDraft?
    @ObservationIgnored private var pendingInvitationDraft: PendingInvitationDraft?
    @ObservationIgnored private var pendingInvitationRevokeID: String?
    @ObservationIgnored private let passkeyAuthorizer: any AdminPasskeyAuthorizing

    private struct PendingCustomerCreation: Sendable, Equatable {
        let email: String
        let name: String
        let password: String
        let locale: String
    }

    private struct PendingInvitationDraft: Sendable, Equatable {
        let email: String
        let name: String?
    }

    public init(
        transport: any AdminTransport,
        sessionStore: AdminSessionStore,
        reconnectDelays: [Duration] = [.seconds(2), .seconds(4), .seconds(8), .seconds(16), .seconds(30)],
        isPreview: Bool = false,
        passkeyAuthorizer: (any AdminPasskeyAuthorizing)? = nil
    ) {
        self.transport = transport
        self.sessionStore = sessionStore
        self.reconnectDelays = reconnectDelays.isEmpty ? [.seconds(2)] : reconnectDelays
        self.isPreview = isPreview
        self.passkeyAuthorizer = passkeyAuthorizer ?? SystemAdminPasskeyAuthorizer()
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
        customers: [AdminCustomerSummary] = [],
        webhook: AdminWebhookEndpoint? = nil,
        webhookDeliveries: [AdminWebhookDelivery] = [],
        webhookSecret: String? = nil,
        invitations: [AdminInvitation] = [],
        selectedCustomerDetail: AdminCustomerDetail? = nil,
        selectedCustomerID: String? = nil,
        enrolledPasskeyCount: Int = 0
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
        store.webhookEndpoint = webhook
        store.webhookDeliveries = webhookDeliveries
        store.webhookVerifyingKey = webhook?.verifyingKey
        store.webhookHMACSecret = webhookSecret
        store.invitations = invitations
        store.selectedCustomerDetail = selectedCustomerDetail
        store.selectedCustomerID = selectedCustomerID
        store.enrolledPasskeyCount = enrolledPasskeyCount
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
        let wasActive = isSceneActive
        isSceneActive = active
        if active {
            if isAuthorizedAdmin {
                if wasActive {
                    startRealtimeIfEligible()
                } else {
                    // The socket is stopped while backgrounded. Pull events and totals that
                    // arrived in the gap before resuming the live stream.
                    Task { @MainActor [weak self] in
                        guard let self, self.isSceneActive, self.isAuthorizedAdmin else { return }
                        await self.catchUpAfterGap(notifyNew: true)
                        self.startRealtimeIfEligible()
                    }
                }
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
                // The first-factor login answer only says MFA is required; the
                // passkey/TOTP capabilities are served by GET /me. Without this
                // follow-up the MFA screen never offers "Use a passkey instead"
                // for a passkey-only staff account.
                var totpAvailable = response.mfa?.totp ?? true
                var passkeyCount = response.mfa?.passkeys ?? 0
                if response.mfa == nil, let me = try? await transport.fetchMe() {
                    totpAvailable = me.mfa?.totp ?? totpAvailable
                    passkeyCount = me.mfa?.passkeys ?? passkeyCount
                }
                authState = .mfaRequired(
                    email: trimmedEmail,
                    totpAvailable: totpAvailable,
                    passkeyCount: passkeyCount
                )
                return
            }
            await verifySessionAndActivate(isRestore: false)
        } catch let error as AdminError {
            if case .mfaRequired = error {
                let me = try? await transport.fetchMe()
                authState = .mfaRequired(
                    email: trimmedEmail,
                    totpAvailable: me?.mfa?.totp ?? true,
                    passkeyCount: me?.mfa?.passkeys ?? 0
                )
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
                enrolledPasskeyCount = me.mfa?.passkeys ?? 0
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
        customerSearchQuery = ""
        selectedCustomerDetail = nil
        selectedCustomerID = nil
        customerActionMessage = nil
        customerDirectoryMessage = nil
        createdCustomer = nil
        createdCustomerPassword = nil
        webhookEndpoint = nil
        webhookDeliveries = []
        webhookHMACSecret = nil
        webhookVerifyingKey = nil
        webhookTestResult = nil
        webhookStatusMessage = nil
        invitations = []
        invitationsTruncated = false
        invitationStatusMessage = nil
        pendingStepUpAction = nil
        pendingPremiumPct = nil
        pendingCustomerAction = nil
        pendingCustomerCreation = nil
        pendingWebhookDraft = nil
        pendingInvitationDraft = nil
        pendingInvitationRevokeID = nil
        pendingStepUpRequiresReauth = false
        enrolledPasskeyCount = 0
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

        refreshAllGeneration &+= 1
        let allGeneration = refreshAllGeneration
        pulseGeneration &+= 1
        let currentPulseGeneration = pulseGeneration
        customerGeneration &+= 1
        let currentCustomerGeneration = customerGeneration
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
        var appliedCurrentData = false
        if pulseGeneration == currentPulseGeneration {
            switch p {
            case .success(let val):
                pulse = val
                appliedCurrentData = true
            case .failure(let err):
                firstError = firstError ?? err
            }
        }
        if refreshAllGeneration == allGeneration {
            switch o {
            case .success(let val):
                overview = val
                appliedCurrentData = true
            case .failure(let err):
                firstError = firstError ?? err
            }
            switch e {
            case .success(let val):
                economics = val
                appliedCurrentData = true
            case .failure(let err):
                firstError = firstError ?? err
            }
        }
        switch ev {
        case .success(let val):
            mergeEvents(val, notifyNew: false)
            appliedCurrentData = true
        case .failure(let err): firstError = firstError ?? err
        }
        if customerGeneration == currentCustomerGeneration {
            switch cu {
            case .success(let page):
                customers = page.customers
                customersNextCursor = sort.supportsCursorPagination ? page.nextCursor : nil
                appliedCurrentData = true
            case .failure(let err):
                firstError = firstError ?? err
            }
        }

        if let firstError {
            handleDataError(firstError)
        } else if appliedCurrentData {
            lastUpdatedAt = Date()
        }

        // Refresh the webhook and invitation data already on screen when the
        // console has loaded them, so a pull-to-refresh does not leave them stale.
        if isAuthorizedAdmin, !isPreview {
            if webhookEndpoint != nil { await loadWebhook() }
            if !invitations.isEmpty { await loadInvitations() }
        }
    }

    public func selectWindow(_ window: AdminPulseWindow) async {
        let previousWindow = selectedWindow
        selectedWindow = window
        guard isAuthorizedAdmin, !isPreview else { return }
        pulseGeneration &+= 1
        let generation = pulseGeneration
        do {
            let nextPulse = try await transport.fetchPulse(window: window)
            guard isAuthorizedAdmin, pulseGeneration == generation, selectedWindow == window else { return }
            pulse = nextPulse
            lastUpdatedAt = Date()
            errorMessage = nil
        } catch {
            guard pulseGeneration == generation, selectedWindow == window else { return }
            selectedWindow = previousWindow
            handleDataError(error)
        }
    }

    public func selectCustomerSort(_ sort: AdminCustomerSort) async {
        customerSort = sort
        await refreshCustomers(reset: true)
    }

    public func searchCustomers(_ query: String) async {
        customerSearchQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        await refreshCustomers(reset: true)
    }

    public func refreshCustomers(reset: Bool = true) async {
        guard isAuthorizedAdmin, !isPreview else { return }
        let sort = customerSort
        let cursor = (reset || !sort.supportsCursorPagination) ? nil : customersNextCursor
        if !reset && cursor == nil { return }
        customerGeneration &+= 1
        let generation = customerGeneration
        let query = customerSearchQuery
        isLoadingCustomers = true
        defer { isLoadingCustomers = false }
        do {
            let page = try await transport.searchCustomers(
                sort: sort,
                cursor: cursor,
                query: query.isEmpty ? nil : query
            )
            guard isAuthorizedAdmin, customerGeneration == generation else { return }
            if reset || !sort.supportsCursorPagination {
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
            guard customerGeneration == generation else { return }
            handleDataError(error)
        }
    }

    // MARK: - Customer management

    public func loadCustomerDetail(userID: String) async {
        guard isAuthorizedAdmin, !isPreview else { return }
        if selectedCustomerID != userID {
            selectedCustomerDetail = nil
        }
        selectedCustomerID = userID
        customerActionMessage = nil
        isLoadingCustomerDetail = true
        defer { isLoadingCustomerDetail = false }
        do {
            let detail = try await transport.fetchCustomerDetail(userID: userID)
            guard isAuthorizedAdmin, selectedCustomerID == userID else { return }
            selectedCustomerDetail = detail
            errorMessage = nil
        } catch {
            guard selectedCustomerID == userID else { return }
            handleDataError(error)
        }
    }

    public func clearCustomerDetail() {
        selectedCustomerID = nil
        selectedCustomerDetail = nil
        customerActionMessage = nil
    }

    /// Client-side mirror of the route guards: owner-only actions are refused
    /// before a request is sent when a non-owner admin is somehow offered one.
    public func canPerformCustomerAction(_ action: AdminCustomerAction) -> Bool {
        guard isAuthorizedAdmin else { return false }
        if action.requiresOwner && !isOwner { return false }
        if let viewerID = verifiedIdentity?.userID, !viewerID.isEmpty, viewerID == selectedCustomerID,
           !action.allowsSelfTarget {
            return false
        }
        return true
    }

    @discardableResult
    public func performCustomerAction(
        userID: String,
        action: AdminCustomerAction
    ) async -> Bool {
        guard isAuthorizedAdmin, !isPreview, !isPerformingCustomerAction else { return false }
        if action.requiresOwner && !isOwner {
            errorMessage = "Owner access is required for this action."
            return false
        }
        if let viewerID = verifiedIdentity?.userID, !viewerID.isEmpty, viewerID == userID,
           !action.allowsSelfTarget {
            errorMessage = "You cannot perform this action on your own account."
            return false
        }
        isPerformingCustomerAction = true
        customerActionMessage = nil
        errorMessage = nil
        defer { isPerformingCustomerAction = false }
        do {
            let result = try await transport.performCustomerAction(userID: userID, action: action)
            guard isAuthorizedAdmin else { return false }
            let message = customerActionMessage(for: action, result: result)
            customerActionMessage = result.notice == "not_configured"
                ? "\(message) Mail is not configured, so hand over the reset link out of band."
                : message
            if selectedCustomerID == userID {
                if let detail = try? await transport.fetchCustomerDetail(userID: userID) {
                    selectedCustomerDetail = detail
                }
            }
            await refreshCustomers(reset: true)
            return true
        } catch let error as AdminError where error == .stepUpRequired || error == .reauthRequired {
            pendingCustomerAction = (userID, action)
            setPendingStepUp(.customerAction, requiresReauth: error == .reauthRequired)
            return false
        } catch {
            handleDataError(error)
            return false
        }
    }

    private func customerActionMessage(for action: AdminCustomerAction, result: AdminCustomerActionResult) -> String {
        if let message = result.message, !message.isEmpty {
            return message
        }
        switch action {
        case .close:
            if let revoked = result.sessionsRevoked {
                return "Account closed. \(revoked) sessions revoked."
            }
            return "Account closed."
        case .delete:
            if result.erasurePending == true {
                return "Customer erased. Live agent disposal is finishing and the erasure completes on the next sweep."
            }
            return "Customer erased."
        case .setFreeModels(let requestedModels):
            let models = result.freeModels ?? requestedModels
            return models.isEmpty ? "Free-model entitlement cleared." : "Free models updated: \(models.joined(separator: ", "))."
        case .setSubscription(let mutation):
            switch mutation.action {
            case .grant:
                if mutation.grantBeta, result.beta ?? true {
                    return "Subscription granted and beta access enabled."
                }
                return "Subscription granted."
            case .cancel:
                return "Subscription canceled at period end."
            case .expire:
                return "Subscription ended."
            }
        case .unsuspendAccount:
            return "Account billing hold cleared."
        default:
            return action.successMessage
        }
    }

    // MARK: - Customer creation

    /// `POST /api/admin/customers` (owner or admin, step-up). The password is
    /// write-only; the result only carries the created person and account id.
    @discardableResult
    public func createCustomer(
        email: String,
        name: String,
        password: String,
        locale: String = "en"
    ) async -> Bool {
        guard isAuthorizedAdmin, !isPreview, !isCreatingCustomer else { return false }
        let trimmedEmail = email.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedEmail.isEmpty, !trimmedName.isEmpty, !password.isEmpty else {
            errorMessage = "Enter an email, a name and a password."
            return false
        }
        isCreatingCustomer = true
        customerDirectoryMessage = nil
        createdCustomer = nil
        createdCustomerPassword = nil
        errorMessage = nil
        defer { isCreatingCustomer = false }
        do {
            let created = try await transport.createCustomer(
                email: trimmedEmail,
                name: trimmedName,
                password: password,
                locale: locale
            )
            guard isAuthorizedAdmin else { return false }
            createdCustomer = created
            createdCustomerPassword = password
            customerDirectoryMessage = "Customer created. Hand over the password out of band."
            pendingCustomerCreation = nil
            await refreshCustomers(reset: true)
            return true
        } catch let error as AdminError where error == .stepUpRequired || error == .reauthRequired {
            pendingCustomerCreation = PendingCustomerCreation(
                email: trimmedEmail,
                name: trimmedName,
                password: password,
                locale: locale
            )
            setPendingStepUp(.createCustomer, requiresReauth: error == .reauthRequired)
            return false
        } catch {
            handleDataError(error)
            return false
        }
    }

    // MARK: - Outbound admin webhook

    /// Loads `GET /api/admin/webhook` and, when an endpoint exists, its recent
    /// delivery log. Readable by owner and admin; mutations are owner-only.
    public func loadWebhook() async {
        guard isAuthorizedAdmin, !isPreview else { return }
        isLoadingWebhook = true
        errorMessage = nil
        defer { isLoadingWebhook = false }
        do {
            let answer = try await transport.fetchWebhook()
            guard isAuthorizedAdmin else { return }
            webhookEndpoint = answer.endpoint
            if let key = answer.verifyingKey, !key.isEmpty {
                webhookVerifyingKey = key
            } else if let key = answer.endpoint?.verifyingKey, !key.isEmpty {
                webhookVerifyingKey = key
            } else if answer.endpoint == nil {
                webhookVerifyingKey = nil
                webhookDeliveries = []
            }
            await loadWebhookDeliveries()
        } catch {
            handleDataError(error)
        }
    }

    public func loadWebhookDeliveries() async {
        guard isAuthorizedAdmin, !isPreview, webhookEndpoint != nil else {
            if webhookEndpoint == nil { webhookDeliveries = [] }
            return
        }
        isLoadingWebhookDeliveries = true
        defer { isLoadingWebhookDeliveries = false }
        do {
            let rows = try await transport.fetchWebhookDeliveries()
            guard isAuthorizedAdmin else { return }
            webhookDeliveries = rows
        } catch {
            handleDataError(error)
        }
    }

    @discardableResult
    public func saveWebhook(url: String, events: [String], enabled: Bool) async -> Bool {
        let draft = AdminWebhookDraft(url: url, events: events, enabled: enabled).normalized
        guard isAuthorizedAdmin, !isPreview, !isUpdatingWebhook else { return false }
        guard isOwner else {
            errorMessage = "Owner access is required to change the admin webhook."
            return false
        }
        if let problem = draft.validationMessage {
            errorMessage = problem
            return false
        }
        isUpdatingWebhook = true
        webhookStatusMessage = nil
        webhookTestResult = nil
        errorMessage = nil
        defer { isUpdatingWebhook = false }
        do {
            let answer = try await transport.saveWebhook(draft)
            guard isAuthorizedAdmin else { return false }
            applyWebhookAnswer(answer)
            pendingWebhookDraft = nil
            webhookStatusMessage = "Admin webhook saved. Review the signing secret below before leaving."
            await loadWebhookDeliveries()
            return true
        } catch let error as AdminError where error == .stepUpRequired || error == .reauthRequired {
            pendingWebhookDraft = draft
            setPendingStepUp(.webhookSave, requiresReauth: error == .reauthRequired)
            return false
        } catch {
            handleDataError(error)
            return false
        }
    }

    @discardableResult
    public func rotateWebhook() async -> Bool {
        guard isAuthorizedAdmin, !isPreview, !isUpdatingWebhook else { return false }
        guard isOwner else {
            errorMessage = "Owner access is required to rotate the admin webhook keys."
            return false
        }
        guard webhookEndpoint != nil else {
            errorMessage = "Configure the admin webhook first."
            return false
        }
        isUpdatingWebhook = true
        webhookStatusMessage = nil
        webhookTestResult = nil
        errorMessage = nil
        defer { isUpdatingWebhook = false }
        do {
            let answer = try await transport.rotateWebhook()
            guard isAuthorizedAdmin else { return false }
            applyWebhookAnswer(answer)
            webhookStatusMessage = "Signing keys rotated. The previous key verifies deliveries until its expiry."
            return true
        } catch let error as AdminError where error == .stepUpRequired || error == .reauthRequired {
            setPendingStepUp(.webhookRotate, requiresReauth: error == .reauthRequired)
            return false
        } catch {
            handleDataError(error)
            return false
        }
    }

    @discardableResult
    public func testWebhook() async -> Bool {
        guard isAuthorizedAdmin, !isPreview, !isTestingWebhook else { return false }
        guard isOwner else {
            errorMessage = "Owner access is required to send a test delivery."
            return false
        }
        guard webhookEndpoint != nil else {
            errorMessage = "Configure the admin webhook first."
            return false
        }
        isTestingWebhook = true
        webhookTestResult = nil
        webhookStatusMessage = nil
        errorMessage = nil
        defer { isTestingWebhook = false }
        do {
            let result = try await transport.testWebhook()
            guard isAuthorizedAdmin else { return false }
            webhookTestResult = result
            if result.isDelivered {
                webhookStatusMessage = "Test event delivered."
            } else if let detail = result.detail, !detail.isEmpty {
                webhookStatusMessage = "Test event failed: \(detail)"
            } else {
                webhookStatusMessage = "Test event was not delivered."
            }
            await loadWebhookDeliveries()
            return true
        } catch let error as AdminError where error == .stepUpRequired || error == .reauthRequired {
            setPendingStepUp(.webhookTest, requiresReauth: error == .reauthRequired)
            return false
        } catch {
            handleDataError(error)
            return false
        }
    }

    @discardableResult
    public func deleteWebhook() async -> Bool {
        guard isAuthorizedAdmin, !isPreview, !isUpdatingWebhook else { return false }
        guard isOwner else {
            errorMessage = "Owner access is required to remove the admin webhook."
            return false
        }
        guard webhookEndpoint != nil else {
            errorMessage = "No admin webhook is configured."
            return false
        }
        isUpdatingWebhook = true
        webhookStatusMessage = nil
        webhookTestResult = nil
        errorMessage = nil
        defer { isUpdatingWebhook = false }
        do {
            try await transport.deleteWebhook()
            guard isAuthorizedAdmin else { return false }
            webhookEndpoint = nil
            webhookVerifyingKey = nil
            webhookHMACSecret = nil
            webhookDeliveries = []
            webhookStatusMessage = "Admin webhook removed."
            return true
        } catch let error as AdminError where error == .stepUpRequired || error == .reauthRequired {
            setPendingStepUp(.webhookDelete, requiresReauth: error == .reauthRequired)
            return false
        } catch {
            handleDataError(error)
            return false
        }
    }

    private func applyWebhookAnswer(_ answer: AdminWebhookAnswer) {
        webhookEndpoint = answer.endpoint
        if let secret = answer.hmacSecret, !secret.isEmpty {
            webhookHMACSecret = secret
        } else {
            webhookHMACSecret = nil
        }
        if let key = answer.verifyingKey, !key.isEmpty {
            webhookVerifyingKey = key
        } else if let key = answer.endpoint?.verifyingKey, !key.isEmpty {
            webhookVerifyingKey = key
        } else if answer.endpoint == nil {
            webhookVerifyingKey = nil
        }
    }

    // MARK: - Staff registration invitations

    /// `GET /api/admin/invitations` (owner or admin, second factor). Pending
    /// invitations only; the mailed token is never in the answer.
    public func loadInvitations() async {
        guard isAuthorizedAdmin, !isPreview, !isLoadingInvitations else { return }
        guard let identity = verifiedIdentity, identity.role.isAdminCapable else { return }
        isLoadingInvitations = true
        defer { isLoadingInvitations = false }
        do {
            let page = try await transport.fetchInvitations()
            guard isAuthorizedAdmin else { return }
            invitations = page.invitations.filter(\.isValid)
            invitationsTruncated = page.truncated
            errorMessage = nil
        } catch {
            handleDataError(error)
        }
    }

    /// `POST /api/admin/invitations` (owner or admin, step-up, mail budget).
    @discardableResult
    public func createInvitation(email: String, name: String?) async -> Bool {
        guard isAuthorizedAdmin, !isPreview, !isPerformingInvitationAction else { return false }
        let trimmedEmail = email.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedName = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !trimmedEmail.isEmpty else {
            errorMessage = "Enter an email address to invite."
            return false
        }
        guard trimmedEmail.contains("@"), trimmedEmail.contains("."), !trimmedEmail.hasPrefix("@"), !trimmedEmail.hasSuffix("@") else {
            errorMessage = "Enter a valid email address."
            return false
        }
        isPerformingInvitationAction = true
        invitationStatusMessage = nil
        errorMessage = nil
        defer { isPerformingInvitationAction = false }
        do {
            let invitation = try await transport.createInvitation(
                email: trimmedEmail,
                name: trimmedName.isEmpty ? nil : trimmedName
            )
            guard isAuthorizedAdmin else { return false }
            let shown = invitation.email.isEmpty ? trimmedEmail : invitation.email
            invitationStatusMessage = "Invitation sent to \(shown). It stays valid for seven days."
            pendingInvitationDraft = nil
            await loadInvitations()
            return true
        } catch let error as AdminError where error == .stepUpRequired || error == .reauthRequired {
            pendingInvitationDraft = PendingInvitationDraft(email: trimmedEmail, name: trimmedName.isEmpty ? nil : trimmedName)
            setPendingStepUp(.invitationCreate, requiresReauth: error == .reauthRequired)
            return false
        } catch {
            handleDataError(error)
            return false
        }
    }

    /// `DELETE /api/admin/invitations/{id}` (owner or admin, step-up). A 404
    /// means the row is no longer pending: refresh the list.
    @discardableResult
    public func revokeInvitation(id: String) async -> Bool {
        guard isAuthorizedAdmin, !isPreview, !isPerformingInvitationAction else { return false }
        let trimmedID = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedID.isEmpty else { return false }
        isPerformingInvitationAction = true
        invitationStatusMessage = nil
        errorMessage = nil
        defer { isPerformingInvitationAction = false }
        do {
            try await transport.revokeInvitation(id: trimmedID)
            guard isAuthorizedAdmin else { return false }
            invitationStatusMessage = "Invitation revoked."
            pendingInvitationRevokeID = nil
            await loadInvitations()
            return true
        } catch let error as AdminError where error == .stepUpRequired || error == .reauthRequired {
            pendingInvitationRevokeID = trimmedID
            setPendingStepUp(.invitationRevoke, requiresReauth: error == .reauthRequired)
            return false
        } catch {
            handleDataError(error)
            return false
        }
    }

    // MARK: - Pricing Policy & Step-Up Auth

    public func updatePricingPolicy(premiumPct: Double) async {
        // The backend restricts both pricing mutations to the owner role.
        guard isAuthorizedAdmin, isOwner, !isPreview else { return }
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
                setPendingStepUp(.updatePricingPolicy, requiresReauth: error == .reauthRequired)
            } else {
                handleDataError(error)
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func applyPricing() async {
        guard isAuthorizedAdmin, isOwner, !isPreview else { return }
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
                setPendingStepUp(.applyPricing, requiresReauth: error == .reauthRequired)
            } else {
                handleDataError(error)
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// Presents the step-up sheet for the operation that hit a 403. Both
    /// `stepup_required` and `reauth_required` use the same proof: the server's
    /// `/stepup` (and `/stepup/passkey/*`) refreshes `auth_at` beside
    /// `stepped_up_at`, which is exactly what the recent-auth guard asks for.
    /// The reason is kept so the sheet can say which proof is being requested.
    private func setPendingStepUp(_ action: AdminPendingStepUpAction, requiresReauth: Bool) {
        pendingStepUpAction = action
        pendingStepUpRequiresReauth = requiresReauth
    }

    /// Completes the pending operation with one strong factor proof (TOTP code,
    /// recovery code, or the password alone on an account with no second
    /// factor) via `POST /api/auth/stepup`.
    public func completeStepUp(password: String?, code: String?, recoveryCode: String?) async {
        guard isAuthorizedAdmin, let action = pendingStepUpAction, !isCompletingStepUp else { return }
        isCompletingStepUp = true
        errorMessage = nil
        do {
            try await transport.stepUp(password: password, code: code, recoveryCode: recoveryCode)
            isCompletingStepUp = false
            pendingStepUpAction = nil
            pendingStepUpRequiresReauth = false
            await resumePendingStepUpAction(action)
        } catch {
            isCompletingStepUp = false
            handleDataError(error)
        }
    }

    /// Completes the pending operation with a passkey assertion: begin, the
    /// injected authorizer presents the assertion, finish verifies it on the
    /// gateway (never locally) and marks the session stepped up. The same
    /// pending operation then retries with the fresh proof.
    public func completeStepUpWithPasskey() async {
        guard isAuthorizedAdmin, let action = pendingStepUpAction, !isCompletingStepUp else { return }
        isCompletingStepUp = true
        errorMessage = nil
        do {
            let begin = try await transport.passkeyStepUpBegin()
            let credential = try await passkeyAuthorizer.authorize(passkeyBegin: begin)
            try await transport.passkeyStepUpFinish(challengeID: begin.challengeID, credential: credential)
            isCompletingStepUp = false
            pendingStepUpAction = nil
            pendingStepUpRequiresReauth = false
            await resumePendingStepUpAction(action)
        } catch {
            isCompletingStepUp = false
            handleDataError(error)
        }
    }

    private func resumePendingStepUpAction(_ action: AdminPendingStepUpAction) async {
        switch action {
        case .updatePricingPolicy:
            if let premium = pendingPremiumPct {
                await updatePricingPolicy(premiumPct: premium)
            }
        case .applyPricing:
            await applyPricing()
        case .customerAction:
            guard let pending = pendingCustomerAction else { return }
            pendingCustomerAction = nil
            _ = await performCustomerAction(userID: pending.userID, action: pending.action)
        case .createCustomer:
            guard let pending = pendingCustomerCreation else { return }
            pendingCustomerCreation = nil
            _ = await createCustomer(
                email: pending.email,
                name: pending.name,
                password: pending.password,
                locale: pending.locale
            )
        case .webhookSave:
            guard let draft = pendingWebhookDraft else { return }
            pendingWebhookDraft = nil
            _ = await saveWebhook(url: draft.url, events: draft.events, enabled: draft.enabled)
        case .webhookRotate:
            _ = await rotateWebhook()
        case .webhookTest:
            _ = await testWebhook()
        case .webhookDelete:
            _ = await deleteWebhook()
        case .invitationCreate:
            guard let draft = pendingInvitationDraft else { return }
            pendingInvitationDraft = nil
            _ = await createInvitation(email: draft.email, name: draft.name)
        case .invitationRevoke:
            guard let id = pendingInvitationRevokeID else { return }
            pendingInvitationRevokeID = nil
            _ = await revokeInvitation(id: id)
        }
    }

    /// Passkey-only admin sign-in: `POST /api/auth/passkeys/login/begin` gives
    /// the discoverable-credential request options, the injected authorizer
    /// presents the system assertion and `.../finish` verifies it on the
    /// gateway. This is a full second factor in one step, so no email, password
    /// or authenticator code is involved.
    public func signInWithPasskey() async {
        guard !isSubmittingAuth else { return }
        isSubmittingAuth = true
        errorMessage = nil
        defer { isSubmittingAuth = false }
        do {
            let begin = try await transport.passkeyLoginBegin()
            let credential = try await passkeyAuthorizer.authorize(passkeyBegin: begin)
            _ = try await transport.passkeyLoginFinish(challengeID: begin.challengeID, credential: credential)
            await verifySessionAndActivate(isRestore: false)
        } catch let error as AdminError {
            errorMessage = error.errorDescription
        } catch {
            errorMessage = error.localizedDescription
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
                    try await handleWebSocketFrame(frame)
                }
                await link.close()
                if socketGeneration == generation {
                    activeSocketLink = nil
                }
            } catch is CancellationError {
                if socketGeneration == generation {
                    activeSocketLink = nil
                }
                return
            } catch let error as AdminError {
                if socketGeneration == generation {
                    activeSocketLink = nil
                }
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
                if socketGeneration == generation {
                    activeSocketLink = nil
                }
                let delay = reconnectDelays[min(attempt, reconnectDelays.count - 1)]
                attempt += 1
                socketState = .reconnecting
                try? await Task.sleep(for: delay)
            }
        }
    }

    private func handleWebSocketFrame(_ frame: AdminWebSocketFrame) async throws {
        switch frame {
        case .subscribed(let channel):
            if channel == "admin" {
                socketState = .connected
                // Subscriptions have no replay. Pull the gap after every
                // successful (re)subscribe; mergeEvents deduplicates against
                // events already delivered over HTTP or the socket.
                await catchUpAfterGap(notifyNew: true)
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
            // Leaving the receive loop triggers the normal backoff + catch-up
            // path instead of waiting forever on a rejected subscription.
            throw mapped
        case .ignored:
            break
        }
    }

    private func catchUpAfterGap(notifyNew: Bool) async {
        let sinceID = sessionStore.maxSeenEventID()
        if let missed = try? await transport.fetchEvents(sinceID: sinceID, limit: 100) {
            guard isAuthorizedAdmin else { return }
            mergeEvents(missed, notifyNew: notifyNew)
        }
        guard isAuthorizedAdmin else { return }
        if let refreshedPulse = try? await transport.fetchPulse(window: selectedWindow) {
            guard isAuthorizedAdmin else { return }
            pulse = refreshedPulse
            lastUpdatedAt = Date()
        }
    }

    /// Registers this iPhone's APNs token against the current admin session so
    /// the server can push every sale/deposit while the app is suspended.
    /// Failures stay quiet: a later foreground or admin sign-in retries.
    @discardableResult
    public func registerPushDevice(token: String, environment: String, deviceName: String?) async -> Bool {
        guard isAuthorizedAdmin, sessionStore.loadCredentials() != nil else { return false }
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        do {
            try await transport.registerPushDevice(
                token: trimmed,
                environment: environment,
                deviceName: deviceName
            )
            return true
        } catch {
            return false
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
            let batch = Array(unseen.prefix(Self.maxNotificationsPerBackgroundWake))

            for event in batch {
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
                // Acknowledge only events actually delivered this wake. A backlog beyond
                // the per-wake cap stays unseen and is delivered on subsequent wakes.
                sessionStore.recordSeenEventID(event.id)
            }
            if unseen.count <= batch.count {
                // Everything in the response was delivered or was already seen by WS.
                sessionStore.advanceMaxSeenEventID(maxID)
            }
            if isAuthorizedAdmin {
                mergeEvents(batch, notifyNew: false)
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
