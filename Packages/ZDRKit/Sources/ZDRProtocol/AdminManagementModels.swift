import Foundation

// MARK: - Customer detail (GET /api/admin/customers/{id})

/// Tolerant projection of the v7.123 operator customer detail. The server
/// returns many additive blocks; the console decodes the fields it renders
/// and ignores the rest so new server fields never break the app.
public struct AdminCustomerDetail: Codable, Sendable, Equatable {
    public let person: AdminCustomerPerson
    public let account: AdminCustomerAccountDetail?
    public let mfa: AdminCustomerMFA
    public let keys: AdminCustomerKeysSummary
    public let usage30d: AdminCustomerUsage

    public init(
        person: AdminCustomerPerson = AdminCustomerPerson(),
        account: AdminCustomerAccountDetail? = nil,
        mfa: AdminCustomerMFA = AdminCustomerMFA(),
        keys: AdminCustomerKeysSummary = AdminCustomerKeysSummary(),
        usage30d: AdminCustomerUsage = AdminCustomerUsage()
    ) {
        self.person = person
        self.account = account
        self.mfa = mfa
        self.keys = keys
        self.usage30d = usage30d
    }

    private enum CodingKeys: String, CodingKey {
        case person, account, mfa, keys
        case usage30d = "usage_30d"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        person = (try? c.decodeIfPresent(AdminCustomerPerson.self, forKey: .person)) ?? AdminCustomerPerson()
        account = try? c.decodeIfPresent(AdminCustomerAccountDetail.self, forKey: .account)
        mfa = (try? c.decodeIfPresent(AdminCustomerMFA.self, forKey: .mfa)) ?? AdminCustomerMFA()
        keys = (try? c.decodeIfPresent(AdminCustomerKeysSummary.self, forKey: .keys)) ?? AdminCustomerKeysSummary()
        usage30d = (try? c.decodeIfPresent(AdminCustomerUsage.self, forKey: .usage30d)) ?? AdminCustomerUsage()
    }
}

public struct AdminCustomerPerson: Codable, Sendable, Equatable {
    public let id: String
    public let email: String
    public let name: String
    public let staffRole: String
    public let status: String
    public let emailVerified: Bool
    public let createdAt: String
    public let lastSeenAt: String?

    public init(
        id: String = "",
        email: String = "",
        name: String = "",
        staffRole: String = "user",
        status: String = "active",
        emailVerified: Bool = false,
        createdAt: String = "",
        lastSeenAt: String? = nil
    ) {
        self.id = id
        self.email = email
        self.name = name
        self.staffRole = staffRole
        self.status = status
        self.emailVerified = emailVerified
        self.createdAt = createdAt
        self.lastSeenAt = lastSeenAt
    }

    private enum CodingKeys: String, CodingKey {
        case id, email, name, status
        case staffRole = "staff_role"
        case emailVerified = "email_verified"
        case createdAt = "created_at"
        case lastSeenAt = "last_seen_at"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decodeIfPresent(String.self, forKey: .id)) ?? ""
        email = (try? c.decodeIfPresent(String.self, forKey: .email)) ?? ""
        name = (try? c.decodeIfPresent(String.self, forKey: .name)) ?? ""
        staffRole = (try? c.decodeIfPresent(String.self, forKey: .staffRole)) ?? "user"
        status = (try? c.decodeIfPresent(String.self, forKey: .status)) ?? "active"
        emailVerified = (try? c.decodeIfPresent(Bool.self, forKey: .emailVerified)) ?? false
        createdAt = (try? c.decodeIfPresent(String.self, forKey: .createdAt)) ?? ""
        lastSeenAt = try? c.decodeIfPresent(String.self, forKey: .lastSeenAt)
    }
}

public struct AdminCustomerMFA: Codable, Sendable, Equatable {
    public let totp: Bool
    public let passkeys: Int

    public init(totp: Bool = false, passkeys: Int = 0) {
        self.totp = totp
        self.passkeys = passkeys
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        totp = (try? c.decodeIfPresent(Bool.self, forKey: .totp)) ?? false
        passkeys = (try? c.decodeIfPresent(Int.self, forKey: .passkeys)) ?? 0
    }
}

public struct AdminCustomerWallet: Codable, Sendable, Equatable {
    public let balanceEur: Double
    public let holdsEur: Double

    public init(balanceEur: Double = 0, holdsEur: Double = 0) {
        self.balanceEur = balanceEur
        self.holdsEur = holdsEur
    }

    private enum CodingKeys: String, CodingKey {
        case balanceEur = "balance_eur"
        case holdsEur = "holds_eur"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        balanceEur = Self.decodeDouble(c, .balanceEur) ?? 0
        holdsEur = Self.decodeDouble(c, .holdsEur) ?? 0
    }
}

public struct AdminCustomerLimits: Codable, Sendable, Equatable {
    public let concurrency: Int64?
    public let rpm: Int64?
    public let dailyCapNano: Int64?
    public let monthlyCapNano: Int64?

    public init(concurrency: Int64? = nil, rpm: Int64? = nil, dailyCapNano: Int64? = nil, monthlyCapNano: Int64? = nil) {
        self.concurrency = concurrency
        self.rpm = rpm
        self.dailyCapNano = dailyCapNano
        self.monthlyCapNano = monthlyCapNano
    }

    private enum CodingKeys: String, CodingKey {
        case concurrency, rpm
        case dailyCapNano = "daily_cap_nano"
        case monthlyCapNano = "monthly_cap_nano"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        concurrency = (try? c.decodeIfPresent(Int64.self, forKey: .concurrency)) ?? nil
        rpm = (try? c.decodeIfPresent(Int64.self, forKey: .rpm)) ?? nil
        dailyCapNano = (try? c.decodeIfPresent(Int64.self, forKey: .dailyCapNano)) ?? nil
        monthlyCapNano = (try? c.decodeIfPresent(Int64.self, forKey: .monthlyCapNano)) ?? nil
    }
}

public struct AdminCustomerSubscription: Codable, Sendable, Equatable {
    public let id: String
    public let planCode: String
    public let priceEUR: String?
    public let status: String
    public let periodStart: String?
    public let periodEnd: String?
    public let cancelAtPeriodEnd: Bool
    public let creditAllowanceEUR: String?

    public init(
        id: String = "",
        planCode: String = "",
        priceEUR: String? = nil,
        status: String = "",
        periodStart: String? = nil,
        periodEnd: String? = nil,
        cancelAtPeriodEnd: Bool = false,
        creditAllowanceEUR: String? = nil
    ) {
        self.id = id
        self.planCode = planCode
        self.priceEUR = priceEUR
        self.status = status
        self.periodStart = periodStart
        self.periodEnd = periodEnd
        self.cancelAtPeriodEnd = cancelAtPeriodEnd
        self.creditAllowanceEUR = creditAllowanceEUR
    }

    private enum CodingKeys: String, CodingKey {
        case id, status
        case planCode = "plan_code"
        case priceEUR = "price_eur"
        case periodStart = "period_start"
        case periodEnd = "period_end"
        case cancelAtPeriodEnd = "cancel_at_period_end"
        case creditAllowanceEUR = "credit_allowance_eur"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decodeIfPresent(String.self, forKey: .id)) ?? ""
        planCode = (try? c.decodeIfPresent(String.self, forKey: .planCode)) ?? ""
        priceEUR = decodeLenientString(c, .priceEUR)
        status = (try? c.decodeIfPresent(String.self, forKey: .status)) ?? ""
        periodStart = try? c.decodeIfPresent(String.self, forKey: .periodStart)
        periodEnd = try? c.decodeIfPresent(String.self, forKey: .periodEnd)
        cancelAtPeriodEnd = (try? c.decodeIfPresent(Bool.self, forKey: .cancelAtPeriodEnd)) ?? false
        creditAllowanceEUR = decodeLenientString(c, .creditAllowanceEUR)
    }
}

public struct AdminCustomerAccountDetail: Codable, Sendable, Equatable {
    public let id: String
    public let name: String
    public let kind: String
    public let accountStatus: String
    public let billingSuspended: Bool
    public let disputedPayments: Int
    public let wallet: AdminCustomerWallet
    public let limits: AdminCustomerLimits
    public let freeModels: [String]
    public let subscription: AdminCustomerSubscription?

    public init(
        id: String = "",
        name: String = "",
        kind: String = "",
        accountStatus: String = "",
        billingSuspended: Bool = false,
        disputedPayments: Int = 0,
        wallet: AdminCustomerWallet = AdminCustomerWallet(),
        limits: AdminCustomerLimits = AdminCustomerLimits(),
        freeModels: [String] = [],
        subscription: AdminCustomerSubscription? = nil
    ) {
        self.id = id
        self.name = name
        self.kind = kind
        self.accountStatus = accountStatus
        self.billingSuspended = billingSuspended
        self.disputedPayments = disputedPayments
        self.wallet = wallet
        self.limits = limits
        self.freeModels = freeModels
        self.subscription = subscription
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, kind, wallet, limits, subscription
        case accountStatus = "account_status"
        case billingSuspended = "billing_suspended"
        case disputedPayments = "disputed_payments"
        case freeModels = "free_models"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decodeIfPresent(String.self, forKey: .id)) ?? ""
        name = (try? c.decodeIfPresent(String.self, forKey: .name)) ?? ""
        kind = (try? c.decodeIfPresent(String.self, forKey: .kind)) ?? ""
        accountStatus = (try? c.decodeIfPresent(String.self, forKey: .accountStatus)) ?? ""
        billingSuspended = (try? c.decodeIfPresent(Bool.self, forKey: .billingSuspended)) ?? false
        disputedPayments = (try? c.decodeIfPresent(Int.self, forKey: .disputedPayments)) ?? 0
        wallet = (try? c.decodeIfPresent(AdminCustomerWallet.self, forKey: .wallet)) ?? AdminCustomerWallet()
        limits = (try? c.decodeIfPresent(AdminCustomerLimits.self, forKey: .limits)) ?? AdminCustomerLimits()
        freeModels = (try? c.decodeIfPresent([String].self, forKey: .freeModels)) ?? []
        subscription = try? c.decodeIfPresent(AdminCustomerSubscription.self, forKey: .subscription)
    }
}

public struct AdminCustomerKeysSummary: Codable, Sendable, Equatable {
    public let total: Int
    public let active: Int
    public let revoked: Int

    public init(total: Int = 0, active: Int = 0, revoked: Int = 0) {
        self.total = total
        self.active = active
        self.revoked = revoked
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        total = (try? c.decodeIfPresent(Int.self, forKey: .total)) ?? 0
        active = (try? c.decodeIfPresent(Int.self, forKey: .active)) ?? 0
        revoked = (try? c.decodeIfPresent(Int.self, forKey: .revoked)) ?? 0
    }
}

public struct AdminCustomerUsage: Codable, Sendable, Equatable {
    public let requests: Int64
    public let spendEur: Double
    public let inTokens: Int64
    public let outTokens: Int64

    public init(requests: Int64 = 0, spendEur: Double = 0, inTokens: Int64 = 0, outTokens: Int64 = 0) {
        self.requests = requests
        self.spendEur = spendEur
        self.inTokens = inTokens
        self.outTokens = outTokens
    }

    private enum CodingKeys: String, CodingKey {
        case requests
        case spendEur = "spend_eur"
        case inTokens = "in_tokens"
        case outTokens = "out_tokens"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        requests = Self.decodeInt64(c, .requests) ?? 0
        spendEur = Self.decodeDouble(c, .spendEur) ?? 0
        inTokens = Self.decodeInt64(c, .inTokens) ?? 0
        outTokens = Self.decodeInt64(c, .outTokens) ?? 0
    }
}

// MARK: - Operator actions

/// One audited customer management mutation. Paths, methods and bodies mirror
/// `gateway/internal/admin/customer_management.go`, `customers.go` and
/// `customer_delete.go` from backend v7.123.0.
public enum AdminCustomerAction: Sendable, Equatable {
    case suspend(reason: String)
    case unsuspend
    case logoutAll
    case resendVerification
    case verify(reason: String)
    case resetFactors(reason: String, acknowledgeNoNotice: Bool)
    case setRole(role: String)
    case setLimits(concurrency: Int64?, rpm: Int64?, dailyCapNano: Int64?, monthlyCapNano: Int64?)
    case unsuspendAccount(reason: String, accountID: String?)
    case close(confirm: String, reason: String, closeWithCredit: Bool)
    case delete(confirm: String, reason: String, closeWithCredit: Bool)
    case setFreeModels(models: [String])
    case setSubscription(AdminSubscriptionMutation)

    /// Whether the route is restricted to the owner role (the server returns
    /// 403 for anybody else). Admin-capable roles may send the remaining ones.
    public var requiresOwner: Bool {
        switch self {
        case .setRole, .setFreeModels, .setSubscription:
            return true
        default:
            return false
        }
    }

    /// Whether the route is behind the server's step-up guard. When the server
    /// answers `stepup_required` the console asks for a fresh proof and retries
    /// this exact action.
    public var requiresStepUp: Bool {
        switch self {
        case .verify, .resetFactors, .setRole, .unsuspendAccount, .close, .delete, .setFreeModels, .setSubscription:
            return true
        case .suspend, .unsuspend, .logoutAll, .resendVerification, .setLimits:
            return false
        }
    }

    /// Whether the server accepts the caller's own account as the target. Only
    /// the verification email re-send is allowed on oneself; every other
    /// customer mutation refuses the self target.
    public var allowsSelfTarget: Bool {
        switch self {
        case .resendVerification: return true
        default: return false
        }
    }

    public var method: String {
        switch self {
        case .suspend, .unsuspend, .logoutAll, .resendVerification, .verify, .resetFactors, .unsuspendAccount, .close:
            return "POST"
        case .setRole:
            return "PATCH"
        case .setLimits, .setFreeModels, .setSubscription:
            return "PUT"
        case .delete:
            return "DELETE"
        }
    }

    public func path(userID: String) -> String {
        let encoded = userID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? userID
        switch self {
        case .suspend: return "/api/admin/customers/\(encoded)/suspend"
        case .unsuspend: return "/api/admin/customers/\(encoded)/unsuspend"
        case .logoutAll: return "/api/admin/customers/\(encoded)/logout-all"
        case .resendVerification: return "/api/admin/customers/\(encoded)/resend-verification"
        case .verify: return "/api/admin/customers/\(encoded)/verify"
        case .resetFactors: return "/api/admin/customers/\(encoded)/reset-factors"
        case .setRole: return "/api/admin/customers/\(encoded)/role"
        case .setLimits: return "/api/admin/customers/\(encoded)/limits"
        case .unsuspendAccount: return "/api/admin/customers/\(encoded)/unsuspend-account"
        case .close: return "/api/admin/customers/\(encoded)/close"
        case .delete: return "/api/admin/customers/\(encoded)"
        case .setFreeModels: return "/api/admin/customers/\(encoded)/free-models"
        case .setSubscription: return "/api/admin/customers/\(encoded)/subscription"
        }
    }

    public func body() throws -> Data? {
        switch self {
        case .unsuspend, .logoutAll, .resendVerification:
            return nil
        case .suspend(let reason), .verify(let reason):
            return try JSONEncoder().encode(["reason": reason])
        case .resetFactors(let reason, let acknowledge):
            return try JSONSerialization.data(withJSONObject: [
                "reason": reason,
                "acknowledge_no_notice": acknowledge
            ], options: [.sortedKeys])
        case .setRole(let role):
            return try JSONEncoder().encode(["role": role])
        case .setLimits(let concurrency, let rpm, let daily, let monthly):
            // PUT replaces every field and an explicit null clears one. Send
            // every key so the request reads the same as the server contract.
            var object: [String: Any] = [:]
            if let concurrency { object["concurrency"] = concurrency } else { object["concurrency"] = NSNull() }
            if let rpm { object["rpm"] = rpm } else { object["rpm"] = NSNull() }
            if let daily { object["daily_cap_nano"] = daily } else { object["daily_cap_nano"] = NSNull() }
            if let monthly { object["monthly_cap_nano"] = monthly } else { object["monthly_cap_nano"] = NSNull() }
            return try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        case .unsuspendAccount(let reason, let accountID):
            var object: [String: Any] = ["reason": reason]
            if let accountID, !accountID.isEmpty { object["account_id"] = accountID }
            return try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        case .close(let confirm, let reason, let closeWithCredit),
             .delete(let confirm, let reason, let closeWithCredit):
            return try JSONSerialization.data(withJSONObject: [
                "confirm": confirm,
                "reason": reason,
                "close_with_credit": closeWithCredit
            ], options: [.sortedKeys])
        case .setFreeModels(let models):
            return try JSONSerialization.data(withJSONObject: ["models": models], options: [.sortedKeys])
        case .setSubscription(let mutation):
            return try mutation.body()
        }
    }

    public var successMessage: String {
        switch self {
        case .suspend: return "Customer suspended."
        case .unsuspend: return "Customer reactivated."
        case .logoutAll: return "All customer sessions were revoked."
        case .resendVerification: return "Verification email queued."
        case .verify: return "Email marked verified."
        case .resetFactors: return "Second factors reset."
        case .setRole: return "Staff role updated."
        case .setLimits: return "Account limits updated."
        case .unsuspendAccount: return "Account billing hold cleared."
        case .close: return "Account closed."
        case .delete: return "Customer erased."
        case .setFreeModels: return "Free models updated."
        case .setSubscription: return "Subscription updated."
        }
    }
}

/// Body of `PUT /api/admin/customers/{id}/subscription` (owner and step-up).
/// `grant` takes a plan and either `months` (1 to 12, the server derives the
/// period) or an explicit RFC3339 `period_start` and `period_end` pair.
/// `cancel` ends the live subscription at its period end; `expire` ends it now.
public struct AdminSubscriptionMutation: Sendable, Equatable {
    public enum Action: String, Sendable, Equatable, CaseIterable {
        case grant
        case cancel
        case expire
    }

    public let action: Action
    public let accountID: String?
    public let planCode: String?
    public let months: Int?
    public let grantBeta: Bool
    public let note: String?
    public let periodStart: String?
    public let periodEnd: String?

    public init(
        action: Action,
        accountID: String? = nil,
        planCode: String? = nil,
        months: Int? = nil,
        grantBeta: Bool = false,
        note: String? = nil,
        periodStart: String? = nil,
        periodEnd: String? = nil
    ) {
        self.action = action
        self.accountID = accountID
        self.planCode = planCode
        self.months = months
        self.grantBeta = grantBeta
        self.note = note
        self.periodStart = periodStart
        self.periodEnd = periodEnd
    }

    public func body() throws -> Data {
        var object: [String: Any] = ["action": action.rawValue]
        if let accountID, !accountID.isEmpty { object["account_id"] = accountID }
        if let note = note?.trimmingCharacters(in: .whitespacesAndNewlines), !note.isEmpty {
            object["note"] = note
        }
        switch action {
        case .grant:
            let plan = planCode?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
            object["plan_code"] = plan
            object["grant_beta"] = grantBeta
            let start = periodStart?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let end = periodEnd?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !start.isEmpty || !end.isEmpty {
                object["period_start"] = start
                object["period_end"] = end
            } else {
                object["months"] = months ?? 1
            }
        case .cancel, .expire:
            // `grant_beta` is only accepted for a grant; the server refuses it
            // beside any other action with 400 invalid_grant_beta.
            break
        }
        return try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    }
}

public struct AdminCustomerActionResult: Codable, Sendable, Equatable {
    public let notice: String?
    public let resetURL: String?
    public let message: String?
    public let accountID: String?
    public let sessionsRevoked: Int?
    public let creditNano: Int64?
    public let mailQueued: Bool?
    public let deleted: Bool?
    public let erasurePending: Bool?
    public let agentStates: [String]?
    public let freeModels: [String]?
    public let subscription: AdminCustomerSubscription?
    public let beta: Bool?
    public let status: String?

    public init(
        notice: String? = nil,
        resetURL: String? = nil,
        message: String? = nil,
        accountID: String? = nil,
        sessionsRevoked: Int? = nil,
        creditNano: Int64? = nil,
        mailQueued: Bool? = nil,
        deleted: Bool? = nil,
        erasurePending: Bool? = nil,
        agentStates: [String]? = nil,
        freeModels: [String]? = nil,
        subscription: AdminCustomerSubscription? = nil,
        beta: Bool? = nil,
        status: String? = nil
    ) {
        self.notice = notice
        self.resetURL = resetURL
        self.message = message
        self.accountID = accountID
        self.sessionsRevoked = sessionsRevoked
        self.creditNano = creditNano
        self.mailQueued = mailQueued
        self.deleted = deleted
        self.erasurePending = erasurePending
        self.agentStates = agentStates
        self.freeModels = freeModels
        self.subscription = subscription
        self.beta = beta
        self.status = status
    }

    private enum CodingKeys: String, CodingKey {
        case notice, message, deleted, beta, status, subscription
        case resetURL = "reset_url"
        case accountID = "account_id"
        case sessionsRevoked = "sessions_revoked"
        case creditNano = "credit_nano"
        case mailQueued = "mail_queued"
        case erasurePending = "erasure_pending"
        case agentStates = "agent_states"
        case freeModels = "free_models"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        notice = try? c.decodeIfPresent(String.self, forKey: .notice)
        resetURL = try? c.decodeIfPresent(String.self, forKey: .resetURL)
        message = try? c.decodeIfPresent(String.self, forKey: .message)
        accountID = try? c.decodeIfPresent(String.self, forKey: .accountID)
        sessionsRevoked = try? c.decodeIfPresent(Int.self, forKey: .sessionsRevoked)
        creditNano = try? c.decodeIfPresent(Int64.self, forKey: .creditNano)
        mailQueued = try? c.decodeIfPresent(Bool.self, forKey: .mailQueued)
        deleted = try? c.decodeIfPresent(Bool.self, forKey: .deleted)
        erasurePending = try? c.decodeIfPresent(Bool.self, forKey: .erasurePending)
        agentStates = try? c.decodeIfPresent([String].self, forKey: .agentStates)
        freeModels = try? c.decodeIfPresent([String].self, forKey: .freeModels)
        subscription = try? c.decodeIfPresent(AdminCustomerSubscription.self, forKey: .subscription)
        beta = try? c.decodeIfPresent(Bool.self, forKey: .beta)
        status = try? c.decodeIfPresent(String.self, forKey: .status)
    }
}

// MARK: - Customer creation, invitations & action availability

/// `POST /api/admin/customers` answer: the new person and the personal account
/// id. The password is write-only and never returned.
public struct AdminCustomerCreated: Codable, Sendable, Equatable {
    public let person: AdminCustomerPerson
    public let accountID: String

    public init(person: AdminCustomerPerson = AdminCustomerPerson(), accountID: String = "") {
        self.person = person
        self.accountID = accountID
    }

    private enum CodingKeys: String, CodingKey {
        case person
        case accountID = "account_id"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        person = (try? c.decodeIfPresent(AdminCustomerPerson.self, forKey: .person)) ?? AdminCustomerPerson()
        accountID = (try? c.decodeIfPresent(String.self, forKey: .accountID)) ?? ""
    }
}

/// A pending staff registration invitation (`GET /api/admin/invitations`). The
/// token never appears here: it left in the mailed link.
public struct AdminInvitation: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let email: String
    public let name: String
    public let createdAt: String
    public let expiresAt: String

    public init(
        id: String = "",
        email: String = "",
        name: String = "",
        createdAt: String = "",
        expiresAt: String = ""
    ) {
        self.id = id
        self.email = email
        self.name = name
        self.createdAt = createdAt
        self.expiresAt = expiresAt
    }

    private enum CodingKeys: String, CodingKey {
        case id, email, name
        case createdAt = "created_at"
        case expiresAt = "expires_at"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decodeIfPresent(String.self, forKey: .id)) ?? ""
        email = (try? c.decodeIfPresent(String.self, forKey: .email)) ?? ""
        name = (try? c.decodeIfPresent(String.self, forKey: .name)) ?? ""
        createdAt = (try? c.decodeIfPresent(String.self, forKey: .createdAt)) ?? ""
        expiresAt = (try? c.decodeIfPresent(String.self, forKey: .expiresAt)) ?? ""
    }

    public var isValid: Bool { !id.isEmpty && !email.isEmpty }
}

public struct AdminInvitationPage: Codable, Sendable, Equatable {
    public let invitations: [AdminInvitation]
    public let truncated: Bool

    public init(invitations: [AdminInvitation] = [], truncated: Bool = false) {
        self.invitations = invitations
        self.truncated = truncated
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        invitations = (try? c.decodeIfPresent([AdminInvitation].self, forKey: .invitations)) ?? []
        truncated = (try? c.decodeIfPresent(Bool.self, forKey: .truncated)) ?? false
    }
}

/// Client-side mirror of the server's route guards and the web panel's action
/// visibility rules. The console only exposes the actions the signed-in role
/// may actually perform on this target, so an admin is never offered an
/// owner-only route and an operator is not offered `logout-all` on themselves.
public struct AdminCustomerActionPermissions: Sendable, Equatable {
    public let viewerRole: AdminRole
    public let isSelfTarget: Bool
    public let targetStaffRole: String
    public let status: String
    public let emailVerified: Bool
    public let hasSecondFactors: Bool
    public let hasAccount: Bool
    public let accountSuspended: Bool

    public init(role: AdminRole, viewerUserID: String, detail: AdminCustomerDetail) {
        viewerRole = role
        isSelfTarget = !viewerUserID.isEmpty && viewerUserID == detail.person.id
        targetStaffRole = detail.person.staffRole
        status = detail.person.status.lowercased()
        emailVerified = detail.person.emailVerified
        hasSecondFactors = detail.mfa.totp || detail.mfa.passkeys > 0
        hasAccount = detail.account != nil
        accountSuspended = detail.account.map { $0.billingSuspended || $0.accountStatus.lowercased() == "suspended" } ?? false
    }

    public init(
        viewerRole: AdminRole,
        isSelfTarget: Bool,
        targetStaffRole: String,
        status: String,
        emailVerified: Bool,
        hasSecondFactors: Bool,
        hasAccount: Bool,
        accountSuspended: Bool
    ) {
        self.viewerRole = viewerRole
        self.isSelfTarget = isSelfTarget
        self.targetStaffRole = targetStaffRole
        self.status = status.lowercased()
        self.emailVerified = emailVerified
        self.hasSecondFactors = hasSecondFactors
        self.hasAccount = hasAccount
        self.accountSuspended = accountSuspended
    }

    public var isOwner: Bool { viewerRole == .owner }
    public var isManage: Bool { viewerRole.isAdminCapable }
    public var isDeleted: Bool { status == "deleted" }
    public var isActive: Bool { status == "active" }
    public var isSuspended: Bool { status == "suspended" }
    public var isTargetStaff: Bool { targetStaffRole.lowercased() != "user" }
    /// Non-owner admins may act on customers only, and nobody acts on
    /// themselves; the owner may act on other staff accounts too.
    public var mayActOnTarget: Bool { !isSelfTarget && (isOwner || !isTargetStaff) }

    public var canSuspend: Bool { isManage && mayActOnTarget && !isDeleted && isActive }
    public var canUnsuspend: Bool { isManage && mayActOnTarget && !isDeleted && isSuspended }
    public var canSignOutEverywhere: Bool { isManage && mayActOnTarget && !isDeleted }
    public var canResendVerification: Bool { isManage && !isDeleted && isActive && !emailVerified }
    public var canVerifyEmail: Bool { isManage && mayActOnTarget && !isDeleted && !emailVerified }
    public var canResetSecondFactors: Bool { isManage && mayActOnTarget && !isDeleted && hasSecondFactors }
    public var canChangeStaffRole: Bool { isOwner && !isSelfTarget && !isDeleted }
    public var canEditLimits: Bool { isManage && mayActOnTarget && !isDeleted && hasAccount }
    public var canEditFreeModels: Bool { isOwner && !isDeleted && hasAccount }
    public var canManageSubscription: Bool { isOwner && !isDeleted && hasAccount }
    public var canCloseAccount: Bool { isManage && mayActOnTarget && !isDeleted && hasAccount && isActive }
    public var canUnsuspendBilling: Bool { isManage && mayActOnTarget && !isDeleted && hasAccount && accountSuspended }
    /// The server refuses to erase any staff account; the target must be a
    /// customer and not the caller.
    public var canDeleteCustomer: Bool { isManage && !isSelfTarget && !isTargetStaff }
    public var canCreateCustomer: Bool { isManage }
    public var canManageInvitations: Bool { isManage }
    public var canReadWebhook: Bool { isManage }
    public var canWriteWebhook: Bool { isOwner }
}

// MARK: - Limits input

/// String-level editor state for `PUT /api/admin/customers/{id}/limits`.
/// Concurrency and rpm are whole counts; the two caps are decimal EUR amounts
/// converted to whole nano-euros without floating point drift. An empty field
/// or a zero cap clears the override (the server takes null or 0 as clear).
public struct AdminCustomerLimitsDraft: Sendable, Equatable {
    public static let maxConcurrency: Int64 = 10_000
    public static let maxRPM: Int64 = 10_000_000
    public static let maxCapNano: Int64 = 100_000 * 1_000_000_000
    public static let nanoPerEuro: Int64 = 1_000_000_000

    public var concurrency: String
    public var rpm: String
    public var dailyCap: String
    public var monthlyCap: String

    public init(concurrency: String = "", rpm: String = "", dailyCap: String = "", monthlyCap: String = "") {
        self.concurrency = concurrency
        self.rpm = rpm
        self.dailyCap = dailyCap
        self.monthlyCap = monthlyCap
    }

    public init(limits: AdminCustomerLimits) {
        concurrency = limits.concurrency.map(String.init) ?? ""
        rpm = limits.rpm.map(String.init) ?? ""
        dailyCap = Self.euroText(fromNano: limits.dailyCapNano)
        monthlyCap = Self.euroText(fromNano: limits.monthlyCapNano)
    }

    public enum ValidationError: Error, LocalizedError, Sendable, Equatable {
        case invalidConcurrency
        case invalidRPM
        case invalidDailyCap
        case invalidMonthlyCap

        public var errorDescription: String? {
            switch self {
            case .invalidConcurrency:
                return "Concurrency must be a whole number from 1 to 10000."
            case .invalidRPM:
                return "Rate limit must be a whole number from 1 to 10000000 rpm."
            case .invalidDailyCap:
                return "Daily cap must be a euro amount from 0.000000001 to 100000, at most 9 decimals."
            case .invalidMonthlyCap:
                return "Monthly cap must be a euro amount from 0.000000001 to 100000, at most 9 decimals."
            }
        }
    }

    /// Builds the PUT action. Throws the first invalid field's error.
    public func buildAction() throws -> AdminCustomerAction {
        let c = try Self.wholeNumber(concurrency, max: Self.maxConcurrency, error: .invalidConcurrency)
        let r = try Self.wholeNumber(rpm, max: Self.maxRPM, error: .invalidRPM)
        let d = try Self.nano(fromEuroText: dailyCap, error: .invalidDailyCap)
        let m = try Self.nano(fromEuroText: monthlyCap, error: .invalidMonthlyCap)
        return .setLimits(concurrency: c, rpm: r, dailyCapNano: d, monthlyCapNano: m)
    }

    public func validationMessage() -> String? {
        do {
            _ = try buildAction()
            return nil
        } catch let error as ValidationError {
            return error.errorDescription
        } catch {
            return error.localizedDescription
        }
    }

    /// Parses a whole count or an empty string. An empty field clears the
    /// override; a zero is refused (the server accepts 1 as the smallest).
    public static func wholeNumber(_ text: String, max: Int64, error: ValidationError) throws -> Int64? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        guard trimmed.allSatisfy({ $0.isASCII && $0.isNumber }), let value = Int64(trimmed),
              value >= 1, value <= max else {
            throw error
        }
        return value
    }

    /// Converts a decimal EUR amount (up to 9 decimals, comma or dot) to whole
    /// nano-euros. Empty or zero clears the cap; anything above 100000 EUR or
    /// with more than 9 decimals is refused.
    public static func nano(fromEuroText text: String, error: ValidationError) throws -> Int64? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: ",", with: ".")
        guard !trimmed.isEmpty else { return nil }
        let parts = trimmed.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 1 || parts.count == 2, let wholePart = parts.first, !wholePart.isEmpty else { throw error }
        guard wholePart.allSatisfy({ $0.isASCII && $0.isNumber }) else { throw error }
        var fraction = ""
        if parts.count == 2 {
            fraction = String(parts[1])
            guard !fraction.isEmpty, fraction.count <= 9,
                  fraction.allSatisfy({ $0.isASCII && $0.isNumber }) else { throw error }
        }
        guard let whole = Int64(wholePart), whole <= maxCapNano / nanoPerEuro else { throw error }
        let padded = fraction.padding(toLength: 9, withPad: "0", startingAt: 0)
        let fractional = Int64(padded) ?? 0
        let wholeNano = whole * nanoPerEuro
        guard wholeNano <= maxCapNano - fractional else { throw error }
        let total = wholeNano + fractional
        return total == 0 ? nil : total
    }

    /// Formats a positive nano-euro cap as a plain EUR decimal without
    /// rounding: trailing zeros are trimmed and a zero cap reads as empty.
    public static func euroText(fromNano nano: Int64?) -> String {
        guard let nano, nano > 0 else { return "" }
        let whole = nano / nanoPerEuro
        let fraction = nano % nanoPerEuro
        guard fraction > 0 else { return String(whole) }
        var digits = String(fraction)
        digits = String(repeating: "0", count: 9 - digits.count) + digits
        while digits.hasSuffix("0") { digits.removeLast() }
        return "\(whole).\(digits)"
    }
}

// MARK: - Flexible decoding helpers

private extension AdminCustomerWallet {
    private static func decodeDouble(_ c: KeyedDecodingContainer<CodingKeys>, _ key: CodingKeys) -> Double? {
        if let value = try? c.decodeIfPresent(Double.self, forKey: key) { return value.isFinite ? value : nil }
        if let text = try? c.decodeIfPresent(String.self, forKey: key) { return Double(text) }
        return nil
    }
}

private extension AdminCustomerUsage {
    private static func decodeDouble(_ c: KeyedDecodingContainer<CodingKeys>, _ key: CodingKeys) -> Double? {
        if let value = try? c.decodeIfPresent(Double.self, forKey: key) { return value.isFinite ? value : nil }
        if let text = try? c.decodeIfPresent(String.self, forKey: key) { return Double(text) }
        return nil
    }

    private static func decodeInt64(_ c: KeyedDecodingContainer<CodingKeys>, _ key: CodingKeys) -> Int64? {
        if let value = try? c.decodeIfPresent(Int64.self, forKey: key) { return value }
        if let text = try? c.decodeIfPresent(String.self, forKey: key) { return Int64(text) }
        return nil
    }
}

/// Reads a wire value that the server may send either as a decimal string or as
/// a JSON number (the pricing and subscription blocks are mixed).
private func decodeLenientString<K: CodingKey>(
    _ container: KeyedDecodingContainer<K>,
    _ key: K
) -> String? {
    if let text = try? container.decodeIfPresent(String.self, forKey: key) {
        return text
    }
    if let number = try? container.decodeIfPresent(Double.self, forKey: key), number.isFinite {
        return String(number)
    }
    if let integer = try? container.decodeIfPresent(Int64.self, forKey: key) {
        return String(integer)
    }
    return nil
}
