# Privacy

SonarVoice collects **nothing**.

- All audio processing happens locally on your Mac. Audio is never recorded to
  disk, analyzed off-device, or transmitted anywhere.
- There is no telemetry, analytics, crash reporting, account system, or
  network communication of any kind in the app.
- The Microphone permission exists solely so SonarVoice can capture the
  physical input you select; the audio stream lives only in memory for the
  milliseconds it takes to equalize it and (once the driver lands) hand it
  to the SonarVoice Mic virtual input.
- Your EQ profiles are plain JSON files stored in
  `~/Library/Application Support/SonarVoice/Profiles/` and never leave your
  machine unless you export and share them yourself.

If a future version ever adds an update checker, it will be opt-in and
documented here first.
