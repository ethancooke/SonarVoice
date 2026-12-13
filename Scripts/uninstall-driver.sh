#!/usr/bin/env bash
# Remove SonarVoice.driver and bounce coreaudiod.
set -euo pipefail

HAL_DIR="/Library/Audio/Plug-Ins/HAL"
BUNDLE_NAME="SonarVoice.driver"

if [[ "${EUID}" -ne 0 ]]; then
  echo "Re-running with sudo…"
  exec sudo -- "$0" "$@"
fi

dest="${HAL_DIR}/${BUNDLE_NAME}"
if [[ -e "${dest}" ]]; then
  rm -rf "${dest}"
  echo "Removed ${dest}"
else
  echo "No driver at ${dest}"
fi

# Leftover world-writable POSIX object from earlier driver revisions.
shm_unlink /com.sonarvoice.mic 2>/dev/null || true

killall coreaudiod 2>/dev/null || true
echo "Uninstalled."
