# AGENTS.md — SonarVoice

## Scope & Product Judgment
- Native macOS **mic-side** parametric EQ: physical input → mono EQ → virtual input ("SonarVoice Mic").
- Hard non-goals: system output processing, process taps, speaker self-monitoring, AU/plugin hosting, AutoEQ headphone import, Metal/CVDisplayLink visualizers, crossfeed.
- Do not create or edit `Driver/` or `Shared/` unless that is the assigned track. The app talks to the driver only through `VirtualMicSink`.
- Factory presets are mic-correction baselines, not voice effects. Keep their UUIDs stable.

## Audio & DSP Judgment Calls
- Realtime IO block is a **static** factory that must not capture `self`. No alloc, locks, or ObjC on the IO thread.
- Capture is an IOProc on the selected physical input (input scope). Mix to mono via `InputChannelSelector`, then EQ → preamp/output gain smoothing → safety limiter → `VirtualMicSink.writeMono`.
- Safety limiter is on by default, bit-exact when disabled or when samples are under the ceiling.
- Auto-set preamp to the negative of the largest positive peaking/shelf boost.

## SwiftUI Performance Traps
- Spectrum: `SpectrumFeed` polled from SwiftUI `TimelineView` (~20 fps), not bound as live arrays on `ContentView`.
- Ladder meters: SwiftUI `Canvas` + `TimelineView` (~30 fps).
- Keep continuous slider drags in leaf views with local `@State`; persist profile JSON on gesture end.

## Build, Verification & Dev Quirks
- `project.yml` is the source of truth for **app and test targets only**. After adding/removing Swift files, run `xcodegen generate` and commit both `project.yml` and `SonarVoice.xcodeproj`. Leave room for a later driver target.
- Quality gates: `swiftlint lint Sources` and `xcodebuild … test` on arm64 Debug.
- Stale ad-hoc TCC hang: `tccutil reset All com.sonarvoice.SonarVoice`, relaunch, re-grant **Microphone**.
