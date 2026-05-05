#!/usr/bin/env bash
set -euo pipefail

# 在已获得 root/vendor 可写权限的设备上，启用 Realtek 原生 Type-A raw passthrough 分支。
# 这个脚本不会刷机、不会解锁、不会替换 APK；如果 adb root 或 vendor remount 不可用，会直接退出。

ADB="${ADB:-/opt/homebrew/Caskroom/android-platform-tools/37.0.0/platform-tools/adb}"
MODEL_INI="${MODEL_INI:-/mnt/vendor/tvconfigs/model/WW_MNT_M01_COST_eDP_4K2K_165Hz.ini}"
INTERNAL_SWITCH_USB_PORTS="${INTERNAL_SWITCH_USB_PORTS:-0,1}"
LOCAL_BACKUP_DIR="${LOCAL_BACKUP_DIR:-backups/raw-usb-passthrough-$(date +%Y%m%d-%H%M%S)}"

die() {
  printf 'ERROR: %s\n' "$*" >&2
  exit 1
}

need_adb() {
  [[ -x "$ADB" ]] || die "找不到 adb: $ADB"
  "$ADB" get-state >/dev/null 2>&1 || die "没有在线 ADB 设备"
}

ensure_root_shell() {
  "$ADB" root >/dev/null 2>&1 || true
  "$ADB" wait-for-device
  local id_out
  id_out="$("$ADB" shell id | tr -d '\r')"
  [[ "$id_out" == uid=0* ]] || die "当前不是 root shell: $id_out"
}

ensure_vendor_writable() {
  "$ADB" remount >/dev/null 2>&1 || true
  "$ADB" shell "test -w '$(dirname "$MODEL_INI")'" >/dev/null 2>&1 \
    || die "vendor tvconfigs 仍不可写；不自动 disable-verity/刷机"
}

patch_ini() {
  local src="$1"
  local dst="$2"
  awk -v ports="$INTERNAL_SWITCH_USB_PORTS" '
    BEGIN { in_monitor = 0; done = 0 }
    /^\[Monitor\][[:space:]]*$/ {
      in_monitor = 1
      print
      next
    }
    /^\[/ {
      if (in_monitor && !done) {
        print "InternalSwitchUsbPort = " ports ";"
        done = 1
      }
      in_monitor = 0
      print
      next
    }
    in_monitor && /^[[:space:]]*InternalSwitchUsbPort[[:space:]]*=/ {
      print "InternalSwitchUsbPort = " ports ";"
      done = 1
      next
    }
    in_monitor && /^[[:space:]]*InternalHubSwitch[[:space:]]*=/ {
      print
      if (!done) {
        print "InternalSwitchUsbPort = " ports ";"
        done = 1
      }
      next
    }
    { print }
    END {
      if (in_monitor && !done) {
        print "InternalSwitchUsbPort = " ports ";"
      }
    }
  ' "$src" > "$dst"
}

main() {
  need_adb
  ensure_root_shell
  ensure_vendor_writable

  "$ADB" shell "test -f '$MODEL_INI'" >/dev/null 2>&1 || die "设备上不存在 model ini: $MODEL_INI"

  mkdir -p "$LOCAL_BACKUP_DIR"
  "$ADB" pull "$MODEL_INI" "$LOCAL_BACKUP_DIR/original.ini" >/dev/null
  cp "$LOCAL_BACKUP_DIR/original.ini" "$LOCAL_BACKUP_DIR/original.ini.bak"

  patch_ini "$LOCAL_BACKUP_DIR/original.ini" "$LOCAL_BACKUP_DIR/patched.ini"
  if cmp -s "$LOCAL_BACKUP_DIR/original.ini" "$LOCAL_BACKUP_DIR/patched.ini"; then
    printf '配置已包含 InternalSwitchUsbPort=%s，继续确认全局开关。\n' "$INTERNAL_SWITCH_USB_PORTS"
  fi

  local device_backup="/sdcard/kvm_raw_usb_backup_$(date +%Y%m%d-%H%M%S).ini"
  "$ADB" shell "cp -p '$MODEL_INI' '$device_backup'"
  "$ADB" push "$LOCAL_BACKUP_DIR/patched.ini" /data/local/tmp/kvm_raw_usb_patched.ini >/dev/null
  "$ADB" shell "cat /data/local/tmp/kvm_raw_usb_patched.ini > '$MODEL_INI'"
  "$ADB" shell "settings put global usb_redirect_switch 2"

  printf '已写入配置: %s\n' "$MODEL_INI"
  printf '本地备份目录: %s\n' "$LOCAL_BACKUP_DIR"
  printf '设备备份文件: %s\n' "$device_backup"
  "$ADB" shell "grep -n 'InternalSwitchUsbPort\\|InternalHubSwitch\\|isShowUSBRedirect' '$MODEL_INI'; settings get global usb_redirect_switch"
  printf '建议切换一次输入源，或重启 com.realtek.tv/整机，让 Realtek KVM 重新读取配置。\n'
}

main "$@"
