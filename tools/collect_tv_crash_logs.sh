#!/usr/bin/env bash
set -euo pipefail

# 采集当前 TV 崩溃/重启相关证据；只读，不修改设备状态。

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ADB="${ADB:-/Users/cuijianxiong/Library/Android/sdk/platform-tools/adb}"
STAMP="$(date +%Y%m%d-%H%M%S)"
OUT_DIR="${OUT_DIR:-$ROOT_DIR/analysis/tv-crash-logs-$STAMP}"

mkdir -p "$OUT_DIR"

"$ADB" devices -l > "$OUT_DIR/adb-devices.txt"
"$ADB" get-state >/dev/null

"$ADB" shell 'date; cat /proc/uptime; getprop ro.boot.bootreason; getprop sys.boot.reason; getprop sys.boot.reason.last; getprop sys.usb.config; getprop sys.usb.state' > "$OUT_DIR/boot-summary-raw.txt" || true
"$ADB" shell getprop > "$OUT_DIR/getprop.txt" || true
"$ADB" shell logcat -b all -d -v threadtime > "$OUT_DIR/logcat-all.txt" || true
"$ADB" shell dmesg > "$OUT_DIR/dmesg-current.txt" || true
"$ADB" shell dumpsys dropbox > "$OUT_DIR/dropbox.txt" || true
"$ADB" shell dumpsys usb > "$OUT_DIR/dumpsys-usb.txt" || true
"$ADB" shell dumpsys input > "$OUT_DIR/dumpsys-input.txt" || true

"$ADB" shell "/debug_ramdisk/magisk su -c '
set +e
echo date=$(date)
echo uptime=$(cat /proc/uptime)
echo ro.boot.bootreason=$(getprop ro.boot.bootreason)
echo sys.boot.reason=$(getprop sys.boot.reason)
echo sys.boot.reason.last=$(getprop sys.boot.reason.last)
echo sys.usb.config=$(getprop sys.usb.config)
echo sys.usb.state=$(getprop sys.usb.state)
echo g1_idVendor=$(cat /config/usb_gadget/g1/idVendor 2>/dev/null)
echo g1_idProduct=$(cat /config/usb_gadget/g1/idProduct 2>/dev/null)
echo g1_product=$(cat /config/usb_gadget/g1/strings/0x409/product 2>/dev/null)
echo g1_udc=$(cat /config/usb_gadget/g1/UDC 2>/dev/null)
echo codex_stage=$(cat /data/local/tmp/codex_logitech_g1_state/stage 2>/dev/null)
echo service_stage=$(cat /data/adb/codex-logitech-g1/state/stage 2>/dev/null)
echo crash_logger_stage=$(cat /data/adb/codex-crash-logger/current/stage 2>/dev/null)
'" > "$OUT_DIR/summary.txt" || true

mkdir -p "$OUT_DIR/tombstones" "$OUT_DIR/anr" "$OUT_DIR/pstore" "$OUT_DIR/codex-crash-logger"
"$ADB" pull /data/tombstones "$OUT_DIR/tombstones" >/dev/null 2>&1 || true
"$ADB" pull /data/anr "$OUT_DIR/anr" >/dev/null 2>&1 || true
"$ADB" shell "/debug_ramdisk/magisk su -c 'ls -la /sys/fs/pstore; cp -a /sys/fs/pstore/* /data/local/tmp/codex-pstore-copy/ 2>/dev/null || true'" > "$OUT_DIR/pstore-list.txt" 2>&1 || true
"$ADB" pull /data/local/tmp/codex-pstore-copy "$OUT_DIR/pstore" >/dev/null 2>&1 || true
"$ADB" pull /data/adb/codex-crash-logger "$OUT_DIR/codex-crash-logger" >/dev/null 2>&1 || true

echo "$OUT_DIR"
