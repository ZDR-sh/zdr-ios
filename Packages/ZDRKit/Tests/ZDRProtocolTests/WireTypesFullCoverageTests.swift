import Foundation
import Testing
@testable import ZDRProtocol
import ZDRCrypto

@Suite("WireTypes & TransportProtocols Exhaustive Codable and Branch Coverage")
struct WireTypesFullCoverageTests {
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    @Test("JSONValue encodes/decodes all variants, prettyPrints, and extracts stringValue")
    func jsonValueFullCoverage() throws {
        let complex: JSONValue = .object([
            "null": .null,
            "bool": .bool(true),
            "int": .int(42),
            "double": .double(3.5),
            "string": .string("hello"),
            "array": .array([.int(1), .string("two"), .bool(false), .null])
        ])
        let data = try encoder.encode(complex)
        let decoded = try decoder.decode(JSONValue.self, from: data)
        #expect(decoded == complex)
        #expect(decoded.prettyPrinted.contains("\"hello\""))
        #expect(decoded.stringValue(forKey: "string") == "hello")
        #expect(decoded.stringValue(forKey: "int") == nil)
        #expect(JSONValue.int(7).stringValue(forKey: "any") == nil)

        // Ensure .double decodes cleanly when fractional.
        let doubleOnly = try decoder.decode(JSONValue.self, from: Data("2.75".utf8))
        #expect(doubleOnly == .double(2.75))
    }

    @Test("ZDRBrandedID and all scalar enum display names, comparisons, and hold durations")
    func brandedIDAndScalarEnums() throws {
        #expect(ZDRBrandedID.isValid("session-01_a.b:Z"))
        #expect(!ZDRBrandedID.isValid(""))
        #expect(!ZDRBrandedID.isValid(String(repeating: "a", count: 129)))
        #expect(!ZDRBrandedID.isValid("bad..id"))
        #expect(!ZDRBrandedID.isValid("bad/id"))
        #expect(ZDRBrandedID.makeRequestID().hasPrefix("req-"))
        #expect(ZDRBrandedID.makeSessionID().hasPrefix("session-"))

        for effort in ReasoningEffort.allCases {
            #expect(!effort.displayName.isEmpty)
        }
        for mode in ExecutionMode.allCases {
            #expect(!mode.displayName.isEmpty)
        }
        for perm in PermissionMode.allCases {
            #expect(!perm.displayName.isEmpty)
        }

        let sandboxes: [SandboxKind] = [.seatbeltOrLandlock, .firecrackerMicroVm, .readOnlyVfs, .unsandboxedApproved]
        for sb in sandboxes {
            #expect(!sb.displayName.isEmpty)
        }

        let tiers: [RiskTier] = [.safe, .low, .medium, .high, .critical]
        for i in 0..<(tiers.count - 1) {
            #expect(tiers[i] < tiers[i + 1])
        }
        #expect(RiskTier.safe.requiredHoldMs == 0)
        #expect(RiskTier.low.requiredHoldMs == 0)
        #expect(RiskTier.medium.requiredHoldMs == 0)
        #expect(RiskTier.high.requiredHoldMs == 900)
        #expect(RiskTier.critical.requiredHoldMs == 1400)
        for tier in tiers {
            #expect(!tier.displayName.isEmpty)
        }

        // Round-trip remaining scalar enums
        let finishReasons: [FinishReason] = [.stop, .toolCalls, .maxTokens, .aborted, .error]
        #expect(try decoder.decode([FinishReason].self, from: try encoder.encode(finishReasons)) == finishReasons)

        let decisions: [ApprovalDecisionKind] = [.allowOnce, .allowWithRule, .deny]
        #expect(try decoder.decode([ApprovalDecisionKind].self, from: try encoder.encode(decisions)) == decisions)

        let planDecisions: [PlanReviewDecision] = [.approveAndBuild, .requestChanges, .keepPlanning]
        #expect(try decoder.decode([PlanReviewDecision].self, from: try encoder.encode(planDecisions)) == planDecisions)

        let roles: [MessageRole] = [.system, .developer, .user, .assistant, .tool]
        #expect(try decoder.decode([MessageRole].self, from: try encoder.encode(roles)) == roles)

        let goalStatuses: [GoalStatus] = [.active, .completed, .paused, .blocked]
        #expect(try decoder.decode([GoalStatus].self, from: try encoder.encode(goalStatuses)) == goalStatuses)

        let todoStatuses: [TodoStatus] = [.pending, .inProgress, .completed]
        #expect(try decoder.decode([TodoStatus].self, from: try encoder.encode(todoStatuses)) == todoStatuses)

        let laneStatuses: [SwarmLaneStatus] = [.queued, .working, .waitingApproval, .completed, .failed]
        #expect(try decoder.decode([SwarmLaneStatus].self, from: try encoder.encode(laneStatuses)) == laneStatuses)

        let spanKinds: [TraceSpanKind] = [.orchestrator, .thinking, .toolCall, .subagent, .verification, .compaction]
        #expect(try decoder.decode([TraceSpanKind].self, from: try encoder.encode(spanKinds)) == spanKinds)
    }

    @Test("ApprovalRuleGrant and SlashInvocation cover every Codable variant, error path, and validation branch")
    func ruleGrantAndSlashInvocationFullCoverage() throws {
        let grants: [ApprovalRuleGrant] = [
            .toolOnly(toolName: "read"),
            .commandPrefix(prefix: "swift test")
        ]
        for grant in grants {
            let encoded = try encoder.encode(grant)
            #expect(try decoder.decode(ApprovalRuleGrant.self, from: encoded) == grant)
        }
        #expect(throws: DecodingError.self) {
            _ = try decoder.decode(ApprovalRuleGrant.self, from: Data("{\"scope\":\"unknown\"}".utf8))
        }

        let readChallenge = ApprovalChallenge(
            challengeID: "appr-read",
            sessionID: "session-1",
            toolCallID: "call-1",
            toolName: "read",
            consequenceHeadline: "Read file",
            commandPreview: "cargo test\t--workspace",
            cwd: "/repo",
            riskTier: .low,
            sandboxKind: .readOnlyVfs,
            argsBlake3: "aaaa",
            issuedAtMs: 1000,
            expiresAtMs: Int64(Date().addingTimeInterval(60).timeIntervalSince1970 * 1000),
            minHoldMs: 0,
            macHex: "bbbb"
        )
        #expect(readChallenge.id == "appr-read")
        #expect(!readChallenge.requiresHoldConfirmation)
        #expect(readChallenge.allowsRuleGrant)
        #expect(!readChallenge.isExpired())
        try ApprovalRuleGrant.toolOnly(toolName: "read").validate(for: readChallenge)
        try ApprovalRuleGrant.commandPrefix(prefix: "cargo test").validate(for: readChallenge)
        #expect(throws: WireValidationError.self) {
            try ApprovalRuleGrant.commandPrefix(prefix: "swift test").validate(for: readChallenge)
        }

        let microVMChallenge = ApprovalChallenge(
            challengeID: "appr-vm",
            sessionID: "session-1",
            toolCallID: "call-2",
            toolName: "microvm_exec",
            consequenceHeadline: "Run in VM",
            commandPreview: "ls",
            cwd: "/repo",
            riskTier: .low,
            sandboxKind: .firecrackerMicroVm,
            argsBlake3: "aaaa",
            issuedAtMs: 1000,
            expiresAtMs: 1000,
            minHoldMs: 500,
            macHex: "bbbb"
        )
        #expect(microVMChallenge.requiresHoldConfirmation)
        #expect(microVMChallenge.isExpired())
        #expect(!microVMChallenge.allowsRuleGrant)
        #expect(throws: WireValidationError.self) {
            try ApprovalRuleGrant.toolOnly(toolName: "read").validate(for: microVMChallenge)
        }

        let slashes: [SlashInvocation] = [
            .plan(objective: "Plan build"),
            .goal(title: "Finish", maxRounds: 5),
            .swarm(objective: "Audit", workers: 3),
            .boost(prompt: "Optimize", candidates: 3),
            .learn(skillSlug: "swift-6"),
            .learn(skillSlug: nil),
            .compact
        ]
        for slash in slashes {
            let encoded = try encoder.encode(slash)
            #expect(try decoder.decode(SlashInvocation.self, from: encoded) == slash)
        }
        #expect(throws: DecodingError.self) {
            _ = try decoder.decode(SlashInvocation.self, from: Data("{\"command\":\"bad\"}".utf8))
        }
    }

    @Test("ClientCommand covers all 19 variants for Codable round-trip, unknown kind, and every validateBounds branch")
    func clientCommandAllVariantsAndBounds() throws {
        let allCommands: [ClientCommand] = [
            .ping,
            .getSnapshot,
            .getState(sessionID: nil),
            .getState(sessionID: "session-1"),
            .createSession(cwd: "/repo", model: "deepseek-v4.1-flash", title: "Work"),
            .resumeSession(sessionID: "session-1"),
            .forkSession(sessionID: "session-1", upToSeq: 4),
            .submitPrompt(sessionID: "session-1", prompt: "Hello", attachments: ["a.swift"]),
            .cancelTurn(sessionID: "session-1"),
            .resolveApproval(sessionID: "session-1", challengeID: "appr-1", macHex: "abcd", decision: .allowOnce, ruleGrant: nil),
            .setModel(sessionID: "session-1", model: "glm-5.3", effort: .high),
            .setExecutionMode(sessionID: "session-1", mode: .plan),
            .setPermissionMode(sessionID: "session-1", mode: .readOnly),
            .reviewPlan(sessionID: "session-1", decision: .approveAndBuild, feedback: "Looks solid"),
            .invokeSlash(sessionID: "session-1", slash: .compact),
            .rewindCheckpoint(sessionID: "session-1", checkpointID: "ckpt-1"),
            .createWorktree(sessionID: "session-1", slug: "feat_test-1"),
            .listWorkspaceFiles(sessionID: "session-1", query: "Wire"),
            .requestToolApproval(sessionID: "session-1", command: "swift test"),
            .verifyAuditChain
        ]
        for cmd in allCommands {
            try cmd.validateBounds()
            let data = try encoder.encode(cmd)
            let decoded = try decoder.decode(ClientCommand.self, from: data)
            #expect(decoded == cmd)
        }

        #expect(throws: DecodingError.self) {
            _ = try decoder.decode(ClientCommand.self, from: Data("{\"kind\":\"unknown-cmd\"}".utf8))
        }

        // Invalid bounds across every ClientCommand case
        let invalidCommands: [ClientCommand] = [
            .getState(sessionID: "bad..sid"),
            .resumeSession(sessionID: "bad/sid"),
            .cancelTurn(sessionID: ""),
            .forkSession(sessionID: "bad/sid", upToSeq: nil),
            .submitPrompt(sessionID: "bad/sid", prompt: "hi", attachments: []),
            .resolveApproval(sessionID: "bad/sid", challengeID: "appr-1", macHex: "aa", decision: .deny, ruleGrant: nil),
            .resolveApproval(sessionID: "session-1", challengeID: "bad..cid", macHex: "aa", decision: .deny, ruleGrant: nil),
            .setModel(sessionID: "bad/sid", model: "m", effort: .low),
            .setExecutionMode(sessionID: "bad/sid", mode: .build),
            .setPermissionMode(sessionID: "bad/sid", mode: .readOnly),
            .reviewPlan(sessionID: "bad/sid", decision: .keepPlanning, feedback: nil),
            .invokeSlash(sessionID: "bad/sid", slash: .compact),
            .invokeSlash(sessionID: "session-1", slash: .goal(title: "G", maxRounds: 257)),
            .invokeSlash(sessionID: "session-1", slash: .swarm(objective: "S", workers: 0)),
            .invokeSlash(sessionID: "session-1", slash: .boost(prompt: "B", candidates: 7)),
            .rewindCheckpoint(sessionID: "bad/sid", checkpointID: "ckpt-1"),
            .createWorktree(sessionID: "bad/sid", slug: "ok"),
            .createWorktree(sessionID: "session-1", slug: String(repeating: "a", count: 49)),
            .listWorkspaceFiles(sessionID: "bad/sid", query: nil),
            .requestToolApproval(sessionID: "bad/sid", command: "ls"),
            .requestToolApproval(sessionID: "session-1", command: "   "),
            .requestToolApproval(sessionID: "session-1", command: String(repeating: "c", count: 1025))
        ]
        for bad in invalidCommands {
            #expect(throws: WireValidationError.self) {
                try bad.validateBounds()
            }
        }

        // RemoteCommandEnvelope & RemoteEventEnvelope
        let remCmd = RemoteCommandEnvelope(requestID: "req-1", command: .ping)
        try remCmd.validateBounds()
        #expect(try decoder.decode(RemoteCommandEnvelope.self, from: try encoder.encode(remCmd)) == remCmd)
        #expect(throws: WireValidationError.invalidRequestID) {
            try RemoteCommandEnvelope(requestID: "", command: .ping).validateBounds()
        }
        let remEv = RemoteEventEnvelope(replyTo: "req-1", event: .workspaceFiles(files: ["A.swift"]))
        #expect(try decoder.decode(RemoteEventEnvelope.self, from: try encoder.encode(remEv)) == remEv)
    }

    @Test("ContentBlock, MessageSource, WireMessage, StreamChunk, StreamRecord, SurfaceIntent, TurnEndReason cover every variant")
    func messageAndStreamTypesFullCoverage() throws {
        // TokenUsage & ZdrResponseMeta
        let usage = TokenUsage(inputUncached: 100, cacheRead: 50, cacheWrite: 25, outputTokens: 200, reasoningTokens: 40)
        #expect(usage.totalInput == 175)
        #expect(usage.totalTokens == 375)
        #expect(try decoder.decode(TokenUsage.self, from: try encoder.encode(usage)) == usage)

        let metaDefault = try decoder.decode(ZdrResponseMeta.self, from: Data("{}".utf8))
        #expect(!metaDefault.isVerifiedZDR)
        #expect(ZdrResponseMeta(retention: " ZERO ").isVerifiedZDR)
        #expect(ZdrResponseMeta(retention: "zdr").isVerifiedZDR)
        #expect(!ZdrResponseMeta(retention: "standard").isVerifiedZDR)

        // ContentBlock all 7 variants
        let blocks: [ContentBlock] = [
            .text(text: "Hello"),
            .reasoning(text: "Step 1", signature: "sig-1"),
            .reasoning(text: "Step 2", signature: nil),
            .image(mediaType: "image/png", attachmentHash: "hash1", offloaded: true),
            .file(path: "Package.swift", attachmentHash: "hash2"),
            .file(path: "README.md", attachmentHash: nil),
            .toolCall(id: "c1", name: "read", arguments: .object(["path": .string("a.swift")])),
            .toolAddition(toolName: "grep"),
            .toolRemoval(toolName: "old_tool")
        ]
        for block in blocks {
            #expect(try decoder.decode(ContentBlock.self, from: try encoder.encode(block)) == block)
        }
        #expect(throws: DecodingError.self) {
            _ = try decoder.decode(ContentBlock.self, from: Data("{\"type\":\"bad\"}".utf8))
        }

        // MessageSource all 8 variants
        let sources: [MessageSource] = [
            .user, .runtimeContext, .agentInstructions, .skillCatalog, .systemPrompt,
            .model(provider: "zdr", model: "deepseek-v4.1-flash"),
            .tool(callID: "c1", toolName: "bash"),
            .compaction
        ]
        for src in sources {
            #expect(try decoder.decode(MessageSource.self, from: try encoder.encode(src)) == src)
        }
        #expect(throws: DecodingError.self) {
            _ = try decoder.decode(MessageSource.self, from: Data("{\"kind\":\"bad\"}".utf8))
        }

        // WireMessage helpers
        let wireMsg = WireMessage(
            id: "wm-1",
            role: .assistant,
            content: [.reasoning(text: "Thinking", signature: nil), .text(text: "Line 1"), .text(text: "Line 2")],
            source: .model(provider: "zdr", model: "glm-5.3"),
            createdAtMs: 12345,
            interrupted: true
        )
        #expect(wireMsg.plainText == "Line 1\nLine 2")
        #expect(wireMsg.reasoningText == "Thinking")
        #expect(try decoder.decode(WireMessage.self, from: try encoder.encode(wireMsg)) == wireMsg)

        let emptyReasoningMsg = WireMessage(
            id: "wm-2",
            role: .user,
            content: [.text(text: "Hi")],
            source: .user,
            createdAtMs: 12346
        )
        #expect(emptyReasoningMsg.reasoningText == nil)

        // StreamChunk all 6 variants
        let chunks: [StreamChunk] = [
            .textDelta(index: 0, delta: "abc"),
            .reasoningDelta(index: 0, delta: "think"),
            .toolCallDelta(index: 1, id: "tc-1", name: "read", argumentsDelta: "{}"),
            .usage(usage: usage),
            .meta(meta: ZdrResponseMeta(retention: "zdr")),
            .finish(reason: .stop)
        ]
        for chunk in chunks {
            #expect(try decoder.decode(StreamChunk.self, from: try encoder.encode(chunk)) == chunk)
        }
        #expect(throws: DecodingError.self) {
            _ = try decoder.decode(StreamChunk.self, from: Data("{\"type\":\"bad\"}".utf8))
        }

        // StreamRecord all 4 variants
        let records: [StreamRecord] = [
            .textChunks(index: 0, time0: 100, dt: [10, 20], texts: ["a", "b"]),
            .reasoningChunks(index: 0, time0: 100, dt: [10], texts: ["r"]),
            .toolCallChunks(index: 0, id: "tc1", name: "edit", time0: 100, dt: [5], deltas: ["{}"]),
            .single(timeMs: 200, chunk: .finish(reason: .toolCalls))
        ]
        for record in records {
            #expect(try decoder.decode(StreamRecord.self, from: try encoder.encode(record)) == record)
        }
        #expect(throws: DecodingError.self) {
            _ = try decoder.decode(StreamRecord.self, from: Data("{\"kind\":\"bad\"}".utf8))
        }

        // SurfaceIntent
        let intents: [SurfaceIntent] = [.append, .replace(startSeq: 1, endSeq: 5)]
        for intent in intents {
            #expect(try decoder.decode(SurfaceIntent.self, from: try encoder.encode(intent)) == intent)
        }
        #expect(throws: DecodingError.self) {
            _ = try decoder.decode(SurfaceIntent.self, from: Data("{\"op\":\"bad\"}".utf8))
        }

        // TurnEndReason all 7 variants
        let turnEnds: [TurnEndReason] = [
            .completed, .aborted(reason: "user"), .blocked(reason: "policy"),
            .error(message: "boom"), .maxTokens, .interrupted, .forked
        ]
        for reason in turnEnds {
            #expect(try decoder.decode(TurnEndReason.self, from: try encoder.encode(reason)) == reason)
        }
        #expect(throws: DecodingError.self) {
            _ = try decoder.decode(TurnEndReason.self, from: Data("{\"kind\":\"bad\"}".utf8))
        }
    }

    @Test("EventData, TranscriptItem, ServerEvent, WorkbenchState, and Account/Usage models cover all 100% of variants")
    func eventDataServerEventAndCloudModelsFullCoverage() throws {
        let diff = FileDiffRecord(path: "A.swift", addedLines: 2, removedLines: 1, unifiedDiff: "@@", beforeBlake3: "00", afterBlake3: "11")
        #expect(diff.id == "A.swift:11")

        let challenge = ApprovalChallenge(
            challengeID: "appr-1", sessionID: "s1", toolCallID: "c1", toolName: "bash",
            consequenceHeadline: "Run", commandPreview: "ls", cwd: "/repo", riskTier: .low,
            sandboxKind: .seatbeltOrLandlock, argsBlake3: "aa", issuedAtMs: 1, expiresAtMs: 2, minHoldMs: 0, macHex: "bb"
        )
        let planStep = PlanStep(index: 0, title: "Step 1", files: ["A.swift"], verification: "swift test", completed: false)
        #expect(planStep.id == 0)
        let plan = PlanDocument(title: "Plan", summary: "Summary", steps: [planStep], estimatedTokens: 1000, estimatedCostEur: 0.01, approved: true, reviewerFeedback: "ok")
        let goal = GoalState(id: "g1", title: "Goal", criteria: ["Pass"], currentRound: 1, maxRounds: 5, status: .active, progressNotes: ["Note"])
        let todo = TodoItem(id: "t1", content: "Task", status: .pending)

        let laneJSON = """
        {"agent_id":"a1","name":"worker","role":"dev","model":"glm-5.3","worktree_branch":"b1","board_task_id":"t1","status":"working","summary":"doing","duration_ms":50,"cost_eur":0.01,"tokens":100,"tool_calls":2}
        """
        let lane = try decoder.decode(SwarmLane.self, from: Data(laneJSON.utf8))
        #expect(lane.id == "a1")

        let spanJSON = """
        {"span_id":"sp1","parent_span_id":null,"actor":"orch","label":"Run","kind":"tool-call","start_offset_ms":0,"duration_ms":40,"tokens":50,"cost_eur":0.001,"status":"completed"}
        """
        let span = try decoder.decode(TraceSpan.self, from: Data(spanJSON.utf8))
        #expect(span.id == "sp1")

        let swarmViewJSON = """
        {"swarm_id":"sw1","objective":"Ship","lanes":[\(laneJSON)],"spans":[\(spanJSON)]}
        """
        let swarmView = try decoder.decode(SwarmView.self, from: Data(swarmViewJSON.utf8))
        #expect(swarmView.id == "sw1")

        let skillJSON = """
        {"slug":"swift","name":"Swift","description":"Swift skill","path":"/s","source_scope":"user","tags":["ios"],"blake3_digest":"abcd"}
        """
        let skill = try decoder.decode(SkillManifest.self, from: Data(skillJSON.utf8))
        let alertJSON = """
        {"id":"al1","timestamp_ms":1000,"severity":"high","category":"secret","summary":"Found","remediation":"Rotate"}
        """
        let alert = try decoder.decode(SecurityAlert.self, from: Data(alertJSON.utf8))

        let wireMsg = WireMessage(id: "w1", role: .user, content: [.text(text: "Hi")], source: .user, createdAtMs: 100)

        // All 23 EventData variants
        let allEventData: [EventData] = [
            .turnStart(turnID: "t1", mode: .build),
            .turnEnd(turnID: "t1", reason: .completed),
            .stepStart(stepID: "st1", turnID: "t1"),
            .stepEnd(stepID: "st1", usage: TokenUsage(), meta: ZdrResponseMeta(retention: "zdr")),
            .surfaceMessage(message: wireMsg),
            .assistantStream(messageID: "m1", records: [.single(timeMs: 1, chunk: .finish(reason: .stop))]),
            .requestHeader(reason: "user", model: "glm-5.3", provider: "zdr", permissionMode: "workspace-write"),
            .toolCallStarted(callID: "c1", name: "read", arguments: .object(["path": .string("A.swift")]), sandbox: .readOnlyVfs),
            .toolCallCompleted(callID: "c1", name: "read", output: "ok", isError: false, durationMs: 12, diff: diff),
            .approvalRequested(challenge: challenge),
            .approvalResolved(challengeID: "appr-1", approved: true, ruleSaved: "rule-1"),
            .planUpdated(plan: plan),
            .goalUpdated(goal: goal),
            .todoUpdated(items: [todo]),
            .swarmUpdated(swarmID: "sw1", objective: "Ship", lanes: [lane], spans: [span]),
            .compactionApplied(prunedToolOutputs: 3, replacedRange: [1, 4], tokensBefore: 5000, tokensAfter: 2000),
            .checkpointCreated(checkpointID: "ck1", label: "Pre-edit", filesCount: 2),
            .skillLearned(skill: skill, vaultSynced: true),
            .securityEvent(alert: alert),
            .sessionTitleChanged(title: "Renamed"),
            .sessionEndSeed(inherited: true, parentSession: "s0"),
            .pluginEvent(pluginID: "p1", payload: .bool(true)),
            .unknown(eventType: "future-event-v9")
        ]
        for evData in allEventData {
            let encoded = try encoder.encode(evData)
            let decoded = try decoder.decode(EventData.self, from: encoded)
            #expect(decoded == evData)
        }

        // All 4 TranscriptItem variants + unknown error
        let transcripts: [TranscriptItem] = [
            .user(text: "U", attachments: ["a.txt"], tsMs: 1),
            .assistant(model: "glm-5.3", reasoning: "R", text: "A", tsMs: 2),
            .tool(callID: "c1", name: "edit", arguments: .object(["path": .string("A.swift")]), sandbox: .seatbeltOrLandlock, output: "ok", isError: false, durationMs: 10, diff: diff, tsMs: 3),
            .notice(title: "N", text: "Body", tsMs: 4)
        ]
        for tr in transcripts {
            #expect(try decoder.decode(TranscriptItem.self, from: try encoder.encode(tr)) == tr)
        }
        // Resilient unknown-kind TranscriptItem decoding (never throws dataCorruptedError)
        let unknownTranscript = try decoder.decode(TranscriptItem.self, from: Data("{\"kind\":\"bad\"}".utf8))
        #expect(unknownTranscript == .unknown(kind: "bad", tsMs: nil, seq: nil))

        // ActiveSessionView, SessionSummaryView, AccountView, ZdrModelInfo, WorkbenchState
        let activeSession = ActiveSessionView(
            id: "s1", title: "T", cwd: "/repo", gitBranch: "main", gitDirty: true,
            model: "glm-5.3", usage: SessionUsageSummary(inputTokens: 1, outputTokens: 2, reasoningTokens: 3, totalTokens: 6, costEur: 0.1, savedEur: 0.05),
            transcript: transcripts, diffs: [diff], traceSpans: [span], activePlan: plan, activeGoal: goal, todos: [todo], swarm: swarmView, pendingApproval: challenge
        )
        let summaryView = SessionSummaryView(id: "s1", title: "T", cwd: "/repo", model: "glm-5.3", isPinned: true)
        let wb = WorkbenchState(
            sessions: [summaryView],
            activeSession: activeSession,
            account: AccountView(authenticated: true, mode: "cloud", email: "a@zdr.sh", tier: "pro", balanceEur: 10, spentEur: 2),
            models: ZDRModelCatalog.builtinModels,
            workspaceFiles: ["A.swift"]
        )
        #expect(try decoder.decode(WorkbenchState.self, from: try encoder.encode(wb)) == wb)
        #expect(ZDRModelCatalog.displayName(for: "custom-model") == "custom-model")
        #expect(ZDRModelCatalog.displayName(for: "glm-5.3") == "GLM 5.3")

        // All 14 ServerEvent variants
        let boostJSON = """
        {"model":"glm-5.3","latency_ms":120,"cost_eur":0.002,"score":95,"preview":"Best"}
        """
        let boostCand = try decoder.decode(BoostCandidateSummary.self, from: Data(boostJSON.utf8))
        let allServerEvents: [ServerEvent] = [
            .ready(serverVersion: "0.1.0", pqcSuite: "xwing", zdrEnforced: true),
            .sessionCreated(header: SessionHeader(id: "s1", createdAt: 100)),
            .streamDelta(sessionID: "s1", chunk: .textDelta(index: 0, delta: "hi")),
            .durableEvent(sessionID: "s1", event: SessionEvent(seq: 1, timeMs: 100, data: .sessionTitleChanged(title: "T"))),
            .workbenchState(snapshot: wb),
            .commandRejected(requestID: "r1", code: "err", message: "No"),
            .workspaceFiles(files: ["A.swift"]),
            .boostComparison(sessionID: "s1", winnerModel: "glm-5.3", candidates: [boostCand]),
            .auditVerified(entriesChecked: 5, headBlake3: "abcd", intact: true),
            .updateStatus(currentVersion: "0.1.0", latestVersion: "0.1.1", signatureVerified: true, summary: "Fix"),
            .extraMetadata(values: ["k": "v"]),
            .mcpContent(vfsPath: "/mcp/a", server: "fs", body: "data"),
            .microVmOutput(boxID: "b1", exitCode: 0, stdout: "ok", stderr: ""),
            .unknown(kind: "future-server-event")
        ]
        for se in allServerEvents {
            #expect(try decoder.decode(ServerEvent.self, from: try encoder.encode(se)) == se)
        }

        // DaemonHealthResponse, ZdrAccountProfile, ZdrUsage*
        let health = DaemonHealthResponse(status: "ok", version: "0.1.0", zdrEnforced: true, pqcKex: "xwing")
        #expect(try decoder.decode(DaemonHealthResponse.self, from: try encoder.encode(health)) == health)

        let profile = ZdrAccountProfile(email: "u@zdr.sh", slug: "u", name: "User", balanceMicros: 5_500_000, spentMicros: 1_250_000, offlineFallback: false)
        #expect(profile.balanceEur == 5.5)
        #expect(profile.spentEur == 1.25)
        #expect(try decoder.decode(ZdrAccountProfile.self, from: Data("{}".utf8)).email == "")

        let usageSummary = ZdrUsageSummary(
            balanceEur: "12.00",
            plan: ZdrUsagePlan(code: "pro"),
            today: ZdrUsageToday(spendEur: "0.40", tokens: 5000, requests: 12),
            offlineFallback: false
        )
        #expect(try decoder.decode(ZdrUsageSummary.self, from: try encoder.encode(usageSummary)) == usageSummary)
        let legacyPlanUsage = try decoder.decode(
            ZdrUsageSummary.self,
            from: Data("{\"balance_eur\":\"12.00\",\"plan\":{\"code\":\"pro\",\"allowance\":{\"used\":10,\"limit\":100}},\"today\":{}}".utf8)
        )
        #expect(legacyPlanUsage.plan?.code == "pro")
        let emptyUsage = try decoder.decode(ZdrUsageSummary.self, from: Data("{\"plan\":{},\"today\":{}}".utf8))
        #expect(emptyUsage.balanceEur == "0.00")
        #expect(emptyUsage.plan?.code == "")
    }

    @Test("TransportProtocols modes, error variants, CloudChatMessage, DeviceLoginStartResponse, and URLSession factories")
    func transportProtocolsCoverage() throws {
        #expect(HarnessTransportMode.loopback(host: "127.0.0.1", port: 8080).connectionLabel == "Local simulator")
        #expect(HarnessTransportMode.remoteLAN(harnessID: "h1", endpoint: "192.168.1.2:4195").connectionLabel == "Direct on Wi-Fi")
        #expect(HarnessTransportMode.remoteTailscale(harnessID: "h1", endpoint: "100.64.1.2:4195").connectionLabel == "Private network")
        #expect(HarnessTransportMode.remoteBlindRelay(harnessID: "h1", roomID: "r1").connectionLabel == "Private relay")

        // Additional edge branches in ZDRTransportError
        #expect(ZDRTransportError.rateLimited(retryAfterSeconds: 0).errorDescription == "Too many requests. Please wait a moment and try again.")
        #expect(ZDRTransportError.commandRejected(code: "x", message: "   ").errorDescription == "The action could not be completed on your computer.")

        // CloudChatMessage Codable with & without image_data_urls
        let msgJSON = "{\"role\":\"user\",\"content\":\"Hi\"}"
        let decodedMsg = try decoder.decode(CloudChatMessage.self, from: Data(msgJSON.utf8))
        #expect(decodedMsg.imageDataURLs.isEmpty)
        let fullMsg = CloudChatMessage(role: .tool, content: "ok", toolCallID: "tc-1", imageDataURLs: ["data:image/jpeg;base64,AA=="])
        #expect(try decoder.decode(CloudChatMessage.self, from: try encoder.encode(fullMsg)) == fullMsg)

        let toolDef = CloudToolDefinition(name: "read", description: "Read file", parameters: .object(["type": .string("object")]))
        #expect(try decoder.decode(CloudToolDefinition.self, from: try encoder.encode(toolDef)) == toolDef)

        let startResp = DeviceLoginStartResponse(
            deviceCode: "dc", userCode: "ABCD-1234",
            verificationURI: "https://zdr.sh/app/device",
            verificationURIComplete: "https://zdr.sh/app/device?code=ABCD-1234",
            expiresIn: 600, interval: 3
        )
        #expect(try decoder.decode(DeviceLoginStartResponse.self, from: try encoder.encode(startResp)) == startResp)

        let s1 = ZDRURLSessionFactory.makeEphemeralTLS13Session()
        let s2 = ZDRURLSessionFactory.makeLocalEphemeralSession()
        #expect(s1.configuration.tlsMinimumSupportedProtocolVersion == .TLSv13)
        #expect(s2.configuration.httpCookieAcceptPolicy == .never)
        s1.invalidateAndCancel()
        s2.invalidateAndCancel()
    }
}
