#!/usr/bin/env bash
set -euo pipefail

# 在 Linux 构建 rtk_hid2.ko。
# 只生成本地文件，不 push、不 insmod、不修改电视系统。

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
KDIR="${KDIR:-$ROOT_DIR/build/rtk_hid2-kbuild}"
SRC_OUT="${SRC_OUT:-$ROOT_DIR/build/rtk_hid2-src}"
HOSTCC="${HOSTCC:-gcc}"
CHIP_NAME="${CHIP_NAME:-rtd2885p}"

if [ "$(uname -s)" != "Linux" ]; then
  echo "error: this script must run on Linux for Kbuild host tools" >&2
  exit 2
fi

if [ -n "${NDK_LLVM_BIN:-}" ]; then
  export PATH="$NDK_LLVM_BIN:$PATH"
fi

require_tool() {
  command -v "$1" >/dev/null || {
    echo "error: missing tool: $1" >&2
    exit 2
  }
}

require_tool make
require_tool "$HOSTCC"
require_tool clang
require_tool ld.lld
require_tool llvm-nm
require_tool flex
require_tool bison

linuxinclude_flags=(
  -I./arch/arm64/include
  -I./arch/arm64/include/generated
  -I./include
  -I./arch/arm64/include/uapi
  -I./arch/arm64/include/generated/uapi
  -I./include/uapi
  -I./include/generated/uapi
)

linuxinclude="${linuxinclude_flags[*]}"

"$ROOT_DIR/tools/prepare_rtk_hid2_kbuild.sh" >/dev/null
"$ROOT_DIR/tools/build_rtk_hid2_module.sh" generate >/dev/null

export CHIP_NAME
make -C "$KDIR" ARCH=arm64 LLVM=1 LLVM_IAS=1 HOSTCC="$HOSTCC" scripts_basic >/dev/null

# modules_prepare 在当前 TCL sparse tree 会卡在厂商 EDPTX 链接路径；
# rtk_hid2 外置模块实际只需要 genksyms、modpost 和 module.lds，逐项生成即可。
(
  cd "$KDIR"
  make -f ./scripts/Makefile.build obj=scripts/genksyms srctree=. objtree=. \
    HOSTCC="$HOSTCC" YACC=bison LEX=flex >/dev/null
  make -f ./scripts/Makefile.build obj=scripts/mod srctree=. objtree=. \
    HOSTCC="$HOSTCC" KBUILD_CPPFLAGS="-D__KERNEL__" \
    LINUXINCLUDE="$linuxinclude" >/dev/null
  make -f ./scripts/Makefile.build obj=scripts srctree=. objtree=. \
    ARCH=arm64 LLVM=1 LLVM_IAS=1 HOSTCC="$HOSTCC" CC=clang \
    KBUILD_CPPFLAGS="-D__KERNEL__ -include ./include/linux/kconfig.h" \
    LINUXINCLUDE="$linuxinclude" scripts/module.lds >/dev/null
)

rm -f \
  "$SRC_OUT"/rtk_hid2.o \
  "$SRC_OUT"/rtk_hid2.lto.o \
  "$SRC_OUT"/rtk_hid2.mod.o \
  "$SRC_OUT"/rtk_hid2.mod.c \
  "$SRC_OUT"/rtk_hid2.ko \
  "$SRC_OUT"/Module.symvers \
  "$SRC_OUT"/modules.order

make -C "$KDIR" M="$SRC_OUT" ARCH=arm64 LLVM=1 LLVM_IAS=1 modules
ls -lh "$SRC_OUT/rtk_hid2.ko"
modinfo "$SRC_OUT/rtk_hid2.ko" 2>/dev/null || true
