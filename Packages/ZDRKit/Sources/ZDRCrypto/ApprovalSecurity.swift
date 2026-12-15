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

public struct SanitizedApprovalBundle: Sendable, Equatable {
    public let command: SanitizedTextResult
    public let path: SanitizedTextResult?
    public let unifiedDiff: SanitizedTextResult?

    public var detectedHiddenCharacters: Bool {
        command.detectedHiddenCharacters
            || (path?.detectedHiddenCharacters ?? false)
            || (unifiedDiff?.detectedHiddenCharacters ?? false)
    }

    public var totalFindingsCount: Int {
        command.findingsCount
            + (path?.findingsCount ?? 0)
            + (unifiedDiff?.findingsCount ?? 0)
    }
}

/// Reveals hidden Unicode Bidi overrides, Tag scalars, zero-width spoofing characters,
/// and ANSI CSI/OSC terminal escape sequences without mutating the original command string.
public enum ApprovalSanitizer: Sendable {
    public static func sanitizeApproval(
        command: String,
        path: String? = nil,
        unifiedDiff: String? = nil
    ) -> SanitizedApprovalBundle {
        SanitizedApprovalBundle(
            command: sanitizeForDisplay(command),
            path: path.map(sanitizeForDisplay),
            unifiedDiff: unifiedDiff.map(sanitizeForDisplay)
        )
    }

    public static func sanitizeForDisplay(_ raw: String) -> SanitizedTextResult {
        let scalars = raw.unicodeScalars
        // Zero-allocation fast path for clean inputs (common case).
        var needsSanitization = false
        for s in scalars {
            let v = s.value
            if v == 0x1B || isHiddenOrSpoofingScalar(v) {
                needsSanitization = true
                break
            }
        }
        if !needsSanitization {
            return SanitizedTextResult(
                displayText: raw,
                detectedHiddenCharacters: false,
                findingsCount: 0,
                warningMessage: nil
            )
        }

        var output = ""
        output.reserveCapacity(raw.utf8.count)
        var findings = 0
        var i = scalars.startIndex

        while i < scalars.endIndex {
            let s = scalars[i]
            let v = s.value

            // Detect ANSI CSI (ESC '[' ... final) and OSC (ESC ']' ... BEL / ST) escape sequences.
            if v == 0x1B {
                let next = scalars.index(after: i)
                if next < scalars.endIndex && scalars[next].value == 0x5B {
                    var j = scalars.index(after: next)
                    while j < scalars.endIndex {
                        let cj = scalars[j].value
                        if cj >= 0x40 && cj <= 0x7E {
                            j = scalars.index(after: j)
                            break
                        }
                        if !(cj >= 0x20 && cj <= 0x3F) {
                            break
                        }
                        j = scalars.index(after: j)
                    }
                    output.append("[ESC]")
                    findings += 1
                    i = j
                    continue
                }
                if next < scalars.endIndex && scalars[next].value == 0x5D {
                    var j = scalars.index(after: next)
                    while j < scalars.endIndex {
                        let cj = scalars[j].value
                        if cj == 0x07 || cj == 0x9C {
                            j = scalars.index(after: j)
                            break
                        }
                        if cj == 0x0A {
                            break
                        }
                        if cj == 0x1B {
                            let afterEsc = scalars.index(after: j)
                            if afterEsc < scalars.endIndex && scalars[afterEsc].value == 0x5C {
                                j = scalars.index(after: afterEsc)
                                break
                            }
                        }
                        j = scalars.index(after: j)
                    }
                    output.append("[ESC]")
                    findings += 1
                    i = j
                    continue
                }
            }

            if isHiddenOrSpoofingScalar(v) {
                output.append(formatScalarMarker(v))
                findings += 1
                i = scalars.index(after: i)
                continue
            }

            output.unicodeScalars.append(s)
            i = scalars.index(after: i)
        }

        return SanitizedTextResult(
            displayText: output,
            detectedHiddenCharacters: true,
            findingsCount: findings,
            warningMessage: "Hidden formatting characters were detected and revealed."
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

internal protocol BiometricAuthContext: AnyObject {
    var touchIDAuthenticationAllowableReuseDuration: TimeInterval { get set }
    var localizedCancelTitle: String? { get set }
    func canEvaluatePolicy(_ policy: LAPolicy, error: NSErrorPointer) -> Bool
    func evaluatePolicy(_ policy: LAPolicy, localizedReason: String) async throws -> Bool
}

extension LAContext: BiometricAuthContext {}

/// Evaluates a fresh Face ID / Touch ID / device passcode check with zero unlock reuse duration.
public actor BiometricApprovalGate: BiometricAuthenticating {
    private let allowSimulatorBypassWhenUnenrolled: Bool
    private let contextFactory: @Sendable () -> any BiometricAuthContext

    public init(allowSimulatorBypassWhenUnenrolled: Bool = true) {
        self.init(
            allowSimulatorBypassWhenUnenrolled: allowSimulatorBypassWhenUnenrolled,
            contextFactory: { LAContext() }
        )
    }

    internal init(
        allowSimulatorBypassWhenUnenrolled: Bool = true,
        contextFactory: @escaping @Sendable () -> any BiometricAuthContext
    ) {
        self.allowSimulatorBypassWhenUnenrolled = allowSimulatorBypassWhenUnenrolled
        self.contextFactory = contextFactory
    }

    public func confirmHighRiskApproval(reason: String) async throws -> Bool {
        let context = contextFactory()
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
    private struct CompiledRule: @unchecked Sendable {
        let label: String
        let regex: NSRegularExpression
        let template: String
        let triggers: [[UInt8]]
        let caseInsensitiveTrigger: Bool

        init(label: String, pattern: String, caseInsensitive: Bool, triggers: [String]) {
            self.label = label
            let options: NSRegularExpression.Options = caseInsensitive ? [.caseInsensitive] : []
            self.regex = try! NSRegularExpression(pattern: pattern, options: options)
            self.template = "[REDACTED:\(label)]"
            self.triggers = triggers.map { Array((caseInsensitive ? $0.lowercased() : $0).utf8) }
            self.caseInsensitiveTrigger = caseInsensitive
        }
    }

    private static let compiledRules: [CompiledRule] = [
        CompiledRule(
            label: "zdr-key",
            pattern: #"\b(zdr[_-][A-Za-z0-9_\-]{20,}|duck-[A-Za-z0-9_\-]{20,})\b"#,
            caseInsensitive: false,
            triggers: ["zdr", "duck-"]
        ),
        CompiledRule(
            label: "openai-or-anthropic",
            pattern: #"\bsk-[A-Za-z0-9_\-]{20,}\b"#,
            caseInsensitive: false,
            triggers: ["sk-"]
        ),
        CompiledRule(
            label: "github-token",
            pattern: #"\b(ghp_[A-Za-z0-9]{24,}|github_pat_[A-Za-z0-9_]{24,})\b"#,
            caseInsensitive: false,
            triggers: ["ghp_", "github_pat_"]
        ),
        CompiledRule(
            label: "aws-access-key",
            pattern: #"\bAKIA[0-9A-Z]{16}\b"#,
            caseInsensitive: false,
            triggers: ["AKIA"]
        ),
        CompiledRule(
            label: "private-key-pem",
            pattern: #"-----BEGIN [A-Z0-9 ]*PRIVATE KEY-----[\s\S]*?-----END [A-Z0-9 ]*PRIVATE KEY-----"#,
            caseInsensitive: false,
            triggers: ["PRIVATE KEY"]
        ),
        CompiledRule(
            label: "bearer-header",
            pattern: #"Authorization:\s*Bearer\s+[A-Za-z0-9._\-]{16,}"#,
            caseInsensitive: true,
            triggers: ["bearer"]
        )
    ]

    private static func containsASCII(
        _ haystack: UnsafeBufferPointer<UInt8>,
        needle: [UInt8],
        caseInsensitive: Bool
    ) -> Bool {
        let needleCount = needle.count
        let upper = haystack.count - needleCount
        let first = needle[0]
        var i = 0
        while i <= upper {
            var b = haystack[i]
            if caseInsensitive && b >= 0x41 && b <= 0x5A { b &+= 32 }
            if b == first {
                var j = 1
                while j < needleCount {
                    var hb = haystack[i + j]
                    if caseInsensitive && hb >= 0x41 && hb <= 0x5A { hb &+= 32 }
                    if hb != needle[j] { break }
                    j += 1
                }
                if j == needleCount { return true }
            }
            i += 1
        }
        return false
    }

    public static func redact(_ input: String) -> (redacted: String, matchedKinds: [String]) {
        // Shortest possible secret match across all 6 rules is 20 ASCII bytes (AKIA + 16 chars).
        guard input.utf8.count >= 20 else {
            return (input, [])
        }
        var current = input
        let candidateMask: UInt8 = current.withUTF8 { bytes in
            var mask: UInt8 = 0
            for (idx, rule) in compiledRules.enumerated() {
                for trigger in rule.triggers {
                    if containsASCII(bytes, needle: trigger, caseInsensitive: rule.caseInsensitiveTrigger) {
                        mask |= (1 << UInt8(idx))
                        break
                    }
                }
            }
            return mask
        }
        guard candidateMask != 0 else {
            return (current, [])
        }

        var matchedKinds: [String] = []
        for (idx, rule) in compiledRules.enumerated() where (candidateMask & (1 << UInt8(idx))) != 0 {
            let nsRange = NSRange(current.startIndex..<current.endIndex, in: current)
            if rule.regex.firstMatch(in: current, options: [], range: nsRange) != nil {
                matchedKinds.append(rule.label)
                current = rule.regex.stringByReplacingMatches(
                    in: current,
                    options: [],
                    range: nsRange,
                    withTemplate: rule.template
                )
            }
        }
        return (current, matchedKinds)
    }
}

// MARK: - Local-Only Auto-Expiring Pasteboard

public enum SafePasteboard: Sendable {
    #if canImport(UIKit)
    internal static func makePasteboardOptions(
        expirationSeconds: TimeInterval,
        now: Date = Date()
    ) -> [UIPasteboard.OptionsKey: Any] {
        [
            .localOnly: true,
            .expirationDate: now.addingTimeInterval(max(1, expirationSeconds))
        ]
    }
    #endif

    @MainActor
    public static func copySensitive(_ value: String, expirationSeconds: TimeInterval = 60) {
        #if canImport(UIKit)
        UIPasteboard.general.setItems(
            [[UTType.utf8PlainText.identifier: value]],
            options: makePasteboardOptions(expirationSeconds: expirationSeconds)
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
