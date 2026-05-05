#!/usr/bin/env bash
set -euo pipefail

# 临时把 Android USB gadget 伪装成 Logitech receiver descriptor。
# 设备端脚本会自行定时恢复原始 gadget，避免 USB ADB 断开后无法回滚。

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ADB="${ADB:-/Users/cuijianxiong/Library/Android/sdk/platform-tools/adb}"
DURATION="${1:-45}"
STAMP="$(date +%Y%m%d-%H%M%S)"
OUT_DIR="$ROOT_DIR/analysis/logitech-descriptor-gadget-test-$STAMP"

DEVICE_SCRIPT="/data/local/tmp/codex_logitech_descriptor_gadget_test.sh"
DEVICE_LOG="/data/local/tmp/codex_logitech_descriptor_gadget_test.log"
DEVICE_DIR="/data/local/tmp/codex_logitech_descriptor_gadget"

mkdir -p "$OUT_DIR/descriptors"

hex_to_bin() {
  local name="$1"
  local hex="$2"
  printf '%s\n' "$hex" | tr -d ' \n\t' | xxd -r -p > "$OUT_DIR/descriptors/$name.bin"
}

hex_to_bin mouse '05010902a1010901a100951075011500250105091901291081029502751016018026ff7f0501093009318106950175081581257f093881069501050c0a38028106c00600ff09f175089505150026ff008100c0'
hex_to_bin keyboard '05010906a1018501050719e029e7150025017501950881029505050819012905910295017503910395707501050719042973810295051987298b81029503199029928102c0050c0901a101850395027510150126ff0219012aff028100c005010980a10185049501750215012503098209810983810075068103c0'
hex_to_bin hidpp '0600ff0901a101851095067508150026ff000901810009019100c00600ff0902a101851195137508150026ff000902810009029100c0'

cat > "$OUT_DIR/device-script.sh" <<'SH'
#!/system/bin/sh
set -u

DURATION="${1:-45}"
G="/config/usb_gadget/g1"
C="$G/configs/b.1"
STATE="/data/local/tmp/codex_logitech_descriptor_state"
WORK="/data/local/tmp/codex_logitech_descriptor_gadget"
LOG="/data/local/tmp/codex_logitech_descriptor_gadget_test.log"

log() {
  echo "$(date '+%Y-%m-%d %H:%M:%S') $*" >> "$LOG"
}

save_file() {
  local src="$1"
  local dst="$2"
  if [ -e "$src" ]; then
    cat "$src" > "$dst" 2>> "$LOG" || true
  fi
}

restore() {
  log "restore begin"

  echo "" > "$G/UDC" 2>> "$LOG" || true

  for link in "$C"/codex_logi_*; do
    [ -L "$link" ] && rm "$link" 2>> "$LOG" || true
  done

  for fn in hid.usb_logi_hidpp hid.usb_logi_keyboard hid.usb_logi_mouse; do
    rmdir "$G/functions/$fn" 2>> "$LOG" || true
  done

  for f in idVendor idProduct bcdDevice bcdUSB bDeviceClass bDeviceSubClass bDeviceProtocol bMaxPacketSize0 max_speed; do
    if [ -f "$STATE/g_$f" ] && [ -e "$G/$f" ]; then
      cat "$STATE/g_$f" > "$G/$f" 2>> "$LOG" || true
    fi
  done

  for f in manufacturer product serialnumber; do
    if [ -f "$STATE/s_$f" ] && [ -e "$G/strings/0x409/$f" ]; then
      cat "$STATE/s_$f" > "$G/strings/0x409/$f" 2>> "$LOG" || true
    fi
  done

  if [ -f "$STATE/c_configuration" ] && [ -e "$C/strings/0x409/configuration" ]; then
    cat "$STATE/c_configuration" > "$C/strings/0x409/configuration" 2>> "$LOG" || true
  fi

  if [ -f "$STATE/c_MaxPower" ] && [ -e "$C/MaxPower" ]; then
    cat "$STATE/c_MaxPower" > "$C/MaxPower" 2>> "$LOG" || true
  fi

  if [ -f "$STATE/c_bmAttributes" ] && [ -e "$C/bmAttributes" ]; then
    cat "$STATE/c_bmAttributes" > "$C/bmAttributes" 2>> "$LOG" || true
  fi

  if [ -f "$STATE/config_links" ]; then
    while IFS='|' read -r name target; do
      [ -n "$name" ] || continue
      [ -L "$C/$name" ] || ln -s "$target" "$C/$name" 2>> "$LOG" || true
    done < "$STATE/config_links"
  fi

  if [ -f "$STATE/g_UDC" ]; then
    UDC="$(cat "$STATE/g_UDC" 2>/dev/null || true)"
    if [ -n "$UDC" ]; then
      echo "$UDC" > "$G/UDC" 2>> "$LOG" || true
    fi
  fi

  log "restore end"
}

trap restore EXIT HUP INT TERM

rm -rf "$STATE"
mkdir -p "$STATE"
: > "$LOG"
log "test begin duration=$DURATION"

for f in UDC idVendor idProduct bcdDevice bcdUSB bDeviceClass bDeviceSubClass bDeviceProtocol bMaxPacketSize0 max_speed; do
  save_file "$G/$f" "$STATE/g_$f"
done
for f in manufacturer product serialnumber; do
  save_file "$G/strings/0x409/$f" "$STATE/s_$f"
done
save_file "$C/strings/0x409/configuration" "$STATE/c_configuration"
save_file "$C/MaxPower" "$STATE/c_MaxPower"
save_file "$C/bmAttributes" "$STATE/c_bmAttributes"

: > "$STATE/config_links"
for link in "$C"/*; do
  if [ -L "$link" ]; then
    echo "$(basename "$link")|$(readlink "$link")" >> "$STATE/config_links"
  fi
done

echo "" > "$G/UDC"
log "UDC after unbind: $(cat "$G/UDC" 2>/dev/null || true)"
rm -f "$C/f1" >> "$LOG" 2>&1
log "rm f1 rc=$?"
if [ -L "$C/f1" ]; then
  unlink "$C/f1" >> "$LOG" 2>&1
  log "unlink f1 rc=$?"
fi
for link in "$C"/*; do
  if [ -L "$link" ]; then
    rm -f "$link" >> "$LOG" 2>&1
    log "rm $(basename "$link") rc=$?"
  fi
done
log "config links after unlink original:"
ls -la "$C" >> "$LOG" 2>&1 || true
for link in "$C"/codex_logi_*; do
  [ -L "$link" ] && rm "$link" 2>> "$LOG" || true
done
for fn in hid.usb_logi_hidpp hid.usb_logi_keyboard hid.usb_logi_mouse; do
  rmdir "$G/functions/$fn" 2>> "$LOG" || true
done

echo 0x046d > "$G/idVendor"
echo 0xc54d > "$G/idProduct"
echo 0x1403 > "$G/bcdDevice"
echo 0x0200 > "$G/bcdUSB"
echo 0x00 > "$G/bDeviceClass"
echo 0x00 > "$G/bDeviceSubClass"
echo 0x00 > "$G/bDeviceProtocol"
echo 0x40 > "$G/bMaxPacketSize0"
echo "Logitech" > "$G/strings/0x409/manufacturer"
echo "USB Receiver" > "$G/strings/0x409/product"
echo "3089335D3335" > "$G/strings/0x409/serialnumber"
echo "RQR_12_11_6_29" > "$C/strings/0x409/configuration" 2>> "$LOG" || true
echo 0xa0 > "$C/bmAttributes" 2>> "$LOG" || true
echo 49 > "$C/MaxPower" 2>> "$LOG" || true

mkdir "$G/functions/hid.usb_logi_mouse"
log "created hid.usb_logi_mouse rc=$?"
echo 1 > "$G/functions/hid.usb_logi_mouse/subclass"
echo 2 > "$G/functions/hid.usb_logi_mouse/protocol"
echo 64 > "$G/functions/hid.usb_logi_mouse/report_length"
echo 1 > "$G/functions/hid.usb_logi_mouse/no_out_endpoint" 2>> "$LOG" || true
cat "$WORK/mouse.bin" > "$G/functions/hid.usb_logi_mouse/report_desc"

mkdir "$G/functions/hid.usb_logi_keyboard"
log "created hid.usb_logi_keyboard rc=$?"
echo 1 > "$G/functions/hid.usb_logi_keyboard/subclass"
echo 1 > "$G/functions/hid.usb_logi_keyboard/protocol"
echo 64 > "$G/functions/hid.usb_logi_keyboard/report_length"
echo 1 > "$G/functions/hid.usb_logi_keyboard/no_out_endpoint" 2>> "$LOG" || true
cat "$WORK/keyboard.bin" > "$G/functions/hid.usb_logi_keyboard/report_desc"

mkdir "$G/functions/hid.usb_logi_hidpp"
log "created hid.usb_logi_hidpp rc=$?"
echo 0 > "$G/functions/hid.usb_logi_hidpp/subclass"
echo 0 > "$G/functions/hid.usb_logi_hidpp/protocol"
echo 64 > "$G/functions/hid.usb_logi_hidpp/report_length"
echo 1 > "$G/functions/hid.usb_logi_hidpp/no_out_endpoint" 2>> "$LOG" || true
cat "$WORK/hidpp.bin" > "$G/functions/hid.usb_logi_hidpp/report_desc"

(
  cd "$G" || exit 1
  ln -s "functions/hid.usb_logi_mouse" "configs/b.1/codex_logi_0_mouse"
  ln -s "functions/hid.usb_logi_keyboard" "configs/b.1/codex_logi_1_keyboard"
  ln -s "functions/hid.usb_logi_hidpp" "configs/b.1/codex_logi_2_hidpp"
)
log "config links after create:"
ls -la "$C" >> "$LOG" 2>&1 || true

UDC="$(cat "$STATE/g_UDC")"
log "binding $UDC as Logitech descriptor gadget"
echo "$UDC" > "$G/UDC"
log "bound; sleeping"
sleep "$DURATION"
log "duration elapsed"
restore
trap - EXIT HUP INT TERM
exit 0
SH

chmod +x "$OUT_DIR/device-script.sh"

"$ADB" shell "mkdir -p $DEVICE_DIR"
"$ADB" push "$OUT_DIR/descriptors/mouse.bin" "$DEVICE_DIR/mouse.bin" > "$OUT_DIR/push-mouse.txt"
"$ADB" push "$OUT_DIR/descriptors/keyboard.bin" "$DEVICE_DIR/keyboard.bin" > "$OUT_DIR/push-keyboard.txt"
"$ADB" push "$OUT_DIR/descriptors/hidpp.bin" "$DEVICE_DIR/hidpp.bin" > "$OUT_DIR/push-hidpp.txt"
"$ADB" push "$OUT_DIR/device-script.sh" "$DEVICE_SCRIPT" > "$OUT_DIR/push-script.txt"

"$ADB" shell "/debug_ramdisk/magisk su -c 'chmod 755 $DEVICE_SCRIPT; rm -f $DEVICE_LOG; nohup sh $DEVICE_SCRIPT $DURATION >/data/local/tmp/codex_logitech_descriptor_nohup.log 2>&1 &'"

end=$((SECONDS + DURATION + 18))
i=0
while [ "$SECONDS" -lt "$end" ]; do
  i=$((i + 1))
  ioreg -p IOUSB -l -w0 > "$OUT_DIR/mac-ioreg-$i.txt" || true
  egrep -i 'Logitech|USB Receiver|046d|c54d|C3APRO|VIA Labs|Generic USB2' "$OUT_DIR/mac-ioreg-$i.txt" > "$OUT_DIR/mac-interesting-$i.txt" || true
  sleep 3
done

"$ADB" wait-for-device || true
"$ADB" devices -l > "$OUT_DIR/adb-devices-after.txt" || true
"$ADB" shell "/debug_ramdisk/magisk su -c 'cat $DEVICE_LOG 2>/dev/null; echo ---; cat /data/local/tmp/codex_logitech_descriptor_nohup.log 2>/dev/null; echo ---; cat /config/usb_gadget/g1/idVendor /config/usb_gadget/g1/idProduct /config/usb_gadget/g1/strings/0x409/product /config/usb_gadget/g1/UDC 2>/dev/null; ls -la /config/usb_gadget/g1/configs/b.1 2>/dev/null'" > "$OUT_DIR/device-after.txt" || true
ioreg -p IOUSB -l -w0 > "$OUT_DIR/mac-ioreg-after.txt" || true
egrep -i 'Logitech|USB Receiver|046d|c54d|C3APRO|VIA Labs|Generic USB2' "$OUT_DIR/mac-ioreg-after.txt" > "$OUT_DIR/mac-interesting-after.txt" || true

echo "$OUT_DIR"
