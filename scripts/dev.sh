#!/usr/bin/env bash
set -euo pipefail

# IBatYou! Fast Development & Preview Helper
# Usage:
#   ./scripts/dev.sh            -> Build, launch IBatYou!, and auto-reload whenever Sources/ changes
#   ./scripts/dev.sh --demo     -> Same, pre-loaded with 2 hours of realistic sample data (does not touch real DB)
#   ./scripts/dev.sh --preview  -> Render all 4 screens to build/previews/*.png and open them

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "${ROOT_DIR}"

if [[ -z "${SDKROOT:-}" ]] && [[ "$(xcode-select -p 2>/dev/null || true)" == "/Library/Developer/CommandLineTools" ]]; then
  if [[ -d "/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk" ]]; then
    export SDKROOT="/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk"
  fi
fi

SWIFT_FLAGS=()
if [[ "${IBATYOU_DISABLE_SANDBOX:-0}" == "1" ]]; then
  SWIFT_FLAGS+=(--disable-sandbox)
fi

MODE="watch"
APP_ARGS=()
for arg in "$@"; do
  case "${arg}" in
    --demo) APP_ARGS+=(--demo) ;;
    --preview) MODE="preview" ;;
    --once) MODE="once" ;;
  esac
done

build_debug() {
  echo "==> [IBatYou!] Compiling debug build..."
  swift build "${SWIFT_FLAGS[@]}"
}

bin_path() {
  echo "$(swift build "${SWIFT_FLAGS[@]}" --show-bin-path)/IBatYou"
}

if [[ "${MODE}" == "preview" ]]; then
  build_debug
  OUT_DIR="${ROOT_DIR}/build/previews"
  "$(bin_path)" --render-previews "${OUT_DIR}"
  echo "==> Previews saved in: ${OUT_DIR}"
  if [[ "${IBATYOU_NO_OPEN:-0}" != "1" ]]; then
    open "${OUT_DIR}"/*.png 2>/dev/null || true
  fi
  exit 0
fi

APP_PID=""
cleanup() {
  if [[ -n "${APP_PID}" ]] && kill -0 "${APP_PID}" 2>/dev/null; then
    kill "${APP_PID}" 2>/dev/null || true
  fi
}
trap cleanup EXIT INT TERM

launch_app() {
  cleanup
  local bin
  bin="$(bin_path)"
  echo "==> [IBatYou!] Launching live app ${APP_ARGS[*]:-}..."
  "${bin}" "${APP_ARGS[@]}" &
  APP_PID=$!
}

compute_fingerprint() {
  find "${ROOT_DIR}/Sources" -name '*.swift' -type f -exec stat -f '%m %N' {} + | sort | shasum
}

if build_debug; then
  launch_app
fi

if [[ "${MODE}" == "once" ]]; then
  wait "${APP_PID}"
  exit 0
fi

echo "==> Watching Sources/ for changes... (Ctrl+C to stop)"
LAST_FP="$(compute_fingerprint)"
while true; do
  sleep 1
  CUR_FP="$(compute_fingerprint)"
  if [[ "${CUR_FP}" != "${LAST_FP}" ]]; then
    LAST_FP="${CUR_FP}"
    echo "==> Change detected! Rebuilding..."
    if build_debug; then
      launch_app
    else
      echo "==> Build failed. Fix errors and save to retry."
    fi
  fi
done
