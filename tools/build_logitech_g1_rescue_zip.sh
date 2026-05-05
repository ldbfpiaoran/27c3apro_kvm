#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SRC="$ROOT_DIR/tools/magisk-rescue-logitech-g1"
OUT_DIR="$ROOT_DIR/build/rescue"
OUT="$OUT_DIR/codex-logitech-g1-rescue.zip"

mkdir -p "$OUT_DIR"
chmod 755 "$SRC/customize.sh" "$SRC/service.sh"
(
  cd "$SRC"
  zip -qr "$OUT" module.prop customize.sh service.sh
)
echo "$OUT"
