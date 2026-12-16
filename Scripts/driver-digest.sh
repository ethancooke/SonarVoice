#!/usr/bin/env bash
# Prints a deterministic SHA-256 hex digest of the HAL driver's source inputs.
# Stamped into SonarVoice.driver/Contents/Info.plist as SVDriverBuildDigest so
# pkg preinstall/postinstall can skip restarting coreaudiod on app-only reinstalls.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

LC_ALL=C find \
  Driver/Sources \
  Driver/Info.plist \
  Driver/project.yml \
  Shared/Sources \
  Shared/Package.swift \
  -type f ! -name '.DS_Store' \
  | LC_ALL=C sort \
  | while IFS= read -r path; do
      shasum -a 256 "$path"
    done \
  | shasum -a 256 \
  | awk '{print $1}'
