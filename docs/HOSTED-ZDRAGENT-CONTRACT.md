# Hosted zdrAgent on iOS — verified contract (2026-12-19)

Scope: the iOS hosted-agent surface at `zdr-ios` HEAD `a282bb6` (on top of Build 25
`f2bfd1c`) talking to the zdr.sh account API, which relays to a hosted zdrAgent cloud
runtime. This is the contract iOS actually decodes and the needs iOS has from the
zdrAgent/runtime work.

## 1. Runtime identity and capabilities

`GET /api/agents` (home) carries:

```json
{
  "agent": {
    "id": "...", "name": "Atlas", "purpose": "...", "state": "ready",
    "kind": "zdr-agent", "conversation_id": "...", "health": "healthy"
  },
  "product": {"fee_eur": "0.00", "period": "month", "model": "deepseek-dgx"},
  "kinds": [{
    "id": "zdr-agent", "name": "zdrAgent", "available": true,
    "capabilities": ["agentkit.tools.v1", "shell", "file"]
  }],
  "default_kind": "zdr-agent"
}
```

- iOS creates with `kind` equal to `default_kind` when it is non-empty.
- `agent.kind == "zdr-agent"` is the integrated runtime; the runtime is fixed for an agent.
- zdrAgent advertises `agentkit.tools.v1` with `shell` and `file` only. It does **not**
  advertise `agentkit.approvals.v1`, so iOS must not show approval UI for it; the store's
  `approvalsAdvertised` is false unless the kind lists the approvals contract.
- `GET /v1/capabilities` on the cloud runtime was verified live:
  `{"contract":"agentkit.tools.v1","tools":["shell","file"],"version":"0.91.0"}`.

## 2. Account-API routes iOS uses

All account calls carry `Authorization: Bearer <api key>` and, when known,
`X-Account-Id`; writes also carry the session cookie + `X-CSRF-Token` double submit.
`POST /api/auth/session` is the bootstrap; 404/405 is accepted as a no-op for
API-key-only deployments.

| Route | iOS use |
|---|---|
| `GET /api/agents` | home, current agent, kinds, product |
| `POST /api/agents` | create `{name, purpose, kind?}`; response is the same home |
| `GET/PATCH /api/agents/{id}/settings` | runtime, model, reasoning, external effects, instructions, box size, keep awake, **vault_id** |
| `POST /api/agents/{id}/conversation` | bind conversation, returns `{conversation_id}` |
| `GET /api/chat/conversations/{id}/messages?after=N` | transcript rows `{id,seq,role,parts,state,...}`; `X-Has-More` header |
| `GET /api/agents/{id}/runs` | runs list `{runs:[...], next_before?}` |
| `GET /api/agents/{id}/events` | transitions snapshot `{events:[...]}` |
| `POST /api/chat/turns` | turn stream (below) |
| `POST /api/agents/{id}/approvals/{approvalId}` | only when the kind advertises approvals |
| `POST /api/agents/{id}/pause`, `/resume`, `/rebuild`; `DELETE /api/agents/{id}` | lifecycle |
| `GET /api/accounts` | account-id resolution when no `X-Account-Id` is known |

Settings `vault_id` has three states, and iOS sends them distinctly:

- omitted = leave the binding unchanged;
- string = bind that vault (the account must own it);
- `null` (`clearVaultID`) = clear the binding. The iOS `HostedAgentSettingsPatch` encodes
  an explicit `NSNull` for this, never an empty string.

## 3. Turn request and SSE stream

iOS `POST /api/chat/turns` body:

```json
{
  "messages": [{"role": "user", "content": "..."}],
  "stream": true,
  "stream_options": {"include_usage": true},
  "conversation_id": "...",
  "turn_id": "<uuid>",
  "model": "deepseek-dgx"
}
```

Headers: `Accept: text/event-stream`, `X-ZDR-Client: ios`, `X-Account-Id`,
`Authorization`, session/CSRF on the real gateway. `model` is the product's deployment
default; it is omitted when the home response names none.

iOS accepts both gateway-normalized frames and raw zdrAgent run frames:

| Frame | iOS event |
|---|---|
| `run.started` with `run_id`, `conversation_id`, `model`, `capabilities` | `.started` (capability handshake) |
| `delta` `{text}` / OpenAI `choices[].delta.content` | `.text` (coalesced) |
| `reasoning` `{text}` / `choices[].delta.reasoning_content` | `.reasoning` |
| `tool_call` `{run_id,call_id,tool,subject,args}` | `.tool(.toolCall)` |
| `tool_output` `{...output,exit_code,truncated...}` | `.tool(.toolOutput)` |
| `tool_error`, `file_change`, `security_notice` | `.tool(...)` |
| `run.completed` with usage | `.usage` / `.finished` |
| `run.failed` `{code,message}` | `.failure` unless code is a stopped code |
| `run.stopped` | `.stopped` |
| `[DONE]` | `.done` |

Stopped codes normalized by iOS: `stopped`, `agent_stopped`, `agent_interrupted`,
`cancelled`, `canceled`. A stopped turn is **not** a failure: partial text stays marked
stopped and the surface returns to Ready. Other codes remain failures with their own
message.

**Stop contract:** there is no dedicated stop route in the current account API. iOS
cancels the URLSession request, closing the HTTP connection; the gateway must propagate
that reader-cancel to the zdrAgent `/v1/run` request and mark the run stopped. The
zdrAgent cloud runtime must cancel the upstream model call and release the conversation
lock so the next turn is accepted. Verified live: closing after the first delta was
followed by a successful next turn in the same conversation (not `busy`).

**Error contract:** pre-stream errors are HTTP 401/400/404/502 with
`{"error":{"code","message"}}`; live bad runtime bearer returned
`401 {"error":{"code":"unauthorized","message":"a valid runtime bearer token is required"}}`.
A live unknown-model turn returned HTTP 200, `run.started`, then
`run.failed {"code":"upstream","message":"The model \"...\" does not exist or is not available to this key..."}`.
iOS surfaces the message in `lastError` and settles the assistant row as failed; never
as an empty success.

## 4. zdrAgent cloud `/v1/run` (what the gateway relays)

`POST /v1/run` with runtime bearer `ZDR_RUNTIME_TOKEN`:

```json
{"input":"...","conversation_id":"main","run_key":"<turn uuid>","images":[]}
```

Headers iOS/gateway should forward per turn: `X-Duckling-Model`,
`X-Duckling-Reasoning-Effort`, `X-Duckling-External-Effects` (`allow` for the
current iOS external-effects setting), `X-Duckling-Agent-Name`,
`X-Duckling-Agent-Purpose`, `X-Duckling-Agent-Instructions`.

The runtime is the source of truth for `run.started` capabilities, `delta`/`reasoning`,
tool frames, `run.completed` usage, `run.failed` codes, and run_key idempotency.
Observed error codes: `upstream` for an unavailable model, HTTP 401 `unauthorized` for a
bad runtime bearer. The zdrAgent runtime contract now also pins `bad_request`, `busy`,
`stopped`, `timeout`, `tool_budget`, `workspace` and `guard_blocked` (optional
`ZDR_GUARD_MODE=block`); iOS maps every non-stopped code to a failed turn with the
runtime's message and maps `stopped` to Stopped. Its current cloud contract advertises
shell/file only; no vault, memory, web, plan or approval tools. Optional guard tool
errors use `tool_error` code `guard_blocked`.

## 5. Memory / vault scoping needs from the zdrAgent work

The zdr.sh gateway owns vault memory for hosted agent keys; zdrAgent cloud has no vault
tool. The owner-reported bug was confirmed by the zdrAgent chat and fixed in
`rackduckai` `638318a7e`, with vault-isolation residuals F2–F6 fixed by `v7.127.3`
(deployed in production; production is `v7.127.3`):

- before: every `KindAgent` key forced `Recall/Tools/InjectNote`, and a `NULL`
  `api_keys.vault_id` fell back to the account's oldest/default vault;
- after: `KindAgent` + nil `vault_id` gets zero vault memory (no recall, no `memory_*`
  tools, no note); a bound agent resolves only `GetVault(account_id, vault_id)`;
  user/chat keys keep the default-vault fallback.

iOS-side guarantees verified by the live test and unit suites:

- unbound settings show `vault_id: null`; binding then clearing sends string then
  explicit `null`;
- burn/sign-out clears `agent`, `settings`, `messages`, `conversationID`,
  `lastRunStarted`, and returns `.signedOut`, so a new account cannot see the prior
  account's agent, transcript or vault binding;
- changing the API key recreates the `HostedAgentStore` (the coordinator keys it by
  `resolvedRedactionAPIKey()`), and the prior store is burned.

**Needs from the zdrAgent/runtime work:**

1. Keep the `run.started` / `run.failed` / `run.completed` frame shapes stable, or
   update this contract when they change; iOS already reads raw zdrAgent frames.
2. Keep client-disconnect cancellation propagating to the runtime and releasing the
   conversation lock; do not emit a generic failure for a caller stop.
3. Keep zdrAgent cloud's `GET /v1/capabilities` honest: until vault/memory tools are
   actually implemented, do not advertise them. If memory/vault tools are added, define
   their account/agent/conversation scope and prompt-injection boundary first.
4. Ensure the gateway preserves `run.failed` code/message and the stopped-code
   vocabulary; do not turn an upstream model error into an empty `run.completed`.
5. No cross-user vault access: a bound agent must only resolve a vault owned by the
   key's account; an unbound agent must never fall back to an account default vault.

## 6. Verified live evidence

Local zdrAgent cloud `0.91.0` (`deepseek-dgx`), adapter `scripts/zdr-agent-e2e-adapter.py`,
and iOS `HostedAgentStore`/`HostedAgentHTTPTransport` live test
(`HostedZdrAgentLiveE2ETests`, opt-in via `/tmp/zdr-ios-zdrAgent-e2e.json`):

- create → agent kind `zdr-agent`, state ready;
- streaming chat → completed assistant text, `lastRunStarted.capabilities.tools`
  includes `shell`;
- shell tool → `tool_call`/`tool_output`, assistant text `ios-tool-ok`;
- stop → partial answer preserved with state `stopped`, connection returns ready;
- upstream error → failed assistant row + connection failed with runtime message;
- vault settings → null → `vault-e2e` → null round trip;
- burn → all account-scoped state cleared;
- the live test passed in **15.85 s**.

Direct runtime probes (not through iOS): pong turn `run.started` 0.047 s, first
reasoning 3.44 s, first delta 7.06 s, completed 7.25 s; shell-tool turn first
`tool_call` 5.76 s, `tool_output` 5.78 s, first delta 6.60 s, completed 6.68 s;
unknown model `run.failed` at 0.158 s. A separate latency run is recorded in
`audit/ios-zdrAgent-latency-2026-12-19.md`.
