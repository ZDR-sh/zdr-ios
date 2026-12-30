import Foundation
import Testing
@testable import ZDRProtocol

@Suite("Remote MicroVM Wire Contract (Rust parity)")
struct RemoteMicroVmWireTests {
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    private func jsonObject(_ data: Data) throws -> [String: Any] {
        let object = try JSONSerialization.jsonObject(with: data)
        return try #require(object as? [String: Any])
    }

    @Test("microVmExec encodes exact kebab-case kind and snake_case fields")
    func microVmExecEncodesSnakeCase() throws {
        let command = ClientCommand.microVmExec(
            boxID: "box-1",
            command: "ls -la",
            cwd: "/workspace",
            timeoutSeconds: 42,
            idempotencyKey: "ios:req-123"
        )
        let json = try jsonObject(try encoder.encode(command))
        #expect(json["kind"] as? String == "micro-vm-exec")
        #expect(json["box_id"] as? String == "box-1")
        #expect(json["command"] as? String == "ls -la")
        #expect(json["cwd"] as? String == "/workspace")
        #expect(json["timeout_s"] as? Int == 42)
        #expect(json["idempotency_key"] as? String == "ios:req-123")
        #expect(json["boxID"] == nil)
        #expect(json["timeoutSeconds"] == nil)
    }

    @Test("microVmExec omits nil optional fields for older strict peers")
    func microVmExecMinimalOmitsNils() throws {
        let command = ClientCommand.microVmExec(
            boxID: "box-1",
            command: "uname -a",
            cwd: nil,
            timeoutSeconds: nil,
            idempotencyKey: nil
        )
        let json = try jsonObject(try encoder.encode(command))
        #expect(Set(json.keys) == ["kind", "box_id", "command"])
        #expect(json["kind"] as? String == "micro-vm-exec")
        #expect(json["box_id"] as? String == "box-1")
        #expect(json["command"] as? String == "uname -a")
    }

    @Test("microVmExec decodes legacy minimal payload and full snake_case fixture")
    func microVmExecDecodesFixtures() throws {
        let legacy = """
        {"kind":"micro-vm-exec","box_id":"box-1","command":"uname -a"}
        """
        let minimal = try decoder.decode(ClientCommand.self, from: Data(legacy.utf8))
        guard case .microVmExec(let boxID, let command, let cwd, let timeout, let key) = minimal else {
            Issue.record("Expected microVmExec")
            return
        }
        #expect(boxID == "box-1")
        #expect(command == "uname -a")
        #expect(cwd == nil)
        #expect(timeout == nil)
        #expect(key == nil)

        let full = """
        {"kind":"micro-vm-exec","box_id":"box-1","command":"ls -la","cwd":"/workspace","timeout_s":42,"idempotency_key":"ios:req-123"}
        """
        let decoded = try decoder.decode(ClientCommand.self, from: Data(full.utf8))
        guard case .microVmExec(
            let fullBox, let fullCommand, let fullCwd, let fullTimeout, let fullKey
        ) = decoded else {
            Issue.record("Expected microVmExec")
            return
        }
        #expect(fullBox == "box-1")
        #expect(fullCommand == "ls -la")
        #expect(fullCwd == "/workspace")
        #expect(fullTimeout == 42)
        #expect(fullKey == "ios:req-123")

        let reencoded = try jsonObject(try encoder.encode(decoded))
        let original = try #require(
            try JSONSerialization.jsonObject(with: Data(full.utf8)) as? [String: Any]
        )
        #expect(reencoded["kind"] as? String == original["kind"] as? String)
        #expect(reencoded["box_id"] as? String == original["box_id"] as? String)
        #expect(reencoded["command"] as? String == original["command"] as? String)
        #expect(reencoded["cwd"] as? String == original["cwd"] as? String)
        #expect(reencoded["timeout_s"] as? Int == original["timeout_s"] as? Int)
        #expect(reencoded["idempotency_key"] as? String == original["idempotency_key"] as? String)
    }

    @Test("listBoxes and getBoxDetails use Rust wire names")
    func listAndDetailsCodec() throws {
        let refreshTrue = try jsonObject(try encoder.encode(ClientCommand.listBoxes(refresh: true)))
        #expect(refreshTrue["kind"] as? String == "list-boxes")
        #expect(refreshTrue["refresh"] as? Bool == true)

        let refreshFalse = try jsonObject(try encoder.encode(ClientCommand.listBoxes(refresh: false)))
        #expect(refreshFalse["kind"] as? String == "list-boxes")
        #expect(refreshFalse["refresh"] as? Bool == false)

        let listFixture = try decoder.decode(
            ClientCommand.self,
            from: Data(#"{"kind":"list-boxes","refresh":false}"#.utf8)
        )
        guard case .listBoxes(let refresh) = listFixture else {
            Issue.record("Expected listBoxes")
            return
        }
        #expect(refresh == false)

        let details = ClientCommand.getBoxDetails(boxID: "box-1", logsTail: 20)
        let detailsJSON = try jsonObject(try encoder.encode(details))
        #expect(detailsJSON["kind"] as? String == "get-box-details")
        #expect(detailsJSON["box_id"] as? String == "box-1")
        #expect(detailsJSON["logs_tail"] as? Int == 20)

        let detailsFixture = try decoder.decode(
            ClientCommand.self,
            from: Data(#"{"kind":"get-box-details","box_id":"box-1","logs_tail":20}"#.utf8)
        )
        guard case .getBoxDetails(let boxID, let logsTail) = detailsFixture else {
            Issue.record("Expected getBoxDetails")
            return
        }
        #expect(boxID == "box-1")
        #expect(logsTail == 20)

        let detailsNil = try decoder.decode(
            ClientCommand.self,
            from: Data(#"{"kind":"get-box-details","box_id":"box-1"}"#.utf8)
        )
        guard case .getBoxDetails(let nilBoxID, let nilLogsTail) = detailsNil else {
            Issue.record("Expected getBoxDetails")
            return
        }
        #expect(nilBoxID == "box-1")
        #expect(nilLogsTail == nil)
        let nilJSON = try jsonObject(try encoder.encode(detailsNil))
        #expect(nilJSON["logs_tail"] == nil)
    }

    @Test("boxes-list decodes typed lenient box projections")
    func boxesListDecodes() throws {
        let fixture = """
        {
          "kind": "boxes-list",
          "boxes": [
            {
              "id": "box-1",
              "name": "dev-vm",
              "state": "running",
              "size": "s",
              "image": "debian-13",
              "egress_mode": "airgapped",
              "unknown_future_field": {"x": 1}
            },
            {
              "id": "box-2",
              "name": "build-vm",
              "status": "suspended",
              "size": "m",
              "network_mode": "full_egress"
            }
          ],
          "beta_required": false
        }
        """
        let event = try decoder.decode(ServerEvent.self, from: Data(fixture.utf8))
        guard case .boxesList(let boxes, let betaRequired) = event else {
            Issue.record("Expected boxesList")
            return
        }
        #expect(betaRequired == false)
        #expect(boxes.count == 2)
        #expect(boxes[0].id == "box-1")
        #expect(boxes[0].name == "dev-vm")
        #expect(boxes[0].state == "running")
        #expect(boxes[0].size == "s")
        #expect(boxes[0].image == "debian-13")
        #expect(boxes[0].egressMode == "airgapped")
        #expect(boxes[1].id == "box-2")
        #expect(boxes[1].state == "suspended")
        #expect(boxes[1].image == nil)
        #expect(boxes[1].egressMode == "full_egress")

        // Encoding then decoding keeps the typed projection stable.
        let roundTrip = try decoder.decode(ServerEvent.self, from: try encoder.encode(event))
        #expect(roundTrip == event)
    }

    @Test("box-details decodes info, logs, optional stats blocks and encodes round-trip")
    func boxDetailsDecodes() throws {
        let fixture = """
        {
          "kind": "box-details",
          "box_info": {
            "id": "box-1",
            "name": "dev-vm",
            "status": "running",
            "size": "s",
            "egress_mode": "airgapped"
          },
          "logs": "boot complete\\n",
          "stats": {"cpu_pct": 3},
          "security": {"shields": []},
          "firewall": {},
          "shields": ["web"]
        }
        """
        let event = try decoder.decode(ServerEvent.self, from: Data(fixture.utf8))
        guard case .boxDetails(let info, let logs, let stats, let security, let firewall, let shields) = event else {
            Issue.record("Expected boxDetails")
            return
        }
        #expect(info.id == "box-1")
        #expect(info.name == "dev-vm")
        #expect(info.state == "running")
        #expect(info.size == "s")
        #expect(info.egressMode == "airgapped")
        #expect(logs == "boot complete\n")
        #expect(stats != nil)
        #expect(security != nil)
        #expect(firewall != nil)
        #expect(shields != nil)

        let roundTrip = try decoder.decode(ServerEvent.self, from: try encoder.encode(event))
        #expect(roundTrip == event)

        let minimal = try decoder.decode(
            ServerEvent.self,
            from: Data(#"{"kind":"box-details","box_info":{"id":"box-1"}}"#.utf8)
        )
        guard case .boxDetails(let minimalInfo, let minimalLogs, _, _, _, _) = minimal else {
            Issue.record("Expected boxDetails")
            return
        }
        #expect(minimalInfo.id == "box-1")
        #expect(minimalInfo.name.isEmpty)
        #expect(minimalInfo.state == "unknown")
        #expect(minimalLogs.isEmpty)
    }

    @Test("micro-vm-output fixture uses Rust field names")
    func microVmOutputFixture() throws {
        let fixture = """
        {"kind":"micro-vm-output","box_id":"box-1","exit_code":3,"stdout":"out","stderr":"err"}
        """
        let event = try decoder.decode(ServerEvent.self, from: Data(fixture.utf8))
        guard case .microVmOutput(let boxID, let exitCode, let stdout, let stderr) = event else {
            Issue.record("Expected microVmOutput")
            return
        }
        #expect(boxID == "box-1")
        #expect(exitCode == 3)
        #expect(stdout == "out")
        #expect(stderr == "err")
        let encoded = try jsonObject(try encoder.encode(event))
        #expect(encoded["kind"] as? String == "micro-vm-output")
        #expect(encoded["box_id"] as? String == "box-1")
    }

    @Test("microVmExec bounds match the host policy contract")
    func microVmExecBounds() throws {
        let valid = ClientCommand.microVmExec(
            boxID: "box-1",
            command: "echo ok",
            cwd: nil,
            timeoutSeconds: 60,
            idempotencyKey: "ios:req-1"
        )
        try valid.validateBounds()

        let cases: [(ClientCommand, WireValidationError)] = [
            (
                .microVmExec(boxID: "", command: "id", cwd: nil, timeoutSeconds: nil, idempotencyKey: nil),
                .invalidMicroVmBoxID
            ),
            (
                .microVmExec(boxID: "../box", command: "id", cwd: nil, timeoutSeconds: nil, idempotencyKey: nil),
                .invalidMicroVmBoxID
            ),
            (
                .microVmExec(boxID: "box/1", command: "id", cwd: nil, timeoutSeconds: nil, idempotencyKey: nil),
                .invalidMicroVmBoxID
            ),
            (
                .microVmExec(boxID: "box-1", command: "   ", cwd: nil, timeoutSeconds: nil, idempotencyKey: nil),
                .invalidMicroVmCommand
            ),
            (
                .microVmExec(
                    boxID: "box-1",
                    command: String(repeating: "x", count: 8193),
                    cwd: nil,
                    timeoutSeconds: nil,
                    idempotencyKey: nil
                ),
                .invalidMicroVmCommand
            ),
            (
                .microVmExec(boxID: "box-1", command: "id", cwd: String(repeating: "x", count: 1025), timeoutSeconds: nil, idempotencyKey: nil),
                .invalidMicroVmCwd
            ),
            (
                .microVmExec(boxID: "box-1", command: "id", cwd: nil, timeoutSeconds: 0, idempotencyKey: nil),
                .invalidMicroVmTimeout
            ),
            (
                .microVmExec(boxID: "box-1", command: "id", cwd: nil, timeoutSeconds: 601, idempotencyKey: nil),
                .invalidMicroVmTimeout
            ),
            (
                .microVmExec(boxID: "box-1", command: "id", cwd: nil, timeoutSeconds: nil, idempotencyKey: "has space"),
                .invalidMicroVmIdempotencyKey
            ),
            (
                .microVmExec(boxID: "box-1", command: "id", cwd: nil, timeoutSeconds: nil, idempotencyKey: "a..b"),
                .invalidMicroVmIdempotencyKey
            ),
            (
                .getBoxDetails(boxID: "bad/id", logsTail: nil),
                .invalidMicroVmBoxID
            ),
        ]
        for (command, expected) in cases {
            do {
                try command.validateBounds()
                Issue.record("Expected \(expected) for \(command)")
            } catch let error as WireValidationError {
                #expect(error == expected)
            }
        }
    }

    @Test("RemoteCommandEnvelope carries the same request_id and command keys")
    func envelopeCodec() throws {
        let envelope = RemoteCommandEnvelope(
            requestID: "req-1",
            command: .microVmExec(
                boxID: "box-1",
                command: "echo hi",
                cwd: nil,
                timeoutSeconds: 30,
                idempotencyKey: "ios:req-1"
            )
        )
        let json = try jsonObject(try encoder.encode(envelope))
        #expect(json["request_id"] as? String == "req-1")
        let command = try #require(json["command"] as? [String: Any])
        #expect(command["kind"] as? String == "micro-vm-exec")
        #expect(command["timeout_s"] as? Int == 30)
        #expect(command["idempotency_key"] as? String == "ios:req-1")
        try envelope.validateBounds()

        let decoded = try decoder.decode(RemoteCommandEnvelope.self, from: try encoder.encode(envelope))
        #expect(decoded == envelope)
    }

    @Test("Remote MicroVM errors map disabled policy and old-host hints")
    @MainActor
    func errorMappingUsesPolicyAndUpdateHints() {
        let disabled = HarnessCoordinator.mapRemoteMicroVmError(
            ZDRTransportError.commandRejected(
                code: "harness_error",
                message: "MicroVM execution via remote control is disabled on this computer. Enable it with \"allow_microvm_exec\": true."
            ),
            isListing: false
        )
        #expect(disabled == .disabledOnComputer)
        #expect(disabled.errorDescription?.contains("disabled on this computer") == true)

        let oldListHost = HarnessCoordinator.mapRemoteMicroVmError(
            ZDRTransportError.timeout,
            isListing: true
        )
        #expect(oldListHost == .updateComputer)
        #expect(oldListHost.errorDescription == "Update the computer to enable remote MicroVM execution.")

        let oldExecHost = HarnessCoordinator.mapRemoteMicroVmError(
            ZDRTransportError.commandRejected(
                code: "validation_failed",
                message: "unknown variant `micro-vm-exec`"
            ),
            isListing: false
        )
        #expect(oldExecHost == .updateComputer)

        let slowExec = HarnessCoordinator.mapRemoteMicroVmError(
            ZDRTransportError.timeout,
            isListing: false
        )
        #expect(slowExec == .timedOut)
        #expect(slowExec.errorDescription?.contains("update the computer") == true)

        let hostPolicy = HarnessCoordinator.mapRemoteMicroVmError(
            ZDRTransportError.commandRejected(
                code: "harness_error",
                message: "MicroVM box 'box-2' is not allowed by this computer's remote policy."
            ),
            isListing: false
        )
        #expect(hostPolicy == .commandFailed("MicroVM box 'box-2' is not allowed by this computer's remote policy."))

        let output = RemoteMicroVmOutput(
            harnessID: "harness-1",
            harnessName: "Studio Mac",
            boxID: "box-1",
            exitCode: 7,
            stdout: "partial...[truncated]",
            stderr: ""
        )
        #expect(output.provenanceLabel == "Via Studio Mac")
        #expect(output.wasTruncated)

        let notTruncated = RemoteMicroVmOutput(
            harnessID: "harness-1",
            harnessName: "Studio Mac",
            boxID: "box-1",
            exitCode: 0,
            stdout: "ok",
            stderr: "warn"
        )
        #expect(!notTruncated.wasTruncated)
    }
}
