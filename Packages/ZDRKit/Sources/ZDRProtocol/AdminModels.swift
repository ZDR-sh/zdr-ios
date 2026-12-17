import Foundation

// MARK: - Admin Auth & RBAC Models

/// Normalized staff role returned by `GET /api/auth/me` (`user.role`).
/// Only `.owner` and `.admin` may access the admin console, realtime stream, or notifications.
public enum AdminRole: String, Codable, Sendable, Equatable, Hashable {
    case owner
    case admin
    case user
    case support
    case viewer
    case member
    case unknown

    public init(rawRole: String?) {
        switch rawRole?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "owner": self = .owner
        case "admin": self = .admin
        case "user": self = .user
        case "support": self = .support
        case "viewer": self = .viewer
        case "member": self = .member
        default: self = .unknown
        }
    }

    public var isAdminCapable: Bool {
        self == .owner || self == .admin
    }

    public var displayName: String {
        switch self {
        case .owner: return "Owner"
        case .admin: return "Admin"
        case .support: return "Support"
        case .viewer: return "Viewer"
        case .user, .member: return "User"
        case .unknown: return "Unknown"
        }
    }
}

/// Separate interactive cookie credentials stored strictly in the admin Keychain namespace.
public struct AdminSessionCredentials: Codable, Sendable, Equatable {
    public var sessionCookie: String
    public var csrfCookie: String

    public init(sessionCookie: String, csrfCookie: String = "") {
        self.sessionCookie = sessionCookie
        self.csrfCookie = csrfCookie
    }
}

public struct AdminAuthUser: Codable, Sendable, Equatable {
    public let id: String
    public let email: String
    public let name: String
    public let role: String
    public let mfaEnabled: Bool?
    public let totpEnabled: Bool?

    private enum CodingKeys: String, CodingKey {
        case id, email, name, role
        case mfaEnabled = "mfa_enabled"
        case totpEnabled = "totp_enabled"
    }

    public init(
        id: String = "",
        email: String = "",
        name: String = "",
        role: String = "",
        mfaEnabled: Bool? = nil,
        totpEnabled: Bool? = nil
    ) {
        self.id = id
        self.email = email
        self.name = name
        self.role = role
        self.mfaEnabled = mfaEnabled
        self.totpEnabled = totpEnabled
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? ""
        email = try c.decodeIfPresent(String.self, forKey: .email) ?? ""
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        role = try c.decodeIfPresent(String.self, forKey: .role) ?? ""
        mfaEnabled = try c.decodeIfPresent(Bool.self, forKey: .mfaEnabled)
        totpEnabled = try c.decodeIfPresent(Bool.self, forKey: .totpEnabled)
    }
}

public struct AdminAuthMFAStatus: Codable, Sendable, Equatable {
    public let required: Bool?
    public let totp: Bool?
    public let passkeys: Int?
    public let enrolled: Bool?
    public let enabled: Bool?
    public let verified: Bool?
    public let passed: Bool?

    public init(
        required: Bool? = nil,
        totp: Bool? = nil,
        passkeys: Int? = nil,
        enrolled: Bool? = nil,
        enabled: Bool? = nil,
        verified: Bool? = nil,
        passed: Bool? = nil
    ) {
        self.required = required
        self.totp = totp
        self.passkeys = passkeys
        self.enrolled = enrolled
        self.enabled = enabled
        self.verified = verified
        self.passed = passed
    }

    public var isEnrolledAndPassed: Bool {
        if required == true || verified == false || passed == false {
            return false
        }
        return totp == true
            || (passkeys ?? 0) > 0
            || enrolled == true
            || enabled == true
            || verified == true
            || passed == true
    }
}

public struct AdminAuthSessionInfo: Codable, Sendable, Equatable {
    public let keyExchanged: Bool?

    private enum CodingKeys: String, CodingKey {
        case keyExchanged = "key_exchanged"
    }

    public init(keyExchanged: Bool? = nil) {
        self.keyExchanged = keyExchanged
    }
}

public struct AdminAuthLoginResponse: Codable, Sendable, Equatable {
    public let mfaRequired: Bool
    public let mfa: AdminAuthMFAStatus?
    public let user: AdminAuthUser?

    private enum CodingKeys: String, CodingKey {
        case mfaRequired = "mfa_required"
        case mfa, user
    }

    public init(mfaRequired: Bool = false, mfa: AdminAuthMFAStatus? = nil, user: AdminAuthUser? = nil) {
        self.mfaRequired = mfaRequired
        self.mfa = mfa
        self.user = user
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        mfaRequired = try c.decodeIfPresent(Bool.self, forKey: .mfaRequired) ?? false
        mfa = try c.decodeIfPresent(AdminAuthMFAStatus.self, forKey: .mfa)
        user = try c.decodeIfPresent(AdminAuthUser.self, forKey: .user)
    }
}

public struct AdminAuthMeResponse: Codable, Sendable, Equatable {
    public let user: AdminAuthUser?
    public let mfa: AdminAuthMFAStatus?
    public let mfaRequired: Bool
    public let keyExchanged: Bool
    public let session: AdminAuthSessionInfo?

    private enum CodingKeys: String, CodingKey {
        case user, mfa, session
        case mfaRequired = "mfa_required"
        case keyExchanged = "key_exchanged"
    }

    public init(
        user: AdminAuthUser? = nil,
        mfa: AdminAuthMFAStatus? = nil,
        mfaRequired: Bool = false,
        keyExchanged: Bool = false,
        session: AdminAuthSessionInfo? = nil
    ) {
        self.user = user
        self.mfa = mfa
        self.mfaRequired = mfaRequired
        self.keyExchanged = keyExchanged
        self.session = session
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        user = try c.decodeIfPresent(AdminAuthUser.self, forKey: .user)
        mfa = try c.decodeIfPresent(AdminAuthMFAStatus.self, forKey: .mfa)
        mfaRequired = try c.decodeIfPresent(Bool.self, forKey: .mfaRequired) ?? false
        keyExchanged = try c.decodeIfPresent(Bool.self, forKey: .keyExchanged) ?? false
        session = try c.decodeIfPresent(AdminAuthSessionInfo.self, forKey: .session)
    }

    /// Strict client-side RBAC + MFA + interactive-session gate.
    public func verifyAdminAccess() -> Result<AdminVerifiedIdentity, AdminError> {
        if keyExchanged || session?.keyExchanged == true {
            return .failure(.keyExchangedSessionRejected)
        }
        if mfaRequired || mfa?.required == true {
            return .failure(.mfaRequired)
        }
        guard let user else {
            return .failure(.unauthorized)
        }
        let role = AdminRole(rawRole: user.role)
        guard role.isAdminCapable else {
            return .failure(.notAdminRole)
        }
        let mfaOK = mfa?.isEnrolledAndPassed ?? (user.mfaEnabled == true || user.totpEnabled == true)
        guard mfaOK else {
            return .failure(.mfaNotEnrolled)
        }
        return .success(
            AdminVerifiedIdentity(
                userID: user.id,
                email: user.email,
                name: user.name.isEmpty ? user.email : user.name,
                role: role
            )
        )
    }
}

public struct AdminVerifiedIdentity: Codable, Sendable, Equatable {
    public let userID: String
    public let email: String
    public let name: String
    public let role: AdminRole

    public init(userID: String, email: String, name: String, role: AdminRole) {
        self.userID = userID
        self.email = email
        self.name = name
        self.role = role
    }
}

// MARK: - Trocador Rating Policy

/// Server-enforced Trocador minimum KYC rating. `"C"` and `"D"` are rejected server-side with 400.
public enum TrocadorKYCRating: String, Codable, Sendable, CaseIterable, Equatable {
    case a = "A"
    case b = "B"

    public static func validated(_ raw: String?) -> TrocadorKYCRating? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased(),
              !trimmed.isEmpty else {
            return .b
        }
        return TrocadorKYCRating(rawValue: trimmed)
    }
}

// MARK: - Query Options

public enum AdminPulseWindow: String, Codable, Sendable, CaseIterable, Identifiable {
    case hours24 = "24h"
    case days7 = "7d"
    case days30 = "30d"

    public var id: String { rawValue }

    public var displayLabel: String {
        switch self {
        case .hours24: return "24h"
        case .days7: return "7d"
        case .days30: return "30d"
        }
    }
}

public enum AdminCustomerSort: String, Codable, Sendable, CaseIterable, Identifiable {
    case created = "created"
    case spend30d = "spend_30d"
    case balance = "balance"
    case requests30d = "requests_30d"

    public var id: String { rawValue }

    public var displayLabel: String {
        switch self {
        case .created: return "Newest"
        case .spend30d: return "Spend"
        case .balance: return "Balance"
        case .requests30d: return "Requests"
        }
    }

    public var supportsCursorPagination: Bool {
        self == .created
    }
}

// MARK: - Pulse (`GET /api/admin/pulse`)

public struct AdminPulseResponse: Codable, Sendable, Equatable {
    public let generatedAt: String
    public let window: String
    public let rails: AdminRailsStatus
    public let totals: AdminPulseTotals
    public let topUsers: [AdminTopUser]
    public let recentSales: [AdminRecentSale]
    public let providerBalances: [AdminProviderBalance]
    public let moneroTreasury: AdminMoneroTreasury
    public let warnings: [AdminWarning]
    public let degraded: [String]

    private enum CodingKeys: String, CodingKey {
        case generatedAt = "generated_at"
        case window, rails, totals, warnings, degraded
        case topUsers = "top_users"
        case recentSales = "recent_sales"
        case providerBalances = "provider_balances"
        case moneroTreasury = "monero_treasury"
    }

    public init(
        generatedAt: String = "",
        window: String = "24h",
        rails: AdminRailsStatus = AdminRailsStatus(),
        totals: AdminPulseTotals = AdminPulseTotals(),
        topUsers: [AdminTopUser] = [],
        recentSales: [AdminRecentSale] = [],
        providerBalances: [AdminProviderBalance] = [],
        moneroTreasury: AdminMoneroTreasury = AdminMoneroTreasury(),
        warnings: [AdminWarning] = [],
        degraded: [String] = []
    ) {
        self.generatedAt = generatedAt
        self.window = window
        self.rails = rails
        self.totals = totals
        self.topUsers = topUsers
        self.recentSales = recentSales
        self.providerBalances = providerBalances
        self.moneroTreasury = moneroTreasury
        self.warnings = warnings
        self.degraded = degraded
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        generatedAt = try c.decodeIfPresent(String.self, forKey: .generatedAt) ?? ""
        window = try c.decodeIfPresent(String.self, forKey: .window) ?? "24h"
        rails = try c.decodeIfPresent(AdminRailsStatus.self, forKey: .rails) ?? AdminRailsStatus()
        totals = try c.decodeIfPresent(AdminPulseTotals.self, forKey: .totals) ?? AdminPulseTotals()
        topUsers = try c.decodeIfPresent([AdminTopUser].self, forKey: .topUsers) ?? []
        recentSales = try c.decodeIfPresent([AdminRecentSale].self, forKey: .recentSales) ?? []
        providerBalances = try c.decodeIfPresent([AdminProviderBalance].self, forKey: .providerBalances) ?? []
        moneroTreasury = try c.decodeIfPresent(AdminMoneroTreasury.self, forKey: .moneroTreasury) ?? AdminMoneroTreasury()
        warnings = try c.decodeIfPresent([AdminWarning].self, forKey: .warnings) ?? []
        degraded = try c.decodeIfPresent([String].self, forKey: .degraded) ?? []
    }
}

public struct AdminRailsStatus: Codable, Sendable, Equatable {
    public let depositsOpen: Bool
    public let moneroOpen: Bool
    public let trocadorOpen: Bool
    public let anyOpen: Bool
    public let moneroHeight: Int64?
    public let moneroDaemon: String?
    public let moneroLastError: String?
    public let moneroRateEur: Double?
    public let moneroPendingCount: Int

    private enum CodingKeys: String, CodingKey {
        case depositsOpen = "deposits_open"
        case moneroOpen = "monero_open"
        case trocadorOpen = "trocador_open"
        case anyOpen = "any_open"
        case moneroHeight = "monero_height"
        case moneroDaemon = "monero_daemon"
        case moneroLastError = "monero_last_error"
        case moneroRateEur = "monero_rate_eur"
        case moneroPendingCount = "monero_pending_count"
    }

    public init(
        depositsOpen: Bool = false,
        moneroOpen: Bool = false,
        trocadorOpen: Bool = false,
        anyOpen: Bool = false,
        moneroHeight: Int64? = nil,
        moneroDaemon: String? = nil,
        moneroLastError: String? = nil,
        moneroRateEur: Double? = nil,
        moneroPendingCount: Int = 0
    ) {
        self.depositsOpen = depositsOpen
        self.moneroOpen = moneroOpen
        self.trocadorOpen = trocadorOpen
        self.anyOpen = anyOpen
        self.moneroHeight = moneroHeight
        self.moneroDaemon = moneroDaemon
        self.moneroLastError = moneroLastError
        self.moneroRateEur = moneroRateEur
        self.moneroPendingCount = moneroPendingCount
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        depositsOpen = try c.decodeIfPresent(Bool.self, forKey: .depositsOpen) ?? false
        moneroOpen = try c.decodeIfPresent(Bool.self, forKey: .moneroOpen) ?? false
        trocadorOpen = try c.decodeIfPresent(Bool.self, forKey: .trocadorOpen) ?? false
        anyOpen = try c.decodeIfPresent(Bool.self, forKey: .anyOpen) ?? (depositsOpen || moneroOpen || trocadorOpen)
        moneroHeight = c.decodeFlexibleInt64(forKey: .moneroHeight)
        moneroDaemon = try c.decodeIfPresent(String.self, forKey: .moneroDaemon)
        moneroLastError = try c.decodeIfPresent(String.self, forKey: .moneroLastError)
        moneroRateEur = c.decodeFlexibleDouble(forKey: .moneroRateEur)
        moneroPendingCount = c.decodeFlexibleInt(forKey: .moneroPendingCount) ?? 0
    }
}

public struct AdminPulseTotals: Codable, Sendable, Equatable {
    public let revenue24hEur: Double
    public let cost24hEur: Double
    public let margin24hPct: Double
    public let revenue30dEur: Double
    public let cost30dEur: Double
    public let margin30dPct: Double
    public let requests24h: Int64
    public let errorRate24hPct: Double
    public let activeAccounts: Int
    public let activeUsers24h: Int
    public let newAccounts7d: Int
    public let activeSubscriptions: Int
    public let runningSandboxes: Int
    public let prepaidLiabilityEur: Double

    private enum CodingKeys: String, CodingKey {
        case revenue24hEur = "revenue_24h_eur"
        case cost24hEur = "cost_24h_eur"
        case margin24hPct = "margin_24h_pct"
        case revenue30dEur = "revenue_30d_eur"
        case cost30dEur = "cost_30d_eur"
        case margin30dPct = "margin_30d_pct"
        case requests24h = "requests_24h"
        case errorRate24hPct = "error_rate_24h_pct"
        case activeAccounts = "active_accounts"
        case activeUsers24h = "active_users_24h"
        case newAccounts7d = "new_accounts_7d"
        case activeSubscriptions = "active_subscriptions"
        case runningSandboxes = "running_microvms"
        case prepaidLiabilityEur = "prepaid_liability_eur"
    }

    public init(
        revenue24hEur: Double = 0,
        cost24hEur: Double = 0,
        margin24hPct: Double = 0,
        revenue30dEur: Double = 0,
        cost30dEur: Double = 0,
        margin30dPct: Double = 0,
        requests24h: Int64 = 0,
        errorRate24hPct: Double = 0,
        activeAccounts: Int = 0,
        activeUsers24h: Int = 0,
        newAccounts7d: Int = 0,
        activeSubscriptions: Int = 0,
        runningSandboxes: Int = 0,
        prepaidLiabilityEur: Double = 0
    ) {
        self.revenue24hEur = revenue24hEur
        self.cost24hEur = cost24hEur
        self.margin24hPct = margin24hPct
        self.revenue30dEur = revenue30dEur
        self.cost30dEur = cost30dEur
        self.margin30dPct = margin30dPct
        self.requests24h = requests24h
        self.errorRate24hPct = errorRate24hPct
        self.activeAccounts = activeAccounts
        self.activeUsers24h = activeUsers24h
        self.newAccounts7d = newAccounts7d
        self.activeSubscriptions = activeSubscriptions
        self.runningSandboxes = runningSandboxes
        self.prepaidLiabilityEur = prepaidLiabilityEur
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        revenue24hEur = c.decodeFlexibleDouble(forKey: .revenue24hEur) ?? 0
        cost24hEur = c.decodeFlexibleDouble(forKey: .cost24hEur) ?? 0
        margin24hPct = c.decodeFlexibleDouble(forKey: .margin24hPct) ?? 0
        revenue30dEur = c.decodeFlexibleDouble(forKey: .revenue30dEur) ?? 0
        cost30dEur = c.decodeFlexibleDouble(forKey: .cost30dEur) ?? 0
        margin30dPct = c.decodeFlexibleDouble(forKey: .margin30dPct) ?? 0
        requests24h = c.decodeFlexibleInt64(forKey: .requests24h) ?? 0
        errorRate24hPct = c.decodeFlexibleDouble(forKey: .errorRate24hPct) ?? 0
        activeAccounts = c.decodeFlexibleInt(forKey: .activeAccounts) ?? 0
        activeUsers24h = c.decodeFlexibleInt(forKey: .activeUsers24h) ?? 0
        newAccounts7d = c.decodeFlexibleInt(forKey: .newAccounts7d) ?? 0
        activeSubscriptions = c.decodeFlexibleInt(forKey: .activeSubscriptions) ?? 0
        runningSandboxes = c.decodeFlexibleInt(forKey: .runningSandboxes) ?? 0
        prepaidLiabilityEur = c.decodeFlexibleDouble(forKey: .prepaidLiabilityEur) ?? 0
    }
}

public struct AdminTopUser: Codable, Sendable, Equatable, Identifiable {
    public let accountID: String
    public let accountName: String
    public let ownerEmail: String
    public let planCode: String?
    public let balanceEur: Double
    public let spendEur: Double
    public let requests: Int64
    public let tokens: Int64
    public let lastActiveAt: String?

    public var id: String { accountID }

    private enum CodingKeys: String, CodingKey {
        case accountID = "account_id"
        case accountName = "account_name"
        case ownerEmail = "owner_email"
        case planCode = "plan_code"
        case balanceEur = "balance_eur"
        case spendEur = "spend_eur"
        case requests, tokens
        case lastActiveAt = "last_active_at"
    }

    public init(
        accountID: String,
        accountName: String,
        ownerEmail: String,
        planCode: String? = nil,
        balanceEur: Double = 0,
        spendEur: Double = 0,
        requests: Int64 = 0,
        tokens: Int64 = 0,
        lastActiveAt: String? = nil
    ) {
        self.accountID = accountID
        self.accountName = accountName
        self.ownerEmail = ownerEmail
        self.planCode = planCode
        self.balanceEur = balanceEur
        self.spendEur = spendEur
        self.requests = requests
        self.tokens = tokens
        self.lastActiveAt = lastActiveAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        accountID = try c.decodeIfPresent(String.self, forKey: .accountID) ?? UUID().uuidString
        accountName = try c.decodeIfPresent(String.self, forKey: .accountName) ?? ""
        ownerEmail = try c.decodeIfPresent(String.self, forKey: .ownerEmail) ?? ""
        planCode = try c.decodeIfPresent(String.self, forKey: .planCode)
        balanceEur = c.decodeFlexibleDouble(forKey: .balanceEur) ?? 0
        spendEur = c.decodeFlexibleDouble(forKey: .spendEur) ?? 0
        requests = c.decodeFlexibleInt64(forKey: .requests) ?? 0
        tokens = c.decodeFlexibleInt64(forKey: .tokens) ?? 0
        lastActiveAt = try c.decodeIfPresent(String.self, forKey: .lastActiveAt)
    }
}

public struct AdminRecentSale: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let kind: String
    public let rail: String
    public let status: String
    public let amountEur: Double
    public let asset: String?
    public let planCode: String?
    public let accountName: String
    public let ownerEmail: String
    public let createdAt: String
    public let settledAt: String?

    private enum CodingKeys: String, CodingKey {
        case id, kind, rail, status, asset
        case amountEur = "amount_eur"
        case planCode = "plan_code"
        case accountName = "account_name"
        case ownerEmail = "owner_email"
        case createdAt = "created_at"
        case settledAt = "settled_at"
    }

    public init(
        id: String,
        kind: String,
        rail: String,
        status: String,
        amountEur: Double,
        asset: String? = nil,
        planCode: String? = nil,
        accountName: String = "",
        ownerEmail: String = "",
        createdAt: String = "",
        settledAt: String? = nil
    ) {
        self.id = id
        self.kind = kind
        self.rail = rail
        self.status = status
        self.amountEur = amountEur
        self.asset = asset
        self.planCode = planCode
        self.accountName = accountName
        self.ownerEmail = ownerEmail
        self.createdAt = createdAt
        self.settledAt = settledAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString
        kind = try c.decodeIfPresent(String.self, forKey: .kind) ?? ""
        rail = try c.decodeIfPresent(String.self, forKey: .rail) ?? ""
        status = try c.decodeIfPresent(String.self, forKey: .status) ?? ""
        amountEur = c.decodeFlexibleDouble(forKey: .amountEur) ?? 0
        asset = try c.decodeIfPresent(String.self, forKey: .asset)
        planCode = try c.decodeIfPresent(String.self, forKey: .planCode)
        accountName = try c.decodeIfPresent(String.self, forKey: .accountName) ?? ""
        ownerEmail = try c.decodeIfPresent(String.self, forKey: .ownerEmail) ?? ""
        createdAt = try c.decodeIfPresent(String.self, forKey: .createdAt) ?? ""
        settledAt = try c.decodeIfPresent(String.self, forKey: .settledAt)
    }
}

public struct AdminProviderBalance: Codable, Sendable, Equatable, Identifiable {
    public let providerID: String
    public let name: String
    public let kind: String
    public let enabled: Bool
    public let disabledReason: String?
    public let balanceUSD: Double?
    public let currency: String
    public let status: String
    public let checkedAt: String?
    public let error: String?

    public var id: String { providerID }

    private enum CodingKeys: String, CodingKey {
        case providerID = "provider_id"
        case name, kind, enabled, currency, status, error
        case disabledReason = "disabled_reason"
        case balanceUSD = "balance_usd"
        case checkedAt = "checked_at"
    }

    public init(
        providerID: String,
        name: String,
        kind: String = "",
        enabled: Bool = true,
        disabledReason: String? = nil,
        balanceUSD: Double? = nil,
        currency: String = "USD",
        status: String = "ok",
        checkedAt: String? = nil,
        error: String? = nil
    ) {
        self.providerID = providerID
        self.name = name
        self.kind = kind
        self.enabled = enabled
        self.disabledReason = disabledReason
        self.balanceUSD = balanceUSD
        self.currency = currency
        self.status = status
        self.checkedAt = checkedAt
        self.error = error
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        providerID = try c.decodeIfPresent(String.self, forKey: .providerID) ?? UUID().uuidString
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? providerID
        kind = try c.decodeIfPresent(String.self, forKey: .kind) ?? ""
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        disabledReason = try c.decodeIfPresent(String.self, forKey: .disabledReason)
        balanceUSD = c.decodeFlexibleDouble(forKey: .balanceUSD)
        currency = try c.decodeIfPresent(String.self, forKey: .currency) ?? "USD"
        status = try c.decodeIfPresent(String.self, forKey: .status) ?? "unknown"
        checkedAt = try c.decodeIfPresent(String.self, forKey: .checkedAt)
        error = try c.decodeIfPresent(String.self, forKey: .error)
    }
}

public struct AdminMoneroTreasury: Codable, Sendable, Equatable {
    public let balanceXMR: Double?
    public let unlockedXMR: Double?
    public let balanceEur: Double?
    public let status: String

    private enum CodingKeys: String, CodingKey {
        case balanceXMR = "balance_xmr"
        case unlockedXMR = "unlocked_xmr"
        case balanceEur = "balance_eur"
        case status
    }

    public init(
        balanceXMR: Double? = nil,
        unlockedXMR: Double? = nil,
        balanceEur: Double? = nil,
        status: String = "unknown"
    ) {
        self.balanceXMR = balanceXMR
        self.unlockedXMR = unlockedXMR
        self.balanceEur = balanceEur
        self.status = status
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        balanceXMR = c.decodeFlexibleDouble(forKey: .balanceXMR)
        unlockedXMR = c.decodeFlexibleDouble(forKey: .unlockedXMR)
        balanceEur = c.decodeFlexibleDouble(forKey: .balanceEur)
        status = try c.decodeIfPresent(String.self, forKey: .status) ?? "unknown"
    }
}

public struct AdminWarning: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let severity: String
    public let code: String
    public let title: String
    public let detail: String
    public let createdAt: String

    private enum CodingKeys: String, CodingKey {
        case id, severity, code, title, detail
        case createdAt = "created_at"
    }

    public init(
        id: String,
        severity: String,
        code: String,
        title: String,
        detail: String,
        createdAt: String = ""
    ) {
        self.id = id
        self.severity = severity
        self.code = code
        self.title = title
        self.detail = detail
        self.createdAt = createdAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString
        severity = try c.decodeIfPresent(String.self, forKey: .severity) ?? "warning"
        code = try c.decodeIfPresent(String.self, forKey: .code) ?? ""
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        detail = try c.decodeIfPresent(String.self, forKey: .detail) ?? ""
        createdAt = try c.decodeIfPresent(String.self, forKey: .createdAt) ?? ""
    }
}

// MARK: - Events (`GET /api/admin/events` & WS `admin_event`)

public enum AdminEventKind: Sendable, Equatable, Hashable {
    case depositDetected
    case depositCredited
    case planActivated
    case planRenewed
    case planCanceled
    case paymentRefunded
    case paymentDisputed
    case providerWarning
    case unknown(String)

    public init(rawValue: String) {
        switch rawValue {
        case "deposit_detected": self = .depositDetected
        case "deposit_credited": self = .depositCredited
        case "plan_activated": self = .planActivated
        case "plan_renewed": self = .planRenewed
        case "plan_canceled": self = .planCanceled
        case "payment_refunded": self = .paymentRefunded
        case "payment_disputed": self = .paymentDisputed
        case "provider_warning": self = .providerWarning
        default: self = .unknown(rawValue)
        }
    }

    public var rawValue: String {
        switch self {
        case .depositDetected: return "deposit_detected"
        case .depositCredited: return "deposit_credited"
        case .planActivated: return "plan_activated"
        case .planRenewed: return "plan_renewed"
        case .planCanceled: return "plan_canceled"
        case .paymentRefunded: return "payment_refunded"
        case .paymentDisputed: return "payment_disputed"
        case .providerWarning: return "provider_warning"
        case .unknown(let value): return value
        }
    }

    public var displayTitle: String {
        switch self {
        case .depositDetected: return "Deposit detected"
        case .depositCredited: return "Deposit credited"
        case .planActivated: return "Plan activated"
        case .planRenewed: return "Plan renewed"
        case .planCanceled: return "Plan canceled"
        case .paymentRefunded: return "Payment refunded"
        case .paymentDisputed: return "Payment disputed"
        case .providerWarning: return "Provider warning"
        case .unknown: return "Admin event"
        }
    }
}

extension AdminEventKind: Codable {
    public init(from decoder: Decoder) throws {
        let single = try decoder.singleValueContainer()
        self.init(rawValue: (try? single.decode(String.self)) ?? "")
    }

    public func encode(to encoder: Encoder) throws {
        var single = encoder.singleValueContainer()
        try single.encode(rawValue)
    }
}

public struct AdminEvent: Codable, Sendable, Equatable, Identifiable {
    public let id: Int64
    public let kind: AdminEventKind
    public let severity: String
    public let title: String
    public let detail: String
    public let amountEur: Double?
    public let rail: String?
    public let planCode: String?
    public let accountName: String?
    public let createdAt: String

    private enum CodingKeys: String, CodingKey {
        case id, kind, severity, title, detail, rail
        case amountEur = "amount_eur"
        case planCode = "plan_code"
        case accountName = "account_name"
        case createdAt = "created_at"
    }

    public init(
        id: Int64,
        kind: AdminEventKind,
        severity: String = "info",
        title: String,
        detail: String = "",
        amountEur: Double? = nil,
        rail: String? = nil,
        planCode: String? = nil,
        accountName: String? = nil,
        createdAt: String = ""
    ) {
        self.id = id
        self.kind = kind
        self.severity = severity
        self.title = title
        self.detail = detail
        self.amountEur = amountEur
        self.rail = rail
        self.planCode = planCode
        self.accountName = accountName
        self.createdAt = createdAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.decodeFlexibleInt64(forKey: .id) ?? 0
        kind = try c.decodeIfPresent(AdminEventKind.self, forKey: .kind) ?? .unknown("")
        severity = try c.decodeIfPresent(String.self, forKey: .severity) ?? "info"
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? kind.displayTitle
        detail = try c.decodeIfPresent(String.self, forKey: .detail) ?? ""
        amountEur = c.decodeFlexibleDouble(forKey: .amountEur)
        rail = try c.decodeIfPresent(String.self, forKey: .rail)
        planCode = try c.decodeIfPresent(String.self, forKey: .planCode)
        accountName = try c.decodeIfPresent(String.self, forKey: .accountName)
        createdAt = try c.decodeIfPresent(String.self, forKey: .createdAt) ?? ""
    }
}

internal struct AdminEventsEnvelope: Codable, Sendable {
    let events: [AdminEvent]

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        events = try c.decodeIfPresent([AdminEvent].self, forKey: .events) ?? []
    }
}

// MARK: - Overview, Economics, Customers & Pricing

public struct AdminOverview: Codable, Sendable, Equatable {
    public let activeAccounts: Int?
    public let newAccounts7d: Int?
    public let salesTodayEur: Double?
    public let sales30dEur: Double?
    public let cost30dEur: Double?
    public let margin30dPct: Double?
    public let openTopups: Int?
    public let disputedPayments: Int?
    public let pendingWithdrawals: Int?
    public let depositsOpen: Bool?
    public let moneroOpen: Bool
    public let trocadorOpen: Bool
    public let anyDepositsOpen: Bool
    public let moneroOpenDeposits: Int?
    public let premiumPct: Double?
    public let targetMarginPct: Double?
    public let floorMarginPct: Double?
    public let belowFloorModels: Int?
    public let aboveListModels: Int?
    public let autoDisabledProviders: Int?
    public let activeIncidents: Int?
    public let pricingMode: String?
    public let degradedChecks: [String]

    private enum CodingKeys: String, CodingKey {
        case activeAccounts = "active_accounts"
        case newAccounts7d = "new_accounts_7d"
        case salesTodayEur = "sales_today_eur"
        case sales30dEur = "sales_30d_eur"
        case cost30dEur = "cost_30d_eur"
        case margin30dPct = "margin_30d_pct"
        case openTopups = "open_topups"
        case disputedPayments = "disputed_payments"
        case pendingWithdrawals = "pending_withdrawals"
        case depositsOpen = "deposits_open"
        case moneroOpen = "monero_open"
        case trocadorOpen = "trocador_open"
        case anyDepositsOpen = "any_deposits_open"
        case moneroOpenDeposits = "monero_open_deposits"
        case premiumPct = "premium_pct"
        case targetMarginPct = "target_margin_pct"
        case floorMarginPct = "floor_margin_pct"
        case belowFloorModels = "below_floor_models"
        case aboveListModels = "above_list_models"
        case autoDisabledProviders = "auto_disabled_providers"
        case activeIncidents = "active_incidents"
        case pricingMode = "pricing_mode"
        case degradedChecks = "degraded_checks"
    }

    public init(
        activeAccounts: Int? = nil,
        newAccounts7d: Int? = nil,
        salesTodayEur: Double? = nil,
        sales30dEur: Double? = nil,
        cost30dEur: Double? = nil,
        margin30dPct: Double? = nil,
        openTopups: Int? = nil,
        disputedPayments: Int? = nil,
        pendingWithdrawals: Int? = nil,
        depositsOpen: Bool? = nil,
        moneroOpen: Bool = false,
        trocadorOpen: Bool = false,
        anyDepositsOpen: Bool = false,
        moneroOpenDeposits: Int? = nil,
        premiumPct: Double? = nil,
        targetMarginPct: Double? = nil,
        floorMarginPct: Double? = nil,
        belowFloorModels: Int? = nil,
        aboveListModels: Int? = nil,
        autoDisabledProviders: Int? = nil,
        activeIncidents: Int? = nil,
        pricingMode: String? = nil,
        degradedChecks: [String] = []
    ) {
        self.activeAccounts = activeAccounts
        self.newAccounts7d = newAccounts7d
        self.salesTodayEur = salesTodayEur
        self.sales30dEur = sales30dEur
        self.cost30dEur = cost30dEur
        self.margin30dPct = margin30dPct
        self.openTopups = openTopups
        self.disputedPayments = disputedPayments
        self.pendingWithdrawals = pendingWithdrawals
        self.depositsOpen = depositsOpen
        self.moneroOpen = moneroOpen
        self.trocadorOpen = trocadorOpen
        self.anyDepositsOpen = anyDepositsOpen
        self.moneroOpenDeposits = moneroOpenDeposits
        self.premiumPct = premiumPct
        self.targetMarginPct = targetMarginPct
        self.floorMarginPct = floorMarginPct
        self.belowFloorModels = belowFloorModels
        self.aboveListModels = aboveListModels
        self.autoDisabledProviders = autoDisabledProviders
        self.activeIncidents = activeIncidents
        self.pricingMode = pricingMode
        self.degradedChecks = degradedChecks
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        activeAccounts = c.decodeFlexibleInt(forKey: .activeAccounts)
        newAccounts7d = c.decodeFlexibleInt(forKey: .newAccounts7d)
        salesTodayEur = c.decodeFlexibleDouble(forKey: .salesTodayEur)
        sales30dEur = c.decodeFlexibleDouble(forKey: .sales30dEur)
        cost30dEur = c.decodeFlexibleDouble(forKey: .cost30dEur)
        margin30dPct = c.decodeFlexibleDouble(forKey: .margin30dPct)
        openTopups = c.decodeFlexibleInt(forKey: .openTopups)
        disputedPayments = c.decodeFlexibleInt(forKey: .disputedPayments)
        pendingWithdrawals = c.decodeFlexibleInt(forKey: .pendingWithdrawals)
        depositsOpen = try c.decodeIfPresent(Bool.self, forKey: .depositsOpen)
        moneroOpen = try c.decodeIfPresent(Bool.self, forKey: .moneroOpen) ?? false
        trocadorOpen = try c.decodeIfPresent(Bool.self, forKey: .trocadorOpen) ?? false
        anyDepositsOpen = try c.decodeIfPresent(Bool.self, forKey: .anyDepositsOpen) ?? ((depositsOpen == true) || moneroOpen)
        moneroOpenDeposits = c.decodeFlexibleInt(forKey: .moneroOpenDeposits)
        premiumPct = c.decodeFlexibleDouble(forKey: .premiumPct)
        targetMarginPct = c.decodeFlexibleDouble(forKey: .targetMarginPct)
        floorMarginPct = c.decodeFlexibleDouble(forKey: .floorMarginPct)
        belowFloorModels = c.decodeFlexibleInt(forKey: .belowFloorModels)
        aboveListModels = c.decodeFlexibleInt(forKey: .aboveListModels)
        autoDisabledProviders = c.decodeFlexibleInt(forKey: .autoDisabledProviders)
        activeIncidents = c.decodeFlexibleInt(forKey: .activeIncidents)
        pricingMode = try c.decodeIfPresent(String.self, forKey: .pricingMode)
        degradedChecks = try c.decodeIfPresent([String].self, forKey: .degradedChecks) ?? []
    }
}

public struct AdminEconomicsLive: Codable, Sendable, Equatable {
    public let usageRevenue30dEur: Double?
    public let upstreamCost30dEur: Double?
    public let contribution30dEur: Double?
    public let contributionMargin30dPct: Double?
    public let settledDeposits30dEur: Double?
    public let prepaidLiabilityEur: Double?
    public let activeSandboxes: Int?
    public let fixedOpexExcluded: Bool

    private enum CodingKeys: String, CodingKey {
        case usageRevenue30dEur = "usage_revenue_30d_eur"
        case upstreamCost30dEur = "upstream_cost_30d_eur"
        case contribution30dEur = "contribution_30d_eur"
        case contributionMargin30dPct = "contribution_margin_30d_pct"
        case settledDeposits30dEur = "settled_deposits_30d_eur"
        case prepaidLiabilityEur = "prepaid_liability_eur"
        case activeSandboxes = "active_microvms"
        case fixedOpexExcluded = "fixed_opex_excluded"
    }

    public init(
        usageRevenue30dEur: Double? = nil,
        upstreamCost30dEur: Double? = nil,
        contribution30dEur: Double? = nil,
        contributionMargin30dPct: Double? = nil,
        settledDeposits30dEur: Double? = nil,
        prepaidLiabilityEur: Double? = nil,
        activeSandboxes: Int? = nil,
        fixedOpexExcluded: Bool = true
    ) {
        self.usageRevenue30dEur = usageRevenue30dEur
        self.upstreamCost30dEur = upstreamCost30dEur
        self.contribution30dEur = contribution30dEur
        self.contributionMargin30dPct = contributionMargin30dPct
        self.settledDeposits30dEur = settledDeposits30dEur
        self.prepaidLiabilityEur = prepaidLiabilityEur
        self.activeSandboxes = activeSandboxes
        self.fixedOpexExcluded = fixedOpexExcluded
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        usageRevenue30dEur = c.decodeFlexibleDouble(forKey: .usageRevenue30dEur)
        upstreamCost30dEur = c.decodeFlexibleDouble(forKey: .upstreamCost30dEur)
        contribution30dEur = c.decodeFlexibleDouble(forKey: .contribution30dEur)
        contributionMargin30dPct = c.decodeFlexibleDouble(forKey: .contributionMargin30dPct)
        settledDeposits30dEur = c.decodeFlexibleDouble(forKey: .settledDeposits30dEur)
        prepaidLiabilityEur = c.decodeFlexibleDouble(forKey: .prepaidLiabilityEur)
        activeSandboxes = c.decodeFlexibleInt(forKey: .activeSandboxes)
        fixedOpexExcluded = try c.decodeIfPresent(Bool.self, forKey: .fixedOpexExcluded) ?? true
    }
}

public struct AdminEconomicsConstants: Codable, Sendable, Equatable {
    public let floorPct: Double?
    public let premiumPct: Double?
    public let targetMarginPct: Double?
    public let midpointPct: Double?
    public let fixedOpexExcluded: Bool

    private enum CodingKeys: String, CodingKey {
        case floorPct = "floor_pct"
        case premiumPct = "premium_pct"
        case targetMarginPct = "target_margin_pct"
        case midpointPct = "midpoint_pct"
        case fixedOpexExcluded = "fixed_opex_excluded"
    }

    public init(
        floorPct: Double? = nil,
        premiumPct: Double? = nil,
        targetMarginPct: Double? = nil,
        midpointPct: Double? = nil,
        fixedOpexExcluded: Bool = true
    ) {
        self.floorPct = floorPct
        self.premiumPct = premiumPct
        self.targetMarginPct = targetMarginPct
        self.midpointPct = midpointPct
        self.fixedOpexExcluded = fixedOpexExcluded
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        floorPct = c.decodeFlexibleDouble(forKey: .floorPct)
        premiumPct = c.decodeFlexibleDouble(forKey: .premiumPct)
        targetMarginPct = c.decodeFlexibleDouble(forKey: .targetMarginPct)
        midpointPct = c.decodeFlexibleDouble(forKey: .midpointPct)
        fixedOpexExcluded = try c.decodeIfPresent(Bool.self, forKey: .fixedOpexExcluded) ?? true
    }
}

public struct AdminEconomics: Codable, Sendable, Equatable {
    public let live: AdminEconomicsLive?
    public let constants: AdminEconomicsConstants?
    public let missing: [String]

    public var isDegraded: Bool { !missing.isEmpty }

    public init(
        live: AdminEconomicsLive? = nil,
        constants: AdminEconomicsConstants? = nil,
        missing: [String] = []
    ) {
        self.live = live
        self.constants = constants
        self.missing = missing
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        live = try c.decodeIfPresent(AdminEconomicsLive.self, forKey: .live)
        constants = try c.decodeIfPresent(AdminEconomicsConstants.self, forKey: .constants)
        missing = try c.decodeIfPresent([String].self, forKey: .missing) ?? []
    }
}

public struct AdminCustomerAccount: Codable, Sendable, Equatable {
    public let id: String?
    public let name: String?
    public let planCode: String?
    public let balanceEur: Double?
    public let spend30dEur: Double?
    public let requests30d: Int64?

    private enum CodingKeys: String, CodingKey {
        case id, name
        case planCode = "plan_code"
        case balanceEur = "balance_eur"
        case spend30dEur = "spend_30d_eur"
        case requests30d = "requests_30d"
    }

    public init(
        id: String? = nil,
        name: String? = nil,
        planCode: String? = nil,
        balanceEur: Double? = nil,
        spend30dEur: Double? = nil,
        requests30d: Int64? = nil
    ) {
        self.id = id
        self.name = name
        self.planCode = planCode
        self.balanceEur = balanceEur
        self.spend30dEur = spend30dEur
        self.requests30d = requests30d
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id)
        name = try c.decodeIfPresent(String.self, forKey: .name)
        planCode = try c.decodeIfPresent(String.self, forKey: .planCode)
        balanceEur = c.decodeFlexibleDouble(forKey: .balanceEur)
        spend30dEur = c.decodeFlexibleDouble(forKey: .spend30dEur)
        requests30d = c.decodeFlexibleInt64(forKey: .requests30d)
    }
}

public struct AdminCustomerSummary: Codable, Sendable, Equatable, Identifiable {
    public let userID: String
    public let email: String
    public let name: String
    public let staffRole: String
    public let status: String
    public let planCode: String?
    public let balanceEur: Double
    public let spend30dEur: Double
    public let requests30d: Int64
    public let createdAt: String
    public let lastSeenAt: String?

    public var id: String { userID }

    private enum CodingKeys: String, CodingKey {
        case userID = "user_id"
        case email, name, status, account
        case staffRole = "staff_role"
        case planCode = "plan_code"
        case balanceEur = "balance_eur"
        case spend30dEur = "spend_30d_eur"
        case requests30d = "requests_30d"
        case createdAt = "created_at"
        case lastSeenAt = "last_seen_at"
    }

    public init(
        userID: String,
        email: String,
        name: String,
        staffRole: String = "user",
        status: String = "active",
        planCode: String? = nil,
        balanceEur: Double = 0,
        spend30dEur: Double = 0,
        requests30d: Int64 = 0,
        createdAt: String = "",
        lastSeenAt: String? = nil
    ) {
        self.userID = userID
        self.email = email
        self.name = name
        self.staffRole = staffRole
        self.status = status
        self.planCode = planCode
        self.balanceEur = balanceEur
        self.spend30dEur = spend30dEur
        self.requests30d = requests30d
        self.createdAt = createdAt
        self.lastSeenAt = lastSeenAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let nested = try c.decodeIfPresent(AdminCustomerAccount.self, forKey: .account)
        userID = try c.decodeIfPresent(String.self, forKey: .userID) ?? UUID().uuidString
        email = try c.decodeIfPresent(String.self, forKey: .email) ?? ""
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        staffRole = try c.decodeIfPresent(String.self, forKey: .staffRole) ?? "user"
        status = try c.decodeIfPresent(String.self, forKey: .status) ?? "active"
        planCode = try c.decodeIfPresent(String.self, forKey: .planCode) ?? nested?.planCode
        balanceEur = c.decodeFlexibleDouble(forKey: .balanceEur) ?? nested?.balanceEur ?? 0
        spend30dEur = c.decodeFlexibleDouble(forKey: .spend30dEur) ?? nested?.spend30dEur ?? 0
        requests30d = c.decodeFlexibleInt64(forKey: .requests30d) ?? nested?.requests30d ?? 0
        createdAt = try c.decodeIfPresent(String.self, forKey: .createdAt) ?? ""
        lastSeenAt = try c.decodeIfPresent(String.self, forKey: .lastSeenAt)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(userID, forKey: .userID)
        try c.encode(email, forKey: .email)
        try c.encode(name, forKey: .name)
        try c.encode(staffRole, forKey: .staffRole)
        try c.encode(status, forKey: .status)
        try c.encodeIfPresent(planCode, forKey: .planCode)
        try c.encode(balanceEur, forKey: .balanceEur)
        try c.encode(spend30dEur, forKey: .spend30dEur)
        try c.encode(requests30d, forKey: .requests30d)
        try c.encode(createdAt, forKey: .createdAt)
        try c.encodeIfPresent(lastSeenAt, forKey: .lastSeenAt)
    }
}

public struct AdminCustomerPage: Codable, Sendable, Equatable {
    public let customers: [AdminCustomerSummary]
    public let nextCursor: String?

    private enum CodingKeys: String, CodingKey {
        case customers
        case nextCursor = "next_cursor"
    }

    public init(customers: [AdminCustomerSummary], nextCursor: String? = nil) {
        self.customers = customers
        self.nextCursor = nextCursor
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        customers = try c.decodeIfPresent([AdminCustomerSummary].self, forKey: .customers) ?? []
        let raw = try c.decodeIfPresent(String.self, forKey: .nextCursor)?.trimmingCharacters(in: .whitespacesAndNewlines)
        nextCursor = (raw?.isEmpty == false) ? raw : nil
    }
}

public struct AdminPricingPolicyResponse: Codable, Sendable, Equatable {
    public let premiumPct: Double?
    public let targetMarginPct: Double?
    public let floorMarginPct: Double?
    public let maxPremiumPct: Double?
    public let baseTargetPct: Double?

    private enum CodingKeys: String, CodingKey {
        case premiumPct = "premium_pct"
        case targetMarginPct = "target_margin_pct"
        case floorMarginPct = "floor_margin_pct"
        case maxPremiumPct = "max_premium_pct"
        case baseTargetPct = "base_target_pct"
    }

    public init(
        premiumPct: Double? = nil,
        targetMarginPct: Double? = nil,
        floorMarginPct: Double? = nil,
        maxPremiumPct: Double? = nil,
        baseTargetPct: Double? = nil
    ) {
        self.premiumPct = premiumPct
        self.targetMarginPct = targetMarginPct
        self.floorMarginPct = floorMarginPct
        self.maxPremiumPct = maxPremiumPct
        self.baseTargetPct = baseTargetPct
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        premiumPct = c.decodeFlexibleDouble(forKey: .premiumPct)
        targetMarginPct = c.decodeFlexibleDouble(forKey: .targetMarginPct)
        floorMarginPct = c.decodeFlexibleDouble(forKey: .floorMarginPct)
        maxPremiumPct = c.decodeFlexibleDouble(forKey: .maxPremiumPct)
        baseTargetPct = c.decodeFlexibleDouble(forKey: .baseTargetPct)
    }
}

public struct AdminPricingApplyResponse: Codable, Sendable, Equatable {
    public let status: String?
    public let appliedCount: Int?
    public let message: String?

    private enum CodingKeys: String, CodingKey {
        case status, message
        case appliedCount = "applied_count"
    }

    public init(status: String? = nil, appliedCount: Int? = nil, message: String? = nil) {
        self.status = status
        self.appliedCount = appliedCount
        self.message = message
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        status = try c.decodeIfPresent(String.self, forKey: .status)
        appliedCount = c.decodeFlexibleInt(forKey: .appliedCount)
        message = try c.decodeIfPresent(String.self, forKey: .message)
    }
}

// MARK: - WebSocket Envelope (`wss://zdr.sh/api/ws`)

public enum AdminWebSocketFrame: Sendable, Equatable {
    case subscribed(channel: String)
    case adminEvent(AdminEvent)
    case lag
    case error(code: String, message: String)
    case ignored

    public static func decode(from text: String) -> AdminWebSocketFrame {
        guard let data = text.data(using: .utf8),
              let header = try? JSONDecoder().decode(WireHeader.self, from: data) else {
            return .ignored
        }
        switch header.type {
        case "subscribed":
            return .subscribed(channel: header.ch ?? "")
        case "admin_event":
            guard header.ch == "admin",
                  let wrapped = try? JSONDecoder().decode(EventWire.self, from: data) else {
                return .ignored
            }
            return .adminEvent(wrapped.data)
        case "lag":
            return .lag
        case "error":
            let wrapped = try? JSONDecoder().decode(ErrorWire.self, from: data)
            return .error(code: wrapped?.data.code ?? "error", message: wrapped?.data.message ?? "Stream error.")
        default:
            return .ignored
        }
    }

    private struct WireHeader: Decodable {
        let type: String
        let ch: String?
    }

    private struct EventWire: Decodable {
        let data: AdminEvent
    }

    private struct ErrorWire: Decodable {
        struct Payload: Decodable {
            let code: String?
            let message: String?
        }
        let data: Payload
    }
}

// MARK: - Errors

public enum AdminError: Error, LocalizedError, Sendable, Equatable {
    case unauthorized
    case forbidden(code: String, message: String)
    case mfaRequired
    case stepUpRequired
    case reauthRequired
    case rateLimited(retryAfterSeconds: Int?)
    case invalidRequest(code: String, message: String)
    case notAdminRole
    case mfaNotEnrolled
    case keyExchangedSessionRejected
    case offline(String?)
    case invalidResponse
    case serverError(Int, String?)
    case socketClosed(code: Int, reason: String?)

    public var isSessionInvalidated: Bool {
        switch self {
        case .unauthorized, .notAdminRole, .mfaNotEnrolled, .keyExchangedSessionRejected:
            return true
        case .forbidden(let code, _):
            return code == "forbidden" || code == "revoked" || code == "admin_required"
        case .socketClosed(let code, _):
            return code == 1008
        default:
            return false
        }
    }

    public var errorDescription: String? {
        switch self {
        case .unauthorized:
            return "Sign in again to open the admin console."
        case .forbidden(_, let message):
            return message.isEmpty ? "You do not have permission for that admin action." : message
        case .mfaRequired:
            return "Enter your multi-factor verification code to continue."
        case .stepUpRequired:
            return "Confirm your identity to continue."
        case .reauthRequired:
            return "Your recent sign-in expired. Confirm your identity to continue."
        case .rateLimited(let retry):
            if let retry, retry > 0 {
                return "Too many requests. Try again in \(retry) seconds."
            }
            return "Too many requests. Try again shortly."
        case .invalidRequest(_, let message):
            return message.isEmpty ? "The request was not accepted." : message
        case .notAdminRole:
            return "This account does not have owner or admin access."
        case .mfaNotEnrolled:
            return "Multi-factor authentication must be enrolled for admin access."
        case .keyExchangedSessionRejected:
            return "Admin access requires interactive sign-in with email, password, and MFA."
        case .offline(let detail):
            return (detail?.isEmpty == false) ? detail : "Unable to reach ZDR.sh right now."
        case .invalidResponse:
            return "Unexpected response from ZDR.sh."
        case .serverError(let status, let message):
            if let message, !message.isEmpty { return message }
            return "Server returned status \(status)."
        case .socketClosed(let code, let reason):
            if code == 1008 {
                return "Admin session ended or permissions changed."
            }
            return (reason?.isEmpty == false) ? reason : "Live stream disconnected."
        }
    }
}

// MARK: - Flexible Numeric Decoding

private extension KeyedDecodingContainer {
    func decodeFlexibleDouble(forKey key: Key) -> Double? {
        if let value = try? decodeIfPresent(Double.self, forKey: key) {
            return value.isFinite ? value : nil
        }
        if let text = try? decodeIfPresent(String.self, forKey: key),
           let parsed = Double(text.trimmingCharacters(in: .whitespacesAndNewlines)),
           parsed.isFinite {
            return parsed
        }
        return nil
    }

    func decodeFlexibleInt64(forKey key: Key) -> Int64? {
        if let value = try? decodeIfPresent(Int64.self, forKey: key) {
            return value
        }
        if let text = try? decodeIfPresent(String.self, forKey: key),
           let parsed = Int64(text.trimmingCharacters(in: .whitespacesAndNewlines)) {
            return parsed
        }
        return nil
    }

    func decodeFlexibleInt(forKey key: Key) -> Int? {
        guard let value = decodeFlexibleInt64(forKey: key),
              value >= Int64(Int.min),
              value <= Int64(Int.max) else {
            return nil
        }
        return Int(value)
    }
}
