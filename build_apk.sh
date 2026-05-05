#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
SDK="${ANDROID_HOME:-$HOME/Library/Android/sdk}"
ANDROID_JAR="$SDK/platforms/android-34/android.jar"
BUILD_TOOLS="$SDK/build-tools/34.0.0"
OUT="$ROOT/build"
SRC="$ROOT/app/src/main"
PACKAGE_APK="$OUT/TclUsbAdbHelper-unsigned.apk"
ALIGNED_APK="$OUT/TclUsbAdbHelper-aligned.apk"
FINAL_APK="$OUT/TclUsbAdbHelper.apk"
KEYSTORE="$ROOT/tools/debug.keystore"

rm -rf "$OUT"
mkdir -p "$OUT/classes" "$OUT/dex" "$(dirname "$KEYSTORE")"

javac \
  -source 8 \
  -target 8 \
  -classpath "$ANDROID_JAR" \
  -d "$OUT/classes" \
  "$SRC"/java/com/codex/tclusbadbhelper/*.java

find "$OUT/classes" -name '*.class' -print0 | xargs -0 "$BUILD_TOOLS/d8" \
  --min-api 23 \
  --lib "$ANDROID_JAR" \
  --output "$OUT/dex"

"$BUILD_TOOLS/aapt" package \
  -f \
  -M "$SRC/AndroidManifest.xml" \
  -S "$SRC/res" \
  -I "$ANDROID_JAR" \
  -F "$PACKAGE_APK"

(
  cd "$OUT/dex"
  zip -q -u "$PACKAGE_APK" classes.dex
)

"$BUILD_TOOLS/zipalign" -f 4 "$PACKAGE_APK" "$ALIGNED_APK"

if [ ! -f "$KEYSTORE" ]; then
  keytool -genkeypair \
    -keystore "$KEYSTORE" \
    -storepass android \
    -keypass android \
    -alias androiddebugkey \
    -keyalg RSA \
    -keysize 2048 \
    -validity 10000 \
    -dname "CN=Android Debug,O=Android,C=US" \
    >/dev/null
fi

"$BUILD_TOOLS/apksigner" sign \
  --ks "$KEYSTORE" \
  --ks-pass pass:android \
  --key-pass pass:android \
  --out "$FINAL_APK" \
  "$ALIGNED_APK"

"$BUILD_TOOLS/apksigner" verify "$FINAL_APK"
ls -lh "$FINAL_APK"
