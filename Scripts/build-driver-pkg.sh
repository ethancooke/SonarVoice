#!/usr/bin/env bash
# Build a component pkg that installs SonarVoice.driver into the system HAL folder.
#
# Unsigned / ad-hoc .driver bundles may be rejected by AMFI on Apple Silicon.
# Pass SIGN_IDENTITY (Developer ID Application) and INSTALLER_SIGN_IDENTITY
# (Developer ID Installer) for release signing.
#
# Optional environment variables:
#   VERSION                 — package version (default: 0.1.0)
#   SIGN_IDENTITY           — code-signing identity for SonarVoice.driver (default: "-")
#   INSTALLER_SIGN_IDENTITY — Developer ID Installer identity for pkgbuild (legacy alias: INSTALLER_IDENTITY)
#   DRIVER_BUNDLE           — path to a pre-built, already-signed SonarVoice.driver (skips xcodebuild/codesign)
#   PKG_OUT                 — output .pkg path (default: <repo>/SonarVoiceDriver-<VERSION>.pkg)
#   CONFIGURATION           — xcodebuild configuration when building (default: Release)
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
VERSION="${VERSION:-0.1.0}"
PKG_ID="com.sonarvoice.driver"
HAL_DIR="/Library/Audio/Plug-Ins/HAL"
SIGN_IDENTITY="${SIGN_IDENTITY:--}"
INSTALLER_SIGN_IDENTITY="${INSTALLER_SIGN_IDENTITY:-${INSTALLER_IDENTITY:-}}"
CONFIGURATION="${CONFIGURATION:-Release}"
DRIVER_BUNDLE="${DRIVER_BUNDLE:-}"
PKG="${PKG_OUT:-${ROOT}/SonarVoiceDriver-${VERSION}.pkg}"

cd "${ROOT}"

TMP_STAGE=""
cleanup() {
  if [[ -n "${TMP_STAGE}" && -d "${TMP_STAGE}" ]]; then
    rm -rf "${TMP_STAGE}"
  fi
}
trap cleanup EXIT

if [[ -n "${DRIVER_BUNDLE}" ]]; then
  if [[ ! -d "${DRIVER_BUNDLE}" ]]; then
    echo "ERROR: DRIVER_BUNDLE does not exist: ${DRIVER_BUNDLE}" >&2
    exit 1
  fi
  DRIVER="${DRIVER_BUNDLE}"
  TMP_STAGE="$(mktemp -d)"
  STAGE="${TMP_STAGE}/pkgroot"
  mkdir -p "${STAGE}"
  cp -pR "${DRIVER}" "${STAGE}/SonarVoice.driver"
else
  if command -v xcodegen >/dev/null 2>&1; then
    xcodegen generate --spec Driver/project.yml
  elif [[ ! -d "${ROOT}/Driver/SonarVoiceDriver.xcodeproj" ]]; then
    echo "xcodegen is required (brew install xcodegen)" >&2
    exit 1
  fi

  DERIVED="${ROOT}/Driver/build"
  rm -rf "${DERIVED}"
  xcodebuild -project Driver/SonarVoiceDriver.xcodeproj \
             -scheme SonarVoiceDriver \
             -configuration "${CONFIGURATION}" \
             -destination 'platform=macOS,arch=arm64' \
             -derivedDataPath "${DERIVED}" \
             CODE_SIGNING_ALLOWED=NO \
             build

  DRIVER="$(find "${DERIVED}" -path "*/${CONFIGURATION}/SonarVoice.driver" -type d | head -1)"
  if [[ -z "${DRIVER}" ]]; then
    echo "xcodebuild succeeded but SonarVoice.driver was not found under ${DERIVED}" >&2
    exit 1
  fi

  DRIVER_DIGEST="$(bash "${ROOT}/Scripts/driver-digest.sh")"
  /usr/libexec/PlistBuddy -c "Set :SVDriverBuildDigest ${DRIVER_DIGEST}" "${DRIVER}/Contents/Info.plist" 2>/dev/null \
    || /usr/libexec/PlistBuddy -c "Add :SVDriverBuildDigest string ${DRIVER_DIGEST}" "${DRIVER}/Contents/Info.plist"

  xattr -cr "${DRIVER}"

  DRIVER_BIN="${DRIVER}/Contents/MacOS/SonarVoice"
  file "${DRIVER_BIN}" | grep -q arm64 || { echo "ERROR: driver is not arm64" >&2; exit 1; }
  if file "${DRIVER_BIN}" | grep -q x86_64; then
    echo "ERROR: driver contains x86_64 slice" >&2
    exit 1
  fi

  if [[ "${SIGN_IDENTITY}" != "-" && -n "${SIGN_IDENTITY}" ]]; then
    codesign --force --options runtime --timestamp --sign "${SIGN_IDENTITY}" "${DRIVER}"
  else
    codesign --force --sign - "${DRIVER}"
    echo "Warning: ad-hoc signature. AMFI may refuse this plug-in on Apple Silicon." >&2
  fi
  codesign --verify --deep --strict "${DRIVER}"

  STAGE="${DERIVED}/pkgroot"
  rm -rf "${STAGE}"
  mkdir -p "${STAGE}"
  cp -pR "${DRIVER}" "${STAGE}/SonarVoice.driver"
fi

mkdir -p "$(dirname "${PKG}")"
rm -f "${PKG}"

# Disable bundle relocation if pkgbuild detected any relocatable bundles so
# macOS Installer always writes to /Library/Audio/Plug-Ins/HAL/.
COMPONENT_PLIST="${STAGE%/pkgroot}/driver-components.plist"
pkgbuild --analyze --root "${STAGE}" "${COMPONENT_PLIST}" >/dev/null
pkgbuild_args=(
  --root "${STAGE}"
  --identifier "${PKG_ID}"
  --version "${VERSION}"
  --install-location "${HAL_DIR}"
  --scripts "${ROOT}/Scripts/pkg"
)
if /usr/libexec/PlistBuddy -c "Print :0" "${COMPONENT_PLIST}" >/dev/null 2>&1; then
  /usr/libexec/PlistBuddy -c "Set :0:BundleIsRelocatable false" "${COMPONENT_PLIST}" 2>/dev/null \
    || /usr/libexec/PlistBuddy -c "Add :0:BundleIsRelocatable bool false" "${COMPONENT_PLIST}"
  pkgbuild_args+=(--component-plist "${COMPONENT_PLIST}")
fi

if [[ -n "${INSTALLER_SIGN_IDENTITY}" ]]; then
  pkgbuild_args+=(--sign "${INSTALLER_SIGN_IDENTITY}" --timestamp)
fi

pkgbuild "${pkgbuild_args[@]}" "${PKG}"
echo "Built ${PKG}"
echo "Install with: sudo installer -pkg \"${PKG}\" -target /"
