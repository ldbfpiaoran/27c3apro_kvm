#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SDK="${ANDROID_HOME:-$HOME/Library/Android/sdk}"
ANDROID_JAR="$SDK/platforms/android-34/android.jar"
BUILD_TOOLS="${BUILD_TOOLS:-$SDK/build-tools/34.0.0}"
OUT="$ROOT/build/hid-input-forwarder"

rm -rf "$OUT"
mkdir -p "$OUT/classes" "$OUT/dex"

javac \
  -source 8 \
  -target 8 \
  -classpath "$ANDROID_JAR" \
  -d "$OUT/classes" \
  "$ROOT/tools/HidInputForwarder.java"

find "$OUT/classes" -name '*.class' -print0 | xargs -0 "$BUILD_TOOLS/d8" \
  --min-api 23 \
  --lib "$ANDROID_JAR" \
  --output "$OUT/dex"

(
  cd "$OUT/dex"
  zip -q "$OUT/HidInputForwarder.zip" classes.dex
)

ls -lh "$OUT/HidInputForwarder.zip"
