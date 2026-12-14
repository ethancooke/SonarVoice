#!/usr/bin/env bash
# Collect install/launch and HAL driver diagnostics (run on the machine that
# cannot open SonarVoice or does not see "SonarVoice Mic").
set -euo pipefail

DMG="${1:-$HOME/Downloads/SonarVoice-0.1.0.dmg}"
APP="/Applications/SonarVoice.app"
BIN="$APP/Contents/MacOS/SonarVoice"
DRIVER="/Library/Audio/Plug-Ins/HAL/SonarVoice.driver"
DRIVER_BIN="$DRIVER/Contents/MacOS/SonarVoice"

echo "========== SonarVoice install diagnostics =========="
echo "Date: $(date)"
echo "User: $(whoami)"
echo

echo "--- sw_vers ---"
sw_vers
echo

echo "--- DMG checksum (compare against the release's published .sha256) ---"
if [[ -f "$DMG" ]]; then
  shasum -a 256 "$DMG"
else
  echo "DMG not found at: $DMG"
fi
echo

if [[ -d "$APP" ]]; then
  echo "--- Installed app: codesign ---"
  codesign --verify --deep --strict --verbose=4 "$APP" 2>&1 || true
  echo
  echo "--- Installed app: spctl ---"
  spctl -a -vv "$APP" 2>&1 || true
  echo
  echo "--- Installed app: stapler ---"
  xcrun stapler validate "$APP" 2>&1 || true
  echo
  echo "--- Installed app: xattrs (first 30 lines) ---"
  xattr -lr "$APP" 2>&1 | head -30 || true
  echo
  echo "--- Installed app: binary ---"
  ls -la "$BIN" 2>&1 || true
  file "$BIN" 2>&1 || true
  echo
  echo "--- Direct binary launch (5s timeout) ---"
  timeout 5 "$BIN" 2>&1 || echo "(exit $? — GUI apps often stay running; timeout is normal if no error printed)"
else
  echo "--- No install at $APP ---"
fi
echo

echo "========== HAL virtual-mic driver diagnostics =========="
if [[ -d "$DRIVER" ]]; then
  echo "--- Installed driver: path & permissions ---"
  ls -ld "$DRIVER" 2>&1 || true
  ls -la "$DRIVER_BIN" 2>&1 || true
  echo
  echo "--- Installed driver: codesign verify ---"
  codesign --verify --deep --strict --verbose=4 "$DRIVER" 2>&1 || true
  echo
  echo "--- Installed driver: codesign info ---"
  codesign -dv --verbose=2 "$DRIVER" 2>&1 || true
  echo
  echo "--- Installed driver: binary arch ---"
  file "$DRIVER_BIN" 2>&1 || true
  echo
  echo "--- Installed driver: xattrs (first 30 lines) ---"
  xattr -lr "$DRIVER" 2>&1 | head -30 || true
else
  echo "--- No HAL driver installed at $DRIVER ---"
fi
echo

echo "--- Audio devices: system_profiler SPAudioDataType (SonarVoice Mic) ---"
if AUDIO_OUT="$(system_profiler SPAudioDataType 2>&1)"; then
  if echo "$AUDIO_OUT" | grep -qi "SonarVoice Mic"; then
    echo "$AUDIO_OUT" | grep -A 8 -i "SonarVoice Mic" || true
  else
    echo "SonarVoice Mic not found in SPAudioDataType."
  fi
else
  echo "system_profiler SPAudioDataType failed:"
  echo "$AUDIO_OUT"
fi
echo

echo "--- Recent SonarVoice logs (last 2m, max 40 lines) ---"
/usr/bin/log show --last 2m --style compact \
  --predicate 'subsystem BEGINSWITH "com.sonarvoice" OR eventMessage CONTAINS[c] "SonarVoice" OR process == "SonarVoice"' \
  2>&1 | tail -n 40 || true
echo

echo "--- Recent coreaudiod logs (last 2m, max 40 lines) ---"
/usr/bin/log show --last 2m --style compact \
  --predicate 'process == "coreaudiod"' \
  2>&1 | tail -n 40 || true
echo

if [[ -f "$DMG" ]]; then
  echo "--- DMG mount test ---"
  MOUNT_OUT="$(hdiutil attach -nobrowse -readonly "$DMG" 2>&1)"
  echo "$MOUNT_OUT"
  VOL="$(echo "$MOUNT_OUT" | awk -F'\t' '/\/Volumes\// {print $NF; exit}')"
  if [[ -n "$VOL" && -d "$VOL" ]]; then
    if [[ -d "$VOL/SonarVoice.app" ]]; then
      echo "--- DMG app: spctl ---"
      spctl -a -vv "$VOL/SonarVoice.app" 2>&1 || true
      echo "--- DMG app: direct binary (5s timeout) ---"
      timeout 5 "$VOL/SonarVoice.app/Contents/MacOS/SonarVoice" 2>&1 || echo "(exit $?)"
    fi
    if [[ -f "$VOL/Install SonarVoice.pkg" ]]; then
      echo "--- DMG all-in-one pkg: signature ---"
      pkgutil --check-signature "$VOL/Install SonarVoice.pkg" 2>&1 || true
    elif [[ -f "$VOL/Install SonarVoice Mic Driver.pkg" ]]; then
      echo "--- DMG driver pkg: signature ---"
      pkgutil --check-signature "$VOL/Install SonarVoice Mic Driver.pkg" 2>&1 || true
    fi
    hdiutil detach "$VOL" -quiet 2>/dev/null || true
  fi
fi

echo
echo "========== done =========="