#!/usr/bin/env bash
set -euo pipefail

# 复用系统已有 g1 gadget 临时枚举成 Logitech receiver。
# 目标是减少第二个 gadget 抢同一个 UDC 带来的不稳定变量。

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ADB="${ADB:-/Users/cuijianxiong/Library/Android/sdk/platform-tools/adb}"
DURATION="${1:-30}"
RESTORE_AFTER_TEST="${RESTORE_AFTER_TEST:-1}"
ENABLE_HIDPP_REPLAY="${ENABLE_HIDPP_REPLAY:-1}"
ENABLE_HIDPP_REAL_FALLBACK="${ENABLE_HIDPP_REAL_FALLBACK:-1}"
HIDPP_REAL_HIDRAW="${HIDPP_REAL_HIDRAW:-/dev/hidraw2}"
HIDPP_REAL_TIMEOUT_MS="${HIDPP_REAL_TIMEOUT_MS:-220}"
HIDPP_DEVICE_PRESENT_AFTER_PINGS="${HIDPP_DEVICE_PRESENT_AFTER_PINGS:-1}"
ENABLE_INPUT_FORWARD="${ENABLE_INPUT_FORWARD:-0}"
MOUSE_FORWARD_MODE="${MOUSE_FORWARD_MODE:-aggregate}"
ENABLE_EXTERNAL_KEYBOARD="${ENABLE_EXTERNAL_KEYBOARD:-0}"
EXTERNAL_KEYBOARD_MODE="${EXTERNAL_KEYBOARD_MODE:-translate}"
INPUT_FORWARD_DELAY_MS="${INPUT_FORWARD_DELAY_MS:-0}"
INPUT_FORWARD_GATE_FILE="${INPUT_FORWARD_GATE_FILE:-/data/local/tmp/codex_input_forward_enabled}"
INPUT_FORWARD_GATE_CHECK_MS="${INPUT_FORWARD_GATE_CHECK_MS:-250}"
USB_COOLDOWN_BEFORE_START_MS="${USB_COOLDOWN_BEFORE_START_MS:-5000}"
ACTIVE_OBSERVE_SECONDS="${ACTIVE_OBSERVE_SECONDS:-35}"
HIDPP_REPLAY_TSV="${HIDPP_REPLAY_TSV:-}"
STAMP="$(date +%Y%m%d-%H%M%S)"
OUT_DIR="$ROOT_DIR/analysis/logitech-g1-inplace-test-$STAMP"

DEVICE_SCRIPT="/data/local/tmp/codex_logitech_g1_inplace_test.sh"
DEVICE_LOG="/data/local/tmp/codex_logitech_g1_inplace_test.log"
DEVICE_DIR="/data/local/tmp/codex_logitech_g1_inplace"
DEVICE_REPLAY_ZIP="/data/local/tmp/HidppReplayEmulator.zip"
DEVICE_REPLAY_TSV="/data/local/tmp/codex_hidpp_replay.tsv"
DEVICE_INPUT_ZIP="/data/local/tmp/HidInputForwarder.zip"
DEVICE_RUN_MARKER="/data/local/tmp/codex_logitech_g1_run_id"

mkdir -p "$OUT_DIR/descriptors"

hex_to_bin() {
  local name="$1"
  local hex="$2"
  printf '%s\n' "$hex" | tr -d ' \n\t' | xxd -r -p > "$OUT_DIR/descriptors/$name.bin"
}

hex_to_bin mouse '05010902a1010901a100951075011500250105091901291081029502751016018026ff7f0501093009318106950175081581257f093881069501050c0a38028106c00600ff09f175089505150026ff008100c0'
hex_to_bin keyboard '05010906a1018501050719e029e7150025017501950881029505050819012905910295017503910395707501050719042973810295051987298b81029503199029928102c0050c0901a101850395027510150126ff0219012aff028100c005010980a10185049501750215012503098209810983810075068103c0'
hex_to_bin hidpp '0600ff0901a101851095067508150026ff000901810009019100c00600ff0902a101851195137508150026ff000902810009029100c0'

cat > "$OUT_DIR/device-script.sh" <<'SH'
#!/system/bin/sh
set -u

DURATION="${1:-30}"
RESTORE_AFTER_TEST="${2:-1}"
ENABLE_HIDPP_REPLAY="${3:-1}"
ENABLE_HIDPP_REAL_FALLBACK="${4:-1}"
HIDPP_REAL_HIDRAW="${5:-/dev/hidraw2}"
HIDPP_REAL_TIMEOUT_MS="${6:-220}"
HIDPP_DEVICE_PRESENT_AFTER_PINGS="${7:-1}"
ENABLE_INPUT_FORWARD="${8:-0}"
MOUSE_FORWARD_MODE="${9:-aggregate}"
ENABLE_EXTERNAL_KEYBOARD="${10:-0}"
EXTERNAL_KEYBOARD_MODE="${11:-translate}"
INPUT_FORWARD_DELAY_MS="${12:-0}"
RUN_ID="${13:-unknown}"
USB_COOLDOWN_BEFORE_START_MS="${14:-5000}"
INPUT_FORWARD_GATE_FILE="${15:-/data/local/tmp/codex_input_forward_enabled}"
INPUT_FORWARD_GATE_CHECK_MS="${16:-250}"

G="/config/usb_gadget/g1"
C="$G/configs/b.1"
WORK="/data/local/tmp/codex_logitech_g1_inplace"
LOG="/data/local/tmp/codex_logitech_g1_inplace_test.log"
STATE="/data/local/tmp/codex_logitech_g1_state"

log() {
  echo "$(date '+%Y-%m-%d %H:%M:%S') $*" >> "$LOG"
}

stage() {
  echo "$1" > "$STATE/stage" 2>/dev/null || true
  log "stage=$1"
  sync
}

sleep_ms_ceil() {
  ms="${1:-0}"
  [ "$ms" -le 0 ] && return
  seconds=$(((ms + 999) / 1000))
  sleep "$seconds"
}

save_file() {
  src="$1"
  dst="$2"
  cat "$src" > "$dst" 2>/dev/null || true
}

restore_file() {
  dst="$1"
  src="$2"
  [ -f "$src" ] || return
  cat "$src" > "$dst" 2>> "$LOG" || true
}

stop_proxies() {
  [ -f "$STATE/proxy_pids" ] || return
  for p in $(cat "$STATE/proxy_pids" 2>/dev/null); do
    kill "$p" 2>> "$LOG" || true
  done
  for p in $(cat "$STATE/proxy_pids" 2>/dev/null); do
    for i in 1 2 3; do
      kill -0 "$p" 2>/dev/null || break
      sleep 1
    done
    kill -0 "$p" 2>/dev/null && kill -9 "$p" 2>> "$LOG" || true
  done
}

unlink_config() {
  for l in "$C"/*; do
    [ -L "$l" ] && rm -f "$l" 2>> "$LOG" || true
  done
}

remove_codex_functions() {
  rmdir "$G/functions/hid.codex2" "$G/functions/hid.codex1" "$G/functions/hid.codex0" 2>> "$LOG" || true
}

restore() {
  stage "restore-begin"
  stop_proxies
  echo "" > "$G/UDC" 2>> "$LOG" || true
  unlink_config
  remove_codex_functions
  restore_file "$G/idVendor" "$STATE/idVendor"
  restore_file "$G/idProduct" "$STATE/idProduct"
  restore_file "$G/bcdDevice" "$STATE/bcdDevice"
  restore_file "$G/bcdUSB" "$STATE/bcdUSB"
  restore_file "$G/bDeviceClass" "$STATE/bDeviceClass"
  restore_file "$G/bDeviceSubClass" "$STATE/bDeviceSubClass"
  restore_file "$G/bDeviceProtocol" "$STATE/bDeviceProtocol"
  restore_file "$G/bMaxPacketSize0" "$STATE/bMaxPacketSize0"
  restore_file "$G/strings/0x409/manufacturer" "$STATE/manufacturer"
  restore_file "$G/strings/0x409/product" "$STATE/product"
  restore_file "$G/strings/0x409/serialnumber" "$STATE/serialnumber"
  if [ -f "$STATE/orig_links" ]; then
    while IFS= read -r name; do
      target="$(cat "$STATE/link_$name" 2>/dev/null || true)"
      func="${target##*functions/}"
      if [ -n "$func" ] && [ "$func" != "$target" ]; then
        (cd "$G" && ln -s "functions/$func" "configs/b.1/$name") 2>> "$LOG" || true
      fi
    done < "$STATE/orig_links"
  else
    (cd "$G" && ln -s functions/ffs.adb configs/b.1/f1) 2>> "$LOG" || true
  fi
  if [ -f "$STATE/sys_usb_config" ]; then
    setprop sys.usb.config "$(cat "$STATE/sys_usb_config" 2>/dev/null || echo adb)" 2>> "$LOG" || true
  else
    setprop sys.usb.config adb 2>> "$LOG" || true
  fi
  start adbd 2>> "$LOG" || true
  sleep 1
  UDC="$(cat "$STATE/g1_udc" 2>/dev/null || true)"
  [ -n "$UDC" ] && echo "$UDC" > "$G/UDC" 2>> "$LOG" || true
  stage "restore-end"
  log "restore end g1_udc=$(cat "$G/UDC" 2>/dev/null || true) sys.usb.config=$(getprop sys.usb.config 2>/dev/null || true) sys.usb.state=$(getprop sys.usb.state 2>/dev/null || true)"
}

trap restore EXIT HUP INT TERM

rm -rf "$STATE"
mkdir -p "$STATE"
: > "$LOG"
log "test begin duration=$DURATION restore_after_test=$RESTORE_AFTER_TEST enable_hidpp_replay=$ENABLE_HIDPP_REPLAY enable_hidpp_real_fallback=$ENABLE_HIDPP_REAL_FALLBACK enable_input_forward=$ENABLE_INPUT_FORWARD mouse_forward_mode=$MOUSE_FORWARD_MODE enable_external_keyboard=$ENABLE_EXTERNAL_KEYBOARD input_forward_delay_ms=$INPUT_FORWARD_DELAY_MS run_id=$RUN_ID"
sync
stage "cooldown-before-start"
sleep_ms_ceil "$USB_COOLDOWN_BEFORE_START_MS"

stage "save-stock-g1"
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
UDC="$(cat "$STATE/g1_udc" 2>/dev/null || true)"
[ -n "$UDC" ] || { log "no UDC on g1"; exit 1; }
log "saved g1_udc=$UDC links=$(cat "$STATE/orig_links" 2>/dev/null | tr '\n' ' ' || true)"

stage "disable-adb-and-unbind-g1"
setprop sys.usb.config none 2>> "$LOG" || true
stop adbd 2>> "$LOG" || true
sleep 1
echo "" > "$G/UDC" 2>> "$LOG"
unlink_config
remove_codex_functions
sync

stage "configure-logitech-g1"
echo 0x046d > "$G/idVendor"
echo 0xc54d > "$G/idProduct"
echo 0x1403 > "$G/bcdDevice"
echo 0x0200 > "$G/bcdUSB"
echo 0x00 > "$G/bDeviceClass"
echo 0x00 > "$G/bDeviceSubClass"
echo 0x00 > "$G/bDeviceProtocol"
echo 0x40 > "$G/bMaxPacketSize0"
echo "Logitech" > "$G/strings/0x409/manufacturer"
echo "USB Receiver" > "$G/strings/0x409/product"
echo "3089335D3335" > "$G/strings/0x409/serialnumber"

mkdir "$G/functions/hid.codex0"
echo 1 > "$G/functions/hid.codex0/subclass"
echo 2 > "$G/functions/hid.codex0/protocol"
echo 13 > "$G/functions/hid.codex0/report_length"
echo 1 > "$G/functions/hid.codex0/no_out_endpoint" 2>> "$LOG" || true
cat "$WORK/mouse.bin" > "$G/functions/hid.codex0/report_desc"

mkdir "$G/functions/hid.codex1"
echo 1 > "$G/functions/hid.codex1/subclass"
echo 1 > "$G/functions/hid.codex1/protocol"
echo 17 > "$G/functions/hid.codex1/report_length"
echo 1 > "$G/functions/hid.codex1/no_out_endpoint" 2>> "$LOG" || true
cat "$WORK/keyboard.bin" > "$G/functions/hid.codex1/report_desc"

mkdir "$G/functions/hid.codex2"
echo 0 > "$G/functions/hid.codex2/subclass"
echo 0 > "$G/functions/hid.codex2/protocol"
echo 20 > "$G/functions/hid.codex2/report_length"
echo 1 > "$G/functions/hid.codex2/no_out_endpoint" 2>> "$LOG" || true
cat "$WORK/hidpp.bin" > "$G/functions/hid.codex2/report_desc"

(cd "$G" && ln -s functions/hid.codex0 configs/b.1/codex0)
(cd "$G" && ln -s functions/hid.codex1 configs/b.1/codex1)
(cd "$G" && ln -s functions/hid.codex2 configs/b.1/codex2)
find "$G" -maxdepth 3 -type d -o -type l >> "$LOG" 2>&1 || true

stage "bind-logitech-g1"
echo "$UDC" > "$G/UDC" 2>> "$LOG"
stage "logitech-g1-bound"
ls -l /dev/hidg* >> "$LOG" 2>&1 || true

: > "$STATE/proxy_pids"
if [ "$ENABLE_HIDPP_REPLAY" = "1" ] && [ -e /dev/hidg2 ] && [ -f /data/local/tmp/HidppReplayEmulator.zip ] && [ -f /data/local/tmp/codex_hidpp_replay.tsv ]; then
  replay_args="--duration $DURATION --log /data/local/tmp/codex_hidpp_replay_emulator.log --gadget /dev/hidg2 --replay /data/local/tmp/codex_hidpp_replay.tsv --device-present-after-pings $HIDPP_DEVICE_PRESENT_AFTER_PINGS"
  if [ "$ENABLE_HIDPP_REAL_FALLBACK" = "1" ]; then
    replay_args="$replay_args --proxy-unknown-to-real --real-hidraw $HIDPP_REAL_HIDRAW --real-timeout-ms $HIDPP_REAL_TIMEOUT_MS"
  fi
  CLASSPATH=/data/local/tmp/HidppReplayEmulator.zip app_process /system/bin HidppReplayEmulator $replay_args >> "$LOG" 2>&1 &
  echo $! >> "$STATE/proxy_pids"
  log "hidpp replay emulator pid=$! args=$replay_args"
fi

POST_INPUT_SLEEP_DURATION="$DURATION"
if [ "$ENABLE_INPUT_FORWARD" = "1" ]; then
  if [ "$INPUT_FORWARD_DELAY_MS" != "0" ]; then
    sleep_ms_ceil "$INPUT_FORWARD_DELAY_MS"
    actual_sleep_seconds=$(((INPUT_FORWARD_DELAY_MS + 999) / 1000))
    if [ "$DURATION" != "0" ] && [ "$actual_sleep_seconds" -lt "$DURATION" ]; then
      POST_INPUT_SLEEP_DURATION=$((DURATION - actual_sleep_seconds))
    elif [ "$DURATION" != "0" ]; then
      POST_INPUT_SLEEP_DURATION=1
    fi
  fi
  input_args=""
  if [ "$MOUSE_FORWARD_MODE" = "raw" ]; then
    input_args="$input_args --pair /dev/hidraw0:/dev/hidg0:13:0"
  elif [ "$MOUSE_FORWARD_MODE" = "raw-1ms" ]; then
    input_args="$input_args --pair /dev/hidraw0:/dev/hidg0:13:1"
  elif [ "$MOUSE_FORWARD_MODE" != "none" ]; then
    input_args="$input_args --mouse-pair /dev/hidraw0:/dev/hidg0:4"
  fi
  if [ "$ENABLE_EXTERNAL_KEYBOARD" = "1" ] && [ "$EXTERNAL_KEYBOARD_MODE" = "translate" ]; then
    input_args="$input_args --keyboard8-to-logi17 /dev/hidraw3:/dev/hidg1:0"
  fi
  if [ -n "$input_args" ] && [ -f /data/local/tmp/HidInputForwarder.zip ]; then
    [ -f "$INPUT_FORWARD_GATE_FILE" ] || echo 1 > "$INPUT_FORWARD_GATE_FILE"
    input_args="--gate-file $INPUT_FORWARD_GATE_FILE --gate-check-ms $INPUT_FORWARD_GATE_CHECK_MS $input_args"
    CLASSPATH=/data/local/tmp/HidInputForwarder.zip app_process /system/bin HidInputForwarder --duration "$POST_INPUT_SLEEP_DURATION" --log /data/local/tmp/codex_hid_input_forwarder.log $input_args >> "$LOG" 2>&1 &
    echo $! >> "$STATE/proxy_pids"
    log "input forwarder pid=$! args=$input_args"
  fi
fi

if [ "$DURATION" = "0" ]; then
  stage "running-until-killed"
  while true; do sleep 3600; done
else
  sleep "$POST_INPUT_SLEEP_DURATION"
fi
stage "duration-elapsed"
if [ "$RESTORE_AFTER_TEST" = "1" ]; then
  restore
  trap - EXIT HUP INT TERM
else
  log "leaving Logitech g1 active"
  trap - EXIT
fi
exit 0
SH

chmod +x "$OUT_DIR/device-script.sh"

"$ADB" shell "mkdir -p $DEVICE_DIR"
"$ADB" push "$OUT_DIR/descriptors/mouse.bin" "$DEVICE_DIR/mouse.bin" > "$OUT_DIR/push-mouse.txt"
"$ADB" push "$OUT_DIR/descriptors/keyboard.bin" "$DEVICE_DIR/keyboard.bin" > "$OUT_DIR/push-keyboard.txt"
"$ADB" push "$OUT_DIR/descriptors/hidpp.bin" "$DEVICE_DIR/hidpp.bin" > "$OUT_DIR/push-hidpp.txt"
"$ADB" push "$OUT_DIR/device-script.sh" "$DEVICE_SCRIPT" > "$OUT_DIR/push-script.txt"

if [ "$ENABLE_HIDPP_REPLAY" = "1" ]; then
  if [ ! -f "$ROOT_DIR/build/hidpp-replay-emulator/HidppReplayEmulator.zip" ]; then
    "$ROOT_DIR/tools/build_hidpp_replay_emulator.sh" > "$OUT_DIR/build-hidpp-replay-emulator.txt"
  fi
  if [ -z "$HIDPP_REPLAY_TSV" ]; then
    if [ -f "$ROOT_DIR/build/hidpp-replay-active.tsv" ]; then
      HIDPP_REPLAY_TSV="$ROOT_DIR/build/hidpp-replay-active.tsv"
    elif [ -f "$ROOT_DIR/build/hidpp-replay-merged.tsv" ]; then
      HIDPP_REPLAY_TSV="$ROOT_DIR/build/hidpp-replay-merged.tsv"
    else
      HIDPP_REPLAY_TSV="$ROOT_DIR/build/hidpp-replay-from-174428.tsv"
    fi
  fi
  "$ADB" push "$ROOT_DIR/build/hidpp-replay-emulator/HidppReplayEmulator.zip" "$DEVICE_REPLAY_ZIP" > "$OUT_DIR/push-hidpp-replay-emulator.txt"
  "$ADB" push "$HIDPP_REPLAY_TSV" "$DEVICE_REPLAY_TSV" > "$OUT_DIR/push-hidpp-replay-tsv.txt"
fi

if [ "$ENABLE_INPUT_FORWARD" = "1" ]; then
  if [ ! -f "$ROOT_DIR/build/hid-input-forwarder/HidInputForwarder.zip" ]; then
    "$ROOT_DIR/tools/build_hid_input_forwarder.sh" > "$OUT_DIR/build-hid-input-forwarder.txt"
  fi
  "$ADB" push "$ROOT_DIR/build/hid-input-forwarder/HidInputForwarder.zip" "$DEVICE_INPUT_ZIP" > "$OUT_DIR/push-hid-input-forwarder.txt"
fi

"$ADB" shell "/debug_ramdisk/magisk su -c 'echo $STAMP > $DEVICE_RUN_MARKER; rm -f $DEVICE_LOG /data/local/tmp/codex_hidpp_replay_emulator.log /data/local/tmp/codex_hid_input_forwarder.log /data/local/tmp/codex_logitech_g1_nohup.log; sync; cat $DEVICE_RUN_MARKER'" > "$OUT_DIR/device-prelaunch.txt" || true

"$ADB" shell "/debug_ramdisk/magisk su -c 'chmod 755 $DEVICE_SCRIPT; setsid nohup sh $DEVICE_SCRIPT $DURATION $RESTORE_AFTER_TEST $ENABLE_HIDPP_REPLAY $ENABLE_HIDPP_REAL_FALLBACK $HIDPP_REAL_HIDRAW $HIDPP_REAL_TIMEOUT_MS $HIDPP_DEVICE_PRESENT_AFTER_PINGS $ENABLE_INPUT_FORWARD $MOUSE_FORWARD_MODE $ENABLE_EXTERNAL_KEYBOARD $EXTERNAL_KEYBOARD_MODE $INPUT_FORWARD_DELAY_MS $STAMP $USB_COOLDOWN_BEFORE_START_MS $INPUT_FORWARD_GATE_FILE $INPUT_FORWARD_GATE_CHECK_MS >/data/local/tmp/codex_logitech_g1_nohup.log 2>&1 &'"

if [ "$DURATION" = "0" ]; then
  observe_duration="$ACTIVE_OBSERVE_SECONDS"
else
  observe_duration="$DURATION"
fi
end=$((SECONDS + observe_duration + 20 + (USB_COOLDOWN_BEFORE_START_MS + 999) / 1000))
i=0
while [ "$SECONDS" -lt "$end" ]; do
  i=$((i + 1))
  ioreg -p IOUSB -l -w0 > "$OUT_DIR/mac-ioreg-$i.txt" || true
  egrep -i 'Logitech|USB Receiver|046d|c54d|IOUSBHostInterface|AppleUserHID|HID|C3APRO|VIA Labs|Generic USB2' "$OUT_DIR/mac-ioreg-$i.txt" > "$OUT_DIR/mac-interesting-$i.txt" || true
  hidutil list > "$OUT_DIR/mac-hidutil-$i.txt" 2>/dev/null || true
  egrep -i 'Logitech|USB Receiver|046d|c54d' "$OUT_DIR/mac-hidutil-$i.txt" > "$OUT_DIR/mac-hidutil-interesting-$i.txt" || true
  sleep 3
done

if [ "$RESTORE_AFTER_TEST" = "1" ]; then
  "$ADB" wait-for-device || true
  "$ADB" devices -l > "$OUT_DIR/adb-devices-after.txt" || true
  "$ADB" shell "/debug_ramdisk/magisk su -c 'echo ---run-marker---; cat $DEVICE_RUN_MARKER 2>/dev/null; echo ---stage---; cat /data/local/tmp/codex_logitech_g1_state/stage 2>/dev/null; echo ---stat---; stat -c \"%y:%s:%n\" $DEVICE_LOG /data/local/tmp/codex_hidpp_replay_emulator.log /data/local/tmp/codex_hid_input_forwarder.log /data/local/tmp/codex_logitech_g1_nohup.log 2>/dev/null; echo ---test-log---; cat $DEVICE_LOG 2>/dev/null; echo ---replay-log---; cat /data/local/tmp/codex_hidpp_replay_emulator.log 2>/dev/null; echo ---input-log---; cat /data/local/tmp/codex_hid_input_forwarder.log 2>/dev/null; echo ---nohup---; cat /data/local/tmp/codex_logitech_g1_nohup.log 2>/dev/null; echo ---g1---; cat /config/usb_gadget/g1/idVendor /config/usb_gadget/g1/idProduct /config/usb_gadget/g1/strings/0x409/product /config/usb_gadget/g1/UDC 2>/dev/null; ls -la /config/usb_gadget/g1/configs/b.1 2>/dev/null; ls -l /dev/hidg* 2>/dev/null || true'" > "$OUT_DIR/device-after.txt" || true
else
  {
    echo "---active-mode---"
    echo "RESTORE_AFTER_TEST=0; device is expected to stay as Logitech g1 and USB ADB is expected to be unavailable until reboot or manual restore."
  } > "$OUT_DIR/device-after.txt"
fi
ioreg -p IOUSB -l -w0 > "$OUT_DIR/mac-ioreg-after.txt" || true
egrep -i 'Logitech|USB Receiver|046d|c54d|IOUSBHostInterface|AppleUserHID|HID|C3APRO|VIA Labs|Generic USB2' "$OUT_DIR/mac-ioreg-after.txt" > "$OUT_DIR/mac-interesting-after.txt" || true

echo "$OUT_DIR"
