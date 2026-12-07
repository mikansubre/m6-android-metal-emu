#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="GakuMas M6"
DEST_DIR="${APP_DEST_DIR:-/Applications}"
if [ ! -w "$DEST_DIR" ]; then
  DEST_DIR="$HOME/Applications"
  mkdir -p "$DEST_DIR"
fi
APP_BUNDLE="$DEST_DIR/${APP_NAME}.app"

echo "[install-app] Building GakuMasMetalUI..."
"$ROOT_DIR/metal-ui/build.sh"

echo "[install-app] Generating AppIcon.icns..."
ICONSET_DIR="$(mktemp -d)/AppIcon.iconset"
mkdir -p "$ICONSET_DIR"
swift - "$ICONSET_DIR" <<'SWIFT'
import Cocoa
import CoreGraphics

let outDir = CommandLine.arguments[1]
let sizes: [(Int, String)] = [
    (16, "icon_16x16.png"), (32, "icon_16x16@2x.png"),
    (32, "icon_32x32.png"), (64, "icon_32x32@2x.png"),
    (128, "icon_128x128.png"), (256, "icon_128x128@2x.png"),
    (256, "icon_256x256.png"), (512, "icon_256x256@2x.png"),
    (512, "icon_512x512.png"), (1024, "icon_512x512@2x.png"),
]

for (px, name) in sizes {
    let s = CGFloat(px)
    guard let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
    ) else { continue }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let ctx = NSGraphicsContext.current!.cgContext

    // Squircle rounded background
    let pad = s * 0.08
    let rect = CGRect(x: pad, y: pad, width: s - pad * 2, height: s - pad * 2)
    let radius = s * 0.22
    let path = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
    ctx.saveGState()
    ctx.addPath(path)
    ctx.clip()

    // Sleek dark obsidian -> warm coral/orange gradient (M6 + GakuMas vibe)
    let cs = CGColorSpaceCreateDeviceRGB()
    let colors = [
        CGColor(red: 0.11, green: 0.12, blue: 0.18, alpha: 1.0),
        CGColor(red: 0.22, green: 0.14, blue: 0.28, alpha: 1.0),
        CGColor(red: 0.95, green: 0.42, blue: 0.20, alpha: 1.0)
    ] as CFArray
    if let grad = CGGradient(colorsSpace: cs, colors: colors, locations: [0.0, 0.58, 1.0]) {
        ctx.drawLinearGradient(grad, start: CGPoint(x: 0, y: s), end: CGPoint(x: s, y: 0), options: [])
    }

    // Subtle glass highlight
    ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.08))
    ctx.fillEllipse(in: CGRect(x: -s * 0.1, y: s * 0.52, width: s * 1.2, height: s * 0.7))
    ctx.restoreGState()

    // Border stroke
    ctx.addPath(path)
    ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.22))
    ctx.setLineWidth(max(1.0, s * 0.015))
    ctx.strokePath()

    // Crisp "M6" + subtle badge text
    let titleAttrs: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: s * 0.36, weight: .heavy),
        .foregroundColor: NSColor.white
    ]
    let title = NSString(string: "M6")
    let tSize = title.size(withAttributes: titleAttrs)
    title.draw(at: NSPoint(x: (s - tSize.width) / 2, y: s * 0.42), withAttributes: titleAttrs)

    let subAttrs: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: s * 0.13, weight: .semibold),
        .foregroundColor: NSColor(white: 1.0, alpha: 0.9)
    ]
    let sub = NSString(string: "METAL EMU")
    let sSize = sub.size(withAttributes: subAttrs)
    sub.draw(at: NSPoint(x: (s - sSize.width) / 2, y: s * 0.22), withAttributes: subAttrs)

    NSGraphicsContext.restoreGraphicsState()
    if let png = rep.representation(using: .png, properties: [:]) {
        try? png.write(to: URL(fileURLWithPath: "\(outDir)/\(name)"))
    }
}
SWIFT

echo "[install-app] Assembling $APP_BUNDLE..."
rm -rf "$APP_BUNDLE"
mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources"

iconutil -c icns "$ICONSET_DIR" -o "$APP_BUNDLE/Contents/Resources/AppIcon.icns"
rm -rf "$(dirname "$ICONSET_DIR")"

cp "$ROOT_DIR/metal-ui/GakuMasMetalUI" "$APP_BUNDLE/Contents/MacOS/GakuMasMetalUI"
chmod +x "$APP_BUNDLE/Contents/MacOS/GakuMasMetalUI"

cat > "$APP_BUNDLE/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key>
  <string>ja</string>
  <key>CFBundleExecutable</key>
  <string>GakuMasLauncher</string>
  <key>CFBundleIconFile</key>
  <string>AppIcon</string>
  <key>CFBundleIdentifier</key>
  <string>local.m6-android-metal-emu.app</string>
  <key>CFBundleInfoDictionaryVersion</key>
  <string>6.0</string>
  <key>CFBundleName</key>
  <string>GakuMas M6</string>
  <key>CFBundleDisplayName</key>
  <string>GakuMas M6</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleShortVersionString</key>
  <string>1.0</string>
  <key>CFBundleVersion</key>
  <string>1</string>
  <key>LSMinimumSystemVersion</key>
  <string>15.0</string>
  <key>NSHighResolutionCapable</key>
  <true/>
  <key>NSAppSleepDisabled</key>
  <true/>
  <key>NSMicrophoneUsageDescription</key>
  <string>Android Emulator audio device initialization.</string>
</dict>
</plist>
PLIST

cat > "$APP_BUNDLE/Contents/MacOS/GakuMasLauncher" <<LAUNCHER
#!/usr/bin/env bash
set -euo pipefail

APP_MACOS_DIR="\$(cd "\$(dirname "\$0")" && pwd)"
export HOME="\${HOME:-/Users/$(id -un)}"
export ANDROID_SDK_ROOT="\$HOME/Library/Android/sdk"
export ANDROID_HOME="\$ANDROID_SDK_ROOT"
export PATH="/opt/homebrew/bin:\$ANDROID_SDK_ROOT/platform-tools:\$ANDROID_SDK_ROOT/emulator:/usr/bin:/bin:/usr/sbin:/sbin"

AVD_NAME="\${AVD_NAME:-gakumas_m6}"
GRPC_PORT="\${EMU_GRPC_PORT:-8554}"
ICD="\${ANDROID_EMU_VK_SELECT_ICD:-moltenvk}"
DNS_SERVERS="\${EMU_DNS_SERVERS:-1.1.1.1,8.8.8.8}"
LOG_DIR="\$HOME/Library/Logs/GakuMasM6"
LOG_FILE="\$LOG_DIR/emu-latest.log"
mkdir -p "\$LOG_DIR"

export ANDROID_EMU_VK_ICD="\$ICD"
export ANDROID_EMU_VK_SELECT_ICD="\$ICD"
export ANDROID_EMU_MEDIA_DECODER_VTB=1
export MVK_CONFIG_SHOULD_MAXIMIZE_CONCURRENT_COMPILATION=1
export MVK_CONFIG_RESUME_LOST_DEVICE=1
export MVK_CONFIG_USE_COMMAND_POOLING=0
export MVK_CONFIG_LOG_LEVEL=0

# If GakuMasMetalUI is already running, just bring it to front
if pgrep -x GakuMasMetalUI >/dev/null 2>&1; then
  osascript -e 'tell application "GakuMas M6" to activate' >/dev/null 2>&1 || true
  exit 0
fi

STARTED_EMU=0
EMU_PID=""

if ! nc -z 127.0.0.1 "\$GRPC_PORT" >/dev/null 2>&1; then
  caffeinate -i emulator \\
    -avd "\$AVD_NAME" \\
    -gpu host \\
    -no-window \\
    -allow-host-audio \\
    -grpc "\$GRPC_PORT" \\
    -feature Vulkan \\
    -feature -GuestUsesAngle \\
    -feature -VulkanQueueSubmitWithCommands \\
    -feature VulkanRobustness \\
    -feature -VulkanAstcLdrEmulation \\
    -dns-server "\$DNS_SERVERS" \\
    -no-snapshot \\
    -no-boot-anim \\
    -no-metrics \\
    >"\$LOG_FILE" 2>&1 &
  EMU_PID=\$!
  STARTED_EMU=1

  for _ in \$(seq 1 80); do
    if nc -z 127.0.0.1 "\$GRPC_PORT" >/dev/null 2>&1; then
      break
    fi
    sleep 0.25
  done
fi

cleanup() {
  if [ "\$STARTED_EMU" -eq 1 ]; then
    adb emu kill >/dev/null 2>&1 || true
    [ -n "\$EMU_PID" ] && kill "\$EMU_PID" >/dev/null 2>&1 || true
  fi
}
trap cleanup EXIT INT TERM

"\$APP_MACOS_DIR/GakuMasMetalUI" --host 127.0.0.1 --port "\$GRPC_PORT"
LAUNCHER

chmod +x "$APP_BUNDLE/Contents/MacOS/GakuMasLauncher"

echo "[install-app] Code-signing (ad-hoc) $APP_BUNDLE..."
codesign --force --deep --sign - "$APP_BUNDLE"
touch "$APP_BUNDLE"

echo "[install-app] Installed: $APP_BUNDLE"
ls -la "$APP_BUNDLE/Contents" "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources"
