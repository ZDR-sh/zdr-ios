import Foundation
import LocalAuthentication
import UniformTypeIdentifiers
#if canImport(UIKit)
import UIKit
#endif

// MARK: - Approval Display Sanitizer (Trojan Source / Bidi / Tag / ANSI Defense)

public struct SanitizedTextResult: Sendable, Equatable {
    public let displayText: String
    public let detectedHiddenCharacters: Bool
    public let findingsCount: Int
    public let warningMessage: String?

    public init(
        displayText: String,
        detectedHiddenCharacters: Bool,
        findingsCount: Int,
        warningMessage: String?
    ) {
        self.displayText = displayText
        self.detectedHiddenCharacters = detectedHiddenCharacters
        self.findingsCount = findingsCount
        self.warningMessage = warningMessage
    }
}

/// Reveals hidden Unicode Bidi overrides, Tag scalars, zero-width spoofing characters,
/// and ANSI terminal escape sequences without mutating the original command string.
public enum ApprovalSanitizer: Sendable {
    public static func sanitizeForDisplay(_ raw: String) -> SanitizedTextResult {
        let scalars = Array(raw.unicodeScalars)
        var output = ""
        output.reserveCapacity(raw.count)
        var findings = 0
        var i = 0

        while i < scalars.count {
            let s = scalars[i]
            let v = s.value

            // Detect ANSI CSI escape sequences: ESC '[' <params> <final byte 0x40...0x7E>
            if v == 0x1B && i + 1 < scalars.count && scalars[i + 1].value == 0x5B {
                var j = i + 2
                while j < scalars.count {
                    let cj = scalars[j].value
                    if cj >= 0x40 && cj <= 0x7E {
                        j += 1
                        break
                    }
                    if !(cj >= 0x20 && cj <= 0x3F) {
                        break
                    }
                    j += 1
                }
                output.append("[ESC]")
                findings += 1
                i = j
                continue
            }

            if isHiddenOrSpoofingScalar(v) {
                output.append(formatScalarMarker(v))
                findings += 1
                i += 1
                continue
            }

            output.unicodeScalars.append(s)
            i += 1
        }

        let detected = findings > 0
        return SanitizedTextResult(
            displayText: output,
            detectedHiddenCharacters: detected,
            findingsCount: findings,
            warningMessage: detected ? "Hidden formatting characters were detected and revealed." : nil
        )
    }

    private static func isHiddenOrSpoofingScalar(_ v: UInt32) -> Bool {
        // Unicode Bidi overrides, isolates, and direction marks (Trojan Source)
        if (0x202A...0x202E).contains(v) || (0x2066...0x2069).contains(v) {
            return true
        }
        if v == 0x200E || v == 0x200F || v == 0x061C {
            return true
        }
        // Unicode Tag block (invisible prompt-injection carrier)
        if (0xE0000...0xE007F).contains(v) {
            return true
        }
        // Zero-width & invisible joiners / soft hyphen / BOM
        if (0x200B...0x200D).contains(v) || v == 0xFEFF || v == 0x00AD || v == 0x2060 {
            return true
        }
        // C0 & C1 controls except LF (\n) and TAB (\t)
        if v <= 0x1F && v != 0x0A && v != 0x09 {
            return true
        }
        if (0x7F...0x9F).contains(v) {
            return true
        }
        return false
    }

    private static func formatScalarMarker(_ v: UInt32) -> String {
        let hex = String(v, radix: 16, uppercase: true)
        let padded = hex.count < 4 ? String(repeating: "0", count: 4 - hex.count) + hex : hex
        return "[U+\(padded)]"
    }
}

// MARK: - Biometric Gate for High/Critical Approvals

public protocol BiometricAuthenticating: Sendable {
    func confirmHighRiskApproval(reason: String) async throws -> Bool
}

/// Evaluates a fresh Face ID / Touch ID / device passcode check with zero unlock reuse duration.
public actor BiometricApprovalGate: BiometricAuthenticating {
    private let allowSimulatorBypassWhenUnenrolled: Bool

    public init(allowSimulatorBypassWhenUnenrolled: Bool = true) {
        self.allowSimulatorBypassWhenUnenrolled = allowSimulatorBypassWhenUnenrolled
    }

    public func confirmHighRiskApproval(reason: String) async throws -> Bool {
        let context = LAContext()
        context.touchIDAuthenticationAllowableReuseDuration = 0
        context.localizedCancelTitle = "Cancel"

        var authError: NSError?
        #if targetEnvironment(simulator)
        // On iOS Simulator, `.deviceOwnerAuthentication` may report available even with no
        // biometrics enrolled and time out waiting for a system passcode dialog in headless/CI runs.
        // If Face ID/Touch ID is explicitly enrolled in Simulator, evaluate it; otherwise allow
        // Simulator fallback when configured (physical hold-to-confirm still enforces timing).
        if allowSimulatorBypassWhenUnenrolled && !context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &authError) {
            return true
        }
        #endif

        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &authError) else {
            throw ZDRCryptoError.deviceAuthenticationUnavailable
        }

        return try await context.evaluatePolicy(
            .deviceOwnerAuthentication,
            localizedReason: reason
        )
    }
}

// MARK: - Secret Scanner (Parity with zdr-policy::SecretScanner)

public enum SecretScanner: Sendable {
    private struct Rule: Sendable {
        let label: String
        let pattern: String
        let caseInsensitive: Bool
    }

    private static let rules: [Rule] = [
        Rule(label: "zdr-key", pattern: #"\b(zdr[_-][A-Za-z0-9_\-]{20,}|duck-[A-Za-z0-9_\-]{20,})\b"#, caseInsensitive: false),
        Rule(label: "openai-or-anthropic", pattern: #"\bsk-[A-Za-z0-9_\-]{20,}\b"#, caseInsensitive: false),
        Rule(label: "github-token", pattern: #"\b(ghp_[A-Za-z0-9]{24,}|github_pat_[A-Za-z0-9_]{24,})\b"#, caseInsensitive: false),
        Rule(label: "aws-access-key", pattern: #"\bAKIA[0-9A-Z]{16}\b"#, caseInsensitive: false),
        Rule(label: "private-key-pem", pattern: #"-----BEGIN [A-Z0-9 ]*PRIVATE KEY-----[\s\S]*?-----END [A-Z0-9 ]*PRIVATE KEY-----"#, caseInsensitive: false),
        Rule(label: "bearer-header", pattern: #"Authorization:\s*Bearer\s+[A-Za-z0-9._\-]{16,}"#, caseInsensitive: true)
    ]

    public static func redact(_ input: String) -> (redacted: String, matchedKinds: [String]) {
        var current = input
        var matchedKinds: [String] = []

        for rule in rules {
            let options: NSRegularExpression.Options = rule.caseInsensitive ? [.caseInsensitive] : []
            guard let regex = try? NSRegularExpression(pattern: rule.pattern, options: options) else {
                continue
            }
            let nsRange = NSRange(current.startIndex..<current.endIndex, in: current)
            if regex.firstMatch(in: current, options: [], range: nsRange) != nil {
                matchedKinds.append(rule.label)
                current = regex.stringByReplacingMatches(
                    in: current,
                    options: [],
                    range: nsRange,
                    withTemplate: "[REDACTED:\(rule.label)]"
                )
            }
        }
        return (current, matchedKinds)
    }
}

// MARK: - Local-Only Auto-Expiring Pasteboard

public enum SafePasteboard: Sendable {
    @MainActor
    public static func copySensitive(_ value: String, expirationSeconds: TimeInterval = 60) {
        #if canImport(UIKit)
        let expiry = Date().addingTimeInterval(max(1, expirationSeconds))
        UIPasteboard.general.setItems(
            [[UTType.utf8PlainText.identifier: value]],
            options: [
                .localOnly: true,
                .expirationDate: expiry
            ]
        )
        #endif
    }
}

// MARK: - Strict URL Validator for Untrusted LLM Markdown & Device Login

public struct ValidatedExternalURL: Sendable, Equatable {
    public let url: URL
    public let displayHost: String
    public let isPunycodeHost: Bool
}

public enum SafeURLValidator: Sendable {
    private static func containsDangerousURLScalar(_ string: String) -> Bool {
        for scalar in string.unicodeScalars {
            let v = scalar.value
            if v <= 0x1F || (v >= 0x7F && v <= 0x9F) { return true }
            if (0x202A...0x202E).contains(v) || (0x2066...0x2069).contains(v) { return true }
            if v == 0x200E || v == 0x200F || v == 0x061C { return true }
            if (0x200B...0x200D).contains(v) || v == 0xFEFF || v == 0x00AD || v == 0x2060 { return true }
            if (0xE0000...0xE007F).contains(v) { return true }
        }
        return false
    }

    /// Only permits `https://` links without embedded credentials or control/bidi/zero-width characters.
    /// Blocks `javascript:`, `file:`, `data:`, `tel:`, `sms:`, `http:`, and `zdr:` deep links in LLM text.
    public static func validateExternalLink(_ raw: String) -> ValidatedExternalURL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              trimmed.utf8.count <= 2048,
              !containsDangerousURLScalar(trimmed)
        else {
            return nil
        }
        guard let components = URLComponents(string: trimmed),
              components.scheme?.lowercased() == "https",
              components.user == nil,
              components.password == nil,
              let host = components.host,
              !host.isEmpty,
              let url = components.url
        else {
            return nil
        }
        let lowerHost = host.lowercased()
        let encodedHost = (components.encodedHost ?? host).lowercased()
        let hasPunycodeLabel = encodedHost.split(separator: ".").contains { $0.hasPrefix("xn--") }
        let hasNonASCIIHost = !lowerHost.utf8.allSatisfy { $0 < 0x80 }
        let isPunycode = hasPunycodeLabel || hasNonASCIIHost
        return ValidatedExternalURL(
            url: url,
            displayHost: isPunycode ? encodedHost : lowerHost,
            isPunycodeHost: isPunycode
        )
    }

    /// Strictly verifies RFC 8628 Device Login verification URLs belong to `https://zdr.sh/app/device`
    /// (exact segment or sub-path), rejecting path traversal, encoded dots, backslashes, credentials, and spoofing scalars.
    public static func validateDeviceLoginVerificationURL(_ url: URL) -> Bool {
        let rawString = url.absoluteString
        guard !rawString.isEmpty,
              rawString.utf8.count <= 2048,
              !containsDangerousURLScalar(rawString)
        else {
            return false
        }
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.scheme?.lowercased() == "https",
              components.host?.lowercased() == "zdr.sh",
              components.port == nil,
              components.user == nil,
              components.password == nil
        else {
            return false
        }

        let rawEncodedPath = components.percentEncodedPath.lowercased()
        let rawDecodedPath = components.path.lowercased()
        if rawEncodedPath.contains("..")
            || rawEncodedPath.contains("%2e")
            || rawEncodedPath.contains("\\")
            || rawEncodedPath.contains("%5c")
            || rawDecodedPath.contains("..")
            || rawDecodedPath.contains("\\")
        {
            return false
        }

        let normalized = url.standardized.path
        return normalized == "/app/device" || normalized.hasPrefix("/app/device/")
    }
}
