#!/usr/bin/env python3
"""从恢复出的 vmlinux 和现有 .ko 合成 Module.symvers。

用途：
- 设备启用了 CONFIG_MODVERSIONS，但 kheaders 不带 Module.symvers。
- 已恢复的 vmlinux.elf 保留 __ksymtab_* 符号。
- 现有可加载 .ko 的 __versions 可作为 CRC 锚点，反推 vmlinux 内的 __kcrctab 起点。

该脚本只读本地文件，不接触设备。
"""

from __future__ import annotations

import argparse
import json
import os
import re
import struct
import subprocess
import tempfile
from collections import Counter, defaultdict
from pathlib import Path


ENTRY_SIZE = 64


def run_text(argv: list[str]) -> str:
    return subprocess.check_output(argv, text=True, stderr=subprocess.DEVNULL)


def dump_section(path: Path, section: str) -> bytes | None:
    with tempfile.NamedTemporaryFile(delete=False) as tmp:
        tmp_path = Path(tmp.name)
    try:
        proc = subprocess.run(
            ["llvm-objcopy", "--dump-section", f"{section}={tmp_path}", str(path)],
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            text=True,
        )
        if proc.returncode != 0:
            return None
        return tmp_path.read_bytes()
    finally:
        try:
            tmp_path.unlink()
        except FileNotFoundError:
            pass


def parse_module_versions(module: Path) -> dict[str, int]:
    data = dump_section(module, "__versions")
    if not data:
        return {}
    versions: dict[str, int] = {}
    for off in range(0, len(data), ENTRY_SIZE):
        entry = data[off : off + ENTRY_SIZE]
        if len(entry) != ENTRY_SIZE:
            continue
        crc = struct.unpack("<I", entry[:4])[0]
        name = entry[8:].split(b"\0", 1)[0].decode("ascii", "ignore")
        if name:
            versions[name] = crc
    return versions


def parse_ksymtab(vmlinux: Path) -> list[tuple[int, str]]:
    out = run_text(["llvm-nm", str(vmlinux)])
    symbols: list[tuple[int, str]] = []
    for line in out.splitlines():
        match = re.match(r"([0-9a-f]+)\s+\w\s+__ksymtab_(.+)$", line)
        if match:
            symbols.append((int(match.group(1), 16), match.group(2)))
    symbols.sort()
    if not symbols:
        raise SystemExit(f"no __ksymtab_* symbols found in {vmlinux}")
    return symbols


def collect_existing_versions(module_dirs: list[Path]) -> tuple[dict[str, int], dict[str, list[str]]]:
    versions: dict[str, int] = {}
    modules_by_symbol: dict[str, list[str]] = defaultdict(list)
    for module_dir in module_dirs:
        for module in sorted(module_dir.rglob("*.ko")):
            for name, crc in parse_module_versions(module).items():
                if name not in versions:
                    versions[name] = crc
                modules_by_symbol[name].append(str(module))
    return versions, modules_by_symbol


def infer_kcrctab_offset(vmlinux_data: bytes, ksyms: list[tuple[int, str]], known_versions: dict[str, int]) -> int:
    offsets = Counter()
    symbol_index = {name: idx for idx, (_addr, name) in enumerate(ksyms)}
    target_crcs = {crc for name, crc in known_versions.items() if name in symbol_index and name != "module_layout"}
    crc_positions: dict[int, list[int]] = defaultdict(list)

    # CRC 表是 32-bit 对齐的；按 4 字节扫描一次，比对每个 CRC 单独全文件 find 快得多。
    for off in range(0, len(vmlinux_data) - 3, 4):
        value = struct.unpack("<I", vmlinux_data[off : off + 4])[0]
        if value in target_crcs:
            crc_positions[value].append(off)

    for name, crc in known_versions.items():
        if name not in symbol_index or name == "module_layout":
            continue
        for found in crc_positions.get(crc, []):
            offsets[found - symbol_index[name] * 4] += 1

    if not offsets:
        raise SystemExit("cannot infer __kcrctab offset")

    kcrctab_offset, votes = offsets.most_common(1)[0]
    if votes < 5:
        raise SystemExit(f"weak __kcrctab inference: offset=0x{kcrctab_offset:x} votes={votes}")
    return kcrctab_offset


def validate(
    vmlinux_data: bytes,
    ksyms: list[tuple[int, str]],
    known_versions: dict[str, int],
    kcrctab_offset: int,
) -> tuple[int, list[tuple[str, int, int]]]:
    by_name = {name: idx for idx, (_addr, name) in enumerate(ksyms)}
    checked = 0
    mismatches: list[tuple[str, int, int]] = []
    for name, expected_crc in known_versions.items():
        if name not in by_name or name == "module_layout":
            continue
        off = kcrctab_offset + by_name[name] * 4
        if off < 0 or off + 4 > len(vmlinux_data):
            continue
        actual_crc = struct.unpack("<I", vmlinux_data[off : off + 4])[0]
        checked += 1
        if actual_crc != expected_crc:
            mismatches.append((name, expected_crc, actual_crc))
    return checked, mismatches


def write_symvers(
    out_path: Path,
    vmlinux_data: bytes,
    ksyms: list[tuple[int, str]],
    kcrctab_offset: int,
    known_versions: dict[str, int],
) -> None:
    out_path.parent.mkdir(parents=True, exist_ok=True)
    written: set[str] = set()
    with out_path.open("w", encoding="utf-8") as out:
        for idx, (_addr, name) in enumerate(ksyms):
            off = kcrctab_offset + idx * 4
            if off < 0 or off + 4 > len(vmlinux_data):
                continue
            crc = struct.unpack("<I", vmlinux_data[off : off + 4])[0]
            out.write(f"0x{crc:08x}\t{name}\tvmlinux\tEXPORT_SYMBOL\t\n")
            written.add(name)

        # 合并已有模块导出的二级符号，避免后续普通模块依赖时缺少模块间 CRC。
        for name, crc in sorted(known_versions.items()):
            if name not in written:
                out.write(f"0x{crc:08x}\t{name}\tmodules\tEXPORT_SYMBOL\t\n")


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--vmlinux", required=True, type=Path)
    parser.add_argument("--modules-dir", action="append", type=Path, default=[])
    parser.add_argument("--out", required=True, type=Path)
    parser.add_argument("--report", type=Path)
    args = parser.parse_args()

    vmlinux_data = args.vmlinux.read_bytes()
    ksyms = parse_ksymtab(args.vmlinux)
    known_versions, modules_by_symbol = collect_existing_versions(args.modules_dir)
    kcrctab_offset = infer_kcrctab_offset(vmlinux_data, ksyms, known_versions)
    checked, mismatches = validate(vmlinux_data, ksyms, known_versions, kcrctab_offset)
    if mismatches:
        sample = ", ".join(f"{n}:0x{e:08x}->0x{a:08x}" for n, e, a in mismatches[:10])
        raise SystemExit(f"CRC validation failed: {len(mismatches)} mismatches: {sample}")

    write_symvers(args.out, vmlinux_data, ksyms, kcrctab_offset, known_versions)

    report = {
        "vmlinux": str(args.vmlinux),
        "module_dirs": [str(p) for p in args.modules_dir],
        "out": str(args.out),
        "ksymtab_symbols": len(ksyms),
        "known_module_symbols": len(known_versions),
        "kcrctab_offset": f"0x{kcrctab_offset:x}",
        "validation_checked": checked,
        "validation_mismatches": len(mismatches),
        "modules_by_symbol_sample": {k: v[:3] for k, v in list(sorted(modules_by_symbol.items()))[:20]},
    }
    if args.report:
        args.report.parent.mkdir(parents=True, exist_ok=True)
        args.report.write_text(json.dumps(report, indent=2, ensure_ascii=False), encoding="utf-8")
    print(json.dumps(report, indent=2, ensure_ascii=False))


if __name__ == "__main__":
    main()
