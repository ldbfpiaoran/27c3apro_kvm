#!/usr/bin/env bash
set -euo pipefail

# 通过 ADB 调用设备侧恢复脚本，禁用 Logitech g1 常驻服务并恢复 stock C3APRO gadget。
# active 状态下 USB ADB 通常不可用；需要无线 ADB 或先重启回 stock。

ADB="${ADB:-/Users/cuijianxiong/Library/Android/sdk/platform-tools/adb}"

"$ADB" get-state >/dev/null
"$ADB" shell "/debug_ramdisk/magisk su -c '
if [ -x /data/adb/codex-logitech-g1/restore-logitech-g1-stock.sh ]; then
  /data/adb/codex-logitech-g1/restore-logitech-g1-stock.sh
else
  touch /data/adb/codex-logitech-g1/disabled
  echo restore script missing; reboot will return stock runtime state
fi
'"
