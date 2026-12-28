# TinyASR unit-test fixture

The ZDRProtocol test bundle includes only the minimum tinyASR assets needed for
offline transcription tests:

- `en-es-it-pt.tzf`
- `tinylid.bin`
- `silero_vad.onnx`
- `tinypar.tpar`

`scripts/prepare-tinyasr-resources.sh` stages these from the app's complete
38-pack resource set. They are GPL-3.0-or-later (tinyASR/models) and MIT
(Silero VAD); see the repository `THIRD_PARTY_NOTICES.md`. The full app bundle
is verified separately and must contain all 38 packs.
