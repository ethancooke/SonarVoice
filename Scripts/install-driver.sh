#!/usr/bin/env bash
# Install SonarVoice.driver into /Library/Audio/Plug-Ins/HAL and bounce coreaudiod.
set -euo pipefail

HAL_DIR="/Library/Audio/Plug-Ins/HAL"
BUNDLE_NAME="SonarVoice.driver"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"

if [[ "${EUID}" -ne 0 ]]; then
  echo "Re-running with sudo…"
  exec sudo -- "$0" "$@"
fi

src="${1:-}"
if [[ -z "${src}" ]]; then
  src="$(find "${ROOT}/Driver" "${HOME}/Library/Developer/Xcode/DerivedData" \
    -path "*/${BUNDLE_NAME}" -type d 2>/dev/null | head -1 || true)"
fi

if [[ -z "${src}" || ! -d "${src}" ]]; then
  echo "No ${BUNDLE_NAME} found. Build first:"
  echo "  xcodegen generate --spec Driver/project.yml"
  echo "  xcodebuild -project Driver/SonarVoiceDriver.xcodeproj -scheme SonarVoiceDriver -configuration Release -destination 'platform=macOS,arch=arm64' build"
  echo "Or pass the path: sudo $0 /path/to/SonarVoice.driver"
  exit 1
fi

dest="${HAL_DIR}/${BUNDLE_NAME}"
echo "Installing ${src} → ${dest}"
rm -rf "${dest}"
mkdir -p "${HAL_DIR}"
cp -R "${src}" "${dest}"
chown -R root:wheel "${dest}"
chmod -R go-w "${dest}"

# Ad-hoc if unsigned; AMFI on Apple Silicon may still reject this — see Driver/README.md.
if ! codesign --verify "${dest}" >/dev/null 2>&1; then
  echo "Signing ad-hoc (Developer ID is the fallback if the device does not appear)."
  codesign --force --sign - "${dest}" || true
fi

killall coreaudiod 2>/dev/null || true
echo "Installed. Check Audio MIDI Setup for \"SonarVoice Mic\"."
