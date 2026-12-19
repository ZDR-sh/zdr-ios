import Foundation
import Testing
@testable import ZDRProtocol
import ZDRCrypto

/// Opt-in live E2E: iOS HostedAgentStore -> local zdr.sh account-API adapter ->
/// live zdrAgent cloud runtime. The adapter is `scripts/zdr-agent-e2e-adapter.py`.
/// Skipped in normal hermetic runs unless `/tmp/zdr-ios-zdrAgent-e2e.json` exists.
@Suite("Live hosted zdrAgent iOS E2E")
struct HostedZdrAgentLiveE2ETests {
    struct Config: Codable, Sendable {
        let baseURL: String
        let runtimeToken: String

        static let fileURL = URL(fileURLWithPath: "/tmp/zdr-ios-zdrAgent-e2e.json")

        static func load() -> Config? {
            guard let data = try? Data(contentsOf: fileURL) else { return nil }
            return try? JSONDecoder().decode(Config.self, from: data)
        }
    }

    private static func setAdapterConfig(_ payload: [String: Any]) async throws {
        let cfg = try #require(Config.load())
        var req = URLRequest(url: URL(string: cfg.baseURL + "/__e2e/config")!)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: payload)
        let (_, response) = try await URLSession.shared.data(for: req)
        #expect((response as? HTTPURLResponse)?.statusCode == 200)
    }

    @Test(
        "Create, streaming chat, shell tool, stop, upstream error, vault settings and burn isolation",
        .enabled(if: Config.load() != nil),
        .timeLimit(.minutes(8))
    )
    @MainActor
    func liveHostedZdrAgentFlow() async throws {
        let cfg = try #require(Config.load())
        let transport = try HostedAgentHTTPTransport(
            apiOrigin: URL(string: cfg.baseURL)!,
            accountID: "e2e-account",
            apiKey: cfg.runtimeToken,
            allowLoopbackForTesting: true
        )
        let suite = "zdr.test.live.zdrAgent.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = HostedAgentStore(
            transport: transport,
            approvalDecisionInbox: HostedAgentApprovalDecisionInbox(defaults: defaults)
        )

        // 1. Home/bootstrap: zdrAgent is the deployment default kind and
        // advertises shell/file tools, not the optional approvals contract.
        await store.refreshAll()
        #expect(store.agent?.kind == "zdr-agent")
        #expect(store.defaultKind == "zdr-agent")
        #expect(store.kinds.first(where: { $0.id == "zdr-agent" })?.advertisesTools == true)
        #expect(store.approvalsAdvertised == false)

        // 2. Create asks for zdr-agent and gets a fresh ready agent.
        await store.createAgent(name: "iOS E2E", purpose: "Verify hosted zdrAgent end-to-end")
        #expect(store.agent?.kind == "zdr-agent")
        #expect(store.agent?.state == .ready)
        #expect(store.connection == .ready)

        // 3. Vault binding round-trip: unbound agent has vault_id null, binds a
        // vault, then clears it with an explicit null (not an omitted field).
        await store.loadSettings()
        #expect(store.settings?.runtime.kind == "zdr-agent")
        #expect(store.settings?.vaultID == nil)
        #expect(await store.updateSettings(HostedAgentSettingsPatch(vaultID: "vault-e2e")))
        #expect(store.settings?.vaultID == "vault-e2e")
        #expect(await store.updateSettings(HostedAgentSettingsPatch(clearVaultID: true)))
        #expect(store.settings?.vaultID == nil)

        // 4. Streaming chat through the real runtime.
        store.draft = "Reply with exactly: ios-e2e-pong"
        await store.send()
        let reply = try #require(store.messages.last(where: { $0.role == .assistant }))
        #expect(reply.state == .completed)
        #expect(reply.text.trimmingCharacters(in: .whitespacesAndNewlines).contains("ios-e2e-pong"))
        #expect(store.connection == .ready)
        #expect(store.lastRunStarted?.capabilities.tools.contains("shell") == true)

        // 5. Real tool call: shell -> tool_call/tool_output -> delta -> completed.
        store.draft = "Use the shell tool to run printf ios-tool-ok and then reply with the output only."
        await store.send()
        let toolReply = try #require(store.messages.last(where: { $0.role == .assistant }))
        #expect(toolReply.state == .completed)
        #expect(toolReply.text.contains("ios-tool-ok"))
        #expect(store.lastToolEvent?.tool == "shell")
        #expect(store.lastToolEvent?.kind == .toolCall || store.lastToolEvent?.kind == .toolOutput)

        // 6. Stop: wait for streamed text, cancel, keep the partial answer as
        // stopped (not failed), and remain ready for the next turn.
        store.draft = "Count slowly from 1 to 40, one number per line, with a short explanation after each number."
        let stopTask = Task { await store.send() }
        let streamDeadline = Date().addingTimeInterval(60)
        while store.liveDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, Date() < streamDeadline {
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(store.isStreaming)
        #expect(!store.liveDraft.isEmpty)
        await store.stopTurn()
        await stopTask.value
        let stoppedReply = try #require(store.messages.last(where: { $0.role == .assistant }))
        #expect(stoppedReply.state == .stopped)
        #expect(store.connection == .ready)

        // 7. Upstream error frame: an unknown model becomes a failed assistant
        // row with the runtime's message, never a silent empty answer.
        try await Self.setAdapterConfig(["model": "not-a-real-model"])
        await store.refreshAll()
        store.draft = "ping"
        await store.send()
        let failedReply = try #require(store.messages.last(where: { $0.role == .assistant }))
        #expect(failedReply.state == .failed)
        if case .failed(let reason, _) = store.connection {
            #expect(reason.lowercased().contains("not-a-real-model") || reason.lowercased().contains("upstream"))
        } else {
            Issue.record("expected failed connection after upstream run.failed, got \(store.connection)")
        }
        #expect(store.lastError?.isEmpty == false)

        // Restore the runtime default for any following run.
        try await Self.setAdapterConfig(["model": "deepseek-dgx"])

        // 8. Burn/sign-out wipes every account-scoped value, including the
        // previously bound vault and transcript, so a new account starts clean.
        store.resetForBurn()
        #expect(store.agent == nil)
        #expect(store.settings == nil)
        #expect(store.messages.isEmpty)
        #expect(store.conversationID == nil)
        #expect(store.lastRunStarted == nil)
        #expect(store.connection == .signedOut)
    }
}
