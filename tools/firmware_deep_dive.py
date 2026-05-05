#!/usr/bin/env python3
"""27C3APRO V043 固件离线索引、解包和 KVM/USB mux 线索扫描。"""

from __future__ import annotations

import argparse
import datetime as dt
import hashlib
import json
import os
import subprocess
import sys
import zipfile
from pathlib import Path
from typing import Iterable


ROOT = Path(__file__).resolve().parents[1]
OTA = ROOT / "analysis/official-update-requests/V8-M001T01-LF1V043.zip"
METADATA = ROOT / "analysis/official-update-requests/ranges/V043-payload-metadata.bin"
OUT = ROOT / "analysis/firmware-v043-deep"
PAYLOAD = OUT / "payload.bin"
IMAGES = OUT / "images"
REPORTS = OUT / "reports"

DEFAULT_PARTITIONS = [
    "boot",
    "dtbo",
    "init_boot",
    "odm",
    "product",
    "system",
    "system_ext",
    "tvconfigs",
    "vbmeta",
    "vbmeta_system",
    "vendor",
    "vendor_boot",
]

SEARCH_TERMS = [
    "McuHalUsbSwitch",
    "SetUsbHubMode",
    "GetUsbHubMode",
    "SetUsbCAltMode",
    "GetUsbCAltMode",
    "SetUSB_SwitchPort",
    "USB_SWITCH",
    "USB_CONNECTOR_MAP",
    "PIN_U2_SW",
    "PIN_U2_SW_EN",
    "PIN_U2_SW_SEL",
    "PIN_USB3_0_SWITCH",
    "PIN_NAME_SWITCH_USB_HUB",
    "PIN_TYPCC_SW",
    "InternalSwitchUsbPort",
    "typea_port_switch_mode",
    "typea_switch_mode",
    "select_hub",
    "switch_upstream_port",
    "switch_downstream_port",
    "UsbHubMode",
    "UsbCAltMode",
    "MCU_USB_SWITCH",
]

SCAN_ROOTS = [
    OUT / "images",
    ROOT / "analysis/vendor-usb-bin-current",
    ROOT / "analysis/vendor-tv-mux-libs-20260504-024534/device_tmp_copy",
    ROOT / "analysis/vendor-bin-entrypoints-20260504-readonly/device_tmp_copy",
    ROOT / "analysis/jadx-rtklivetv/sources",
    ROOT / "analysis/jadx-rtk-framework-root/sources",
    ROOT / "analysis/jadx-framework/sources",
    ROOT / "analysis/jadx-systemservice/sources",
    ROOT / "analysis/jadx-tvfactory/sources",
    ROOT / "analysis/rtklivetv-smali-original",
    ROOT / "analysis/tvfactory-smali",
    ROOT / "analysis/system-code-deep-analysis-20260505.md",
]

TEXT_SUFFIXES = {
    ".aidl",
    ".c",
    ".cc",
    ".cpp",
    ".h",
    ".hpp",
    ".ini",
    ".java",
    ".json",
    ".md",
    ".prop",
    ".rc",
    ".sh",
    ".smali",
    ".txt",
    ".xml",
}


def run(cmd: list[str], *, stdout: Path | None = None) -> subprocess.CompletedProcess[str]:
    if stdout is None:
        return subprocess.run(cmd, cwd=ROOT, text=True, check=True, capture_output=True)
    stdout.parent.mkdir(parents=True, exist_ok=True)
    tmp = stdout.with_suffix(stdout.suffix + ".tmp")
    with tmp.open("wb") as out:
        subprocess.run(cmd, cwd=ROOT, check=True, stdout=out)
    tmp.replace(stdout)
    return subprocess.CompletedProcess(cmd, 0)


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest()


def utc_now() -> str:
    return dt.datetime.now(dt.UTC).isoformat(timespec="seconds")


def parse_payload_properties() -> dict[str, str]:
    with zipfile.ZipFile(OTA) as zf:
        text = zf.read("payload_properties.txt").decode("utf-8", "replace")
    out: dict[str, str] = {}
    for line in text.splitlines():
        if "=" in line:
            key, value = line.split("=", 1)
            out[key] = value
    return out


def payload_summary() -> dict:
    raw = run(["node", "tools/payload_tvconfigs.js", "summary", str(METADATA)]).stdout
    return json.loads(raw)


def write_index() -> Path:
    REPORTS.mkdir(parents=True, exist_ok=True)
    summary = payload_summary()
    with zipfile.ZipFile(OTA) as zf:
        entries = [
            {"name": item.filename, "size": item.file_size, "compressed_size": item.compress_size}
            for item in zf.infolist()
        ]
    index = {
        "created_at": utc_now(),
        "ota": {
            "path": str(OTA.relative_to(ROOT)),
            "size": OTA.stat().st_size,
            "sha256": sha256_file(OTA),
        },
        "payload_metadata": {
            "path": str(METADATA.relative_to(ROOT)),
            "size": METADATA.stat().st_size,
            "sha256": sha256_file(METADATA),
            "header": summary["header"],
            "block_size": summary["block_size"],
        },
        "payload_properties": parse_payload_properties(),
        "zip_entries": entries,
        "partitions": summary["partitions"],
    }
    out = REPORTS / "firmware-index.json"
    out.write_text(json.dumps(index, ensure_ascii=False, indent=2), encoding="utf-8")
    return out


def ensure_payload() -> Path:
    if PAYLOAD.exists() and PAYLOAD.stat().st_size > 0:
        return PAYLOAD
    OUT.mkdir(parents=True, exist_ok=True)
    run(["unzip", "-p", str(OTA), "payload.bin"], stdout=PAYLOAD)
    return PAYLOAD


def extract_partitions(partitions: Iterable[str]) -> list[dict]:
    ensure_payload()
    IMAGES.mkdir(parents=True, exist_ok=True)
    results = []
    for partition in partitions:
        out = IMAGES / f"{partition}.img"
        if not out.exists() or out.stat().st_size == 0:
            run(
                [
                    "node",
                    "tools/payload_tvconfigs.js",
                    "reconstruct-payload",
                    str(METADATA),
                    partition,
                    str(PAYLOAD),
                    str(out),
                ]
            )
        results.append(
            {
                "partition": partition,
                "path": str(out.relative_to(ROOT)),
                "size": out.stat().st_size,
                "sha256": sha256_file(out),
            }
        )
    out_json = REPORTS / "extracted-partitions.json"
    out_json.parent.mkdir(parents=True, exist_ok=True)
    out_json.write_text(json.dumps(results, ensure_ascii=False, indent=2), encoding="utf-8")
    return results


def iter_files(root: Path) -> Iterable[Path]:
    if root.is_file():
        yield root
        return
    if not root.exists():
        return
    for current, dirs, files in os.walk(root):
        dirs[:] = [d for d in dirs if d not in {".git", "node_modules", "__pycache__"}]
        for name in files:
            path = Path(current) / name
            if path.is_file():
                yield path


def looks_text(path: Path) -> bool:
    if path.suffix.lower() in TEXT_SUFFIXES:
        return True
    try:
        with path.open("rb") as f:
            sample = f.read(4096)
    except OSError:
        return False
    return b"\0" not in sample


def add_hit(hits: list[dict], path: Path, term: str, line_no: int | None, text: str) -> None:
    hits.append(
        {
            "path": str(path.relative_to(ROOT)) if path.is_relative_to(ROOT) else str(path),
            "term": term,
            "line": line_no,
            "text": text[:500],
        }
    )


def scan_text_file(path: Path, terms: list[str], hits: list[dict], per_file_limit: int) -> None:
    count = 0
    try:
        with path.open("r", encoding="utf-8", errors="replace") as f:
            for line_no, line in enumerate(f, 1):
                for term in terms:
                    if term in line:
                        add_hit(hits, path, term, line_no, line.strip())
                        count += 1
                        if count >= per_file_limit:
                            return
    except OSError:
        return


def scan_binary_file(path: Path, terms: list[str], hits: list[dict], per_file_limit: int) -> None:
    count = 0
    try:
        proc = subprocess.Popen(
            ["strings", "-a", str(path)],
            cwd=ROOT,
            text=True,
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
        )
    except OSError:
        return
    assert proc.stdout is not None
    try:
        for line in proc.stdout:
            for term in terms:
                if term in line:
                    add_hit(hits, path, term, None, line.strip())
                    count += 1
                    if count >= per_file_limit:
                        proc.kill()
                        return
    finally:
        proc.stdout.close()
        proc.wait(timeout=5)


def scan_candidates(per_file_limit: int = 80) -> Path:
    REPORTS.mkdir(parents=True, exist_ok=True)
    hits: list[dict] = []
    for root in SCAN_ROOTS:
        for path in iter_files(root):
            if path.name == "payload.bin":
                continue
            if looks_text(path):
                scan_text_file(path, SEARCH_TERMS, hits, per_file_limit)
            else:
                scan_binary_file(path, SEARCH_TERMS, hits, per_file_limit)

    summary: dict[str, dict[str, int]] = {}
    for hit in hits:
        term = hit["term"]
        source = hit["path"].split("/", 2)[:2]
        bucket = "/".join(source)
        summary.setdefault(term, {})
        summary[term][bucket] = summary[term].get(bucket, 0) + 1

    out_json = REPORTS / "mux-keyword-hits.json"
    out_tsv = REPORTS / "mux-keyword-hits.tsv"
    out_json.write_text(
        json.dumps({"created_at": utc_now(), "terms": SEARCH_TERMS, "summary": summary, "hits": hits}, ensure_ascii=False, indent=2),
        encoding="utf-8",
    )
    with out_tsv.open("w", encoding="utf-8") as f:
        f.write("term\tpath\tline\ttext\n")
        for hit in hits:
            f.write(f"{hit['term']}\t{hit['path']}\t{hit['line'] or ''}\t{hit['text'].replace(chr(9), ' ')}\n")
    return out_json


def load_json(path: Path, default):
    if not path.exists():
        return default
    return json.loads(path.read_text(encoding="utf-8"))


def write_report() -> Path:
    index = load_json(REPORTS / "firmware-index.json", {})
    extracted = load_json(REPORTS / "extracted-partitions.json", [])
    hits = load_json(REPORTS / "mux-keyword-hits.json", {"summary": {}, "hits": []})
    selected_terms = [
        "McuHalUsbSwitch",
        "SetUsbHubMode",
        "SetUsbCAltMode",
        "SetUSB_SwitchPort",
        "USB_SWITCH",
        "PIN_U2_SW",
        "PIN_USB3_0_SWITCH",
        "InternalSwitchUsbPort",
        "typea_port_switch_mode",
    ]
    lines = [
        "# 27C3APRO V043 firmware deep dive",
        "",
        f"- generated_at: `{utc_now()}`",
        f"- ota_sha256: `{index.get('ota', {}).get('sha256', 'missing')}`",
        f"- payload_metadata_sha256: `{index.get('payload_metadata', {}).get('sha256', 'missing')}`",
        f"- extracted_partitions: `{len(extracted)}`",
        "",
        "## 离线结论",
        "",
        "1. `RtkLiveTv` / framework 里 raw Type-A 分支与 `setTypeAPortSwitchMode()` 仍然存在，但它已在实机上被触发并证伪为非真实 Logitech receiver 直通。",
        "2. 固件中仍能看到 `McuHalUsbSwitch`、`SetUsbHubMode`、`SetUsbCAltMode`、`SetUSB_SwitchPort` 这条更底层链路；它是下一阶段唯一值得继续验证的原厂 mux 方向。",
        "3. 当前扫描目标内没有形成完整的板级配置闭环：需要继续寻找 `USB_SWITCH` 对应的 MCU XML、GPIO pin 或 DTB 节点，否则 setter 很可能没有物理 side effect。",
        "4. Docker/本地 mock 只能验证调用链、参数映射和回滚逻辑，不能证明真实 USB mux 会切换；实机成功标准仍是 Mac/Windows 枚举 `046d:c54d`，Android host 不再持有 receiver。",
        "",
        "## 分区提取",
        "",
    ]
    for item in extracted:
        lines.append(f"- `{item['partition']}`: `{item['size']}` bytes, sha256 `{item['sha256']}`")
    lines.extend(["", "## 关键字命中摘要", ""])
    summary = hits.get("summary", {})
    for term in selected_terms:
        buckets = summary.get(term, {})
        if buckets:
            rendered = ", ".join(f"{bucket}:{count}" for bucket, count in sorted(buckets.items()))
        else:
            rendered = "no hit"
        lines.append(f"- `{term}`: {rendered}")
    lines.extend(
        [
            "",
            "## 可执行路径判定",
            "",
            "- 路径 A：继续补 `McuHalUsbSwitch` 的真实板级落点，优先从 `vendor_boot/dtbo/tvconfigs/mcu` 找 pin/MCU 映射；未找到前不建议写系统 app。",
            "- 路径 B：如果确认 stock KVM 输入源 observer 缺调用，优先运行时 hook，而不是替换 platform 签名系统 APK。",
            "- 路径 C：如果只能改 vendor service，先做 Magisk overlay/sidecar probe 和单变量回滚，不直接刷 vendor。",
            "- 路径 D：gadget 伪装/桥接只能作为实验兜底，不满足最终 G HUB 全功能直连目标。",
            "",
            "## 本地验证",
            "",
            "- Python 语法检查、payload metadata 解析和 `kvm_mux_mock.py --self-test` 可在 host 运行。",
            "- `python:3.12-slim-bookworm` 容器内的 `kvm_mux_mock.py --self-test` 已验证通过。",
            "- `tools/docker/Dockerfile.firmware-tools` 已保留用于 EROFS/EXT4 只读抽取；如果 apt 网络稳定，可重跑构建。当前报告不把 Docker EROFS 抽取视为已完成。",
            "",
            "## 产物",
            "",
            "- `analysis/firmware-v043-deep/reports/firmware-index.json`",
            "- `analysis/firmware-v043-deep/reports/extracted-partitions.json`",
            "- `analysis/firmware-v043-deep/reports/mux-keyword-hits.json`",
            "- `analysis/firmware-v043-deep/reports/mux-keyword-hits.tsv`",
            "- `analysis/firmware-v043-deep/reports/test-results.json`",
        ]
    )
    out = REPORTS / "firmware-deep-dive-report.md"
    out.write_text("\n".join(lines) + "\n", encoding="utf-8")
    return out


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("command", choices=["index", "extract", "scan", "report", "all"])
    parser.add_argument("--partitions", nargs="*", default=DEFAULT_PARTITIONS)
    parser.add_argument("--per-file-limit", type=int, default=80)
    args = parser.parse_args()

    if args.command in {"index", "all"}:
        print(write_index())
    if args.command in {"extract", "all"}:
        print(json.dumps(extract_partitions(args.partitions), ensure_ascii=False, indent=2))
    if args.command in {"scan", "all"}:
        print(scan_candidates(args.per_file_limit))
    if args.command in {"report", "all"}:
        print(write_report())
    return 0


if __name__ == "__main__":
    sys.exit(main())
