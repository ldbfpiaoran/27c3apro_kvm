#!/usr/bin/env bash
set -euo pipefail

# 可逆限制指定非核心包的后台能力。默认保护系统、Realtek 和 TCL 核心界面/设置/管理包。
# 用法：
#   tools/restrict_tv_package_background.sh com.tcl.ffeducation
#   tools/restrict_tv_package_background.sh --reset com.tcl.ffeducation

ADB="${ADB:-/Users/cuijianxiong/Library/Android/sdk/platform-tools/adb}"
MODE="restrict"

if [ "${1:-}" = "--reset" ]; then
  MODE="reset"
  shift
fi

if [ "$#" -eq 0 ]; then
  echo "usage: $0 [--reset] <package> [package...]" >&2
  exit 2
fi

is_protected_package() {
  case "$1" in
    android|com.android.*|com.google.*|com.realtek.*|vendor.*|com.snm.upgrade|com.topjohnwu.magisk) return 0 ;;
    com.tcl.cyberui|com.tcl.settings|com.tcl.appmarket2|com.tcl.vod|com.tcl.MultiScreenInteraction_TV) return 0 ;;
    com.tcl.ttvs|com.tcl.usercenter|com.tcl.ui_mediaCenter|com.tcl.versionUpdateApp) return 0 ;;
    com.sohu.inputmethod.sogou.tv) return 0 ;;
    *) return 1 ;;
  esac
}

"$ADB" get-state >/dev/null

for pkg in "$@"; do
  if is_protected_package "$pkg"; then
    echo "refuse protected package: $pkg" >&2
    exit 3
  fi

  if [ "$MODE" = "reset" ]; then
    echo "reset appops: $pkg"
    "$ADB" shell cmd appops reset "$pkg"
    continue
  fi

  echo "restrict background appops: $pkg"
  "$ADB" shell pm enable "$pkg" >/dev/null || true
  "$ADB" shell am force-stop "$pkg" >/dev/null || true
  "$ADB" shell cmd appops set "$pkg" RUN_IN_BACKGROUND ignore || true
  "$ADB" shell cmd appops set "$pkg" RUN_ANY_IN_BACKGROUND ignore || true
  "$ADB" shell cmd appops set "$pkg" WAKE_LOCK ignore || true
  "$ADB" shell cmd appops set "$pkg" SYSTEM_ALERT_WINDOW ignore || true
  "$ADB" shell cmd appops set "$pkg" START_FOREGROUND ignore || true
  "$ADB" shell cmd appops get "$pkg"
done
