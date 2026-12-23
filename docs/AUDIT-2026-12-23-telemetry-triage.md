# Production telemetry triage — zdr-ios (2026-12-23)

Source: `/tmp/zdr-telemetry-all-20261223.json` (311 rows, 16 with `app == "zdr-ios"`).
No telemetry rows were purged, no backend/repo outside `zdr-ios` was changed, and
nothing was deployed. This note records the root cause, fix (or non-actionable
classification) and residual for every `zdr-ios` row.

## Summary

| Error code | Rows | Builds | Verdict | Code change |
|---|---:|---|---|---|
| `runtime.biometric_unlock_failed` | 8 | 26 | Real handling bug: `LAError.notInteractive` treated as a failure | `ZDRApp.swift` |
| `tool.voice_dictation_error` | 6 | 21, 22, 24, 26 | Expected user-setting / device-locale conditions, not bugs | Telemetry classification only |
| `auth.hosted_agent_unauthorized` | 1 | 26 | Expected signed-out 401 no longer reported as an auth failure | `HostedAgentStore.swift` + coordinator wiring |
| `crash.metrickit_crash` | 1 | 21 | Already fixed in Build 25 (BG refresh actor isolation) | None; document residual |

## 1. `runtime.biometric_unlock_failed` (8 rows)

All eight are Build 26, `context.user_initiated = false`, summary
`User interaction required.` That string is LocalAuthentication's
`LAError.notInteractive` (code -1004), not a user cancellation. The existing
`isUserCancelledBiometricError` filter only covers `userCancel`, `appCancel` and
`systemCancel`.

**Root cause.** `ZDRAppSessionController.performInitialTask(scenePhase:)` calls
`unlockApp(scenePhase:userInitiated:)` even when the root view's `scenePhase` is
not `.active` (cold/background launch, or the app being brought up without
interactive UI). `LocalAuthentication.evaluatePolicy` cannot present a prompt
when the app is not interactive, so it throws `notInteractive`. The catch block
then latched `requiresManualUnlockRetry = true`, showed `User interaction
required.` as the lock error, and recorded `runtime.biometric_unlock_failed`. The
latch also suppressed the next automatic foreground unlock, so the user had to
tap the privacy overlay manually instead of getting the normal Face ID prompt.

**Fix.**
- `unlockApp` only asks `BiometricApprovalGate` while `scenePhase == .active`.
  A non-active call returns without touching the lock, error, retry latch or
  telemetry; the `.active` scene transition performs the prompt.
- `LAError.notInteractive` (wrapped `LAError` or `NSError` in
  `LAError.errorDomain`) is classified as a deferred interaction, not a failure:
  the app stays locked, `requiresManualUnlockRetry` stays false, no error message
  is shown and no failure telemetry is emitted. The next foreground attempt (or
  the overlay tap) retries normally.
- User cancellation and real failures (`biometryLockout`, `passcodeNotSet`,
  failures, etc.) keep their previous latching and telemetry behaviour.

`ZDRAppSessionController.isDeferredBiometricInteractionError(_:)` is the new
pure classifier.

## 2. `tool.voice_dictation_error` (6 rows)

Five rows are Builds 21/22/24/26 with
`Dictation is turned off in Settings. Turn on Enable Dictation under Settings >
General > Keyboard.` and `requires_settings: true`. One row is Build 26 with
`On-device dictation is not available for this language on this device. Audio is
never sent off your device.` and `requires_settings: false`.

Both are expected conditions, not dictation-pipeline bugs:
- the OS-level Dictation setting is off (the app already offers an "Open Keyboard
  Settings" action from Build 23 and never sends audio off-device);
- the device has no on-device recognizer for the chosen language/locale.

**Reporting improvement.** The single `requires_settings` boolean could not tell
triage whether a row was an expected user/device condition or a possible
capture/recognition failure. `tool.voice_dictation_error` now also carries:
- `reason`: one of `system_dictation_disabled`, `speech_permission_denied`,
  `microphone_permission_denied`, `on_device_unavailable`,
  `audio_session_failed`, `recognition_failed`, `cancelled`;
- `expected`: `true` for the user-setting/device-locale conditions above,
  `false` for `audio_session_failed`, generic `recognition_failed` and
  `cancelled`.

`requires_settings` and the user-facing copy are unchanged. The new properties
are `ZDRVoiceDictationError.telemetryReason` and `.isExpectedUserCondition`.

## 3. `auth.hosted_agent_unauthorized` (1 row)

Build 26, `status: 401`, `kind: notSignedIn`, `code: unauthorized`,
`operation: request`.

**Inspection.** The gateway's `POST /api/auth/session` exchange requires an API
key with the explicit `session` scope (`gateway/internal/identity:
SessionExchangeScope = "session"`); ordinary user/manual API keys do not carry
it. `HostedAgentView` refreshes on appearance unconditionally and the transport
is created with `resolvedRedactionAPIKey() ?? ""`, so opening the hosted-agent
surface while signed out (or on a manual key) produces an expected 401
`unauthorized`. The store then reported it as `auth.hosted_agent_unauthorized`.
This is the signed-out state the UI already renders as "Sign in with ZDR.sh";
it is not a backend authentication regression.

**Fix.** `HostedAgentStore` now has `isSignedInWithAccountKey` (default `true`
for existing callers). `HarnessCoordinator.hostedAgentStore()` sets it from
`isCloudSignedIn` on both the cached and newly created stores. A `.notSignedIn`
401 still moves `connection` to `.signedOut` and still drives the sign-in
guidance, but `auth.hosted_agent_unauthorized` is only emitted when the app is
signed in with an account key. A genuine 401 for a signed-in account is still
reported.

## 4. `crash.metrickit_crash` (1 row)

Build 21 (`0.1.0 (21)`): `signal: 5`, `diag_kind: crash`, `exception_type: 6`
(`EXC_BREAKPOINT`), `exception_code: 1` (trace trap). The row has no
`exception_reason` or `crash_stack` because Build 21 predates Build 24's
MetricKit crash-stack capture.

**Crash-log evidence.** App Store Connect `betaFeedbackCrashSubmissions`
instance `AJPwBtomMXfVXWwd96-ZUWw` (Build `0.1.0 (21)`) contains incident
`67695F77-0349-44E4-977C-B84DA89D8386`, `Date/Time: 2026-12-17 12:39:43.9179
+0100`, `EXC_BREAKPOINT (SIGTRAP)`, `Termination Reason: SIGNAL 5 Trace/BPT
trap: 5`, triggered thread 5:

```
_dispatch_assert_queue_fail
dispatch_assert_queue
_swift_task_checkIsolatedSwift
closure #1 in static ZDRAppNotificationDelegate.registerAdminBackgroundRefreshIfNeeded() + 160
thunk for @escaping @callee_guaranteed (@guaranteed BGTask) -> ()
-[BGTaskScheduler _runTask:registration:]_block_invoke_3
```

The Build 23 incident `AD2F91BA-D099-4394-A146-4B3DCFCAD215` has the identical
triggered thread. This is the BGAppRefresh launch-handler actor-isolation trap
root-caused and fixed in Build 25 (`f2bfd1c`): the `BGTaskScheduler` launch
closure is now explicitly `@Sendable` and wraps the non-Sendable `BGTask` in
`nonisolated(unsafe) let bgTask = task`; only the inner `Task` hops to
`@MainActor`. A source regression guard in `UITextComplianceTests` asserts both
tokens. No additional code change was needed for this row.

**Residual.** This telemetry row predates the Build 24 crash-stack capture and
therefore cannot be symbolicated per row. Its `occurred_at` is
`2026-12-17T09:50:53Z`, which is earlier than the build-21 TestFlight crash
record (`11:39:43Z`), so the row cannot be tied to that exact incident with
certainty; it is the same build, signal, exception type and code as the
now-fixed BG refresh trap. Treat it as historical/resolved unless a signal-5
crash recurs on Build 25+ with a `crash_stack` (which would then be symbolicated
against the shipped dSYM).

## Verification

- `ZDRKit-Package` full suite: **420 tests, 417 passed, 0 failed, 3 skipped**
  (includes six new Build 27 tests).
- `ZDRAppTests` full unit suite: **106 tests in 15 suites passed, 0 failed**
  (includes the new `Build27TelemetryAppTests` suite: deferred biometric
  classification, non-active launch deferral, and `notInteractive` quiet retry).
  Existing Build 17/19/20 biometric and telemetry tests still pass.
- New package tests: `Build27VoiceDictationTelemetryTests` and
  `Build27HostedAgentTelemetryTests`.
- Unsigned arm64 Release compile (`xcodebuild ... -configuration Release
  -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO build`):
  **BUILD SUCCEEDED**.
