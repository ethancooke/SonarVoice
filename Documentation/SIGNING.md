# Signing & Notarization Setup

Everything needed to go from a fresh Apple Developer enrollment to shipped,
notarized releases covering both **SonarVoice.app** and the **SonarVoice.driver**
HAL virtual-microphone plug-in (+ its installer `.pkg`). The pipeline
(`Scripts/release.sh`, `Scripts/build-driver-pkg.sh`, `.github/workflows/release.yml`)
is already built — this is the credentials and verification checklist.

## What gets signed (and with which certificate)

| Artifact | Env var | Certificate class | Notarized & stapled? |
|---|---|---|---|
| `SonarVoice.app` (embeds `SonarVoice-Driver.pkg` in `Contents/Resources/`) | `SIGN_IDENTITY` | **Developer ID Application** | Yes (`--options runtime --timestamp`, stapled) |
| `SonarVoice.driver` | `SIGN_IDENTITY` | **Developer ID Application** | Yes (via `.pkg`, or standalone zip if `.pkg` is unsigned) |
| `SonarVoice-<v>.pkg` (all-in-one installer) & embedded `SonarVoice-Driver.pkg` | `INSTALLER_SIGN_IDENTITY` | **Developer ID Installer** | Yes (`pkgbuild` / `productbuild --sign ... --timestamp`, stapled when `INSTALLER_SIGN_IDENTITY` is set) |
| `SonarVoice-<v>.dmg` (wraps `Install SonarVoice.pkg`) | `SIGN_IDENTITY` | **Developer ID Application** | Yes (`--timestamp`, stapled) |

> **Why `SonarVoice.driver` needs Developer ID Application (AMFI on Apple Silicon):**
> `coreaudiod` loads `/Library/Audio/Plug-Ins/HAL/SonarVoice.driver` as an
> AudioServerPlugIn. While ad-hoc (`-`) signing can work on some local machines,
> **AMFI on Apple Silicon may reject ad-hoc `.driver` bundles** so "SonarVoice Mic"
> never appears in Audio MIDI Setup. In addition, on Developer ID–signed builds,
> the driver's Mach IPC enforces a matching **Team ID** between `SonarVoice.app`
> and `SonarVoice.driver` (fail closed), so both MUST be signed with the same
> **Developer ID Application** certificate (`SIGN_IDENTITY`).

> **Why the `.pkg` installers need Developer ID Installer:**
> Apple's notary service (`notarytool`) rejects unsigned `.pkg` installers.
> Sign the packages with `INSTALLER_SIGN_IDENTITY`
> (`Developer ID Installer: Your Name (TEAMID)`) so `Scripts/release.sh` can
> notarize and staple both the all-in-one `SonarVoice-<v>.pkg` installer and
> the embedded `SonarVoice-Driver.pkg` inside `SonarVoice.app/Contents/Resources/`
> so double-clicking opens cleanly in Installer.app without a Gatekeeper warning.

## 0. Enroll

[developer.apple.com/programs](https://developer.apple.com/programs) → Enroll
as an **individual** ($99/year). Use your normal Apple ID. Activation is
usually same-day.

## 1. Four things to collect

### A. Team ID (10 characters, e.g. `AB12CD34EF`)
developer.apple.com → Account → **Membership details** → Team ID.

### B. Developer ID Application certificate (.p12)
Used for `SonarVoice.app`, `SonarVoice.driver`, and `SonarVoice-<v>.dmg`.
Easiest path is Xcode:
1. Xcode → Settings → Accounts → select your Apple ID → **Manage Certificates…**
2. **+** → **Developer ID Application**. (Created and installed into your login keychain.)
3. Export for CI: **Keychain Access** → My Certificates → right-click
   `Developer ID Application: Your Name (TEAMID)` → **Export…** → `.p12`,
   choose an export password (this becomes `MACOS_CERT_PASSWORD`).

> Use **Developer ID Application** (for code distributed outside the App Store),
> not "Apple Development".

### C. Developer ID Installer certificate (.p12)
Used for `SonarVoice-<v>.pkg` and the embedded `SonarVoice-Driver.pkg` (`pkgbuild` / `productbuild --sign`).
1. Xcode → Settings → Accounts → select your Apple ID → **Manage Certificates…**
2. **+** → **Developer ID Installer**. (Created and installed into your login keychain.)
3. For CI, either export both **Developer ID Application** and
   **Developer ID Installer** together into one `.p12` (select both certs in
   Keychain Access → Export) or export a separate `.p12` and pass the
   `Developer ID Installer: Your Name (TEAMID)` identity via
   `INSTALLER_SIGN_IDENTITY`.

### D. App-specific password (for the notarization service)
[account.apple.com](https://account.apple.com) → Sign-In and Security →
**App-Specific Passwords** → **+**, name it e.g. `sonarvoice-notary`. You get
`xxxx-xxxx-xxxx-xxxx` — shown once, store it.

## 2. Where the values go

### Local machine (one-time, nicer than env vars)
```bash
xcrun notarytool store-credentials sonarvoice-notary \
  --apple-id YOU@example.com --team-id TEAMID
# (prompts for the app-specific password, stores it in your keychain)
```
Then a full local signed + notarized release (app, HAL driver, driver `.pkg`,
`.dmg`, `.zip`, and `.sha256` checksums) is:
```bash
SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" \
INSTALLER_SIGN_IDENTITY="Developer ID Installer: Your Name (TEAMID)" \
NOTARY_KEYCHAIN_PROFILE=sonarvoice-notary \
Scripts/release.sh
```

For local ad-hoc testing (no Developer ID or notarization):
```bash
Scripts/release.sh
```

To build only the standalone driver `.pkg`:
```bash
SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" \
INSTALLER_SIGN_IDENTITY="Developer ID Installer: Your Name (TEAMID)" \
VERSION=0.3.0 \
Scripts/build-driver-pkg.sh
```

Bonus: exporting `SIGN_IDENTITY` for normal dev builds gives you a stable
signature, which ends the rebuild → TCC re-prompt cycle permanently and keeps
the app + HAL driver Team IDs aligned.

### GitHub (for tag-triggered releases)
Repo → Settings → Secrets and variables → Actions:

| Kind | Name | Value |
|---|---|---|
| Secret | `MACOS_CERT_P12_BASE64` | `base64 -i SonarVoice.p12 \| pbcopy` (include Developer ID Application + Developer ID Installer) |
| Secret | `MACOS_CERT_PASSWORD` | the `.p12` export password |
| Secret | `NOTARY_APPLE_ID` | your Apple ID email |
| Secret | `NOTARY_TEAM_ID` | Team ID from step A |
| Secret | `NOTARY_PASSWORD` | app-specific password from step D |
| **Variable** | `SIGNING_ENABLED` | `true` |

When importing a combined `.p12` in CI, resolve both identities from the
temporary keychain:
- `SIGN_IDENTITY`: `Developer ID Application: …`
- `INSTALLER_SIGN_IDENTITY`: `Developer ID Installer: …` (also grant
  `-T /usr/bin/pkgbuild` when importing the installer cert into the keychain)

If `INSTALLER_SIGN_IDENTITY` is omitted while notarization is enabled,
`Scripts/release.sh` still notarizes `SonarVoice.app`, `SonarVoice.driver`
(via zip), and the `.dmg`, and prints a warning that `SonarVoice-Driver-<v>.pkg`
could not be installer-signed or notarized directly.

## 3. What notarization actually checks (and our status)

Apple's automated scan requires — all satisfied by the pipeline:

| Requirement | Status |
|---|---|
| Valid `Developer ID Application` signature (`SonarVoice.app`, `SonarVoice.driver`, `.dmg`) | supplied by `SIGN_IDENTITY` |
| Valid `Developer ID Installer` signature (`SonarVoice-Driver-<v>.pkg`) | supplied by `INSTALLER_SIGN_IDENTITY` |
| **Hardened runtime** | ✅ `--options runtime` on both app and HAL driver |
| **Secure timestamp** | ✅ `--timestamp` (auto-added for real identities on `codesign` and `pkgbuild`) |
| No `get-task-allow` debug entitlement | ✅ verified absent in Release archives |
| No AppSandbox provenance xattrs | ✅ `xattr -cr` pre-sign + post-sign guard on app and driver |
| arm64-only (no x86_64 slice) | ✅ verified on both app and HAL driver binaries |
| No nested Swift runtime dylibs in HAL plug-in | ✅ `ALWAYS_EMBED_SWIFT_STANDARD_LIBRARIES=NO` (macOS 14.2+ OS runtime) |
| All nested code signed | ✅ verified with `codesign --verify --strict` |

**The one load-bearing app entitlement**: `com.apple.security.device.audio-input`
must be in `SonarVoice.app`'s signature. Under the hardened runtime, microphone
capture is blocked without it — input delivers pure silence, with no error and
no TCC prompt. Debug builds mask this (debuggable builds relax hardened-runtime
enforcement), so the failure only appears in Release. This regression happened
once (the entitlements file got emptied during unrelated debugging); `release.sh`
hard-fails if the entitlement is missing from the final signature.

App Sandbox is **not** required for Developer ID distribution and we don't use
it. TCC (the user's **Microphone** consent) is a runtime, per-user mechanism —
nothing to configure at signing time, but a stable Developer ID signature means
users grant it once and keep it across updates.

## 4. Troubleshooting installed app & HAL driver

Run `Scripts/diagnose-install.sh [path/to/SonarVoice-<v>.dmg]` on any affected
Mac. It checks:
- `SonarVoice.app` (`codesign`, `spctl`, `stapler`, xattrs, arm64 binary)
- `/Library/Audio/Plug-Ins/HAL/SonarVoice.driver` (existence, permissions,
  `codesign --verify --deep --strict`, authority/Team ID, arm64 binary, xattrs)
- `system_profiler SPAudioDataType` for **SonarVoice Mic**
- Bounded recent `com.sonarvoice` and `coreaudiod` unified logs (last 2 minutes)
