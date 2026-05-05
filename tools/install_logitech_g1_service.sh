#!/usr/bin/env bash
set -euo pipefail

# 安装 Magisk 开机服务：把 g1 常驻切成 Logitech receiver 形态。
# 需要 ADB 可用，通常要先重启显示器回 stock g1，或使用无线 ADB。

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ADB="${ADB:-/Users/cuijianxiong/Library/Android/sdk/platform-tools/adb}"
BUILD_DIR="$ROOT_DIR/build/logitech-g1-service"
BASE="/data/adb/codex-logitech-g1"
SERVICE="/data/adb/service.d/99-codex-logitech-g1.sh"

mkdir -p "$BUILD_DIR"

hex_to_bin() {
  local name="$1"
  local hex="$2"
  printf '%s\n' "$hex" | tr -d ' \n\t' | xxd -r -p > "$BUILD_DIR/$name.bin"
}

hex_to_bin mouse '05010902a1010901a100951075011500250105091901291081029502751016018026ff7f0501093009318106950175081581257f093881069501050c0a38028106c00600ff09f175089505150026ff008100c0'
hex_to_bin keyboard '05010906a1018501050719e029e7150025017501950881029505050819012905910295017503910395707501050719042973810295051987298b81029503199029928102c0050c0901a101850395027510150126ff0219012aff028100c005010980a10185049501750215012503098209810983810075068103c0'
hex_to_bin hidpp '0600ff0901a101851095067508150026ff000901810009019100c00600ff0902a101851195137508150026ff000902810009029100c0'

"$ROOT_DIR/tools/build_hidpp_replay_emulator.sh" >/dev/null
"$ROOT_DIR/tools/build_hid_input_forwarder.sh" >/dev/null
ANDROID_ABI=arm64-v8a "$ROOT_DIR/tools/build_native_hid_bridge.sh" >/dev/null
ANDROID_ABI=armeabi-v7a "$ROOT_DIR/tools/build_native_hid_bridge.sh" >/dev/null

if [ -f "$ROOT_DIR/build/hidpp-replay-active.tsv" ]; then
  cp "$ROOT_DIR/build/hidpp-replay-active.tsv" "$BUILD_DIR/codex_hidpp_replay.tsv"
elif [ -f "$ROOT_DIR/build/hidpp-replay-merged.tsv" ]; then
  cp "$ROOT_DIR/build/hidpp-replay-merged.tsv" "$BUILD_DIR/codex_hidpp_replay.tsv"
else
  cp "$ROOT_DIR/build/hidpp-replay-from-174428.tsv" "$BUILD_DIR/codex_hidpp_replay.tsv"
fi

cat > "$BUILD_DIR/99-codex-logitech-g1.sh" <<'SH'
#!/system/bin/sh

BASE="/data/adb/codex-logitech-g1"
LOG="$BASE/service.log"
STATE="$BASE/state"
G="/config/usb_gadget/g1"
C="$G/configs/b.1"
UDC_NAME=""
INPUT_GATE_FILE="$BASE/input_forward_enabled"
ENABLE_AUTOSTART_FILE="$BASE/enable_autostart"
ENABLE_ADB_GUARD_FILE="$BASE/enable_adb_guard"
ENABLE_NATIVE_INPUT_FILE="$BASE/enable_native_input"
AUTOSTART_DELAY_SECONDS_FILE="$BASE/autostart_delay_seconds"
AUTOSTART_READY_SETTLE_SECONDS_FILE="$BASE/autostart_ready_settle_seconds"
SOURCE_REBIND_ENABLED_FILE="$BASE/enable_source_rebind"
SOURCE_REBIND_DELAY_SECONDS_FILE="$BASE/source_rebind_delay_seconds"
MAX_LOG_BYTES=2097152
TRIM_LOG_BYTES=524288
ADB_GUARD_INTERVAL_SECONDS=1
SOURCE_REBIND_POLL_SECONDS=2
DEFAULT_AUTOSTART_MAX_WAIT_SECONDS=30
DEFAULT_AUTOSTART_READY_SETTLE_SECONDS=8
DEFAULT_SOURCE_REBIND_DELAY_SECONDS=3
FORCE_START=0

log() {
  echo "$(date '+%Y-%m-%d %H:%M:%S') $*" >> "$LOG"
}

trim_one_log() {
  f="$1"
  [ -f "$f" ] || return
  size="$(wc -c < "$f" 2>/dev/null || echo 0)"
  if [ "$size" -gt "$MAX_LOG_BYTES" ]; then
    tail -c "$TRIM_LOG_BYTES" "$f" > "$f.tmp" 2>/dev/null && mv "$f.tmp" "$f"
  fi
}

cleanup_logs() {
  trim_one_log "$BASE/service.log"
  trim_one_log "$BASE/hidpp.log"
  trim_one_log "$BASE/input.log"
  trim_one_log "$BASE/native-input.log"
}

stage() {
  mkdir -p "$STATE"
  echo "$1" > "$STATE/stage" 2>/dev/null || true
  log "stage=$1"
  sync
}

save_file() {
  src="$1"
  dst="$2"
  [ -e "$src" ] && cat "$src" > "$dst" 2>/dev/null || true
}

restore_file() {
  dst="$1"
  src="$2"
  [ -f "$src" ] && cat "$src" > "$dst" 2>> "$LOG" || true
}

unlink_config() {
  for l in "$C"/*; do
    [ -L "$l" ] && rm -f "$l" 2>> "$LOG" || true
  done
}

remove_codex_functions() {
  rmdir "$G/functions/hid.codex2" "$G/functions/hid.codex1" "$G/functions/hid.codex0" 2>> "$LOG" || true
}

stop_daemons() {
  [ -f "$STATE/proxy_pids" ] || return
  for p in $(cat "$STATE/proxy_pids" 2>/dev/null); do
    kill "$p" 2>> "$LOG" || true
  done
  sleep 1
  for p in $(cat "$STATE/proxy_pids" 2>/dev/null); do
    kill -0 "$p" 2>/dev/null && kill -9 "$p" 2>> "$LOG" || true
  done
  rm -f "$STATE/proxy_pids"
  rm -f "$STATE/hid_pids"
}

stop_hid_daemons() {
  [ -f "$STATE/hid_pids" ] || return
  for p in $(cat "$STATE/hid_pids" 2>/dev/null); do
    kill "$p" 2>> "$LOG" || true
  done
  sleep 1
  for p in $(cat "$STATE/hid_pids" 2>/dev/null); do
    kill -0 "$p" 2>/dev/null && kill -9 "$p" 2>> "$LOG" || true
  done
  rm -f "$STATE/hid_pids"
}

start_log_maintenance() {
  (
    while true; do
      cleanup_logs
      sync
      sleep 3600
    done
  ) >> "$LOG" 2>&1 &
  echo $! >> "$STATE/proxy_pids"
}

disable_usb_debugging() {
  settings put global adb_enabled 0 2>> "$LOG" || true
  settings put global adb_wifi_enabled 0 2>> "$LOG" || true
  setprop service.adb.tcp.port -1 2>> "$LOG" || true
  setprop persist.adb.tcp.port -1 2>> "$LOG" || true
  setprop sys.usb.config none 2>> "$LOG" || true
  stop adbd 2>> "$LOG" || true
}

start_adb_conflict_guard() {
  (
    while true; do
      adb_enabled="$(settings get global adb_enabled 2>/dev/null || echo 0)"
      adb_wifi_enabled="$(settings get global adb_wifi_enabled 2>/dev/null || echo 0)"
      usb_config="$(getprop sys.usb.config 2>/dev/null || true)"
      usb_state="$(getprop sys.usb.state 2>/dev/null || true)"
      adbd_state="$(getprop init.svc.adbd 2>/dev/null || true)"
      if [ "$adb_enabled" = "1" ] || [ "$adb_wifi_enabled" = "1" ] || [ "$adbd_state" = "running" ] || echo "$usb_config $usb_state" | grep -q adb; then
        log "adb conflict detected adb_enabled=$adb_enabled adb_wifi_enabled=$adb_wifi_enabled adbd=$adbd_state usb_config=$usb_config usb_state=$usb_state; disabling"
        disable_usb_debugging
      fi
      sleep "$ADB_GUARD_INTERVAL_SECONDS"
    done
  ) >> "$LOG" 2>&1 &
  echo $! >> "$STATE/proxy_pids"
}

source_signature() {
  current="$(settings get global com.realtek.tv_current_input_id 2>/dev/null || true)"
  previous="$(settings get global com.realtek.tv_previous_input_id 2>/dev/null || true)"
  tcl_current="$(getprop persist.vendor.tcl.current.input 2>/dev/null || true)"
  redirect="$(settings get global mouse_keyboard_redirect_status 2>/dev/null || true)"
  printf '%s|%s|%s|%s\n' "$current" "$previous" "$tcl_current" "$redirect"
}

host_input_active() {
  current="$(settings get global com.realtek.tv_current_input_id 2>/dev/null || true)"
  case "$current" in
    *".typecinput."*|*".dpinput."*)
      return 0
      ;;
  esac
  return 1
}

sync_input_gate_with_source() {
  if host_input_active; then
    if [ "$(cat "$INPUT_GATE_FILE" 2>/dev/null || true)" != "1" ]; then
      echo 1 > "$INPUT_GATE_FILE"
      log "input gate auto-enabled for host source source=$(source_signature)"
    fi
    return
  fi
  if [ "$(cat "$INPUT_GATE_FILE" 2>/dev/null || true)" != "0" ]; then
    echo 0 > "$INPUT_GATE_FILE"
    log "input gate auto-disabled for local/android source source=$(source_signature)"
  fi
}

autostart_ready_once() {
  [ "$(getprop sys.boot_completed 2>/dev/null)" = "1" ] || return 1
  [ -d "$G" ] && [ -d "$C" ] || return 1
  [ -n "$(cat "$G/UDC" 2>/dev/null || true)" ] || return 1

  current="$(settings get global com.realtek.tv_current_input_id 2>/dev/null || true)"
  tcl_current="$(getprop persist.vendor.tcl.current.input 2>/dev/null || true)"
  if { [ -z "$current" ] || [ "$current" = "null" ]; } && [ -z "$tcl_current" ]; then
    return 1
  fi
  return 0
}

save_stock_once() {
  [ -f "$STATE/idVendor" ] && return
  stage "save-stock-g1"
  save_file "$G/UDC" "$STATE/g1_udc"
  getprop sys.usb.config > "$STATE/sys_usb_config" 2>> "$LOG" || true
  for f in idVendor idProduct bcdDevice bcdUSB bDeviceClass bDeviceSubClass bDeviceProtocol bMaxPacketSize0; do
    save_file "$G/$f" "$STATE/$f"
  done
  save_file "$G/strings/0x409/manufacturer" "$STATE/manufacturer"
  save_file "$G/strings/0x409/product" "$STATE/product"
  save_file "$G/strings/0x409/serialnumber" "$STATE/serialnumber"
  rm -f "$STATE/orig_links" "$STATE"/link_*
  for l in "$C"/*; do
    if [ -L "$l" ]; then
      name="$(basename "$l")"
      echo "$name" >> "$STATE/orig_links"
      readlink "$l" > "$STATE/link_$name"
    fi
  done
}

restore_stock() {
  stage "restore-stock-begin"
  touch "$BASE/disabled"
  stop_daemons
  echo "" > "$G/UDC" 2>> "$LOG" || true
  unlink_config
  remove_codex_functions
  for f in idVendor idProduct bcdDevice bcdUSB bDeviceClass bDeviceSubClass bDeviceProtocol bMaxPacketSize0; do
    restore_file "$G/$f" "$STATE/$f"
  done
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
  setprop sys.usb.config "$(cat "$STATE/sys_usb_config" 2>/dev/null || echo adb)" 2>> "$LOG" || true
  start adbd 2>> "$LOG" || true
  sleep 1
  UDC_NAME="$(cat "$STATE/g1_udc" 2>/dev/null || true)"
  [ -n "$UDC_NAME" ] && echo "$UDC_NAME" > "$G/UDC" 2>> "$LOG" || true
  stage "restore-stock-end"
  log "restore complete udc=$(cat "$G/UDC" 2>/dev/null || true) sys.usb.config=$(getprop sys.usb.config)"
}

wait_ready() {
  stage "wait-boot"
  for i in $(seq 1 180); do
    [ "$(getprop sys.boot_completed)" = "1" ] && break
    sleep 1
  done
  stage "wait-g1"
  for i in $(seq 1 120); do
    [ -d "$G" ] && [ -d "$C" ] && UDC_NAME="$(cat "$G/UDC" 2>/dev/null || true)" && [ -n "$UDC_NAME" ] && break
    sleep 1
  done
  stage "wait-hidraw"
  for i in $(seq 1 120); do
    [ -e /dev/hidraw0 ] && [ -e /dev/hidraw2 ] && [ -e /dev/hidraw3 ] && break
    sleep 1
  done
}

create_function() {
  name="$1"
  subclass="$2"
  protocol="$3"
  length="$4"
  desc="$5"
  mkdir "$G/functions/$name" 2>> "$LOG" || true
  echo "$subclass" > "$G/functions/$name/subclass"
  echo "$protocol" > "$G/functions/$name/protocol"
  echo "$length" > "$G/functions/$name/report_length"
  echo 1 > "$G/functions/$name/no_out_endpoint" 2>> "$LOG" || true
  cat "$BASE/$desc" > "$G/functions/$name/report_desc"
}

activate() {
  if [ "$FORCE_START" != "1" ]; then
    [ -f "$BASE/disabled" ] && { log "disabled; exit"; exit 0; }
    [ -f "$ENABLE_AUTOSTART_FILE" ] || { log "autostart not enabled; exit"; exit 0; }
  fi
  rm -f "$BASE/disabled"
  cleanup_logs
  wait_ready
  save_stock_once
  stage "activate-unbind"
  disable_usb_debugging
  sleep 1
  echo "" > "$G/UDC" 2>> "$LOG"
  unlink_config
  remove_codex_functions

  stage "activate-configure"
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
  create_function hid.codex0 1 2 13 mouse.bin
  create_function hid.codex1 1 1 17 keyboard.bin
  create_function hid.codex2 0 0 20 hidpp.bin
  (cd "$G" && ln -s functions/hid.codex0 configs/b.1/codex0)
  (cd "$G" && ln -s functions/hid.codex1 configs/b.1/codex1)
  (cd "$G" && ln -s functions/hid.codex2 configs/b.1/codex2)
  sync

  stage "activate-bind"
  echo "$UDC_NAME" > "$G/UDC" 2>> "$LOG"
  sleep 1
  ls -l /dev/hidg* >> "$LOG" 2>&1 || true

  : > "$STATE/proxy_pids"
  : > "$STATE/hid_pids"
  start_log_maintenance
  if [ -f "$ENABLE_ADB_GUARD_FILE" ]; then
    start_adb_conflict_guard
  else
    log "adb guard disabled"
  fi
  stage "start-daemons"
  [ -f "$INPUT_GATE_FILE" ] || echo 1 > "$INPUT_GATE_FILE"
  sync_input_gate_with_source
  log "input gate file=$INPUT_GATE_FILE value=$(cat "$INPUT_GATE_FILE" 2>/dev/null || true)"
  start_hid_daemons
  start_source_rebind_watcher
  stage "active"
}

start_hid_daemons() {
  stop_hid_daemons
  CLASSPATH="$BASE/HidppReplayEmulator.zip" app_process /system/bin HidppReplayEmulator \
    --duration 0 \
    --log "$BASE/hidpp.log" \
    --gadget /dev/hidg2 \
    --replay "$BASE/codex_hidpp_replay.tsv" \
    --device-present-after-pings 1 \
    --proxy-unknown-to-real \
    --real-hidraw /dev/hidraw2 \
    --real-timeout-ms 220 \
    >> "$LOG" 2>&1 &
  echo $! >> "$STATE/proxy_pids"
  echo $! >> "$STATE/hid_pids"

  abi="$(getprop ro.product.cpu.abi 2>/dev/null || true)"
  native_bridge="$BASE/native_hid_bridge-armeabi-v7a"
  case "$abi" in
    arm64*|aarch64*) native_bridge="$BASE/native_hid_bridge-arm64-v8a" ;;
  esac
  if [ -f "$ENABLE_NATIVE_INPUT_FILE" ] && [ -x "$native_bridge" ]; then
    "$native_bridge" \
      --duration 0 \
      --log "$BASE/native-input.log" \
      --report-log-limit 16 \
      --gate-file "$INPUT_GATE_FILE" \
      --gate-check-ms 100 \
      --grab-logitech-input \
      --mouse-pair /dev/hidraw0:/dev/hidg0:0 \
      --keyboard8-to-logi17 /dev/hidraw3:/dev/hidg1:0 \
      >> "$LOG" 2>&1 &
    log "native input bridge launched abi=$abi path=$native_bridge"
  else
    CLASSPATH="$BASE/HidInputForwarder.zip" app_process /system/bin HidInputForwarder \
      --duration 0 \
      --log "$BASE/input.log" \
      --gate-file "$INPUT_GATE_FILE" \
      --gate-check-ms 200 \
      --mouse-pair /dev/hidraw0:/dev/hidg0:0 \
      --keyboard8-to-logi17 /dev/hidraw3:/dev/hidg1:0 \
      >> "$LOG" 2>&1 &
    if [ -f "$ENABLE_NATIVE_INPUT_FILE" ]; then
      log "java input forwarder fallback launched abi=$abi native_missing=$native_bridge"
    else
      log "java input forwarder launched abi=$abi native disabled"
    fi
  fi
  echo $! >> "$STATE/proxy_pids"
  echo $! >> "$STATE/hid_pids"
  log "hid daemons started pids=$(cat "$STATE/hid_pids" 2>/dev/null | tr '\n' ' ')"
}

rebind_logitech_g1() {
  reason="${1:-manual}"
  stage "rebind-$reason"
  stop_hid_daemons
  current_udc="$(cat "$G/UDC" 2>/dev/null || true)"
  [ -n "$current_udc" ] || current_udc="$(cat "$STATE/g1_udc" 2>/dev/null || true)"
  if [ -z "$current_udc" ]; then
    log "rebind skipped reason=$reason no udc"
    return 1
  fi
  echo "" > "$G/UDC" 2>> "$LOG" || true
  sleep 1
  echo "$current_udc" > "$G/UDC" 2>> "$LOG" || true
  sleep 1
  log "rebound reason=$reason udc=$current_udc source=$(source_signature)"
  start_hid_daemons
}

start_source_rebind_watcher() {
  [ -f "$SOURCE_REBIND_ENABLED_FILE" ] || { log "source rebind watcher disabled"; return; }
  (
    last="$(source_signature)"
    log "source rebind watcher start source=$last"
    while true; do
      [ -f "$BASE/disabled" ] && { log "source rebind watcher disabled marker; exit"; exit 0; }
      now="$(source_signature)"
      if [ "$now" != "$last" ]; then
        delay="$(cat "$SOURCE_REBIND_DELAY_SECONDS_FILE" 2>/dev/null || echo "$DEFAULT_SOURCE_REBIND_DELAY_SECONDS")"
        case "$delay" in
          ''|*[!0-9]*) delay="$DEFAULT_SOURCE_REBIND_DELAY_SECONDS" ;;
        esac
        [ "$delay" -lt 1 ] && delay=1
        [ "$delay" -gt 10 ] && delay=10
        log "source changed old=$last new=$now delay=${delay}s"
        last="$now"
        sleep "$delay"
        sync_input_gate_with_source
        rebind_logitech_g1 source-change || true
        last="$(source_signature)"
      fi
      sleep "$SOURCE_REBIND_POLL_SECONDS"
    done
  ) >> "$LOG" 2>&1 &
  echo $! >> "$STATE/proxy_pids"
}

autostart_delay_then_activate() {
  [ -f "$BASE/disabled" ] && { log "disabled; autostart exit"; exit 0; }
  [ -f "$ENABLE_AUTOSTART_FILE" ] || { log "autostart marker missing; exit"; exit 0; }
  max_wait="$(cat "$AUTOSTART_DELAY_SECONDS_FILE" 2>/dev/null || echo "$DEFAULT_AUTOSTART_MAX_WAIT_SECONDS")"
  case "$max_wait" in
    ''|*[!0-9]*) max_wait="$DEFAULT_AUTOSTART_MAX_WAIT_SECONDS" ;;
  esac
  [ "$max_wait" -lt 8 ] && max_wait=8
  [ "$max_wait" -gt 300 ] && max_wait=300

  settle="$(cat "$AUTOSTART_READY_SETTLE_SECONDS_FILE" 2>/dev/null || echo "$DEFAULT_AUTOSTART_READY_SETTLE_SECONDS")"
  case "$settle" in
    ''|*[!0-9]*) settle="$DEFAULT_AUTOSTART_READY_SETTLE_SECONDS" ;;
  esac
  [ "$settle" -lt 3 ] && settle=3
  [ "$settle" -gt 30 ] && settle=30
  [ "$settle" -gt "$max_wait" ] && settle="$max_wait"

  stage "autostart-wait-ready"
  log "autostart readiness max_wait=${max_wait}s settle=${settle}s stable_polls=3"
  start_ts="$(date +%s)"
  stable_polls=0
  last_source=""
  while true; do
    [ -f "$BASE/disabled" ] && { log "disabled during readiness wait; autostart exit"; exit 0; }
    now_ts="$(date +%s)"
    elapsed=$((now_ts - start_ts))
    sig="$(source_signature)"
    if autostart_ready_once; then
      if [ "$sig" = "$last_source" ]; then
        stable_polls=$((stable_polls + 1))
      else
        stable_polls=1
        last_source="$sig"
      fi
      if [ "$elapsed" -ge "$settle" ] && [ "$stable_polls" -ge 3 ]; then
        log "autostart readiness satisfied elapsed=${elapsed}s source=$sig"
        break
      fi
    else
      stable_polls=0
      last_source="$sig"
    fi
    if [ "$elapsed" -ge "$max_wait" ]; then
      log "autostart max wait reached elapsed=${elapsed}s source=$sig; activating with wait_ready fallback"
      break
    fi
    sleep 2
  done
  FORCE_START=1
  activate
}

mkdir -p "$BASE" "$STATE"
case "${1:-start}" in
  restore)
    restore_stock
    ;;
  force-start)
    FORCE_START=1
    activate
    ;;
  rebind)
    FORCE_START=1
    if grep -q 0x046d "$G/idVendor" 2>/dev/null; then
      rebind_logitech_g1 manual
    else
      activate
    fi
    ;;
  autostart)
    autostart_delay_then_activate
    ;;
  start|*)
    autostart_delay_then_activate
    ;;
esac
SH

cat > "$BUILD_DIR/restore-logitech-g1-stock.sh" <<'SH'
#!/system/bin/sh
/data/adb/service.d/99-codex-logitech-g1.sh restore
SH

cp "$ROOT_DIR/build/hidpp-replay-emulator/HidppReplayEmulator.zip" "$BUILD_DIR/HidppReplayEmulator.zip"
cp "$ROOT_DIR/build/hid-input-forwarder/HidInputForwarder.zip" "$BUILD_DIR/HidInputForwarder.zip"
cp "$ROOT_DIR/build/native-hid-bridge/native_hid_bridge-arm64-v8a" "$BUILD_DIR/native_hid_bridge-arm64-v8a"
cp "$ROOT_DIR/build/native-hid-bridge/native_hid_bridge-armeabi-v7a" "$BUILD_DIR/native_hid_bridge-armeabi-v7a"

if [ "${BUILD_ONLY:-0}" = "1" ]; then
  echo "$BUILD_DIR"
  exit 0
fi

"$ADB" get-state >/dev/null
"$ADB" shell "mkdir -p /data/local/tmp/codex-logitech-g1-install"
"$ADB" push "$BUILD_DIR/mouse.bin" /data/local/tmp/codex-logitech-g1-install/mouse.bin >/dev/null
"$ADB" push "$BUILD_DIR/keyboard.bin" /data/local/tmp/codex-logitech-g1-install/keyboard.bin >/dev/null
"$ADB" push "$BUILD_DIR/hidpp.bin" /data/local/tmp/codex-logitech-g1-install/hidpp.bin >/dev/null
"$ADB" push "$BUILD_DIR/codex_hidpp_replay.tsv" /data/local/tmp/codex-logitech-g1-install/codex_hidpp_replay.tsv >/dev/null
"$ADB" push "$ROOT_DIR/build/hidpp-replay-emulator/HidppReplayEmulator.zip" /data/local/tmp/codex-logitech-g1-install/HidppReplayEmulator.zip >/dev/null
"$ADB" push "$ROOT_DIR/build/hid-input-forwarder/HidInputForwarder.zip" /data/local/tmp/codex-logitech-g1-install/HidInputForwarder.zip >/dev/null
"$ADB" push "$ROOT_DIR/build/native-hid-bridge/native_hid_bridge-arm64-v8a" /data/local/tmp/codex-logitech-g1-install/native_hid_bridge-arm64-v8a >/dev/null
"$ADB" push "$ROOT_DIR/build/native-hid-bridge/native_hid_bridge-armeabi-v7a" /data/local/tmp/codex-logitech-g1-install/native_hid_bridge-armeabi-v7a >/dev/null
"$ADB" push "$BUILD_DIR/99-codex-logitech-g1.sh" /data/local/tmp/codex-logitech-g1-install/99-codex-logitech-g1.sh >/dev/null
"$ADB" push "$BUILD_DIR/restore-logitech-g1-stock.sh" /data/local/tmp/codex-logitech-g1-install/restore-logitech-g1-stock.sh >/dev/null

"$ADB" shell "/debug_ramdisk/magisk su -c '
set -e
mkdir -p $BASE /data/adb/service.d
cp /data/local/tmp/codex-logitech-g1-install/mouse.bin $BASE/
cp /data/local/tmp/codex-logitech-g1-install/keyboard.bin $BASE/
cp /data/local/tmp/codex-logitech-g1-install/hidpp.bin $BASE/
cp /data/local/tmp/codex-logitech-g1-install/codex_hidpp_replay.tsv $BASE/
cp /data/local/tmp/codex-logitech-g1-install/HidppReplayEmulator.zip $BASE/
cp /data/local/tmp/codex-logitech-g1-install/HidInputForwarder.zip $BASE/
cp /data/local/tmp/codex-logitech-g1-install/native_hid_bridge-arm64-v8a $BASE/
cp /data/local/tmp/codex-logitech-g1-install/native_hid_bridge-armeabi-v7a $BASE/
cp /data/local/tmp/codex-logitech-g1-install/99-codex-logitech-g1.sh $SERVICE
cp /data/local/tmp/codex-logitech-g1-install/restore-logitech-g1-stock.sh $BASE/restore-logitech-g1-stock.sh
chmod 755 $SERVICE $BASE/restore-logitech-g1-stock.sh $BASE/native_hid_bridge-arm64-v8a $BASE/native_hid_bridge-armeabi-v7a
rm -f $BASE/disabled $BASE/enable_adb_guard
touch $BASE/enable_autostart $BASE/enable_source_rebind $BASE/enable_native_input
echo 30 > $BASE/autostart_delay_seconds
echo 8 > $BASE/autostart_ready_settle_seconds
echo 3 > $BASE/source_rebind_delay_seconds
ls -l $SERVICE $BASE
'"

echo "installed $SERVICE"
