# Run in MicroVM (via a paired computer)

The paired-computer path lets this iPhone ask an already-paired Mac/Linux computer to
run **one command in an existing MicroVM box**. The request uses the existing
end-to-end encrypted `zdr-remote/v1` channel. The computer executes with **its own ZDR
account/API key and host policy**; no host API key is entered or stored on the phone.
This is separate from the direct Cloud Sandbox console, which uses this iPhone's signed-in
account.

## Using it

1. Open **Targets** and expand the paired-computer row's **⋯** menu (or long-press the
   row) → **Run in MicroVM**. The active chat target does not change.
2. The sheet opens a short-lived encrypted connection, lists the computer's boxes via
   `ListBoxes`, and shows each box's name, id, state, size, and image (or "Image not
   reported" when the gateway omits it). Pick a box, enter a one-line or multiline shell
   command, choose a timeout (5/15/30/60 seconds; default 60), and tap **Run command**.
3. Keep the sheet open while the command runs. A result shows the exit code, stdout,
   stderr, an **Output truncated by the computer** marker when output was capped, and
   provenance **Via <computer>**. The sheet does not automatically retry commands.
4. The iPhone applies its own `SecretScanner` to stdout/stderr after the host already
   redacted them. Treat output as untrusted text.

If the computer's remote policy denies execution, the sheet shows **Disabled on
computer** with the opt-in hint. If listing or running times out/rejects because the
computer is older, it shows **Update the computer to enable remote MicroVM execution**.
A stable idempotency key is generated for each explicit submission and sent with it; an
explicit second tap is a new submission.

## Host prerequisites

The computer must be updated to a build containing the typed `MicroVmExec` contract and
must opt in. The default is deny:

- Preferred: create `<zdr_home>/remote-policy.json` (mode 0600), for example
  `{"schema_version":1,"allow_microvm_exec":true}`. Set `allowed_box_ids`, timeouts,
  command/output caps and idempotency TTL there as needed.
- Temporary fallback only when no policy file exists:
  `ZDR_REMOTE_ALLOW_MICROVM_EXEC=1` (or `true`).
- An existing file wins over the environment; an invalid file falls back to deny.
  The full policy contract is documented in the harness repo at
  `docs/remote-microvm-execution.md`.

There is no host API-key field in the sheet. The iPhone only needs a current pairing
and network reachability to the computer (LAN/Tailscale or relay).

## Contract and limits

- Swift `ClientCommand.microVmExec(boxID:command:cwd:timeoutSeconds:idempotencyKey:)`
  encodes `kind: "micro-vm-exec"` with `box_id`, `command`, and optional snake_case
  `cwd`, `timeout_s`, `idempotency_key`; nil optionals are omitted.
- Swift `listBoxes(refresh:)`, `getBoxDetails(boxID:logsTail:)`,
  `ServerEvent.boxesList`, and `ServerEvent.boxDetails` match the Rust wire names.
  Box JSON is decoded leniently (accepts `state` or `status`, optional image/egress,
  ignores unknown additive fields).
- `HarnessCoordinator.listRemoteMicroVmBoxes(harnessID:)` and
  `HarnessCoordinator.runRemoteMicroVmCommand(harnessID:boxID:command:timeoutSeconds:idempotencyKey:)`
  open a dedicated E2EE transport for the one-off request and always close it. Reply
  correlation uses the existing encrypted request/reply envelope (`reply_to`). No second
  relay or direct gateway call is used. The box-list response timeout is 20 seconds;
  command replies wait `timeout + 20` seconds. The transport's overall command timeout
  remains 120 seconds.
- `cwd` is not supported by the host's first increment and is omitted by the sheet
  (the host rejects it explicitly if sent).
- No create/fork/snapshot/egress mutation, cancellation, streaming, durable job resume,
  or background execution while this app is suspended. Backgrounding may leave the
  outcome unknown; do not assume the command did not run. The host enforces its own
  timeouts and caps, and may impose a lower maximum than the timeout chosen here.
- Direct Cloud Sandbox screens are unchanged and remain the phone's own account path.

## Swift tests

`Packages/ZDRKit/Tests/ZDRProtocolTests/RemoteMicroVmWireTests.swift` locks the
snake_case command/event fixtures, old minimal payload omission, list/details codecs,
typed lenient box projections, and client-side bounds. The app target compiles the sheet
and paired-row entry point in `targets.harness.menu.<name>`.
