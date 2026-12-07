#!/usr/bin/env bash
set -euo pipefail

export ANDROID_SDK_ROOT="${ANDROID_SDK_ROOT:-$HOME/Library/Android/sdk}"
export PATH="$ANDROID_SDK_ROOT/platform-tools:$PATH"

case "${1:-toggle}" in
  landscape|land|h)
    adb shell settings put system accelerometer_rotation 0
    adb shell settings put system user_rotation 1
    echo "[rotate] Set to landscape (90 deg)"
    ;;
  portrait|port|v)
    adb shell settings put system accelerometer_rotation 0
    adb shell settings put system user_rotation 0
    echo "[rotate] Set to portrait (0 deg)"
    ;;
  auto)
    adb shell settings put system accelerometer_rotation 1
    echo "[rotate] Set to auto-rotate"
    ;;
  toggle)
    CUR="$(adb shell settings get system user_rotation | tr -d '\r')"
    adb shell settings put system accelerometer_rotation 0
    if [ "$CUR" = "1" ]; then
      adb shell settings put system user_rotation 0
      echo "[rotate] Toggled to portrait (0 deg)"
    else
      adb shell settings put system user_rotation 1
      echo "[rotate] Toggled to landscape (90 deg)"
    fi
    ;;
  *)
    echo "Usage: $0 [landscape|portrait|toggle|auto]" >&2
    exit 1
    ;;
esac
