#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
export ANDROID_SDK_ROOT="${ANDROID_SDK_ROOT:-$HOME/Library/Android/sdk}"
export PATH="$ANDROID_SDK_ROOT/platform-tools:$PATH"
LOG_FILE="$ROOT_DIR/logs/emu-latest.log"
AVD_NAME="${AVD_NAME:-gakumas_m6}"

echo "=== 1. Waiting for ADB device & boot completion ==="
adb wait-for-device
for i in $(seq 1 90); do
  BOOTED="$(adb shell getprop sys.boot_completed 2>/dev/null | tr -d '\r')"
  if [ "$BOOTED" = "1" ]; then
    echo "Boot completed (check #$i)"
    break
  fi
  sleep 2
done

echo ""
echo "=== 2. Host Emulator Log (KosmicKrisp / Vulkan / gfxstream) ==="
if [ -f "$LOG_FILE" ]; then
  grep -iE "kosmic|vulkan|icd|vk|metal|apple m|gfxstream|angle|renderer|molten|error|fail" "$LOG_FILE" | head -n 60 || true
else
  echo "No log file at $LOG_FILE"
fi

echo ""
echo "=== 3. Guest Android Graphics & Vulkan Properties ==="
adb shell '
echo "SDK: $(getprop ro.build.version.sdk) ($(getprop ro.build.version.release))"
echo "ABI: $(getprop ro.product.cpu.abi)"
echo "Page size: $(getconf PAGESIZE 2>/dev/null || echo unknown)"
echo "ro.hardware.vulkan: $(getprop ro.hardware.vulkan)"
echo "ro.hardware.egl: $(getprop ro.hardware.egl)"
echo "debug.hwui.renderer: $(getprop debug.hwui.renderer)"
echo "ro.kernel.qemu.gles: $(getprop ro.kernel.qemu.gles)"
echo "--- Vulkan features ---"
pm list features | grep -i vulkan
'

echo ""
echo "=== 4. Guest Vulkan Device Info (cmd gpu vkjson) ==="
adb shell 'cmd gpu vkjson' 2>/dev/null | python3 -c '
import json, sys
raw = sys.stdin.read().strip()
if not raw:
    print("No vkjson output")
    sys.exit(0)
data = json.loads(raw)
devs = data.get("devices", [])
print(f"Device count: {len(devs)}")
for idx, d in enumerate(devs):
    p = d.get("properties", {})
    v = int(p.get("apiVersion", 0))
    maj = (v >> 22) & 0x7f
    min_ = (v >> 12) & 0x3ff
    pat = v & 0xfff
    exts = [e.get("extensionName") for e in d.get("extensions", [])]
    print(f"Device[{idx}]: {p.get('deviceName')} | API {maj}.{min_}.{pat} | driverVersion={p.get('driverVersion')} | vendorID=0x{int(p.get('vendorID',0)):x} | extensions={len(exts)}")
    # Check key game extensions
    interesting = [e for e in exts if any(k in e for k in ["dynamic_rendering", "synchronization2", "timeline_semaphore", "descriptor_indexing", "ASTC", "swapchain", "external_memory"])]
    print("  Key extensions:", ", ".join(interesting[:15]))
' || adb shell 'cmd gpu vkjson' | head -n 40

echo ""
echo "=== 5. Guest SurfaceFlinger Renderer ==="
adb shell dumpsys SurfaceFlinger | grep -iE "GLES:|Vulkan|Skia|RenderEngine|HWComposer" | head -n 20 || true

echo ""
echo "=== 6. Host Process Resource Footprint (QEMU / Emulator) ==="
ps -axo pid,ppid,%cpu,%mem,rss,vsz,comm | grep -iE "qemu|emulator" | grep -v grep || true
QEMU_PID="$(pgrep -f "qemu-system-aarch64" | head -n 1 || true)"
if [ -n "$QEMU_PID" ]; then
  echo "--- vmmap / footprint summary for PID $QEMU_PID ---"
  footprint "$QEMU_PID" 2>/dev/null | head -n 25 || true
fi

echo ""
echo "=== 7. Disk Usage ==="
du -sh "$HOME/Library/Android/sdk" "$HOME/.android/avd/${AVD_NAME}.avd" 2>/dev/null || true
df -h /
