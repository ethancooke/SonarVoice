# SonarVoice v0.1.0

> Native macOS mic-side parametric EQ & real-time Voice FX rack for Apple Silicon.

## Highlights

- **Strict input-to-input mic pipeline** — captures your physical microphone with a lock-free Core Audio HAL IOProc (`Physical Mic → Voice FX → Mono Parametric EQ → SonarVoice Mic`) without touching system output or using process taps.
- **Unified Signal Chain Strip** — inspect and control the entire live pipeline from one top bar: toggle Voice FX or Parametric EQ, swap presets/profiles from either workspace, or click `SonarVoice Mic (?)` for app-routing tips.
- **Parametric EQ & live spectrum** — interactive frequency-response curve over live pre/post FFT traces, voice-tailored educational tooltips across Sub through Air, 6 calibrated mic-correction factory presets, A/B compare, Auto Preamp, dual In/Out LED ladder meters (window + menu bar), and a bit-exact-under-ceiling safety limiter.
- **Real-time Voice FX rack** — 10 calibrated character & broadcast presets (*Ancient Dragon*, *Colossal Titan*, *Trailer Baritone*, *Sci-Fi Cyborg*, *Tactical Walkie-Talkie*, *Clean Broadcast*, etc.), 4 macro sliders, collapsible DSP cards (Pitch/Formant/Sub-Octave, Noise Gate/Compressor/Dynamic De-Esser, Overdrive/Vocoder/Ring Mod/Bitcrusher/Chorus, Reverb/Delay), custom preset saving, reset menu, and global hotkeys.
- **Private in-memory Voice Check** — record up to 5 seconds of your processed mic into RAM (never saved to disk) with automatic playback, plus optional headphone live monitoring with a built-in speaker feedback safeguard.
- **Follows the captured mic** — explicit UID selection or System Default tracking with per-mic profile and input-channel bindings (`Channel 1`, `Channel 2`, `L+R Sum`) and switchable virtual mic output (`Stereo (L=R)` or `Mono`).
- **Safe all-in-one installer** — installs both `SonarVoice.app` (`/Applications`) and `SonarVoice.driver` (`/Library/Audio/Plug-Ins/HAL/`) in one step. Future app-only updates skip restarting Core Audio completely when the driver is unchanged; first-time driver setup safely cycles `AirPlayXPCHelper` + `coreaudiod` together.

## Requirements

- macOS 14.2 or later, Apple Silicon (M1 or newer). *Intel Macs are not supported.*
- **Microphone** permission (requested on first engine start).
- **SonarVoice Mic** Core Audio HAL driver (installed automatically by `SonarVoice-0.1.0.pkg`; standalone `.zip` launches also include a one-click in-app **Install Driver…** prompt).

## Install

1. **All-in-one installer (recommended):** Download and double-click **`SonarVoice-0.1.0.pkg`** (also wrapped inside **`SonarVoice-0.1.0.dmg`**). Signed and notarized — no Gatekeeper workaround required.
   *(First-time driver installation briefly resets macOS audio for 1–2 seconds; future app-only updates skip restarting audio completely.)*
2. **Open SonarVoice**, grant **Microphone** permission when prompted, and click **Start**.
3. Select **SonarVoice Mic** as your microphone in Zoom, Meet, Discord, OBS, or other apps. *(For apps that always follow macOS System Default Input, choose **SonarVoice Mic** in System Settings → Sound → Input while keeping your physical mic selected inside SonarVoice.)*

## Known Limitations

- A brief audio fade/gap is expected while switching physical input devices (the capture path is rebuilt cleanly).
- Only one client can hold the **SonarVoice Mic** writer lease at a time; if another client holds the lease, local processing continues and retries automatically.
- Strictly input-to-input: system output processing and Audio Unit hosting are out of scope.

## Disclaimer

Provided "AS IS" without warranty (Apache 2.0 §7–8). EQ boosts and Voice FX can push your microphone signal into clipping — use Auto Preamp, leave the safety limiter enabled, and check your levels before joining a call. SonarVoice processes all audio locally and collects no data (see `PRIVACY.md`).

## Checksums

- `SonarVoice-0.1.0.pkg` — `shasum -a 256`: `…`
- `SonarVoice-0.1.0.dmg` — `shasum -a 256`: `…`
- `SonarVoice-0.1.0.zip` — `shasum -a 256`: `…`

## Attribution

Core EQ DSP, realtime engine architecture, and the frequency-response editor are adapted from [SonarForge](https://github.com/ethancooke/SonarForge) (Apache 2.0), flipped from the output path to the microphone input path. Licensed under the Apache License 2.0 (see `LICENSE` and `NOTICE`).
