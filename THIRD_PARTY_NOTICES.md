# Third-party notices

ZDR.sh iOS is **private for now** and is intended to be open-sourced in the
future. The following third-party component is embedded in the application and
therefore carries its own license obligations.

## tinyASR and language models

- **Upstream:** <https://github.com/dkaraush/tinyasr>
- **Pinned revision:** `39021c5372df3d311c9968583c60331e03ab097b`
- **License:** GNU General Public License, version 3 or later
  (`GPL-3.0-or-later`). The license covers the Rust/C engine **and every model
  file** in `models/`.
- **Bundled files:**
  - `Packages/ZDRKit/Artifacts/TinyASR.xcframework` — compiled static library
    for iOS device and simulator, built from the pinned upstream revision with
    `--features c-api`.
  - `TinyASRModels/tinyasr/*.tzf` — 38 uncompressed language packs (copied
    once into `ZDRApp.app/tinyasr`; not into the framework or extension).
  - `tinylid.bin`, `silero_vad.onnx`, `tinypar.tpar` in the same directory.
  - The full license text is at
    `TinyASRModels/tinyasr/LICENSE.tinyasr.txt`
    and is copied into the app's resource bundle.
- **Source offer:** the corresponding source is the upstream repository at the
  pinned revision above, together with the integration code in this repository
  (`Packages/ZDRKit/Sources/ZDRProtocol/TinyASRVoiceDictation.swift`, the
  model catalog, build scripts and Xcode project changes). Recipients of a
  distributed binary must be able to obtain that source under GPL-3.0-or-later.
- **Current distribution constraint:** the iOS app is being kept private for
  now at the owner's direction. **Do not submit or distribute it publicly until
  the app's source is released under GPL-3.0-compatible terms or the tinyASR
  author grants a compatible alternative license.** The bundled model files are
  also GPL-licensed; they are not relicensed by their inclusion here.
- **Training-data attribution:** upstream tinyASR attributes its models
  primarily to YODAS v3 (ESPnet, CC BY 3.0); see the upstream README and the
  YODAS dataset card for per-source attribution.

The integration deliberately loads tinyASR in-process on iOS, so the app as a
whole is subject to GPL-3.0 when distributed. `THIRD_PARTY_NOTICES.md` and the
in-app notice (`ZDRApp/Resources/TinyASRNotice.txt`) make that status visible;
they are not a substitute for the license text or source distribution.

### Silero VAD model

- **Upstream:** <https://github.com/snakers4/silero-vad>
- **File:** `TinyASRModels/tinyasr/silero_vad.onnx`
- **License:** MIT (Copyright (c) 2020-present Silero Team). The full text is at
  `TinyASRModels/tinyasr/LICENSE.silero-vad.txt`
  and is copied into the app's resource bundle.

## Apple frameworks

AVFoundation, Foundation, SwiftUI, and other Apple SDK frameworks are provided
by Apple under the Xcode/iOS SDK terms. Legacy Apple Speech backend code remains
available to regression tests and explicit dependency injection, but the
production `OnDeviceVoiceDictationEngine` never selects it and the app declares
no Speech Recognition usage description or permission request.
