# SonarVoice vX.Y.Z

> One-sentence summary of the release — native macOS mic-side parametric EQ for Apple Silicon.

## Requirements

- macOS 14.2 or later, Apple Silicon (M1 or newer). No Intel support.
- **Microphone** permission (requested on first engine start).
- **SonarVoice Mic** Core Audio HAL driver (installed automatically by `SonarVoice-X.Y.Z.pkg`; if you run `SonarVoice.app` standalone, the app prompts you with a one-click **Install Driver…** button).

## New

-

## Fixed

-

## Known Limitations

- A brief gap is expected while switching physical input devices (the capture path is rebuilt with a fade).
- Only one client can hold the **SonarVoice Mic** writer lease at a time; if another client holds the lease, EQ continues locally and retries automatically.
- Strictly input-to-input: system output processing, speaker self-monitoring, and Audio Unit hosting are out of scope.

## Disclaimer

Provided "AS IS" without warranty (Apache 2.0 §7–8). EQ boosts can push your microphone signal into clipping — use Auto Preamp, leave the safety limiter enabled, and check your levels before joining a call. SonarVoice processes all audio locally and collects no data (see PRIVACY.md).

## Install

1. **All-in-one installer (recommended):** Download and double-click `SonarVoice-X.Y.Z.pkg` (also wrapped inside `SonarVoice-X.Y.Z.dmg`). One step installs both `SonarVoice.app` into `/Applications` and `SonarVoice.driver` into `/Library/Audio/Plug-Ins/HAL/` (and reloads `coreaudiod`).
2. **Open SonarVoice** and grant **Microphone** permission when prompted.
3. Select **SonarVoice Mic** as your microphone input in Zoom, Meet, Discord, OBS, or other apps.
   *(If you use the standalone `.zip`, `SonarVoice.app` embeds the driver installer and shows a one-click **Install Driver…** button if the driver is missing or outdated.)*

## Checksums

- `SonarVoice-X.Y.Z.pkg` — `shasum -a 256`: `…`
- `SonarVoice-X.Y.Z.dmg` — `shasum -a 256`: `…`
- `SonarVoice-X.Y.Z.zip` — `shasum -a 256`: `…`

## Attribution

DSP, realtime engine architecture, and the frequency-response editor are adapted from [SonarForge](https://github.com/ethancooke/SonarForge) (Apache 2.0), flipped from the output path to the microphone input path. Licensed under the Apache License 2.0 (see LICENSE and NOTICE).
