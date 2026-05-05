#!/usr/bin/env bash
set -euo pipefail

# 只读采集底层 USB mux/GPIO/device-tree 线索。
# 不写 sysfs，不切 mux，不重启设备。

ADB="${ADB:-/Users/cuijianxiong/Library/Android/sdk/platform-tools/adb}"
MAGISK_SU="${MAGISK_SU:-/debug_ramdisk/magisk}"
OUT="${OUT:-analysis/root-mux-readonly-$(date +%Y%m%d-%H%M%S)}"

die() {
  printf 'ERROR: %s\n' "$*" >&2
  exit 1
}

need_adb() {
  [[ -x "$ADB" ]] || die "找不到 adb: $ADB"
  "$ADB" get-state >/dev/null 2>&1 || die "没有在线 ADB 设备"
}

root_shell() {
  local cmd="$1"
  cmd="${cmd//\'/\'\\\'\'}"
  "$ADB" shell "$MAGISK_SU su -c '$cmd'"
}

capture_root() {
  local name="$1"
  local cmd="$2"
  root_shell "$cmd" >"$OUT/$name" 2>&1 || true
}

main() {
  need_adb
  mkdir -p "$OUT"
  printf '%s\n' "$OUT" >"$OUT/path.txt"

  "$ADB" devices -l >"$OUT/adb-devices.txt" 2>&1 || true

  capture_root identity-usb-state.txt \
    "id; getenforce; getprop ro.boot.slot_suffix; getprop ro.boot.vbmeta.device_state; getprop ro.boot.verifiedbootstate; getprop sys.usb.config; getprop sys.usb.state; settings get global usb_redirect_switch; settings get global mouse_keyboard_redirect_status"

  capture_root getprop-usb-kvm.txt \
    "getprop | grep -iE \"usb|typec|type-c|kvm|hub|gpio|mux|mps|multi|project|input|source\""

  capture_root mounts.txt \
    "mount"

  capture_root block-by-name.txt \
    "ls -laZ /dev/block/by-name 2>&1 | grep -iE \"usb|typec|tvconfigs|boot|vendor|dtbo|vbmeta\""

  capture_root sys-usb-hub0.txt \
    "for f in /sys/usb_hub0/*; do echo \"### \$f\"; cat \"\$f\" 2>&1; done"

  capture_root sysfs-ls.txt \
    "ls -laZ /sys/usb_hub0 /sys/class/gpio /sys/kernel/debug /sys/kernel/debug/pinctrl 2>&1"

  capture_root debug-gpio.txt \
    "cat /sys/kernel/debug/gpio 2>&1"

  capture_root debug-pinctrl-files.txt \
    "find /sys/kernel/debug/pinctrl -maxdepth 3 2>&1"

  capture_root debug-pinctrl-selected.txt \
    "for f in /sys/kernel/debug/pinctrl/*/pinmux-pins /sys/kernel/debug/pinctrl/*/pins /sys/kernel/debug/pinctrl/*/gpio-ranges; do echo \"### \$f\"; cat \"\$f\" 2>&1; done"

  capture_root proc-device-tree-matches.txt \
    "find /proc/device-tree -maxdepth 7 2>/dev/null | grep -iE \"usb|typec|type-c|hub|mux|gpio|switch|otg|xhci|dwc|vbus|hdmi|dp|kvm\""

  capture_root platform-device-matches.txt \
    "find /sys/bus/platform/devices -maxdepth 3 2>/dev/null | grep -iE \"usb|typec|type-c|hub|mux|gpio|switch|otg|xhci|dwc|vbus|hdmi|dp|kvm\""

  capture_root sys-devices-matches.txt \
    "find /sys/devices -maxdepth 5 2>/dev/null | grep -iE \"usb|typec|type-c|hub|mux|gpio|switch|otg|xhci|dwc|vbus|hdmi|dp|kvm\" | head -1000"

  capture_root dmesg-usb-gpio-tail.txt \
    "dmesg | grep -iE \"usb_hub|rtk_usb|typec|type-c|gpio|pinctrl|xhci|dwc|otg|vbus|hub|logitech|046d|c54d|kvm|mux|switch\" | tail -800"

  capture_root dumpsys-usb.txt \
    "dumpsys usb"

  printf '输出目录: %s\n' "$OUT"
}

main "$@"
