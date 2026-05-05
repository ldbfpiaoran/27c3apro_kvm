#!/usr/bin/env python3
"""
Mac/Windows 端 VirtualHere 控制代理。

显示器 Android APK 调用这个 HTTP 服务：
- POST /use     让本机 VirtualHere client 使用 Logitech receiver
- POST /release 释放本机正在使用的 VirtualHere 设备
- POST /status  返回当前配置
- POST /list    返回 VirtualHere LIST 输出
"""

from __future__ import annotations

import argparse
import json
import os
import platform
import re
import shutil
import subprocess
import sys
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from typing import Any


DEFAULT_PORT = 8767


def default_virtualhere_client() -> str:
    candidates: list[str] = []
    system = platform.system().lower()
    if system == "darwin":
        candidates.extend(
            [
                "/Applications/VirtualHere/VirtualHere.app/Contents/MacOS/VirtualHere",
                "/usr/local/bin/vhuit64",
                "/opt/homebrew/bin/vhuit64",
                "/usr/local/bin/vhclientx86_64",
                "/opt/homebrew/bin/vhclientx86_64",
            ]
        )
    elif system == "windows":
        candidates.extend(
            [
                r"C:\Program Files\VirtualHere\vhui64.exe",
                r"C:\Program Files (x86)\VirtualHere\vhui64.exe",
                r"C:\Program Files\VirtualHere USB Client\vhui64.exe",
            ]
        )
    else:
        candidates.extend(
            [
                "/usr/sbin/vhclientx86_64",
                "/usr/local/bin/vhclientx86_64",
                "/usr/bin/vhclientx86_64",
                "/usr/local/bin/vhuit64",
            ]
        )

    for name in ("vhui64.exe", "vhui32.exe", "vhclientx86_64", "vhuit64", "VirtualHere"):
        found = shutil.which(name)
        if found:
            candidates.insert(0, found)

    for candidate in candidates:
        if Path(candidate).exists():
            return candidate
    return candidates[0] if candidates else "vhui64.exe"


def run_command(argv: list[str], timeout: float = 8.0) -> tuple[int, str]:
    try:
        completed = subprocess.run(
            argv,
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
            text=True,
            timeout=timeout,
            check=False,
        )
        return completed.returncode, completed.stdout.strip()
    except FileNotFoundError:
        return 127, f"not found: {argv[0]}"
    except subprocess.TimeoutExpired:
        return 124, "timeout"


def first_line(text: str, limit: int = 500) -> str:
    text = " ".join(line.strip() for line in text.splitlines() if line.strip())
    return text[:limit]


class VirtualHereController:
    def __init__(self, client: str, device_address: str, device_keyword: str, dry_run: bool) -> None:
        self.client = client
        self.device_address = device_address
        self.device_keyword = device_keyword
        self.dry_run = dry_run

    def vh(self, command: str) -> tuple[int, str]:
        if self.dry_run:
            return 0, f"DRY_RUN {self.client} -t {command}"
        return run_command([self.client, "-t", command])

    def list_devices(self) -> tuple[int, str]:
        return self.vh("LIST")

    def resolve_device_address(self, requested: str | None = None) -> tuple[str | None, str]:
        if requested:
            return requested, "request"
        if self.device_address:
            return self.device_address, "config"

        code, output = self.list_devices()
        if code != 0:
            return None, output

        keyword = self.device_keyword.lower()
        for line in output.splitlines():
            if keyword not in line.lower():
                continue
            # VirtualHere 地址通常形如 hub.11、server.3 或 ip:port.2。
            match = re.search(r"([A-Za-z0-9_.:-]+\.\d+)\b", line)
            if match:
                return match.group(1), f"auto:{line.strip()}"
        return None, f"device keyword not found: {self.device_keyword}; LIST={first_line(output)}"

    def use(self, requested: str | None = None) -> dict[str, Any]:
        address, source = self.resolve_device_address(requested)
        if not address:
            return {"ok": False, "message": source}
        code, output = self.vh(f"USE,{address}")
        return {
            "ok": code == 0,
            "action": "use",
            "address": address,
            "source": source,
            "code": code,
            "output": output,
        }

    def release(self, requested: str | None = None) -> dict[str, Any]:
        address, source = self.resolve_device_address(requested)
        if address:
            code, output = self.vh(f"STOP USING,{address}")
            if code == 0:
                return {
                    "ok": True,
                    "action": "release",
                    "address": address,
                    "source": source,
                    "code": code,
                    "output": output,
                }

        code, output = self.vh("STOP USING ALL LOCAL")
        return {
            "ok": code == 0,
            "action": "release_all_local",
            "address": address or "",
            "source": source,
            "code": code,
            "output": output,
        }


class Handler(BaseHTTPRequestHandler):
    controller: VirtualHereController

    def do_GET(self) -> None:
        if self.path in ("/", "/status"):
            self.write_json(
                200,
                {
                    "ok": True,
                    "service": "kvm_virtualhere_agent",
                    "client": self.controller.client,
                    "deviceAddress": self.controller.device_address,
                    "deviceKeyword": self.controller.device_keyword,
                    "dryRun": self.controller.dry_run,
                    "time": int(time.time()),
                },
            )
            return
        self.write_json(404, {"ok": False, "message": "not found"})

    def do_POST(self) -> None:
        payload = self.read_json()
        requested = str(payload.get("deviceAddress") or "").strip()

        if self.path == "/status":
            self.do_GET()
            return
        if self.path == "/list":
            code, output = self.controller.list_devices()
            self.write_json(200 if code == 0 else 500, {"ok": code == 0, "code": code, "output": output})
            return
        if self.path == "/use":
            result = self.controller.use(requested)
            self.write_json(200 if result.get("ok") else 500, result)
            return
        if self.path == "/release":
            result = self.controller.release(requested)
            self.write_json(200 if result.get("ok") else 500, result)
            return

        self.write_json(404, {"ok": False, "message": "not found"})

    def read_json(self) -> dict[str, Any]:
        length = int(self.headers.get("Content-Length", "0") or "0")
        if length <= 0:
            return {}
        raw = self.rfile.read(length).decode("utf-8", errors="replace")
        try:
            data = json.loads(raw)
            return data if isinstance(data, dict) else {}
        except json.JSONDecodeError:
            return {}

    def write_json(self, code: int, body: dict[str, Any]) -> None:
        data = json.dumps(body, ensure_ascii=False, indent=2).encode("utf-8")
        self.send_response(code)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Cache-Control", "no-store")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def log_message(self, fmt: str, *args: Any) -> None:
        sys.stderr.write("[%s] %s\n" % (self.address_string(), fmt % args))


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(description="KVM VirtualHere agent for TCL monitor orchestration")
    parser.add_argument("--host", default="0.0.0.0")
    parser.add_argument("--port", type=int, default=int(os.environ.get("KVM_AGENT_PORT", DEFAULT_PORT)))
    parser.add_argument("--vh-client", default=os.environ.get("VH_CLIENT", default_virtualhere_client()))
    parser.add_argument("--device-address", default=os.environ.get("VH_DEVICE_ADDRESS", ""))
    parser.add_argument("--device-keyword", default=os.environ.get("VH_DEVICE_KEYWORD", "Logitech"))
    parser.add_argument("--dry-run", action="store_true", default=os.environ.get("KVM_AGENT_DRY_RUN") == "1")
    return parser.parse_args()


def main() -> None:
    args = parse_args()
    Handler.controller = VirtualHereController(
        client=args.vh_client,
        device_address=args.device_address,
        device_keyword=args.device_keyword,
        dry_run=args.dry_run,
    )
    server = ThreadingHTTPServer((args.host, args.port), Handler)
    print(
        f"Listening on http://{args.host}:{args.port}; "
        f"vh_client={args.vh_client}; device_address={args.device_address or '(auto)'}",
        flush=True,
    )
    server.serve_forever()


if __name__ == "__main__":
    main()
