#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
NDK="${ANDROID_NDK_HOME:-/Users/cuijianxiong/Library/Android/sdk/ndk/27.2.12479018}"
CLANG="$NDK/toolchains/llvm/prebuilt/darwin-x86_64/bin/armv7a-linux-androideabi34-clang"
OUT_DIR="$ROOT/build/clienttest-pty-driver"

mkdir -p "$OUT_DIR"
"$CLANG" \
  -std=c11 \
  -fPIE \
  -pie \
  -Oz \
  -Wall \
  -Wextra \
  "$ROOT/tools/clienttest_pty_driver.c" \
  -o "$OUT_DIR/clienttest_pty_driver"

file "$OUT_DIR/clienttest_pty_driver"
