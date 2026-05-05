#!/usr/bin/env bash
set -euo pipefail

# 从 TCL/Realtek 参考 f_hid.c 生成 rtk_hid2 外置模块源码。
# 这是机械 fork：改 configfs function 注册名、字符设备 class/name，
# 让它能和内核内置 generic hid 以及厂商 rtk_hid 并存。

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
SRC_DIR="${SRC_DIR:-$ROOT_DIR/external/rt2881}"
OUT_DIR="${OUT_DIR:-$ROOT_DIR/build/rtk_hid2-src}"

F_HID="$SRC_DIR/drivers/usb/gadget/function/f_hid.c"
U_HID="$SRC_DIR/drivers/usb/gadget/function/u_hid.h"
U_F="$SRC_DIR/drivers/usb/gadget/u_f.h"
MAKEFILE="$ROOT_DIR/kernel/rtk_hid2/module.Makefile"

[ -f "$F_HID" ] || { echo "missing $F_HID" >&2; exit 1; }
[ -f "$U_HID" ] || { echo "missing $U_HID" >&2; exit 1; }
[ -f "$U_F" ] || { echo "missing $U_F" >&2; exit 1; }
[ -f "$MAKEFILE" ] || { echo "missing $MAKEFILE" >&2; exit 1; }

mkdir -p "$OUT_DIR"
cp "$U_HID" "$OUT_DIR/u_hid.h"
cp "$U_F" "$OUT_DIR/u_f.h"
cp "$MAKEFILE" "$OUT_DIR/Makefile"

perl -0pe '
  s/DECLARE_USB_FUNCTION_INIT\(hid,\s*hidg_alloc_inst,\s*hidg_alloc\);/DECLARE_USB_FUNCTION_INIT(rtk_hid2, hidg_alloc_inst, hidg_alloc);/g;
  s/hidg->func\.name\s*=\s*"hid";/hidg->func.name    = "rtk_hid2";/g;
  s/class_create\(THIS_MODULE,\s*"hidg"\)/class_create(THIS_MODULE, "rtk_hid2")/g;
  s/alloc_chrdev_region\(&dev,\s*0,\s*count,\s*"hidg"\)/alloc_chrdev_region(&dev, 0, count, "rtk_hid2")/g;
  s/dev_set_name\(&hidg->dev,\s*"hidg%d",\s*opts->minor\)/dev_set_name(&hidg->dev, "rtkhid2g%d", opts->minor)/g;
  s/MODULE_AUTHOR\("Fabien Chouteau"\);/MODULE_AUTHOR("Fabien Chouteau; Codex rtk_hid2 fork");\nMODULE_DESCRIPTION("Configfs HID gadget function registered as rtk_hid2");/g;
' "$F_HID" > "$OUT_DIR/rtk_hid2.c"

echo "$OUT_DIR/rtk_hid2.c"
