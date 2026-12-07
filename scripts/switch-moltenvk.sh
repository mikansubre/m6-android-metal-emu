#!/usr/bin/env bash
set -euo pipefail

ANDROID_SDK_ROOT="${ANDROID_SDK_ROOT:-$HOME/Library/Android/sdk}"
VK_DIR="$ANDROID_SDK_ROOT/emulator/lib64/vulkan"
ICD_JSON="$VK_DIR/MoltenVK_icd.json"
ICD_ORIG="${ICD_JSON}.orig"
MVK_LIB="$VK_DIR/libMoltenVK.dylib"
MVK_ORIG="${MVK_LIB}.orig"
BREW_LIB="/opt/homebrew/opt/molten-vk/lib/libMoltenVK.dylib"

# Restore ICD JSON if previously modified
if [ -f "$ICD_ORIG" ]; then
  cp "$ICD_ORIG" "$ICD_JSON"
fi

# Back up original bundled libMoltenVK.dylib once
if [ ! -f "$MVK_ORIG" ] && [ -f "$MVK_LIB" ] && [ ! -L "$MVK_LIB" ]; then
  mv "$MVK_LIB" "$MVK_ORIG"
  cp "$MVK_ORIG" "$MVK_LIB"
fi

case "${1:---status}" in
  --homebrew)
    if [ ! -f "$BREW_LIB" ]; then
      echo "Error: $BREW_LIB not found. Run: brew install molten-vk" >&2
      exit 1
    fi
    ln -sfn "$BREW_LIB" "$MVK_LIB"
    echo "[switch-moltenvk] Linked $MVK_LIB -> $BREW_LIB"
    ;;
  --bundled)
    rm -f "$MVK_LIB"
    cp "$MVK_ORIG" "$MVK_LIB"
    echo "[switch-moltenvk] Restored bundled $MVK_LIB"
    ;;
  --status)
    ls -lh "$MVK_LIB" "$MVK_ORIG" 2>/dev/null || true
    ;;
  *)
    echo "Usage: $0 [--homebrew|--bundled|--status]" >&2
    exit 1
    ;;
esac
