#!/usr/bin/env bash
# Cheap local gate for Linux VMs (and macOS). Run before pushing so GitHub
# macOS minutes are not the first compile/lint check.
#
# Runs:
#   - SwiftLint on Sources/, Driver/, and Shared/ when those trees exist
#   - Linux-runnable DSP tests (Tools/LinuxDSP) when `swift` is on PATH
#   - actionlint on .github/workflows
# Skips (Darwin-only): Shared/ swift test on Linux, HAL driver xcodebuild,
# app xcodebuild.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

TOOLS="${PRECHECK_TOOLS_DIR:-${TMPDIR:-/tmp}/sonarvoice-precheck-tools}"
mkdir -p "$TOOLS"
PATH="$TOOLS:$PATH"

log() { printf 'precheck: %s\n' "$*"; }
die() { printf 'precheck: error: %s\n' "$*" >&2; exit 1; }

os_name="$(uname -s)"
arch="$(uname -m)"
case "$os_name-$arch" in
  Linux-x86_64|Linux-amd64) os_arch=linux_amd64 ;;
  Linux-aarch64|Linux-arm64) os_arch=linux_arm64 ;;
  Darwin-arm64) os_arch=darwin_arm64 ;;
  Darwin-x86_64) os_arch=darwin_amd64 ;;
  *) die "unsupported platform $os_name $arch" ;;
esac

ensure_swiftlint() {
  if command -v swiftlint >/dev/null 2>&1; then
    return 0
  fi
  local ver=0.65.1
  log "installing SwiftLint $ver into $TOOLS"
  local url tmp zip bin
  if [[ "$os_name" == Darwin ]]; then
    url="https://github.com/realm/SwiftLint/releases/download/${ver}/swiftlint_${ver}.zip"
  else
    if [[ "$arch" != x86_64 && "$arch" != amd64 ]]; then
      die "no SwiftLint linux binary for $arch; install swiftlint on PATH"
    fi
    url="https://github.com/realm/SwiftLint/releases/download/${ver}/swiftlint_linux_amd64.zip"
  fi
  tmp="$(mktemp -d)"
  zip="$tmp/swiftlint.zip"
  curl -fsSL "$url" -o "$zip"
  unzip -qo "$zip" -d "$tmp"
  bin="$(find "$tmp" -type f -name swiftlint-static | head -1)"
  if [[ -z "$bin" ]]; then
    bin="$(find "$tmp" -type f -name swiftlint | head -1)"
  fi
  test -n "$bin" || die "SwiftLint binary not found in archive"
  install -m 0755 "$bin" "$TOOLS/swiftlint"
  rm -rf "$tmp"
}

ensure_actionlint() {
  if command -v actionlint >/dev/null 2>&1; then
    return 0
  fi
  local ver=1.7.12
  log "installing actionlint $ver into $TOOLS"
  local tmp
  tmp="$(mktemp -d)"
  curl -fsSL "https://github.com/rhysd/actionlint/releases/download/v${ver}/actionlint_${ver}_${os_arch}.tar.gz" \
    | tar -xz -C "$tmp" actionlint
  install -m 0755 "$tmp/actionlint" "$TOOLS/actionlint"
  rm -rf "$tmp"
}

ensure_swiftlint
ensure_actionlint

log "SwiftLint $(swiftlint version)"
lint_paths=()
[[ -d Sources ]] && lint_paths+=(Sources)
[[ -d Shared ]] && lint_paths+=(Shared)
if ((${#lint_paths[@]})); then
  swiftlint lint --quiet "${lint_paths[@]}"
fi

if command -v swift >/dev/null 2>&1; then
  if [[ -d Tools/LinuxDSP ]]; then
    log "swift $(swift --version 2>&1 | head -1) — Linux DSP tests"
    bash "$ROOT/Scripts/linux-dsp-test.sh"
  else
    log "skip DSP tests (Tools/LinuxDSP missing)"
  fi
  if [[ -d Shared && "$os_name" == Darwin ]]; then
    log "Shared ring tests"
    swift test --package-path Shared
  elif [[ -d Shared ]]; then
    log "skip Shared swift test (Darwin-only: Mach / Security / CoreFoundation)"
  fi
else
  log "skip swift tests (swift not on PATH)"
fi

log "actionlint"
actionlint -color "$ROOT/.github/workflows/"*.yml

log "ok"
