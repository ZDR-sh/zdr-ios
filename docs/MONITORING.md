# Production telemetry watch & proactive fixes

The operator asked for continuous telemetry monitoring and real-time sale/deposit
alerts on the admin iPhone. This is the repeatable monitoring loop; the alert
implementation is documented in [AUDIT-2026-12-17-build23.md](AUDIT-2026-12-17-build23.md).

## Scheduled watcher

A durable recurring task `Monitor ZDR production telemetry and ship verified fixes`
runs every 15 minutes in its own new-once session. It starts at 15:15 Europe/Rome
on 2026-12-17. Task id: `schedule-945b0250-5246-4ae5-a0bc-cd5584f59a1f`.

Each run:

1. Lists new client telemetry with
   `cd ../rackduckai && bash deploy/scripts/telemetry-triage.sh list --since 30m --limit 100 --json`
   and compares it with `../audit/zdr-telemetry-watch-state.json`.
2. Checks `https://zdr.sh/healthz`, `https://zdr.sh/api/public/status`, the
   deployed `.release-version` on `rackduck-prod`, and whether a release is in
   progress.
3. For a new concrete bug, fixes it in the owning repo with a regression test,
   commits/pushes only its own files, and (for a verified backend fix) deploys
   the next version through `deploy/scripts/local-release.sh deploy <version>`
   or the documented server-release stage/release path. It never starts a
   second release and never commits APNs/App Store Connect secrets.
4. Updates the watermark file and reports only new facts.

The baseline when the loop was created: backend `v7.123.2` (later `v7.123.3`
deployed by the parallel release), iOS `0.1.0 (26)`.
The watcher is an agent loop, not a daemon: it runs while this harness/session
schedule is alive. The production health checks and telemetry tables themselves
are always live.

## Manual check (same steps)

```sh
# new client errors/crashes (7-day retention; processed rows may be purged)
cd /Users/alessandroviti/Downloads/zdrworks/rackduckai
bash deploy/scripts/telemetry-triage.sh list --since 24h --app zdr-ios --limit 100 --json

# service health and version
curl -fsS https://zdr.sh/healthz
curl -fsS https://zdr.sh/api/public/status
ssh rackduck-prod 'cat /opt/rackduck/.release-version'

# admin pulse/events need an interactive admin session; the iPhone admin
# console uses the same endpoints over its dedicated cookie session.
```

## Alert path

- Backend `v7.123.2` sends APNs alerts for `deposit_detected`,
  `deposit_credited`, `plan_activated`, `plan_renewed` to every registered admin
  iPhone. The key is `62D2YDP64F`, team `NRS42SY5W7`, topic `sh.zdr.ios`; its
  `.p8` is outside git.
- iOS Build 23+ registers the APNs token after admin sign-in and notification
  permission, opens the operator console on tap, and classifies the alerts as
  Time Sensitive.
- Non-money admin alerts and hosted-agent notifications remain local WS/BG
  refresh notifications.

## Triage classification (2026-12-23)

- `tool.voice_dictation_error` context now carries `reason` and `expected` in
  addition to `requires_settings`. `expected: true` covers the user-setting /
  device-locale conditions (system dictation off, speech/microphone permission
  denied, on-device locale unavailable); `expected: false` stays actionable.
- `runtime.biometric_unlock_failed` with summary `User interaction required.`
  is `LAError.notInteractive` (the prompt could not be presented), not a user
  cancel. It is deferred and retried on the next active scene instead of being
  reported as a failure.
- `auth.hosted_agent_unauthorized` is only reported for a signed-in account
  key; a signed-out 401 still renders the sign-in state but is not an error.
- `crash.metrickit_crash` rows from Build 21 predate the Build 24 crash-stack
  capture; the Build 25 BG refresh actor-isolation fix is the attribution. See
  [AUDIT-2026-12-23-telemetry-triage.md](AUDIT-2026-12-23-telemetry-triage.md).
