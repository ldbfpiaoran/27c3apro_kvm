#!/usr/bin/env bash
set -euo pipefail

# 混合模式测试：
# - 键鼠输入仍走 TCL/Realtek 原生 rtk_hid KVM。
# - 只额外挂一个 Logitech HID++ vendor HID function，供 G HUB 探测和下发控制协议。
# - 默认限时运行并自动恢复，不安装开机自启。

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ADB="${ADB:-/Users/cuijianxiong/Library/Android/sdk/platform-tools/adb}"
DURATION="${DURATION:-120}"
RESTORE_AFTER_TEST="${RESTORE_AFTER_TEST:-1}"
IDENTITY_MODE="${IDENTITY_MODE:-logitech}" # logitech | tcl
INCLUDE_ADB="${INCLUDE_ADB:-0}"
ENABLE_HIDPP_REPLAY="${ENABLE_HIDPP_REPLAY:-1}"
PROXY_RECEIVER_REQUESTS="${PROXY_RECEIVER_REQUESTS:-1}"
PREFER_REAL_DEVICE_REQUESTS="${PREFER_REAL_DEVICE_REQUESTS:-1}"
REAL_HIDRAW="${REAL_HIDRAW:-auto}"
HIDPP_REAL_TIMEOUT_MS="${HIDPP_REAL_TIMEOUT_MS:-220}"
HIDPP_REPORT_LOG_LIMIT="${HIDPP_REPORT_LOG_LIMIT:-5000}"
STAMP="$(date +%Y%m%d-%H%M%S)"
OUT_DIR="$ROOT_DIR/build/hidpp-only-hybrid-$STAMP"
DEVICE_DIR="/data/local/tmp/codex_hidpp_only_hybrid"
DEVICE_SCRIPT="$DEVICE_DIR/run.sh"
DEVICE_LOG="$DEVICE_DIR/run.log"
DEVICE_REPLAY_ZIP="$DEVICE_DIR/HidppReplayEmulator.zip"
DEVICE_REPLAY_TSV="$DEVICE_DIR/codex_hidpp_replay.tsv"

mkdir -p "$OUT_DIR/descriptors"

hex_to_bin() {
  local name="$1"
  local hex="$2"
  printf '%s' "$hex" | xxd -r -p > "$OUT_DIR/descriptors/$name.bin"
}

hex_to_bin hidpp '0600ff0901a101851095067508150026ff000901810009019100c00600ff0902a101851195137508150026ff000902810009029100c0'

cat > "$OUT_DIR/device-run.sh" <<'SH'
#!/system/bin/sh
set -u

DURATION="${1:-120}"
RESTORE_AFTER_TEST="${2:-1}"
IDENTITY_MODE="${3:-logitech}"
INCLUDE_ADB="${4:-0}"
ENABLE_HIDPP_REPLAY="${5:-1}"
PROXY_RECEIVER_REQUESTS="${6:-1}"
PREFER_REAL_DEVICE_REQUESTS="${7:-1}"
REAL_HIDRAW_ARG="${8:-auto}"
HIDPP_REAL_TIMEOUT_MS="${9:-220}"
HIDPP_REPORT_LOG_LIMIT="${10:-5000}"

G="/config/usb_gadget/g1"
C="$G/configs/b.1"
WORK="/data/local/tmp/codex_hidpp_only_hybrid"
STATE="$WORK/state"
LOG="$WORK/run.log"
UDC_NAME=""

mkdir -p "$WORK" "$STATE"
: > "$LOG"

log() {
  echo "$(date '+%F %T') $*" >> "$LOG"
}

stage() {
  echo "$1" > "$STATE/stage"
  log "stage=$1"
}

save_file() {
  src="$1"
  dst="$2"
  if [ -e "$src" ]; then
    cat "$src" > "$dst" 2>> "$LOG" || true
  fi
}

restore_file() {
  dst="$1"
  src="$2"
  if [ -f "$src" ]; then
    cat "$src" > "$dst" 2>> "$LOG" || true
  fi
}

unlink_config() {
  for l in "$C"/*; do
    [ -L "$l" ] && rm "$l" 2>> "$LOG" || true
  done
}

remove_hidpp_function() {
  rm "$C/codex_hidpp" 2>> "$LOG" || true
  rmdir "$G/functions/hid.codex2" 2>> "$LOG" || true
}

stop_proxy() {
  if [ -f "$STATE/proxy_pids" ]; then
    while IFS= read -r p; do
      [ -n "$p" ] && kill "$p" 2>> "$LOG" || true
    done < "$STATE/proxy_pids"
  fi
}

restore_stock() {
  stage "restore-begin"
  stop_proxy
  current_udc="$(cat "$G/UDC" 2>/dev/null || true)"
  [ -n "$current_udc" ] && echo "" > "$G/UDC" 2>> "$LOG" || true
  unlink_config
  remove_hidpp_function
  for f in idVendor idProduct bcdDevice bcdUSB bDeviceClass bDeviceSubClass bDeviceProtocol bMaxPacketSize0; do
    restore_file "$G/$f" "$STATE/$f"
  done
  restore_file "$G/strings/0x409/manufacturer" "$STATE/manufacturer"
  restore_file "$G/strings/0x409/product" "$STATE/product"
  restore_file "$G/strings/0x409/serialnumber" "$STATE/serialnumber"
  need_adb=0
  if [ -f "$STATE/orig_links" ]; then
    while IFS= read -r name; do
      [ -n "$name" ] || continue
      target="$(cat "$STATE/link_$name" 2>/dev/null || true)"
      func="${target##*functions/}"
      if [ -n "$func" ] && [ "$func" != "$target" ] && [ -d "$G/functions/$func" ]; then
        [ "$func" = "ffs.adb" ] && need_adb=1
        rm "$G/configs/b.1/$name" 2>> "$LOG" || true
        (cd "$G" && ln -s "functions/$func" "configs/b.1/$name") 2>> "$LOG" || true
      fi
    done < "$STATE/orig_links"
  fi
  sys_usb_config="$(cat "$STATE/sys_usb_config" 2>/dev/null || true)"
  if [ "$need_adb" = "1" ]; then
    setprop sys.usb.config adb 2>> "$LOG" || true
  elif [ -n "$sys_usb_config" ]; then
    setprop sys.usb.config "$sys_usb_config" 2>> "$LOG" || true
  fi
  if [ "$INCLUDE_ADB" = "1" ] || [ "$need_adb" = "1" ] || echo "$sys_usb_config" | grep -q adb; then
    start adbd 2>> "$LOG" || true
  fi
  UDC_NAME="$(cat "$STATE/g1_udc" 2>/dev/null || true)"
  [ -n "$UDC_NAME" ] && echo "$UDC_NAME" > "$G/UDC" 2>> "$LOG" || true
  stage "restore-end"
  log "restored udc=$(cat "$G/UDC" 2>/dev/null || true) sys.usb.config=$(getprop sys.usb.config 2>/dev/null || true)"
}

detect_real_hidraw() {
  if [ "$REAL_HIDRAW_ARG" != "auto" ]; then
    echo "$REAL_HIDRAW_ARG"
    return
  fi
  for h in /sys/class/hidraw/hidraw*; do
    [ -e "$h/device/uevent" ] || continue
    if grep -q '0000046D:0000C54D' "$h/device/uevent" 2>/dev/null && grep -q 'input2' "$h/device/uevent" 2>/dev/null; then
      echo "/dev/$(basename "$h")"
      return
    fi
  done
  echo "/dev/hidraw2"
}

detect_gadget_hidg() {
  for i in 0 1 2 3 4 5; do
    [ -e "/dev/hidg$i" ] && { echo "/dev/hidg$i"; return; }
  done
  echo ""
}

trap restore_stock EXIT HUP INT TERM

stage "save-current"
rm -rf "$STATE"
mkdir -p "$STATE"
save_file "$G/UDC" "$STATE/g1_udc"
getprop sys.usb.config > "$STATE/sys_usb_config" 2>> "$LOG" || true
for f in idVendor idProduct bcdDevice bcdUSB bDeviceClass bDeviceSubClass bDeviceProtocol bMaxPacketSize0; do
  save_file "$G/$f" "$STATE/$f"
done
save_file "$G/strings/0x409/manufacturer" "$STATE/manufacturer"
save_file "$G/strings/0x409/product" "$STATE/product"
save_file "$G/strings/0x409/serialnumber" "$STATE/serialnumber"
for l in "$C"/*; do
  if [ -L "$l" ]; then
    name="$(basename "$l")"
    echo "$name" >> "$STATE/orig_links"
    readlink "$l" > "$STATE/link_$name"
  fi
done
UDC_NAME="$(cat "$STATE/g1_udc" 2>/dev/null || true)"
[ -n "$UDC_NAME" ] || { log "no active UDC"; exit 1; }
log "saved udc=$UDC_NAME links=$(cat "$STATE/orig_links" 2>/dev/null | tr '\n' ' ' || true)"

stage "unbind"
if [ "$INCLUDE_ADB" = "0" ]; then
  setprop sys.usb.config none 2>> "$LOG" || true
  stop adbd 2>> "$LOG" || true
fi
echo "" > "$G/UDC" 2>> "$LOG"
unlink_config
remove_hidpp_function

stage "configure-hybrid"
if [ "$IDENTITY_MODE" = "logitech" ]; then
  echo 0x046d > "$G/idVendor"
  echo 0xc54d > "$G/idProduct"
  echo 0x1403 > "$G/bcdDevice"
  echo 0x0200 > "$G/bcdUSB"
  echo 0x00 > "$G/bDeviceClass"
  echo 0x00 > "$G/bDeviceSubClass"
  echo 0x00 > "$G/bDeviceProtocol"
  echo 0x40 > "$G/bMaxPacketSize0"
  echo Logitech > "$G/strings/0x409/manufacturer"
  echo "USB Receiver" > "$G/strings/0x409/product"
  echo "3089335D3335" > "$G/strings/0x409/serialnumber"
fi

[ -d "$G/functions/rtk_hid.KeyBoard0" ] || { log "missing rtk_hid.KeyBoard0"; exit 1; }
[ -d "$G/functions/rtk_hid.Mouse1" ] || { log "missing rtk_hid.Mouse1"; exit 1; }

mkdir "$G/functions/hid.codex2" 2>> "$LOG" || true
echo 0 > "$G/functions/hid.codex2/subclass"
echo 0 > "$G/functions/hid.codex2/protocol"
echo 20 > "$G/functions/hid.codex2/report_length"
echo 1 > "$G/functions/hid.codex2/no_out_endpoint" 2>> "$LOG" || true
cat "$WORK/hidpp.bin" > "$G/functions/hid.codex2/report_desc"

(cd "$G" && ln -s functions/rtk_hid.KeyBoard0 configs/b.1/KeyBoard0)
(cd "$G" && ln -s functions/rtk_hid.Mouse1 configs/b.1/Mouse1)
(cd "$G" && ln -s functions/hid.codex2 configs/b.1/codex_hidpp)
if [ "$INCLUDE_ADB" = "1" ] && [ -d "$G/functions/ffs.adb" ]; then
  (cd "$G" && ln -s functions/ffs.adb configs/b.1/f1) 2>> "$LOG" || true
  setprop sys.usb.config adb 2>> "$LOG" || true
  start adbd 2>> "$LOG" || true
fi
find "$G" -maxdepth 3 -type l -o -type d >> "$LOG" 2>&1 || true

stage "bind"
echo "$UDC_NAME" > "$G/UDC" 2>> "$LOG"
sleep 1
ls -l /dev/hidg* >> "$LOG" 2>&1 || true

: > "$STATE/proxy_pids"
if [ "$ENABLE_HIDPP_REPLAY" = "1" ]; then
  GADGET_HIDG="$(detect_gadget_hidg)"
  REAL_HIDRAW="$(detect_real_hidraw)"
  log "hidpp gadget=$GADGET_HIDG real=$REAL_HIDRAW"
  if [ -n "$GADGET_HIDG" ] && [ -f "$WORK/HidppReplayEmulator.zip" ] && [ -f "$WORK/codex_hidpp_replay.tsv" ]; then
    extra=""
    [ "$PROXY_RECEIVER_REQUESTS" = "1" ] && extra="--proxy-receiver-requests-to-real"
    [ "$PREFER_REAL_DEVICE_REQUESTS" = "1" ] && extra="$extra --prefer-real-device-requests"
    CLASSPATH="$WORK/HidppReplayEmulator.zip" app_process /system/bin HidppReplayEmulator \
      --duration "$DURATION" \
      --log "$WORK/hidpp.log" \
      --report-log-limit "$HIDPP_REPORT_LOG_LIMIT" \
      --gadget "$GADGET_HIDG" \
      --replay "$WORK/codex_hidpp_replay.tsv" \
      --device-present-after-pings 1 \
      --proxy-unknown-to-real \
      $extra \
      --real-hidraw "$REAL_HIDRAW" \
      --real-timeout-ms "$HIDPP_REAL_TIMEOUT_MS" \
      >> "$LOG" 2>&1 &
    echo $! >> "$STATE/proxy_pids"
    log "hidpp proxy pid=$!"
  else
    log "hidpp proxy skipped gadget=$GADGET_HIDG"
  fi
fi

stage "active"
if [ "$DURATION" = "0" ]; then
  while true; do sleep 3600; done
else
  sleep "$DURATION"
fi

stage "duration-elapsed"
if [ "$RESTORE_AFTER_TEST" = "1" ]; then
  restore_stock
  trap - EXIT HUP INT TERM
else
  log "leaving hybrid active"
  trap - EXIT
fi
SH

chmod +x "$OUT_DIR/device-run.sh"

if [ "$ENABLE_HIDPP_REPLAY" = "1" ]; then
  "$ROOT_DIR/tools/build_hidpp_replay_emulator.sh" > "$OUT_DIR/build-hidpp-replay-emulator.txt"
  if [ -f "$ROOT_DIR/build/hidpp-replay-active.tsv" ]; then
    HIDPP_REPLAY_TSV="$ROOT_DIR/build/hidpp-replay-active.tsv"
  elif [ -f "$ROOT_DIR/build/hidpp-replay-merged.tsv" ]; then
    HIDPP_REPLAY_TSV="$ROOT_DIR/build/hidpp-replay-merged.tsv"
  else
    HIDPP_REPLAY_TSV="$ROOT_DIR/build/hidpp-replay-from-174428.tsv"
  fi
fi

"$ADB" get-state >/dev/null
"$ADB" shell "mkdir -p $DEVICE_DIR"
"$ADB" push "$OUT_DIR/descriptors/hidpp.bin" "$DEVICE_DIR/hidpp.bin" > "$OUT_DIR/push-hidpp.txt"
"$ADB" push "$OUT_DIR/device-run.sh" "$DEVICE_SCRIPT" > "$OUT_DIR/push-script.txt"

if [ "$ENABLE_HIDPP_REPLAY" = "1" ]; then
  "$ADB" push "$ROOT_DIR/build/hidpp-replay-emulator/HidppReplayEmulator.zip" "$DEVICE_REPLAY_ZIP" > "$OUT_DIR/push-replay-zip.txt"
  "$ADB" push "$HIDPP_REPLAY_TSV" "$DEVICE_REPLAY_TSV" > "$OUT_DIR/push-replay-tsv.txt"
fi

"$ADB" shell "/debug_ramdisk/magisk su -c 'rm -f $DEVICE_LOG $DEVICE_DIR/hidpp.log; chmod 755 $DEVICE_SCRIPT; setsid nohup sh $DEVICE_SCRIPT $DURATION $RESTORE_AFTER_TEST $IDENTITY_MODE $INCLUDE_ADB $ENABLE_HIDPP_REPLAY $PROXY_RECEIVER_REQUESTS $PREFER_REAL_DEVICE_REQUESTS $REAL_HIDRAW $HIDPP_REAL_TIMEOUT_MS $HIDPP_REPORT_LOG_LIMIT >/data/local/tmp/codex_hidpp_only_hybrid.nohup 2>&1 &'"

echo "started hidpp-only hybrid test"
echo "duration=$DURATION restore_after_test=$RESTORE_AFTER_TEST identity_mode=$IDENTITY_MODE include_adb=$INCLUDE_ADB prefer_real_device_requests=$PREFER_REAL_DEVICE_REQUESTS"
echo "device_log=$DEVICE_LOG"
echo "out_dir=$OUT_DIR"
if [ "$INCLUDE_ADB" = "1" ]; then
  echo
  echo "Live status:"
  "$ADB" shell "/debug_ramdisk/magisk su -c 'sleep 2; echo ---stage---; cat $DEVICE_DIR/state/stage 2>/dev/null; echo ---g1---; cat /config/usb_gadget/g1/idVendor /config/usb_gadget/g1/idProduct /config/usb_gadget/g1/strings/0x409/product /config/usb_gadget/g1/UDC 2>/dev/null; echo ---links---; ls -la /config/usb_gadget/g1/configs/b.1 2>/dev/null; echo ---hidg---; ls -l /dev/hidg* 2>/dev/null; echo ---log-tail---; tail -80 $DEVICE_LOG 2>/dev/null'" || true
else
  echo "ADB is expected to disconnect during the test and return after auto-restore."
fi
