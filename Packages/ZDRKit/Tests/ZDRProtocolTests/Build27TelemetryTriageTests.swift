import Foundation
import Testing
import ZDRCrypto
@testable import ZDRProtocol

// MARK: - Helpers

private final class TriageTelemetrySpy: ZDRTelemetryTransporting, @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [Data] = []

    var payloads: [Data] { lock.withLock { storage } }

    func send(payload: Data, bearerToken: String?) async -> Int? {
        lock.withLock { storage.append(payload) }
        return 202
    }

    func decodedEvents() -> [[String: Any]] {
        payloads.compactMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
    }
}

private struct TriageFailingVoiceEngine: ZDRVoiceDictationEngine {
    let error: Error

    var isOnDeviceRecognitionAvailable: Bool { true }

    func startDictation(locale: Locale) -> AsyncThrowingStream<ZDRVoiceDictationEvent, Error> {
        let error = self.error
        return AsyncThrowingStream { continuation in
            continuation.finish(throwing: error)
        }
    }

    func stopDictation() async {}
    func cancelDictation() async {}
}

private struct TriageNotSignedInTransport: HostedAgentTransport {
    let error: HostedAgentError

    func bootstrapSession(force: Bool) async throws {}
    func fetchHome() async throws -> HostedAgentHome { throw error }
    func createAgent(name: String, purpose: String) async throws -> HostedAgentHome { throw error }
    func bindConversation(agentID: String) async throws -> HostedAgentConversation { throw error }
    func fetchRuns(agentID: String) async throws -> HostedAgentRunList { throw error }
    func fetchTransitions(agentID: String) async throws -> [HostedAgentTransition] { throw error }
    func fetchMessages(conversationID: String, after sequence: Int?) async throws -> HostedAgentMessagePage { throw error }
    func decideApproval(agentID: String, approvalID: String, decision: HostedAgentApprovalDecision) async throws -> HostedAgentApproval { throw error }
    func setPaused(agentID: String, paused: Bool) async throws -> HostedAgentState { throw error }
    func rebuild(agentID: String, note: String) async throws -> HostedAgentHome { throw error }
    func deleteAgent(agentID: String) async throws { throw error }
    func turn(agentID: String, conversationID: String, model: String, turnID: String, text: String) async -> HostedAgentTurnStream {
        HostedAgentTurnStream(events: AsyncThrowingStream { $0.finish() }) {}
    }
}

private func waitUntil(timeoutSeconds: Double = 3, _ condition: @Sendable () async -> Bool) async -> Bool {
    let deadline = Date().addingTimeInterval(timeoutSeconds)
    while Date() < deadline {
        if await condition() { return true }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return await condition()
}

// MARK: - Voice dictation classification

@Suite("Build 27 voice dictation telemetry classification")
struct Build27VoiceDictationTelemetryTests {
    @Test("Expected user-setting and device-locale conditions get stable reason codes")
    func expectedConditionsClassified() {
        let dictationOff = ZDRVoiceDictationError.recognitionFailed("Siri and Dictation are disabled")
        #expect(dictationOff.telemetryReason == "system_dictation_disabled")
        #expect(dictationOff.isExpectedUserCondition)
        #expect(dictationOff.requiresSettingsPermission)

        let speech = ZDRVoiceDictationError.speechPermissionDenied
        #expect(speech.telemetryReason == "speech_permission_denied")
        #expect(speech.isExpectedUserCondition)
        #expect(speech.requiresSettingsPermission)

        let mic = ZDRVoiceDictationError.microphonePermissionDenied
        #expect(mic.telemetryReason == "microphone_permission_denied")
        #expect(mic.isExpectedUserCondition)

        let onDevice = ZDRVoiceDictationError.onDeviceRecognitionUnavailable
        #expect(onDevice.telemetryReason == "on_device_unavailable")
        #expect(onDevice.isExpectedUserCondition)
        #expect(!onDevice.requiresSettingsPermission)
    }

    @Test("Transient and unknown failures stay actionable")
    func actionableFailuresStayUnexpected() {
        let audio = ZDRVoiceDictationError.audioSessionFailed
        #expect(audio.telemetryReason == "audio_session_failed")
        #expect(!audio.isExpectedUserCondition)

        let generic = ZDRVoiceDictationError.recognitionFailed("Audio route interrupted")
        #expect(generic.telemetryReason == "recognition_failed")
        #expect(!generic.isExpectedUserCondition)

        let cancelled = ZDRVoiceDictationError.cancelled
        #expect(cancelled.telemetryReason == "cancelled")
        #expect(!cancelled.isExpectedUserCondition)
    }

    @Test("mapRecognitionError carries the dictation-off classification through")
    func mappedRecognitionErrorKeepsClassification() {
        let nsError = NSError(
            domain: "kAFAssistantErrorDomain",
            code: 1110,
            userInfo: [NSLocalizedDescriptionKey: "Siri and Dictation are disabled"]
        )
        let mapped = ZDRVoiceDictationHelpers.mapRecognitionError(nsError)
        #expect(mapped.telemetryReason == "system_dictation_disabled")
        #expect(mapped.isExpectedUserCondition)
        #expect(mapped.errorDescription == "Dictation is turned off in Settings. Turn on Enable Dictation under Settings > General > Keyboard.")
    }

    @Test("Coordinator reports structured reason and expected flag with the dictation error")
    @MainActor
    func coordinatorReportsStructuredContext() async throws {
        let spy = TriageTelemetrySpy()
        let reporter = ZDRClientTelemetryReporter(transport: spy, dedupWindowSeconds: 0, maxEventsPerMinute: 100)
        let suite = "sh.zdr.tests.b27.dictation.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let coord = HarnessCoordinator(
            keychain: InMemoryKeychainStorage(),
            userDefaults: defaults,
            voiceDictationEngine: TriageFailingVoiceEngine(
                error: ZDRVoiceDictationError.recognitionFailed("Siri and Dictation are disabled")
            ),
            supportedVoiceLocalesProvider: { [Locale(identifier: "en_US")] },
            voiceLanguageOptionsProvider: { [] },
            telemetryReporter: reporter
        )

        coord.toggleVoiceDictation()
        let recorded = await waitUntil {
            await MainActor.run {
                !coord.isDictating && coord.dictationError != nil && !spy.payloads.isEmpty
            }
        }
        #expect(recorded)

        let event = try #require(spy.decodedEvents().first { ($0["error_code"] as? String) == "tool.voice_dictation_error" })
        let context = try #require(event["context"] as? [String: Any])
        #expect(context["requires_settings"] as? Bool == true)
        #expect(context["reason"] as? String == "system_dictation_disabled")
        #expect(context["expected"] as? Bool == true)
        #expect(coord.dictationErrorRequiresSettings == true)
    }
}

// MARK: - Hosted agent 401 classification

@Suite("Build 27 hosted agent unauthorized telemetry")
struct Build27HostedAgentTelemetryTests {
    @MainActor
    private func makeStore(signedIn: Bool, captured: @escaping @MainActor (String, [String: ZDRTelemetryContextValue]) -> Void) -> HostedAgentStore {
        let transport = TriageNotSignedInTransport(
            error: HostedAgentError(kind: .notSignedIn, status: 401, code: "unauthorized")
        )
        let store = HostedAgentStore(transport: transport, notifier: NoOpHostedAgentNotifier(), sleep: { _ in })
        store.isSignedInWithAccountKey = signedIn
        store.onTelemetryError = { _, code, _, context in captured(code, context) }
        return store
    }

    @Test("Signed-out 401 renders signedOut but does not emit auth telemetry")
    @MainActor
    func signedOut401IsQuiet() async {
        var captured: [String] = []
        let store = makeStore(signedIn: false) { code, _ in captured.append(code) }
        await store.refreshAll()
        #expect(store.connection == .signedOut)
        #expect(captured.isEmpty)
    }

    @Test("Signed-in 401 still emits auth.hosted_agent_unauthorized for triage")
    @MainActor
    func signedIn401StillReports() async {
        var captured: [(String, [String: ZDRTelemetryContextValue])] = []
        let store = makeStore(signedIn: true) { code, context in captured.append((code, context)) }
        await store.refreshAll()
        #expect(store.connection == .signedOut)
        #expect(captured.map(\.0) == ["auth.hosted_agent_unauthorized"])
        #expect(captured.first?.1["status"] == .int(401))
    }
}
