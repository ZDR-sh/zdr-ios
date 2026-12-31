# Signing, Archive & TestFlight Deployment

This is the reproducible release runbook for **ZDR.sh iOS** (`sh.zdr.ios`).
The flow below was exercised against App Store Connect for builds `0.1.0 (22)`
through `0.1.0 (32)`.

| Build | Date | App Store Connect result | Notes |
|---|---|---|---|
| `0.1.0 (26)` | 2026-12-19 | VALID, Beta Review APPROVED, internal and external IN_BETA_TESTING | Last uploaded build before the Harness Refresh |
| `0.1.0 (27)` | not uploaded | n/a | Version bump only; superseded by 28 |
| `0.1.0 (28)` | 2026-12-28 | VALID, Beta Review APPROVED, internal and external IN_BETA_TESTING | Harness Refresh: emerald brand, retired hosted Agent surface, passkey-first sign-in copy, named pairing confirmation and success, account-session admin alert push |
| `0.1.0 (29)` | 2026-12-28 | VALID, Beta Review APPROVED, internal and external IN_BETA_TESTING | Legacy native admin console and admin transport/store/passkey stack removed (web admin link); hosted Agent app views removed; legacy telemetry/crash/MetricKit removed; optional default-off error-only OTLP reporting |
| `0.1.0 (30)` | 2026-12-28 | VALID, Beta Review APPROVED, internal and external IN_BETA_TESTING | Final hosted Agent cleanup: protocol models, transport, store, notifier, approval inbox and coordinator QA/Live Activity glue removed; Live Activities, pairing and general notifications unchanged |
| `0.1.0 (31)` | 2026-12-31 | FAILED processing — missing `NSSpeechRecognitionUsageDescription` (90683) | First tinyASR + DeepSeek vision upload; source published under the GPL-3.0 tinyASR source offer |
| `0.1.0 (32)` | 2026-12-31 | VALID, Beta Review APPROVED, internal and external IN_BETA_TESTING | Build 31 plus the required Speech purpose string; embedded tinyASR dictation and DeepSeek vision fallback metadata; source at `https://github.com/ZDR-sh/zdr-ios/tree/2bc0039` |

Build 32 adds embedded tinyASR automatic dictation, removes speech configuration
from Settings, fixes DeepSeek vision fallback metadata and declares the Speech
purpose string required by App Store processing. Its notes are in
[`docs/release-notes/0.1.0-32.md`](release-notes/0.1.0-32.md). The iOS app is
currently private; see
[`THIRD_PARTY_NOTICES.md`](../THIRD_PARTY_NOTICES.md) for the GPL-3.0
obligations that apply before public distribution.

## 1. Signing identity

| Item | Value |
|---|---|
| Development team | `NRS42SY5W7` |
| Distribution identity | `Apple Distribution: Alessandro Viti (NRS42SY5W7)` |
| App bundle ID | `sh.zdr.ios` |
| App App Store profile | `ZDR iOS App Store` |
| App profile resource / UUID | `57S23UJUDP` / `e4b9a962-14d0-4c41-8b3a-684906c2c11a` |
| Live Activity extension bundle ID | `sh.zdr.ios.live-activity` |
| Extension App Store profile | `ZDR Live Activity App Store` |
| Extension profile UUID | `0f3e9df7-e53e-4d6a-9fd0-9753db0e1377` |
| App Store Connect app Apple ID | `6843836238` |
| App Store Connect API key ID | `2RZTU626SV` |
| App Store Connect issuer ID | `9ff5e1ba-95c4-4b9b-9efb-96ead98d43b9` |
| API key file (not in git) | `~/.appstoreconnect/private_keys/AuthKey_2RZTU626SV.p8` |

The two bundle IDs are distinct App IDs. Their profiles are **not
interchangeable**. Both are installed under
`~/Library/Developer/Xcode/UserData/Provisioning Profiles/` on the release Mac.

### Manual Release signing vs. automatic Debug signing

- **Debug** configurations use automatic signing.
- **Release** configurations use manual signing with the per-target profile
  above. A global `PROVISIONING_PROFILE_SPECIFIER=...` command-line override
  applies to *every* target and breaks the archive: the app profile has App ID
  `sh.zdr.ios` and does not match the extension's
  `sh.zdr.ios.live-activity`. The release script therefore does **not** pass a
  global profile specifier; it lets each target's own Release setting resolve
  its profile.
- Keep `MARKETING_VERSION` and `CURRENT_PROJECT_VERSION` identical on the app
  and `ZDRLiveActivityExtension` targets. App Store Connect rejects a build
  whose extension version does not match the containing app.

Check what this Mac can sign with:

```sh
security find-identity -v -p codesigning | grep 'Apple Distribution: Alessandro Viti'
security cms -D -i "$HOME/Library/Developer/Xcode/UserData/Provisioning Profiles/e4b9a962-14d0-4c41-8b3a-684906c2c11a.mobileprovision" | plutil -extract Name raw -
security cms -D -i "$HOME/Library/Developer/Xcode/UserData/Provisioning Profiles/0f3e9df7-e53e-4d6a-9fd0-9753db0e1377.mobileprovision" | plutil -extract Name raw -
```

### Notification entitlements (Time Sensitive + Push)

The Release app target's `ZDRApp/Resources/ZDRApp.entitlements` contains
`com.apple.developer.usernotifications.time-sensitive = true` and
`aps-environment = production`. Debug uses
`ZDRApp/Resources/ZDRApp.Debug.entitlements` (same key, `development`).
The App ID `sh.zdr.ios` (resource ID `4YVLBULLC6`) has both
`USERNOTIFICATIONS_TIMESENSITIVE` and `PUSH_NOTIFICATIONS` enabled. The
installed `ZDR iOS App Store` profile (`57S23UJUDP` /
`e4b9a962-14d0-4c41-8b3a-684906c2c11a`) was regenerated on 2026-12-17 and
includes `aps-environment=production` plus the Time Sensitive key. The
extension does not post notifications and remains on its own profile without
the keys.

If the App Store profile is ever regenerated, verify the capability stays on the
App ID and install the new `profileContent` into
`~/Library/Developer/Xcode/UserData/Provisioning Profiles/`. The release script
now fails preflight if the installed app profile lacks either entitlement and
also verifies both the signed app's Time Sensitive key and production
`aps-environment` after archive.

When regenerating the profile, delete the previous invalid `.mobileprovision`
from `~/Library/Developer/Xcode/UserData/Provisioning Profiles/` as well as
from App Store Connect: the preflight resolves profiles by display name and
would otherwise pick a stale same-named file. The previous Build 22 profile is
backed up at `/tmp/zdr-build22-profile.mobileprovision` on the release Mac.

### APNs authentication (admin sale/deposit push)

The APNs token key is a team-scoped Apple Push Notifications key with
Sandbox & Production enabled: key ID `62D2YDP64F`, team `NRS42SY5W7`, topic
`sh.zdr.ios`. The `.p8` is kept outside git at
`~/.config/zdr-ios-signing/apns/AuthKey_62D2YDP64F.p8` (the one-time download is
also in `~/Downloads`). The gateway reads:

```
RACKDUCK_APNS_KEY_ID=62D2YDP64F
RACKDUCK_APNS_TEAM_ID=NRS42SY5W7
RACKDUCK_APNS_TOPIC=sh.zdr.ios
RACKDUCK_APNS_PRIVATE_KEY_BASE64=<base64 of the .p8>
```

These live only in `/etc/rackduck/gateway.env` on production. The gateway
registers no device tokens until the app uploads one through
`POST /api/admin/push/devices`; pushes go to production for TestFlight/App Store
and sandbox for Debug. If the key is rotated, update the env, restart the API
and worker, and reinstall the app only if its token registration fails.

## 2. Bump the build number before every upload

`MARKETING_VERSION` is `0.1.0`; `CURRENT_PROJECT_VERSION` is the TestFlight
build number. A build number can only be uploaded once. Increment it in **all
Release and Debug target settings** for both `ZDRApp` and
`ZDRLiveActivityExtension` in `ZDRApp.xcodeproj/project.pbxproj` (currently four
occurrences: app Debug/Release and extension Debug/Release). Also update any release assertions in
`ZDRAppTests/UITextComplianceTests.swift` and add
`docs/release-notes/<version>-<build>.md`. Confirm with:

```sh
xcodebuild -project ZDRApp.xcodeproj -scheme ZDRApp -showBuildSettings -configuration Release \
  | grep -E ' (MARKETING_VERSION|CURRENT_PROJECT_VERSION|PRODUCT_BUNDLE_IDENTIFIER|PROVISIONING_PROFILE_SPECIFIER) = '
```

## 3. One-command release

```sh
scripts/release.sh --upload --publish --wait
```

With no flags the script only archives, exports and verifies a signed IPA
(no App Store Connect mutation). The flags above:

1. stage and checksum the embedded tinyASR runtime (`scripts/prepare-tinyasr-resources.sh`);
   preflight fails if the XCFramework, all 38 model packs, current SHA-256 manifest,
   GPL license, notices or app resource bundle are missing;
2. preflight the Xcode toolchain, signing identity and profiles;
3. run `ZDRKit-Package` tests plus `ZDRAppTests` and `ZDRAppUITests` on an
   available `iPhone 18 Pro` simulator (`--skip-tests` bypasses this);
4. archive the Release app (`generic/platform=iOS`, manual signing, **without**
   a global profile override), check Swift diagnostics, verify the archive's
   Info.plist and nested code signature, confirm both embedded profiles, and
   verify the tinyASR resource bundle and absence of Speech Recognition permission;
5. export the signed `app-store-connect` IPA using
   [`scripts/ExportOptions.plist`](scripts/ExportOptions.plist), which maps both
   bundle IDs to their profiles, strips Swift symbols and uploads symbols;
6. validate the IPA with `xcrun altool --validate-app`;
7. upload with `xcrun altool --upload-app`;
8. wait for `processingState=VALID`;
9. set the en-US TestFlight "What to Test" notes from
   `docs/release-notes/<version>-<build>.md`, attach the external `ZDR Beta` group, and
   submit Beta App Review;
10. wait until `internalBuildState` and `externalBuildState` are both
   `IN_BETA_TESTING`.

### Embedded tinyASR release gate

The 38 uncompressed model packs are about 1.5 GiB and are not committed.
`scripts/release.sh` stages and SHA-256-verifies them before running tests or
archiving. It refuses to continue when:

- `Packages/ZDRKit/Artifacts/TinyASR.xcframework` is absent or lacks its
  device/simulator slices, or its library checksums do not match
  `scripts/tinyasr-xcframework.sha256`;
- any entry in `scripts/tinyasr-models.sha256` is missing or mismatched;
- the GPL tinyASR license, Silero VAD MIT license, repository
  `THIRD_PARTY_NOTICES.md`, or app `TinyASRNotice.txt` is missing;
- the signed archive's app bundle does not contain all 38 `.tzf` packs,
  `tinylid.bin`, `silero_vad.onnx`, `tinypar.tpar`, and the license texts;
- `NSSpeechRecognitionUsageDescription` is declared.

Set `TINYASR_SKIP_PREPARE=1` only when the runtime is already staged and the
checksum gate has been run separately. Rebuild the pinned C library with
`scripts/build-tinyasr-xcframework.sh` when upgrading tinyASR, then update
`scripts/tinyasr-xcframework.sha256` from the rebuilt device and simulator
libraries and re-run the tests.

#### GPL-3.0 upload gate (mandatory before TestFlight)

`--upload`, `--publish` and `--wait` are hard-blocked by `scripts/release.sh`
while the app embeds GPL-3.0-or-later tinyASR, unless release engineering first
releases the corresponding iOS app source for that build under
GPL-3.0-compatible terms and sets both:

```sh
export ZDR_IOS_GPL_RELEASE_ACK=1
export ZDR_IOS_GPL_SOURCE_URL="https://<public-source-location-for-this-build>"
```

The script also verifies that the source URL is reachable anonymously. The
acknowledgement does not itself satisfy GPL-3.0; it is an explicit human gate
so a private-sounding build cannot be uploaded accidentally. Local signed
archive/IPA builds without upload remain allowed for validation. See
[`THIRD_PARTY_NOTICES.md`](../THIRD_PARTY_NOTICES.md) for the legal notice and
the source-offer text embedded in the app.

Artifacts and logs are written to `build/release/<version>-<build>/` (ignored by
git). Continue or resume without re-uploading using the individual commands
below.

### Manual archive / export / upload (reference)

Archive — note there is deliberately **no** global profile specifier:

```sh
WORK="$PWD/build/release/0.1.0-30"
mkdir -p "$WORK/export"
xcodebuild archive \
  -project ZDRApp.xcodeproj -scheme ZDRApp -configuration Release \
  -destination 'generic/platform=iOS' \
  -archivePath "$WORK/ZDRApp.xcarchive" -derivedDataPath "$WORK/dd" \
  CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM=NRS42SY5W7 \
  CODE_SIGN_IDENTITY='Apple Distribution: Alessandro Viti (NRS42SY5W7)' \
  VALIDATE_PRODUCT=YES

xcodebuild -exportArchive \
  -archivePath "$WORK/ZDRApp.xcarchive" \
  -exportOptionsPlist scripts/ExportOptions.plist \
  -exportPath "$WORK/export"

xcrun altool --validate-app --type ios --file "$WORK/export/ZDRApp.ipa" \
  --apiKey 2RZTU626SV --apiIssuer 9ff5e1ba-95c4-4b9b-9efb-96ead98d43b9
```

> **Do not upload this IPA with a manual `altool --upload-app` command.** Because
> tinyASR is GPL-3.0-or-later and linked in-process, an upload is only allowed
> after the GPL upload gate above has been satisfied (source released for this
> build under GPL-3.0-compatible terms, `ZDR_IOS_GPL_RELEASE_ACK=1`, and a
> reachable public `ZDR_IOS_GPL_SOURCE_URL`). Use `scripts/release.sh --upload`
> so the gate runs; the manual section is for archive/export validation only.

> Do not pass `PROVISIONING_PROFILE_SPECIFIER='ZDR iOS App Store'` on the
> `xcodebuild archive` command line. Xcode applies it to the embedded extension
> as well and fails with "profile has app ID sh.zdr.ios, which does not match
> bundle ID sh.zdr.ios.live-activity".

## 4. App Store Connect / TestFlight management

[`scripts/asc.py`](scripts/asc.py) is a dependency-free (standard library +
`openssl`) App Store Connect API client. It reads the `.p8` key from
`~/.appstoreconnect/private_keys/` by default; override with `ASC_KEY_ID`,
`ASC_ISSUER_ID`, `ASC_PRIVATE_KEY`, `ZDR_APP_APP_ID`,
`ZDR_INTERNAL_GROUP_ID` or `ZDR_EXTERNAL_GROUP_ID`.

```sh
scripts/asc.py builds --limit 10
scripts/asc.py status --version 30                 # exits 0 only when VALID + external IN_BETA_TESTING
scripts/asc.py wait --version 30 --mode processing --timeout 900
scripts/asc.py publish --version 30 --whats-new-file docs/release-notes/0.1.0-30.md
scripts/asc.py wait --version 30 --mode testflight --timeout 2400
scripts/asc.py public-link --version 30            # print + verify the external group's public join link
```

`publish` is idempotent: it PATCHes (or creates) the en-US
`betaBuildLocalizations` record, posts the build into the external `ZDR Beta`
group, checks for an existing `betaAppReviewSubmission`, and submits only if
none exists. The internal `ZDR Internal Beta` group sees valid builds
automatically.

`public-link` reads the external `ZDR Beta` beta group and prints its
`publicLink`, `publicLinkId`, and whether the link is enabled. With `--version
<build>` it also checks whether that build is attached to the group (and thus
available through the public link). It exits non-zero if the external link is
disabled, missing, or does not include the requested build.

| TestFlight object | ID |
|---|---|
| Internal group `ZDR Internal Beta` | `00c7090b-7784-45cd-a1c2-48817a2f616a` |
| External group `ZDR Beta` | `f1870b49-6fbd-4f00-bd58-488ee6dbe7a6` |
| External public join link | <https://testflight.apple.com/join/mUumbqft> (publicLinkId `mUumbqft`) |
| App Store Connect URL | <https://appstoreconnect.apple.com/app/6843836238/testflight> |

Expected terminal state for a released build:

```
processingState: VALID
betaReviewState: APPROVED
internalBuildState: IN_BETA_TESTING
externalBuildState: IN_BETA_TESTING
```

Beta App Review is separate from App Store version review. An external build
cannot be `IN_BETA_TESTING` until review approves it and the group assignment
and `What to Test` text are present.

## 5. Post-archive verification checklist

```sh
APP="$WORK/ZDRApp.xcarchive/Products/Applications/ZDRApp.app"
EXT="$APP/PlugIns/ZDRLiveActivityExtension.appex"
/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' -c 'Print :CFBundleShortVersionString' \
  -c 'Print :CFBundleVersion' -c 'Print :ITSAppUsesNonExemptEncryption' "$APP/Info.plist"
/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' -c 'Print :CFBundleShortVersionString' \
  -c 'Print :CFBundleVersion' "$EXT/Info.plist"
codesign --verify --deep --strict --verbose=2 "$APP"
codesign -d --entitlements :- "$APP"
security cms -D -i "$APP/embedded.mobileprovision" | plutil -extract Name raw -
security cms -D -i "$EXT/embedded.mobileprovision" | plutil -extract Name raw -
unzip -l "$WORK/export/ZDRApp.ipa" | grep -E 'PrivacyInfo.xcprivacy|embedded.mobileprovision|ZDRLiveActivityExtension.appex'
```

Expected for `0.1.0 (30)`:

- app `CFBundleIdentifier=sh.zdr.ios`, `CFBundleShortVersionString=0.1.0`,
  `CFBundleVersion=30`, `ITSAppUsesNonExemptEncryption=false`;
- extension `sh.zdr.ios.live-activity`, same version/build, embedded under
  `PlugIns/ZDRLiveActivityExtension.appex`;
- app profile `ZDR iOS App Store`, extension profile
  `ZDR Live Activity App Store`;
- both app and extension have `PrivacyInfo.xcprivacy` and pass `codesign`
  deep/strict verification;
- `altool --validate-app` prints `VERIFY SUCCEEDED with no errors`.

The app carries the Push Notifications entitlement in both configurations.
Admin sale/deposit/plan alerts for signed-in owner/admin accounts are delivered
over APNs with sound and Time Sensitive interruption, so they arrive when the
app is suspended or closed. They register through the account-session endpoint
`POST /v1/admin/push/devices` using the account API key, independent of the
legacy native admin console (removed in Build 29). The hosted Agent approval
and run notification categories and the rest of the hosted Agent stack were
removed (Builds 28-30). App Store
`ITSAppUsesNonExemptEncryption` is `false`.

## 6. GitHub and release record

Releases are normal commits on `main` (there are no GitHub Actions workflows and
no self-hosted runners in this repository). After verification:

```sh
git status --short
git add README.md docs scripts ZDRApp Packages/ZDRKit
git commit -m "Build 0.1.0 (30): remove the residual hosted Agent protocol stack and coordinator glue"
git push origin main
git rev-parse HEAD origin/main
```

Never commit the `.p8` keys (App Store Connect or APNs), distribution certificate `.p12`, or
`.mobileprovision` files. They are git-ignored and live in the login keychain,
Xcode's UserData profiles directory, `~/.appstoreconnect/private_keys/`, and
`~/.config/zdr-ios-signing/apns/`.

## 7. Rollback / recovery

- If processing fails, read `asc.py builds --version 30 --json` and upload a new
  build number; never reuse a processed build number.
- If testers need the previous release, Build `0.1.0 (29)` remains available in
  both groups until it expires. New builds do not remove older approved builds.
- If Beta App Review rejects the build, fix the item, bump the build number and
  repeat; TestFlight review rejections are metadata/build-review facts, not App
  Store listing rejections.
- If a run is interrupted after archive or upload, resume with
  `asc.py wait ...` / `asc.py publish ...`; the helper is idempotent. Avoid
  re-uploading the same build number.

## 8. Release record: Build 28 Harness Refresh

- Version: `0.1.0 (28)`, bundle IDs `sh.zdr.ios` and `sh.zdr.ios.live-activity`.
- Source: `8bf56de7f63ef7b5a57a1a6b4681eb6b3074c508` on `main` (emerald brand,
  retired hosted Agent surface, passkey-first sign-in copy, named pairing
  confirmation and success states, account-session admin alert push, focused
  Build 28 tests).
- App Store Connect build ID: `ebd8537d-b521-463f-b9bb-603176b24c6f`.
  Uploaded 2026-12-27 18:26:38 -08:00; `usesNonExemptEncryption=false`.
- Verified 2026-12-28 with `scripts/asc.py status --version 28`: `VALID`,
  Beta App Review `APPROVED`, `internalBuildState=IN_BETA_TESTING`,
  `externalBuildState=IN_BETA_TESTING`.
- Build path executed: `scripts/release.sh --upload --publish --wait --skip-tests`
  (`EXIT=0`). Before upload, tests were run separately: `ZDRKit-Package`
  (423 tests: 292 protocol, 83 design-system, 48 crypto), `ZDRAppTests`
  (115 tests in 16 suites), and `ZDRAppUITests` (26 tests), all passed.
  `altool` printed `VERIFY SUCCEEDED with no errors`; the en-US What to Test
  text is set from `docs/release-notes/0.1.0-28.md`.
- TestFlight external join link: <https://testflight.apple.com/join/mUumbqft>
  (group `ZDR Beta`, publicLinkId `mUumbqft`), re-verified enabled with Build 28
  present in both `ZDR Beta` and `ZDR Internal Beta` via
  `scripts/asc.py public-link --version 28`.

## 9. Release record: Build 29 admin/telemetry cleanup

- Version: `0.1.0 (29)`, bundle IDs `sh.zdr.ios` and `sh.zdr.ios.live-activity`.
- Source: `c64e181c23945febe6ac9fd76ee49f553d13ebb2` on `main` (legacy native
  admin console and admin transport/store/passkey stack removed; hosted Agent
  app views removed; legacy telemetry, crash sentinel and MetricKit bridge
  replaced by an optional, default-off, error-only OTLP/HTTP JSON reporter).
- App Store Connect build ID: `bf06d8b5-2911-4fbb-8c57-706ea77f5c05`.
  Uploaded 2026-12-27 20:17:19 -08:00; `usesNonExemptEncryption=false`.
- Verified 2026-12-28 with `scripts/asc.py status --version 29`: `VALID`,
  Beta App Review `APPROVED`, `internalBuildState=IN_BETA_TESTING`,
  `externalBuildState=IN_BETA_TESTING`; en-US What to Test set from
  `docs/release-notes/0.1.0-29.md` (980 bytes, verified via API).
- Build path executed: `scripts/release.sh --upload --publish --wait --skip-tests`
  (`EXIT=0`). Before upload, tests were run separately: `ZDRKit-Package`
  (392 tests: 261 protocol including 6 new OTLP tests, 83 design-system,
  48 crypto), `ZDRAppTests` (96 tests in 12 suites), and `ZDRAppUITests`
  (25/26 in the full run; the single onboarding timing failure passed on an
  immediate isolated rerun). `altool` printed `VERIFY SUCCEEDED with no errors`
  and `UPLOAD SUCCEEDED with no errors`; the archive reported no Swift
  warnings or errors. Live endpoint probe: `POST https://otel.zdr.sh/v1/logs`
  with an empty resourceLogs payload returned HTTP 200.
- TestFlight external join link: <https://testflight.apple.com/join/mUumbqft>
  (group `ZDR Beta`, publicLinkId `mUumbqft`), re-verified enabled with Build 29
  present in both `ZDR Beta` and `ZDR Internal Beta` via
  `scripts/asc.py public-link --version 29`.

## 10. Release record: Build 30 final hosted Agent cleanup

- Version: `0.1.0 (30)`, bundle IDs `sh.zdr.ios` and `sh.zdr.ios.live-activity`.
- Source: `9b163ba8d27f178e48f63f21c7c7f3c7c1812efd` on `main` (residual hosted
  Agent protocol stack removed: `HostedAgentModels`, `Notifier`, `Store`,
  `Transport`, approval-decision inbox, hosted notification actions/routes,
  hosted Live Activity fields and route, `ActiveCoordinatorSheet.hostedAgent`,
  the `hosted-agent` QA scene and its preview transport, plus all hosted
  protocol and app tests. General Live Activities, pairing, approvals, account
  and admin notification handling are unchanged).
- App Store Connect build ID: `040052ea-afd4-495c-9bbf-2a5fb0928ca7`.
  Uploaded 2026-12-27 21:05:30 -08:00; `usesNonExemptEncryption=false`.
- Verified 2026-12-28 with `scripts/asc.py status --version 30`: `VALID`,
  Beta App Review `APPROVED`, `internalBuildState=IN_BETA_TESTING`,
  `externalBuildState=IN_BETA_TESTING`; en-US What to Test set from
  `docs/release-notes/0.1.0-30.md` (615 bytes, verified via API).
- Build path executed: `scripts/release.sh --upload --publish --wait --skip-tests`
  (`EXIT=0`). Before upload, tests were run separately: `ZDRKit-Package`
  (347 tests: 216 protocol, 83 design-system, 48 crypto), `ZDRAppTests`
  (95 tests in 12 suites), and `ZDRAppUITests` (26 tests), all passed.
  `altool` printed `VERIFY SUCCEEDED with no errors` and `UPLOAD SUCCEEDED with
  no errors`; the archive reported no Swift warnings or errors.
- TestFlight external join link: <https://testflight.apple.com/join/mUumbqft>
  (group `ZDR Beta`, publicLinkId `mUumbqft`), re-verified enabled with Build 30
  present in both `ZDR Beta` and `ZDR Internal Beta` via
  `scripts/asc.py public-link --version 30`.
