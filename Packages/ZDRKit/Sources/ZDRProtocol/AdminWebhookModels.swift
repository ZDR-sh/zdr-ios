import Foundation

// MARK: - Outbound admin webhook (`/api/admin/webhook*`, backend v7.123)

/// The closed set of admin event kinds an endpoint may subscribe to
/// (`adminwebhook.Events`). The server refuses an empty, duplicate or unknown
/// list with 400 `invalid_webhook`.
public enum AdminWebhookEvent: String, Sendable, Equatable, CaseIterable, Identifiable {
    case depositDetected = "deposit_detected"
    case depositCredited = "deposit_credited"
    case planActivated = "plan_activated"
    case planRenewed = "plan_renewed"
    case planCanceled = "plan_canceled"
    case paymentRefunded = "payment_refunded"
    case paymentDisputed = "payment_disputed"
    case providerWarning = "provider_warning"

    public var id: String { rawValue }

    public var displayLabel: String {
        switch self {
        case .depositDetected: return "Deposit detected"
        case .depositCredited: return "Deposit credited"
        case .planActivated: return "Plan activated"
        case .planRenewed: return "Plan renewed"
        case .planCanceled: return "Plan canceled"
        case .paymentRefunded: return "Payment refunded"
        case .paymentDisputed: return "Payment disputed"
        case .providerWarning: return "Provider warning"
        }
    }

    /// Label for a raw wire string, keeping an unknown future kind readable.
    public static func label(for raw: String) -> String {
        AdminWebhookEvent(rawValue: raw)?.displayLabel ?? raw
    }
}

/// The endpoint view answered by `GET /api/admin/webhook` and by the save,
/// rotate and delete answers. `verifying_key` is the ML-DSA-65 public key
/// (base64url) and `key_id` its 16 hex character digest.
public struct AdminWebhookEndpoint: Codable, Sendable, Equatable {
    public let url: String
    public let events: [String]
    public let enabled: Bool
    public let verifyingKey: String
    public let keyID: String
    public let hasSecret: Bool
    public let consecutiveFailures: Int
    public let lastSuccessAt: String?
    public let lastFailureAt: String?
    public let previousVerifyingKey: String?
    public let previousKeyID: String?
    public let previousExpiresAt: String?
    public let updatedAt: String?

    public init(
        url: String = "",
        events: [String] = [],
        enabled: Bool = false,
        verifyingKey: String = "",
        keyID: String = "",
        hasSecret: Bool = false,
        consecutiveFailures: Int = 0,
        lastSuccessAt: String? = nil,
        lastFailureAt: String? = nil,
        previousVerifyingKey: String? = nil,
        previousKeyID: String? = nil,
        previousExpiresAt: String? = nil,
        updatedAt: String? = nil
    ) {
        self.url = url
        self.events = events
        self.enabled = enabled
        self.verifyingKey = verifyingKey
        self.keyID = keyID
        self.hasSecret = hasSecret
        self.consecutiveFailures = consecutiveFailures
        self.lastSuccessAt = lastSuccessAt
        self.lastFailureAt = lastFailureAt
        self.previousVerifyingKey = previousVerifyingKey
        self.previousKeyID = previousKeyID
        self.previousExpiresAt = previousExpiresAt
        self.updatedAt = updatedAt
    }

    private enum CodingKeys: String, CodingKey {
        case url, events, enabled
        case verifyingKey = "verifying_key"
        case keyID = "key_id"
        case hasSecret = "has_secret"
        case consecutiveFailures = "consecutive_failures"
        case lastSuccessAt = "last_success_at"
        case lastFailureAt = "last_failure_at"
        case previousVerifyingKey = "previous_verifying_key"
        case previousKeyID = "previous_key_id"
        case previousExpiresAt = "previous_expires_at"
        case updatedAt = "updated_at"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        url = (try? c.decodeIfPresent(String.self, forKey: .url)) ?? ""
        events = (try? c.decodeIfPresent([String].self, forKey: .events)) ?? []
        enabled = (try? c.decodeIfPresent(Bool.self, forKey: .enabled)) ?? false
        verifyingKey = (try? c.decodeIfPresent(String.self, forKey: .verifyingKey)) ?? ""
        keyID = (try? c.decodeIfPresent(String.self, forKey: .keyID)) ?? ""
        hasSecret = (try? c.decodeIfPresent(Bool.self, forKey: .hasSecret)) ?? false
        consecutiveFailures = (try? c.decodeIfPresent(Int.self, forKey: .consecutiveFailures)) ?? 0
        lastSuccessAt = try? c.decodeIfPresent(String.self, forKey: .lastSuccessAt)
        lastFailureAt = try? c.decodeIfPresent(String.self, forKey: .lastFailureAt)
        previousVerifyingKey = try? c.decodeIfPresent(String.self, forKey: .previousVerifyingKey)
        previousKeyID = try? c.decodeIfPresent(String.self, forKey: .previousKeyID)
        previousExpiresAt = try? c.decodeIfPresent(String.self, forKey: .previousExpiresAt)
        updatedAt = try? c.decodeIfPresent(String.self, forKey: .updatedAt)
    }
}

/// Answer shape of `GET`, `PUT /api/admin/webhook`, `POST .../rotate`.
/// `endpoint` is absent on `GET` when no webhook is configured. `hmac_secret`
/// is answered once, by a create/update that minted it and by a rotate.
public struct AdminWebhookAnswer: Codable, Sendable, Equatable {
    public let endpoint: AdminWebhookEndpoint?
    public let hmacSecret: String?
    public let verifyingKey: String?

    public init(
        endpoint: AdminWebhookEndpoint? = nil,
        hmacSecret: String? = nil,
        verifyingKey: String? = nil
    ) {
        self.endpoint = endpoint
        self.hmacSecret = hmacSecret
        self.verifyingKey = verifyingKey
    }

    private enum CodingKeys: String, CodingKey {
        case endpoint
        case hmacSecret = "hmac_secret"
        case verifyingKey = "verifying_key"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        endpoint = try? c.decodeIfPresent(AdminWebhookEndpoint.self, forKey: .endpoint)
        hmacSecret = try? c.decodeIfPresent(String.self, forKey: .hmacSecret)
        verifyingKey = try? c.decodeIfPresent(String.self, forKey: .verifyingKey)
    }
}

/// `POST /api/admin/webhook/test` answer. `status` is a delivery row status
/// (`delivered`, `pending`, `failed`, `gone`); `detail` carries the last error.
public struct AdminWebhookTestAnswer: Codable, Sendable, Equatable {
    public let status: String
    public let detail: String?
    public let attempts: Int

    public init(status: String = "", detail: String? = nil, attempts: Int = 0) {
        self.status = status
        self.detail = detail
        self.attempts = attempts
    }

    public var isDelivered: Bool { status.lowercased() == "delivered" }

    private enum CodingKeys: String, CodingKey {
        case status, detail, attempts
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        status = (try? c.decodeIfPresent(String.self, forKey: .status)) ?? ""
        detail = try? c.decodeIfPresent(String.self, forKey: .detail)
        attempts = (try? c.decodeIfPresent(Int.self, forKey: .attempts)) ?? 0
    }
}

/// One row of `GET /api/admin/webhook/deliveries` (the server returns the
/// newest 50).
public struct AdminWebhookDelivery: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let eventID: Int64?
    public let eventKind: String
    public let status: String
    public let attempts: Int
    public let lastError: String
    public let nextAt: String?
    public let createdAt: String?

    public init(
        id: String = "",
        eventID: Int64? = nil,
        eventKind: String = "",
        status: String = "",
        attempts: Int = 0,
        lastError: String = "",
        nextAt: String? = nil,
        createdAt: String? = nil
    ) {
        self.id = id
        self.eventID = eventID
        self.eventKind = eventKind
        self.status = status
        self.attempts = attempts
        self.lastError = lastError
        self.nextAt = nextAt
        self.createdAt = createdAt
    }

    private enum CodingKeys: String, CodingKey {
        case id, status, attempts
        case eventID = "event_id"
        case eventKind = "event_kind"
        case lastError = "last_error"
        case nextAt = "next_at"
        case createdAt = "created_at"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decodeIfPresent(String.self, forKey: .id)) ?? ""
        if let value = try? c.decodeIfPresent(Int64.self, forKey: .eventID) {
            eventID = value
        } else if let text = try? c.decodeIfPresent(String.self, forKey: .eventID) {
            eventID = Int64(text)
        } else {
            eventID = nil
        }
        eventKind = (try? c.decodeIfPresent(String.self, forKey: .eventKind)) ?? ""
        status = (try? c.decodeIfPresent(String.self, forKey: .status)) ?? ""
        attempts = (try? c.decodeIfPresent(Int.self, forKey: .attempts)) ?? 0
        lastError = (try? c.decodeIfPresent(String.self, forKey: .lastError)) ?? ""
        nextAt = try? c.decodeIfPresent(String.self, forKey: .nextAt)
        createdAt = try? c.decodeIfPresent(String.self, forKey: .createdAt)
    }
}

/// Editor state for `PUT /api/admin/webhook`: `{url, events, enabled}`.
public struct AdminWebhookDraft: Sendable, Equatable {
    public var url: String
    public var events: [String]
    public var enabled: Bool

    public init(url: String = "", events: [String] = [], enabled: Bool = true) {
        self.url = url
        self.events = events
        self.enabled = enabled
    }

    public init(endpoint: AdminWebhookEndpoint) {
        url = endpoint.url
        events = endpoint.events
        enabled = endpoint.enabled
    }

    public var normalized: AdminWebhookDraft {
        var seen = Set<String>()
        let unique = events.filter { seen.insert($0).inserted }
        return AdminWebhookDraft(
            url: url.trimmingCharacters(in: .whitespacesAndNewlines),
            events: unique,
            enabled: enabled
        )
    }

    /// Client-side preflight. The server re-validates the URL (https only,
    /// SSRF-safe) and refuses anything unknown; this only catches the obvious
    /// empty form so the owner gets a sentence instead of a round trip.
    public var validationMessage: String? {
        let draft = normalized
        if draft.url.isEmpty {
            return "Enter the webhook URL."
        }
        if !draft.url.lowercased().hasPrefix("https://") {
            return "The webhook URL must start with https://."
        }
        if draft.events.isEmpty {
            return "Select at least one event."
        }
        return nil
    }
}
