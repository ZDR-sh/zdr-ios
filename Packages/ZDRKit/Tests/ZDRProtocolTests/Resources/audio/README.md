# TinyASR test fixture

`en_dictation.f32` is 6.03 seconds of mono float32 16 kHz audio synthesized
locally with macOS `say -v Samantha` on 2026-12-28. It contains no user data.

Spoken text: “Hello, this is a test of the embedded voice dictation system.
Please open the settings and check the build.”

Used only by `TinyASRVoiceDictationTests` to verify the embedded engine, language
detection and streaming decode path without network access or real microphone
audio (tinyASR and its models are GPL-3.0-or-later).
