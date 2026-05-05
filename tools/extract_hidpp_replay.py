#!/usr/bin/env python3
"""Extract HID++ request/response pairs from local gadget test logs.

The proxy logs contain one host->receiver line followed by one receiver->host
line.  This script keeps the latest observed successful response for each
request and can merge it over an existing replay TSV.
"""

from __future__ import annotations

import argparse
import re
from collections import OrderedDict
from pathlib import Path


REQ_RE = re.compile(r"report /dev/hidg2 -> /dev/hidraw2 len=\d+ hex=([0-9a-fA-F]+)")
RESP_RE = re.compile(r"report /dev/hidraw2 -> /dev/hidg2 len=\d+ hex=([0-9a-fA-F]+)")
REPLAY_RE = re.compile(r"replay req=([0-9a-fA-F]+) resp=([0-9a-fA-F]+)")
UNKNOWN_RE = re.compile(r"unknown req=([0-9a-fA-F]+) resp=([0-9a-fA-F]+)")


def read_tsv(path: Path) -> OrderedDict[str, str]:
    pairs: OrderedDict[str, str] = OrderedDict()
    if not path.exists():
        return pairs
    for raw in path.read_text().splitlines():
        line = raw.strip()
        if not line or line.startswith("#"):
            continue
        req, resp = line.split("\t", 1)
        pairs[req.lower()] = resp.lower()
    return pairs


def infer_response(req: str) -> str | None:
    # HID++ root GetFeature(featureId) probe.  Existing real captures in this
    # repo share the same response shape, so unknown feature probes can be
    # replayed consistently instead of returning a generic error too early.
    if len(req) == 14 and req.startswith("1001001d0000"):
        feature = req[-2:]
        return f"1101001d0402{feature}00000000000000000000000000"

    # 0x8100 is present in the captured feature list at index 0x0e.
    if req == "1001000d810000":
        return "1101000d0e00000000000000000000000000000000"

    return None


def extract(path: Path, infer_unknowns: bool) -> OrderedDict[str, str]:
    pairs: OrderedDict[str, str] = OrderedDict()
    pending_req: str | None = None
    for raw in path.read_text(errors="replace").splitlines():
        req_match = REQ_RE.search(raw)
        if req_match:
            pending_req = req_match.group(1).lower()
            continue

        resp_match = RESP_RE.search(raw)
        if resp_match and pending_req:
            resp = resp_match.group(1).lower()
            pairs[pending_req] = resp
            pending_req = None
            continue

        replay_match = REPLAY_RE.search(raw)
        if replay_match:
            pairs[replay_match.group(1).lower()] = replay_match.group(2).lower()
            continue

        unknown_match = UNKNOWN_RE.search(raw)
        if unknown_match and infer_unknowns:
            req = unknown_match.group(1).lower()
            inferred = infer_response(req)
            if inferred:
                pairs[req] = inferred
    return pairs


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--base", type=Path)
    parser.add_argument("--out", type=Path, required=True)
    parser.add_argument("--infer-unknown-feature-probes", action="store_true")
    parser.add_argument("logs", nargs="+", type=Path)
    args = parser.parse_args()

    merged: OrderedDict[str, str] = OrderedDict()
    if args.base:
        merged.update(read_tsv(args.base))

    for log in args.logs:
        for req, resp in extract(log, args.infer_unknown_feature_probes).items():
            merged[req] = resp

    args.out.parent.mkdir(parents=True, exist_ok=True)
    args.out.write_text("".join(f"{req}\t{resp}\n" for req, resp in merged.items()))
    print(f"wrote {len(merged)} pairs to {args.out}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
