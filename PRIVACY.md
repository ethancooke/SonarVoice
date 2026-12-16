# Privacy

SonarVoice collects **nothing**.

- All audio processing happens locally on your Mac. Audio is never recorded to
  disk, analyzed off-device, or transmitted anywhere.
- There is no telemetry, analytics, crash reporting, account system, or
  network communication of any kind in the app.
- The Microphone permission exists solely so SonarVoice can capture the
  physical input you select; the audio stream lives only in memory for the
  milliseconds it takes to apply Voice FX and EQ and hand it to the
  SonarVoice Mic virtual input.
- The optional **5-second Voice Check** self-preview records strictly into a
  bounded in-memory ring buffer (RAM only) and is never written to disk.
- Your EQ profiles, per-mic bindings, and Voice FX presets are plain JSON files
  stored locally under `~/Library/Application Support/SonarVoice/` and never
  leave your machine unless you export and share them yourself.

If a future version ever adds an update checker, it will be opt-in and
documented here first.
