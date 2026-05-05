#!/usr/bin/env bash
set -euo pipefail

# 安装独立 Magisk crash logger。它只持续记录 logcat/dmesg/boot 状态，不碰 USB gadget。

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ADB="${ADB:-/Users/cuijianxiong/Library/Android/sdk/platform-tools/adb}"
BUILD_DIR="$ROOT_DIR/build/tv-crash-logger"
SERVICE="/data/adb/service.d/98-codex-crash-logger.sh"
BASE="/data/adb/codex-crash-logger"

mkdir -p "$BUILD_DIR"

cat > "$BUILD_DIR/98-codex-crash-logger.sh" <<'SH'
#!/system/bin/sh

BASE="/data/adb/codex-crash-logger"
CURRENT="$BASE/current"
BOOTLOGS="$BASE/bootlogs"
MAIN_LOG="$BASE/service.log"
RETENTION_SECONDS=604800
MAX_BOOTLOG_DIRS=8

log() {
  mkdir -p "$BASE"
  echo "$(date '+%Y-%m-%d %H:%M:%S') $*" >> "$MAIN_LOG"
}

stage() {
  mkdir -p "$CURRENT"
  echo "$1" > "$CURRENT/stage" 2>/dev/null || true
  log "stage=$1"
  sync
}

stop_old() {
  [ -f "$CURRENT/pids" ] || return
  for p in $(cat "$CURRENT/pids" 2>/dev/null); do
    kill "$p" 2>/dev/null || true
  done
  sleep 1
  for p in $(cat "$CURRENT/pids" 2>/dev/null); do
    kill -0 "$p" 2>/dev/null && kill -9 "$p" 2>/dev/null || true
  done
}

preserve_previous_current() {
  mkdir -p "$BOOTLOGS"
  if [ -d "$CURRENT" ]; then
    ts="$(date +%Y%m%d-%H%M%S)"
    mv "$CURRENT" "$BOOTLOGS/previous-current-$ts" 2>/dev/null || true
  fi
  mkdir -p "$CURRENT"
}

cleanup_retention() {
  now="$(date +%s 2>/dev/null || echo 0)"
  for d in "$BOOTLOGS"/*; do
    [ -d "$d" ] || continue
    mtime="$(stat -c %Y "$d" 2>/dev/null || echo 0)"
    if [ "$now" -gt 0 ] && [ "$mtime" -gt 0 ] && [ $((now - mtime)) -gt "$RETENTION_SECONDS" ]; then
      rm -rf "$d"
    fi
  done
  if [ -f "$MAIN_LOG" ]; then
    size="$(wc -c < "$MAIN_LOG" 2>/dev/null || echo 0)"
    if [ "$size" -gt 1048576 ]; then
      tail -c 262144 "$MAIN_LOG" > "$MAIN_LOG.tmp" 2>/dev/null && mv "$MAIN_LOG.tmp" "$MAIN_LOG"
    fi
  fi
  i=0
  for d in $(ls -1dt "$BOOTLOGS"/* 2>/dev/null); do
    i=$((i + 1))
    [ "$i" -gt "$MAX_BOOTLOG_DIRS" ] && rm -rf "$d"
  done
}

snapshot_boot() {
  stage "snapshot-boot"
  {
    echo "date=$(date)"
    echo "uptime=$(cat /proc/uptime 2>/dev/null)"
    echo "ro.boot.bootreason=$(getprop ro.boot.bootreason)"
    echo "sys.boot.reason=$(getprop sys.boot.reason)"
    echo "sys.boot.reason.last=$(getprop sys.boot.reason.last)"
    echo "sys.usb.config=$(getprop sys.usb.config)"
    echo "sys.usb.state=$(getprop sys.usb.state)"
    echo "g1_idVendor=$(cat /config/usb_gadget/g1/idVendor 2>/dev/null)"
    echo "g1_idProduct=$(cat /config/usb_gadget/g1/idProduct 2>/dev/null)"
    echo "g1_product=$(cat /config/usb_gadget/g1/strings/0x409/product 2>/dev/null)"
    echo "g1_udc=$(cat /config/usb_gadget/g1/UDC 2>/dev/null)"
    echo "codex_g1_stage=$(cat /data/adb/codex-logitech-g1/state/stage 2>/dev/null)"
    echo "tmp_g1_stage=$(cat /data/local/tmp/codex_logitech_g1_state/stage 2>/dev/null)"
  } > "$CURRENT/boot-summary.txt" 2>&1
  getprop > "$CURRENT/getprop.txt" 2>&1 || true
  mount > "$CURRENT/mount.txt" 2>&1 || true
  ps -A > "$CURRENT/ps.txt" 2>&1 || true
  ls -la /config/usb_gadget/g1 > "$CURRENT/g1-root-ls.txt" 2>&1 || true
  ls -la /config/usb_gadget/g1/configs/b.1 > "$CURRENT/g1-config-ls.txt" 2>&1 || true
  dmesg > "$CURRENT/dmesg-boot.txt" 2>&1 || true
  logcat -b all -d -v threadtime -t 8000 > "$CURRENT/logcat-boot-tail.txt" 2>&1 || true
  mkdir -p "$CURRENT/pstore" "$CURRENT/tombstones" "$CURRENT/anr"
  cp -a /sys/fs/pstore/* "$CURRENT/pstore/" 2>/dev/null || true
  for f in $(ls -1t /data/tombstones/* 2>/dev/null | head -12); do
    cp -a "$f" "$CURRENT/tombstones/" 2>/dev/null || true
  done
  for f in $(ls -1t /data/anr/* 2>/dev/null | head -6); do
    cp -a "$f" "$CURRENT/anr/" 2>/dev/null || true
  done
  sync
}

start_rolling() {
  stage "start-rolling"
  : > "$CURRENT/pids"
  echo $$ >> "$CURRENT/pids"
  logcat -b all -v threadtime -f "$CURRENT/logcat.txt" -r 1024 -n 4 >> "$MAIN_LOG" 2>&1 &
  echo $! >> "$CURRENT/pids"
  stage "active"
  while true; do
    date > "$CURRENT/dmesg-current.txt"
    dmesg >> "$CURRENT/dmesg-current.txt" 2>&1
    {
      echo "date=$(date)"
      echo "uptime=$(cat /proc/uptime 2>/dev/null)"
      echo "ro.boot.bootreason=$(getprop ro.boot.bootreason)"
      echo "sys.boot.reason=$(getprop sys.boot.reason)"
      echo "sys.usb.config=$(getprop sys.usb.config)"
      echo "sys.usb.state=$(getprop sys.usb.state)"
      echo "g1_idVendor=$(cat /config/usb_gadget/g1/idVendor 2>/dev/null)"
      echo "g1_idProduct=$(cat /config/usb_gadget/g1/idProduct 2>/dev/null)"
      echo "g1_udc=$(cat /config/usb_gadget/g1/UDC 2>/dev/null)"
      echo "codex_g1_stage=$(cat /data/adb/codex-logitech-g1/state/stage 2>/dev/null)"
    } > "$CURRENT/current-summary.txt" 2>&1
    cleanup_retention
    sync
    sleep 5
  done
}

start_daemon() {
  mkdir -p "$BASE"
  nohup sh "$0" run > "$BASE/daemon.nohup" 2>&1 &
  echo $! > "$BASE/daemon.pid" 2>/dev/null || true
  log "daemon-start pid=$!"
}

case "${1:-start}" in
  stop)
    stop_old
    stage "stopped"
    ;;
  run)
    stop_old
    preserve_previous_current
    cleanup_retention
    snapshot_boot
    start_rolling
    ;;
  start|*)
    start_daemon
    ;;
esac
SH

"$ADB" get-state >/dev/null
"$ADB" push "$BUILD_DIR/98-codex-crash-logger.sh" /data/local/tmp/98-codex-crash-logger.sh >/dev/null
"$ADB" shell "/debug_ramdisk/magisk su -c '
set -e
mkdir -p $BASE /data/adb/service.d
cp /data/local/tmp/98-codex-crash-logger.sh $SERVICE
chmod 755 $SERVICE
sh $SERVICE start
sleep 3
cat $BASE/current/boot-summary.txt
cat $BASE/current/stage
'"

echo "installed $SERVICE"
