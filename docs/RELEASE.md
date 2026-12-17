# Signing, Archive & TestFlight Deployment

This is the reproducible release runbook for **ZDR.sh iOS** (`sh.zdr.ios`).
Everything below was exercised against App Store Connect on 2026-12-17 for
build `0.1.0 (22)`.

## 1. Signing identity

| Item | Value |
|---|---|
| Development team | `NRS42SY5W7` |
| Distribution identity | `Apple Distribution: Alessandro Viti (NRS42SY5W7)` |
| App bundle ID | `sh.zdr.ios` |
| App App Store profile | `ZDR iOS App Store` |
| App profile resource / UUID | `35M45XH65Q` / `b289ca6d-feec-49a9-8b0d-582936c4fbb5` |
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
security cms -D -i "$HOME/Library/Developer/Xcode/UserData/Provisioning Profiles/b289ca6d-feec-49a9-8b0d-582936c4fbb5.mobileprovision" | plutil -extract Name raw -
security cms -D -i "$HOME/Library/Developer/Xcode/UserData/Provisioning Profiles/0f3e9df7-e53e-4d6a-9fd0-9753db0e1377.mobileprovision" | plutil -extract Name raw -
```

### Time Sensitive Notifications entitlement

The app target's `ZDRApp/Resources/ZDRApp.entitlements` contains
`com.apple.developer.usernotifications.time-sensitive = true`. The App ID
`sh.zdr.ios` (resource ID `4YVLBULLC6`) has the matching
`USERNOTIFICATIONS_TIMESENSITIVE` capability enabled, and the installed
`ZDR iOS App Store` profile was regenerated on 2026-12-17 so its Entitlements
include that key. The extension does not post notifications and remains on its
own profile without the key.

If the App Store profile is ever regenerated, verify the capability stays on the
App ID and install the new `profileContent` into
`~/Library/Developer/Xcode/UserData/Provisioning Profiles/`. The release script
now fails preflight if the installed app profile lacks this entitlement and
also verifies the signed app's entitlements after archive.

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

1. preflight the Xcode toolchain, signing identity and profiles;
2. run `ZDRKit-Package` tests plus `ZDRAppTests` and `ZDRAppUITests` on an
   available `iPhone 18 Pro` simulator (`--skip-tests` bypasses this);
3. archive the Release app (`generic/platform=iOS`, manual signing, **without**
   a global profile override), check Swift diagnostics, verify the archive's
   Info.plist and nested code signature, and confirm both embedded profiles;
4. export the signed `app-store-connect` IPA using
   [`scripts/ExportOptions.plist`](scripts/ExportOptions.plist), which maps both
   bundle IDs to their profiles, strips Swift symbols and uploads symbols;
5. validate the IPA with `xcrun altool --validate-app`;
6. upload with `xcrun altool --upload-app`;
7. wait for `processingState=VALID`;
8. set the en-US TestFlight "What to Test" notes from
   `docs/release-notes/0.1.0-22.md`, attach the external `ZDR Beta` group, and
   submit Beta App Review;
9. wait until `internalBuildState` and `externalBuildState` are both
   `IN_BETA_TESTING`.

Artifacts and logs are written to `build/release/<version>-<build>/` (ignored by
git). Continue or resume without re-uploading using the individual commands
below.

### Manual archive / export / upload (reference)

Archive — note there is deliberately **no** global profile specifier:

```sh
WORK="$PWD/build/release/0.1.0-22"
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

xcrun altool --upload-app --type ios --file "$WORK/export/ZDRApp.ipa" \
  --apiKey 2RZTU626SV --apiIssuer 9ff5e1ba-95c4-4b9b-9efb-96ead98d43b9
```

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
scripts/asc.py status --version 22                 # exits 0 only when VALID + external IN_BETA_TESTING
scripts/asc.py wait --version 22 --mode processing --timeout 900
scripts/asc.py publish --version 22 --whats-new-file docs/release-notes/0.1.0-22.md
scripts/asc.py wait --version 22 --mode testflight --timeout 2400
```

`publish` is idempotent: it PATCHes (or creates) the en-US
`betaBuildLocalizations` record, posts the build into the external `ZDR Beta`
group, checks for an existing `betaAppReviewSubmission`, and submits only if
none exists. The internal `ZDR Internal Beta` group sees valid builds
automatically.

| TestFlight object | ID |
|---|---|
| Internal group `ZDR Internal Beta` | `00c7090b-7784-45cd-a1c2-48817a2f616a` |
| External group `ZDR Beta` | `f1870b49-6fbd-4f00-bd58-488ee6dbe7a6` |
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

Expected for `0.1.0 (22)`:

- app `CFBundleIdentifier=sh.zdr.ios`, `CFBundleShortVersionString=0.1.0`,
  `CFBundleVersion=22`, `ITSAppUsesNonExemptEncryption=false`;
- extension `sh.zdr.ios.live-activity`, same version/build, embedded under
  `PlugIns/ZDRLiveActivityExtension.appex`;
- app profile `ZDR iOS App Store`, extension profile
  `ZDR Live Activity App Store`;
- both app and extension have `PrivacyInfo.xcprivacy` and pass `codesign`
  deep/strict verification;
- `altool --validate-app` prints `VERIFY SUCCEEDED with no errors`.

The app has no APNs entitlement. Notifications are local
(`UNUserNotificationCenter`) from the admin WebSocket/background poll and hosted
agent notifier; the signed app carries
`com.apple.developer.usernotifications.time-sensitive` so urgent local alerts can
break through Focus. App Store `ITSAppUsesNonExemptEncryption` is `false`.

## 6. GitHub and release record

Releases are normal commits on `main` (there are no GitHub Actions workflows and
no self-hosted runners in this repository). After verification:

```sh
git status --short
git add README.md docs scripts ZDRApp Packages/ZDRKit
git commit -m "Build 0.1.0 (22): admin webhooks and customer operations, passkeys, notification reliability and Time Sensitive delivery"
git push origin main
git rev-parse HEAD origin/main
```

Never commit the `.p8` key, distribution certificate `.p12`, or
`.mobileprovision` files. They are git-ignored and live in the login keychain,
Xcode's UserData profiles directory, and `~/.appstoreconnect/private_keys/`.

## 7. Rollback / recovery

- If processing fails, read `asc.py builds --version 22 --json` and upload a new
  build number; never reuse a processed build number.
- If testers need the previous release, Build `0.1.0 (20)` remains available in
  both groups until it expires. New builds do not remove older approved builds.
- If Beta App Review rejects the build, fix the item, bump the build number and
  repeat; TestFlight review rejections are metadata/build-review facts, not App
  Store listing rejections.
- If a run is interrupted after archive or upload, resume with
  `asc.py wait ...` / `asc.py publish ...`; the helper is idempotent. Avoid
  re-uploading the same build number.
