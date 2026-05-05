#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SDK="${ANDROID_HOME:-/Users/cuijianxiong/Library/Android/sdk}"
BT="${ANDROID_BUILD_TOOLS:-$SDK/build-tools/34.0.0}"
ANDROID_JAR="${ANDROID_JAR:-$SDK/platforms/android-34/android.jar}"
SRC="$ROOT_DIR/tools/usb-restore-apk"
OUT_DIR="$ROOT_DIR/build/usb-restore-apk"
UNSIGNED="$OUT_DIR/CodexUsbRestore-unsigned.apk"
ALIGNED="$OUT_DIR/CodexUsbRestore-aligned.apk"
SIGNED="$OUT_DIR/CodexUsbRestore.apk"
KEYSTORE="$ROOT_DIR/tools/debug.keystore"

rm -rf "$OUT_DIR"
mkdir -p "$OUT_DIR/classes" "$OUT_DIR/dex"

if [ ! -f "$KEYSTORE" ]; then
  keytool -genkeypair \
    -keystore "$KEYSTORE" \
    -storepass android \
    -keypass android \
    -alias androiddebugkey \
    -keyalg RSA \
    -keysize 2048 \
    -validity 10000 \
    -dname "CN=Android Debug,O=Android,C=US" >/dev/null
fi

"$BT/aapt2" compile --dir "$SRC/res" -o "$OUT_DIR/res.zip"
"$BT/aapt2" link \
  -I "$ANDROID_JAR" \
  --manifest "$SRC/AndroidManifest.xml" \
  "$OUT_DIR/res.zip" \
  -o "$UNSIGNED"

javac -source 8 -target 8 \
  -bootclasspath "$ANDROID_JAR" \
  -d "$OUT_DIR/classes" \
  "$SRC/src/com/codex/usbrestore/MainActivity.java"

find "$OUT_DIR/classes" -name '*.class' -print0 | xargs -0 "$BT/d8" \
  --min-api 23 \
  --lib "$ANDROID_JAR" \
  --output "$OUT_DIR/dex"

(
  cd "$OUT_DIR/dex"
  zip -q "$UNSIGNED" classes.dex
)

"$BT/zipalign" -f 4 "$UNSIGNED" "$ALIGNED"
"$BT/apksigner" sign \
  --ks "$KEYSTORE" \
  --ks-key-alias androiddebugkey \
  --ks-pass pass:android \
  --key-pass pass:android \
  --out "$SIGNED" \
  "$ALIGNED"

"$BT/apksigner" verify "$SIGNED"
echo "$SIGNED"
