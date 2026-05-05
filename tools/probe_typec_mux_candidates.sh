#!/usr/bin/env bash
set -euo pipefail

# 逐个验证 Type-C/USB mux 候选点。
# 默认只做只读和低风险 AIDL 查询；传入 --risky 才会尝试可能断开 ADB 的 GPIO/BC switch 写操作。

ADB="${ADB:-/Users/cuijianxiong/Library/Android/sdk/platform-tools/adb}"
MAGISK_SU="${MAGISK_SU:-/debug_ramdisk/magisk}"
OUT="${OUT:-analysis/typec-mux-candidates-$(date +%Y%m%d-%H%M%S)}"
RUN_RISKY=0

if [[ "${1:-}" == "--risky" ]]; then
  RUN_RISKY=1
fi

die() {
  printf 'ERROR: %s\n' "$*" >&2
  exit 1
}

need_adb() {
  [[ -x "$ADB" ]] || die "找不到 adb: $ADB"
  "$ADB" get-state >/dev/null 2>&1 || die "没有在线 ADB 设备"
}

adb_online() {
  "$ADB" get-state >/dev/null 2>&1
}

root_shell() {
  local cmd="$1"
  cmd="${cmd//\'/\'\\\'\'}"
  "$ADB" shell "$MAGISK_SU su -c '$cmd'"
}

capture_mac_usb() {
  local label="$1"
  ioreg -p IOUSB -l -w0 >"$OUT/${label}.mac-ioreg.txt" || true
  rg -i -C 8 'Logitech|046d|c54d|USB Receiver|CHERRY|PIXIU|C3APRO|USB2\.1 Hub|VIA Labs|802\.11ac' \
    "$OUT/${label}.mac-ioreg.txt" >"$OUT/${label}.mac-interesting.txt" || true
}

capture_android_usb() {
  local label="$1"
  if adb_online; then
    root_shell "dumpsys usb" >"$OUT/${label}.android-usb.txt" 2>&1 || true
    root_shell "for f in select_hub force_upstream_port_only typea_switch_mode typea_port_switch_mode power_monitor_value; do echo \"### \$f\"; cat /sys/usb_hub0/\$f 2>&1; done" \
      >"$OUT/${label}.sysfs-usb-hub0.txt" 2>&1 || true
  else
    printf 'ADB offline\n' >"$OUT/${label}.android-usb.txt"
  fi
}

push_probes() {
  "$ADB" push build/rtk-typec-raw-probe/RtkTypecRawProbe.zip /data/local/tmp/RtkTypecRawProbe.zip >/dev/null
  "$ADB" push build/rtk-tvraw-probe/RtkTvRawProbe.zip /data/local/tmp/RtkTvRawProbe.zip >/dev/null
}

run_typec_probe() {
  local label="$1"
  shift
  if ! adb_online; then
    printf 'ADB offline before %s\n' "$label" >"$OUT/${label}.txt"
    return 1
  fi
  root_shell "CLASSPATH=/data/local/tmp/RtkTypecRawProbe.zip app_process /system/bin RtkTypecRawProbe $*" \
    >"$OUT/${label}.txt" 2>&1 || true
  sleep 2
  capture_mac_usb "$label"
  capture_android_usb "$label"
}

run_tv_probe() {
  local label="$1"
  shift
  if ! adb_online; then
    printf 'ADB offline before %s\n' "$label" >"$OUT/${label}.txt"
    return 1
  fi
  root_shell "CLASSPATH=/data/local/tmp/RtkTvRawProbe.zip app_process /system/bin RtkTvRawProbe $*" \
    >"$OUT/${label}.txt" 2>&1 || true
  sleep 2
  capture_mac_usb "$label"
  capture_android_usb "$label"
}

main() {
  need_adb
  mkdir -p "$OUT"
  push_probes

  root_shell "id; getenforce; getprop sys.usb.config; getprop sys.usb.state" >"$OUT/identity.txt" 2>&1 || true
  run_typec_probe "00-typec-probe" probe || true
  run_tv_probe "01-factory-pin-mux-get-1" factory-pin-mux-get 1 || true

  # setAutoMode 走 typea_switch_mode，之前 sysfs 已测过，但这里用 AIDL 验证是否有额外 side effect。
  run_typec_probe "10-setauto-0-0" setAuto 0 0 || true
  adb_online || { printf 'ADB offline after setAuto 0\n'; exit 0; }
  run_typec_probe "11-setauto-0-1" setAuto 0 1 || true
  adb_online || { printf 'ADB offline after setAuto 1\n'; exit 0; }
  run_typec_probe "12-setauto-0-2" setAuto 0 2 || true
  adb_online || { printf 'ADB offline after setAuto 2\n'; exit 0; }

  if [[ "$RUN_RISKY" != 1 ]]; then
    printf '只读/低风险阶段完成。风险写操作未执行；如需继续，重新运行：%s --risky\n' "$0"
    printf '输出目录: %s\n' "$OUT"
    return 0
  fi

  # 以下候选可能切断 ADB。每次写后立即采集 Mac USB 树；如果 ADB 掉线就停止。
  run_typec_probe "20-setoutput-0" setOutput 0 || true
  adb_online || { printf 'ADB offline after setOutput 0\n'; exit 0; }
  run_typec_probe "21-setoutput-1" setOutput 1 || true
  adb_online || { printf 'ADB offline after setOutput 1\n'; exit 0; }
  run_typec_probe "22-switchbc-0" switchBC 0 || true
  adb_online || { printf 'ADB offline after switchBC 0\n'; exit 0; }
  run_typec_probe "23-switchbc-1" switchBC 1 || true
  adb_online || { printf 'ADB offline after switchBC 1\n'; exit 0; }
  run_tv_probe "30-factory-pin-gpio-1-0" factory-pin-gpio 1 0 || true
  adb_online || { printf 'ADB offline after factory pin gpio 0\n'; exit 0; }
  run_tv_probe "31-factory-pin-gpio-1-1" factory-pin-gpio 1 1 || true

  printf '输出目录: %s\n' "$OUT"
}

main "$@"
