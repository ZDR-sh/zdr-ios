# Hosted agent API (the account routes the phone uses)

Status: implemented by `ZDRApp` and `ZDRProtocol` (`HostedAgentHTTPTransport`,
`HostedAgentStore`).
Owner: iOS client. The gateway is the source of the shapes; this document
records the exact routes the phone calls, the words each one answers with, and
the places the platform has no surface the app needs.

The agent surface is chat plus control of the account's one hosted
agent. It is not a dashboard: a person opens it to see whether the agent is
answering, to read the conversation, to answer an approval, or to stop a turn.

## Origin & Authentication

All `/api/*` account routes (`/api/agents/*`, `/api/accounts`, `/api/chat/*`)
are served on the web app origin `https://zdr.sh` (`ZDRCloudTransport.webAppOrigin` /
`appOrigin`), **not** `https://api.zdr.sh` (which serves `/v1/*` API-key routes).
`HostedAgentHTTPTransport` enforces HTTPS (TLS 1.3 minimum), blocks HTTP 3xx
redirects so session cookies and bearer tokens are never forwarded across hosts,
and disables `URLCache`.

The account API is the web console's, and it authenticates the way the console
does:

- the `__Host-rd_session` session cookie (`identity.LoadSession`);
- `X-Account-Id: <account uuid>`, the account the request acts for
  (`accounts.RequireAccount`, `gateway/internal/accounts/accounts.go`);
- on every write, `X-CSRF-Token` equal to the `__Host-rd_csrf` cookie
  (`identity.CSRF`). A refusal re-issues the cookie and the client retries once
  with the new value.

A `zdr-` API key bearer is accepted on `/v1/*`, and the phone still sends it,
but it is not what authenticates `/api/*`: a bare key is answered 401 on the
account routes. Every `/api/*` handler is mounted behind the session, and
`X-Account-Id` is mandatory even for a session with one account.

The phone has no browser to hold a cookie, so it signs in the way a native
client must: `POST /api/auth/session` with the device key as its bearer
credential (`HostedAgentHTTPTransport.bootstrapSession`). The route answers the
session cookie every other account route reads, and the transport presents it
from then on. It is idempotent, rate limited per address, and a deployment that
does not serve it (404) leaves the client with the key and a 401 the error
mapping reports as signed out.

The phone learns the account id from `GET /api/accounts` (the accounts the
signed-in user is a member of) when it was not given one, and sends it on every
call after that.

`X-ZDR-Client: ios` is informational. No query string carries a secret.

## Routes

| Client call | Route | Handler |
|---|---|---|
| `fetchHome` | `GET /api/agents` | `agents.go:1077` |
| `createAgent` | `POST /api/agents` | `agents.go:1130` |
| `updateProfile` | `PATCH /api/agents/{id}` | `agents.go:591` (route table) |
| `bindConversation` | `POST /api/agents/{id}/conversation` | `agents.go:1402` |
| `setPaused(true)` | `POST /api/agents/{id}/pause` | `agents.go:3101` |
| `setPaused(false)` | `POST /api/agents/{id}/resume` | `agents.go:3193` |
| `rebuild` | `POST /api/agents/{id}/rebuild` | `agents.go:2688` |
| `deleteAgent` | `DELETE /api/agents/{id}` | `agents.go:3320` (step-up required) |
| `fetchRuns` | `GET /api/agents/{id}/runs` | `agents.go:1764` |
| `fetchTransitions` | `GET /api/agents/{id}/events` | `agents.go:1509` |
| `decideApproval` | `POST /api/agents/{id}/approvals/{approvalId}` | `approvals.go:94` |
| `fetchMessages` | `GET /api/chat/conversations/{id}/messages` | `conversations.go:516` |
| `turn` | `POST /api/chat/turns` | `handlers.go:402`, stream in `agent.go:418` |

There is no `GET /api/agents/{id}/messages`, no
`GET /api/agents/{id}/approvals`, and no
`POST /api/agents/{id}/runs/{runId}/stop`. The conversation and its transcript
live in the chat store; approvals arrive on the turn stream and are decided by
the approval route.

`GET /api/agents/{id}/events` is a JSON snapshot of the newest lifecycle
transitions, not a stream:

```json
{"events":[{"at":"2026-12-09T09:00:00Z","state":"ready","reason":"resumed","health":"healthy"}]}
```

The phone reads it to say when the agent last changed state. Real-time work
arrives on the turn stream below.

## Home

`GET /api/agents` answers the console's home view unchanged:

```json
{
  "agent": {
    "id": "uuid",
    "name": "Atlas",
    "purpose": "Keep the iOS repo green",
    "state": "ready",
    "billing_suspended": false,
    "kind": "hermes",
    "conversation_id": "uuid",
    "created_at": "2026-12-01T09:00:00Z",
    "health": "healthy",
    "last_checked_at": "2026-12-09T09:00:00Z",
    "last_rebuild": null
  },
  "product": {"fee_eur": "0.00", "allowance_tokens": 2000000, "period": "month", "model": "glm-5.3"},
  "kinds": [{"id": "hermes", "name": "Hosted agent", "summary": "Managed cloud agent", "available": true}],
  "default_kind": "hermes"
}
```

Customer states: `starting`, `ready`, `checking`, `rebuilding`, `paused`,
`ending`, `needs_attention`. The `pause` and `resume` routes answer with the
lifecycle's own word instead (`paused`, `active`, `enrolling`); the client folds
both vocabularies into the same cases and an unknown word decodes to `unknown`
without inventing a meaning. Health values: `healthy`, `not_answering`,
`unchecked`.

## Conversation

`POST /api/agents/{id}/conversation` binds the chat the agent is talked to in
and answers `{"conversation_id":"uuid"}`. It is idempotent: the same agent gets
the same conversation back.

`GET /api/chat/conversations/{id}/messages` is the transcript, chronological,
bounded, with `X-Has-More: true|false`. A row carries the store's parts, not a
joined string:

```json
[{"id":"m1","seq":1,"turn_id":"t1","role":"user",
  "parts":[{"type":"text","text":"Run the tests"}],"state":"done","created_at":"..."}]
```

`?after=<seq>` pages forward from a sequence, which is the client's reconnect
cursor. States: `done`, `streaming`, `error`, `superseded`. The store keeps a
turn an edit or a regenerate replaced; the app hides `superseded` rows, as the
console does.

## Turn stream (SSE)

`POST /api/chat/turns` with a chat completion body:

```json
{"model":"glm-5.3","messages":[{"role":"user","content":"Run the tests"}],
 "stream":true,"stream_options":{"include_usage":true},
 "conversation_id":"uuid","turn_id":"uuid"}
```

A conversation that belongs to an agent runs on its machine; any other
conversation, and any account without an agent, takes the model path. The route
always streams. Frames are the chat SSE the console already parses:

```
data: {"id":"req","object":"chat.completion.chunk","choices":[{"index":0,"delta":{"content":"Hel"},"finish_reason":null}]}

data: {"choices":[{"index":0,"delta":{},"finish_reason":"stop"}]}

data: {"choices":[],"usage":{"prompt_tokens":10,"completion_tokens":3}}

data: {"type":"settled","request_id":"req","price_eur":"0.00","price_nano":0,"model":"glm-5.3"}

data: [DONE]
```

Beside the text:

- `{"type":"agent_event","event_type":"tool_call"|"tool_output"|"tool_error"|
  "file_change"|"security_notice","event":{...},"run_id":"..."}` is the
  machine's typed work-log event. The payload is data and is never interpreted.
- `{"type":"agent_event","event_type":"approval_required","event":
  {"approval_id","call_id","tool","effect","summary","command","target",
  "expires_at","state"},"run_id":"..."}` is a paused external effect. The
  resume token stays on the platform.
- `{"type":"notice","code":"...","message":"..."}` is a pipeline notice.
- `{"error":{"code":"agent_interrupted","message":"..."}}` ends the turn as a
  failure with the platform's own words.

The stream ends at `[DONE]`. A body that ends without it is a drop, and the
client says so rather than calling the turn complete. `X-Request-Id` on the
response names the request; the client keeps it for the failure detail.

## Stop

There is no stop route. The gateway ends the run when the request it is
streaming to goes away (`internal/chat/agent.go`, the reader-cancelled branch:
"the customer's Stop, or a tab that closed"), and marks the run stopped.

The client's Stop cancels the URLSession request, which closes the connection.
The copy says exactly that: stopping ends the turn, and the platform records the
run as stopped, not failed.

## Approvals

`POST /api/agents/{id}/approvals/{approvalId}` takes
`{"decision":"approve"|"deny"|"approve_session"|"approve_category"}` with an
optional `{"scope":"once"|"session"|"category"}` and answers
`{"approval":{...}}` with the approval view:

```
{"id":"uuid","run_id":"uuid","call_id":"...","tool":"...","effect":"network",
 "summary":"Fetch the release notes","command":"curl https://zdr.sh",
 "target":"zdr.sh","state":"pending","created_at":"...","expires_at":"...",
 "decided_at":null}
```

A replay is 409 `already_decided`, an expired card 410, an unknown one 404.
Decisions are single use; the button is disabled while a decision is in flight.

The view has no risk word. The effect classifier's name (`network`,
`credentials`, `git_remote`, `publish`, ...) is what the platform sends, and the
app's risk word is its own presentation of it, used for the row's tone and the
hold before an allow. The minimum hold is the client's; the platform's approval
TTL is the real deadline.

## Errors

Error bodies are `{"error":{"code","message"}}` with the status. The client maps

| Status | Meaning |
|---|---|
| 400 `account_required` / `invalid_account` | the `X-Account-Id` header is missing or foreign |
| 401 | no session: signed out |
| 402 | no usage credit remaining on this account |
| 403 `csrf` / `stepup_required` / `account_suspended` | a session that may not act |
| 404 | not this account's, or deleted |
| 409 | the card or the agent changed under the caller |
| 410 | the approval is past its deadline |
| 429 | `Retry-After` is the wait |
| 5xx | the platform is not answering |

The response's `X-Request-Id` is carried into the failure detail the surface
shows, so a person can quote it.

## Connection states

`signedOut`, `connecting`, `idle`, `ready`, `streaming`, `reconnecting`,
`offline`, `failed(reason, requestID)`. There is no persistent socket: `ready`
means the last read succeeded, `streaming` means a turn request is open, and a
failed read moves to `offline` or `failed` with the reason, never to a greener
badge.

## Notifications

The platform already names the notification-worthy facts in its event matrix.
The phone uses the same four kinds: `agent.approval_requested`,
`agent.run.completed`, `agent.run.failed`, `agent.needs_attention`.

While the app is open these are local notifications
(`LocalHostedAgentNotifier`) with the "Allow once" and "Deny" actions; the
actions resolve through the same `HostedAgentStore.resolve` path as the sheet.

## Privacy and copy rules

- No crypto algorithm names, no internal code names, no em dashes, no emojis,
  no trailing arrows in any string above.
- Approval copy states the consequence, not the mechanism: "Clean build
  artifacts", not "invoke workspace_write".
- The connection badge is only ever `Connected` while the last request or frame
  succeeded. `Reconnecting` and `Offline` are separate faces.

## Cloud Board

The hosted agent surface has no Board. Board tasks are a platform console
concept; if a task exists for the agent, it reaches the phone as an approval or
a run, never as a board screen.

## Known gaps

Each is a surface the app needs and the platform does not have. None is faked:
the client either omits the call or says what it cannot do.

1. The device-login key is exchanged for a session at `POST /api/auth/session`
   (see Authentication). A deployment that has not shipped the route answers
   404, and the account API then answers 401 until a session exists; the client
   reports `signedOut` for it rather than retrying forever.
2. `/v1/me` does not name the account. The client reads the account id from
   `GET /api/accounts` and uses the first account; a person in several accounts
   needs a picker the phone does not have yet.
3. No stop route. The stop is the closed connection (see Stop). The UI says so.
4. No server-push channel on the account API. The app polls nothing while
   closed; a push payload is applied when one arrives, through the same frame
   decoder. Uploading the APNs token is still the platform's to accept.
5. The transcript's image parts are named, not inlined: the app renders text
   parts only.
6. A run's detail (`GET /api/agents/{id}/runs/{runId}`) has no screen. The list
   and the transcript carry the surface today.
7. There is no approvals list. A card raised by a turn whose stream the app no
   longer holds is not re-listed on launch; it stays pending on the machine
   until the turn is retried or `GET /api/agents/{id}/worklog` is read (it
   carries each run's approvals). The app reads approvals from the frames it
   sees, and the screen says "Waiting for you" only for those.
