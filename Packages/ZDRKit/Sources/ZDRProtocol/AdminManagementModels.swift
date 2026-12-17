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
    public let planCode: String
    public let status: String
    public let periodEnd: String?

    public init(planCode: String = "", status: String = "", periodEnd: String? = nil) {
        self.planCode = planCode
        self.status = status
        self.periodEnd = periodEnd
    }

    private enum CodingKeys: String, CodingKey {
        case planCode = "plan_code"
        case status
        case periodEnd = "period_end"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        planCode = (try? c.decodeIfPresent(String.self, forKey: .planCode)) ?? ""
        status = (try? c.decodeIfPresent(String.self, forKey: .status)) ?? ""
        periodEnd = try? c.decodeIfPresent(String.self, forKey: .periodEnd)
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

public enum AdminCustomerAction: Sendable, Equatable {
    case suspend(reason: String)
    case unsuspend
    case logoutAll
    case resendVerification
    case verify(reason: String)
    case resetFactors(reason: String, acknowledgeNoNotice: Bool)
    case setRole(role: String)
    case setLimits(concurrency: Int64?, rpm: Int64?, dailyCapNano: Int64?, monthlyCapNano: Int64?)

    public var method: String {
        switch self {
        case .suspend, .unsuspend, .logoutAll, .resendVerification, .verify, .resetFactors:
            return "POST"
        case .setRole:
            return "PATCH"
        case .setLimits:
            return "PUT"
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
            // PUT replaces every field; null clears. Keep explicit nulls for absent values.
            var object: [String: Int64] = [:]
            if let concurrency { object["concurrency"] = concurrency }
            if let rpm { object["rpm"] = rpm }
            if let daily { object["daily_cap_nano"] = daily }
            if let monthly { object["monthly_cap_nano"] = monthly }
            return try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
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
        }
    }
}

public struct AdminCustomerActionResult: Codable, Sendable, Equatable {
    public let notice: String?
    public let resetURL: String?
    public let message: String?

    public init(notice: String? = nil, resetURL: String? = nil, message: String? = nil) {
        self.notice = notice
        self.resetURL = resetURL
        self.message = message
    }

    private enum CodingKeys: String, CodingKey {
        case notice, message
        case resetURL = "reset_url"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        notice = try? c.decodeIfPresent(String.self, forKey: .notice)
        resetURL = try? c.decodeIfPresent(String.self, forKey: .resetURL)
        message = try? c.decodeIfPresent(String.self, forKey: .message)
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
