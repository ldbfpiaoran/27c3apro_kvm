#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
NDK="${ANDROID_NDK_HOME:-/Users/cuijianxiong/Library/Android/sdk/ndk/27.2.12479018}"
CLANG="$NDK/toolchains/llvm/prebuilt/darwin-x86_64/bin/armv7a-linux-androideabi34-clang++"
OUT_DIR="$ROOT/build/native-source-usb-probe"

mkdir -p "$OUT_DIR"
"$CLANG" \
  -std=c++17 \
  -fPIE \
  -pie \
  -nostdlib++ \
  -Oz \
  -Wall \
  -Wextra \
  "$ROOT/tools/native_source_usb_probe.cpp" \
  -ldl \
  -o "$OUT_DIR/native_source_usb_probe"

file "$OUT_DIR/native_source_usb_probe"
