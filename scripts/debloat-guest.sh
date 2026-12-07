#!/usr/bin/env bash
set -euo pipefail

export ANDROID_SDK_ROOT="${ANDROID_SDK_ROOT:-$HOME/Library/Android/sdk}"
export PATH="$ANDROID_SDK_ROOT/platform-tools:$PATH"

# Disable heavy unused preinstalled apps for user 0 (reversible via `pm enable`),
# while keeping Google Play Store, Play Services, WebView, and Gboard intact.
PACKAGES=(
  com.google.android.apps.restore
  com.google.android.marvin.talkback
  com.google.android.apps.messaging
  com.google.android.gm
  com.google.android.youtube
  com.google.android.apps.photos
  com.google.android.apps.maps
  com.google.android.apps.docs
  com.google.android.videos
  com.google.android.apps.youtube.music
  com.google.android.calendar
  com.google.android.contacts
  com.google.android.dialer
  com.google.android.googlequicksearchbox
  com.google.android.apps.wellbeing
  com.google.android.apps.safetyhub
  com.google.android.settings.intelligence
  # Phase 2 extra debloat (caught via dumpsys meminfo)
  com.google.android.as
  com.google.android.as.oss
  com.google.android.projection.gearhead
  com.android.chrome
  com.google.android.deskclock
  com.google.android.apps.wallpaper
  com.google.android.partnersetup
  com.android.traceur
  com.android.devicediagnostics
  com.android.imsserviceentitlement
  com.android.providers.calendar
)

echo "[debloat-guest] Disabling unused background apps for user 0..."
DISABLED=0
for pkg in "${PACKAGES[@]}"; do
  if adb shell pm path "$pkg" >/dev/null 2>&1; then
    if adb shell pm disable-user --user 0 "$pkg" >/dev/null 2>&1; then
      echo "  disabled: $pkg"
      DISABLED=$((DISABLED + 1))
    fi
  fi
done
echo "[debloat-guest] Disabled/confirmed $DISABLED packages."
echo "[debloat-guest] Guest memory after debloat:"
adb shell free -m
