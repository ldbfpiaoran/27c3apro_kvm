#!/usr/bin/env bash
set -euo pipefail

# 可逆禁用指定包。用法：tools/disable_tv_packages.sh pkg.one pkg.two
# 这是写操作；执行前必须确认包名来自审计结果。

ADB="${ADB:-/Users/cuijianxiong/Library/Android/sdk/platform-tools/adb}"

if [ "$#" -eq 0 ]; then
  echo "usage: $0 <package> [package...]" >&2
  exit 2
fi

"$ADB" get-state >/dev/null
for pkg in "$@"; do
  echo "disable-user --user 0 $pkg"
  "$ADB" shell pm disable-user --user 0 "$pkg"
done
