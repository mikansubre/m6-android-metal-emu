#!/usr/bin/env bash
set -euo pipefail

DIR="$(cd "$(dirname "$0")" && pwd)"
NGHTTP2_PREFIX="$(brew --prefix libnghttp2)"

echo "[build] Compiling grpc_client.c..."
clang -O3 -arch arm64 -Wall -Wextra \
  -I"$NGHTTP2_PREFIX/include" \
  -c "$DIR/grpc_client.c" \
  -o "$DIR/grpc_client.o"

echo "[build] Compiling GakuMasMetalUI (Swift + Metal)..."
swiftc -O -target arm64-apple-macosx27.0 \
  -import-objc-header "$DIR/grpc_client.h" \
  "$DIR/main.swift" \
  "$DIR/grpc_client.o" \
  -L"$NGHTTP2_PREFIX/lib" -lnghttp2 \
  -Xlinker -rpath -Xlinker "$NGHTTP2_PREFIX/lib" \
  -framework Cocoa -framework Metal -framework MetalKit -framework QuartzCore \
  -o "$DIR/GakuMasMetalUI"

rm -f "$DIR/grpc_client.o"
ls -lh "$DIR/GakuMasMetalUI"
echo "[build] Success: $DIR/GakuMasMetalUI"
