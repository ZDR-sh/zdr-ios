# zdr-ios

Native SwiftUI iOS 26+ private AI chat, remote harness companion, Cloud Sandboxes client, and operator console for **ZDR.sh**. **Private by default. Local first. Calm by design.**

## Overview

- **Private by default, zero data retention:** Streaming chat against ZDR Cloud (`https://api.zdr.sh`) with fail-closed retention headers, RFC 8628 device login, encrypted on-device history by default, and a one-tap cryptographic burn. RAM-only and 24-hour auto-burn policies are options. Prompts and replies are never retained or used for training.
- **One obvious sign-in:** **Sign in with ZDR.sh** opens the browser device login. Passkey is the first-class option on `zdr.sh`; password, Google and GitHub fallbacks are handled there. The device key stays in this device's Keychain. API keys live behind the explicitly secondary **Advanced: use an API key** path.
- **Secure remote harness control:** Discover and pair `zdr-cli` / `zdr-desktop` computers over Bonjour, LAN/Tailscale WebSocket, or blind relay using the existing `zdr-remote/v1` protocol. Scanning or pasting the signed invitation leads to one clear **Pair <computer name>** confirmation with the verification code visible, then **Paired with <computer name>**. Paired computers can be revoked from Settings.
- **Cloud Sandboxes:** Create and inspect Cloud Sandboxes and active running sessions.
- **Account Hub, Live Activities, Voice & Attachments:** Account usage and balances, Live Activities / Dynamic Island progress for active work, on-device multilingual dictation, markdown/code/diff rendering, generated images, and device actions.
- **Retired hosted Agent surface (Build 28):** the hosted Agent is no longer reachable from any tab, drawer entry, settings row, onboarding option, notification or approval path. The underlying protocol models remain in `ZDRKit` for source compatibility and are not instantiated by the app.
- **Operator console (admin):** Interactive owner/admin sign-in with password, authenticator, recovery code or passkey plus step-up verification; live pulse and rails, provider balances, Monero treasury, recent sales, event feed, customer directory with the full operator lifecycle (limits, entitlements, subscription, close/erase, invitations, create), outbound event-webhook management, and owner-only pricing controls. Real-time WebSocket plus `BGAppRefreshTask` local notifications cover admin events; sale and deposit events (`deposit_detected`, `deposit_credited`, `plan_activated`, `plan_renewed`) are also delivered by APNs as Time Sensitive pushes when the app is suspended or closed. See [`docs/ADMIN-API.md`](docs/ADMIN-API.md).

## Requirements & Xcode Setup

- **Xcode:** 27.2+ (Swift 6.4.2, strict concurrency)
- **Deployment Target:** iOS 26.0+ (verified with iOS 27.2 Simulator and `iphoneos` arm64 Release)
- **App bundle ID:** `sh.zdr.ios`
- **Live Activity extension bundle ID:** `sh.zdr.ios.live-activity`
- **Team:** `NRS42SY5W7`

Debug configurations use automatic signing. **Release configurations use manual
App Store distribution signing** with the per-target profiles `ZDR iOS App Store`
(app) and `ZDR Live Activity App Store` (extension). This distinction matters
when archiving: see [`docs/RELEASE.md`](docs/RELEASE.md). The Release app target
carries `com.apple.developer.usernotifications.time-sensitive` and
`aps-environment=production` (Debug uses the development entitlements file).
The installed App Store profile was regenerated with Time Sensitive and Push
Notifications capabilities for Build 23; the release script fails fast if the
profile or signed entitlements are missing.

Open `ZDRApp.xcodeproj` in Xcode, select the `ZDRApp` scheme and an `iPhone 18 Pro`
simulator or a provisioned iPhone, then Run. For signing, archive, export and
TestFlight from the command line use [`scripts/release.sh`](scripts/release.sh).

## Architecture

```text
zdr-ios/
├── ZDRApp.xcodeproj/                  # Synchronized-folder project + shared ZDRApp scheme
├── ZDRApp/
│   ├── App/                           # ZDRApp lifecycle, RootAgentView, privacy overlay, router
│   │   └── Features/                  # AdminConsoleView, AdminCustomerDetailView, Settings,
│   │                                  # AccountHub, CloudSandboxes, Pairing, Drawer, image lightbox
│   ├── Resources/                     # Info.plist, PrivacyInfo.xcprivacy, Assets.xcassets
│   └── Tests/                         # ZDRAppTests (unit/UI/compliance) + ZDRAppUITests
├── ZDRLiveActivityExtension/          # Live Activity widget extension + its privacy manifest
├── Packages/ZDRKit/                   # Local Swift package
│   └── Sources/
│       ├── ZDRCrypto/                 # XWing, ML-DSA-65, ChaChaPoly framing, pairing, encrypted vault
│       ├── ZDRProtocol/               # Cloud/PQC/loopback transports, coordinator,
│       │                              # AdminModels/Store/Transport, notifications, catalog
│       └── ZDRDesignSystem/           # Tokens, Liquid Glass chrome, markdown, hold-to-confirm, diff well
├── scripts/
│   ├── release.sh                     # Archive, sign, export, validate, upload, publish TestFlight
│   ├── asc.py                         # App Store Connect/TestFlight status, wait, publish helper
│   └── ExportOptions.plist            # Manual signing + both provisioning profile mappings
└── docs/
    ├── RELEASE.md                     # Signing, archive/export/upload, TestFlight runbook
    ├── ADMIN-API.md                   # Backend admin/notification contract + coordination gaps
    ├── AUDIT-2026-12-17.md             # Build 21 audit and release record
    ├── AUDIT-2026-12-17-build22.md     # Build 22 follow-up audit, fixes and verification
    ├── AUDIT-2026-12-17-build23.md     # Build 23 real-time sale/deposit alerts & fixes
    ├── AUDIT-2026-12-17-build24.md     # Build 24 alert permission reconciliation & crash stacks
    ├── AUDIT-2026-12-17-build25.md     # Build 25 BG refresh crash fix & model selection redesign
    ├── AUDIT-2026-12-19-build26.md     # Build 26 hosted zdrAgent integration & E2E verification
    ├── AUDIT-2026-12-23-telemetry-triage.md # Production zdr-ios telemetry triage & fixes
    ├── release-notes/0.1.0-28.md       # Build 28 Harness Refresh notes / TestFlight What to Test
    ├── APP-REVIEW-NOTES.md             # App Review walkthrough, demo access and privacy summary
    ├── DESIGN.md, SECURITY.md, AGENT-API.md, RFC-zdr-remote-v1.md
```

## Pairing with `zdr-cli` / `zdr-desktop`

```sh
# zdr-cli
zdr remote pair --lan
zdr remote serve --bind-lan

# then open the zdr://pair/v1?... link or scan its QR in the app
```

In `zdr-desktop`, open **Settings -> Remote** and choose **Pair a device**. On iOS,
scan the QR or paste the signed link, check that the verification code matches the one on
the computer, tap **Pair <computer name>**, and wait for **Paired with <computer name>**.
On the computer the verified request is approved automatically; no second prompt is required.

## Testing & Verification

Run from the repository root. Set `DEVICE` to a booted simulator UDID or
destination (for example `platform=iOS Simulator,id=<iPhone 18 Pro UDID>`).
The `ZDRApp` scheme has code coverage enabled.

```sh
# 1. Swift package (ZDRCrypto, ZDRProtocol, ZDRDesignSystem and their tests)
cd Packages/ZDRKit
xcodebuild -scheme ZDRKit-Package -destination "$DEVICE" -resultBundlePath /tmp/ZDRKit.xcresult test
cd ../..

# 2. App unit + UI tests
xcodebuild -project ZDRApp.xcodeproj -scheme ZDRApp -destination "$DEVICE" \
  -resultBundlePath /tmp/ZDRApp.xcresult \
  -only-testing:ZDRAppTests -only-testing:ZDRAppUITests test

# 3. Inspect results and coverage
xcrun xcresulttool get test-results summary --path /tmp/ZDRApp.xcresult
xcrun xccov view --report /tmp/ZDRApp.xcresult

# 4. Unsigned arm64 Release compile (signing is covered by docs/RELEASE.md)
xcodebuild -project ZDRApp.xcodeproj -scheme ZDRApp -configuration Release \
  -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO build
```

`LiveRustE2ETests` is environment-gated and `ZDRAppLiveUITests` requires
`ZDR_TEST_API_KEY`; they skip when unconfigured. Default suite counts and
coverage from the last release audit are recorded in
[`docs/AUDIT-2026-12-17.md`](docs/AUDIT-2026-12-17.md).
[`docs/AUDIT-2026-12-17-build22.md`](docs/AUDIT-2026-12-17-build22.md).

## Signing & TestFlight

```sh
# Local signed .xcarchive + .ipa only (runs tests by default; add --skip-tests to skip)
scripts/release.sh

# Full release to TestFlight: archive, export, validate, upload, set What to Test,
# attach external group, submit Beta App Review, and wait for IN_BETA_TESTING
scripts/release.sh --upload --publish --wait

# Verify the public TestFlight join link and whether a build is in the external group
scripts/asc.py public-link --version 28
```

The current external **ZDR Beta** public link is
<https://testflight.apple.com/join/mUumbqft> (publicLinkId `mUumbqft`).

[`docs/RELEASE.md`](docs/RELEASE.md) documents identities, certificates and
profile names, per-target manual signing (do **not** override
`PROVISIONING_PROFILE_SPECIFIER` globally), build-number bumping, exact
archive/export/upload commands, App Store Connect API usage, verification
checks, and recovery. [`.github/workflows` is intentionally absent](docs/RELEASE.md#6-github-and-release-record):
releases are built on the notarized release Mac because the distribution
identity, profiles, and App Store Connect key are local.

## Documentation

- [Signing & TestFlight deployment](docs/RELEASE.md)
- [Admin console, notifications & backend coordination](docs/ADMIN-API.md)
- [Release audit and verification record](docs/AUDIT-2026-12-17.md)
- [Build 22 follow-up audit and verification](docs/AUDIT-2026-12-17-build22.md)
- [Build 23 real-time admin alerts and fixes](docs/AUDIT-2026-12-17-build23.md)
- [Build 24 admin alert permission reconciliation and crash attribution](docs/AUDIT-2026-12-17-build24.md)
- [Build 25 background refresh crash fix, test push and model selection redesign](docs/AUDIT-2026-12-17-build25.md)
- [Build 26 hosted zdrAgent integration, memory scoping and E2E verification](docs/AUDIT-2026-12-19-build26.md)
- [Build 28 release notes: Harness Refresh](docs/release-notes/0.1.0-28.md)
- [Hosted zdrAgent iOS contract (protocol reference; surface retired)](docs/HOSTED-ZDRAGENT-CONTRACT.md)
- [Production telemetry watch and proactive fix loop](docs/MONITORING.md)
- [App Review notes and demo access](docs/APP-REVIEW-NOTES.md)
- [Design specification](docs/DESIGN.md)
- [Security & zero-retention architecture](docs/SECURITY.md)
- [Hosted agent API contract (protocol reference; surface retired)](docs/AGENT-API.md)
- [`zdr-remote/v1` protocol RFC](docs/RFC-zdr-remote-v1.md)
