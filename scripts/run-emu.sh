#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
export ANDROID_SDK_ROOT="${ANDROID_SDK_ROOT:-$HOME/Library/Android/sdk}"
export ANDROID_HOME="$ANDROID_SDK_ROOT"
export PATH="$ANDROID_SDK_ROOT/platform-tools:$ANDROID_SDK_ROOT/emulator:$PATH"

AVD_NAME="${AVD_NAME:-gakumas_m6}"
# Default to moltenvk (Homebrew 1.4.2 when linked via switch-moltenvk.sh); pass --kosmickrisp for KosmicKrisp Vulkan 1.4
ICD="${ANDROID_EMU_VK_SELECT_ICD:-moltenvk}"
DNS_SERVERS="${EMU_DNS_SERVERS:-1.1.1.1,8.8.8.8}"
GRPC_PORT="${EMU_GRPC_PORT:-8554}"
LOG_DIR="$ROOT_DIR/logs"
LOG_FILE="$LOG_DIR/emu-latest.log"
mkdir -p "$LOG_DIR"

EXTRA_ARGS=()
HEADLESS_GRPC=0
for arg in "$@"; do
  case "$arg" in
    --headless)
      EXTRA_ARGS+=(-no-window -allow-host-audio -grpc "$GRPC_PORT")
      HEADLESS_GRPC=1
      ;;
    --verbose)
      EXTRA_ARGS+=(-verbose)
      ;;
    --moltenvk)
      ICD="moltenvk"
      ;;
    --kosmickrisp)
      ICD="kosmickrisp"
      ;;
    *)
      EXTRA_ARGS+=("$arg")
      ;;
  esac
done

export ANDROID_EMU_VK_ICD="$ICD"
export ANDROID_EMU_VK_SELECT_ICD="$ICD"
export ANDROID_EMU_MEDIA_DECODER_VTB=1

# MoltenVK tuning for Apple M6 (parallel shader compilation, device-lost recovery, bounded memory)
export MVK_CONFIG_SHOULD_MAXIMIZE_CONCURRENT_COMPILATION=1
export MVK_CONFIG_RESUME_LOST_DEVICE=1
export MVK_CONFIG_USE_COMMAND_POOLING=0
export MVK_CONFIG_LOG_LEVEL=0

echo "[run-emu] AVD=$AVD_NAME ICD=$ANDROID_EMU_VK_SELECT_ICD DNS=$DNS_SERVERS HEADLESS_GRPC=$HEADLESS_GRPC"
echo "[run-emu] Log: $LOG_FILE"

# Use caffeinate -i to prevent macOS idle throttling / App Nap stalls while running
exec caffeinate -i emulator \
  -avd "$AVD_NAME" \
  -gpu host \
  -feature Vulkan \
  -feature -GuestUsesAngle \
  -feature -VulkanQueueSubmitWithCommands \
  -feature VulkanRobustness \
  -feature -VulkanAstcLdrEmulation \
  -dns-server "$DNS_SERVERS" \
  -no-snapshot \
  -no-boot-anim \
  -no-metrics \
  ${EXTRA_ARGS[@]+"${EXTRA_ARGS[@]}"} \
  2>&1 | tee "$LOG_FILE"
