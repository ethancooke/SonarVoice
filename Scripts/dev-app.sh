#!/usr/bin/env bash
# Fast app-only build + install directly to /Applications/SonarVoice.app.
# Does NOT touch /Library/Audio/Plug-Ins/HAL/SonarVoice.driver or Core Audio,
# so dev iterations take seconds with zero sudo and zero audio disruption.
#
# Usage:
#   Scripts/dev-app.sh                     # Release build -> /Applications/SonarVoice.app
#   CONFIGURATION=Debug Scripts/dev-app.sh # Debug build -> /Applications/SonarVoice.app
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CONFIGURATION="${CONFIGURATION:-Release}"
DERIVED="$ROOT/build/dev-derived"
STAGE="$ROOT/build/dev"
DEST="/Applications/SonarVoice.app"

cd "$ROOT"

if pgrep -x SonarVoice >/dev/null 2>&1; then
  echo "==> Quitting running SonarVoice instance"
  osascript -e 'tell application "SonarVoice" to quit' 2>/dev/null || true
  for _ in {1..20}; do
    pgrep -x SonarVoice >/dev/null 2>&1 || break
    sleep 0.15
  done
  if pgrep -x SonarVoice >/dev/null 2>&1; then
    pkill -x SonarVoice 2>/dev/null || true
    sleep 0.3
  fi
fi

echo "==> Build SonarVoice.app ($CONFIGURATION, arm64, app-only)"
xcodebuild -project "$ROOT/SonarVoice.xcodeproj" \
           -scheme SonarVoice \
           -configuration "$CONFIGURATION" \
           -destination 'platform=macOS,arch=arm64' \
           -derivedDataPath "$DERIVED" \
           CODE_SIGNING_ALLOWED=NO \
           -quiet build

BUILT_APP="$DERIVED/Build/Products/$CONFIGURATION/SonarVoice.app"
if [[ ! -d "$BUILT_APP" ]]; then
  echo "ERROR: Built app not found at $BUILT_APP" >&2
  exit 1
fi

rm -rf "$STAGE"
mkdir -p "$STAGE"
APP="$STAGE/SonarVoice.app"
cp -R "$BUILT_APP" "$APP"

# Preserve embedded driver installer if an existing /Applications bundle has one.
if [[ -f "$DEST/Contents/Resources/SonarVoice-Driver.pkg" ]]; then
  cp "$DEST/Contents/Resources/SonarVoice-Driver.pkg" "$APP/Contents/Resources/SonarVoice-Driver.pkg"
fi

xattr -cr "$APP"

echo "==> Sign app (ad-hoc, hardened runtime + audio-input entitlement)"
codesign --force --options runtime \
         --entitlements "$ROOT/Sources/SonarVoice/Resources/Entitlements.entitlements" \
         --sign - "$APP"
codesign --verify --strict "$APP"
codesign -d --entitlements - "$APP" 2>/dev/null | grep -q "com.apple.security.device.audio-input" \
  || { echo "ERROR: audio-input entitlement missing from signature." >&2; exit 1; }

if [[ -e "$DEST" && ! -w "$DEST/Contents" ]]; then
  echo ""
  echo "Built $APP ($CONFIGURATION) — Core Audio was NOT touched."
  echo "NOTE: $DEST is currently owned by root (from an earlier .pkg install)."
  echo "  • Run directly without sudo: open \"$APP\""
  echo "  • Or install to /Applications: sudo cp -R \"$APP\" \"$DEST\"  (still zero driver / Core Audio changes)"
else
  echo "==> Install to $DEST (zero driver / Core Audio changes)"
  rm -rf "$DEST"
  cp -R "$APP" "$DEST"
  echo ""
  echo "Installed $DEST ($CONFIGURATION) — Core Audio was NOT touched."
  echo "Launch with: open /Applications/SonarVoice.app"
fi

if [[ ! -d "/Library/Audio/Plug-Ins/HAL/SonarVoice.driver" ]]; then
  echo "NOTE: /Library/Audio/Plug-Ins/HAL/SonarVoice.driver is not installed yet."
  echo "      Run the all-in-one .pkg once (build/release/SonarVoice-*.pkg) to install the virtual mic driver."
fi
