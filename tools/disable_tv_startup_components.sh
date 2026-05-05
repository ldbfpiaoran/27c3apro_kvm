#!/usr/bin/env bash
set -euo pipefail

# 仅禁用用户明确批准的非核心应用启动/后台接收器组件。
# 不禁用整包，不删除 APK。用 --reset 恢复组件默认状态。

ADB="${ADB:-/Users/cuijianxiong/Library/Android/sdk/platform-tools/adb}"
MODE="disable"

if [ "${1:-}" = "--reset" ]; then
  MODE="reset"
fi

COMPONENTS=(
  "com.tcl.common.weather:com.tcl.common.weather/com.tcl.common.weather.receiver.MyBroadCastReceiver"
  "com.tcl.tliveplay:com.tcl.tliveplay/androidx.work.impl.background.systemalarm.RescheduleReceiver"
  "com.tcl.c2dm.client:com.tcl.c2dm.client/com.tcl.c2dm.client.receiver.StartServiceReceiver"
)

"$ADB" get-state >/dev/null

for entry in "${COMPONENTS[@]}"; do
  pkg="${entry%%:*}"
  component="${entry#*:}"
  if [ "$MODE" = "reset" ]; then
    echo "reset component: $component"
    "$ADB" shell "/debug_ramdisk/magisk su -c 'pm enable --user 0 $component'" || true
  else
    echo "disable component: $component"
    "$ADB" shell "/debug_ramdisk/magisk su -c 'pm disable --user 0 $component'"
    "$ADB" shell am force-stop "$pkg" >/dev/null || true
  fi
done
