# SonarVoice virtual microphone driver

User-space **AudioServerPlugIn** HAL driver (`SonarVoice.driver`) that publishes a
virtual input device named **SonarVoice Mic**. The SonarVoice app captures a
physical mic, applies EQ, and writes processed **mono Float32** frames into a
shared ring. This plug-in is the only supported way to present that audio as a
system input: Apple has no driverless API for a virtual *input* device
(process taps are read-only on output; aggregate devices cannot take software
buffers; AudioDriverKit is not granted for virtual devices — WWDC21 10190).

## Architecture

```
physical mic → SonarVoice app (EQ) → Mach memory-entry ring → this HAL plug-in → clients
                                                              (coreaudiod)
```

The bundle is a CFPlugIn (`CFPlugInFactories` → `SonarVoiceDriverCreate`) that
vends `AudioServerPlugInDriverInterface` via Swift `@convention(c)` closures
(same pattern as [hush](https://github.com/timschmolka/hush); BlackHole and
Apple’s “Creating an Audio Server Driver Plug-in” sample are the C references).

Object graph: PlugIn → Box → Device (`com.sonarvoice.VirtualMic`) → input Stream.

| Property | Value |
|---|---|
| Device name | SonarVoice Mic |
| Device UID | `com.sonarvoice.VirtualMic` |
| Transport | `kAudioDeviceTransportTypeVirtual` |
| Default format | 48 kHz, 2 ch Float32, L = R (stereo-dup of the app’s mono) |
| Also supported | 44.1 kHz; 1-channel (mono toggle) |
| Clock | Zero-timestamp, host-time driven (`mach_absolute_time`) |

`DoIOOperation` for `ReadInput` copies from the ring. It writes **silence**
when the app is not running, the ring is empty, or the writer heartbeat is
stale (>100 ms). The IO path does not block, allocate, take locks around the
copy, open files, or call client HAL APIs.

Mono vs stereo-dup is a control-block field. When it (or the published sample
rate) changes, the driver calls `RequestDeviceConfigurationChange`; the HAL
stops IO and invokes `PerformDeviceConfigurationChange` so clients re-negotiate
the stream format.

## IPC: Mach service + memory entry (not POSIX shm)

**Mechanism:** the plug-in `mach_vm_allocate`s an anonymous ring, creates a
`mach_make_memory_entry_64` send right, and vends that right over the HAL Mach
service `com.sonarvoice.VirtualMic.ipc` (`AudioServerPlugIn_MachServices` in
`Info.plist`). The app looks the service up, maps the entry, then writes the
SPSC ring with atomics. **There is no Mach round-trip on the IO path** and
**no well-known POSIX shm object.**

**Why not `shm_open("/com.sonarvoice.mic", O_CREAT, 0666)`:**

- `coreaudiod` runs as `_coreaudiod`; the app runs as the console user. Mode
  `0600` cannot be opened by both. Mode `0666` is world-readable and
  world-writable: any local process can tap live mic audio or inject frames.
- A file in a shared directory is forbidden in the `coreaudiod` sandbox and
  has the same permission problem.

**Why not Mach RPC per buffer:** the realtime `ReadInput` path must not block
on `mach_msg`. The Mach service is used once at setup to hand over a mapping.

**Access control:** `handle_one` authenticates the sender (audit token) and
leases **one writer**. The client sends a session port; a second live client
is rejected until that port dies. On Developer ID–signed builds, missing self
Team ID is **deny** (fail closed). The only exception is an explicit ad-hoc /
unsigned local-dev driver (`kSecCodeSignatureAdhoc`).

**IO geometry:** `ReadInput` uses a ring snapshotted at `Initialize` whose
capacity is the compile-time `SV_RING_CAPACITY_FRAMES`. It never indexes from
`header.ringCapacityFrames` in the RW mapping.

**Header init:** `sv_header_initialize_once` CASes `magic` 0 → BUSY, fills
indices, stores `SVMC` last with release. A second opener never zeros a live
ring.

**Tests:** `SharedMemoryMap` still uses POSIX shm **mode 0600** in-process
(same uid). Production `SharedMemoryVirtualMicSink()` uses `MachRingClient`.

Loading the Mach service inside a live `coreaudiod` is **not** verified by CI.

## Build

Requires macOS 14.2+, Apple Silicon, Xcode, [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```bash
brew install xcodegen
xcodegen generate --spec Driver/project.yml
xcodebuild -project Driver/SonarVoiceDriver.xcodeproj \
           -scheme SonarVoiceDriver \
           -configuration Release \
           -destination 'platform=macOS,arch=arm64' \
           CODE_SIGN_IDENTITY="-" \
           build
```

Shared-contract tests (no HAL load):

```bash
swift test --package-path Shared
```

The driver target is arm64-only, `MACOSX_DEPLOYMENT_TARGET=14.2`. CI checks
`file` / `otool` for an arm64 slice and `minos 14.2`.

## Signing (AMFI on Apple Silicon)

Ad-hoc signing (`codesign --sign -`) is enough for **some** local HAL loads
(hush documents this), but **AMFI on Apple Silicon may reject an ad-hoc
`.driver` bundle**. If Audio MIDI Setup never shows “SonarVoice Mic” after
install, or `coreaudiod` logs a code-signing / AMFI kill:

1. Sign with a **Developer ID Application** identity (same class of cert as
   the app — see SonarForge `Documentation/SIGNING.md` for the enrollment
   checklist).
2. Prefer a **Developer ID Installer** identity for the `.pkg`.
3. Notarize the installer (`notarytool submit` + staple).

```bash
codesign --force --options runtime --timestamp \
  --sign "Developer ID Application: … (TEAMID)" \
  path/to/SonarVoice.driver
```

Do not embed Swift dylibs in the plug-in; macOS 14.2+ provides the runtime.

## Install / uninstall

```bash
# After a local xcodebuild (or pass an explicit .driver path):
sudo Scripts/install-driver.sh
sudo Scripts/uninstall-driver.sh
```

The scripts copy to `/Library/Audio/Plug-Ins/HAL/SonarVoice.driver` and run
`sudo killall coreaudiod`. Installer package:

```bash
Scripts/build-driver-pkg.sh
```

The package’s `postinstall` copies the bundle (if not already laid down by
`pkgbuild --install-location`) and restarts `coreaudiod`.

## Manual test (cannot be done in CI)

Loading in `coreaudiod` is **not** verified by GitHub Actions.

1. Install the driver and wait a couple of seconds for `coreaudiod` to respawn.
2. Open **Audio MIDI Setup**. You should see **SonarVoice Mic**, virtual
   transport, default 2 ch / 48 kHz (or 44.1).
3. **QuickTime Player → New Audio Recording**, input = SonarVoice Mic, record
   a few seconds **without** the SonarVoice app running. The file should be
   digital silence.
4. Launch the app (after the app PR is integrated), select a physical mic, EQ
   on, engine running. QuickTime (or OBS) on SonarVoice Mic should record the
   processed voice, centered (L = R). Toggle mono in the app; clients should
   re-negotiate to 1 channel.

System Settings → Sound → Input can also select the device. It must never
become the hardware default in a way that creates a capture loop (the app
must exclude `com.sonarvoice.VirtualMic` from its physical-mic picker).

## App integration (after both PRs merge)

1. Add the local package `Shared/` (product `SonarVoiceShared`) to the app
   target, **or** compile `Shared/Sources/SonarVoiceShared` + `SonarVoiceShmC`.
2. The canonical sink protocol is `VirtualMicSink` in Shared. Drop the app’s
   no-op type if it collides, or make `SharedMemoryVirtualMicSink` conform to
   the app’s protocol — the methods are:
   - `write(monoFrames:frameCount:sampleRate:)` — RT-safe
   - `setChannelMode(_:)` — stereo-dup (default) or mono
   - `touchHeartbeat()` — if the engine is live but idle
3. Construct `try SharedMemoryVirtualMicSink()` on a non-RT thread at engine
   start. That call must be allowed to throw: a missing driver or Mach lookup
   failure is a setup error, not a silent no-op.
4. From the EQ output callback, write **mono Float32** frames and the current
   IO sample rate (44100 or 48000). Keep heartbeats &lt; 100 ms apart.
5. Do not point the app’s capture device at `com.sonarvoice.VirtualMic`.
