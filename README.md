# 27C3APRO KVM Logitech HID++ bridge

这个仓库记录 TCL 27C3APRO / Android TV 14 上的 KVM USB 实验和当前稳定方案。目标是在显示器切换 Type-C / DP 输入时，Mac 和 Windows 都能看到 Logitech `046d:c54d USB Receiver`，让 G HUB 可以识别设备，同时保持原厂 KVM 的键鼠稳定性。

## 当前稳定方案

最终没有走网络桥接、ADB 桥接或 Java 层鼠标转发。稳定方案是：

- 保留原厂 `rtk_hid.KeyBoard0` / `rtk_hid.Mouse1` 负责键盘鼠标输入，避免高频鼠标 report 在用户态转发时丢包、漂移或卡顿。
- 将 Android USB gadget `g1` 的设备身份切成 Logitech receiver：`046d:c54d` / `Logitech USB Receiver`。
- 只额外暴露一个 `hid.codex2` HID++ vendor interface，用于让 G HUB 完成设备识别、读取状态和下发部分设置。
- 不再启用 USB re-enumerate 自恢复逻辑；该路径在实机上触发过 kernel panic。
- Android 侧需要恢复 ADB 时，使用恢复 APK 或恢复脚本切回 stock USB/ADB。

当前方案的关键脚本是：

- `tools/install_logitech_hidpp_only_service.sh`：安装 Magisk service.d 服务。
- `tools/build_usb_restore_apk.sh`：构建恢复 APK。
- `tools/usb-restore-apk/`：恢复 APK 源码。
- `tools/install_tv_crash_logger.sh`：安装崩溃日志采集。
- `tools/restore_logitech_g1_stock.sh`：命令行恢复 stock gadget。

## 安装

前置条件：

- 设备已经有 Magisk root，root 命令路径为 `/debug_ramdisk/magisk su -c`。
- 本机 ADB 路径默认是 `/Users/cuijianxiong/Library/Android/sdk/platform-tools/adb`，可用 `ADB=/path/to/adb` 覆盖。
- 需要 Android SDK build-tools，用于构建恢复 APK。

安装服务但不立即切到 host 模式：

```bash
ENABLE_AUTOSTART=1 START_NOW=0 ./tools/install_logitech_hidpp_only_service.sh
```

手动启用当前会话的 Logitech HID++ host 模式：

```bash
/Users/cuijianxiong/Library/Android/sdk/platform-tools/adb shell \
  '/debug_ramdisk/magisk su -c "/data/adb/service.d/96-codex-logitech-hidpp-only.sh enable"'
```

启用后 ADB 断开是预期行为，因为 Type-C/DP 上游会被切给主机；macOS / Windows 应枚举到 `046d:c54d USB Receiver`。

## 恢复

构建恢复 APK：

```bash
./tools/build_usb_restore_apk.sh
```

安装后在电视端打开 `Codex USB Restore`，点击“恢复 Stock USB/ADB”。它会禁用 Codex USB 自启、恢复原始 `g1` 身份和 `ffs.adb`，并重新启动 `adbd`。

如果 ADB 仍在线，也可以用命令行恢复：

```bash
/Users/cuijianxiong/Library/Android/sdk/platform-tools/adb shell \
  '/debug_ramdisk/magisk su -c "/data/adb/service.d/96-codex-logitech-hidpp-only.sh disable"'
```

## 验证

macOS 上确认 Logitech receiver：

```bash
ioreg -p IOUSB -l -w0 | rg "Logitech|USB Receiver|046d|c54d"
hidutil list | rg "0x46d|0xc54d|USB Receiver"
```

G HUB 偶发显示“停用”时，优先重启 Mac 端 G HUB agent/UI，让它重新扫描当前 USB 树；不要反复切 Android USB 调试，也不要重新启用 USB re-enumerate。

## 风险边界

- 这个项目包含 root 级 USB gadget 操作，只适合已备份并确认可恢复的自有设备。
- 不提交官方 OTA、固件镜像、反编译 APK、NDK、DMG、日志和构建产物；这些都在 `.gitignore` 中排除。
- `analysis/`、`build/`、`downloads/` 等目录是本地研究材料，不是仓库交付物。
- `kernel/rtk_hid2` 和 `kvm2` 是保留的研究路线，不是当前稳定路径。
