# Admin Console, Notifications & Operator Management

This document is the iOS-facing contract for the zdr.sh admin backend.
Source of truth for the server: `ZDR-sh/zdr-ios` sibling repository
`rackduckai` (the zdr.sh site/gateway), `gateway/internal/admin`,
`gateway/internal/realtime`, and `gateway/internal/identity`. The contract was
last reconciled on 2026-12-17 against backend `v7.123.0` (`248bfc731`); the iOS
implementation began against the verified `v7.122.0` Wave 124 handoff.

> **Production compatibility note (2026-12-28, Build 28 audit).**
> Production `https://zdr.sh` now serves the Rust ZDR-web backend under
> `/api/v1/*`. The legacy `/api/auth/*`, `/api/admin/*`, and `/api/ws` paths
> this build calls return **404** on production (verified with unauthenticated
> probes on 2026-12-28). Until the backend adds compatibility routes or the app
> gets a `/api/v1` adapter, the admin console, admin realtime/background feed,
> and APNs registration below cannot work against production:
>
> - **Missing legacy auth routes:** `/api/auth/login/mfa`,
>   `/api/auth/stepup`, `/api/auth/stepup/passkey/{begin,finish}`. The new
>   backend uses `/api/v1/auth/login`, `/2fa/verify` (`mfa_token` + `code`),
>   `/passkey/login/{start,finish}`, and `/passkey/register/{start,finish}`;
>   `AdminUser` checks `platform_role` only (no MFA-passed guard or step-up).
> - **Missing admin data routes:** `pulse`, `events`, `economics`,
>   `customers` (list/detail/lifecycle), `invitations`, `pricing/policy`,
>   `pricing/apply`, singular `webhook*`, and all of `/api/admin/push/devices`.
>   The new backend exposes `/api/v1/admin/overview`, `/analytics/profitability`,
>   `/providers`, `/routes`, `/pricing*`, `/management`, `/webhooks` and related
>   control-plane resources with different response shapes.
> - **Missing realtime/APNs implementation:** there is no `/api/ws`, no
>   `admin_event` feed, no push-device storage/route, no APNs sender or payload
>   builder, and no sale/deposit/plan push trigger. The outbound admin webhook
>   triggers already exist in `billing.rs` (`deposit_credited`,
>   `deposit_detected`, `plan_activated`/`plan_canceled`, refunds/disputes) and
>   `admin.rs` (`shirudo_containment`); `plan_renewed` is allowlisted but has no
>   trigger.
> - **Auth differences:** the new backend accepts the `zdr_session` cookie or
>   `Authorization: Bearer zdr_sess_...` and does not use the old
>   `__Host-rd_csrf` / `X-CSRF-Token` pair.
> - **Expected push contract when restored:** register
>   `{token, environment: "sandbox"|"production", device_name}` with the admin
>   session; APNs `userInfo` must include top-level `route: "admin"`, an alert,
>   `sound: "default"`, `interruption-level: "time-sensitive"`,
>   `thread-id: "sh.zdr.thread.admin"`, and an event ID for deduplication.

## 1. Interactive admin session

API-key sessions are deliberately **not** used for admin access. The app opens
an isolated admin session:

1. `POST /api/auth/login` with `{email, password}` on the app origin
   (`https://zdr.sh`), receiving `{user, mfa_required}` and the
   `__Host-rd_session` cookie.
2. When MFA is required, `POST /api/auth/login/mfa` with exactly one of
   `{code}` or `{recovery_code}`. A staff member with a passkey can instead use
   `POST /api/auth/passkeys/login/begin` and `/finish` through Authentication
   Services (`AdminPasskey.swift`), including a discoverable sign-in flow that
   starts from the signed-out screen.
3. `GET /api/auth/me` verifies `user.role` is `owner` or `admin` and that MFA
   is enrolled/passed. `support`, `viewer`, `user`, and `member` are rejected
   for the admin console.
4. Every mutation sends `X-CSRF-Token` equal to the `__Host-rd_csrf` cookie.
   On a CSRF 403 without a token, the transport retries once after capturing
   the server-issued cookie.
5. The admin session and event cursor live in a dedicated Keychain service
   (`ZDRKeychainService.adminSession`, account `session-cookies`) and dedicated
   `UserDefaults` keys, isolated from hosted-agent/API-key credentials. Sign-out
   and Burn clear both.
6. Step-up (`POST /api/auth/stepup`) accepts authenticator or recovery code;
   passkey step-up uses `/api/auth/stepup/passkey/{begin,finish}`. The sheet
   offers the method the account can satisfy. `reauth_required` is surfaced as
   an expired-verification message and refreshed through the same step-up
   flow; passkey-only accounts are told to use their passkey.
7. `support`/`viewer` routes exist on the server but the iOS console stays
   owner/admin because its Pulse, Events, Customers and Webhook data expects
   the write-role guard.

Primary code: `Packages/ZDRKit/Sources/ZDRProtocol/AdminTransport.swift`,
`AdminStore.swift`, `AdminModels.swift`, and
`ZDRApp/App/Features/AdminConsoleView.swift`.

## 2. Implemented operator console

`AdminConsoleView` is opened from Settings/Account and has five tabs:

| Tab | Backend routes | Notes |
|---|---|---|
| Pulse | `GET /api/admin/pulse?window=24h\|7d\|30d` | Operator totals, rails, top users, recent sales, provider balances, Monero treasury, warnings, degraded subsystems. |
| Events | `GET /api/admin/events?since_id=&limit=` | Newest-first live feed with severity colouring, including `warn`. |
| Customers | `GET /api/admin/customers?sort=&cursor=&q=`, `GET /api/admin/customers/{id}`, customer mutations, `/api/admin/invitations` | Searchable directory, cursor pagination for `sort=created`, detail/editor sheets, full customer lifecycle and staff invitations. |
| Webhook | `GET/PUT/DELETE /api/admin/webhook`, `/rotate`, `/test`, `/deliveries` | Outbound event-webhook configuration, one-time signing secret, test send, and delivery log. Owner-only mutations; owner/admin reads. |
| Pricing | `GET /api/admin/overview`, `GET /api/admin/economics`, `PUT /api/admin/pricing/policy`, `POST /api/admin/pricing/apply` | Dynamic economics and owner-only policy controls with step-up sheet. |

### Owner-only pricing

`PUT /api/admin/pricing/policy` and `POST /api/admin/pricing/apply` are owner
only on the server. The app hides the policy controls for a non-owner admin and
`AdminStore` also refuses to send them, showing "Owner access is required to
change pricing policy."

### Customer management (v7.123)

`AdminCustomerDetailView` reads the live detail response
`{person, account, accounts, mfa, keys, payments, usage_30d, usage_30d_days,
agent}` and tolerates additive fields. It displays identity, account wallet and
subscription state, limits, MFA enrolment, API-key counts, and 30-day usage.
Supported actions via `AdminCustomerAction`:

| Action | Request |
|---|---|
| Suspend | `POST /api/admin/customers/{id}/suspend {reason}` |
| Reactivate | `POST /api/admin/customers/{id}/unsuspend` |
| Sign out everywhere | `POST /api/admin/customers/{id}/logout-all` |
| Resend verification | `POST /api/admin/customers/{id}/resend-verification` |
| Mark email verified | `POST /api/admin/customers/{id}/verify {reason}` |
| Reset second factors | `POST /api/admin/customers/{id}/reset-factors {reason, acknowledge_no_notice}` |
| Change staff role (owner only) | `PATCH /api/admin/customers/{id}/role {role}` |
| Replace account limits | `PUT /api/admin/customers/{id}/limits {concurrency?, rpm?, daily_cap_nano?, monthly_cap_nano?}` |

The detail sheet now also offers the limits editor (concurrency, RPM, daily and
monthly caps entered in EUR and converted exactly to whole nano-EUR), free-model
entitlements, subscription grant/cancel/expire, account close/erase, creating a
customer, and invitations. Owner-only actions are hidden from non-owners and
the store guards them; self-target and staff-target restrictions are reflected
in the action matrix. Backend mutations are audited server-side. On success the
store reloads the detail and the current page so stale rows are replaced.

### Passkey authorization

`AdminPasskeyAuthorizing` is an injectable `@MainActor` boundary. The shipping
`SystemAdminPasskeyAuthorizer` uses
`ASAuthorizationPlatformPublicKeyCredentialProvider` to produce a WebAuthn
assertion for the gateway challenge, and signs in or steps up through the
admin transport. Simulator coverage uses an injected fake; no hardware
authenticator was exercised in this pass. Registration UI is not exposed; the
console signs in with passkeys already enrolled on the web account.

## 3. Realtime admin WebSocket

- URL: `wss://zdr.sh/api/ws` (derived from the validated app origin).
- Handshake: session cookie only, plus `Origin: https://zdr.sh`,
  `X-ZDR-Client: ios`. The gateway rejects missing/foreign origins. The iOS
  connector explicitly sets `Origin` because native URLSession does not
  consistently synthesize it.
- Client sends `{"op":"sub","ch":"admin"}`. Server acknowledges
  `{"type":"subscribed","ch":"admin","ts":…}`.
- Frames on the admin channel: `admin_event` (persisted event feed entry),
  `metrics` (per-usage-batch metrics), and `payment` (top-up paid). iOS decodes
  `admin_event`; `metrics` and `payment` are ignored safely because every
  relevant transition also emits an independent `admin_event`.
- `{"type":"lag"}` triggers a feed + pulse catch-up.
- `{"type":"error","code":…}` fails the subscription; iOS leaves the receive
  loop, backs off, catches up, and resubscribes. A `forbidden` error signs out
  and wipes the admin session. Session revocation/demotion closes the socket
  with `1008`; repeated store failures close with `1013`.
- On every successful `subscribed`, the store pulls missed events and pulse.
  Subscriptions are fire-and-forget with no replay.

The server allows only owner/admin, MFA-passed, non-key-exchanged sessions on
the admin channel. The app only opens it after local `/api/auth/me`
verification and closes it on backgrounding.

## 4. Admin notifications

- **Foreground:** WS `admin_event` frames are merged and deduplicated, then
  local notifications are posted for owner/admin sessions.
- **Background:** `BGAppRefreshTask` identifier
  `sh.zdr.ios.admin.events-refresh` (registered by
  `ZDRAppNotificationDelegate`, permitted identifier and `fetch` mode present in
  `Info.plist`) polls `/api/admin/events?since_id=<maxSeenId>&limit=100`,
  re-verifies owner/admin+MFA, and posts local notifications. The app schedules
  the next refresh after a successfully verified poll, including a cold BGTask
  launch where foreground bootstrap has not set `isAdminAuthorized` yet.
- **Cursor and overflow:** events are newest first with IDs from a monotonic
  server counter, capped at the last 200 entries / 7 days. The app seeds
  `maxSeenId` on first sign-in without notifying, deduplicates WS-delivered IDs,
  and processes misses in ascending ID order. A background wake posts at most
  `maxNotificationsPerBackgroundWake` (10) notifications and advances the cursor
  only through events it actually delivered; the rest are delivered on later
  wakes. This fixed a prior loss of events beyond the 10th.
- **Foreground gap:** on background→active the store pulls events since the
  cursor and refreshes pulse before resuming the socket; a reconnect/subscribed
  event also performs catch-up. `lag` does the same.
- **Account-session APNs registration (Build 28):** independent of the legacy
  admin cookie console, a signed-in account with notification permission and
  the admin-alerts preference enabled registers `{token, environment,
  device_name}` with `POST {apiOrigin}/v1/admin/push/devices` using
  `Authorization: Bearer <account API key>`. Sign-out calls
  `DELETE /v1/admin/push/devices/{token}` before the account key is revoked.
  The backend returns 403 for non-admin accounts and the app ignores it. A
  `POST /v1/admin/push/test` helper exists in the transport for verification.
  The planned payload is `aps.alert.title/body`, `sound=default`,
  `interruption-level=time-sensitive`, `thread-id=sh.zdr.thread.admin`, and
  top-level `route=admin` plus `kind` and an event ID. This path is deployed by
  the backend separately; see the production compatibility note at the top of
  this document for the legacy console routes.
- **APNs sale/deposit push (Build 23, legacy admin session):** the app also
  registers its APNs device token with `POST /api/admin/push/devices` after a
  legacy admin session is verified and notification permission is granted. The gateway pushes every
  `deposit_detected`, `deposit_credited`, `plan_activated` and `plan_renewed`
  event over APNs with `sound=default`, `interruption-level=time-sensitive`,
  thread `sh.zdr.thread.admin`, and `route=admin` so a tap opens the operator
  console. Production uses `api.push.apple.com`; Debug registers the sandbox
  environment. A 410/BadDeviceToken response prunes the token. Other admin
  events and hosted-agent alerts remain local from the WS/BG refresh path.
- **First-admin opt-in:** the first verified admin sign-in on an install requests
  notification permission and enables the "Sales, deposits & admin alerts"
  preference once; a later explicit Settings choice is respected.
- **No silent APNs claim for non-money events:** `ITSAppUsesNonExemptEncryption=false`.
  Time Sensitive Notifications entitlement is present so urgent admin/hosted
  local alerts and money pushes can break through Focus. A `BGAppRefresh` wake
  is opportunistic by iOS design.

### Known delivery limits

The HTTP feed has no pagination metadata beyond `since_id` and `limit ≤ 100`.
If more than 100 events accumulate between polls, the server returns only the
newest 100, so the oldest unseen IDs cannot be retrieved; a lossless guarantee
requires a server ascending/next-cursor mode (coordination item below).
The webhook configuration UI is present for outbound admin event deliveries and
APNs pushes money events to registered staff devices.

## 5. Backend coordination requests (zdr.sh / rackduckai)

The iOS app is aligned with `v7.123.0` as of this build. Open requests for the
zdr.sh codebase owner:

1. **Event feed continuation for lossless catch-up:** return `has_more` +
   `next_before_id` support, an ascending order option, or a next-cursor so
   clients more than 100 events behind can retrieve every unseen ID. Today only
   `since_id`+newest-first+limit is available.
2. **Preserve additive contract:** keep `AdminEvent` wire fields
   (`id, kind, severity, title, detail, amount_eur?, rail?, plan_code?,
   account_name?, created_at`) and the admin auth/WS/step-up routes stable.
   `amount_eur` is now a decimal string; iOS decodes both strings and numbers.
3. **Admin notifications:** if new notification kinds/routes are added, add them
   to the eight-kind set and emit a persisted `admin_event` alongside any
   channel-only frame so reconnect catch-up remains possible (the iOS app already
   decodes any event kind string and renders unknown kinds as its fallback).
4. **WebSocket Origin:** native clients send `Origin`; server origin policy is
   fine, keep the app-origin match documented. Replay remains client-driven.
5. **Passkeys and reauth:** passkey sign-in and step-up are implemented against
   the current begin/finish and `/api/auth/stepup/passkey` contracts. Keep the
   assertion challenge/query semantics stable. Passkey registration remains on
   the web account; `reauth_required` is handled through fresh step-up.

## 6. Verification

- `scripts/asc.py` and `docs/RELEASE.md` cover signing and TestFlight delivery.
- `ZDRKit-Package` tests include Wave 124/125 transport/store/WS/background
  notification, webhook, customer management and passkey state-machine coverage.
- `ZDRAppTests` include admin console UI/state, privacy-manifest and
  source-compliance checks.
- Live App Store Connect verification for Build 22 is recorded in
  `docs/AUDIT-2026-12-17-build22.md`.
