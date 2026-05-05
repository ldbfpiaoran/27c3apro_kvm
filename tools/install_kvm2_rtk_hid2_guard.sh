#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ADB="${ADB:-/Users/cuijianxiong/Library/Android/sdk/platform-tools/adb}"

REMOTE_DIR="${REMOTE_DIR:-/data/adb/codex-kvm2}"
SERVICE_PATH="${SERVICE_PATH:-/data/adb/service.d/99-codex-usb-restore-guard.sh}"

MANAGER="$ROOT/tools/kvm2_rtk_hid2_manager.sh"
BRIDGE="$ROOT/build/native-hid-bridge/native_hid_bridge-armeabi-v7a"
KO="$ROOT/analysis/kernel-module-feasibility/remote-ndk-r26d-build/rtk_hid2-ndk-r26d.ko"

for f in "$MANAGER" "$BRIDGE" "$KO"; do
  if [[ ! -f "$f" ]]; then
    echo "missing required file: $f" >&2
    exit 1
  fi
done

"$ADB" get-state >/dev/null

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

cat > "$TMP_DIR/99-codex-usb-restore-guard.sh" <<'EOF'
#!/system/bin/sh
REMOTE_DIR="/data/adb/codex-kvm2"
MANAGER="$REMOTE_DIR/kvm2_rtk_hid2_manager.sh"
LOG="$REMOTE_DIR/boot-guard.log"
BASE="$REMOTE_DIR/runtime"

mkdir -p "$REMOTE_DIR" "$BASE"
{
  echo "==== $(date '+%F %T') codex usb restore guard ===="
  for i in $(seq 1 60); do
    [ "$(getprop sys.boot_completed 2>/dev/null)" = "1" ] && break
    sleep 1
  done
  if [ -x "$MANAGER" ]; then
    BASE="$BASE" KO_PATH="$REMOTE_DIR/rtk_hid2.ko" BRIDGE_BIN="$REMOTE_DIR/native_hid_bridge" sh "$MANAGER" boot-guard --commit
  else
    echo "manager missing; forcing adb stock path only"
    setprop sys.usb.config adb
  fi
} >> "$LOG" 2>&1
EOF

cat > "$TMP_DIR/start-host.sh" <<'EOF'
#!/system/bin/sh
REMOTE_DIR="/data/adb/codex-kvm2"
BASE="$REMOTE_DIR/runtime"
MANAGER="$REMOTE_DIR/kvm2_rtk_hid2_manager.sh"
LOG="$REMOTE_DIR/start-host.nohup"

mkdir -p "$REMOTE_DIR" "$BASE"
GADGET_BACKEND="${GADGET_BACKEND:-rtk_hid2}"
STOP_ADBD_DURING_SWITCH="${STOP_ADBD_DURING_SWITCH:-1}"
BASE="$BASE" KO_PATH="$REMOTE_DIR/rtk_hid2.ko" BRIDGE_BIN="$REMOTE_DIR/native_hid_bridge" \
  GADGET_BACKEND="$GADGET_BACKEND" STOP_ADBD_DURING_SWITCH="$STOP_ADBD_DURING_SWITCH" \
  nohup sh "$MANAGER" start-host --commit > "$LOG" 2>&1 &
echo "start-host launched; log=$LOG"
EOF

cat > "$TMP_DIR/stop-host.sh" <<'EOF'
#!/system/bin/sh
REMOTE_DIR="/data/adb/codex-kvm2"
BASE="$REMOTE_DIR/runtime"
MANAGER="$REMOTE_DIR/kvm2_rtk_hid2_manager.sh"
LOG="$REMOTE_DIR/stop-host.log"

mkdir -p "$REMOTE_DIR" "$BASE"
BASE="$BASE" KO_PATH="$REMOTE_DIR/rtk_hid2.ko" BRIDGE_BIN="$REMOTE_DIR/native_hid_bridge" \
  sh "$MANAGER" stop-host --commit > "$LOG" 2>&1
cat "$LOG"
EOF

cat > "$TMP_DIR/timed-test.sh" <<'EOF'
#!/system/bin/sh
REMOTE_DIR="/data/adb/codex-kvm2"
BASE="$REMOTE_DIR/runtime"
MANAGER="$REMOTE_DIR/kvm2_rtk_hid2_manager.sh"
STAMP="$(date '+%Y%m%d-%H%M%S' 2>/dev/null || echo now)"
LOG="$REMOTE_DIR/timed-test-$STAMP.nohup"

mkdir -p "$REMOTE_DIR" "$BASE"

# 默认只做枚举验证：不启动桥接、不抢 Android 输入。需要桥接时显式传环境变量覆盖。
HOLD_SECONDS="${HOLD_SECONDS:-20}"
SKIP_BRIDGE="${SKIP_BRIDGE:-1}"
GRAB_LOGITECH_INPUT="${GRAB_LOGITECH_INPUT:-0}"
GADGET_BACKEND="${GADGET_BACKEND:-hid}"
STOP_ADBD_DURING_SWITCH="${STOP_ADBD_DURING_SWITCH:-1}"
MOUSE_REPORT_LENGTH="${MOUSE_REPORT_LENGTH:-13}"
KEYBOARD_REPORT_LENGTH="${KEYBOARD_REPORT_LENGTH:-17}"
HIDPP_REPORT_LENGTH="${HIDPP_REPORT_LENGTH:-20}"

BASE="$BASE" KO_PATH="$REMOTE_DIR/rtk_hid2.ko" BRIDGE_BIN="$REMOTE_DIR/native_hid_bridge" \
  GADGET_BACKEND="$GADGET_BACKEND" STOP_ADBD_DURING_SWITCH="$STOP_ADBD_DURING_SWITCH" \
  HOLD_SECONDS="$HOLD_SECONDS" SKIP_BRIDGE="$SKIP_BRIDGE" GRAB_LOGITECH_INPUT="$GRAB_LOGITECH_INPUT" \
  MOUSE_REPORT_LENGTH="$MOUSE_REPORT_LENGTH" KEYBOARD_REPORT_LENGTH="$KEYBOARD_REPORT_LENGTH" HIDPP_REPORT_LENGTH="$HIDPP_REPORT_LENGTH" \
  nohup sh "$MANAGER" activate-timed --commit > "$LOG" 2>&1 &
pid="$!"
echo "$pid" > "$REMOTE_DIR/timed-test.pid"
echo "timed-test launched pid=$pid backend=$GADGET_BACKEND hold=${HOLD_SECONDS}s skip_bridge=$SKIP_BRIDGE grab=$GRAB_LOGITECH_INPUT log=$LOG"
EOF

STAGE="/data/local/tmp/codex-kvm2-install-$$"
"$ADB" shell "rm -rf '$STAGE'; mkdir -p '$STAGE'"
"$ADB" push "$MANAGER" "$STAGE/kvm2_rtk_hid2_manager.sh"
"$ADB" push "$BRIDGE" "$STAGE/native_hid_bridge"
"$ADB" push "$KO" "$STAGE/rtk_hid2.ko"
"$ADB" push "$TMP_DIR/99-codex-usb-restore-guard.sh" "$STAGE/99-codex-usb-restore-guard.sh"
"$ADB" push "$TMP_DIR/start-host.sh" "$STAGE/start-host.sh"
"$ADB" push "$TMP_DIR/stop-host.sh" "$STAGE/stop-host.sh"
"$ADB" push "$TMP_DIR/timed-test.sh" "$STAGE/timed-test.sh"

"$ADB" shell "/debug_ramdisk/magisk su -c 'mkdir -p $REMOTE_DIR /data/adb/service.d; cp $STAGE/kvm2_rtk_hid2_manager.sh $REMOTE_DIR/kvm2_rtk_hid2_manager.sh; cp $STAGE/native_hid_bridge $REMOTE_DIR/native_hid_bridge; cp $STAGE/rtk_hid2.ko $REMOTE_DIR/rtk_hid2.ko; cp $STAGE/start-host.sh $REMOTE_DIR/start-host.sh; cp $STAGE/stop-host.sh $REMOTE_DIR/stop-host.sh; cp $STAGE/timed-test.sh $REMOTE_DIR/timed-test.sh; cp $STAGE/99-codex-usb-restore-guard.sh $SERVICE_PATH; chmod 0755 $REMOTE_DIR/kvm2_rtk_hid2_manager.sh $REMOTE_DIR/native_hid_bridge $REMOTE_DIR/start-host.sh $REMOTE_DIR/stop-host.sh $REMOTE_DIR/timed-test.sh $SERVICE_PATH; rm -rf $STAGE; ls -l $REMOTE_DIR $SERVICE_PATH'"
"$ADB" shell "/debug_ramdisk/magisk su -c 'BASE=$REMOTE_DIR/runtime KO_PATH=$REMOTE_DIR/rtk_hid2.ko BRIDGE_BIN=$REMOTE_DIR/native_hid_bridge sh $REMOTE_DIR/kvm2_rtk_hid2_manager.sh boot-guard --commit'"
