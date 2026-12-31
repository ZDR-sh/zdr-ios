# zdr-ios

Native SwiftUI iOS 26+ private AI chat, remote harness companion, and Cloud Sandboxes client for **ZDR.sh**. **Private by default. Local first. Calm by design.**

## Overview

- **Private by default, zero data retention:** Streaming chat against ZDR Cloud (`https://api.zdr.sh`) with fail-closed retention headers, RFC 8628 device login, encrypted on-device history by default, and a one-tap cryptographic burn. RAM-only and 24-hour auto-burn policies are options. Prompts and replies are never retained or used for training.
- **One obvious sign-in:** **Sign in with ZDR.sh** opens the browser device login. Passkey is the first-class option on `zdr.sh`; password, Google and GitHub fallbacks are handled there. The device key stays in this device's Keychain. API keys live behind the explicitly secondary **Advanced: use an API key** path.
- **Secure remote harness control:** Discover and pair `zdr-cli` / `zdr-desktop` computers over Bonjour, LAN/Tailscale WebSocket, or blind relay using the existing `zdr-remote/v1` protocol. Scanning or pasting the signed invitation leads to one clear **Pair <computer name>** confirmation with the verification code visible, then **Paired with <computer name>**. Paired computers can be revoked from Settings.
- **Cloud Sandboxes:** Create and inspect Cloud Sandboxes and active running sessions.
- **Account Hub, Live Activities, Voice & Attachments:** Account usage and balances, Live Activities / Dynamic Island progress for active work, markdown/code/diff rendering, generated images, and device actions. Dictation is fully embedded: tinyASR carries all 38 language packs (75 languages/script variants across the packs) and detects the spoken language automatically, uses no Apple Speech Recognition permission, and has no speech options in Settings. The tinyASR engine and model packs are GPL-3.0-or-later; see [`THIRD_PARTY_NOTICES.md`](THIRD_PARTY_NOTICES.md) before any public distribution.
- **Retired surfaces (Builds 28-30):** the hosted Agent surface and the legacy native admin console are gone. Retired hosted Agent views/files were removed in Build 28-29 and the remaining protocol stack (`HostedAgentModels`/`Notifier`/`Store`/`Transport`, approval inbox, QA scene and Live Activity fields) was removed in Build 30. The native `AdminStore`/`AdminTransport`/passkey/MFA console stack was removed in Build 29. Nothing hosted-Agent-related remains in the app or `ZDRKit`.
- **Admin access:** owner/admin accounts open the web admin console at <https://zdr.sh/admin> from **Settings → Open admin console** in SFSafariViewController. Admin sale, deposit and plan alerts register through the signed-in account session (`POST /v1/admin/push/devices`) with account API key Bearer auth, independent of the removed legacy console. Passkey sign-in, normal account auth, notification handling and account-session push registration remain.
- **Optional error reports:** error reporting is off by default and always user-controlled. When enabled in Settings, the app sends error-only OTLP/HTTP JSON logs to `https://otel.zdr.sh/v1/logs` (resource attrs service/os/host/environment, scope `zdr.error-reporting`, severity ERROR, only `error.type` and `error.category`). No prompts, replies, user/device/account IDs, context maps, metrics, crash sentries or MetricKit paths are collected, and beta/account policy can never force it on. See `ZDRErrorReporting.swift`.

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
│   │   └── Features/                  # Settings, AccountHub, CloudSandboxes, Pairing,
│   │                                  # Drawer, ZDRWebAdminView (web console), image lightbox
│   ├── Resources/                     # Info.plist, PrivacyInfo.xcprivacy, Assets.xcassets,
│   │                                  # TinyASRNotice.txt
│   └── Tests/                         # ZDRAppTests (unit/UI/compliance) + ZDRAppUITests
├── ZDRLiveActivityExtension/          # Live Activity widget extension + its privacy manifest
├── TinyASRModels/tinyasr/             # 38 model packs + manifest/licenses, copied once into ZDRApp.app
├── Packages/ZDRKit/                   # Local Swift package
│   ├── Artifacts/TinyASR.xcframework  # GPL-3.0 tinyASR static library, device + simulator
│   └── Sources/
│       ├── ZDRCrypto/                 # XWing, ML-DSA-65, ChaChaPoly framing, pairing, encrypted vault
│       ├── ZDRProtocol/               # Cloud/PQC/loopback transports, coordinator,
│       │                              # notifications, error-only OTLP reporting, catalog,
│       │                              # embedded tinyASR dictation backend and language catalog
│       └── ZDRDesignSystem/           # Tokens, Liquid Glass chrome, markdown, hold-to-confirm, diff well
├── scripts/
│   ├── release.sh                     # Archive, sign, export, validate, upload, publish TestFlight
│   ├── asc.py                         # App Store Connect/TestFlight status, wait, publish helper
│   ├── prepare-tinyasr-resources.sh   # Fetch/verify/stage all embedded model packs
│   ├── build-tinyasr-xcframework.sh   # Rebuild pinned tinyASR for iOS + simulator
│   ├── generate-tinyasr-catalog.py    # Regenerate Swift language/pack catalog from manifest
│   ├── tinyasr-models.sha256          # SHA-256 manifest for all embedded assets
│   ├── tinyasr-xcframework.sha256     # SHA-256 manifest for the built static libraries
│   └── ExportOptions.plist            # Manual signing + both provisioning profile mappings
└── docs/
    ├── RELEASE.md                     # Signing, archive/export/upload, TestFlight runbook
    ├── AUDIT-2026-12-17.md             # Build 21 audit and release record
    ├── AUDIT-2026-12-17-build22.md     # Build 22 follow-up audit, fixes and verification
    ├── AUDIT-2026-12-17-build23.md     # Build 23 real-time sale/deposit alerts & fixes
    ├── AUDIT-2026-12-17-build24.md     # Build 24 alert permission reconciliation & crash stacks
    ├── AUDIT-2026-12-17-build25.md     # Build 25 BG refresh crash fix & model selection redesign
    ├── AUDIT-2026-12-19-build26.md     # Build 26 hosted zdrAgent integration & E2E verification
    ├── release-notes/0.1.0-28.md       # Build 28 Harness Refresh notes
    ├── release-notes/0.1.0-29.md       # Build 29 cleanup, web admin and optional error reports
    ├── release-notes/0.1.0-30.md       # Build 30 final hosted Agent protocol cleanup
    ├── release-notes/0.1.0-32.md       # Build 32: embedded tinyASR dictation, DeepSeek vision and Speech purpose string
    ├── APP-REVIEW-NOTES.md             # App Review walkthrough, demo access and privacy summary
    ├── DESIGN.md, SECURITY.md, RFC-zdr-remote-v1.md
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

From a paired-computer row's **⋯** menu in **Targets**, choose **Run in MicroVM** to
run one command in an existing MicroVM box through that computer. It uses the host's
own account and opt-in remote policy (default off) over the existing end-to-end
encrypted control channel; no host API key is entered on the iPhone. See
[Run in MicroVM via a paired computer](docs/REMOTE-MICROVM.md) for usage, host
opt-in, wire contract, and limitations. The direct Cloud Sandbox console is unchanged.

## Testing & Verification

Run from the repository root. Set `DEVICE` to a booted simulator UDID or
destination (for example `platform=iOS Simulator,id=<iPhone 18 Pro UDID>`).
The `ZDRApp` scheme has code coverage enabled.

The embedded speech runtime is staged before building from a fresh checkout
(all 38 packs, about 1.3 GB compressed / 1.5 GB uncompressed). The model files
are intentionally not committed:

```sh
scripts/prepare-tinyasr-resources.sh
```

`scripts/release.sh` runs this step automatically unless
`TINYASR_SKIP_PREPARE=1` is set. `scripts/build-tinyasr-xcframework.sh`
rebuilds the pinned GPL-3.0 static library into
`Packages/ZDRKit/Artifacts/TinyASR.xcframework` (the built artifact is
committed so local and CI builds do not need a Rust iOS toolchain). The app is
private for now; see [`THIRD_PARTY_NOTICES.md`](THIRD_PARTY_NOTICES.md) for the
GPL obligations that apply before public distribution.

The staging script also copies a minimal English fixture (`en-es-it-pt.tzf`,
`tinylid.bin`, `silero_vad.onnx`, `tinypar.tpar`) to the ZDRProtocol test
target. The app target owns the full 38-pack folder through a folder reference,
so models are embedded once in `ZDRApp.app/tinyasr` and never duplicated into
the Live Activity extension or package framework.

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
scripts/asc.py public-link --version 30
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
- [Release audit and verification record](docs/AUDIT-2026-12-17.md)
- [Build 22 follow-up audit and verification](docs/AUDIT-2026-12-17-build22.md)
- [Build 23 real-time admin alerts and fixes](docs/AUDIT-2026-12-17-build23.md)
- [Build 24 admin alert permission reconciliation and crash attribution](docs/AUDIT-2026-12-17-build24.md)
- [Build 25 background refresh crash fix, test push and model selection redesign](docs/AUDIT-2026-12-17-build25.md)
- [Build 26 hosted zdrAgent integration, memory scoping and E2E verification](docs/AUDIT-2026-12-19-build26.md)
- [Build 28 release notes: Harness Refresh](docs/release-notes/0.1.0-28.md)
- [Build 29 release notes: cleanup, web admin and optional error reports](docs/release-notes/0.1.0-29.md)
- [Build 30 release notes: final hosted Agent protocol cleanup](docs/release-notes/0.1.0-30.md)
- [App Review notes and demo access](docs/APP-REVIEW-NOTES.md)
- [Design specification](docs/DESIGN.md)
- [Security & zero-retention architecture](docs/SECURITY.md)
- [`zdr-remote/v1` protocol RFC](docs/RFC-zdr-remote-v1.md)
