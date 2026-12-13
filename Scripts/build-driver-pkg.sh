#!/usr/bin/env bash
# Build a component pkg that installs SonarVoice.driver into the system HAL folder.
#
# Unsigned / ad-hoc .driver bundles may be rejected by AMFI on Apple Silicon.
# Pass SIGN_IDENTITY / INSTALLER_IDENTITY for Developer ID signing.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
VERSION="${VERSION:-0.1.0}"
PKG_ID="com.sonarvoice.driver"
HAL_DIR="/Library/Audio/Plug-Ins/HAL"
SIGN_IDENTITY="${SIGN_IDENTITY:--}"
INSTALLER_IDENTITY="${INSTALLER_IDENTITY:-}"
CONFIGURATION="${CONFIGURATION:-Release}"

cd "${ROOT}"
if ! command -v xcodegen >/dev/null 2>&1; then
  echo "xcodegen is required (brew install xcodegen)" >&2
  exit 1
fi

xcodegen generate --spec Driver/project.yml

DERIVED="${ROOT}/Driver/build"
rm -rf "${DERIVED}"
xcodebuild -project Driver/SonarVoiceDriver.xcodeproj \
           -scheme SonarVoiceDriver \
           -configuration "${CONFIGURATION}" \
           -destination 'platform=macOS,arch=arm64' \
           -derivedDataPath "${DERIVED}" \
           CODE_SIGN_IDENTITY="${SIGN_IDENTITY}" \
           CODE_SIGNING_ALLOWED=YES \
           build

DRIVER="$(find "${DERIVED}" -path "*/${CONFIGURATION}/SonarVoice.driver" -type d | head -1)"
if [[ -z "${DRIVER}" ]]; then
  echo "xcodebuild succeeded but SonarVoice.driver was not found under ${DERIVED}" >&2
  exit 1
fi

if [[ "${SIGN_IDENTITY}" != "-" && -n "${SIGN_IDENTITY}" ]]; then
  codesign --force --options runtime --timestamp --sign "${SIGN_IDENTITY}" "${DRIVER}"
else
  codesign --force --sign - "${DRIVER}" || true
  echo "Warning: ad-hoc signature. AMFI may refuse this plug-in on Apple Silicon." >&2
fi

STAGE="${DERIVED}/pkgroot"
rm -rf "${STAGE}"
mkdir -p "${STAGE}"
cp -R "${DRIVER}" "${STAGE}/"

PKG="${ROOT}/SonarVoiceDriver-${VERSION}.pkg"
rm -f "${PKG}"

pkgbuild_args=(
  --root "${STAGE}"
  --identifier "${PKG_ID}"
  --version "${VERSION}"
  --install-location "${HAL_DIR}"
  --scripts "${ROOT}/Scripts/pkg"
)

if [[ -n "${INSTALLER_IDENTITY}" ]]; then
  pkgbuild_args+=(--sign "${INSTALLER_IDENTITY}")
fi

pkgbuild "${pkgbuild_args[@]}" "${PKG}"
echo "Built ${PKG}"
echo "Install with: sudo installer -pkg \"${PKG}\" -target /"
