#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
export ANDROID_SDK_ROOT="${ANDROID_SDK_ROOT:-$HOME/Library/Android/sdk}"
export PATH="$ANDROID_SDK_ROOT/platform-tools:$ANDROID_SDK_ROOT/emulator:$PATH"

GRPC_PORT="${EMU_GRPC_PORT:-8554}"
METAL_BIN="$ROOT_DIR/metal-ui/GakuMasMetalUI"

if [ ! -x "$METAL_BIN" ]; then
  "$ROOT_DIR/metal-ui/build.sh"
fi

# Start headless emulator (ZERO Qt GUI) with host CoreAudio + open local gRPC
"$ROOT_DIR/scripts/run-emu.sh" --headless "$@" &
EMU_PID=$!

cleanup() {
  echo "[run-metal] Shutting down headless emulator (PID $EMU_PID)..."
  adb emu kill >/dev/null 2>&1 || true
  kill "$EMU_PID" >/dev/null 2>&1 || true
}
trap cleanup EXIT INT TERM

echo "[run-metal] Waiting for gRPC server on 127.0.0.1:$GRPC_PORT..."
for i in $(seq 1 60); do
  if nc -z 127.0.0.1 "$GRPC_PORT" >/dev/null 2>&1; then
    echo "[run-metal] gRPC ready (#$i). Launching GakuMasMetalUI..."
    break
  fi
  sleep 0.5
done

"$METAL_BIN" --host 127.0.0.1 --port "$GRPC_PORT"
