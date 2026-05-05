#!/usr/bin/env python3
"""KVM/raw USB 候选调用链的本地 mock。

这个脚本只生成和校验调用计划，不连接真实设备。
"""

from __future__ import annotations

import argparse
import json
import sys
from dataclasses import asdict, dataclass


USB_SWITCH_2819 = 0
USB_SWITCH_EXT = 1
USB_SWITCH_OPS = 2

USB_HUB_SOC_AND_EXTERNAL = 0
USB_HUB_EXTERNAL_ONLY = 1
USB_HUB_SOC_ONLY = 2


@dataclass(frozen=True)
class Operation:
    api: str
    args: list[int | bool | str]
    why: str
    rollback: list[int | bool | str] | None = None
    risk: str = "mock-only"
    enabled_by_default: bool = True


def plan_for_source(source: str) -> dict:
    if source == "typec":
        target = "mac"
        operations = [
            Operation("IAidlRtkTv.SetUSB_SwitchPort", [USB_SWITCH_2819], "Type-C 输入源对应现有上游口 0"),
            Operation("TypeCControl.switchToType_B_C", [0], "复刻 stock KVM 的 Type-C 分支"),
            Operation("TypeCControl.setOutputPort", [0], "保持 Type-C Android gadget/视频侧默认输出路径", rollback=[0]),
            Operation(
                "Source.SetUsbHubMode",
                [USB_HUB_EXTERNAL_ONLY],
                "候选：尝试让 USB hub 进入外部 host 模式",
                rollback=[USB_HUB_SOC_AND_EXTERNAL],
                enabled_by_default=False,
            ),
            Operation(
                "Source.SetUsbCAltMode",
                [1],
                "候选：尝试改变 Type-C alt-mode 下的 USB/DP lane 组合",
                rollback=[0],
                enabled_by_default=False,
            ),
        ]
    elif source == "dp":
        target = "windows"
        operations = [
            Operation("IAidlRtkTv.SetUSB_SwitchPort", [USB_SWITCH_EXT], "DP 输入源对应现有 USB-B 上游口 1"),
            Operation("TypeCControl.switchToType_B_C", [1], "复刻 stock KVM 的 DP/外部上游分支"),
            Operation(
                "Source.SetUsbHubMode",
                [USB_HUB_EXTERNAL_ONLY],
                "候选：让 Type-A receiver 交给外部 host",
                rollback=[USB_HUB_SOC_AND_EXTERNAL],
                enabled_by_default=False,
            ),
        ]
    elif source == "android":
        target = "android"
        operations = [
            Operation("IAidlRtkTv.SetUSB_SwitchPort", [USB_SWITCH_2819], "回到面板/Android 侧默认 USB 上游"),
            Operation("TypeCControl.switchToType_B_C", [0], "恢复 stock 路线"),
            Operation(
                "Source.SetUsbHubMode",
                [USB_HUB_SOC_ONLY],
                "候选：让 Android host 独占 Type-A 设备",
                rollback=[USB_HUB_SOC_AND_EXTERNAL],
                enabled_by_default=False,
            ),
        ]
    else:
        raise ValueError(f"unknown source: {source}")

    return {
        "source": source,
        "target": target,
        "success_condition": "目标主机枚举 Logitech 046d:c54d，Android dumpsys usb 不再持有 receiver",
        "operations": [asdict(op) for op in operations],
    }


def self_test() -> None:
    typec = plan_for_source("typec")
    dp = plan_for_source("dp")
    android = plan_for_source("android")

    assert typec["target"] == "mac"
    assert dp["target"] == "windows"
    assert android["target"] == "android"

    typec_setusb = [op for op in typec["operations"] if op["api"] == "IAidlRtkTv.SetUSB_SwitchPort"][0]
    dp_setusb = [op for op in dp["operations"] if op["api"] == "IAidlRtkTv.SetUSB_SwitchPort"][0]
    assert typec_setusb["args"] == [USB_SWITCH_2819]
    assert dp_setusb["args"] == [USB_SWITCH_EXT]

    for plan in [typec, dp, android]:
        candidates = [op for op in plan["operations"] if not op["enabled_by_default"]]
        assert candidates, plan["source"]
        for op in candidates:
            assert op["rollback"] is not None, op


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("source", nargs="?", choices=["typec", "dp", "android"])
    parser.add_argument("--self-test", action="store_true")
    args = parser.parse_args()

    if args.self_test:
        self_test()
        print("ok")
        return 0
    if not args.source:
        parser.error("source is required unless --self-test is used")
    print(json.dumps(plan_for_source(args.source), ensure_ascii=False, indent=2))
    return 0


if __name__ == "__main__":
    sys.exit(main())
