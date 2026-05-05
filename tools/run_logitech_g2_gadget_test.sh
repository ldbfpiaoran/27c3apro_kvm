#!/usr/bin/env bash
set -euo pipefail

# 使用独立 configfs gadget 临时枚举成 Logitech receiver。
# 不修改 stock g1 的 function 链接，结束后恢复 g1 的 UDC。

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ADB="${ADB:-/Users/cuijianxiong/Library/Android/sdk/platform-tools/adb}"
DURATION="${1:-45}"
ENABLE_SHELL_PROXY="${ENABLE_SHELL_PROXY:-0}"
ENABLE_JAVA_PROXY="${ENABLE_JAVA_PROXY:-0}"
ENABLE_HIDPP_REPLAY="${ENABLE_HIDPP_REPLAY:-0}"
ENABLE_INPUT_FORWARD="${ENABLE_INPUT_FORWARD:-0}"
ENABLE_NATIVE_BRIDGE="${ENABLE_NATIVE_BRIDGE:-0}"
MOUSE_FORWARD_MODE="${MOUSE_FORWARD_MODE:-aggregate}"
ENABLE_SYNTH_WAKE="${ENABLE_SYNTH_WAKE:-0}"
SYNTH_WAKE_DELAY_MS="${SYNTH_WAKE_DELAY_MS:-22000}"
SYNTH_WAKE_REPEAT="${SYNTH_WAKE_REPEAT:-3}"
SYNTH_WAKE_INTERVAL_MS="${SYNTH_WAKE_INTERVAL_MS:-40}"
INPUT_FORWARD_DELAY_MS="${INPUT_FORWARD_DELAY_MS:-0}"
ENABLE_EXTERNAL_KEYBOARD="${ENABLE_EXTERNAL_KEYBOARD:-0}"
EXTERNAL_KEYBOARD_MODE="${EXTERNAL_KEYBOARD_MODE:-translate}"
ALLOW_UNSAFE_SHELL_PROXY="${ALLOW_UNSAFE_SHELL_PROXY:-0}"
ALLOW_UNSAFE_HIDPP_PROXY="${ALLOW_UNSAFE_HIDPP_PROXY:-0}"
RESTORE_AFTER_TEST="${RESTORE_AFTER_TEST:-1}"
HIDPP_REPLAY_TSV="${HIDPP_REPLAY_TSV:-}"
HIDPP_DEVICE_PRESENT_AFTER_PINGS="${HIDPP_DEVICE_PRESENT_AFTER_PINGS:-1}"
ENABLE_HIDPP_REAL_FALLBACK="${ENABLE_HIDPP_REAL_FALLBACK:-0}"
HIDPP_REAL_HIDRAW="${HIDPP_REAL_HIDRAW:-/dev/hidraw2}"
HIDPP_REAL_TIMEOUT_MS="${HIDPP_REAL_TIMEOUT_MS:-220}"
USB_STAGE_SYNC="${USB_STAGE_SYNC:-1}"
USB_COOLDOWN_BEFORE_START_MS="${USB_COOLDOWN_BEFORE_START_MS:-5000}"
STAMP="$(date +%Y%m%d-%H%M%S)"
OUT_DIR="$ROOT_DIR/analysis/logitech-g2-gadget-test-$STAMP"

DEVICE_SCRIPT="/data/local/tmp/codex_logitech_g2_gadget_test.sh"
DEVICE_LOG="/data/local/tmp/codex_logitech_g2_gadget_test.log"
DEVICE_DIR="/data/local/tmp/codex_logitech_g2_gadget"
DEVICE_PROXY_ZIP="/data/local/tmp/HidReportProxy.zip"
DEVICE_REPLAY_ZIP="/data/local/tmp/HidppReplayEmulator.zip"
DEVICE_REPLAY_TSV="/data/local/tmp/codex_hidpp_replay.tsv"
DEVICE_INPUT_ZIP="/data/local/tmp/HidInputForwarder.zip"
DEVICE_NATIVE_BIN="/data/local/tmp/native_hid_bridge"
DEVICE_RUN_MARKER="/data/local/tmp/codex_logitech_g2_run_id"

mkdir -p "$OUT_DIR/descriptors"

hex_to_bin() {
  local name="$1"
  local hex="$2"
  printf '%s\n' "$hex" | tr -d ' \n\t' | xxd -r -p > "$OUT_DIR/descriptors/$name.bin"
}

hex_to_bin mouse '05010902a1010901a100951075011500250105091901291081029502751016018026ff7f0501093009318106950175081581257f093881069501050c0a38028106c00600ff09f175089505150026ff008100c0'
hex_to_bin keyboard '05010906a1018501050719e029e7150025017501950881029505050819012905910295017503910395707501050719042973810295051987298b81029503199029928102c0050c0901a101850395027510150126ff0219012aff028100c005010980a10185049501750215012503098209810983810075068103c0'
hex_to_bin hidpp '0600ff0901a101851095067508150026ff000901810009019100c00600ff0902a101851195137508150026ff000902810009029100c0'
hex_to_bin cherry_keyboard '05010906a101050719e029e71500250175019508810295017508810195057501050819012905910295017503910195067508150026ff00050719002aff008100050c09001580257f95407508b102c0'

cat > "$OUT_DIR/device-script.sh" <<'SH'
#!/system/bin/sh
set -u

DURATION="${1:-45}"
ENABLE_SHELL_PROXY="${2:-0}"
ENABLE_JAVA_PROXY="${3:-0}"
ENABLE_HIDPP_REPLAY="${4:-0}"
ENABLE_INPUT_FORWARD="${5:-0}"
ENABLE_NATIVE_BRIDGE="${6:-0}"
MOUSE_FORWARD_MODE="${7:-aggregate}"
ENABLE_EXTERNAL_KEYBOARD="${8:-0}"
ALLOW_UNSAFE_SHELL_PROXY="${9:-0}"
EXTERNAL_KEYBOARD_MODE="${10:-translate}"
ALLOW_UNSAFE_HIDPP_PROXY="${11:-0}"
RESTORE_AFTER_TEST="${12:-1}"
ENABLE_SYNTH_WAKE="${13:-0}"
SYNTH_WAKE_DELAY_MS="${14:-22000}"
SYNTH_WAKE_REPEAT="${15:-3}"
SYNTH_WAKE_INTERVAL_MS="${16:-40}"
RUN_ID="${17:-unknown}"
INPUT_FORWARD_DELAY_MS="${18:-0}"
HIDPP_DEVICE_PRESENT_AFTER_PINGS="${19:-1}"
ENABLE_HIDPP_REAL_FALLBACK="${20:-0}"
HIDPP_REAL_HIDRAW="${21:-/dev/hidraw2}"
HIDPP_REAL_TIMEOUT_MS="${22:-220}"
USB_STAGE_SYNC="${23:-1}"
USB_COOLDOWN_BEFORE_START_MS="${24:-5000}"
G1="/config/usb_gadget/g1"
G="/config/usb_gadget/codex_logi"
C="$G/configs/c.1"
WORK="/data/local/tmp/codex_logitech_g2_gadget"
LOG="/data/local/tmp/codex_logitech_g2_gadget_test.log"
STATE="/data/local/tmp/codex_logitech_g2_state"

log() {
  echo "$(date '+%Y-%m-%d %H:%M:%S') $*" >> "$LOG"
}

stage() {
  echo "$1" > "$STATE/stage" 2>/dev/null || true
  log "stage=$1"
  [ "$USB_STAGE_SYNC" = "1" ] && sync
}

sleep_ms_ceil() {
  ms="${1:-0}"
  [ "$ms" -le 0 ] && return
  seconds=$(((ms + 999) / 1000))
  sleep "$seconds"
}

dmesg_tail() {
  log "dmesg tail begin"
  dmesg | tail -120 >> "$LOG" 2>&1 || true
  log "dmesg tail end"
}

remove_gadget() {
  if [ -d "$G" ]; then
    echo "" > "$G/UDC" 2>> "$LOG" || true
    for l in "$C"/*; do
      [ -L "$l" ] && rm -f "$l" >> "$LOG" 2>&1 || true
    done
    rmdir "$G/functions/hid.usb3" "$G/functions/hid.usb2" "$G/functions/hid.usb1" "$G/functions/hid.usb0" 2>> "$LOG" || true
    rmdir "$C/strings/0x409" 2>> "$LOG" || true
    rmdir "$C/strings" 2>> "$LOG" || true
    rmdir "$C" 2>> "$LOG" || true
    rmdir "$G/strings/0x409" 2>> "$LOG" || true
    rmdir "$G/configs/c.1/strings/0x409" "$G/configs/c.1/strings" "$G/configs/c.1" 2>> "$LOG" || true
    rmdir "$G/configs" "$G/functions" "$G/strings" "$G/os_desc" 2>> "$LOG" || true
    rmdir "$G" 2>> "$LOG" || true
  fi
}

stop_proxies() {
  if [ ! -f "$STATE/proxy_pids" ]; then
    return
  fi
  for p in $(cat "$STATE/proxy_pids" 2>/dev/null); do
    kill "$p" 2>> "$LOG" || true
  done
  for p in $(cat "$STATE/proxy_pids" 2>/dev/null); do
    for i in 1 2 3; do
      kill -0 "$p" 2>/dev/null || break
      sleep 1
    done
    if kill -0 "$p" 2>/dev/null; then
      log "proxy pid=$p did not exit after SIGTERM; sending SIGKILL"
      kill -9 "$p" 2>> "$LOG" || true
    fi
  done
}

restore() {
  log "restore begin"
  stop_proxies
  remove_gadget
  if [ -f "$STATE/g1_udc" ]; then
    UDC="$(cat "$STATE/g1_udc" 2>/dev/null || true)"
    if [ -n "$UDC" ]; then
      if [ -f "$STATE/sys_usb_config" ]; then
        setprop sys.usb.config "$(cat "$STATE/sys_usb_config" 2>/dev/null || echo adb)" 2>> "$LOG" || true
      else
        setprop sys.usb.config adb 2>> "$LOG" || true
      fi
      start adbd 2>> "$LOG" || true
      sleep 1
      if [ -z "$(cat "$G1/UDC" 2>/dev/null || true)" ]; then
        echo "$UDC" > "$G1/UDC" 2>> "$LOG" || true
      fi
    fi
  fi
  log "restore end g1_udc=$(cat "$G1/UDC" 2>/dev/null || true) sys.usb.config=$(getprop sys.usb.config 2>/dev/null || true) sys.usb.state=$(getprop sys.usb.state 2>/dev/null || true)"
}

trap restore EXIT HUP INT TERM

rm -rf "$STATE"
mkdir -p "$STATE"
: > "$LOG"
log "test begin duration=$DURATION restore_after_test=$RESTORE_AFTER_TEST enable_shell_proxy=$ENABLE_SHELL_PROXY allow_unsafe_shell_proxy=$ALLOW_UNSAFE_SHELL_PROXY enable_java_proxy=$ENABLE_JAVA_PROXY allow_unsafe_hidpp_proxy=$ALLOW_UNSAFE_HIDPP_PROXY enable_hidpp_replay=$ENABLE_HIDPP_REPLAY enable_input_forward=$ENABLE_INPUT_FORWARD enable_native_bridge=$ENABLE_NATIVE_BRIDGE mouse_forward_mode=$MOUSE_FORWARD_MODE enable_synth_wake=$ENABLE_SYNTH_WAKE synth_wake_delay_ms=$SYNTH_WAKE_DELAY_MS synth_wake_repeat=$SYNTH_WAKE_REPEAT synth_wake_interval_ms=$SYNTH_WAKE_INTERVAL_MS enable_external_keyboard=$ENABLE_EXTERNAL_KEYBOARD external_keyboard_mode=$EXTERNAL_KEYBOARD_MODE"
log "run_id=$RUN_ID input_forward_delay_ms=$INPUT_FORWARD_DELAY_MS hidpp_device_present_after_pings=$HIDPP_DEVICE_PRESENT_AFTER_PINGS enable_hidpp_real_fallback=$ENABLE_HIDPP_REAL_FALLBACK hidpp_real_hidraw=$HIDPP_REAL_HIDRAW hidpp_real_timeout_ms=$HIDPP_REAL_TIMEOUT_MS usb_stage_sync=$USB_STAGE_SYNC usb_cooldown_before_start_ms=$USB_COOLDOWN_BEFORE_START_MS"
sync
stage "cooldown-before-start"
sleep_ms_ceil "$USB_COOLDOWN_BEFORE_START_MS"
POST_INPUT_SLEEP_DURATION="$DURATION"

stage "save-stock-state"
cat "$G1/UDC" > "$STATE/g1_udc" 2>> "$LOG" || true
getprop sys.usb.config > "$STATE/sys_usb_config" 2>> "$LOG" || true
UDC="$(cat "$STATE/g1_udc" 2>/dev/null || true)"
log "saved g1_udc=$UDC"
if [ -z "$UDC" ]; then
  log "no UDC on g1; abort"
  exit 1
fi

log "saved sys.usb.config=$(cat "$STATE/sys_usb_config" 2>/dev/null || true) sys.usb.state=$(getprop sys.usb.state 2>/dev/null || true)"
stage "disable-adb-function"
setprop sys.usb.config none 2>> "$LOG" || true
stop adbd 2>> "$LOG" || true
sleep 1

stage "unbind-g1"
echo "" > "$G1/UDC"
log "g1 unbound now=$(cat "$G1/UDC" 2>/dev/null || true)"
sync
for i in 1 2 3; do
  [ -z "$(cat "$G1/UDC" 2>/dev/null || true)" ] && break
  sleep 1
done
log "udc after unbind wait g1=$(cat "$G1/UDC" 2>/dev/null || true) available=$(ls /sys/class/udc 2>/dev/null || true)"

stage "cleanup-old-codex-logi"
remove_gadget
if [ -d "$G" ]; then
  log "codex_logi cleanup incomplete; abort before creating a new gadget"
  find "$G" -maxdepth 3 -type d -o -type l >> "$LOG" 2>&1 || true
  exit 1
fi

stage "create-codex-logi-root"
mkdir "$G"
mkdir "$G/strings/0x409"
mkdir "$C" "$C/strings/0x409"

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
echo "RQR_12_11_6_29" > "$C/strings/0x409/configuration"
echo 0xa0 > "$C/bmAttributes"
echo 49 > "$C/MaxPower"

stage "create-hid-functions"
mkdir "$G/functions/hid.usb0"
echo 1 > "$G/functions/hid.usb0/subclass"
echo 2 > "$G/functions/hid.usb0/protocol"
echo 13 > "$G/functions/hid.usb0/report_length"
echo 1 > "$G/functions/hid.usb0/no_out_endpoint" 2>> "$LOG" || true
cat "$WORK/mouse.bin" > "$G/functions/hid.usb0/report_desc"

mkdir "$G/functions/hid.usb1"
echo 1 > "$G/functions/hid.usb1/subclass"
echo 1 > "$G/functions/hid.usb1/protocol"
echo 17 > "$G/functions/hid.usb1/report_length"
echo 1 > "$G/functions/hid.usb1/no_out_endpoint" 2>> "$LOG" || true
cat "$WORK/keyboard.bin" > "$G/functions/hid.usb1/report_desc"

mkdir "$G/functions/hid.usb2"
echo 0 > "$G/functions/hid.usb2/subclass"
echo 0 > "$G/functions/hid.usb2/protocol"
echo 20 > "$G/functions/hid.usb2/report_length"
echo 1 > "$G/functions/hid.usb2/no_out_endpoint" 2>> "$LOG" || true
cat "$WORK/hidpp.bin" > "$G/functions/hid.usb2/report_desc"

if [ "$ENABLE_EXTERNAL_KEYBOARD" = "1" ] && [ "$EXTERNAL_KEYBOARD_MODE" = "extra-interface" ]; then
  mkdir "$G/functions/hid.usb3"
  echo 1 > "$G/functions/hid.usb3/subclass"
  echo 1 > "$G/functions/hid.usb3/protocol"
  echo 64 > "$G/functions/hid.usb3/report_length"
  echo 1 > "$G/functions/hid.usb3/no_out_endpoint" 2>> "$LOG" || true
  cat "$WORK/cherry_keyboard.bin" > "$G/functions/hid.usb3/report_desc"
fi

(
  cd "$G" || exit 1
  ln -s functions/hid.usb0 configs/c.1/hid.usb0
  ln -s functions/hid.usb1 configs/c.1/hid.usb1
  ln -s functions/hid.usb2 configs/c.1/hid.usb2
  if [ "$ENABLE_EXTERNAL_KEYBOARD" = "1" ] && [ "$EXTERNAL_KEYBOARD_MODE" = "extra-interface" ]; then
    ln -s functions/hid.usb3 configs/c.1/hid.usb3
  fi
)

log "codex_logi tree before bind"
find "$G" -maxdepth 3 -type d -o -type l >> "$LOG" 2>&1 || true
ls -la "$C" >> "$LOG" 2>&1 || true

stage "bind-codex-logi"
bind_rc=1
for i in 1 2 3; do
  echo "" > "$G1/UDC" 2>> "$LOG" || true
  echo "" > "$G/UDC" 2>> "$LOG" || true
  echo "$UDC" > "$G/UDC" 2>> "$LOG"
  bind_rc=$?
  log "bind attempt=$i rc=$bind_rc codex_logi_udc=$(cat "$G/UDC" 2>/dev/null || true)"
  sync
  [ "$bind_rc" -eq 0 ] && break
  sleep 1
done
if [ "$bind_rc" -ne 0 ]; then
  dmesg_tail
  exit 1
fi
stage "codex-logi-bound"
ls -l /dev/hidg* >> "$LOG" 2>&1 || true

: > "$STATE/proxy_pids"
if [ "$ENABLE_NATIVE_BRIDGE" = "1" ]; then
  if [ -f /data/local/tmp/native_hid_bridge ]; then
    args="--duration $DURATION --log /data/local/tmp/codex_native_hid_bridge.log"
    if [ "$ENABLE_HIDPP_REPLAY" = "1" ] && [ -e /dev/hidg2 ] && [ -f /data/local/tmp/codex_hidpp_replay.tsv ]; then
      args="$args --hidpp-gadget /dev/hidg2 --hidpp-replay /data/local/tmp/codex_hidpp_replay.tsv"
    fi
    if [ "$ENABLE_INPUT_FORWARD" = "1" ]; then
      if [ "$MOUSE_FORWARD_MODE" = "raw" ]; then
        args="$args --pair /dev/hidraw0:/dev/hidg0:13:0"
      elif [ "$MOUSE_FORWARD_MODE" = "raw-1ms" ]; then
        args="$args --pair /dev/hidraw0:/dev/hidg0:13:1"
      else
        args="$args --mouse-pair /dev/hidraw0:/dev/hidg0:4"
      fi
      if [ "$ENABLE_EXTERNAL_KEYBOARD" = "1" ] && [ "$EXTERNAL_KEYBOARD_MODE" = "translate" ] && [ -e /dev/hidraw3 ] && [ -e /dev/hidg1 ]; then
        args="$args --keyboard8-to-logi17 /dev/hidraw3:/dev/hidg1:0"
      elif [ "$ENABLE_EXTERNAL_KEYBOARD" = "1" ] && [ "$EXTERNAL_KEYBOARD_MODE" = "extra-interface" ] && [ -e /dev/hidraw3 ] && [ -e /dev/hidg3 ]; then
        args="$args --pair /dev/hidraw3:/dev/hidg3:64:0"
      elif [ "$ENABLE_EXTERNAL_KEYBOARD" = "1" ]; then
        log "missing external keyboard prerequisites mode=$EXTERNAL_KEYBOARD_MODE hidraw3=$(ls -l /dev/hidraw3 2>/dev/null || true) hidg1=$(ls -l /dev/hidg1 2>/dev/null || true) hidg3=$(ls -l /dev/hidg3 2>/dev/null || true)"
      fi
    fi
    chmod 755 /data/local/tmp/native_hid_bridge 2>> "$LOG" || true
    /data/local/tmp/native_hid_bridge $args >> "$LOG" 2>&1 &
    echo $! >> "$STATE/proxy_pids"
    log "native bridge pid=$! args=$args"
    sleep 1
    kill -0 "$!" 2>> "$LOG" || log "native bridge exited early"
  else
    log "missing native bridge binary"
  fi
elif [ "$ENABLE_SHELL_PROXY" = "1" ]; then
  if [ "$ALLOW_UNSAFE_SHELL_PROXY" != "1" ]; then
    log "shell proxy requested but blocked; set ALLOW_UNSAFE_SHELL_PROXY=1 to run the known-unsafe cat proxy"
  else
    for pair in "0 0" "1 1" "2 2"; do
      set -- $pair
      hidg="/dev/hidg$1"
      hidraw="/dev/hidraw$2"
      if [ -e "$hidg" ] && [ -e "$hidraw" ]; then
        cat "$hidraw" > "$hidg" 2>> "$LOG" &
        echo $! >> "$STATE/proxy_pids"
        log "proxy $hidraw -> $hidg pid=$!"
        cat "$hidg" > "$hidraw" 2>> "$LOG" &
        echo $! >> "$STATE/proxy_pids"
        log "proxy $hidg -> $hidraw pid=$!"
      else
        log "missing proxy node hidg=$hidg hidraw=$hidraw"
      fi
    done
  fi
elif [ "$ENABLE_JAVA_PROXY" = "1" ]; then
  if [ "$ALLOW_UNSAFE_HIDPP_PROXY" != "1" ]; then
    log "java HID++ proxy requested but blocked after kernel_panic; set ALLOW_UNSAFE_HIDPP_PROXY=1 for this known-unsafe experiment"
  elif [ -e /dev/hidg2 ] && [ -e /dev/hidraw2 ] && [ -f /data/local/tmp/HidReportProxy.zip ]; then
    CLASSPATH=/data/local/tmp/HidReportProxy.zip app_process /system/bin HidReportProxy \
      --duration "$DURATION" \
      --log /data/local/tmp/codex_hid_report_proxy.log \
      --pair /dev/hidraw2:/dev/hidg2:64 \
      >> "$LOG" 2>&1 &
    echo $! >> "$STATE/proxy_pids"
    log "java proxy hidraw2 <-> hidg2 pid=$!"
  else
    log "missing java proxy prerequisites hidg2=$(ls -l /dev/hidg2 2>/dev/null || true) hidraw2=$(ls -l /dev/hidraw2 2>/dev/null || true) zip=$(ls -l /data/local/tmp/HidReportProxy.zip 2>/dev/null || true)"
  fi
elif [ "$ENABLE_HIDPP_REPLAY" = "1" ]; then
  if [ -e /dev/hidg2 ] && [ -f /data/local/tmp/HidppReplayEmulator.zip ] && [ -f /data/local/tmp/codex_hidpp_replay.tsv ]; then
    replay_args="--duration $DURATION --log /data/local/tmp/codex_hidpp_replay_emulator.log --gadget /dev/hidg2 --replay /data/local/tmp/codex_hidpp_replay.tsv --device-present-after-pings $HIDPP_DEVICE_PRESENT_AFTER_PINGS"
    if [ "$ENABLE_HIDPP_REAL_FALLBACK" = "1" ]; then
      replay_args="$replay_args --proxy-unknown-to-real --real-hidraw $HIDPP_REAL_HIDRAW --real-timeout-ms $HIDPP_REAL_TIMEOUT_MS"
    fi
    CLASSPATH=/data/local/tmp/HidppReplayEmulator.zip app_process /system/bin HidppReplayEmulator \
      $replay_args \
      >> "$LOG" 2>&1 &
    echo $! >> "$STATE/proxy_pids"
    log "hidpp replay emulator hidg2 pid=$! args=$replay_args"
  else
    log "missing replay prerequisites hidg2=$(ls -l /dev/hidg2 2>/dev/null || true) zip=$(ls -l /data/local/tmp/HidppReplayEmulator.zip 2>/dev/null || true) replay=$(ls -l /data/local/tmp/codex_hidpp_replay.tsv 2>/dev/null || true)"
  fi
else
  log "shell proxy disabled; descriptor-only test"
fi

if [ "$ENABLE_INPUT_FORWARD" = "1" ] && [ "$ENABLE_NATIVE_BRIDGE" != "1" ]; then
  if [ "$INPUT_FORWARD_DELAY_MS" != "0" ]; then
    log "delaying input forward by ${INPUT_FORWARD_DELAY_MS}ms"
    sleep_seconds=$((INPUT_FORWARD_DELAY_MS / 1000))
    sleep_remainder=$((INPUT_FORWARD_DELAY_MS % 1000))
    [ "$sleep_seconds" -gt 0 ] && sleep "$sleep_seconds"
    [ "$sleep_remainder" -gt 0 ] && sleep 1
    actual_sleep_seconds="$sleep_seconds"
    [ "$sleep_remainder" -gt 0 ] && actual_sleep_seconds=$((actual_sleep_seconds + 1))
    if [ "$DURATION" != "0" ]; then
      if [ "$actual_sleep_seconds" -lt "$DURATION" ]; then
        POST_INPUT_SLEEP_DURATION=$((DURATION - actual_sleep_seconds))
      else
        POST_INPUT_SLEEP_DURATION=1
      fi
    fi
  fi
  if [ -e /dev/hidg0 ] && [ -e /dev/hidraw0 ] && [ -f /data/local/tmp/HidInputForwarder.zip ]; then
    input_args="$(if [ "$MOUSE_FORWARD_MODE" = "none" ]; then echo; elif [ "$MOUSE_FORWARD_MODE" = "raw" ]; then echo --pair /dev/hidraw0:/dev/hidg0:13:0; elif [ "$MOUSE_FORWARD_MODE" = "raw-1ms" ]; then echo --pair /dev/hidraw0:/dev/hidg0:13:1; else echo --mouse-pair /dev/hidraw0:/dev/hidg0:4; fi)"
    if [ "$ENABLE_EXTERNAL_KEYBOARD" = "1" ] && [ "$EXTERNAL_KEYBOARD_MODE" = "translate" ] && [ -e /dev/hidg1 ] && [ -e /dev/hidraw3 ]; then
      input_args="$input_args --keyboard8-to-logi17 /dev/hidraw3:/dev/hidg1:0"
    elif [ "$ENABLE_EXTERNAL_KEYBOARD" = "1" ] && [ "$EXTERNAL_KEYBOARD_MODE" = "extra-interface" ] && [ -e /dev/hidg3 ] && [ -e /dev/hidraw3 ]; then
      input_args="$input_args --pair /dev/hidraw3:/dev/hidg3:64:0"
    elif [ "$ENABLE_EXTERNAL_KEYBOARD" = "1" ]; then
      log "missing external keyboard prerequisites mode=$EXTERNAL_KEYBOARD_MODE hidg1=$(ls -l /dev/hidg1 2>/dev/null || true) hidg3=$(ls -l /dev/hidg3 2>/dev/null || true) hidraw3=$(ls -l /dev/hidraw3 2>/dev/null || true)"
    fi
    if [ "$ENABLE_SYNTH_WAKE" = "1" ]; then
      input_args="$input_args --wake-mouse /dev/hidg0:$SYNTH_WAKE_DELAY_MS:$SYNTH_WAKE_REPEAT:$SYNTH_WAKE_INTERVAL_MS"
    fi
    if [ -n "$input_args" ]; then
      CLASSPATH=/data/local/tmp/HidInputForwarder.zip app_process /system/bin HidInputForwarder \
        --duration "$POST_INPUT_SLEEP_DURATION" \
        --log /data/local/tmp/codex_hid_input_forwarder.log \
        $input_args \
        >> "$LOG" 2>&1 &
      echo $! >> "$STATE/proxy_pids"
      log "input forwarder pid=$! args=$input_args"
    else
      log "input forward requested but no input pairs selected"
    fi
  else
    log "missing input forward prerequisites hidg=$(ls -l /dev/hidg0 /dev/hidg1 /dev/hidg3 2>/dev/null || true) hidraw=$(ls -l /dev/hidraw0 /dev/hidraw3 2>/dev/null || true) zip=$(ls -l /data/local/tmp/HidInputForwarder.zip 2>/dev/null || true)"
  fi
elif [ "$ENABLE_INPUT_FORWARD" = "1" ]; then
  log "java input forwarder skipped because native bridge owns input forwarding"
fi

if [ "$DURATION" = "0" ]; then
  log "duration=0; running until killed"
  while true; do sleep 3600; done
else
  sleep "$POST_INPUT_SLEEP_DURATION"
fi
log "duration elapsed"
if [ "$RESTORE_AFTER_TEST" = "1" ]; then
  restore
  trap - EXIT HUP INT TERM
else
  log "leaving codex_logi active; restore manually or reboot to recover stock g1"
  trap - EXIT
fi
exit 0
SH

chmod +x "$OUT_DIR/device-script.sh"

"$ADB" shell "mkdir -p $DEVICE_DIR"
"$ADB" push "$OUT_DIR/descriptors/mouse.bin" "$DEVICE_DIR/mouse.bin" > "$OUT_DIR/push-mouse.txt"
"$ADB" push "$OUT_DIR/descriptors/keyboard.bin" "$DEVICE_DIR/keyboard.bin" > "$OUT_DIR/push-keyboard.txt"
"$ADB" push "$OUT_DIR/descriptors/hidpp.bin" "$DEVICE_DIR/hidpp.bin" > "$OUT_DIR/push-hidpp.txt"
if [ "$ENABLE_EXTERNAL_KEYBOARD" = "1" ] && [ "$EXTERNAL_KEYBOARD_MODE" = "extra-interface" ]; then
  "$ADB" push "$OUT_DIR/descriptors/cherry_keyboard.bin" "$DEVICE_DIR/cherry_keyboard.bin" > "$OUT_DIR/push-cherry-keyboard.txt"
fi
"$ADB" push "$OUT_DIR/device-script.sh" "$DEVICE_SCRIPT" > "$OUT_DIR/push-script.txt"
if [ "$ENABLE_JAVA_PROXY" = "1" ]; then
  if [ ! -f "$ROOT_DIR/build/hid-report-proxy/HidReportProxy.zip" ]; then
    "$ROOT_DIR/tools/build_hid_report_proxy.sh" > "$OUT_DIR/build-hid-report-proxy.txt"
  fi
  "$ADB" push "$ROOT_DIR/build/hid-report-proxy/HidReportProxy.zip" "$DEVICE_PROXY_ZIP" > "$OUT_DIR/push-hid-report-proxy.txt"
fi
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
  if [ ! -f "$HIDPP_REPLAY_TSV" ]; then
    echo "missing $HIDPP_REPLAY_TSV; generate it from a prior HID++ proxy log first" >&2
    exit 1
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
if [ "$ENABLE_NATIVE_BRIDGE" = "1" ]; then
  if [ ! -f "$ROOT_DIR/build/native-hid-bridge/native_hid_bridge-armeabi-v7a" ]; then
    "$ROOT_DIR/tools/build_native_hid_bridge.sh" > "$OUT_DIR/build-native-hid-bridge.txt"
  fi
  "$ADB" push "$ROOT_DIR/build/native-hid-bridge/native_hid_bridge-armeabi-v7a" "$DEVICE_NATIVE_BIN" > "$OUT_DIR/push-native-hid-bridge.txt"
fi

"$ADB" shell "/debug_ramdisk/magisk su -c 'echo $STAMP > $DEVICE_RUN_MARKER; rm -f $DEVICE_LOG /data/local/tmp/codex_hid_report_proxy.log /data/local/tmp/codex_hidpp_replay_emulator.log /data/local/tmp/codex_hid_input_forwarder.log /data/local/tmp/codex_native_hid_bridge.log /data/local/tmp/codex_logitech_g2_nohup.log; sync; stat -c \"%y:%s:%n\" $DEVICE_SCRIPT $DEVICE_INPUT_ZIP $DEVICE_REPLAY_TSV $DEVICE_RUN_MARKER 2>/dev/null; cat $DEVICE_RUN_MARKER'" > "$OUT_DIR/device-prelaunch.txt" || true

"$ADB" shell "/debug_ramdisk/magisk su -c 'chmod 755 $DEVICE_SCRIPT; setsid nohup sh $DEVICE_SCRIPT $DURATION $ENABLE_SHELL_PROXY $ENABLE_JAVA_PROXY $ENABLE_HIDPP_REPLAY $ENABLE_INPUT_FORWARD $ENABLE_NATIVE_BRIDGE $MOUSE_FORWARD_MODE $ENABLE_EXTERNAL_KEYBOARD $ALLOW_UNSAFE_SHELL_PROXY $EXTERNAL_KEYBOARD_MODE $ALLOW_UNSAFE_HIDPP_PROXY $RESTORE_AFTER_TEST $ENABLE_SYNTH_WAKE $SYNTH_WAKE_DELAY_MS $SYNTH_WAKE_REPEAT $SYNTH_WAKE_INTERVAL_MS $STAMP $INPUT_FORWARD_DELAY_MS $HIDPP_DEVICE_PRESENT_AFTER_PINGS $ENABLE_HIDPP_REAL_FALLBACK $HIDPP_REAL_HIDRAW $HIDPP_REAL_TIMEOUT_MS $USB_STAGE_SYNC $USB_COOLDOWN_BEFORE_START_MS >/data/local/tmp/codex_logitech_g2_nohup.log 2>&1 &'"

end=$((SECONDS + DURATION + 18))
i=0
while [ "$SECONDS" -lt "$end" ]; do
  i=$((i + 1))
  ioreg -p IOUSB -l -w0 > "$OUT_DIR/mac-ioreg-$i.txt" || true
  egrep -i 'Logitech|USB Receiver|046d|c54d|IOUSBHostInterface|AppleUserHID|HID|C3APRO|VIA Labs|Generic USB2' "$OUT_DIR/mac-ioreg-$i.txt" > "$OUT_DIR/mac-interesting-$i.txt" || true
  hidutil list > "$OUT_DIR/mac-hidutil-$i.txt" 2>/dev/null || true
  egrep -i 'Logitech|USB Receiver|046d|c54d' "$OUT_DIR/mac-hidutil-$i.txt" > "$OUT_DIR/mac-hidutil-interesting-$i.txt" || true
  sleep 3
done

"$ADB" wait-for-device || true
"$ADB" devices -l > "$OUT_DIR/adb-devices-after.txt" || true
"$ADB" shell "/debug_ramdisk/magisk su -c 'echo ---run-marker---; cat $DEVICE_RUN_MARKER 2>/dev/null; echo ---stage---; cat /data/local/tmp/codex_logitech_g2_state/stage 2>/dev/null; echo ---stat---; stat -c \"%y:%s:%n\" $DEVICE_LOG /data/local/tmp/codex_hid_report_proxy.log /data/local/tmp/codex_hidpp_replay_emulator.log /data/local/tmp/codex_hid_input_forwarder.log /data/local/tmp/codex_native_hid_bridge.log /data/local/tmp/codex_logitech_g2_nohup.log 2>/dev/null; echo ---test-log---; cat $DEVICE_LOG 2>/dev/null; echo ---proxy-log---; cat /data/local/tmp/codex_hid_report_proxy.log 2>/dev/null; echo ---replay-log---; cat /data/local/tmp/codex_hidpp_replay_emulator.log 2>/dev/null; echo ---input-log---; cat /data/local/tmp/codex_hid_input_forwarder.log 2>/dev/null; echo ---native-log---; cat /data/local/tmp/codex_native_hid_bridge.log 2>/dev/null; echo ---nohup---; cat /data/local/tmp/codex_logitech_g2_nohup.log 2>/dev/null; echo ---g1---; cat /config/usb_gadget/g1/idVendor /config/usb_gadget/g1/idProduct /config/usb_gadget/g1/strings/0x409/product /config/usb_gadget/g1/UDC 2>/dev/null; ls -la /config/usb_gadget/g1/configs/b.1 2>/dev/null; ls -la /config/usb_gadget/codex_logi 2>/dev/null || true; ls -l /dev/hidg* 2>/dev/null || true'" > "$OUT_DIR/device-after.txt" || true
ioreg -p IOUSB -l -w0 > "$OUT_DIR/mac-ioreg-after.txt" || true
egrep -i 'Logitech|USB Receiver|046d|c54d|IOUSBHostInterface|AppleUserHID|HID|C3APRO|VIA Labs|Generic USB2' "$OUT_DIR/mac-ioreg-after.txt" > "$OUT_DIR/mac-interesting-after.txt" || true

echo "$OUT_DIR"
