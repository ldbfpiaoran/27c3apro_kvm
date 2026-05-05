# 方案 A：鼠标 VirtualHere，键盘原厂 KVM

## 目标

- 显示器 Android 端负责切换输入源。
- Logitech 鼠标 receiver 通过 VirtualHere/USB-IP 给当前电脑使用，从而让 G HUB 看到原生 receiver。
- 键盘继续走显示器原厂 KVM，不接入 VirtualHere。

## 组件

- `build/TclUsbAdbHelper.apk`：安装到显示器，界面名为 `TCL KVM Bridge`。
- `build/agent/kvm_virtualhere_agent`：Mac/Windows 各跑一份，负责调用本机 VirtualHere client。
- `kvm_virtualhere_agent.py`：Python 调试版，保留作对照；日常优先用 Rust 二进制。
- VirtualHere Android Server：安装/运行在显示器上，用来共享 Logitech receiver。
- VirtualHere Client：安装/运行在 Mac 和 Windows 上，用来把 receiver 枚举成本机 USB。

## 显示器输入源

当前已确认的输入 ID：

- Mac / Type-C：`com.realtek.tv.passthrough/.typecinput.TypeCTvInputService/HW168624128`
- Windows / DP：`com.realtek.tv.passthrough/.dpinput.DPTvInputService/HW168624384`

APK 的切换按钮使用系统现有 `intent://android.media.tv/passthrough/...` URI 触发，不写系统分区。

## 构建 Rust agent

Mac 本机：

```bash
./build_kvm_agent.sh
```

Windows 上安装 Rust 后，在同目录执行：

```powershell
rustc --edition=2021 -O .\kvm_virtualhere_agent.rs -o .\kvm_virtualhere_agent.exe
```

也可以把 Mac 上已构建的源码目录复制到 Windows 后再编译；当前仓库没有引入第三方 crate。

## 电脑端 agent

Mac 示例：

```bash
./build/agent/kvm_virtualhere_agent \
  --port 8767 \
  --vh-client /Applications/VirtualHere/VirtualHere.app/Contents/MacOS/VirtualHere \
  --device-keyword Logitech
```

Windows PowerShell 示例：

```powershell
.\kvm_virtualhere_agent.exe `
  --port 8767 `
  --vh-client "C:\Program Files\VirtualHere\vhui64.exe" `
  --device-keyword Logitech
```

如果自动识别不到 Logitech 地址，先查：

```bash
curl -X POST http://127.0.0.1:8767/list
```

然后把 VirtualHere 地址填入 APK 的 `VirtualHere device address`，或用：

```bash
./build/agent/kvm_virtualhere_agent --device-address "你的地址"
```

## 切换顺序

切到 Mac：

1. 通知 Windows agent `/release`。
2. APK 切显示器输入源到 Type-C。
3. 通知 Mac agent `/use`。

切到 Windows：

1. 通知 Mac agent `/release`。
2. APK 切显示器输入源到 DP。
3. 通知 Windows agent `/use`。

## 风险

- Logitech receiver 同一时间只能被一台电脑使用。
- VirtualHere/USB-IP 一旦 claim receiver，Android 原厂 KVM 不再处理这个鼠标；键盘仍可继续用原厂 KVM。
- Mac/Windows 端 agent 必须在同一局域网可访问，防火墙需要允许 `8767/tcp`。
- 如果 VirtualHere Android Server 无法抢到 receiver，需要先确认 Android USB 权限弹窗和 VirtualHere server 状态。
