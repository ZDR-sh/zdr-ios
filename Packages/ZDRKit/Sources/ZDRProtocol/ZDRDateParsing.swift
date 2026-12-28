import Foundation
import os

// MARK: - Shared RFC3339 / ISO-8601 Date Parsing

/// Thread-safe shared RFC3339 / ISO-8601 date parser for server timestamps.
/// Handles both fractional-second instants (such as Go's RFC3339Nano) and whole-second
/// RFC3339 strings without allocating an `ISO8601DateFormatter` per SwiftUI render.
public enum ZDRDateParsing: Sendable {
    private final class Formatters: @unchecked Sendable {
        let fractional: ISO8601DateFormatter
        let standard: ISO8601DateFormatter

        init() {
            let fractionalFormatter = ISO8601DateFormatter()
            fractionalFormatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            self.fractional = fractionalFormatter

            let standardFormatter = ISO8601DateFormatter()
            standardFormatter.formatOptions = [.withInternetDateTime]
            self.standard = standardFormatter
        }
    }

    private static let lock = OSAllocatedUnfairLock(initialState: Formatters())

    public static func parse(_ raw: String) -> Date? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != "0001-01-01T00:00:00Z" else {
            return nil
        }
        return lock.withLock { formatters in
            if let date = formatters.fractional.date(from: trimmed) {
                return date
            }
            return formatters.standard.date(from: trimmed)
        }
    }
}
