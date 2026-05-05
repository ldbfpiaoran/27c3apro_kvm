#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT="$ROOT/analysis/firmware-v043-deep/extracted-targets"
PRODUCT_IMG="$ROOT/analysis/firmware-v043-deep/images/product.img"
VENDOR_IMG="$ROOT/analysis/firmware-v043-deep/images/vendor.img"
TVCONFIGS_IMG="$ROOT/analysis/firmware-v043-deep/images/tvconfigs.img"

require_cmd() {
  command -v "$1" >/dev/null 2>&1 || {
    echo "missing command: $1" >&2
    exit 2
  }
}

require_cmd dump.erofs
require_cmd fsck.erofs
require_cmd docker

mkdir -p "$OUT/product" "$OUT/vendor-lib" "$OUT/vendor-bin" "$OUT/vendor-etc" "$OUT/tvconfigs"

fsck.erofs --overwrite --extract="$OUT/product" --path=/priv-app/RtkLiveTv "$PRODUCT_IMG" >/dev/null

extract_erofs() {
  local image="$1"
  local path="$2"
  local out="$3"
  dump.erofs --cat --path "$path" "$image" > "$out"
}

for path in \
  /lib/librtk_tvhal.so \
  /lib/librtk_tvservice.so \
  /lib/librtk_tvapi.so \
  /lib/librtk_tvsystem.so \
  /lib/librtk_hal_gpio.so \
  /lib/librtk_hal_mcu.so \
  /lib/librtk_hal_usb.so \
  /lib/librtk_hal_ciusb.so \
  /lib/librtk_kadp_usb.so \
  /lib/vendor.rtk.tv-V1-ndk.so; do
  extract_erofs "$VENDOR_IMG" "$path" "$OUT/vendor-lib/${path##*/}"
done

for path in \
  /bin/tvservice \
  /bin/tvservicecaller \
  /bin/hw/vendor.rtk.tv-service \
  /bin/hw/vendor.realtek.aidl.typec@1.0-service; do
  extract_erofs "$VENDOR_IMG" "$path" "$OUT/vendor-bin/${path##*/}"
done

for path in \
  /etc/init/tvservice-vendor-r.rc \
  /etc/init/vendor.rtk.tv-service.rc \
  /etc/init/vendor.realtek.aidl.typec@1.0-service.rc \
  /etc/vintf/manifest/vendor.rtk.tv-service.xml \
  /etc/vintf/manifest/vendor.realtek.aidl.typec@1.0-service.xml; do
  extract_erofs "$VENDOR_IMG" "$path" "$OUT/vendor-etc/${path##*/}"
done

docker run --rm -v "$ROOT":/work -w /work python:3.12-slim-bookworm bash -lc \
  'debugfs -R "rdump /mcu analysis/firmware-v043-deep/extracted-targets/tvconfigs" analysis/firmware-v043-deep/images/tvconfigs.img >/dev/null 2>&1;
   debugfs -R "rdump /pcb analysis/firmware-v043-deep/extracted-targets/tvconfigs" analysis/firmware-v043-deep/images/tvconfigs.img >/dev/null 2>&1;
   debugfs -R "rdump /model analysis/firmware-v043-deep/extracted-targets/tvconfigs" analysis/firmware-v043-deep/images/tvconfigs.img >/dev/null 2>&1;
   debugfs -R "rdump /board analysis/firmware-v043-deep/extracted-targets/tvconfigs" analysis/firmware-v043-deep/images/tvconfigs.img >/dev/null 2>&1'

find "$OUT" -type f -print | sort
