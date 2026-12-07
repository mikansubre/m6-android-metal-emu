#!/usr/bin/env bash
set -euo pipefail

export JAVA_HOME="${JAVA_HOME:-/opt/homebrew/opt/openjdk@21/libexec/openjdk.jdk/Contents/Home}"
export ANDROID_SDK_ROOT="${ANDROID_SDK_ROOT:-$HOME/Library/Android/sdk}"
export ANDROID_HOME="$ANDROID_SDK_ROOT"

# Link Homebrew cmdline-tools into ANDROID_SDK_ROOT with a real latest/ dir so avdmanager resolves sdk_root cleanly (0 bytes extra)
if [ -d "/opt/homebrew/share/android-commandlinetools/cmdline-tools/latest" ]; then
  if [ -L "$ANDROID_SDK_ROOT/cmdline-tools/latest" ]; then
    rm -f "$ANDROID_SDK_ROOT/cmdline-tools/latest"
  fi
  mkdir -p "$ANDROID_SDK_ROOT/cmdline-tools/latest"
  ln -sfn "/opt/homebrew/share/android-commandlinetools/cmdline-tools/latest/bin" "$ANDROID_SDK_ROOT/cmdline-tools/latest/bin"
  ln -sfn "/opt/homebrew/share/android-commandlinetools/cmdline-tools/latest/lib" "$ANDROID_SDK_ROOT/cmdline-tools/latest/lib"
fi

export PATH="$JAVA_HOME/bin:$ANDROID_SDK_ROOT/cmdline-tools/latest/bin:$ANDROID_SDK_ROOT/platform-tools:$ANDROID_SDK_ROOT/emulator:$PATH"
export AVDMANAGER_OPTS="-Dcom.android.sdkmanager.toolsdir=$ANDROID_SDK_ROOT/cmdline-tools/latest"

AVD_NAME="${AVD_NAME:-gakumas_m6}"
SYS_IMG="${SYS_IMG:-system-images;android-36.1;google_apis_playstore;arm64-v8a}"
DEVICE_ID="${DEVICE_ID:-pixel_9}"
RAM_MB="${RAM_MB:-6144}"
CPU_CORES="${CPU_CORES:-6}"
DATA_SIZE="${DATA_SIZE:-20G}"
LCD_WIDTH="${LCD_WIDTH:-1080}"
LCD_HEIGHT="${LCD_HEIGHT:-2424}"
LCD_DENSITY="${LCD_DENSITY:-420}"

RECREATE=0
for arg in "$@"; do
  case "$arg" in
    --recreate)
      RECREATE=1
      ;;
    --fhd)
      LCD_WIDTH=1080
      LCD_HEIGHT=2424
      LCD_DENSITY=420
      ;;
    --wqhd)
      LCD_WIDTH=1440
      LCD_HEIGHT=3200
      LCD_DENSITY=560
      ;;
  esac
done

AVD_DIR="$HOME/.android/avd/${AVD_NAME}.avd"
CONFIG_INI="$AVD_DIR/config.ini"

if [ "$RECREATE" -eq 1 ] && [ -d "$AVD_DIR" ]; then
  echo "[setup-avd] Removing existing AVD: $AVD_NAME"
  avdmanager delete avd -n "$AVD_NAME"
fi

if [ ! -d "$AVD_DIR" ]; then
  echo "[setup-avd] Creating AVD '$AVD_NAME' ($SYS_IMG, device=$DEVICE_ID)..."
  echo "no" | avdmanager create avd \
    -n "$AVD_NAME" \
    -k "$SYS_IMG" \
    -d "$DEVICE_ID"
else
  echo "[setup-avd] AVD '$AVD_NAME' already exists; updating $CONFIG_INI"
fi

upsert_kv() {
  local key="$1"
  local val="$2"
  local file="$3"
  if grep -q "^${key}=" "$file"; then
    sed -i '' "s|^${key}=.*|${key}=${val}|" "$file"
  else
    printf '%s=%s\n' "$key" "$val" >> "$file"
  fi
}

# Apple M6 (2 Super + 4 Performance + 6 Efficiency, 16GB RAM) tuned profile
upsert_kv "PlayStore.enabled" "yes" "$CONFIG_INI"
upsert_kv "hw.cpu.ncore" "$CPU_CORES" "$CONFIG_INI"
upsert_kv "hw.ramSize" "$RAM_MB" "$CONFIG_INI"
upsert_kv "vm.heapSize" "768" "$CONFIG_INI"
upsert_kv "disk.dataPartition.size" "$DATA_SIZE" "$CONFIG_INI"
upsert_kv "hw.lcd.width" "$LCD_WIDTH" "$CONFIG_INI"
upsert_kv "hw.lcd.height" "$LCD_HEIGHT" "$CONFIG_INI"
upsert_kv "hw.lcd.density" "$LCD_DENSITY" "$CONFIG_INI"
upsert_kv "hw.gpu.enabled" "yes" "$CONFIG_INI"
upsert_kv "hw.gpu.mode" "host" "$CONFIG_INI"
upsert_kv "hw.keyboard" "yes" "$CONFIG_INI"
upsert_kv "hw.audioInput" "yes" "$CONFIG_INI"
upsert_kv "hw.camera.back" "none" "$CONFIG_INI"
upsert_kv "hw.camera.front" "none" "$CONFIG_INI"
upsert_kv "showDeviceFrame" "no" "$CONFIG_INI"
upsert_kv "skin.dynamic" "no" "$CONFIG_INI"
upsert_kv "fastboot.forceColdBoot" "yes" "$CONFIG_INI"
upsert_kv "fastboot.forceFastBoot" "no" "$CONFIG_INI"

# Sync user-level advancedFeatures.ini:
# - VulkanQueueSubmitWithCommands = off prevents on_vkQueueFlushCommandsGOOGLE stale-buffer SIGSEGV
# - VulkanRobustness = on guards against null/OOB descriptor accesses
# - GuestUsesAngle = off prevents background ANGLE VkDevice storms
ADV_FEATURES="$HOME/.android/advancedFeatures.ini"
mkdir -p "$HOME/.android"
cat > "$ADV_FEATURES" <<'EOF'
Vulkan = on
GLDirectMem = on
GuestUsesAngle = off
VirtioSndCard = on
VulkanNullOptionalStrings = on
VulkanIgnoredHandles = on
VulkanShaderFloat16Int8 = on
VulkanQueueSubmitWithCommands = off
VulkanRobustness = on
VulkanAstcLdrEmulation = off
NativeTextureDecompression = on
EOF
echo "[setup-avd] Wrote $ADV_FEATURES"

# Disable macOS App Nap for emulator binaries so backgrounding/Safari won't stall RenderThread or audio
defaults write com.android.emulator NSAppSleepDisabled -bool YES 2>/dev/null || true

echo "[setup-avd] Done. Config summary:"
grep -E "^(PlayStore\.enabled|image\.sysdir\.1|hw\.cpu\.ncore|hw\.ramSize|vm\.heapSize|disk\.dataPartition\.size|hw\.lcd\.(width|height|density)|hw\.gpu\.|showDeviceFrame|fastboot\.)" "$CONFIG_INI"
