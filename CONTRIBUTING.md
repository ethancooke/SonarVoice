# Contributing to SonarVoice

SonarVoice is a focused, open-source macOS parametric equalizer targeting macOS 14.2+ on Apple Silicon (`arm64` only).

## Setup & Build

1. Ensure Xcode 16+ on Apple Silicon and Homebrew `xcodegen` + `swiftlint`.
2. Open `SonarVoice.xcodeproj` and run the `SonarVoice` scheme (grant **Microphone** when prompted).
3. Never hand-edit build settings or entitlements in Xcode — edit `project.yml` and run `xcodegen generate`.

## Quality Gates (CI-Enforced)

Run both before opening a PR:

- **Lint**: `swiftlint lint Sources` (includes custom architectural and realtime-safety rules; errors fail CI).
- **Linux DSP** (optional, no Xcode): `Scripts/linux-dsp-test.sh` — builds the Apple-free DSP sources and runs 41 unit tests.
- **Tests**: `xcodebuild -project SonarVoice.xcodeproj -scheme SonarVoice -destination 'platform=macOS,arch=arm64' test` (includes `ArchitectureInvariantTests` enforcing platform, entitlement, module-boundary, and lock-free contracts).

## PR & Release Notes

- Keep PRs scoped; check `README.md` Non-Goals before proposing large features.
- Include unit tests for DSP, profile, or parser changes, and manual listening notes for audio-path changes.
- Releases follow SemVer. Push tag `vX.Y.Z` to trigger `.github/workflows/release.yml`; fill notes from `Documentation/RELEASE_NOTES_TEMPLATE.md`. See `Documentation/SIGNING.md` for release credentials.
