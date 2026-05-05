#!/usr/bin/env bash
set -euo pipefail

# 只读审计 TV 应用和运行进程；不禁用、不卸载。

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ADB="${ADB:-/Users/cuijianxiong/Library/Android/sdk/platform-tools/adb}"
STAMP="$(date +%Y%m%d-%H%M%S)"
OUT_DIR="${OUT_DIR:-$ROOT_DIR/analysis/tv-app-audit-$STAMP}"

mkdir -p "$OUT_DIR"

"$ADB" devices -l > "$OUT_DIR/adb-devices.txt"
"$ADB" get-state >/dev/null

"$ADB" shell pm list packages -f -U --show-versioncode > "$OUT_DIR/packages-f-u-version.txt"
"$ADB" shell pm list packages -s > "$OUT_DIR/packages-system.txt" || true
"$ADB" shell pm list packages -3 > "$OUT_DIR/packages-third-party.txt" || true
"$ADB" shell pm list packages -d > "$OUT_DIR/packages-disabled.txt" || true
"$ADB" shell cmd package list packages -f -U --show-versioncode > "$OUT_DIR/cmd-packages.txt" || true
"$ADB" shell dumpsys activity processes > "$OUT_DIR/activity-processes.txt" || true
"$ADB" shell dumpsys meminfo > "$OUT_DIR/meminfo.txt" || true
"$ADB" shell "/debug_ramdisk/magisk su -c 'top -b -n 1 -o PID,USER,RES,CPU%,ARGS 2>/dev/null | head -120'" > "$OUT_DIR/top.txt" || true

rg -i 'kid|kids|child|children|baby|edu|school|learn|cartoon|video|vod|mall|shop|ad|ads|recommend|game|music|tcl|ffalcon|lei|dong|ldd|thunder|雷|少儿|儿童' "$OUT_DIR/packages-f-u-version.txt" > "$OUT_DIR/candidate-packages.txt" || true

while IFS= read -r line; do
  pkg="${line##*=}"
  pkg="${pkg%% *}"
  [ -n "$pkg" ] || continue
  "$ADB" shell dumpsys package "$pkg" > "$OUT_DIR/dumpsys-$pkg.txt" 2>/dev/null || true
done < "$OUT_DIR/candidate-packages.txt"

echo "$OUT_DIR"
