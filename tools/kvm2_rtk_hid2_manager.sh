#!/system/bin/sh
set -eu

# 设备侧 kvm2 管理脚本模板。
# 默认 dry-run；只有传 --commit 才会修改 configfs。
# 默认一次性运行，不安装 hid2 开机自启。
# 可配合独立 boot-guard service 只做异常恢复；重启后不会自动使用 rtk_hid2。
# 本机执行方式示例：
#   ADB=/Users/cuijianxiong/Library/Android/sdk/platform-tools/adb
#   $ADB push tools/kvm2_rtk_hid2_manager.sh /data/local/tmp/kvm2.sh
#   $ADB shell "/debug_ramdisk/magisk su -c 'sh /data/local/tmp/kvm2.sh status'"
#
# 注意：stage-functions 会短暂 insmod/rmmod rtk_hid2.ko；
# activate 不会自动 insmod，且不会删除 stock rtk_hid。

MODE="${1:-status}"
COMMIT="${2:-}"
DRY_RUN=1
[ "$COMMIT" = "--commit" ] && DRY_RUN=0

SCRIPT_DIR="$(cd "$(dirname "$0")" 2>/dev/null && pwd || echo /data/local/tmp)"
DEFAULT_BASE="/data/local/tmp/codex-kvm2-rtk-hid2"
case "$SCRIPT_DIR" in
  /data/adb/codex-kvm2*) DEFAULT_BASE="/data/adb/codex-kvm2/runtime" ;;
esac
BASE="${BASE:-$DEFAULT_BASE}"
STATE="$BASE/state"
LOG="$BASE/kvm2.log"
G="${G:-/config/usb_gadget/g1}"
C="$G/configs/b.1"
if [ -z "${KO_PATH:-}" ]; then
  if [ -f "$SCRIPT_DIR/rtk_hid2.ko" ]; then
    KO_PATH="$SCRIPT_DIR/rtk_hid2.ko"
  else
    KO_PATH="/data/local/tmp/rtk_hid2.ko"
  fi
fi
MODULE_LOADED_BY_US=0
USB_CONFIG_SET_NONE_BY_US=0
ACTIVE_MARKER="$STATE/active"
BRIDGE_PID_FILE="$STATE/bridge.pid"
BRIDGE_REQUIRED=0
GRAB_LOGITECH_INPUT="${GRAB_LOGITECH_INPUT:-0}"
SKIP_BRIDGE="${SKIP_BRIDGE:-0}"
GADGET_BACKEND="${GADGET_BACKEND:-rtk_hid2}"
STOP_ADBD_DURING_SWITCH="${STOP_ADBD_DURING_SWITCH:-0}"
MOUSE_REPORT_LENGTH="${MOUSE_REPORT_LENGTH:-13}"
KEYBOARD_REPORT_LENGTH="${KEYBOARD_REPORT_LENGTH:-17}"
HIDPP_REPORT_LENGTH="${HIDPP_REPORT_LENGTH:-20}"

case "$GADGET_BACKEND" in
  rtk_hid2|hid) ;;
  *)
    echo "unsupported GADGET_BACKEND=$GADGET_BACKEND; expected rtk_hid2 or hid" >&2
    exit 2
    ;;
esac

log() {
  mkdir -p "$BASE" "$STATE"
  echo "$(date '+%F %T') $*" >> "$LOG"
  echo "$*"
}

run() {
  if [ "$DRY_RUN" = "1" ]; then
    log "dry-run: $*"
  else
    log "run: $*"
    sh -c "$*"
  fi
}

assert_no_hid2_autostart() {
  [ "$DRY_RUN" = "1" ] && return 0
  if [ -d /data/adb/service.d ]; then
    found="$(ls /data/adb/service.d/*rtk_hid2* /data/adb/service.d/*kvm2* 2>/dev/null || true)"
    if [ -n "$found" ]; then
      log "refuse activate: possible hid2/kvm2 autostart scripts exist: $found"
      return 5
    fi
  fi
  mkdir -p "$BASE"
  cat > "$BASE/README_NO_AUTOSTART.txt" <<'EOF'
kvm2/rtk_hid2 is intentionally non-persistent.
Do not autostart hid2 from /data/adb/service.d.
After reboot, configfs state is expected to return to stock/default.
EOF
}

save_file() {
  src="$1"
  dst="$2"
  [ -e "$src" ] && cat "$src" > "$dst" 2>/dev/null || true
}

restore_file_cmd() {
  dst="$1"
  src="$2"
  [ -f "$src" ] && run "cat '$src' > '$dst'"
  return 0
}

save_stock_once() {
  [ -f "$STATE/idVendor" ] && return
  mkdir -p "$STATE"
  save_file "$G/UDC" "$STATE/g1_udc"
  getprop sys.usb.config > "$STATE/sys_usb_config" 2>/dev/null || true
  for f in idVendor idProduct bcdDevice bcdUSB bDeviceClass bDeviceSubClass bDeviceProtocol bMaxPacketSize0; do
    save_file "$G/$f" "$STATE/$f"
  done
  save_file "$G/strings/0x409/manufacturer" "$STATE/manufacturer"
  save_file "$G/strings/0x409/product" "$STATE/product"
  save_file "$G/strings/0x409/serialnumber" "$STATE/serialnumber"
  : > "$STATE/orig_links"
  for l in "$C"/*; do
    if [ -L "$l" ]; then
      name="$(basename "$l")"
      echo "$name" >> "$STATE/orig_links"
      readlink "$l" > "$STATE/link_$name"
    fi
  done
  log "saved stock g1"
}

unlink_config_links() {
  for l in "$C"/*; do
    [ -L "$l" ] && run "rm -f '$l'"
  done
  return 0
}

link_function() {
  func="$1"
  name="$2"
  run "rm -rf '$C/$name' 2>/dev/null || true"
  run "cd '$G' && ln -s 'functions/$func' 'configs/b.1/$name'"
}

unbind_udc() {
  run "echo '' > '$G/UDC' 2>/dev/null || true"
}

set_usb_config_none_for_gadget() {
  current="$(getprop sys.usb.config 2>/dev/null || true)"
  if [ "$current" != "none" ]; then
    run "setprop sys.usb.config none"
    if [ "$STOP_ADBD_DURING_SWITCH" = "1" ]; then
      run "stop adbd 2>/dev/null || true"
    fi
    USB_CONFIG_SET_NONE_BY_US=1
    run "sleep 2"
  fi
}

restore_usb_config_if_needed() {
  saved="$(cat "$STATE/sys_usb_config" 2>/dev/null || true)"
  [ -n "$saved" ] || saved="adb"
  current="$(getprop sys.usb.config 2>/dev/null || true)"
  if [ "$USB_CONFIG_SET_NONE_BY_US" = "1" ] || [ "$current" = "none" ]; then
    run "setprop sys.usb.config '$saved'"
    if [ "$STOP_ADBD_DURING_SWITCH" = "1" ]; then
      run "start adbd 2>/dev/null || true"
    fi
    run "sleep 2"
  fi
}

discover_logitech_hidraws() {
  LOGI_MOUSE_HIDRAW=""
  LOGI_KEYBOARD_HIDRAW=""
  LOGI_HIDPP_HIDRAW=""
  for h in /sys/class/hidraw/hidraw*; do
    [ -e "$h" ] || continue
    uevent="$(cat "$h/device/uevent" 2>/dev/null || true)"
    echo "$uevent" | grep -qi '0000046D:0000C54D' || \
      echo "$uevent" | grep -qi 'Logitech.*USB Receiver' || continue
    dev="/dev/${h##*/}"
    phys="$(echo "$uevent" | sed -n 's/^HID_PHYS=//p' | head -n 1)"
    case "$phys" in
      *input0) LOGI_MOUSE_HIDRAW="$dev" ;;
      *input1) LOGI_KEYBOARD_HIDRAW="$dev" ;;
      *input2) LOGI_HIDPP_HIDRAW="$dev" ;;
    esac
  done
  [ -n "$LOGI_MOUSE_HIDRAW" ] && \
    [ -n "$LOGI_KEYBOARD_HIDRAW" ] && \
    [ -n "$LOGI_HIDPP_HIDRAW" ]
}

start_bridge_if_configured() {
  BRIDGE_PID=""
  if [ "$SKIP_BRIDGE" = "1" ]; then
    log "bridge skipped by SKIP_BRIDGE=1"
    return 0
  fi
  cmd="${BRIDGE_CMD:-}"
  if [ -z "$cmd" ]; then
    bridge_bin="${BRIDGE_BIN:-$SCRIPT_DIR/native_hid_bridge}"
    if [ -x "$bridge_bin" ]; then
      gadget_mouse="/dev/rtkhid2g0"
      gadget_keyboard="/dev/rtkhid2g1"
      gadget_hidpp="/dev/rtkhid2g2"
      if [ "$GADGET_BACKEND" = "hid" ]; then
        gadget_mouse="/dev/hidg0"
        gadget_keyboard="/dev/hidg1"
        gadget_hidpp="/dev/hidg2"
      fi
      mouse_hidraw="/dev/hidraw0"
      keyboard_hidraw="/dev/hidraw1"
      hidpp_hidraw="/dev/hidraw2"
      if discover_logitech_hidraws; then
        mouse_hidraw="$LOGI_MOUSE_HIDRAW"
        keyboard_hidraw="$LOGI_KEYBOARD_HIDRAW"
        hidpp_hidraw="$LOGI_HIDPP_HIDRAW"
        log "logitech hidraw discovered mouse=$mouse_hidraw keyboard=$keyboard_hidraw hidpp=$hidpp_hidraw"
      else
        log "logitech hidraw auto-discovery failed; falling back to /dev/hidraw0/1/2"
      fi
      cmd="$bridge_bin --duration 0 --log '$BASE/native-bridge-live.log' --report-log-limit 400 --mouse-pair $mouse_hidraw:$gadget_mouse:0 --pair $keyboard_hidraw:$gadget_keyboard:17:0 --hidpp-gadget $gadget_hidpp --hidpp-source $hidpp_hidraw"
      if [ "$GRAB_LOGITECH_INPUT" = "1" ]; then
        cmd="$cmd --grab-logitech-input"
      else
        log "logitech input grab disabled; set GRAB_LOGITECH_INPUT=1 only after host HID is confirmed"
      fi
    fi
  fi
  if [ -z "$cmd" ]; then
    if [ "$BRIDGE_REQUIRED" = "1" ]; then
      log "bridge required but BRIDGE_CMD is empty and native_hid_bridge was not found"
      return 7
    fi
    return 0
  fi
  if [ "$DRY_RUN" = "1" ]; then
    log "dry-run: bridge start: $cmd"
    return 0
  fi
  log "bridge start: $cmd"
  sh -c "exec $cmd" >> "$BASE/bridge.log" 2>&1 &
  BRIDGE_PID="$!"
  echo "$BRIDGE_PID" > "$BRIDGE_PID_FILE"
  log "bridge pid=$BRIDGE_PID"
  sleep 1
  if ! kill -0 "$BRIDGE_PID" 2>/dev/null; then
    log "bridge exited early pid=$BRIDGE_PID"
    BRIDGE_PID=""
    rm -f "$BRIDGE_PID_FILE"
    return 7
  fi
}

kill_matching_bridge_processes() {
  [ "$DRY_RUN" = "1" ] && return 0
  bridge_bin="${BRIDGE_BIN:-$SCRIPT_DIR/native_hid_bridge}"
  for p in /proc/[0-9]*; do
    pid="${p##*/}"
    [ "$pid" = "$$" ] && continue
    cmdline="$(cat "$p/cmdline" 2>/dev/null | tr '\000' ' ' || true)"
    case "$cmdline" in
      *kvm2_rtk_hid2_manager.sh*) ;;
      *"$bridge_bin"*--duration*hidg*)
        log "bridge residual stop pid=$pid cmd=$cmdline"
        kill "$pid" 2>/dev/null || true
        ;;
      *"$bridge_bin"*--duration*rtkhid2g*)
        log "bridge residual stop pid=$pid cmd=$cmdline"
        kill "$pid" 2>/dev/null || true
        ;;
    esac
  done
  for _ in 1 2 3 4 5 6 7 8 9 10; do
    still_running=0
    for p in /proc/[0-9]*; do
      pid="${p##*/}"
      [ "$pid" = "$$" ] && continue
      cmdline="$(cat "$p/cmdline" 2>/dev/null | tr '\000' ' ' || true)"
      case "$cmdline" in
        *kvm2_rtk_hid2_manager.sh*) ;;
        *"$bridge_bin"*--duration*hidg*) still_running=1 ;;
        *"$bridge_bin"*--duration*rtkhid2g*) still_running=1 ;;
      esac
    done
    [ "$still_running" = "0" ] && return 0
    sleep 1
  done
  return 0
}

stop_bridge_if_running() {
  if [ -z "${BRIDGE_PID:-}" ] && [ -f "$BRIDGE_PID_FILE" ]; then
    BRIDGE_PID="$(cat "$BRIDGE_PID_FILE" 2>/dev/null || true)"
  fi
  if [ -z "${BRIDGE_PID:-}" ]; then
    kill_matching_bridge_processes
    return 0
  fi
  if [ "$DRY_RUN" = "1" ]; then
    log "dry-run: bridge stop pid=$BRIDGE_PID"
    BRIDGE_PID=""
    return 0
  fi
  if kill -0 "$BRIDGE_PID" 2>/dev/null; then
    log "bridge stop pid=$BRIDGE_PID"
    kill "$BRIDGE_PID" 2>/dev/null || true
    for _ in 1 2 3 4 5 6 7 8 9 10; do
      kill -0 "$BRIDGE_PID" 2>/dev/null || break
      sleep 1
    done
    kill -9 "$BRIDGE_PID" 2>/dev/null || true
  fi
  BRIDGE_PID=""
  rm -f "$BRIDGE_PID_FILE"
  kill_matching_bridge_processes
  return 0
}

write_active_marker() {
  reason="$1"
  [ "$DRY_RUN" = "1" ] && {
    log "dry-run: write active marker reason=$reason"
    return 0
  }
  mkdir -p "$STATE"
  {
    echo "reason=$reason"
    echo "time=$(date '+%F %T')"
    echo "pid=$$"
  } > "$ACTIVE_MARKER"
}

clear_active_marker() {
  [ "$DRY_RUN" = "1" ] && {
    log "dry-run: clear active marker"
    return 0
  }
  rm -f "$ACTIVE_MARKER"
}

restore_stock() {
  save_stock_once
  udc="$(cat "$STATE/g1_udc" 2>/dev/null || true)"
  [ -n "$udc" ] || udc="$(cat "$G/UDC" 2>/dev/null || true)"
  current_usb_config="$(getprop sys.usb.config 2>/dev/null || true)"
  framework_restore=0
  if [ "$USB_CONFIG_SET_NONE_BY_US" = "1" ] || [ "$current_usb_config" = "none" ]; then
    framework_restore=1
  fi
  unbind_udc
  unlink_config_links
  for f in idVendor idProduct bcdDevice bcdUSB bDeviceClass bDeviceSubClass bDeviceProtocol bMaxPacketSize0; do
    restore_file_cmd "$G/$f" "$STATE/$f"
  done
  restore_file_cmd "$G/strings/0x409/manufacturer" "$STATE/manufacturer"
  restore_file_cmd "$G/strings/0x409/product" "$STATE/product"
  restore_file_cmd "$G/strings/0x409/serialnumber" "$STATE/serialnumber"
  if [ "$framework_restore" = "0" ] && [ -f "$STATE/orig_links" ]; then
    while IFS= read -r name; do
      [ -n "$name" ] || continue
      target="$(cat "$STATE/link_$name" 2>/dev/null || true)"
      func="${target##*functions/}"
      if [ -n "$func" ] && [ "$func" != "$target" ] && [ -d "$G/functions/$func" ]; then
        link_function "$func" "$name"
      fi
    done < "$STATE/orig_links"
  fi
  for d in "$G"/functions/rtk_hid2.*; do
    [ -d "$d" ] && run "rmdir '$d' 2>/dev/null || true"
  done
  for d in "$G"/functions/hid.kvm2_*; do
    [ -d "$d" ] && run "rmdir '$d' 2>/dev/null || true"
  done
  for d in "$G"/functions/hid.codex*; do
    [ -d "$d" ] && run "rmdir '$d' 2>/dev/null || true"
  done
  run "rmmod rtk_hid2 2>/dev/null || true"
  if [ "$framework_restore" = "1" ]; then
    restore_usb_config_if_needed
  elif [ -n "$udc" ]; then
    run "echo '$udc' > '$G/UDC'"
  fi
  log "restore requested dry_run=$DRY_RUN"
}

write_descriptor() {
  name="$1"
  label="$2"
  hex="$3"
  path="$G/functions/$name/report_desc"
  if [ "$DRY_RUN" = "1" ]; then
    log "dry-run: write descriptor $name bytes=$((${#hex} / 2))"
  elif [ -f "$BASE/descriptors/$label.bin" ]; then
    cat "$BASE/descriptors/$label.bin" > "$path"
  elif command -v xxd >/dev/null 2>&1; then
    printf '%s' "$hex" | xxd -r -p > "$path"
  else
    log "no descriptor binary and no xxd: $label"
    return 4
  fi
}

create_rtk_hid2_function() {
  name="$1"
  subclass="$2"
  protocol="$3"
  report_length="$4"
  label="$5"
  hex="$6"
  dir="$G/functions/$name"
  run "mkdir '$dir'"
  run "echo '$subclass' > '$dir/subclass'"
  run "echo '$protocol' > '$dir/protocol'"
  run "echo '$report_length' > '$dir/report_length'"
  run "echo 1 > '$dir/no_out_endpoint'"
  write_descriptor "$name" "$label" "$hex"
}

probe_rtk_hid2_type() {
  probe="$G/functions/rtk_hid2.__codex_probe"
  if [ "$DRY_RUN" = "1" ]; then
    log "dry-run: probe mkdir '$probe'"
    return 0
  fi
  if mkdir "$probe" 2>> "$LOG"; then
    rmdir "$probe" 2>> "$LOG" || true
    log "rtk_hid2 configfs type is available"
    return 0
  fi
  log "rtk_hid2 configfs type is not available; abort before touching UDC"
  return 3
}

probe_hid_type() {
  probe="$G/functions/hid.__codex_probe"
  if [ "$DRY_RUN" = "1" ]; then
    log "dry-run: probe mkdir '$probe'"
    return 0
  fi
  if mkdir "$probe" 2>> "$LOG"; then
    rmdir "$probe" 2>> "$LOG" || true
    log "hid configfs type is available"
    return 0
  fi
  log "hid configfs type is not available; abort before touching UDC"
  return 3
}

check_descriptor_writer() {
  [ "$DRY_RUN" = "1" ] && return 0
  if [ -f "$BASE/descriptors/mouse.bin" ] && [ -f "$BASE/descriptors/keyboard.bin" ] && [ -f "$BASE/descriptors/hidpp.bin" ]; then
    return 0
  fi
  if command -v xxd >/dev/null 2>&1; then
    return 0
  fi
  log "missing descriptor binaries under $BASE/descriptors and xxd is unavailable; abort before touching UDC"
  return 4
}

ensure_rtk_hid2_module() {
  if grep '^rtk_hid2 ' /proc/modules >/dev/null 2>&1; then
    log "rtk_hid2 module already loaded"
    return 0
  fi
  if [ "$DRY_RUN" = "1" ]; then
    log "dry-run: insmod '$KO_PATH'"
    MODULE_LOADED_BY_US=1
    return 0
  fi
  [ -f "$KO_PATH" ] || {
    log "missing module: $KO_PATH"
    return 6
  }
  run "insmod '$KO_PATH'"
  MODULE_LOADED_BY_US=1
  grep '^rtk_hid2 ' /proc/modules >/dev/null 2>&1 || {
    log "rtk_hid2 module not visible after insmod"
    return 6
  }
}

ensure_gadget_backend() {
  if [ "$GADGET_BACKEND" = "rtk_hid2" ]; then
    ensure_rtk_hid2_module || return $?
    probe_rtk_hid2_type || return $?
  else
    probe_hid_type || return $?
  fi
}

unload_rtk_hid2_if_needed() {
  if [ "${MODULE_LOADED_BY_US:-0}" = "1" ]; then
    run "rmmod rtk_hid2 2>/dev/null || true"
    MODULE_LOADED_BY_US=0
  fi
}

remove_rtk_hid2_functions() {
  for d in \
    "$G/functions/rtk_hid2.Mouse0" \
    "$G/functions/rtk_hid2.Keyboard1" \
    "$G/functions/rtk_hid2.Hidpp2" \
    "$G/functions/rtk_hid2.__codex_probe" \
    "$G/functions/hid.codex0" \
    "$G/functions/hid.codex1" \
    "$G/functions/hid.codex2" \
    "$G/functions/hid.kvm2_mouse" \
    "$G/functions/hid.kvm2_keyboard" \
    "$G/functions/hid.kvm2_hidpp" \
    "$G/functions/hid.__codex_probe"
  do
    [ -d "$d" ] && run "rmdir '$d' 2>/dev/null || true"
  done
  return 0
}

stage_functions() {
  assert_no_hid2_autostart || exit $?
  check_descriptor_writer || exit $?
  ensure_gadget_backend || exit $?

  if [ "$DRY_RUN" = "0" ]; then
    STAGE_CLEANUP=1
    trap 'code=$?; if [ "${STAGE_CLEANUP:-0}" = "1" ]; then log "stage cleanup"; remove_rtk_hid2_functions || true; unload_rtk_hid2_if_needed || true; fi; exit "$code"' EXIT
  fi

  mouse='05010902a1010901a100951075011500250105091901291081029502751016018026ff7f0501093009318106950175081581257f093881069501050c0a38028106c00600ff09f175089505150026ff008100c0'
  keyboard='05010906a1018501050719e029e715002501950881029505050819012905910295017503910395707501050719042973810295051987298b81029503199029928102c0050c0901a101850395027510150126ff0219012aff028100c005010980a10185049501750215012503098209810983810075068103c0'
  hidpp='0600ff0901a101851095067508150026ff000901810009019100c00600ff0902a101851195137508150026ff000902810009029100c0'

  remove_rtk_hid2_functions
  if [ "$GADGET_BACKEND" = "hid" ]; then
    create_rtk_hid2_function hid.codex0 1 2 "$MOUSE_REPORT_LENGTH" mouse "$mouse"
    create_rtk_hid2_function hid.codex1 1 1 "$KEYBOARD_REPORT_LENGTH" keyboard "$keyboard"
    create_rtk_hid2_function hid.codex2 0 0 "$HIDPP_REPORT_LENGTH" hidpp "$hidpp"
  else
    create_rtk_hid2_function rtk_hid2.Mouse0 1 2 "$MOUSE_REPORT_LENGTH" mouse "$mouse"
    create_rtk_hid2_function rtk_hid2.Keyboard1 1 1 "$KEYBOARD_REPORT_LENGTH" keyboard "$keyboard"
    create_rtk_hid2_function rtk_hid2.Hidpp2 0 0 "$HIDPP_REPORT_LENGTH" hidpp "$hidpp"
  fi

  log "stage created functions"
  ls -ld "$G/functions/rtk_hid2."* "$G/functions/hid.codex"* "$G/functions/hid.kvm2_"* 2>/dev/null || true
  ls -l /dev/rtkhid2g* /dev/hidg* 2>/dev/null || true
  grep '^rtk_hid2 ' /proc/modules 2>/dev/null || true

  remove_rtk_hid2_functions
  unload_rtk_hid2_if_needed
  STAGE_CLEANUP=0
  trap - EXIT
  log "stage-functions completed dry_run=$DRY_RUN"
}

activate_logitech() {
  save_stock_once
  assert_no_hid2_autostart || exit $?
  ensure_gadget_backend || exit $?
  check_descriptor_writer || exit $?

  if [ "$DRY_RUN" = "0" ]; then
    RESTORE_ON_ERROR=1
    trap 'code=$?; if [ "${RESTORE_ON_ERROR:-0}" = "1" ]; then log "activate failed; restoring stock"; restore_stock || true; fi; exit "$code"' EXIT
  fi

  mouse='05010902a1010901a100951075011500250105091901291081029502751016018026ff7f0501093009318106950175081581257f093881069501050c0a38028106c00600ff09f175089505150026ff008100c0'
  keyboard='05010906a1018501050719e029e715002501950881029505050819012905910295017503910395707501050719042973810295051987298b81029503199029928102c0050c0901a101850395027510150126ff0219012aff028100c005010980a10185049501750215012503098209810983810075068103c0'
  hidpp='0600ff0901a101851095067508150026ff000901810009019100c00600ff0902a101851195137508150026ff000902810009029100c0'

  udc="$(cat "$G/UDC" 2>/dev/null || true)"
  [ -n "$udc" ] || udc="$(cat "$STATE/g1_udc" 2>/dev/null || true)"
  set_usb_config_none_for_gadget
  unbind_udc
  unlink_config_links
  run "sleep 1"
  unlink_config_links

  run "echo 0x046d > '$G/idVendor'"
  run "echo 0xc54d > '$G/idProduct'"
  run "echo 0x1403 > '$G/bcdDevice'"
  run "echo 0x0200 > '$G/bcdUSB'"
  run "echo 0x00 > '$G/bDeviceClass'"
  run "echo 0x00 > '$G/bDeviceSubClass'"
  run "echo 0x00 > '$G/bDeviceProtocol'"
  run "echo 0x40 > '$G/bMaxPacketSize0'"
  run "echo Logitech > '$G/strings/0x409/manufacturer'"
  run "echo 'USB Receiver' > '$G/strings/0x409/product'"
  run "echo '3089335D3335' > '$G/strings/0x409/serialnumber'"

  if [ "$GADGET_BACKEND" = "hid" ]; then
    [ -d "$G/functions/hid.codex0" ] || create_rtk_hid2_function hid.codex0 1 2 "$MOUSE_REPORT_LENGTH" mouse "$mouse"
    [ -d "$G/functions/hid.codex1" ] || create_rtk_hid2_function hid.codex1 1 1 "$KEYBOARD_REPORT_LENGTH" keyboard "$keyboard"
    [ -d "$G/functions/hid.codex2" ] || create_rtk_hid2_function hid.codex2 0 0 "$HIDPP_REPORT_LENGTH" hidpp "$hidpp"
    link_function hid.codex0 codex0
    link_function hid.codex1 codex1
    link_function hid.codex2 codex2
  else
    [ -d "$G/functions/rtk_hid2.Mouse0" ] || create_rtk_hid2_function rtk_hid2.Mouse0 1 2 "$MOUSE_REPORT_LENGTH" mouse "$mouse"
    [ -d "$G/functions/rtk_hid2.Keyboard1" ] || create_rtk_hid2_function rtk_hid2.Keyboard1 1 1 "$KEYBOARD_REPORT_LENGTH" keyboard "$keyboard"
    [ -d "$G/functions/rtk_hid2.Hidpp2" ] || create_rtk_hid2_function rtk_hid2.Hidpp2 0 0 "$HIDPP_REPORT_LENGTH" hidpp "$hidpp"
    link_function rtk_hid2.Mouse0 f1
    link_function rtk_hid2.Keyboard1 f2
    link_function rtk_hid2.Hidpp2 f3
  fi
  if [ -n "$udc" ]; then
    run "echo '$udc' > '$G/UDC'"
  fi
  ls -l /dev/rtkhid2g* /dev/hidg* 2>/dev/null || true
  grep '^rtk_hid2 ' /proc/modules 2>/dev/null || true
  RESTORE_ON_ERROR=0
  trap - EXIT
  log "non-persistent mode: no hid2 autostart; reboot defaults to stock rtk_hid"
  log "activate requested dry_run=$DRY_RUN"
}

activate_timed() {
  hold="${HOLD_SECONDS:-30}"
  write_active_marker "timed"
  if [ "$DRY_RUN" = "0" ]; then
    TIMED_CLEANUP=1
    timed_cleanup() {
      code=$?
      if [ "${TIMED_CLEANUP:-0}" = "1" ]; then
        TIMED_CLEANUP=0
        log "activate-timed interrupted or failed; restoring stock"
        stop_bridge_if_running || true
        restore_stock || true
        clear_active_marker || true
      fi
      trap - EXIT HUP INT TERM
      exit "$code"
    }
    trap timed_cleanup EXIT HUP INT TERM
  fi
  activate_logitech
  start_bridge_if_configured
  log "timed activation holding for ${hold}s"
  sleep "$hold"
  stop_bridge_if_running
  restore_stock
  clear_active_marker
  TIMED_CLEANUP=0
  trap - EXIT HUP INT TERM
  log "activate-timed completed"
}

start_host() {
  assert_no_hid2_autostart || exit $?
  BRIDGE_REQUIRED=1
  write_active_marker "starting"
  if [ "$DRY_RUN" = "0" ]; then
    START_HOST_CLEANUP=1
    trap 'code=$?; if [ "${START_HOST_CLEANUP:-0}" = "1" ]; then log "start-host failed; restoring stock"; stop_bridge_if_running || true; restore_stock || true; clear_active_marker || true; fi; exit "$code"' EXIT
  fi
  activate_logitech
  start_bridge_if_configured
  write_active_marker "active"
  START_HOST_CLEANUP=0
  trap - EXIT
  log "start-host active; run stop-host to restore stock"
}

stop_host() {
  stop_bridge_if_running
  restore_stock
  clear_active_marker
  log "stop-host completed"
}

boot_guard() {
  if [ ! -f "$ACTIVE_MARKER" ]; then
    log "boot-guard: no active marker; stock/default path remains untouched"
    return 0
  fi
  log "boot-guard: detected unclean kvm2 active marker; restoring stock rtk_hid"
  stop_bridge_if_running || true
  restore_stock || true
  clear_active_marker || true
  log "boot-guard completed"
}

status() {
  log "mode=status dry_run=$DRY_RUN"
  echo "--- script/runtime ---"
  echo "script_dir=$SCRIPT_DIR"
  echo "base=$BASE"
  echo "ko_path=$KO_PATH"
  echo "active_marker=$ACTIVE_MARKER"
  echo "gadget_backend=$GADGET_BACKEND stop_adbd_during_switch=$STOP_ADBD_DURING_SWITCH skip_bridge=$SKIP_BRIDGE grab_logitech_input=$GRAB_LOGITECH_INPUT"
  echo "report_lengths mouse=$MOUSE_REPORT_LENGTH keyboard=$KEYBOARD_REPORT_LENGTH hidpp=$HIDPP_REPORT_LENGTH"
  echo "--- g1 identity ---"
  cat "$G/idVendor" "$G/idProduct" "$G/strings/0x409/manufacturer" "$G/strings/0x409/product" "$G/UDC" 2>/dev/null || true
  echo "--- functions ---"
  find "$G/functions" -maxdepth 1 -mindepth 1 -type d -print 2>/dev/null | sort || true
  echo "--- config links ---"
  ls -la "$C" 2>/dev/null || true
  echo "--- rtk_hid2 module ---"
  grep '^rtk_hid2 ' /proc/modules 2>/dev/null || true
  echo "--- gadget dev nodes ---"
  ls -l /dev/rtkhid2g* /dev/hidg* 2>/dev/null || true
  echo "--- active marker / bridge pid ---"
  cat "$ACTIVE_MARKER" 2>/dev/null || true
  cat "$BRIDGE_PID_FILE" 2>/dev/null || true
  echo "--- logitech hidraw discovery ---"
  if discover_logitech_hidraws; then
    echo "mouse=$LOGI_MOUSE_HIDRAW keyboard=$LOGI_KEYBOARD_HIDRAW hidpp=$LOGI_HIDPP_HIDRAW"
  else
    echo "not found"
  fi
  echo "--- possible hid2 autostart scripts ---"
  ls /data/adb/service.d/*rtk_hid2* /data/adb/service.d/*kvm2* 2>/dev/null || true
  echo "--- restore guard ---"
  ls -l /data/adb/service.d/99-codex-usb-restore-guard.sh 2>/dev/null || true
}

case "$MODE" in
  status)
    status
    ;;
  stage-functions)
    stage_functions
    ;;
  activate)
    activate_logitech
    ;;
  activate-timed)
    activate_timed
    ;;
  start-host)
    start_host
    ;;
  stop-host)
    stop_host
    ;;
  boot-guard)
    boot_guard
    ;;
  restore)
    restore_stock
    ;;
  *)
    echo "usage: $0 {status|stage-functions|activate|activate-timed|start-host|stop-host|boot-guard|restore} [--commit]" >&2
    exit 2
    ;;
esac
