#!/usr/bin/env bash
# Remove SonarVoice.driver and cleanly cycle AirPlayXPCHelper + coreaudiod together.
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

# Always restart AirPlayXPCHelper and coreaudiod together so macOS 26+
# AirPlayXPCHelper cannot get stuck in a remote-driver re-registration loop.
old_pids=()
while IFS= read -r pid; do [[ -n "${pid}" ]] && old_pids+=("${pid}"); done < <(/usr/bin/pgrep -x AirPlayXPCHelper 2>/dev/null || true)
while IFS= read -r pid; do [[ -n "${pid}" ]] && old_pids+=("${pid}"); done < <(/usr/bin/pgrep -x coreaudiod 2>/dev/null || true)

if [[ ${#old_pids[@]} -gt 0 ]]; then
  kill -TERM "${old_pids[@]}" 2>/dev/null || true
  for _ in {1..12}; do
    alive=0
    for pid in "${old_pids[@]}"; do
      if kill -0 "${pid}" 2>/dev/null; then alive=1; break; fi
    done
    (( alive == 0 )) && break
    sleep 0.25
  done
  for pid in "${old_pids[@]}"; do
    kill -0 "${pid}" 2>/dev/null && kill -KILL "${pid}" 2>/dev/null || true
  done
  sleep 1
fi

echo "Uninstalled."
