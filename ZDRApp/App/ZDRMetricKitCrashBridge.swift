import Foundation
import ZDRCrypto
#if canImport(MetricKit)
import MetricKit
#endif
import ZDRProtocol

/// Normalized, privacy-minimized snapshot of an iOS MetricKit diagnostic record.
/// Contains only version, OS crash/hang/disk-write metadata, and numeric signals —
/// never user prompts, filenames, stack payloads, or device identifiers.
struct ZDRMetricKitDiagnosticSnapshot: Equatable, Sendable {
    enum Kind: String, Sendable {
        case crash
        case hang
        case diskWrite = "disk_write"
    }

    let kind: Kind
    let applicationVersion: String
    let signal: Int?
    let exceptionType: Int?
    let exceptionCode: Int?
    let exceptionReason: String?
    let terminationReason: String?
    let hangDurationMS: Int64?
    let writesCausedMB: Double?

    init(
        kind: Kind,
        applicationVersion: String,
        signal: Int? = nil,
        exceptionType: Int? = nil,
        exceptionCode: Int? = nil,
        exceptionReason: String? = nil,
        terminationReason: String? = nil,
        hangDurationMS: Int64? = nil,
        writesCausedMB: Double? = nil
    ) {
        self.kind = kind
        self.applicationVersion = applicationVersion
        self.signal = signal
        self.exceptionType = exceptionType
        self.exceptionCode = exceptionCode
        self.exceptionReason = exceptionReason
        self.terminationReason = terminationReason
        self.hangDurationMS = hangDurationMS
        self.writesCausedMB = writesCausedMB
    }
}

#if canImport(MetricKit)
/// Process-immortal `MXMetricManagerSubscriber` proxy that registers once with
/// `MXMetricManager.shared` and routes payloads to active bridges under a lock.
/// Avoids calling `MXMetricManager.shared.remove(_:)` during Swift `deinit`, which
/// otherwise races with MetricKit's async internal `NSHashTable` queue.
internal final class ZDRSystemMetricKitRouter: NSObject, MXMetricManagerSubscriber, @unchecked Sendable {
    static let shared = ZDRSystemMetricKitRouter()

    private struct WeakBridgeBox {
        weak var bridge: ZDRMetricKitCrashBridge?
    }

    private let lock = NSLock()
    private var hasRegisteredWithSystem = false
    private var bridges: [ObjectIdentifier: WeakBridgeBox] = [:]

    func register(_ bridge: ZDRMetricKitCrashBridge) {
        let shouldAddToSystem = lock.withLock { () -> Bool in
            bridges[ObjectIdentifier(bridge)] = WeakBridgeBox(bridge: bridge)
            guard !hasRegisteredWithSystem else { return false }
            hasRegisteredWithSystem = true
            return true
        }
        if shouldAddToSystem {
            MXMetricManager.shared.add(self)
        }
    }

    func unregister(_ id: ObjectIdentifier) {
        lock.withLock {
            _ = bridges.removeValue(forKey: id)
        }
    }

    func didReceive(_ payloads: [MXDiagnosticPayload]) {
        let activeBridges: [ZDRMetricKitCrashBridge] = lock.withLock {
            bridges = bridges.filter { $0.value.bridge != nil }
            return bridges.values.compactMap(\.bridge)
        }
        for bridge in activeBridges {
            bridge.didReceive(payloads)
        }
    }
}
#endif

/// Bridges Apple `MXMetricManager` crash, hang, and disk-write diagnostics into
/// `ZDRClientTelemetryReporter` using privacy-minimized, scrubbed metadata only.
final class ZDRMetricKitCrashBridge: NSObject, @unchecked Sendable {
    private let lock = NSLock()
    private let reporter: ZDRClientTelemetryReporter
    private let onStart: (ZDRMetricKitCrashBridge) -> Void
    private let onStop: (ObjectIdentifier) -> Void
    private var isStarted = false

    init(
        reporter: ZDRClientTelemetryReporter,
        onStart: ((ZDRMetricKitCrashBridge) -> Void)? = nil,
        onStop: ((ObjectIdentifier) -> Void)? = nil
    ) {
        self.reporter = reporter
        #if canImport(MetricKit)
        self.onStart = onStart ?? { bridge in
            ZDRSystemMetricKitRouter.shared.register(bridge)
        }
        self.onStop = onStop ?? { bridgeID in
            ZDRSystemMetricKitRouter.shared.unregister(bridgeID)
        }
        #else
        self.onStart = onStart ?? { _ in }
        self.onStop = onStop ?? { _ in }
        #endif
        super.init()
    }

    deinit {
        stop()
    }

    func start() {
        let shouldStart = lock.withLock { () -> Bool in
            guard !isStarted else { return false }
            isStarted = true
            return true
        }
        if shouldStart {
            onStart(self)
        }
    }

    func stop() {
        let shouldStop = lock.withLock { () -> Bool in
            guard isStarted else { return false }
            isStarted = false
            return true
        }
        if shouldStop {
            onStop(ObjectIdentifier(self))
        }
    }

    func processSnapshots(_ snapshots: [ZDRMetricKitDiagnosticSnapshot]) {
        for snapshot in snapshots {
            var context: [String: ZDRTelemetryContextValue] = [
                "diag_kind": .string(snapshot.kind.rawValue),
                "app_version": .string(snapshot.applicationVersion)
            ]

            switch snapshot.kind {
            case .crash:
                if let signal = snapshot.signal {
                    context["signal"] = .int(Int64(signal))
                }
                if let exceptionType = snapshot.exceptionType {
                    context["exception_type"] = .int(Int64(exceptionType))
                }
                if let exceptionCode = snapshot.exceptionCode {
                    context["exception_code"] = .int(Int64(exceptionCode))
                }
                // MetricKit's human-readable exceptionReason is the only way
                // to attribute a Swift trap (signal 5) without a full stack.
                // Scrub secrets/emails/paths and cap it before telemetry.
                let rawExceptionReason = snapshot.exceptionReason?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let exceptionReason = rawExceptionReason.flatMap { raw -> String? in
                    let cleaned = SecretScanner.redact(raw).redacted
                        .components(separatedBy: .whitespacesAndNewlines)
                        .filter { !$0.isEmpty }
                        .joined(separator: " ")
                    guard !cleaned.isEmpty else { return nil }
                    return String(cleaned.prefix(240))
                }
                if let exceptionReason {
                    context["exception_reason"] = .string(exceptionReason)
                }
                let reason = snapshot.terminationReason?.trimmingCharacters(in: .whitespacesAndNewlines)
                let summary = (reason?.isEmpty == false)
                    ? reason!
                    : (exceptionReason ?? "MetricKit crash diagnostic")
                reporter.record(
                    category: .crash,
                    errorCode: "crash.metrickit_crash",
                    summary: summary,
                    context: context
                )

            case .hang:
                if let hangDurationMS = snapshot.hangDurationMS, hangDurationMS >= 0 {
                    context["hang_ms"] = .int(hangDurationMS)
                }
                reporter.record(
                    category: .crash,
                    errorCode: "crash.metrickit_hang",
                    summary: "Main-thread hang detected by MetricKit",
                    context: context
                )

            case .diskWrite:
                if let writesCausedMB = snapshot.writesCausedMB, writesCausedMB.isFinite, writesCausedMB >= 0 {
                    context["writes_mb"] = .double((writesCausedMB * 100.0).rounded() / 100.0)
                }
                reporter.record(
                    category: .crash,
                    errorCode: "crash.metrickit_disk_write",
                    summary: "Excessive disk writes detected by MetricKit",
                    context: context
                )
            }
        }
    }

    #if canImport(MetricKit)
    func didReceive(_ payloads: [MXDiagnosticPayload]) {
        let snapshots: [ZDRMetricKitDiagnosticSnapshot] = payloads.flatMap { payload in
            let crashes = (payload.crashDiagnostics ?? []).map {
                ZDRMetricKitDiagnosticSnapshot(
                    kind: .crash,
                    applicationVersion: $0.applicationVersion,
                    signal: $0.signal?.intValue,
                    exceptionType: $0.exceptionType?.intValue,
                    exceptionCode: $0.exceptionCode?.intValue,
                    exceptionReason: $0.exceptionReason?.composedMessage,
                    terminationReason: $0.terminationReason
                )
            }
            let hangs = (payload.hangDiagnostics ?? []).map {
                ZDRMetricKitDiagnosticSnapshot(
                    kind: .hang,
                    applicationVersion: $0.applicationVersion,
                    hangDurationMS: Int64($0.hangDuration.converted(to: .milliseconds).value.rounded())
                )
            }
            let diskWrites = (payload.diskWriteExceptionDiagnostics ?? []).map {
                ZDRMetricKitDiagnosticSnapshot(
                    kind: .diskWrite,
                    applicationVersion: $0.applicationVersion,
                    writesCausedMB: $0.totalWritesCaused.converted(to: .megabytes).value
                )
            }
            return crashes + hangs + diskWrites
        }
        processSnapshots(snapshots)
    }
    #endif
}
