#!/usr/bin/env bash
# Builds distributable all-in-one SonarVoice artifacts (app + HAL virtual-mic driver).
#
# Usage:
#   Scripts/release.sh                  # ad-hoc signed (local testing)
#   SIGN_IDENTITY="Developer ID Application: Name (TEAMID)" \
#   INSTALLER_SIGN_IDENTITY="Developer ID Installer: Name (TEAMID)" \
#   NOTARY_KEYCHAIN_PROFILE=sonarvoice-notary \
#   Scripts/release.sh                  # signed + notarized + stapled
#   (NOTARY_APPLE_ID / NOTARY_TEAM_ID / NOTARY_PASSWORD also work in place of
#    the keychain profile. INSTALLER_SIGN_IDENTITY is required to sign and
#    notarize the .pkg installers.)
#
# Output in build/release/:
#   SonarVoice-<v>.pkg  — PRIMARY all-in-one installer (installs SonarVoice.app
#                         to /Applications AND SonarVoice.driver to HAL in one step)
#   SonarVoice-<v>.dmg  — disk image wrapping "Install SonarVoice.pkg" + LICENSE/NOTICE
#   SonarVoice-<v>.zip  — self-healing SonarVoice.app (embeds SonarVoice-Driver.pkg
#                         inside Contents/Resources/ for one-click in-app install)
#   SonarVoice.app      — signed release app bundle (with embedded driver .pkg)
#   SonarVoice.driver   — signed HAL virtual-mic plug-in
#   plus .sha256 for .pkg, .dmg, and .zip.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="$ROOT/build/release"
ARCHIVE="$OUT/SonarVoice.xcarchive"
APP="$OUT/SonarVoice.app"
DRIVER="$OUT/SonarVoice.driver"
DRIVER_DERIVED="$OUT/driver-derived"
PKG_STAGE="$OUT/_pkg-stage"
SIGN_IDENTITY="${SIGN_IDENTITY:--}"   # "-" = ad-hoc (Developer ID Application for releases)
INSTALLER_SIGN_IDENTITY="${INSTALLER_SIGN_IDENTITY:-${INSTALLER_IDENTITY:-}}"   # optional Developer ID Installer

# Notarization credentials: a stored keychain profile takes precedence over the
# app-specific-password triple. Empty => skip notarization (local/ad-hoc).
NOTARIZE=""
if [[ -n "${NOTARY_KEYCHAIN_PROFILE:-}" ]]; then
  NOTARIZE="profile"
elif [[ -n "${NOTARY_APPLE_ID:-}" && -n "${NOTARY_TEAM_ID:-}" && -n "${NOTARY_PASSWORD:-}" ]]; then
  NOTARIZE="password"
fi

if [[ -n "$NOTARIZE" ]]; then
  if [[ "$SIGN_IDENTITY" == "-" ]]; then
    echo "ERROR: notarization requires SIGN_IDENTITY=\"Developer ID Application: ...\", not ad-hoc." >&2
    exit 1
  fi
  if [[ -z "$INSTALLER_SIGN_IDENTITY" ]]; then
    echo "ERROR: notarization requires INSTALLER_SIGN_IDENTITY=\"Developer ID Installer: ...\" so the all-in-one and embedded .pkg installers are signed and notarized." >&2
    exit 1
  fi
fi

# Submit a container (.zip, .pkg, or .dmg) to the notary service and wait.
# Guard against hung upload/TLS sockets (notarytool's own --timeout only bounds
# post-upload polling) by enforcing a wall-clock alarm directly on the resolved
# notarytool binary, with one automatic retry on timeout (exit 142 / SIGALRM).
NOTARY_WAIT_TIMEOUT="${NOTARY_WAIT_TIMEOUT:-8m}"
NOTARY_WALL_TIMEOUT_SEC="${NOTARY_WALL_TIMEOUT_SEC:-540}"
notarize_submit() {
  local artifact="$1"
  local notarytool
  notarytool="$(xcrun --find notarytool)"
  local -a args=(submit "$artifact" --wait --timeout "$NOTARY_WAIT_TIMEOUT")
  if [[ "$NOTARIZE" == "profile" ]]; then
    args+=(--keychain-profile "$NOTARY_KEYCHAIN_PROFILE")
  else
    args+=(--apple-id "$NOTARY_APPLE_ID" --team-id "$NOTARY_TEAM_ID" --password "$NOTARY_PASSWORD")
  fi

  local attempt rc=0
  for attempt in 1 2; do
    set +e
    /usr/bin/perl -e 'alarm shift; exec @ARGV' "$NOTARY_WALL_TIMEOUT_SEC" "$notarytool" "${args[@]}"
    rc=$?
    set -e
    if [[ $rc -eq 0 ]]; then
      return 0
    fi
    if [[ $rc -eq 142 && $attempt -eq 1 ]]; then
      echo "WARNING: notarytool timed out after ${NOTARY_WALL_TIMEOUT_SEC}s on $(basename "$artifact") (attempt 1/2) — retrying once in 5s..." >&2
      sleep 5
      continue
    fi
    echo "ERROR: notarytool failed on $(basename "$artifact") (exit $rc, attempt $attempt/2)." >&2
    return $rc
  done
  return $rc
}

check_provenance_xattrs() {
  local target="$1"
  local label="$2"
  if xattr -rl "$target" | grep -qi "provenance"; then
    if [[ "$SIGN_IDENTITY" != "-" ]]; then
      echo "ERROR: AppSandbox provenance xattr present in signed ${label} — Gatekeeper would reject this on macOS 26:" >&2
      xattr -rl "$target" | grep -i "provenance" >&2
      exit 1
    else
      echo "WARNING: com.apple.provenance xattr present in ad-hoc ${label} (normal from an IDE terminal on macOS 26; real Developer ID releases will hard-fail)." >&2
    fi
  fi
}

cd "$ROOT"
rm -rf "$OUT"
mkdir -p "$OUT" "$PKG_STAGE"

echo "==> Tests (Debug)"
xcodebuild -project SonarVoice.xcodeproj -scheme SonarVoice \
           -destination 'platform=macOS,arch=arm64' -quiet test

echo "==> Archive app (Release, arm64)"
xcodebuild -project SonarVoice.xcodeproj -scheme SonarVoice \
           -configuration Release -destination 'platform=macOS,arch=arm64' \
           -archivePath "$ARCHIVE" CODE_SIGNING_ALLOWED=NO -quiet archive

cp -R "$ARCHIVE/Products/Applications/SonarVoice.app" "$APP"
VERSION=$(defaults read "$APP/Contents/Info.plist" CFBundleShortVersionString)
BUILD=$(defaults read "$APP/Contents/Info.plist" CFBundleVersion)

INSTALLER_PKG="$OUT/SonarVoice-$VERSION.pkg"
DMG="$OUT/SonarVoice-$VERSION.dmg"
ZIP="$OUT/SonarVoice-$VERSION.zip"
DRIVER_COMPONENT_PKG="$PKG_STAGE/SonarVoice-Driver.pkg"
APP_COMPONENT_PKG="$PKG_STAGE/SonarVoice-App.pkg"

# --- 1. HAL virtual-mic driver (SonarVoice.driver) --------------------------
echo "==> Build HAL driver (Release, arm64)"
if command -v xcodegen >/dev/null 2>&1; then
  xcodegen generate --spec "$ROOT/Driver/project.yml" >/dev/null
elif [[ ! -d "$ROOT/Driver/SonarVoiceDriver.xcodeproj" ]]; then
  echo "ERROR: Driver/SonarVoiceDriver.xcodeproj not found and xcodegen is not installed (brew install xcodegen)." >&2
  exit 1
fi

rm -rf "$DRIVER_DERIVED"
xcodebuild -project "$ROOT/Driver/SonarVoiceDriver.xcodeproj" \
           -scheme SonarVoiceDriver \
           -configuration Release \
           -destination 'platform=macOS,arch=arm64' \
           -derivedDataPath "$DRIVER_DERIVED" \
           CODE_SIGNING_ALLOWED=NO \
           -quiet build

BUILT_DRIVER="$(find "$DRIVER_DERIVED" -path "*/Release/SonarVoice.driver" -type d | head -1)"
if [[ -z "$BUILT_DRIVER" ]]; then
  echo "ERROR: xcodebuild succeeded but SonarVoice.driver was not found under $DRIVER_DERIVED" >&2
  exit 1
fi

rm -rf "$DRIVER"
cp -R "$BUILT_DRIVER" "$DRIVER"
rm -rf "$DRIVER_DERIVED"

# Keep the HAL driver plist version locked to the app version and stamp a
# deterministic source digest before signing so app-only reinstalls can skip
# restarting coreaudiod when the driver itself is unchanged.
DRIVER_DIGEST="$(bash "$ROOT/Scripts/driver-digest.sh")"
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString ${VERSION}" "$DRIVER/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion ${BUILD}" "$DRIVER/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :SVDriverBuildDigest ${DRIVER_DIGEST}" "$DRIVER/Contents/Info.plist" 2>/dev/null \
  || /usr/libexec/PlistBuddy -c "Add :SVDriverBuildDigest string ${DRIVER_DIGEST}" "$DRIVER/Contents/Info.plist"

xattr -cr "$DRIVER"

echo "==> Sign HAL driver (identity: $SIGN_IDENTITY)"
if [[ "$SIGN_IDENTITY" != "-" ]]; then
  codesign --force --options runtime --timestamp --sign "$SIGN_IDENTITY" "$DRIVER"
else
  codesign --force --sign - "$DRIVER"
fi
codesign --verify --deep --strict "$DRIVER"
check_provenance_xattrs "$DRIVER" "driver bundle"

DRIVER_BIN="$DRIVER/Contents/MacOS/SonarVoice"
file "$DRIVER_BIN" | grep -q arm64 || { echo "ERROR: driver is not arm64" >&2; exit 1; }
if file "$DRIVER_BIN" | grep -q x86_64; then echo "ERROR: driver contains x86_64 slice" >&2; exit 1; fi

echo "==> Build driver component pkg"
DRIVER_BUNDLE="$DRIVER" \
VERSION="$VERSION" \
PKG_OUT="$DRIVER_COMPONENT_PKG" \
INSTALLER_SIGN_IDENTITY="$INSTALLER_SIGN_IDENTITY" \
bash "$ROOT/Scripts/build-driver-pkg.sh"

if [[ -n "$NOTARIZE" ]]; then
  echo "==> Notarize embedded driver component pkg ($NOTARIZE credentials)"
  notarize_submit "$DRIVER_COMPONENT_PKG"
  xcrun stapler staple "$DRIVER_COMPONENT_PKG"
fi

# --- 2. Embed self-healing driver installer inside SonarVoice.app, then sign --
echo "==> Embed SonarVoice-Driver.pkg inside SonarVoice.app/Contents/Resources/"
cp "$DRIVER_COMPONENT_PKG" "$APP/Contents/Resources/SonarVoice-Driver.pkg"

# Strip quarantine/provenance xattrs before signing so Gatekeeper accepts the bundle.
xattr -cr "$APP"

echo "==> Sign app (identity: $SIGN_IDENTITY, hardened runtime)"
TIMESTAMP_FLAG=""
[[ "$SIGN_IDENTITY" != "-" ]] && TIMESTAMP_FLAG="--timestamp"
codesign --force --options runtime $TIMESTAMP_FLAG \
         --entitlements "$ROOT/Sources/SonarVoice/Resources/Entitlements.entitlements" \
         --sign "$SIGN_IDENTITY" "$APP"
codesign --verify --strict "$APP"

# Regression guard: the audio-input entitlement is load-bearing under the
# hardened runtime — without it capture delivers silence in Release builds.
codesign -d --entitlements - "$APP" 2>/dev/null | grep -q "com.apple.security.device.audio-input" \
  || { echo "ERROR: audio-input entitlement missing from signature — Release builds would capture silence."; exit 1; }

check_provenance_xattrs "$APP" "app bundle"

BIN="$APP/Contents/MacOS/SonarVoice"
file "$BIN" | grep -q arm64 || { echo "ERROR: not arm64"; exit 1; }
if file "$BIN" | grep -q x86_64; then echo "ERROR: contains x86_64 slice"; exit 1; fi

if [[ -n "$NOTARIZE" ]]; then
  [[ "$SIGN_IDENTITY" == "-" ]] && { echo "ERROR: notarization needs a Developer ID identity, not ad-hoc."; exit 1; }
  echo "==> Notarize app ($NOTARIZE credentials)"
  APPZIP="$OUT/_app_for_notary.zip"
  ditto -c -k --keepParent "$APP" "$APPZIP"
  notarize_submit "$APPZIP"
  xcrun stapler staple "$APP"
  rm -f "$APPZIP"
  echo "==> Gatekeeper assessment (app)"
  spctl --assess --type execute -vv "$APP"
else
  echo "==> Skipping notarization (no NOTARY_KEYCHAIN_PROFILE or NOTARY_* env)"
fi

# --- 3. Unified all-in-one installer PKG (app + driver in one click) --------
echo "==> Build all-in-one installer ($INSTALLER_PKG)"
APP_ROOT="$PKG_STAGE/app-root"
mkdir -p "$APP_ROOT"
cp -pR "$APP" "$APP_ROOT/SonarVoice.app"

APP_COMPONENT_PLIST="$PKG_STAGE/app-components.plist"
pkgbuild --analyze --root "$APP_ROOT" "$APP_COMPONENT_PLIST" >/dev/null
/usr/libexec/PlistBuddy -c "Set :0:BundleIsRelocatable false" "$APP_COMPONENT_PLIST" 2>/dev/null \
  || /usr/libexec/PlistBuddy -c "Add :0:BundleIsRelocatable bool false" "$APP_COMPONENT_PLIST"

pkgbuild --root "$APP_ROOT" \
         --component-plist "$APP_COMPONENT_PLIST" \
         --identifier "com.sonarvoice.SonarVoice" \
         --version "$VERSION" \
         --install-location "/Applications" \
         "$APP_COMPONENT_PKG" >/dev/null

PKG_RESOURCES="$PKG_STAGE/resources"
mkdir -p "$PKG_RESOURCES"
cat > "$PKG_RESOURCES/welcome.html" <<EOF
<!DOCTYPE html>
<html lang="en">
<head><meta charset="utf-8"><style>
  body { font-family: -apple-system, BlinkMacSystemFont, sans-serif; font-size: 13px; line-height: 1.5; }
  h2 { margin-top: 0; }
  ul { padding-left: 18px; }
</style></head>
<body>
  <h2>Install SonarVoice ${VERSION}</h2>
  <p>This installer sets up everything SonarVoice needs in one step:</p>
  <ul>
    <li><strong>SonarVoice.app</strong> in <code>/Applications</code></li>
    <li><strong>SonarVoice Mic</strong> virtual audio driver in <code>/Library/Audio/Plug-Ins/HAL/</code></li>
  </ul>
  <p>After installation, open SonarVoice, grant Microphone access, and choose <strong>SonarVoice Mic</strong> as your input in Zoom, Discord, Meet, or OBS.</p>
  <p style="color:#666;">Note: First-time driver setup briefly resets macOS audio for 1–2 seconds (any playing audio may pause momentarily). Future app-only updates skip restarting audio completely.</p>
</body>
</html>
EOF

DIST_XML="$PKG_STAGE/distribution.xml"
cat > "$DIST_XML" <<EOF
<?xml version="1.0" encoding="utf-8"?>
<installer-gui-script minSpecVersion="2">
  <title>SonarVoice ${VERSION}</title>
  <welcome file="welcome.html"/>
  <options customize="never" require-scripts="false" hostArchitectures="arm64"/>
  <domains enable_anywhere="false" enable_currentUserHome="false" enable_localSystem="true"/>
  <volume-check>
    <allowed-os-versions>
      <os-version min="14.2"/>
    </allowed-os-versions>
  </volume-check>
  <choices-outline>
    <line choice="com.sonarvoice.all"/>
  </choices-outline>
  <choice id="com.sonarvoice.all" title="SonarVoice &amp; Virtual Mic Driver">
    <pkg-ref id="com.sonarvoice.SonarVoice"/>
    <pkg-ref id="com.sonarvoice.driver"/>
  </choice>
  <pkg-ref id="com.sonarvoice.SonarVoice" version="${VERSION}">SonarVoice-App.pkg</pkg-ref>
  <pkg-ref id="com.sonarvoice.driver" version="${VERSION}">SonarVoice-Driver.pkg</pkg-ref>
</installer-gui-script>
EOF

productbuild_args=(
  --distribution "$DIST_XML"
  --resources "$PKG_RESOURCES"
  --package-path "$PKG_STAGE"
)
if [[ -n "$INSTALLER_SIGN_IDENTITY" ]]; then
  productbuild_args+=(--sign "$INSTALLER_SIGN_IDENTITY" --timestamp)
fi
productbuild "${productbuild_args[@]}" "$INSTALLER_PKG" >/dev/null
rm -rf "$PKG_STAGE"

if [[ -n "$INSTALLER_SIGN_IDENTITY" ]]; then
  pkgutil --check-signature "$INSTALLER_PKG"
fi

if [[ -n "$NOTARIZE" && -n "$INSTALLER_SIGN_IDENTITY" ]]; then
  echo "==> Notarize all-in-one installer pkg ($NOTARIZE credentials)"
  notarize_submit "$INSTALLER_PKG"
  xcrun stapler staple "$INSTALLER_PKG"
  echo "==> Gatekeeper assessment (all-in-one pkg)"
  spctl --assess --type install -vv "$INSTALLER_PKG" || true
fi

# --- 4. DMG (wraps the all-in-one installer so users can't miss the driver) -
echo "==> Build DMG"
DMG_STAGE="$OUT/dmg"
rm -rf "$DMG_STAGE"
mkdir -p "$DMG_STAGE"
cp "$INSTALLER_PKG" "$DMG_STAGE/Install SonarVoice.pkg"
cp "$ROOT/LICENSE" "$ROOT/NOTICE" "$DMG_STAGE/"
hdiutil create -volname "SonarVoice" -srcfolder "$DMG_STAGE" \
        -ov -format UDZO "$DMG" >/dev/null
rm -rf "$DMG_STAGE"

if [[ -n "$NOTARIZE" ]]; then
  echo "==> Sign + notarize DMG"
  codesign --force --timestamp --sign "$SIGN_IDENTITY" "$DMG"
  notarize_submit "$DMG"
  xcrun stapler staple "$DMG"
  spctl --assess --type open --context context:primary-signature -vv "$DMG" || true
fi

# --- 5. ZIP (self-healing SonarVoice.app + LICENSE + NOTICE) ----------------
echo "==> Build ZIP (self-healing app + LICENSE + NOTICE)"
ZIP_STAGE="$OUT/zip"
rm -rf "$ZIP_STAGE"
mkdir -p "$ZIP_STAGE"
cp -R "$APP" "$ZIP_STAGE/"
cp "$ROOT/LICENSE" "$ROOT/NOTICE" "$ZIP_STAGE/"
ditto -c -k "$ZIP_STAGE" "$ZIP"
rm -rf "$ZIP_STAGE"

echo "==> Checksums"
shasum -a 256 "$INSTALLER_PKG" | tee "$INSTALLER_PKG.sha256"
shasum -a 256 "$DMG" | tee "$DMG.sha256"
shasum -a 256 "$ZIP" | tee "$ZIP.sha256"

echo ""
echo "Done:"
echo "  $INSTALLER_PKG   (PRIMARY — single all-in-one installer for app + driver)"
echo "  $DMG             (disk image wrapping \"Install SonarVoice.pkg\")"
echo "  $ZIP             (self-healing SonarVoice.app with embedded driver installer)"
echo "  $APP"
echo "  $DRIVER"
if [[ "$SIGN_IDENTITY" == "-" ]]; then
  echo "NOTE: ad-hoc signed — fine locally; Gatekeeper/AMFI may block the app or HAL driver on other Macs until signed + notarized with a Developer ID."
elif [[ -z "$INSTALLER_SIGN_IDENTITY" ]]; then
  echo "NOTE: $INSTALLER_PKG is unsigned — pass INSTALLER_SIGN_IDENTITY=\"Developer ID Installer: ...\" to sign and notarize the installer package."
fi
