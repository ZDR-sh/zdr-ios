#!/usr/bin/env bash
# Archive, sign, export, upload and publish ZDR.sh iOS to TestFlight.
#
# Defaults to a local archive + signed IPA export (no network upload).
# Use --upload to submit the IPA to App Store Connect, --publish to set the
# TestFlight "What to Test" notes, attach the external group and submit Beta
# App Review, and --wait to block until both internal and external TestFlight
# states report IN_BETA_TESTING.
#
# Usage: scripts/release.sh [--skip-tests] [--no-ui-tests] [--notes-file PATH]
#        scripts/release.sh [--upload | --publish | --wait]
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

TEAM_ID="${TEAM_ID:-NRS42SY5W7}"
SIGNING_IDENTITY="${SIGNING_IDENTITY:-Apple Distribution: Alessandro Viti (NRS42SY5W7)}"
RUN_TESTS=1
RUN_UI_TESTS=1
UPLOAD=0
PUBLISH=0
WAIT_READY=0
NOTES_FILE=""
PROCESSING_TIMEOUT="${PROCESSING_TIMEOUT:-900}"
REVIEW_TIMEOUT="${REVIEW_TIMEOUT:-2400}"
POLL_INTERVAL="${POLL_INTERVAL:-15}"

usage() {
  sed -n '2,11p' "$0" | sed 's/^# \{0,1\}//'
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --upload) UPLOAD=1 ;;
    --publish) PUBLISH=1; UPLOAD=1 ;;
    --wait) WAIT_READY=1; PUBLISH=1; UPLOAD=1 ;;
    --skip-tests) RUN_TESTS=0 ;;
    --no-ui-tests) RUN_UI_TESTS=0 ;;
    --notes-file) NOTES_FILE="${2:?--notes-file requires a path}"; shift ;;
    --help|-h) usage; exit 0 ;;
    *) echo "Unknown argument: $1" >&2; usage >&2; exit 2 ;;
  esac
  shift
done

# tinyASR is GPL-3.0-or-later and is linked in-process on iOS. Uploading a build without
# making the corresponding app source available conveys GPL code without its source, so
# TestFlight upload/publish is hard-gated unless release engineering explicitly performs
# the source release and provides a reachable public source URL for this build.
tinyasr_gpl_release_gate() {
  if [[ "$UPLOAD" != "1" ]]; then
    return 0
  fi
  if [[ "${ZDR_IOS_GPL_RELEASE_ACK:-0}" != "1" ]]; then
    cat >&2 <<'EOF'
error: --upload/--publish is blocked because this app embeds GPL-3.0-or-later tinyASR.
The iOS app as a whole is GPL-derived when distributed. First release the corresponding
source for this exact build under GPL-3.0-compatible terms, then set:
  ZDR_IOS_GPL_RELEASE_ACK=1
  ZDR_IOS_GPL_SOURCE_URL=<public https URL of the corresponding app source>
See THIRD_PARTY_NOTICES.md and docs/RELEASE.md. Local signed archive/IPA builds remain allowed.
EOF
    exit 1
  fi
  if [[ "${ZDR_IOS_GPL_SOURCE_URL:-}" != https://* ]]; then
    echo "error: ZDR_IOS_GPL_SOURCE_URL must be a public https URL for the GPL-corresponding app source" >&2
    exit 1
  fi
  if ! curl -fsSL --max-time 30 "${ZDR_IOS_GPL_SOURCE_URL}" -o /dev/null; then
    echo "error: ZDR_IOS_GPL_SOURCE_URL is not reachable anonymously; refusing TestFlight upload" >&2
    exit 1
  fi
  echo "==> GPL source gate: acknowledged, public source URL is reachable"
}

tinyasr_gpl_release_gate

MARKETING_VERSION="$(xcodebuild -project ZDRApp.xcodeproj -scheme ZDRApp -showBuildSettings -configuration Release 2>/dev/null | awk '/^ +MARKETING_VERSION = / { print $3; exit }')"
BUILD_NUMBER="$(xcodebuild -project ZDRApp.xcodeproj -scheme ZDRApp -showBuildSettings -configuration Release 2>/dev/null | awk '/^ +CURRENT_PROJECT_VERSION = / { print $3; exit }')"
if [[ -z "$MARKETING_VERSION" || -z "$BUILD_NUMBER" ]]; then
  echo "Could not read MARKETING_VERSION / CURRENT_PROJECT_VERSION from ZDRApp.xcodeproj." >&2
  exit 1
fi
NOTES_FILE="${NOTES_FILE:-$ROOT/docs/release-notes/$MARKETING_VERSION-$BUILD_NUMBER.md}"
WORK="${WORK:-$ROOT/build/release/$MARKETING_VERSION-$BUILD_NUMBER}"

echo "==> Release ZDR.sh iOS $MARKETING_VERSION ($BUILD_NUMBER)"
echo "==> Artifacts: $WORK"

stage_tinyasr() {
  echo "==> Preparing embedded tinyASR runtime"
  if [[ "${TINYASR_SKIP_PREPARE:-0}" == "1" ]]; then
    echo "==> TINYASR_SKIP_PREPARE=1; preflight will verify already-staged files."
  else
    "$ROOT/scripts/prepare-tinyasr-resources.sh"
  fi
}

verify_tinyasr_inputs() {
  local xcframework="$ROOT/Packages/ZDRKit/Artifacts/TinyASR.xcframework"
  local resources="$ROOT/TinyASRModels/tinyasr"
  local pack_count
  [[ -d "$xcframework" ]] || {
    echo "Missing $xcframework. Rebuild with scripts/build-tinyasr-xcframework.sh." >&2
    exit 1
  }
  [[ -f "$xcframework/ios-arm64/libtinyasr.a" && -f "$xcframework/ios-arm64_x86_64-simulator/libtinyasr-sim.a" ]] || {
    echo "tinyASR XCFramework lacks its device or simulator slice." >&2
    exit 1
  }
  (cd "$ROOT" && shasum -a 256 -c "$ROOT/scripts/tinyasr-xcframework.sha256" >/dev/null) || {
    echo "tinyASR XCFramework SHA-256 verification failed." >&2
    exit 1
  }
  [[ -f "$ROOT/THIRD_PARTY_NOTICES.md" ]] || {
    echo "Missing THIRD_PARTY_NOTICES.md." >&2
    exit 1
  }
  [[ -f "$ROOT/ZDRApp/Resources/TinyASRNotice.txt" ]] || {
    echo "Missing ZDRApp/Resources/TinyASRNotice.txt." >&2
    exit 1
  }
  for asset in manifest.json LICENSE.tinyasr.txt LICENSE.silero-vad.txt tinylid.bin silero_vad.onnx tinypar.tpar; do
    [[ -f "$resources/$asset" ]] || {
      echo "Missing embedded tinyASR resource $resources/$asset." >&2
      exit 1
    }
  done
  pack_count="$(find "$resources" -maxdepth 1 -name '*.tzf' | wc -l | tr -d ' ')"
  [[ "$pack_count" == "38" ]] || {
    echo "Expected 38 tinyASR language packs, found $pack_count in $resources." >&2
    exit 1
  }
  echo "==> Verifying tinyASR model SHA-256 manifest"
  (cd "$resources" && shasum -a 256 -c "$ROOT/scripts/tinyasr-models.sha256") || {
    echo "tinyASR model checksum verification failed." >&2
    exit 1
  }
}

verify_tinyasr_archive() {
  local model_dir=""
  local candidate
  local match_count
  match_count="$(find "$APP" -type d -name tinyasr 2>/dev/null | wc -l | tr -d ' ')"
  [[ "$match_count" == "1" ]] || {
    echo "Expected exactly one embedded tinyASR resource directory in the archive; found $match_count." >&2
    exit 1
  }
  while IFS= read -r candidate; do
    if [[ -f "$candidate/tinylid.bin" && -f "$candidate/en-es-it-pt.tzf" ]]; then
      model_dir="$candidate"
      break
    fi
  done < <(find "$APP" -type d -name tinyasr 2>/dev/null)
  [[ -n "$model_dir" ]] || {
    echo "Archive is missing the embedded tinyASR resource directory." >&2
    exit 1
  }
  local pack_count
  pack_count="$(find "$model_dir" -maxdepth 1 -name '*.tzf' | wc -l | tr -d ' ')"
  [[ "$pack_count" == "38" ]] || {
    echo "Archive contains $pack_count tinyASR language packs; expected 38." >&2
    exit 1
  }
  for asset in tinylid.bin silero_vad.onnx tinypar.tpar manifest.json LICENSE.tinyasr.txt LICENSE.silero-vad.txt; do
    [[ -f "$model_dir/$asset" ]] || {
      echo "Archive tinyASR bundle is missing $asset." >&2
      exit 1
    }
  done
  (cd "$model_dir" && shasum -a 256 -c "$ROOT/scripts/tinyasr-models.sha256" >/dev/null) || {
    echo "Archive tinyASR model checksums do not match the pinned manifest." >&2
    exit 1
  }
  local notice_count
  notice_count="$(find "$APP" -type f -name TinyASRNotice.txt | wc -l | tr -d ' ')"
  [[ "$notice_count" == "1" ]] || {
    echo "Archive is missing TinyASRNotice.txt." >&2
    exit 1
  }
  if ! /usr/libexec/PlistBuddy -c 'Print :NSSpeechRecognitionUsageDescription' "$APP/Info.plist" >/dev/null 2>&1; then
    echo "Archive is missing NSSpeechRecognitionUsageDescription; App Store processing requires it because the binary references Speech APIs." >&2
    exit 1
  fi
  echo "Embedded tinyASR verified in archive: $model_dir ($pack_count packs)"
}

preflight() {
  echo "==> Preflight"
  xcodebuild -version
  verify_tinyasr_inputs
  security find-identity -v -p codesigning | grep -F "$SIGNING_IDENTITY" >/dev/null || {
    echo "Missing signing identity: $SIGNING_IDENTITY" >&2
    exit 1
  }
  if [[ ! -f "$HOME/.appstoreconnect/private_keys/AuthKey_${ASC_KEY_ID:-2RZTU626SV}.p8" && -z "${ASC_PRIVATE_KEY:-}" ]]; then
    echo "warning: App Store Connect API key not found in default location; upload may require ASC_PRIVATE_KEY." >&2
  fi
  local profiles="${ZDR_PROVISIONING_PROFILES:-$HOME/Library/Developer/Xcode/UserData/Provisioning Profiles}"
  local app_profile=""
  for profile in "ZDR iOS App Store" "ZDR Live Activity App Store"; do
    local found=0
    for file in "$profiles"/*.mobileprovision; do
      if security cms -D -i "$file" 2>/dev/null | plutil -extract Name raw - 2>/dev/null | grep -qxF "$profile"; then
        found=1
        if [[ "$profile" == "ZDR iOS App Store" ]]; then app_profile="$file"; fi
        break
      fi
    done
    if [[ "$found" != "1" ]]; then
      echo "No provisioning profile named '$profile' in $profiles. Install the App Store profile and retry." >&2
      exit 1
    fi
  done
  if ! security cms -D -i "$app_profile" 2>/dev/null \
      | plutil -extract Entitlements json -o - - 2>/dev/null \
      | python3 -c 'import json,sys; d=json.load(sys.stdin); raise SystemExit(0 if d.get("com.apple.developer.usernotifications.time-sensitive") is True and d.get("aps-environment") == "production" else 1)'; then
    echo "The installed 'ZDR iOS App Store' profile lacks the Time Sensitive Notifications or Push Notifications (production) entitlement. Regenerate the profile for App ID sh.zdr.ios with USERNOTIFICATIONS_TIMESENSITIVE and PUSH_NOTIFICATIONS enabled and reinstall it." >&2
    exit 1
  fi
}

run_tests() {
  echo "==> Running pre-release tests (logs in $WORK/tests)"
  mkdir -p "$WORK/tests"
  local sim_id="${ZDR_SIMULATOR_ID:-}"
  if [[ -z "$sim_id" ]]; then
    sim_id="$(xcrun simctl list devices available --json | python3 -c 'import json,sys
d = json.load(sys.stdin)
rows = [(runtime, dev) for runtime, devs in d["devices"].items() if "iOS" in runtime for dev in devs if dev.get("isAvailable") and "iPhone 18 Pro" in dev.get("name", "")]
print(rows[0][1]["udid"] if rows else "")')"
  fi
  if [[ -z "$sim_id" ]]; then
    echo "No available iPhone 18 Pro simulator; set ZDR_SIMULATOR_ID." >&2
    exit 1
  fi
  (cd Packages/ZDRKit && xcodebuild -scheme ZDRKit-Package -destination "platform=iOS Simulator,id=$sim_id" CODE_SIGNING_ALLOWED=NO test) | tee "$WORK/tests/ZDRKit-Package.log"
  local flags=( -project ZDRApp.xcodeproj -scheme ZDRApp -destination "platform=iOS Simulator,id=$sim_id" CODE_SIGNING_ALLOWED=NO )
  if [[ "$RUN_UI_TESTS" == "1" ]]; then
    xcodebuild "${flags[@]}" -parallel-testing-enabled YES -maximum-concurrent-test-simulator-destinations 2 \
      -only-testing:ZDRAppTests -only-testing:ZDRAppUITests test | tee "$WORK/tests/ZDRApp.log"
  else
    xcodebuild "${flags[@]}" -only-testing:ZDRAppTests test | tee "$WORK/tests/ZDRAppTests.log"
  fi
}

stage_tinyasr
preflight
if [[ "$RUN_TESTS" == "1" ]]; then run_tests; fi

rm -rf "$WORK/ZDRApp.xcarchive" "$WORK/export" "$WORK/dd" "$WORK/archive.log" "$WORK/export.log" "$WORK/upload.log" "$WORK/validate.log"
mkdir -p "$WORK"

echo "==> Archiving (Release, generic iOS)"
xcodebuild archive \
  -project ZDRApp.xcodeproj \
  -scheme ZDRApp \
  -configuration Release \
  -destination 'generic/platform=iOS' \
  -archivePath "$WORK/ZDRApp.xcarchive" \
  -derivedDataPath "$WORK/dd" \
  CODE_SIGN_STYLE=Manual \
  DEVELOPMENT_TEAM="$TEAM_ID" \
  CODE_SIGN_IDENTITY="$SIGNING_IDENTITY" \
  VALIDATE_PRODUCT=YES > "$WORK/archive.log" 2>&1

echo "==> Checking archive for Swift warnings"
grep -E '\.swift:[0-9]+:[0-9]+: (warning|error):' "$WORK/archive.log" | sort -u > "$WORK/swift-diagnostics.txt" || true
if [[ -s "$WORK/swift-diagnostics.txt" ]]; then
  echo "warning: Swift diagnostics found; review $WORK/swift-diagnostics.txt" >&2
  cat "$WORK/swift-diagnostics.txt"
else
  echo "No Swift warnings/errors."
fi

APP="$WORK/ZDRApp.xcarchive/Products/Applications/ZDRApp.app"
EXT="$APP/PlugIns/ZDRLiveActivityExtension.appex"
echo "==> Verifying signed archive"
verify_tinyasr_archive
/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' -c 'Print :CFBundleShortVersionString' -c 'Print :CFBundleVersion' -c 'Print :ITSAppUsesNonExemptEncryption' "$APP/Info.plist" | tee "$WORK/info-check.txt"
codesign --verify --deep --strict --verbose=2 "$APP" 2>&1 | tee "$WORK/codesign-verify.log"
test -f "$APP/embedded.mobileprovision"
test -f "$EXT/embedded.mobileprovision"
echo "App profile: $(security cms -D -i "$APP/embedded.mobileprovision" 2>/dev/null | plutil -extract Name raw - 2>/dev/null || true)"
echo "Extension profile: $(security cms -D -i "$EXT/embedded.mobileprovision" 2>/dev/null | plutil -extract Name raw - 2>/dev/null || true)"
codesign -d --entitlements :- "$APP" > "$WORK/entitlements.plist" 2> "$WORK/codesign-entitlements.log"
if [[ "$(/usr/libexec/PlistBuddy -c 'Print :com.apple.developer.usernotifications.time-sensitive' "$WORK/entitlements.plist" 2>/dev/null || true)" != "true" ]]; then
  echo "Signed app is missing com.apple.developer.usernotifications.time-sensitive" >&2
  exit 1
fi
echo "Time Sensitive Notifications entitlement: present"
push_environment="$(/usr/libexec/PlistBuddy -c 'Print :aps-environment' "$WORK/entitlements.plist" 2>/dev/null || true)"
if [[ "$push_environment" != "production" ]]; then
  echo "Signed app has aps-environment='$push_environment' (expected production)" >&2
  exit 1
fi
echo "Push Notifications entitlement: production"

echo "==> Exporting signed IPA"
rm -rf "$WORK/export"
mkdir -p "$WORK/export"
xcodebuild -exportArchive \
  -archivePath "$WORK/ZDRApp.xcarchive" \
  -exportOptionsPlist "$ROOT/scripts/ExportOptions.plist" \
  -exportPath "$WORK/export" > "$WORK/export.log" 2>&1
IPA="$WORK/export/ZDRApp.ipa"
test -s "$IPA"
ls -lh "$IPA"

if [[ "$UPLOAD" != "1" ]]; then
  echo "==> Local release artifacts ready: $WORK"
  echo "==> Re-run with --upload --publish --wait to ship to TestFlight."
  exit 0
fi

export ASC_KEY_ID="${ASC_KEY_ID:-2RZTU626SV}"
export ASC_ISSUER_ID="${ASC_ISSUER_ID:-9ff5e1ba-95c4-4b9b-9efb-96ead98d43b9}"
export ASC_PRIVATE_KEY="${ASC_PRIVATE_KEY:-$HOME/.appstoreconnect/private_keys/AuthKey_${ASC_KEY_ID}.p8}"

echo "==> Validating IPA with App Store Connect"
xcrun altool --validate-app --type ios --file "$IPA" \
  --apiKey "$ASC_KEY_ID" --apiIssuer "$ASC_ISSUER_ID" 2>&1 | tee "$WORK/validate.log"

echo "==> Uploading IPA to App Store Connect"
xcrun altool --upload-app --type ios --file "$IPA" \
  --apiKey "$ASC_KEY_ID" --apiIssuer "$ASC_ISSUER_ID" 2>&1 | tee "$WORK/upload.log"

echo "==> Waiting for App Store Connect processing"
python3 "$ROOT/scripts/asc.py" wait --version "$BUILD_NUMBER" --mode processing --timeout "$PROCESSING_TIMEOUT" --interval "$POLL_INTERVAL" | tee "$WORK/processing.log"

if [[ "$PUBLISH" == "1" ]]; then
  PUBLISH_ARGS=(--version "$BUILD_NUMBER")
  if [[ -f "$NOTES_FILE" ]]; then
    PUBLISH_ARGS+=(--whats-new-file "$NOTES_FILE")
  else
    echo "warning: notes file $NOTES_FILE not found; publishing without What to Test notes." >&2
  fi
  echo "==> Publishing TestFlight metadata, external group and Beta App Review"
  python3 "$ROOT/scripts/asc.py" publish "${PUBLISH_ARGS[@]}" | tee "$WORK/publish.log"
fi

if [[ "$WAIT_READY" == "1" ]]; then
  echo "==> Waiting for TestFlight beta review and external distribution"
  python3 "$ROOT/scripts/asc.py" wait --version "$BUILD_NUMBER" --mode testflight --timeout "$REVIEW_TIMEOUT" --interval "$POLL_INTERVAL" | tee "$WORK/testflight-ready.log"
fi

echo "==> Done. Verify independently with: scripts/asc.py status --version $BUILD_NUMBER"
