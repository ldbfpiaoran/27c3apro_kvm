#!/usr/bin/env bash
set -euo pipefail

# 只负责本地生成/构建 rtk_hid2.ko；不会 push、不会 insmod、不会改设备。

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
KHEADERS_TAR="${KHEADERS_TAR:-$ROOT_DIR/analysis/kernel-module-feasibility/kheaders-5.15.170.tar.xz}"
KDIR="${KDIR:-$ROOT_DIR/build/rtk_hid2-kbuild}"
SRC_OUT="${SRC_OUT:-$ROOT_DIR/build/rtk_hid2-src}"
MODE="${1:-check}"

usage() {
  cat <<'USAGE'
用法:
  tools/build_rtk_hid2_module.sh check
  tools/build_rtk_hid2_module.sh generate
  tools/build_rtk_hid2_module.sh build

说明:
  check     只检查 kheaders、Module.symvers、参考源码。
  generate 生成 build/rtk_hid2-src/rtk_hid2.c，不编译。
  build    尝试外置模块编译；仍不会加载到设备。

可选环境变量:
  KHEADERS_TAR=/path/to/kheaders.tar.xz
  KDIR=/path/to/prepared/kernel/build/tree  # 默认 build/rtk_hid2-kbuild
  SRC_OUT=/path/to/generated/source
  MODULE_SYMVERS=/path/to/Module.symvers

构建前通常先运行:
  tools/prepare_rtk_hid2_kbuild.sh
USAGE
}

die() {
  echo "error: $*" >&2
  exit 1
}

extract_kheaders_if_needed() {
  [ -f "$KHEADERS_TAR" ] || die "missing kheaders tar: $KHEADERS_TAR"
  if [ ! -d "$KDIR/include/generated" ]; then
    mkdir -p "$KDIR"
    tar -xJf "$KHEADERS_TAR" -C "$KDIR"
  fi
}

check_inputs() {
  [ -f "$ROOT_DIR/external/rt2881/drivers/usb/gadget/function/f_hid.c" ] || die "missing TCL reference f_hid.c"
  [ -f "$ROOT_DIR/external/rt2881/drivers/usb/gadget/function/u_hid.h" ] || die "missing u_hid.h"
  [ -f "$ROOT_DIR/external/rt2881/drivers/usb/gadget/u_f.h" ] || die "missing u_f.h"
  [ -f "$KHEADERS_TAR" ] || die "missing $KHEADERS_TAR"
}

check_kbuild() {
  extract_kheaders_if_needed
  echo "KDIR=$KDIR"
  [ -f "$KDIR/include/generated/autoconf.h" ] || die "missing include/generated/autoconf.h"
  [ -f "$KDIR/include/generated/utsrelease.h" ] || die "missing include/generated/utsrelease.h"

  if [ -n "${MODULE_SYMVERS:-}" ]; then
    [ -f "$MODULE_SYMVERS" ] || die "MODULE_SYMVERS not found: $MODULE_SYMVERS"
    cp "$MODULE_SYMVERS" "$KDIR/Module.symvers"
  fi

  if [ ! -f "$KDIR/Module.symvers" ]; then
    echo "missing Module.symvers"
    echo "当前设备启用了 CONFIG_MODVERSIONS；没有符号 CRC 时不进入 build。"
    return 2
  fi

  if [ ! -f "$KDIR/Makefile" ]; then
    echo "missing kernel Makefile in KDIR"
    echo "kheaders 包只有头文件，不能直接作为完整 Kbuild 树。"
    return 2
  fi
}

generate_source() {
  OUT_DIR="$SRC_OUT" "$ROOT_DIR/kernel/rtk_hid2/generate_rtk_hid2.sh" >/dev/null
  echo "generated: $SRC_OUT/rtk_hid2.c"
  grep -nE 'rtk_hid2|rtkhid2g|class_create|alloc_chrdev_region|MODULE_DESCRIPTION' "$SRC_OUT/rtk_hid2.c" | head -40
}

case "$MODE" in
  -h|--help|help)
    usage
    ;;
  check)
    check_inputs
    check_kbuild || exit $?
    ;;
  generate|--generate-only)
    check_inputs
    generate_source
    ;;
  build)
    check_inputs
    generate_source
    check_kbuild
    make -C "$SRC_OUT" KDIR="$KDIR" ARCH=arm64
    ls -lh "$SRC_OUT/rtk_hid2.ko"
    ;;
  *)
    usage
    exit 2
    ;;
esac
