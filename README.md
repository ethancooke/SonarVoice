<h1 align="center">SonarVoice</h1>

<p align="center">
  <strong>A free, open-source, native macOS mic-side parametric equalizer.</strong><br>
  Capture a physical microphone · mono EQ · deliver to SonarVoice Mic.
</p>

<p align="center">
  <img src="https://img.shields.io/badge/license-Apache%202.0-blue" alt="License: Apache 2.0">
  <img src="https://img.shields.io/badge/macOS-14.2%2B-black?logo=apple" alt="macOS 14.2+">
  <img src="https://img.shields.io/badge/Apple%20Silicon-arm64-orange" alt="Apple Silicon">
  <img src="https://img.shields.io/badge/price-%240-brightgreen" alt="Free">
</p>

<p align="center">
  <img src="Assets/sonarvoice-hero.png" alt="SonarVoice showing the Dynamic/Broadcast Mic preset — 4 mic-correction EQ bands over live pre/post spectrum traces, dual In/Out LED ladder meters, and safety limiter" width="820">
</p>

SonarVoice is strictly **input to input**. It captures your physical microphone with a Core Audio HAL IOProc, runs a lock-free mono parametric EQ, and delivers the processed signal to **SonarVoice Mic** — a virtual input that Zoom, Meet, Discord, OBS, and other apps can select. It never touches system output and does not use process taps.

> *Pictured: the built-in **Dynamic/Broadcast Mic** preset — 80 Hz rumble high-pass, 250 Hz mud cut, 3.5 kHz vocal presence lift, and 7.5 kHz mild de-ess, with live pre/post FFT traces, Auto Preamp, dual In/Out LED ladder meters, and the safety limiter.*

The DSP, realtime engine, profile library, and frequency-response editor are adapted from [SonarForge](https://github.com/ethancooke/SonarForge) (Apache 2.0), flipped from the output path to the microphone path.

**Requirements:** macOS 14.2+ on Apple Silicon (M1 or newer). *Intel Macs are not supported.*

## Highlights

- **All-in-one install** — one installer (`SonarVoice-<version>.pkg`) sets up both `SonarVoice.app` and the `SonarVoice Mic` Core Audio HAL driver together; the app also embeds the driver installer for one-click repair or updates.
- **Follows the captured mic** — capture by explicit device UID or follow System Default, with per-mic profile and input-channel bindings that auto-recall on default-input changes, unplug, and replug.
- **Multi-channel interface friendly** — pick **Channel 1**, **Channel 2**, or **L+R Sum** so 2-channel USB interfaces (e.g., Scarlett 2i2) feed only the mic input into the mono EQ.
- **Stereo (L=R) or Mono virtual mic output** — switch `SonarVoice Mic` between stereo-duplicated (default, compatible with every conferencing app) and 1-channel mono right from the toolbar or menu bar.
- **Mic-correction factory presets** — Flat, Dynamic/Broadcast Mic, Condenser De-Harsh, Built-in Laptop Mic Cleanup, Headset/Bluetooth Clarity, and Rumble & Plosive Cut (not voice effects).
- **Dual LED ladder meters & safety limiter** — pre-EQ input and post-EQ output meters (in the main window and menu bar) with clip latches, Auto Preamp, and a bit-exact-under-ceiling safety limiter.
- **Native, private & low CPU** — SwiftUI + Accelerate/vDSP FFT traces behind a draggable curve; Apache 2.0, zero telemetry, no network calls.

## Install

1. Download **`SonarVoice-<version>.pkg`** from the [latest release](https://github.com/ethancooke/SonarVoice/releases) (also wrapped inside `SonarVoice-<version>.dmg`).
2. Double-click the installer to install both **SonarVoice.app** (`/Applications`) and the **SonarVoice Mic** audio driver (`/Library/Audio/Plug-Ins/HAL/`) in one step.
3. Open **SonarVoice**, grant **Microphone** permission when prompted, and click **Start**.
4. Select **SonarVoice Mic** as your microphone in Zoom, Meet, Discord, OBS, or other apps.

*(If you install `SonarVoice.app` standalone from the `.zip`, the app automatically checks for the driver and offers a one-click **Install Driver…** / **Update Driver…** button inside the window.)*

## Using SonarVoice

- **Graph editor** — drag a band handle to set frequency (x) and gain (y); ⌥-drag for Q; double-click to add a band; right-click to delete.
- **Band list** — precise numeric editing of type / Hz / dB / Q.
- **Channel menu** — choose the physical input channel (**Channel 1**, **Channel 2**, **L+R Sum**) and virtual mic output (**Stereo (L=R)** or **Mono (1 ch)**).
- **Profiles & per-mic recall** — switch presets or custom profiles from the Profile menu; edits and channel choices bind automatically to the currently captured microphone.
- **Compare & bypass** — toggle **A | B** between two profiles, or **Bypass** (`⌘B`) to hear your unprocessed mic.
- **Shortcuts** — press `⇧⌘/` for keyboard shortcuts, or `⇧⌘E` to start/stop the engine.

## Permission

Grant **Microphone** access when prompted. Denied access delivers silence, not an error.

## Build

`project.yml` is the source of truth for the app and test targets. After adding Swift files:

```bash
brew install xcodegen swiftlint
xcodegen generate
xcodebuild -project SonarVoice.xcodeproj -scheme SonarVoice \
  -destination 'platform=macOS,arch=arm64' test
```

To build the all-in-one release package (`SonarVoice-<version>.pkg`, `.dmg`, and `.zip`):

```bash
bash Scripts/release.sh
```

## Pre-push checks

Run `Scripts/precheck.sh` before pushing. On Linux it runs SwiftLint (`Sources/`, `Shared/`), the Apple-free DSP package (`Tools/LinuxDSP` / `swift test`), and actionlint on `.github/workflows`. Shared ring tests and the HAL driver need macOS.

GitHub Actions runs those Linux checks on every PR push. macOS jobs run on `main` and on pull requests labeled `ci:macos` (types: opened, synchronize, reopened, labeled). A later push to a labeled PR reruns macOS CI.

## License

Apache 2.0. See [LICENSE](LICENSE), [NOTICE](NOTICE), and [PRIVACY.md](PRIVACY.md).
