#!/usr/bin/env bash
# Stage the complete tinyASR runtime into the single app-owned resource bundle.
# Model files are large and intentionally not committed; this script makes the
# app self-contained/offline. No speech configuration or downloads occur at
# runtime. A minimal English fixture set is also staged for ZDRProtocol tests
# so unit tests never copy all 38 packs.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
REV="39021c5372df3d311c9968583c60331e03ab097b"
DEST="${TINYASR_RESOURCE_DIR:-$ROOT/TinyASRModels/tinyasr}"
TEST_DEST="${TINYASR_TEST_RESOURCE_DIR:-$ROOT/Packages/ZDRKit/Tests/ZDRProtocolTests/Resources/tinyasr}"
SRC="${TINYASR_SRC:-}"
SUMS="$ROOT/scripts/tinyasr-models.sha256"
BASE_URL="https://raw.githubusercontent.com/dkaraush/tinyasr/$REV/models"
mkdir -p "$DEST" "$TEST_DEST"

expected_hash() {
  awk -v file="$1" '$2 == file { print $1; exit }' "$SUMS"
}

fetch_gz() {
  local name="$1" out="$2" file expected
  file="$(basename "$out")"
  expected="$(expected_hash "$file")"
  if [[ -f "$out" && -n "$expected" ]] \
      && [[ "$(shasum -a 256 "$out" | awk '{print $1}')" == "$expected" ]]; then
    return 0
  fi
  if [[ -n "$SRC" && -f "$SRC/models/$name" ]]; then
    gzip -dc "$SRC/models/$name" > "$out"
  else
    local tmp; tmp="$(mktemp)"
    curl -fL --retry 4 --retry-delay 2 --connect-timeout 20 -o "$tmp" "$BASE_URL/$name"
    gzip -dc "$tmp" > "$out"
    rm -f "$tmp"
  fi
}

fetch_gz tinylid.bin.gz "$DEST/tinylid.bin"
fetch_gz silero_vad.onnx.gz "$DEST/silero_vad.onnx"
fetch_gz tinypar.tpar.gz "$DEST/tinypar.tpar"
while IFS= read -r line; do
  file="${line#*  }"
  case "$file" in
    tinylid.bin|silero_vad.onnx|tinypar.tpar) continue ;;
    *.tzf) fetch_gz "$(basename "$file" .tzf).tzf.gz" "$DEST/$file" ;;
  esac
done < "$SUMS"

(cd "$DEST" && shasum -a 256 -c "$SUMS")
for fixture in tinylid.bin silero_vad.onnx tinypar.tpar en-es-it-pt.tzf; do
  cp -f "$DEST/$fixture" "$TEST_DEST/$fixture"
  expected="$(expected_hash "$fixture")"
  actual="$(shasum -a 256 "$TEST_DEST/$fixture" | awk '{print $1}')"
  [[ -n "$expected" && "$actual" == "$expected" ]] || {
    echo "tinyASR unit-test fixture checksum mismatch: $fixture" >&2
    exit 1
  }
done
echo "tinyASR app resources ready in $DEST (38 packs)"
echo "tinyASR unit-test fixture ready in $TEST_DEST (English pack + runtime assets)"
