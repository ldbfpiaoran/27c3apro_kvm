#!/usr/bin/env bash
set -euo pipefail

# 受控验证 rtk_hid2.ko 是否能加载、注册 configfs function type 并卸载。
# 默认 dry-run；只有显式 --commit 才会 push/insmod/rmmod。
# 不解绑 UDC，不修改 g1 configs，不接管键鼠路径。

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ADB="${ADB:-/Users/cuijianxiong/Library/Android/sdk/platform-tools/adb}"
KO="${KO:-$ROOT_DIR/analysis/kernel-module-feasibility/remote-ndk-r26d-build/rtk_hid2-ndk-r26d.ko}"
DEVICE_KO="${DEVICE_KO:-/data/local/tmp/rtk_hid2.ko}"
RUN_DIR="${RUN_DIR:-$ROOT_DIR/analysis/kernel-module-feasibility/device-probe-$(date +%Y%m%d-%H%M%S)}"
COMMIT=0

usage() {
  cat <<'USAGE'
用法:
  tools/probe_rtk_hid2_module.sh          # dry-run，只打印动作
  tools/probe_rtk_hid2_module.sh --commit # 真机执行受控 probe

环境变量:
  ADB=/path/to/adb
  KO=/path/to/rtk_hid2.ko
  DEVICE_KO=/data/local/tmp/rtk_hid2.ko
  RUN_DIR=/path/to/save/logs
USAGE
}

while [ $# -gt 0 ]; do
  case "$1" in
    --commit)
      COMMIT=1
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      usage >&2
      exit 2
      ;;
  esac
  shift
done

[ -f "$KO" ] || {
  echo "error: missing module: $KO" >&2
  exit 1
}

ROOT_SH='/debug_ramdisk/magisk su -c'
PROBE_NAME='rtk_hid2.__codex_probe'
PROBE_DIR="/config/usb_gadget/g1/functions/$PROBE_NAME"

run_adb() {
  "$ADB" "$@"
}

run_root() {
  run_adb shell "$ROOT_SH '$*'"
}

dry() {
  printf '+ %s\n' "$*"
}

if [ "$COMMIT" -ne 1 ]; then
  dry "$ADB devices -l"
  dry "$ADB push $KO $DEVICE_KO"
  dry "$ROOT_SH 'sha256sum $DEVICE_KO; insmod $DEVICE_KO; ls -ld /sys/module/rtk_hid2; mkdir $PROBE_DIR; rmdir $PROBE_DIR; rmmod rtk_hid2'"
  echo "dry-run only; add --commit to execute"
  exit 0
fi

mkdir -p "$RUN_DIR"
mkdir -p "$ROOT_DIR/build"
printf '%s\n' "$RUN_DIR" > "$ROOT_DIR/build/latest_rtk_hid2_probe_dir.txt"
run_adb devices -l | tee "$RUN_DIR/adb-devices-before.txt"
run_adb get-state >/dev/null

run_adb push "$KO" "$DEVICE_KO" | tee "$RUN_DIR/adb-push.txt"
run_adb shell "sha256sum '$DEVICE_KO'" | tee "$RUN_DIR/device-ko-sha256.txt"
shasum -a 256 "$KO" | tee "$RUN_DIR/local-ko-sha256.txt"

cleanup() {
  set +e
  run_root "rmdir '$PROBE_DIR' 2>/dev/null || true; rmmod rtk_hid2 2>/dev/null || true; dmesg | tail -200" > "$RUN_DIR/cleanup-dmesg-tail.txt" 2>&1
}
trap cleanup EXIT

run_root "dmesg -C 2>/dev/null || true; rm -rf '$PROBE_DIR' 2>/dev/null || true" | tee "$RUN_DIR/pre-clean.txt"
run_root "insmod '$DEVICE_KO'" | tee "$RUN_DIR/insmod.txt"
run_root "ls -ld /sys/module/rtk_hid2; grep -H . /sys/module/rtk_hid2/{initstate,refcnt} 2>/dev/null || true" | tee "$RUN_DIR/module-state.txt"
run_root "mkdir '$PROBE_DIR'; ls -ld '$PROBE_DIR'; rmdir '$PROBE_DIR'" | tee "$RUN_DIR/configfs-probe.txt"
run_root "rmmod rtk_hid2; test ! -d /sys/module/rtk_hid2 && echo unloaded" | tee "$RUN_DIR/rmmod.txt"
run_root "dmesg | tail -200" | tee "$RUN_DIR/dmesg-tail.txt"

trap - EXIT
echo "$RUN_DIR"
