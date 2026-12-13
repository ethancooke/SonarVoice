#!/usr/bin/env bash
# Compile and test the Apple-free DSP sources on Linux (or macOS).
# Used as a pre-push gate so macOS CI is not the first compile check.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT/Tools/LinuxDSP"
swift test
