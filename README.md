<p align="center">
  <img src="Assets/icon-exports/SonarVoice-icon-256.png" alt="SonarVoice app icon" width="112" height="112">
</p>

<h1 align="center">SonarVoice</h1>

<p align="center">
  <strong>A free, open-source, native macOS mic-side parametric EQ &amp; real-time Voice FX rack.</strong><br>
  Physical Microphone → Voice FX → Mono Parametric EQ → SonarVoice Mic.
</p>

<p align="center">
  <img src="https://img.shields.io/badge/license-Apache%202.0-blue" alt="License: Apache 2.0">
  <img src="https://img.shields.io/badge/macOS-14.2%2B-black?logo=apple" alt="macOS 14.2+">
  <img src="https://img.shields.io/badge/Apple%20Silicon-arm64-orange" alt="Apple Silicon">
  <img src="https://img.shields.io/badge/price-%240-brightgreen" alt="Free">
</p>

<p align="center">
  <img src="Assets/sonarvoice-hero.png" alt="SonarVoice Parametric EQ workspace showing the unified signal chain strip, Dynamic/Broadcast Mic preset over live pre/post spectrum traces, dual In/Out LED ladder meters, safety limiter, and band list" width="860">
</p>

SonarVoice is strictly **input to input**. It captures your physical microphone with a lock-free Core Audio HAL IOProc, optionally runs a real-time **Voice FX** chain, shapes your tone with a **mono parametric EQ**, and delivers the processed signal to **SonarVoice Mic** — a virtual input you can pick in Zoom, Meet, Discord, OBS, and other apps. It never touches system output and does not use process taps.

> *Pictured: the **Parametric EQ** workspace with the unified signal chain strip (`Scarlett 2i2 USB → Voice FX → Parametric EQ → SonarVoice Mic`), the built-in **Dynamic/Broadcast Mic** preset, live pre/post FFT traces, voice-focused frequency zone guides, Auto Preamp, dual In/Out LED ladder meters, and the safety limiter.*

<p align="center">
  <img src="Assets/sonarvoice-voicefx.png" alt="SonarVoice Voice FX workspace showing the Character Voice Rack with Colossal Titan active, in-memory 5-second Voice Check preview bar, Quick Macro Deck, and 2-column DSP rack with live pitch and gain-reduction readouts" width="860">
</p>

> *Pictured: the **Voice FX** workspace running the **Colossal Titan** character preset — with real-time pitch &amp; formant shifting, sub-octave layering, vocal cleanup dynamics (gate, compressor, dynamic de-esser), texture/space FX, interactive `?` guidance popovers, and a private in-memory 5-second Voice Check loopback.*

The core EQ DSP, realtime engine, profile library, and frequency-response editor are adapted from [SonarForge](https://github.com/ethancooke/SonarForge) (Apache 2.0), flipped from the output path to the microphone path.

**Requirements:** macOS 14.2+ on Apple Silicon (M1 or newer). *Intel Macs are not supported.*

## Highlights

- **Unified signal chain strip** — see and control the entire live pipeline (`Physical Mic → Voice FX → Parametric EQ → SonarVoice Mic`) from one top bar: toggle either stage, switch presets/profiles from either workspace, or click `SonarVoice Mic (?)` for app-routing tips.
- **All-in-one, safe installer** — one installer (`SonarVoice-<version>.pkg`) sets up both `SonarVoice.app` and the `SonarVoice Mic` Core Audio HAL driver together. App-only updates detect an unchanged driver via its build digest and skip restarting Core Audio completely.
- **Real-time Voice FX rack** — 10 calibrated character & broadcast presets (including *Ancient Dragon*, *Colossal Titan*, *Trailer Baritone*, *Sci-Fi Cyborg*, *Tactical Walkie-Talkie*, and *Clean Broadcast*), 4 quick macro sliders, collapsible DSP cards (Pitch/Formant/Sub-Octave, Noise Gate/Compressor/Dynamic De-Esser, Overdrive/Vocoder/Ring Mod/Bitcrusher/Chorus, Reverb/Delay), custom preset saving, and instant reset.
- **Private in-memory Voice Check** — record up to 5 seconds of your processed mic into RAM (never written to disk) with automatic playback so you can audition EQ and Voice FX without feedback. Optional headphone-only live monitoring includes a built-in speaker feedback safeguard.
- **Mic-correction factory EQ presets** — Flat, Dynamic/Broadcast Mic, Condenser De-Harsh, Built-in Laptop Mic Cleanup, Headset/Bluetooth Clarity, and Rumble & Plosive Cut, paired with voice-tailored educational tooltips across Sub through Air.
- **Follows the captured mic** — capture by explicit device UID or follow System Default, with per-mic profile and input-channel bindings that auto-recall on default-input changes, unplug, and replug.
- **Multi-channel interface friendly** — pick **Channel 1**, **Channel 2**, or **L+R Sum** so 2-channel USB interfaces (e.g., Scarlett 2i2) feed only the mic input into the mono chain, and switch `SonarVoice Mic` between **Stereo (L=R)** and **Mono (1 ch)**.
- **Dual LED ladder meters & safety limiter** — pre-EQ input and post-EQ output meters (in the main window and menu bar) with clip latches, Auto Preamp, and a bit-exact-under-ceiling safety limiter.
- **Native, private & low CPU** — lock-free Swift/Accelerate DSP (<1% audio thread CPU), async off-main-thread Core Audio discovery for instant launch, Apache 2.0, zero telemetry, no network calls.

## Install

1. Download **`SonarVoice-<version>.pkg`** from the [latest release](https://github.com/ethancooke/SonarVoice/releases) (also wrapped inside `SonarVoice-<version>.dmg`).
2. Double-click the installer to install both **SonarVoice.app** (`/Applications`) and the **SonarVoice Mic** audio driver (`/Library/Audio/Plug-Ins/HAL/`) in one step. *(First-time driver setup briefly resets macOS audio for 1–2 seconds; future app-only updates skip restarting audio completely.)*
3. Open **SonarVoice**, grant **Microphone** permission when prompted, and click **Start**.
4. Select **SonarVoice Mic** as your microphone in Zoom, Meet, Discord, OBS, or other apps. *(For apps that always follow macOS System Default Input, select **SonarVoice Mic** in System Settings → Sound → Input while keeping your physical mic selected inside SonarVoice.)*

*(If you install `SonarVoice.app` standalone from the `.zip`, the app automatically checks for the driver and offers a one-click **Install Driver…** / **Update Driver…** button inside the window.)*

## Using SonarVoice

- **Signal chain strip** — click **Voice FX** or **Parametric EQ** to switch workspaces, click the green status dot on either stage to toggle it on/off, or use the `▾` menus to swap presets/profiles from anywhere.
- **EQ graph & band list** — drag a band handle to set frequency (x) and gain (y); ⌥-drag for Q; double-click to add a band; right-click to delete; hover any band or frequency zone for voice-specific guidance.
- **Voice FX rack** — toggle **Voice FX** on, pick an archetype or dial individual modules, hover or click any `(?)` button for recommended ranges, and use **Record 5s Voice Check** (`⌥⌘R`) to hear yourself cleanly in RAM.
- **Channel menu** — choose the physical input channel (**Channel 1**, **Channel 2**, **L+R Sum**) and virtual mic output (**Stereo (L=R)** or **Mono (1 ch)**).
- **Profiles & per-mic recall** — switch presets or custom profiles from the Profile menu; edits and channel choices bind automatically to the currently captured microphone.
- **Compare & bypass** — toggle **A | B** between two EQ profiles, or **Bypass** (`⌘B`) to hear your unprocessed mic.
- **Shortcuts** — press `⇧⌘/` for all keyboard shortcuts, `⇧⌘E` to start/stop the engine, `⌥⌘V` to toggle Voice FX, and `⇧⌘[` / `⇧⌘]` to jump between Parametric EQ and Voice FX.

## Permission

Grant **Microphone** access when prompted. Denied access delivers silence, not an error.

## Build

`project.yml` is the source of truth for the app and test targets. After adding or removing Swift files:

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

For fast app-only local iteration once the driver is already installed (no `.pkg`, no driver reload):

```bash
bash Scripts/dev-app.sh
```

## Pre-push checks

Run `Scripts/precheck.sh` before pushing. On Linux it runs SwiftLint (`Sources/`, `Shared/`), the Apple-free DSP package (`Tools/LinuxDSP` / `swift test`), and actionlint on `.github/workflows`. Shared ring tests and the HAL driver need macOS.

GitHub Actions runs those Linux checks on every PR push. macOS jobs run on `main` and on pull requests labeled `ci:macos` (types: opened, synchronize, reopened, labeled). A later push to a labeled PR reruns macOS CI.

## License

Apache 2.0. See [LICENSE](LICENSE), [NOTICE](NOTICE), and [PRIVACY.md](PRIVACY.md).
