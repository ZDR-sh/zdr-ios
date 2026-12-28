#!/usr/bin/env bash
# Build the pinned tinyASR static library for iOS and package it as an
# XCFramework consumed by Packages/ZDRKit. tinyASR is GPL-3.0-or-later; see
# TinyASRModels/tinyasr/LICENSE.tinyasr.txt.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
REV="${TINYASR_REV:-39021c5372df3d311c9968583c60331e03ab097b}"
SRC="${TINYASR_SRC:-$ROOT/build/tinyasr-source}"
OUT="${TINYASR_XCFRAMEWORK:-$ROOT/Packages/ZDRKit/Artifacts/TinyASR.xcframework}"

if [[ ! -d "$SRC/src" ]]; then
  mkdir -p "$(dirname "$SRC")"
  git clone --quiet https://github.com/dkaraush/tinyasr.git "$SRC"
fi
git -C "$SRC" fetch --quiet origin "$REV" 2>/dev/null || true
git -C "$SRC" checkout --quiet "$REV"
actual="$(git -C "$SRC" rev-parse HEAD)"
[[ "$actual" == "$REV" ]] || { echo "tinyASR revision mismatch: $actual" >&2; exit 1; }

for target in aarch64-apple-ios aarch64-apple-ios-sim x86_64-apple-ios; do
  rustup target list --installed | grep -qx "$target" || rustup target add "$target"
  (cd "$SRC" && cargo build --release --locked --features c-api --target "$target")
done

STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT
mkdir -p "$STAGE/include"
cp "$SRC/include/tinyasr.h" "$SRC/include/tinylid.h" "$STAGE/include/"
cat > "$STAGE/include/module.modulemap" <<'MM'
module TinyASR {
    header "tinyasr.h"
    header "tinylid.h"
    export *
}
MM
lipo -create \
  "$SRC/target/aarch64-apple-ios-sim/release/libtinyasr.a" \
  "$SRC/target/x86_64-apple-ios/release/libtinyasr.a" \
  -output "$STAGE/libtinyasr-sim.a"
rm -rf "$OUT"
mkdir -p "$(dirname "$OUT")"
xcodebuild -create-xcframework \
  -library "$SRC/target/aarch64-apple-ios/release/libtinyasr.a" -headers "$STAGE/include" \
  -library "$STAGE/libtinyasr-sim.a" -headers "$STAGE/include" \
  -output "$OUT"
echo "Built $OUT from tinyASR $REV"
echo "Update scripts/tinyasr-xcframework.sha256 with:"
OUT_REL="${OUT#"$ROOT"/}"
(cd "$ROOT" && shasum -a 256 "$OUT_REL/ios-arm64/libtinyasr.a" "$OUT_REL/ios-arm64_x86_64-simulator/libtinyasr-sim.a")
