<h1 align="center">SonarVoice</h1>

<p align="center">
  <strong>A native macOS, Apple-Silicon mic-side parametric EQ.</strong><br>
  Capture a physical microphone, equalize it, deliver it to a virtual input.
</p>

<p align="center">
  <img src="https://img.shields.io/badge/license-Apache%202.0-blue" alt="License: Apache 2.0">
  <img src="https://img.shields.io/badge/macOS-14.2%2B-black?logo=apple" alt="macOS 14.2+">
  <img src="https://img.shields.io/badge/Apple%20Silicon-arm64-orange" alt="Apple Silicon">
</p>

SonarVoice is strictly **input to input**. It captures a physical microphone with a Core Audio HAL IOProc, runs a lock-free mono parametric EQ, and (once the virtual-mic driver lands) writes the result to **SonarVoice Mic** — a virtual input Zoom, Meet, Discord, OBS, and similar apps can select. It never touches system output and does not use process taps.

The DSP, realtime engine, profile library, and frequency-response editor are adapted from [SonarForge](https://github.com/ethancooke/SonarForge) (Apache 2.0), flipped from the output path to the microphone path.

**Requirements:** macOS 14.2+ on Apple Silicon (M1 or newer). Intel Macs are not supported.

## Highlights

- Physical-mic capture by device UID, defaulting to the system default input
- Channel 1 / Channel 2 / L+R sum (so 2-channel interfaces can pick the mic on input 1)
- One mono EQ path, A/B compare, bypass, and per-mic profile + channel bindings
- Mic-correction factory presets (not voice effects)
- Dual LED ladder meters (pre-EQ input and post-EQ output) with clip latches
- Auto preamp (cancels the largest positive boost) and an optional safety limiter before the sink
- Live spectrum behind a draggable response curve; no Metal visualizers, no speaker self-monitor

## Status

Processed audio is written to **SonarVoice Mic** through the shared-memory ring when the HAL driver is loaded. If the driver is missing or another client holds the writer lease, EQ keeps running and the app retries the connection. The virtual device is excluded from the physical-input picker.

## Permission

Grant **Microphone** access when prompted. Denied access delivers silence, not an error.

## Build

`project.yml` is the source of truth. After adding Swift files:

```
brew install xcodegen swiftlint
xcodegen generate
xcodebuild -project SonarVoice.xcodeproj -scheme SonarVoice \
  -destination 'platform=macOS,arch=arm64' test
```

## Pre-push checks

Run `Scripts/precheck.sh` before pushing. On Linux it runs SwiftLint (`Sources/`, `Shared/`), the Apple-free DSP package (`Tools/LinuxDSP` / `swift test`), and actionlint on `.github/workflows`. Shared ring tests and the HAL driver need macOS.

GitHub Actions runs those Linux checks on every PR push. macOS jobs run on `main` and on pull requests labeled `ci:macos` (types: opened, synchronize, reopened, labeled). A later push to a labeled PR reruns macOS CI.

## License

Apache 2.0. See [LICENSE](LICENSE), [NOTICE](NOTICE), and [PRIVACY.md](PRIVACY.md).
