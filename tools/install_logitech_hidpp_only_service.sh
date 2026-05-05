#!/usr/bin/env bash
set -euo pipefail

# 安装 HID++ only Magisk 服务：
# - Type-C / DP 主机输入源：上行 USB 暴露 Logitech receiver 身份 + 原生 rtk_hid 键鼠 + HID++ vendor interface。
# - Android 本机输入源：停掉上行 HID，键鼠只留给 Android 使用。
# - 不启动 Java/native input forwarder，避免高频鼠标 report 丢包/瞬移。

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ADB="${ADB:-/Users/cuijianxiong/Library/Android/sdk/platform-tools/adb}"
BUILD_DIR="$ROOT_DIR/build/logitech-hidpp-only-service"
BASE="/data/adb/codex-logitech-hidpp-only"
SERVICE="/data/adb/service.d/96-codex-logitech-hidpp-only.sh"
ENABLE_AUTOSTART="${ENABLE_AUTOSTART:-1}"
START_NOW="${START_NOW:-0}"

mkdir -p "$BUILD_DIR"

hex_to_bin() {
  local name="$1"
  local hex="$2"
  printf '%s' "$hex" | xxd -r -p > "$BUILD_DIR/$name.bin"
}

hex_to_bin hidpp '0600ff0901a101851095067508150026ff000901810009019100c00600ff0902a101851195137508150026ff000902810009029100c0'

"$ROOT_DIR/tools/build_hidpp_replay_emulator.sh" >/dev/null

if [ -f "$ROOT_DIR/build/hidpp-replay-active.tsv" ]; then
  cp "$ROOT_DIR/build/hidpp-replay-active.tsv" "$BUILD_DIR/codex_hidpp_replay.tsv"
elif [ -f "$ROOT_DIR/build/hidpp-replay-merged.tsv" ]; then
  cp "$ROOT_DIR/build/hidpp-replay-merged.tsv" "$BUILD_DIR/codex_hidpp_replay.tsv"
else
  cp "$ROOT_DIR/build/hidpp-replay-from-174428.tsv" "$BUILD_DIR/codex_hidpp_replay.tsv"
fi

cat > "$BUILD_DIR/96-codex-logitech-hidpp-only.sh" <<'SH'
#!/system/bin/sh

BASE="/data/adb/codex-logitech-hidpp-only"
LOG="$BASE/service.log"
HIDPP_LOG="$BASE/hidpp.log"
STATE="$BASE/state"
G="/config/usb_gadget/g1"
C="$G/configs/b.1"
SERVICE_PID="$STATE/watch.pid"
MANUAL_ADB_HOLD="$STATE/manual_adb_hold"
UDC_NAME=""
POLL_SECONDS=2
REBOUND_SETTLE_SECONDS=2
MAX_LOG_BYTES=2097152
TRIM_LOG_BYTES=524288
TOGGLE_ADB_SETTINGS="${TOGGLE_ADB_SETTINGS:-0}"
USB_DEBUG_HOLD_ON_REQUEST="${USB_DEBUG_HOLD_ON_REQUEST:-0}"
USB_BOOT_MIN_UPTIME_SECONDS="${USB_BOOT_MIN_UPTIME_SECONDS:-28}"
USB_STABLE_SETTLE_SECONDS="${USB_STABLE_SETTLE_SECONDS:-6}"
POST_ACTIVATE_REENUMERATE="${POST_ACTIVATE_REENUMERATE:-0}"
POST_ACTIVATE_REENUMERATE_SECONDS="${POST_ACTIVATE_REENUMERATE_SECONDS:-2}"

log() {
  mkdir -p "$BASE"
  echo "$(date '+%F %T') $*" >> "$LOG"
}

stage() {
  mkdir -p "$STATE"
  echo "$1" > "$STATE/stage" 2>/dev/null || true
  log "stage=$1"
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
  trim_one_log "$LOG"
  trim_one_log "$HIDPP_LOG"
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

remove_hidpp_function() {
  rm "$C/codex_hidpp" 2>> "$LOG" || true
  rmdir "$G/functions/hid.codex2" 2>> "$LOG" || true
}

restore_adb_only() {
  reason="${1:-manual}"
  stage "restore-adb-$reason"
  stop_hidpp
  UDC_NAME="$(cat "$G/UDC" 2>/dev/null || true)"
  [ -n "$UDC_NAME" ] || UDC_NAME="$(cat "$STATE/g1_udc" 2>/dev/null || true)"
  [ -n "$UDC_NAME" ] || UDC_NAME=18090000.dwc2
  echo "" > "$G/UDC" 2>> "$LOG" || true
  unlink_config
  remove_hidpp_function
  restore_identity
  if [ -d "$G/functions/ffs.adb" ]; then
    rm -f "$G/configs/b.1/f1" 2>> "$LOG" || true
    (cd "$G" && ln -s functions/ffs.adb configs/b.1/f1) 2>> "$LOG" || true
  fi
  settings put global adb_enabled 1 2>> "$LOG" || true
  setprop sys.usb.config adb 2>> "$LOG" || true
  start adbd 2>> "$LOG" || true
  echo "$UDC_NAME" > "$G/UDC" 2>> "$LOG" || true
  echo idle > "$STATE/mode"
  log "restored adb only reason=$reason udc=$(cat "$G/UDC" 2>/dev/null || true)"
}

fail_and_disable() {
  reason="$1"
  log "fatal activation failure reason=$reason; disabling service"
  touch "$BASE/disabled"
  rm -f "$BASE/enable_autostart"
  restore_adb_only "$reason"
  stage "failed-$reason"
  return 1
}

usb_framework_wants_control() {
  cfg="$(getprop sys.usb.config 2>/dev/null || true)"
  adbd_state="$(getprop init.svc.adbd 2>/dev/null || true)"
  case "$cfg" in
    ""|none) ;;
    *)
      return 0
      ;;
  esac
  [ "$adbd_state" = "running" ] && return 0
  return 1
}

enter_manual_adb_hold() {
  reason="${1:-usb-debug-request}"
  mkdir -p "$STATE"
  {
    echo "reason=$reason"
    echo "time=$(date '+%F %T')"
    echo "sys.usb.config=$(getprop sys.usb.config 2>/dev/null || true)"
    echo "sys.usb.state=$(getprop sys.usb.state 2>/dev/null || true)"
    echo "init.svc.adbd=$(getprop init.svc.adbd 2>/dev/null || true)"
  } > "$MANUAL_ADB_HOLD"
  log "manual adb hold reason=$reason"
  restore_adb_only "$reason"
  stage "manual-adb-hold"
}

stop_hidpp() {
  if [ -f "$STATE/hidpp.pid" ]; then
    for p in $(cat "$STATE/hidpp.pid" 2>/dev/null); do
      kill "$p" 2>> "$LOG" || true
    done
    sleep 1
    for p in $(cat "$STATE/hidpp.pid" 2>/dev/null); do
      kill -0 "$p" 2>/dev/null && kill -9 "$p" 2>> "$LOG" || true
    done
    rm -f "$STATE/hidpp.pid"
  fi
}

is_watch_pid_alive() {
  pid="$1"
  [ -n "$pid" ] || return 1
  kill -0 "$pid" 2>/dev/null || return 1
  cmdline="$(cat "/proc/$pid/cmdline" 2>/dev/null | tr '\000' ' ' || true)"
  case "$cmdline" in
    *96-codex-logitech-hidpp-only.sh*|*codex-logitech-hidpp-only*)
      return 0
      ;;
  esac
  return 1
}

hidpp_pid_alive() {
  pid="$(cat "$STATE/hidpp.pid" 2>/dev/null || true)"
  [ -n "$pid" ] || return 1
  kill -0 "$pid" 2>/dev/null || return 1
  return 0
}

disable_usb_debugging_for_host() {
  if [ "$TOGGLE_ADB_SETTINGS" = "1" ]; then
    settings put global adb_enabled 0 2>> "$LOG" || true
    settings put global adb_wifi_enabled 0 2>> "$LOG" || true
    setprop service.adb.tcp.port -1 2>> "$LOG" || true
    setprop persist.adb.tcp.port -1 2>> "$LOG" || true
  fi
  setprop sys.usb.config none 2>> "$LOG" || true
  stop adbd 2>> "$LOG" || true
}

save_stock_once() {
  [ -f "$STATE/idVendor" ] && return
  stage "save-stock"
  save_file "$G/UDC" "$STATE/g1_udc"
  getprop sys.usb.config > "$STATE/sys_usb_config" 2>> "$LOG" || true
  for f in idVendor idProduct bcdDevice bcdUSB bDeviceClass bDeviceSubClass bDeviceProtocol bMaxPacketSize0; do
    save_file "$G/$f" "$STATE/$f"
  done
  save_file "$G/strings/0x409/manufacturer" "$STATE/manufacturer"
  save_file "$G/strings/0x409/product" "$STATE/product"
  save_file "$G/strings/0x409/serialnumber" "$STATE/serialnumber"
}

restore_identity() {
  for f in idVendor idProduct bcdDevice bcdUSB bDeviceClass bDeviceSubClass bDeviceProtocol bMaxPacketSize0; do
    restore_file "$G/$f" "$STATE/$f"
  done
  restore_file "$G/strings/0x409/manufacturer" "$STATE/manufacturer"
  restore_file "$G/strings/0x409/product" "$STATE/product"
  restore_file "$G/strings/0x409/serialnumber" "$STATE/serialnumber"
}

wait_ready() {
  stage "wait-boot"
  i=0
  while [ "$i" -lt 180 ]; do
    [ "$(getprop sys.boot_completed 2>/dev/null)" = "1" ] && break
    i=$((i + 1))
    sleep 1
  done
  stage "wait-gadget"
  i=0
  while [ "$i" -lt 120 ]; do
    [ -d "$G" ] && [ -d "$C" ] && [ -n "$(cat "$G/UDC" 2>/dev/null || true)" ] && return 0
    i=$((i + 1))
    sleep 1
  done
  return 1
}

boot_uptime_seconds() {
  awk '{print int($1)}' /proc/uptime 2>/dev/null || echo 0
}

wait_min_boot_uptime() {
  while true; do
    up="$(boot_uptime_seconds)"
    [ "$up" -ge "$USB_BOOT_MIN_UPTIME_SECONDS" ] && return 0
    sleep 1
  done
}

wait_usb_framework_stable() {
  stage "wait-usb-stable"
  wait_min_boot_uptime
  stable=0
  last=""
  i=0
  while [ "$i" -lt 90 ]; do
    cfg="$(getprop sys.usb.config 2>/dev/null || true)"
    state="$(getprop sys.usb.state 2>/dev/null || true)"
    adbd="$(getprop init.svc.adbd 2>/dev/null || true)"
    udc="$(cat "$G/UDC" 2>/dev/null || true)"
    links="$(ls -1 "$C" 2>/dev/null | tr '\n' ',')"
    sig="$cfg|$state|$adbd|$udc|$links"
    if [ "$cfg" = "adb" ] && [ "$state" = "adb" ] && [ "$adbd" = "running" ] && [ -n "$udc" ]; then
      if [ "$sig" = "$last" ]; then
        stable=$((stable + 1))
      else
        stable=1
        last="$sig"
      fi
      [ "$stable" -ge "$USB_STABLE_SETTLE_SECONDS" ] && return 0
    else
      stable=0
      last="$sig"
    fi
    i=$((i + 1))
    sleep 1
  done
  log "usb framework not stable cfg=$cfg state=$state adbd=$adbd udc=$udc links=$links"
  return 1
}

source_signature() {
  current="$(settings get global com.realtek.tv_current_input_id 2>/dev/null || true)"
  previous="$(settings get global com.realtek.tv_previous_input_id 2>/dev/null || true)"
  tcl_current="$(getprop persist.vendor.tcl.current.input 2>/dev/null || true)"
  redirect="$(settings get global mouse_keyboard_redirect_status 2>/dev/null || true)"
  printf '%s|%s|%s|%s\n' "$current" "$previous" "$tcl_current" "$redirect"
}

host_source_active() {
  sig="$(source_signature)"
  case "$sig" in
    *typecinput*|*dpinput*|*TYPE-C*|*DP*)
      return 0
      ;;
  esac
  return 1
}

detect_real_hidraw() {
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

configure_logitech_identity() {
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
}

create_hidpp_function() {
  mkdir "$G/functions/hid.codex2" 2>> "$LOG" || true
  echo 0 > "$G/functions/hid.codex2/subclass"
  echo 0 > "$G/functions/hid.codex2/protocol"
  echo 20 > "$G/functions/hid.codex2/report_length"
  echo 1 > "$G/functions/hid.codex2/no_out_endpoint" 2>> "$LOG" || true
  cat "$BASE/hidpp.bin" > "$G/functions/hid.codex2/report_desc"
}

start_hidpp() {
  stop_hidpp
  gadget_hidg="$(detect_gadget_hidg)"
  real_hidraw="$(detect_real_hidraw)"
  if [ -z "$gadget_hidg" ]; then
    log "hidpp skipped: no hidg"
    return 1
  fi
  CLASSPATH="$BASE/HidppReplayEmulator.zip" app_process /system/bin HidppReplayEmulator \
    --duration 0 \
    --log "$HIDPP_LOG" \
    --report-log-limit 5000 \
    --gadget "$gadget_hidg" \
    --replay "$BASE/codex_hidpp_replay.tsv" \
    --device-present-after-pings 1 \
    --proxy-unknown-to-real \
    --proxy-receiver-requests-to-real \
    --prefer-real-device-requests \
    --real-hidraw "$real_hidraw" \
    --real-timeout-ms 220 \
    >> "$LOG" 2>&1 &
  echo $! > "$STATE/hidpp.pid"
  log "hidpp started pid=$! gadget=$gadget_hidg real=$real_hidraw"
}

post_activate_reenumerate() {
  reason="${1:-activate}"
  [ "$POST_ACTIVATE_REENUMERATE" = "1" ] || return 0
  UDC_NAME="$(cat "$G/UDC" 2>/dev/null || true)"
  [ -n "$UDC_NAME" ] || UDC_NAME="$(cat "$STATE/g1_udc" 2>/dev/null || true)"
  [ -n "$UDC_NAME" ] || return 1
  sleep "$POST_ACTIVATE_REENUMERATE_SECONDS"
  log "post activate reenumerate reason=$reason udc=$UDC_NAME"
  echo "" > "$G/UDC" 2>> "$LOG" || true
  sleep 1
  if ! hidpp_pid_alive; then
    log "hidpp exited before reenumerate bind; restarting"
    start_hidpp || return 1
    sleep 1
  fi
  echo "$UDC_NAME" > "$G/UDC" 2>> "$LOG" || return 1
  sleep 1
  verify_hybrid_bound "$UDC_NAME" || return 1
  if ! hidpp_pid_alive; then
    log "hidpp exited after reenumerate; restarting and rebinding once"
    start_hidpp || return 1
    sleep 1
    echo "" > "$G/UDC" 2>> "$LOG" || true
    sleep 1
    echo "$UDC_NAME" > "$G/UDC" 2>> "$LOG" || return 1
    sleep 1
    verify_hybrid_bound "$UDC_NAME" || return 1
  fi
  return 0
}

verify_hybrid_bound() {
  expected_udc="$1"
  i=0
  while [ "$i" -lt 10 ]; do
    current_udc="$(cat "$G/UDC" 2>/dev/null || true)"
    if [ "$current_udc" = "$expected_udc" ] && [ -L "$C/KeyBoard0" ] && [ -L "$C/Mouse1" ] && [ -L "$C/codex_hidpp" ] && detect_gadget_hidg >/dev/null; then
      gadget_hidg="$(detect_gadget_hidg)"
      [ -n "$gadget_hidg" ] && return 0
    fi
    i=$((i + 1))
    sleep 1
  done
  log "verify failed udc=$(cat "$G/UDC" 2>/dev/null || true) links=$(ls -1 "$C" 2>/dev/null | tr '\n' ' ') hidg=$(ls /dev/hidg* 2>/dev/null | tr '\n' ' ')"
  return 1
}

hybrid_bound_active() {
  [ "$(cat "$G/idVendor" 2>/dev/null || true)" = "0x046d" ] || return 1
  [ "$(cat "$G/idProduct" 2>/dev/null || true)" = "0xc54d" ] || return 1
  [ -n "$(cat "$G/UDC" 2>/dev/null || true)" ] || return 1
  [ -L "$C/KeyBoard0" ] || return 1
  [ -L "$C/Mouse1" ] || return 1
  [ -L "$C/codex_hidpp" ] || return 1
  [ -n "$(detect_gadget_hidg)" ] || return 1
  return 0
}

panic_boot_guard() {
  reason="$(getprop sys.boot.reason 2>/dev/null || true) $(getprop ro.boot.bootreason 2>/dev/null || true)"
  mode="$(cat "$STATE/mode" 2>/dev/null || true)"
  boot_id="$(cat /proc/sys/kernel/random/boot_id 2>/dev/null || date +%s)"
  seen="$STATE/panic_guard_$boot_id"
  [ -f "$seen" ] && return 0
  touch "$seen" 2>/dev/null || true
  case "$reason" in
    *kernel_panic*|*watchdog*)
      if [ "$mode" = "active" ] || [ -f "$STATE/hidpp.pid" ]; then
        log "panic boot guard: previous active usb state ended with bootreason=$reason; disabling autostart"
        touch "$BASE/disabled"
        rm -f "$BASE/enable_autostart" "$MANUAL_ADB_HOLD"
        echo idle > "$STATE/mode" 2>/dev/null || true
        restore_adb_only "panic-boot-guard"
        stage "panic-boot-disabled"
        return 1
      fi
      ;;
  esac
  return 0
}

activate_hybrid() {
  stage "activate-begin"
  save_stock_once
  wait_usb_framework_stable || fail_and_disable "usb-not-stable" || return 1
  UDC_NAME="$(cat "$G/UDC" 2>/dev/null || true)"
  [ -n "$UDC_NAME" ] || UDC_NAME="$(cat "$STATE/g1_udc" 2>/dev/null || true)"
  disable_usb_debugging_for_host
  sleep 1
  [ -n "$UDC_NAME" ] || fail_and_disable "no-udc" || return 1
  echo "" > "$G/UDC" 2>> "$LOG" || true
  unlink_config
  remove_hidpp_function
  configure_logitech_identity
  [ -d "$G/functions/rtk_hid.KeyBoard0" ] || fail_and_disable "missing-keyboard" || return 1
  [ -d "$G/functions/rtk_hid.Mouse1" ] || fail_and_disable "missing-mouse" || return 1
  create_hidpp_function
  (cd "$G" && ln -s functions/rtk_hid.KeyBoard0 configs/b.1/KeyBoard0) 2>> "$LOG" || fail_and_disable "link-keyboard" || return 1
  (cd "$G" && ln -s functions/rtk_hid.Mouse1 configs/b.1/Mouse1) 2>> "$LOG" || fail_and_disable "link-mouse" || return 1
  (cd "$G" && ln -s functions/hid.codex2 configs/b.1/codex_hidpp) 2>> "$LOG" || fail_and_disable "link-hidpp" || return 1
  echo "$UDC_NAME" > "$G/UDC" 2>> "$LOG" || fail_and_disable "bind" || return 1
  sleep 1
  verify_hybrid_bound "$UDC_NAME" || fail_and_disable "verify" || return 1
  start_hidpp || fail_and_disable "start-hidpp" || return 1
  post_activate_reenumerate "activate" || fail_and_disable "post-reenumerate" || return 1
  echo active > "$STATE/mode"
  stage "active"
}

deactivate_idle() {
  stage "idle-begin"
  restore_adb_only "idle"
  stage "idle"
}

rebind_hybrid() {
  stage "rebind-begin"
  stop_hidpp
  UDC_NAME="$(cat "$G/UDC" 2>/dev/null || true)"
  [ -n "$UDC_NAME" ] || UDC_NAME="$(cat "$STATE/g1_udc" 2>/dev/null || true)"
  [ -n "$UDC_NAME" ] || return 1
  echo "" > "$G/UDC" 2>> "$LOG" || true
  sleep "$REBOUND_SETTLE_SECONDS"
  echo "$UDC_NAME" > "$G/UDC" 2>> "$LOG" || true
  sleep 1
  verify_hybrid_bound "$UDC_NAME" || fail_and_disable "rebind-verify" || return 1
  start_hidpp || fail_and_disable "rebind-start-hidpp" || return 1
  post_activate_reenumerate "rebind" || fail_and_disable "rebind-post-reenumerate" || return 1
  stage "active"
}

watch_loop() {
  cleanup_logs
  wait_ready || { log "watch failed: gadget not ready"; exit 1; }
  save_stock_once
  panic_boot_guard || exit 0
  last_sig=""
  while true; do
    cleanup_logs
    if [ -f "$BASE/disabled" ]; then
      log "disabled detected in watch loop; exit"
      exit 0
    fi
    sig="$(source_signature)"
    mode="$(cat "$STATE/mode" 2>/dev/null || echo unknown)"
    if [ -f "$MANUAL_ADB_HOLD" ]; then
      [ "$mode" = "active" ] && restore_adb_only "manual-adb-hold"
      last_sig="$sig"
      sleep "$POLL_SECONDS"
      continue
    fi
    if [ "$mode" = "active" ] && [ "$USB_DEBUG_HOLD_ON_REQUEST" = "1" ] && usb_framework_wants_control; then
      enter_manual_adb_hold "usb-framework-request"
      last_sig="$sig"
      sleep "$POLL_SECONDS"
      continue
    fi
    if [ "$mode" = "active" ] && ! hybrid_bound_active; then
      log "active state drift detected; real g1=$(cat "$G/idVendor" "$G/idProduct" "$G/strings/0x409/product" "$G/UDC" 2>/dev/null | tr '\n' ' ') links=$(ls -1 "$C" 2>/dev/null | tr '\n' ' ')"
      stop_hidpp
      echo idle > "$STATE/mode"
      mode=idle
    fi
    if host_source_active; then
      if [ "$mode" != "active" ]; then
        log "source host active sig=$sig"
        activate_hybrid || { log "activate_hybrid failed; exit watch"; exit 1; }
      elif [ "$sig" != "$last_sig" ] && [ -n "$last_sig" ]; then
        log "host source changed old=$last_sig new=$sig"
        rebind_hybrid || { log "rebind_hybrid failed; exit watch"; exit 1; }
      fi
    else
      if [ "$mode" = "active" ]; then
        log "source local/android sig=$sig"
        deactivate_idle || { log "deactivate_idle failed; exit watch"; exit 1; }
      fi
    fi
    last_sig="$sig"
    sleep "$POLL_SECONDS"
  done
}

start_watch() {
  [ -f "$BASE/disabled" ] && { log "disabled; exit"; exit 0; }
  [ -f "$BASE/enable_autostart" ] || { log "autostart not enabled; exit"; exit 0; }
  mkdir -p "$STATE"
  if [ -f "$SERVICE_PID" ]; then
    old="$(cat "$SERVICE_PID" 2>/dev/null || true)"
    if is_watch_pid_alive "$old"; then
      log "watch already running pid=$old"
      exit 0
    fi
    log "removing stale watch pid=$old"
    rm -f "$SERVICE_PID"
  fi
  (
    watch_loop
  ) >> "$LOG" 2>&1 &
  echo $! > "$SERVICE_PID"
  log "watch started pid=$!"
}

stop_watch() {
  if [ -f "$SERVICE_PID" ]; then
    old="$(cat "$SERVICE_PID" 2>/dev/null || true)"
    if is_watch_pid_alive "$old"; then
      kill "$old" 2>> "$LOG" || true
    else
      log "skip stale watch pid=$old"
    fi
    rm -f "$SERVICE_PID"
  fi
}

status() {
  echo "stage=$(cat "$STATE/stage" 2>/dev/null || true)"
  echo "mode=$(cat "$STATE/mode" 2>/dev/null || true)"
  echo "source=$(source_signature)"
  pid="$(cat "$SERVICE_PID" 2>/dev/null || true)"
  if is_watch_pid_alive "$pid"; then
    echo "service_pid=$pid"
  else
    echo "service_pid=stale:$pid"
  fi
  echo "hidpp_pid=$(cat "$STATE/hidpp.pid" 2>/dev/null || true)"
  echo "g1=$(cat "$G/idVendor" "$G/idProduct" "$G/strings/0x409/product" "$G/UDC" 2>/dev/null | tr '\n' ' ')"
  ls -la "$C" 2>/dev/null
}

case "${1:-start}" in
  start)
    start_watch
    ;;
  enable)
    rm -f "$BASE/disabled"
    rm -f "$MANUAL_ADB_HOLD"
    touch "$BASE/enable_autostart"
    start_watch
    ;;
  disable)
    touch "$BASE/disabled"
    rm -f "$BASE/enable_autostart"
    stop_watch
    deactivate_idle
    ;;
  activate-now)
    rm -f "$BASE/disabled"
    rm -f "$MANUAL_ADB_HOLD"
    touch "$BASE/enable_autostart"
    activate_hybrid
    ;;
  activate-test)
    seconds="${2:-60}"
    rm -f "$BASE/disabled"
    activate_hybrid || exit 1
    sleep "$seconds"
    restore_adb_only "activate-test"
    touch "$BASE/disabled"
    rm -f "$BASE/enable_autostart"
    ;;
  idle-now|restore)
    deactivate_idle
    ;;
  status)
    status
    ;;
  *)
    echo "usage: $0 {start|enable|disable|activate-now|idle-now|restore|status}" >&2
    exit 2
    ;;
esac
SH

cat > "$BUILD_DIR/restore-logitech-hidpp-only-stock.sh" <<'SH'
#!/system/bin/sh
/data/adb/service.d/96-codex-logitech-hidpp-only.sh disable
SH

"$ADB" get-state >/dev/null
"$ADB" shell "mkdir -p /data/local/tmp/codex-logitech-hidpp-only-install"
"$ADB" push "$BUILD_DIR/hidpp.bin" /data/local/tmp/codex-logitech-hidpp-only-install/hidpp.bin >/dev/null
"$ADB" push "$BUILD_DIR/codex_hidpp_replay.tsv" /data/local/tmp/codex-logitech-hidpp-only-install/codex_hidpp_replay.tsv >/dev/null
"$ADB" push "$ROOT_DIR/build/hidpp-replay-emulator/HidppReplayEmulator.zip" /data/local/tmp/codex-logitech-hidpp-only-install/HidppReplayEmulator.zip >/dev/null
"$ADB" push "$BUILD_DIR/96-codex-logitech-hidpp-only.sh" /data/local/tmp/codex-logitech-hidpp-only-install/96-codex-logitech-hidpp-only.sh >/dev/null
"$ADB" push "$BUILD_DIR/restore-logitech-hidpp-only-stock.sh" /data/local/tmp/codex-logitech-hidpp-only-install/restore-logitech-hidpp-only-stock.sh >/dev/null

"$ADB" shell "/debug_ramdisk/magisk su -c sh" <<EOF
set -e
mkdir -p "$BASE/state"
cp /data/local/tmp/codex-logitech-hidpp-only-install/hidpp.bin "$BASE/"
cp /data/local/tmp/codex-logitech-hidpp-only-install/codex_hidpp_replay.tsv "$BASE/"
cp /data/local/tmp/codex-logitech-hidpp-only-install/HidppReplayEmulator.zip "$BASE/"
cp /data/local/tmp/codex-logitech-hidpp-only-install/96-codex-logitech-hidpp-only.sh "$SERVICE"
cp /data/local/tmp/codex-logitech-hidpp-only-install/restore-logitech-hidpp-only-stock.sh "$BASE/restore-logitech-hidpp-only-stock.sh"
chmod 755 "$SERVICE" "$BASE/restore-logitech-hidpp-only-stock.sh"
chmod 644 "$BASE/hidpp.bin" "$BASE/codex_hidpp_replay.tsv" "$BASE/HidppReplayEmulator.zip"
if [ "$ENABLE_AUTOSTART" = "1" ]; then
  rm -f "$BASE/disabled"
  touch "$BASE/enable_autostart"
else
  touch "$BASE/disabled"
  rm -f "$BASE/enable_autostart"
fi
rm -rf /data/local/tmp/codex-logitech-hidpp-only-install
EOF

if [ "$START_NOW" = "1" ]; then
  "$ADB" shell "/debug_ramdisk/magisk su -c '$SERVICE enable'" || true
fi

echo "installed hidpp-only service"
echo "base=$BASE"
echo "service=$SERVICE"
echo "enable_autostart=$ENABLE_AUTOSTART start_now=$START_NOW"
