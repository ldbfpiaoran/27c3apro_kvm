#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SDK="${ANDROID_HOME:-/Users/cuijianxiong/Library/Android/sdk}"
BT="$SDK/build-tools/34.0.0"
ANDROID_JAR="$SDK/platforms/android-34/android.jar"
SRC="$ROOT_DIR/tools/rescue-apk"
OUT_DIR="$ROOT_DIR/build/usb-rescue-apk"
UNSIGNED="$OUT_DIR/CodexUsbRescue-unsigned.apk"
ALIGNED="$OUT_DIR/CodexUsbRescue-aligned.apk"
SIGNED="$OUT_DIR/CodexUsbRescue.apk"
PAYLOAD_DIR="$ROOT_DIR/build/logitech-g1-service"

rm -rf "$OUT_DIR"
mkdir -p "$OUT_DIR/classes" "$OUT_DIR/dex"

BUILD_ONLY=1 "$ROOT_DIR/tools/install_logitech_g1_service.sh" >/dev/null

"$BT/aapt2" link \
  -I "$ANDROID_JAR" \
  --manifest "$SRC/AndroidManifest.xml" \
  -o "$UNSIGNED"

javac -source 8 -target 8 \
  -bootclasspath "$ANDROID_JAR" \
  -d "$OUT_DIR/classes" \
  "$SRC/src/com/codex/logitechrescue/MainActivity.java"

find "$OUT_DIR/classes" -name '*.class' -print0 | xargs -0 "$BT/d8" \
  --min-api 23 \
  --lib "$ANDROID_JAR" \
  --output "$OUT_DIR/dex"
(
  cd "$OUT_DIR/dex"
  zip -q "$UNSIGNED" classes.dex
)

mkdir -p "$OUT_DIR/apk-assets/assets"
cp "$PAYLOAD_DIR/99-codex-logitech-g1.sh" "$OUT_DIR/apk-assets/assets/99-codex-logitech-g1.sh"
cp "$PAYLOAD_DIR/restore-logitech-g1-stock.sh" "$OUT_DIR/apk-assets/assets/restore-logitech-g1-stock.sh"
cp "$PAYLOAD_DIR/mouse.bin" "$OUT_DIR/apk-assets/assets/mouse.bin"
cp "$PAYLOAD_DIR/keyboard.bin" "$OUT_DIR/apk-assets/assets/keyboard.bin"
cp "$PAYLOAD_DIR/hidpp.bin" "$OUT_DIR/apk-assets/assets/hidpp.bin"
cp "$PAYLOAD_DIR/codex_hidpp_replay.tsv" "$OUT_DIR/apk-assets/assets/codex_hidpp_replay.tsv"
cp "$PAYLOAD_DIR/HidppReplayEmulator.zip" "$OUT_DIR/apk-assets/assets/HidppReplayEmulator.zip"
cp "$PAYLOAD_DIR/HidInputForwarder.zip" "$OUT_DIR/apk-assets/assets/HidInputForwarder.zip"
cp "$PAYLOAD_DIR/native_hid_bridge-arm64-v8a" "$OUT_DIR/apk-assets/assets/native_hid_bridge-arm64-v8a"
cp "$PAYLOAD_DIR/native_hid_bridge-armeabi-v7a" "$OUT_DIR/apk-assets/assets/native_hid_bridge-armeabi-v7a"
(
  cd "$OUT_DIR/apk-assets"
  zip -q -r "$UNSIGNED" assets
)

"$BT/zipalign" -f 4 "$UNSIGNED" "$ALIGNED"
"$BT/apksigner" sign \
  --ks "$ROOT_DIR/tools/debug.keystore" \
  --ks-key-alias androiddebugkey \
  --ks-pass pass:android \
  --key-pass pass:android \
  --out "$SIGNED" \
  "$ALIGNED"

"$BT/apksigner" verify "$SIGNED"
echo "$SIGNED"
