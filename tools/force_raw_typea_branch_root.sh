#!/usr/bin/env bash
set -euo pipefail

# root 版 Realtek raw Type-A 分支复刻脚本。
# 只写运行态 settings/AIDL/sysfs，不刷分区、不替换 APK、不触碰 USB gadget。

ADB="${ADB:-/Users/cuijianxiong/Library/Android/sdk/platform-tools/adb}"
MAGISK_SU="${MAGISK_SU:-/debug_ramdisk/magisk}"
TYPEC_ZIP="${TYPEC_ZIP:-build/rtk-typec-raw-probe/RtkTypecRawProbe.zip}"
OUT="${OUT:-analysis/force-raw-typea-root-$(date +%Y%m%d-%H%M%S)}"

die() {
  printf 'ERROR: %s\n' "$*" >&2
  exit 1
}

need_adb() {
  [[ -x "$ADB" ]] || die "找不到 adb: $ADB"
  "$ADB" get-state >/dev/null 2>&1 || die "没有在线 ADB 设备"
  [[ -f "$TYPEC_ZIP" ]] || die "缺少 TypeC probe: $TYPEC_ZIP"
}

root_shell() {
  local cmd="$1"
  cmd="${cmd//\'/\'\\\'\'}"
  "$ADB" shell "$MAGISK_SU su -c '$cmd'"
}

capture_mac_usb() {
  local label="$1"
  ioreg -p IOUSB -l -w0 >"$OUT/${label}.mac-ioreg.txt" || true
  rg -a -i -C 8 'Logitech|046d|c54d|USB Receiver|CHERRY|PIXIU|C3APRO|USB2\.1 Hub|VIA Labs|Genesys|802\.11ac' \
    "$OUT/${label}.mac-ioreg.txt" >"$OUT/${label}.mac-interesting.txt" || true
}

capture_android_usb() {
  local label="$1"
  root_shell "id; cat /proc/self/attr/current; getprop ro.boot.vbmeta.device_state; getprop ro.boot.verifiedbootstate; getprop sys.usb.config; getprop sys.usb.state; settings get global usb_redirect_switch; settings get global mouse_keyboard_redirect_status" \
    >"$OUT/${label}.identity.txt" 2>&1 || true
  root_shell "for f in select_hub force_upstream_port_only typea_switch_mode typea_port_switch_mode power_monitor_value; do echo \"### \$f\"; cat /sys/usb_hub0/\$f 2>&1; done" \
    >"$OUT/${label}.sysfs-usb-hub0.txt" 2>&1 || true
  root_shell "dumpsys usb" >"$OUT/${label}.dumpsys-usb.txt" 2>&1 || true
  rg -a -n -C 3 'Logitech|CHERRY|046d|c54d|05e3|USB Receiver|PIXIU|Genesys' \
    "$OUT/${label}.dumpsys-usb.txt" >"$OUT/${label}.android-interesting.txt" || true
}

run_typec() {
  local label="$1"
  shift
  root_shell "CLASSPATH=/data/local/tmp/RtkTypecRawProbe.zip app_process /system/bin RtkTypecRawProbe $*" \
    >"$OUT/${label}.txt" 2>&1 || true
}

apply_raw_runtime_state() {
  # 和 stock raw 分支等价的运行态状态：全局 raw 开关 + hub0 所有 Type-A 口 always-to-PC。
  root_shell "settings put global usb_redirect_switch 2; settings put global mouse_keyboard_redirect_status 1"
  run_typec "10-enable-hidg-global" enableHIDGGlobal true
  run_typec "11-enable-reverse-hub0" enableReverse 0 true
  run_typec "12-enable-hidg-hub0" enableHIDG 0 true
  run_typec "13-select-hub0" selectHub 0
  run_typec "14-set-output-0" setOutput 0
  run_typec "15-set-auto-hub0-mode2" setAuto 0 2
  for port in 0 1 2 3; do
    run_typec "20-set-typea-hub0-port${port}-mode2" setTypeA 0 "$port" 2
  done

  # AIDL 已知有时返回 false；这里直接写 sysfs 做最终对齐。
  root_shell "echo 2 > /sys/usb_hub0/typea_switch_mode; for p in 0 1 2 3; do echo \"\$p,2\" > /sys/usb_hub0/typea_port_switch_mode; done" \
    >"$OUT/30-sysfs-force-mode2.txt" 2>&1 || true
}

main() {
  need_adb
  mkdir -p "$OUT"
  printf '%s\n' "$OUT" >"$OUT/path.txt"

  "$ADB" devices -l >"$OUT/adb-devices.txt" 2>&1 || true
  "$ADB" push "$TYPEC_ZIP" /data/local/tmp/RtkTypecRawProbe.zip >/dev/null

  capture_android_usb "00-before"
  capture_mac_usb "00-before"
  run_typec "01-probe-before" probe

  apply_raw_runtime_state
  sleep 2

  run_typec "40-probe-after" probe
  capture_android_usb "40-after"
  capture_mac_usb "40-after"

  printf '输出目录: %s\n' "$OUT"
  printf '重点看: %s/%s 和 %s/%s\n' "$OUT" "40-after.sysfs-usb-hub0.txt" "$OUT" "40-after.mac-interesting.txt"
}

main "$@"
