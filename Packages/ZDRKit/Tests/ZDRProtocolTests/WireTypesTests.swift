import Foundation
import Testing
@testable import ZDRProtocol
import ZDRCrypto

@Suite("WireTypes Serde Parity & Bounds Validation")
struct WireTypesTests {
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    @Test("SessionHeader uses exact camelCase JSON keys")
    func sessionHeaderCamelCaseRoundTrip() throws {
        let header = SessionHeader(
            type: "session",
            version: 4,
            id: "session-11111111-2222-3333-4444-555555555555",
            createdAt: 1_796_598_000_000,
            cwd: "/Users/dev/zdr-ios",
            title: "Fix auth race",
            parentSession: "session-00000000-0000-0000-0000-000000000000",
            isSeeded: true,
            origin: "zdr-harness",
            delegationDepth: 2,
            agentPreset: "default"
        )

        let data = try encoder.encode(header)
        let jsonObject = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let keys = Set(jsonObject.keys)
        let expectedKeys: Set<String> = [
            "type", "version", "id", "createdAt", "cwd", "title",
            "parentSession", "isSeeded", "origin", "delegationDepth", "agentPreset"
        ]
        #expect(keys == expectedKeys)
        #expect(jsonObject["created_at"] == nil)
        #expect(jsonObject["parent_session"] == nil)
        #expect(jsonObject["is_seeded"] == nil)
        #expect(jsonObject["delegation_depth"] == nil)
        #expect(jsonObject["agent_preset"] == nil)

        let decoded = try decoder.decode(SessionHeader.self, from: data)
        #expect(decoded == header)
    }

    @Test("EventData uses exact eventType discriminator tag and kebab-case variants")
    func eventDataEventTypeTagRoundTrip() throws {
        let rawJSON = """
        {
          "seq": 14,
          "time_ms": 1796598001234,
          "ignorable": false,
          "surface": { "op": "append" },
          "data": {
            "eventType": "tool-call-completed",
            "call_id": "call-123",
            "name": "edit",
            "output": "Updated file",
            "is_error": false,
            "duration_ms": 215,
            "diff": {
              "path": "Sources/Main.swift",
              "added_lines": 5,
              "removed_lines": 2,
              "unified_diff": "--- a/Main.swift\\n+++ b/Main.swift\\n",
              "before_blake3": null,
              "after_blake3": "abcdef01"
            }
          }
        }
        """
        let event = try decoder.decode(SessionEvent.self, from: Data(rawJSON.utf8))
        #expect(event.seq == 14)
        #expect(event.surface == .append)

        guard case .toolCallCompleted(let callID, let name, let output, let isError, let durationMs, let diff) = event.data else {
            Issue.record("Expected toolCallCompleted")
            return
        }
        #expect(callID == "call-123")
        #expect(name == "edit")
        #expect(output == "Updated file")
        #expect(isError == false)
        #expect(durationMs == 215)
        #expect(diff?.addedLines == 5)
        #expect(diff?.removedLines == 2)

        // Re-encode and verify "eventType" key is preserved.
        let reencoded = try encoder.encode(event)
        let obj = try #require(JSONSerialization.jsonObject(with: reencoded) as? [String: Any])
        let dataObj = try #require(obj["data"] as? [String: Any])
        #expect(dataObj["eventType"] as? String == "tool-call-completed")
        #expect(dataObj["event_type"] == nil)
        #expect(dataObj["type"] == nil)
    }

    @Test("ClientEnvelope and ClientCommand emit zero extraneous keys for deny_unknown_fields")
    func clientCommandStrictKeys() throws {
        let env = ClientEnvelope(
            requestID: "req-123",
            authToken: String(repeating: "a", count: 64),
            command: .resolveApproval(
                sessionID: "session-1",
                challengeID: "appr-1",
                macHex: String(repeating: "f", count: 64),
                decision: .allowWithRule,
                ruleGrant: .commandPrefix(prefix: "swift test")
            )
        )
        try env.validateBounds()

        let data = try encoder.encode(env)
        let top = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(Set(top.keys) == ["request_id", "auth_token", "command"])

        let cmd = try #require(top["command"] as? [String: Any])
        #expect(Set(cmd.keys) == ["kind", "session_id", "challenge_id", "mac_hex", "decision", "rule_grant"])
        #expect(cmd["kind"] as? String == "resolve-approval")
        #expect(cmd["decision"] as? String == "allow-with-rule")

        let grant = try #require(cmd["rule_grant"] as? [String: Any])
        #expect(Set(grant.keys) == ["scope", "prefix"])
        #expect(grant["scope"] as? String == "command-prefix")

        let roundTripped = try decoder.decode(ClientEnvelope.self, from: data)
        #expect(roundTripped == env)
    }

    @Test("SlashInvocation encodes with exact command tag and no extraneous keys")
    func slashInvocationStrictKeys() throws {
        let cmd = ClientCommand.invokeSlash(
            sessionID: "session-1",
            slash: .goal(title: "Ship iOS app", maxRounds: 8)
        )
        try cmd.validateBounds()
        let data = try encoder.encode(cmd)
        let obj = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let slash = try #require(obj["slash"] as? [String: Any])
        #expect(Set(slash.keys) == ["command", "title", "max_rounds"])
        #expect(slash["command"] as? String == "goal")
    }

    @Test("PermissionMode omits unrestricted full-access mode at compile and decode time")
    func permissionModeRejectsUnrestricted() throws {
        #expect(PermissionMode.allCases == [.readOnly, .workspaceWrite, .autoReview])
        let forbiddenJSON = Data("\"danger-full-access\"".utf8)
        #expect(throws: Error.self) {
            _ = try decoder.decode(PermissionMode.self, from: forbiddenJSON)
        }
    }

    @Test("WorkbenchState decodes full zdr-harness snapshot including TranscriptItem variants")
    func workbenchStateDecoding() throws {
        let snapshotJSON = """
        {
          "kind": "workbench-state",
          "snapshot": {
            "sessions": [
              {
                "id": "session-1",
                "title": "Fix race",
                "cwd": "/repo",
                "model": "deepseek-v4.1-flash",
                "effort": "high",
                "execution_mode": "build",
                "permission_mode": "workspace-write",
                "message_count": 3,
                "total_tokens": 1650,
                "cost_eur": 0.0005,
                "saved_eur": 0.0001,
                "has_pending_approval": true,
                "active_in_memory": true,
                "created_at_ms": 1796598000000
              }
            ],
            "active_session": {
              "id": "session-1",
              "title": "Fix race",
              "cwd": "/repo",
              "git_branch": "main",
              "git_dirty": true,
              "model": "deepseek-v4.1-flash",
              "effort": "high",
              "execution_mode": "plan",
              "permission_mode": "read-only",
              "usage": {
                "input_tokens": 1200,
                "output_tokens": 450,
                "reasoning_tokens": 180,
                "total_tokens": 1650,
                "cost_eur": 0.0005,
                "saved_eur": 0.0001
              },
              "transcript": [
                { "kind": "user", "text": "Inspect build", "attachments": ["Package.swift"], "ts_ms": 1000 },
                { "kind": "assistant", "model": "deepseek-v4.1-flash", "reasoning": "Checking...", "text": "Looks good.", "ts_ms": 2000 },
                {
                  "kind": "tool",
                  "call_id": "call-1",
                  "name": "bash",
                  "arguments": { "command": "swift test" },
                  "sandbox": "seatbelt-or-landlock",
                  "output": "Test passed",
                  "is_error": false,
                  "duration_ms": 340,
                  "diff": null,
                  "ts_ms": 2500
                },
                { "kind": "notice", "title": "Checkpoint", "text": "Saved", "ts_ms": 3000 }
              ],
              "diffs": [],
              "trace_spans": [],
              "active_plan": null,
              "active_goal": null,
              "todos": [{ "id": "t1", "content": "Verify tests", "status": "in-progress" }],
              "swarm": null,
              "pending_approval": {
                "challenge_id": "appr-1",
                "session_id": "session-1",
                "tool_call_id": "call-2",
                "tool_name": "bash",
                "consequence_headline": "Remove build folder",
                "command_preview": "rm -rf .build",
                "cwd": "/repo",
                "risk_tier": "high",
                "sandbox_kind": "seatbelt-or-landlock",
                "args_blake3": "0000",
                "issued_at_ms": 1000,
                "expires_at_ms": 301000,
                "min_hold_ms": 900,
                "mac_hex": "1111"
              }
            },
            "account": {
              "authenticated": true,
              "mode": "zdr-cloud",
              "email": "user@zdr.sh",
              "tier": "pro",
              "balance_eur": 24.5,
              "spent_eur": 1.2
            },
            "models": [],
            "workspace_files": ["README.md"],
            "checkpoints": [{ "id": "ckpt-1", "label": "Before edit", "created_at_ms": 1000 }],
            "latest_checkpoint": "ckpt-1",
            "audit": { "entries_checked": 12, "head_blake3": "deadbeef" },
            "mcp_servers": [],
            "vault_notes": [],
            "boxes": []
          }
        }
        """

        let event = try decoder.decode(ServerEvent.self, from: Data(snapshotJSON.utf8))
        guard case .workbenchState(let snapshot) = event else {
            Issue.record("Expected workbenchState")
            return
        }
        #expect(snapshot.sessions.count == 1)
        #expect(snapshot.activeSession?.gitBranch == "main")
        #expect(snapshot.activeSession?.executionMode == .plan)
        #expect(snapshot.activeSession?.transcript.count == 4)
        #expect(snapshot.activeSession?.todos.first?.status == .inProgress)
        #expect(snapshot.activeSession?.pendingApproval?.effectiveHoldMs == 900)
        #expect(snapshot.account?.email == "user@zdr.sh")
        #expect(snapshot.checkpoints.count == 1)
    }

    @Test("ClientEnvelope.validateBounds enforces exact zdr-types limits")
    func validateBoundsEnforcement() {
        let validToken = String(repeating: "x", count: 40)

        // Empty and oversized request_id
        #expect(throws: WireValidationError.invalidRequestID) {
            try ClientEnvelope(requestID: "", authToken: validToken, command: .ping).validateBounds()
        }
        #expect(throws: WireValidationError.invalidRequestID) {
            try ClientEnvelope(requestID: String(repeating: "r", count: 97), authToken: validToken, command: .ping).validateBounds()
        }

        // Invalid auth_token length
        #expect(throws: WireValidationError.invalidAuthToken) {
            try ClientEnvelope(requestID: "req-1", authToken: "too-short", command: .ping).validateBounds()
        }

        // SubmitPrompt bounds
        #expect(throws: WireValidationError.emptyPrompt) {
            try ClientEnvelope(
                requestID: "req-1",
                authToken: validToken,
                command: .submitPrompt(sessionID: "session-1", prompt: "   \n ", attachments: [])
            ).validateBounds()
        }
        #expect(throws: WireValidationError.promptTooLarge) {
            try ClientEnvelope(
                requestID: "req-1",
                authToken: validToken,
                command: .submitPrompt(sessionID: "session-1", prompt: String(repeating: "a", count: 256 * 1024 + 1), attachments: [])
            ).validateBounds()
        }
        #expect(throws: WireValidationError.tooManyAttachments) {
            try ClientEnvelope(
                requestID: "req-1",
                authToken: validToken,
                command: .submitPrompt(sessionID: "session-1", prompt: "hi", attachments: Array(repeating: "f.swift", count: 33))
            ).validateBounds()
        }

        // Slash bounds
        #expect(throws: WireValidationError.invalidGoalRounds) {
            try ClientCommand.invokeSlash(sessionID: "session-1", slash: .goal(title: "G", maxRounds: 0)).validateBounds()
        }
        #expect(throws: WireValidationError.invalidSwarmWorkers) {
            try ClientCommand.invokeSlash(sessionID: "session-1", slash: .swarm(objective: "S", workers: 17)).validateBounds()
        }
        #expect(throws: WireValidationError.invalidBoostCandidates) {
            try ClientCommand.invokeSlash(sessionID: "session-1", slash: .boost(prompt: "B", candidates: 1)).validateBounds()
        }

        // Worktree slug & query & path-traversal ID
        #expect(throws: WireValidationError.invalidWorktreeSlug) {
            try ClientCommand.createWorktree(sessionID: "session-1", slug: "bad/slug").validateBounds()
        }
        #expect(throws: WireValidationError.queryTooLong) {
            try ClientCommand.listWorkspaceFiles(sessionID: "session-1", query: String(repeating: "q", count: 129)).validateBounds()
        }
        #expect(throws: WireValidationError.invalidIdentifier("checkpoint_id")) {
            try ClientCommand.rewindCheckpoint(sessionID: "session-1", checkpointID: "../../etc/passwd").validateBounds()
        }
    }

    @Test("ApprovalRuleGrant validation blocks High/Critical and shell chaining")
    func approvalRuleGrantSecurity() throws {
        let lowChallenge = ApprovalChallenge(
            challengeID: "appr-1",
            sessionID: "session-1",
            toolCallID: "call-1",
            toolName: "bash",
            consequenceHeadline: "Run tests",
            commandPreview: "swift test --filter WireTypesTests",
            cwd: "/repo",
            riskTier: .low,
            sandboxKind: .seatbeltOrLandlock,
            argsBlake3: "abcd",
            issuedAtMs: 1000,
            expiresAtMs: 300_000,
            minHoldMs: 0,
            macHex: "ef01"
        )

        try ApprovalRuleGrant.commandPrefix(prefix: "swift test").validate(for: lowChallenge)
        #expect(throws: WireValidationError.self) {
            try ApprovalRuleGrant.toolOnly(toolName: "bash").validate(for: lowChallenge)
        }
        #expect(throws: WireValidationError.self) {
            try ApprovalRuleGrant.commandPrefix(prefix: "swift test; rm -rf /").validate(for: lowChallenge)
        }
        #expect(throws: WireValidationError.self) {
            try ApprovalRuleGrant.commandPrefix(prefix: "swi").validate(for: lowChallenge)
        }

        let highChallenge = ApprovalChallenge(
            challengeID: "appr-2",
            sessionID: "session-1",
            toolCallID: "call-2",
            toolName: "bash",
            consequenceHeadline: "Delete files",
            commandPreview: "rm -rf ./dist",
            cwd: "/repo",
            riskTier: .high,
            sandboxKind: .seatbeltOrLandlock,
            argsBlake3: "abcd",
            issuedAtMs: 1000,
            expiresAtMs: 300_000,
            minHoldMs: 900,
            macHex: "ef01"
        )
        #expect(!highChallenge.allowsRuleGrant)
        #expect(throws: WireValidationError.self) {
            try ApprovalRuleGrant.commandPrefix(prefix: "rm -rf").validate(for: highChallenge)
        }
    }

    @Test("All ZDRTransportError and WireValidationError descriptions obey plain-English non-disclosure rules")
    func errorMessagesPlainEnglishNonDisclosure() {
        let bannedTokens = [
            "x25519", "ml-dsa", "mldsa", "ml-kem", "mlkem", "x-wing", "xwing",
            "chacha", "poly1305", "hkdf", "sha3", "blake3", "pqc", "post-quantum",
            "fips", "cnsa", "shirudo", "dsh", "dgx spark", "pico v2",
            "/v1/", "/api/cli/", "—", "→"
        ]

        let transportErrors: [ZDRTransportError] = [
            .nonLoopbackHostRejected, .insecureTransportBlocked, .invalidEndpointURL,
            .invalidVerificationURL, .notConnected, .unauthorized, .untrustedHost,
            .insufficientBalance, .rateLimited(retryAfterSeconds: 5), .zdrRetentionUnverified,
            .zdrRouteUnavailable, .contextWindowExceeded, .serverHealthCheckFailed,
            .handshakeFailed, .peerRevoked, .frameTooLarge, .protocolViolation,
            .commandRejected(code: "err", message: "Action blocked."), .timeout,
            .deviceLoginDenied, .deviceLoginExpired, .deviceKeyLimitReached,
            .validationFailed(.emptyPrompt), .networkFailure("offline"), .serverError(statusCode: 500)
        ]

        let validationErrors: [WireValidationError] = [
            .invalidRequestID, .invalidAuthToken, .invalidIdentifier("session_id"),
            .emptyPrompt, .promptTooLarge, .tooManyAttachments,
            .invalidGoalRounds, .invalidSwarmWorkers, .invalidBoostCandidates,
            .invalidWorktreeSlug, .queryTooLong, .invalidApprovalCommandPreview,
            .invalidRuleGrant("Not permitted.")
        ]

        let allDescriptions = transportErrors.compactMap(\.errorDescription)
            + validationErrors.compactMap(\.errorDescription)

        for desc in allDescriptions {
            let lower = desc.lowercased()
            for banned in bannedTokens {
                #expect(!lower.contains(banned), "Forbidden token '\(banned)' found in: \(desc)")
            }
        }
    }
}
