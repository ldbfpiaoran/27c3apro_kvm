#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SDK="${ANDROID_HOME:-$HOME/Library/Android/sdk}"
OUT="$ROOT/build/native-hid-bridge"
SRC="$ROOT/tools/native_hid_bridge.cpp"
API="${ANDROID_API:-23}"
ABI="${ANDROID_ABI:-armeabi-v7a}"

find_ndk() {
  if [[ -n "${ANDROID_NDK_HOME:-}" && -d "$ANDROID_NDK_HOME" ]]; then
    printf '%s\n' "$ANDROID_NDK_HOME"
    return
  fi
  if [[ -n "${ANDROID_NDK_ROOT:-}" && -d "$ANDROID_NDK_ROOT" ]]; then
    printf '%s\n' "$ANDROID_NDK_ROOT"
    return
  fi
  if [[ -d "$SDK/ndk" ]]; then
    find "$SDK/ndk" -mindepth 1 -maxdepth 1 -type d | sort -V | tail -1
    return
  fi
}

NDK="$(find_ndk || true)"
if [[ -z "$NDK" ]]; then
  cat >&2 <<EOF
Android NDK not found.
Install NDK, then rerun:
  export ANDROID_NDK_HOME=/path/to/android-ndk
  $0
EOF
  exit 1
fi

HOST_TAG=""
case "$(uname -s)-$(uname -m)" in
  Darwin-arm64) HOST_TAG="darwin-x86_64" ;;
  Darwin-*) HOST_TAG="darwin-x86_64" ;;
  Linux-x86_64) HOST_TAG="linux-x86_64" ;;
  *) echo "unsupported host: $(uname -s)-$(uname -m)" >&2; exit 1 ;;
esac

TOOLCHAIN="$NDK/toolchains/llvm/prebuilt/$HOST_TAG/bin"
case "$ABI" in
  armeabi-v7a)
    CXX="$TOOLCHAIN/armv7a-linux-androideabi${API}-clang++"
    OUT_FILE="$OUT/native_hid_bridge-armeabi-v7a"
    ;;
  arm64-v8a)
    CXX="$TOOLCHAIN/aarch64-linux-android${API}-clang++"
    OUT_FILE="$OUT/native_hid_bridge-arm64-v8a"
    ;;
  *)
    echo "unsupported ANDROID_ABI=$ABI" >&2
    exit 1
    ;;
esac

if [[ ! -x "$CXX" ]]; then
  echo "compiler not found: $CXX" >&2
  exit 1
fi

mkdir -p "$OUT"
"$CXX" \
  -std=c++17 \
  -O2 \
  -fPIE \
  -pie \
  -static-libstdc++ \
  -Wall \
  -Wextra \
  -Werror \
  "$SRC" \
  -o "$OUT_FILE"

ls -lh "$OUT_FILE"
