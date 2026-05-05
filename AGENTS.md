# AGENTS.md

## 协作规则

- 默认用中文回答，必要时保留英文术语。
- 先理解问题，再执行；先给简短计划。
- 编辑前先检查仓库现状，不覆盖用户已有改动。
- 优先最小改动，不引入无关重构。
- 涉及 root、bootloader、OTA、刷写、系统分区写入时，先做备份和回滚评估；没有明确指令不要执行破坏性操作。
- 能验证就做最小验证；不能验证时说明未验证项和原因。

## 当前最终目标

切换显示器输出信号源时，输入设备路径也同步切换：

- Mac 走 Type-C 一线通，键盘鼠标可用，并且 G HUB 能直接识别 Logitech receiver。
- Windows 走 DP + USB-B 上游线，键盘鼠标可用，并且 G HUB 能直接识别 Logitech receiver。
- 不使用网络桥接、ADB 桥接作为最终方案。
- 不破坏显示器现有 KVM 功能。

## 设备与环境

- 显示器：TCL 27C3APRO / Android TV 14。
- 已知构建：`V8-M001T01-LF1V043`。
- ADB：`/Users/cuijianxiong/Library/Android/sdk/platform-tools/adb`。
- 当前 shell 身份通常是 `uid=2000(shell)`，SELinux `Enforcing`。
- `com.realtek.tv` 路径：`/product/priv-app/RtkLiveTv/RtkLiveTv.apk`。
- `com.realtek.tv` 是 system UID / platform 签名应用，签名为 TCL platform key；本地 debug 签名 APK 不能直接覆盖安装。

## 已证实的关键事实

1. Stock KVM 主路径在 `com.realtek.tv.MainActivity#setKVMControl(boolean)`：
   - 调用 `TypeCControl.switchToType_B_C(force)`。
   - 调用 `setHIDGControl(0, hidg)`。
   - 调用 `setUSBAControl(0, usba)`，内部是 `enableReverseMode()` + `selectHub()`。
   - 调用 `TypeCControl.setOutputPort(portVal)`。
   - 原始 APK 的 `setKVMControl()` 不调用 `setTypeAPortSwitchMode()`。

2. raw Type-A 切换能力存在，但 stock 只在 `setTypeCControl(boolean hidg, boolean usba)` 的特定分支调用：
   - `RtkProjectConfigs.getInternalSwitchUsbPort()` 必须非空且首项不是 `-1`。
   - `TvCommonUtils.getUsbHubStatus()` 需要返回 `2`，通常对应 `settings global usb_redirect_switch=2`。
   - 满足条件后会调用 `seUSBAPortSwitch(hubId, usba, internalSwitchUsbPort)`，最终调用 `TypeCControl.setTypeAPortSwitchMode(hubId, port, mode)`。

3. 当前官方配置缺少 raw Type-A 端口配置：
   - `InternalHubSwitch=true`。
   - `isShowUSBRedirect=true`。
   - `InternalSwitchUsbPort` 为空，运行时读取结果是 `[-1]`。
   - 已搜索当前 tvconfigs 和官方 OTA 字符串，未发现可直接使用的 `InternalSwitchUsbPort` 值。

4. 本地已有一个系统 app patch 草案：
   - patch 位置：`analysis/rtklivetv-smali/smali/com/realtek/tv/MainActivity.smali`。
   - 该目录不是 stock 证据，已经注入了 `setKVMRawTypeAPorts(IZ)`。
   - patch 行为：在 `setKVMControl()` 调 `setUSBAControl()` 后补调 raw Type-A 切换；若配置缺失则 fallback 到 `[0,1,2,3]`。
   - 原始 smali 对照：`analysis/rtklivetv-smali-original/smali/com/realtek/tv/MainActivity.smali`。

5. `com.realtek.tv.passthrough` 不是 USB KVM 控制主路径：
   - 它主要注册 DP/Type-C/HDMI TV input 和 passthrough session。
   - 未发现 `TypeCControl.setTypeAPortSwitchMode()` 或 KVM raw 路由调用。

6. 普通 APK 或 shell 不能直接让主机枚举成 Logitech receiver：
   - 当前只看到 `/dev/uhid`，没有可用的 `/dev/hidg*`。
   - `dumpsys usb` 当前 gadget function 是 `adb`。
   - `/config` 是 configfs，但普通 shell / APK 无权创建和绑定 USB gadget function。
   - 监听 Logitech HID++ 只能读电量/协议；不能让 G HUB 识别为真实 receiver，除非 raw passthrough 或 root 级 USB gadget 伪装。

7. 已看过的低风险入口暂未解决：
   - `com.realtek.tv` 的 exported `RemoteService` 只调台，`ExtService` 只处理 power key/DVR。
   - `InterfaceService`/factory 写文件不是任意路径写入口；对 `/data/local/tmp` 返回 false。
   - shell 可找到 TypeC binder，但直接调用 `IRtkTypeCManager` 会失败或被杀，说明需要 system/vendor 权限或 root。

8. `com.realtek.service.tclagent.InterfaceService` 是有价值的辅助入口，但还不是 raw passthrough 解法：
   - 它是 system UID 应用里的 exported service，未看到调用方权限校验。
   - 暴露 `setProperty()`、`putIntToSettings()`、`readFromFile()`、`writeToFile()` 等 AIDL 方法。
   - 已通过本地 bridge 验证：可以读 `/mnt/vendor/tvconfigs/model/WW_MNT_M01_COST_eDP_4K2K_165Hz.ini`，也能写 `/sdcard` 和 `/mnt/vendor/tmp`。
   - 不能写入只读挂载的 `/mnt/vendor/tvconfigs`；`writeToFile()` 会吞掉 `IOException`，所以返回“OK”不代表真实写入，必须再读回验证。
   - 普通 helper 进程里反射 `RtkProjectConfigs` 读不到完整运行时配置；准确配置仍以 `app_process + rtk-framework.jar` 的 probe 结果为准。

9. 当前运行时配置已重新只读确认：
   - `getProjectId=22`。
   - `getProjectName=WW_MNT_M01_COST_eDP_4K2K_165Hz`。
   - `getInputSource=HDMI1:HDMI1,HDMI2:HDMI2,DP1:DP1,DP2:Type-C`。
   - `getTvconfigsPath=/mnt/vendor/tvconfigs`。
   - `getTvdataPath=/mnt/vendor/tvdata`。
   - `[Monitor]` 分类里有 `InternalHubSwitch=true`、`isShowUSBRedirect=true`，但 `InternalSwitchUsbPort` 为空。
   - `/mnt/vendor/impdata/tvconfigs/model/WW_MNT_M01_COST_eDP_4K2K_165Hz.ini` 不存在，暂未发现 impdata 覆盖当前 model ini 的现成路径。

10. Factory 的 `Model ini Upgrade` 路径是真实存在的，但当前设备上被只读挂载挡住：
    - UI 逻辑会从 U 盘读取 `ProjectConfigs/model/Model.ini`，目标写到 `/mnt/vendor/tvconfigs/model/<current-model>.ini`。
    - 写入前会调用 `Factory.unlockTvConfigs(true)` 和 `Factory.setTvConfigsPermission("ALL", true)`。
    - 实测日志显示它尝试 remount `/mnt/vendor/tvconfigs` 为 rw，但在当前锁定/verified 状态下 `mount ... remount rw` 返回 `Permission denied`。
    - 结论：官方升级入口可以作为工程固件或 root 后写配置的证据链，但当前无 root 状态下不能直接完成配置替换。

11. `com.realtek.mousekeyintercept` / `com.realtek.hid.agent` 不是 raw USB passthrough 链路：
    - 未发现 `UsbManager`、`UsbDevice`、`TypeCControl`、`setTypeAPortSwitchMode`、`InternalSwitchUsbPort`、`usb_redirect_switch`、`hidg`、`uhid` 等关键路径。
    - `mousekeyintercept` 主要使用 `BluetoothHidDevice`/`BluetoothHidHost`，注册 `"BS-HID-Peripheral"` 并通过 `sendReport()` 发送键鼠 HID report。
    - `RtkMouseKeyInterceptService` 还会监听 Android 输入设备、调用 `vendor.realtek.mouse.IRtkMouseInputService/default`、`InputManager.injectInputEvent()` 和 `Instrumentation.sendKeySync()`。
    - `hid.agent` 主要是 UI/provider，控制 `mouse_keyboard_redirect_status`、保存输入源和蓝牙设备偏好。
    - 结论：这里能改的是 Android 本地输入/蓝牙 HID 行为，不能让 Mac/Windows USB host 原生枚举 Logitech receiver。

12. `vendor.realtek.rtkconfigs.IRtkProjectConfigs/default` 没有任意写配置接口：
    - 可读：`getConfig()`、`getConfigsByCategory()`、`getTvFile()`、`getProjectIniList()`、`getTvconfigsPath()`。
    - 可写：只看到 `setProjectId()`、`setProjectIdWithPid()`、`setBoardId()`、`setCountryId()` 这类切换接口。
    - 未发现 `setConfig()`、`writeConfig()` 或能直接覆盖 `[Monitor] InternalSwitchUsbPort` 的 AIDL。
    - `IRtkTvConfigs/default` 有 `reloadTvConfig(path)`，但不是任意写入；之前 U 盘路径 reload 返回 false。
    - 当前 project list 里有多个 C3APRO/27/32/IFFALCON 组合，但已知 dump 未发现任何实际 `InternalSwitchUsbPort` 值。

13. 对 `tvfactory`、`systemservice`、`service-agent`、`tclagent` 四条系统服务/工程配置路径的只读复核结论：
    - 未发现 exported service/receiver 能直接调用 `TypeCControl.setTypeAPortSwitchMode()`。
    - `tvfactory` 的 `Upgrade Model` 是最接近不刷机配置修改的入口：它从 U 盘 `ProjectConfigs/model/Model.ini` 覆盖当前 project model ini，并会调用 `Factory.unlockTvConfigs(true)` 与 `Factory.setTvConfigsPermission("ALL", true)`。
    - `tvfactory + tclagent` 组合理论上可能利用解锁窗口写 model ini，但当前只属于静态推断；已知单独 `tclagent` 不能写只读挂载的 `/mnt/vendor/tvconfigs`。
    - 只切换现有 `Project ID` 的风险较高且收益不确定，因为目前未找到内置 project ini 带可用的 `InternalSwitchUsbPort`。
    - 只写 `usb_redirect_switch=2` 不足够；raw Type-A 分支仍依赖非空 `InternalSwitchUsbPort`。
    - `service-agent` 的 Type-C 能力主要是 PD 充电开关，不是 USB raw passthrough。

14. 最新设备侧证据：
    - `dumpsys usb` 显示 Android host 当前已经枚举到 Logitech USB Receiver：VID `0x046d`，PID `0xc54d`，接口包含 mouse、keyboard、vendor/HID++ 风格接口。
    - 这证明问题不是接收器不可见，而是接收器终止在显示器 Android host 侧；Mac/Windows 没有直接枚举到该 receiver。
    - `dumpsys usb` 的 gadget 侧仍是普通 Android USB 状态；shell 无权读取 `/config/usb_gadget`，设备上没有 `/dev/hidg*`，只有 `/dev/uhid`。
    - `RtkTypecRawProbe probe` 能拿到 `vendor.realtek.aidl.typec.IRtkTypeCManager/default` binder，但只读查询会被系统 kill。
    - `RtkMouseInputProbe --descriptor` 对 `vendor.realtek.mouse.IRtkMouseInputService/default` 也触发 binder/进程异常；该路径不适合继续从 shell 直连。

15. `Factory.readConfigFile/writeConfigFile` 路径规范化探针：
    - `Factory.readConfigFile()` 能读取 `/mnt/vendor/tvconfigs/model/../model/<current>.ini`，也能通过 `/mnt/vendor/tvconfigs/../tvdata/quiescent` 跨目录读到 tvdata。
    - `Factory.writeConfigFile()` 能通过 `/mnt/vendor/tvconfigs/../tmp/codex_factory_path_probe.txt` 写入 tmpfs 并读回，说明底层不严格拒绝 `..`。
    - 该能力不能直接解决当前目标，因为目标 model ini 所在的 `/mnt/vendor/tvconfigs` 分区仍是 `ro` 挂载；跨目录只能写到别的可写分区，不能让 rtkconfigs 自动把 tvdata/tmp 当 model ini 加载。
    - 探针文件位于 `/mnt/vendor/tmp`，shell 无权删除；已覆盖为单字节 `x`，该目录是 tmpfs，重启会消失。

16. `IAidlRtkTv.SetUSB_SwitchPort()` 是另一条上游口选择逻辑，不等同于 raw Type-A：
    - `MainActivity#setUsbSwitchPortIfNeeded()` 在 tune 输入源时调用 `mTv.setUSB_SwitchPort(i)`。
    - Type-C 输入传 `0`，DP 或普通 HDMI 传 `1`，OPS 子口传 `2`。
    - 这更像显示器 USB 上游口选择；它没有改 Logitech receiver 的 USB descriptor，也没有调用 `setTypeAPortSwitchMode()`。
    - 当前最终目标仍需要 raw Type-A passthrough 或等价的系统级 USB gadget/descriptor 伪装。

17. `model.ini` 的 remount/Factory 写入路径已实测受限：
    - 当前 `adbd` 不能 root：`adbd cannot run as root in production builds`；设备无 `su`。
    - 当前 boot 状态：`ro.boot.verifiedbootstate=green`、`ro.boot.vbmeta.device_state=locked`、`ro.boot.veritymode=enforcing`、active slot `_a`。
    - `/mnt/vendor/tvconfigs` 来自 `/dev/block/by-name/tvconfigs_a -> /dev/block/mmcblk0p38`，挂载为 `ro,seclabel,noatime`。
    - 已通过 `RtkConfigsRawProbe tvfile-b64` 完整备份当前 model ini 到 `backups/model-ini-20260503-034333/WW_MNT_M01_COST_eDP_4K2K_165Hz.ini`。
    - 已准备 patched model ini：`build/model-ini-20260503-034333/Model.ini`，仅在 `[Monitor]` 下增加 `InternalSwitchUsbPort = 0,1;`。
    - 已通过 Factory 把原始 model ini 备份到设备可写分区：`/mnt/vendor/tvdata/codex_model_backup_20260503-034333.ini`。
    - Factory `unlockTvConfigs(true)` 和 `setTvConfigsPermission("ALL", true)` 返回成功，但 `factory-write-local` 写 `/mnt/vendor/tvconfigs/model/<current>.ini` 返回 `false`，读回仍是原始内容。
    - shell 在 unlock 窗口执行 `mount -o rw,remount /mnt/vendor/tvconfigs` 失败：`not user mountable in fstab`。
    - 结论：无 root/无 fastboot 写分区时，当前生产锁定系统不能直接 remount 或通过 Factory 覆盖 active model ini。

18. 已生成可回滚的 `tvconfigs` 分区镜像补丁草案，但尚未刷写设备：
    - 官方源镜像：`analysis/official-update-requests/V043-tvconfigs.img`，SHA256 `d200dfe8f0cf61857153e51086339c4a054da8d5548f42d2e590d693f4c6aa8e`。
    - patched 镜像：`build/tvconfigs-patched-20260503-034333/V043-tvconfigs-internal-switch-usb-port.img`，SHA256 `234ece4815eb06eb15f6cec60686d73be7fe532cfe5c8430adadaf7fe711e7fe`。
    - patch 报告：`build/tvconfigs-patched-20260503-034333/patch-report.json`。
    - 等长替换两处：`ShortcutMenuHintType = 0;` -> `InternalSwitchUsbPort=0,1`，偏移 `56045772` 和 `56066253`。
    - 文件大小保持 `251658240` 字节；`cmp` 显示只有 48 个字节差异；patched 镜像中旧字符串计数为 0，新字符串计数为 2。
    - 这个方案的好处是只改 ext4 文件数据块，不改变镜像大小和 ext4 元数据；风险是牺牲 `ShortcutMenuHintType` 配置，并且如果 `tvconfigs` 被 AVB/vbmeta 覆盖，刷入后可能无法挂载或 boot 失败。
    - 真实刷写前必须先用 fastboot 只读收集 `getvar all`、slot、lock/unlock、`has-slot:tvconfigs`、partition size，并确认官方原始 `V043-tvconfigs.img` 可作为回刷镜像。

19. fastbootd 只读信息已收集：
    - 进入方式：`adb reboot fastboot` 可进入 userspace fastbootd；`adb reboot bootloader` 本轮未枚举到 fastboot，设备自动回到 Android。
    - 只读输出保存：`analysis/fastboot-getvar-20260503-035334.txt`。
    - `is-userspace=yes`、`unlocked=no`、`secure=yes`、`current-slot=a`、`slot-count=2`。
    - `has-slot:tvconfigs=yes`；`tvconfigs_a` 和 `tvconfigs_b` 都是 `ext4`、`is-logical:no`、大小 `0xF000000`。
    - `0xF000000` 正好等于官方/patched `V043-tvconfigs.img` 的 `251658240` 字节。
    - Android 回到系统后仍是 `_a`、`green`、`locked`，`/mnt/vendor/tvconfigs` 仍挂载自 `/dev/block/mmcblk0p38` 且为 `ro`，`InternalSwitchUsbPort` 仍为空。
    - 结论：分区大小和 slot 对齐，镜像级回刷条件基本具备；但 bootloader 仍 locked，是否允许 flash 尚未测试，不能假设无需 unlock。
    - 补充只读输出：`analysis/fastboot-slot-unlock-20260503-035734.txt`。
    - `fastboot flashing get_unlock_ability` 在 fastbootd 返回 `Unrecognized command`；Android 侧仍有 `sys.oem_unlock_allowed=1`。
    - `slot-successful:a=no`、`slot-unbootable:a=no`、`slot-successful:b=yes`、`slot-unbootable:b=yes`；`slot-retry-count:*` 变量不存在。
    - Android shell 无 `bootctl`，不能在系统内交叉读取 slot success 状态；`sys.boot_completed=1`，当前系统已正常启动。
    - 这个 slot 状态意味着不能依赖切到 b 自救；如果做刷写试验，只应动当前 active `tvconfigs_a`，并保留 `tvconfigs_b` 不动。

20. `tvconfigs` 大概率不在 AVB/vbmeta 校验链内：
    - `analysis/root-eval-20260503-current/fstabs.txt` 中 `/vendor`、`/product`、`/odm` 等明确带 `avb=vbmeta`，但 `/mnt/vendor/tvconfigs` 只有 `defaults,slotselect`，没有 `avb`。
    - 官方 OTA payload 同时包含 `tvconfigs`、`vbmeta`、`vbmeta_system` 三个独立分区。
    - 已解析官方 vbmeta descriptor，覆盖对象包括 `boot/oem/vbmeta_system/dtbo/init_boot/vendor_boot/odm/product/system_dlkm/vendor/vendor_dlkm`，`vbmeta_system` 覆盖 `system/system_ext`，未看到 `tvconfigs`。
    - `care_map.pb` 也只出现 `odm/product/system/system_dlkm/system_ext/vendor/vendor_dlkm`，未出现 `tvconfigs`。
    - 因此 patched `tvconfigs_a` 如果能刷入，AVB 层大概率不会拦截；主要风险转为 fastboot 锁定拒绝、fastbootd 不允许刷物理分区、ext4 挂载/配置解析失败或 raw Type-A 配置无效。

21. OTA/recovery 改包路线不可用于写入 patched `tvconfigs`：
    - 官方完整包 `analysis/official-update-requests/V8-M001T01-LF1V043.zip` 是 A/B OTA，`payload_properties.txt` 包含 `FILE_HASH/METADATA_HASH`。
    - 修改 `payload.bin` 中的 `tvconfigs` 会破坏 payload 文件 hash、metadata signature 和外层 SignApk 签名。
    - 没有 TCL OTA 私钥或工程签名链时，recovery/local update 不能接受 patched OTA；官方 OTA 只适合作为整包恢复材料。

22. fastboot/Android 当前都不能直接读回设备现场 `tvconfigs` 分区：
    - `fastboot fetch tvconfigs_a/b` 返回 `Device does not support fetch command`。
    - 失败记录：`backups/fastboot-tvconfigs-20260503-035502/fetch-tvconfigs_a.txt`、`fetch-tvconfigs_b.txt`。
    - 同目录下 `tvconfigs_a.img` 和 `tvconfigs_b.img` 是 0 字节失败产物，不是有效备份。
    - Android shell 读 `/dev/block/by-name/tvconfigs_a/b` 失败：`Permission denied`；block 设备权限是 `system:system 660`。
    - 当前可用回滚镜像是官方 OTA 解出的 `analysis/official-update-requests/V043-tvconfigs.img`，不是设备现场 dump。

23. 已尝试 locked 状态下刷 `tvconfigs_a`，设备拒绝，未发生写入：
    - 记录目录：`analysis/flash-tvconfigs-a-20260503-133804/`。
    - 命令目标：`fastboot flash tvconfigs_a build/tvconfigs-patched-20260503-034333/V043-tvconfigs-internal-switch-usb-port.img`。
    - fastboot 输出：`FAILED (remote: 'Download is not allowed on locked devices')`，返回码 `1`。
    - 随后已 `fastboot reboot` 回 Android，ADB 在线。
    - 系统侧验证：仍是 `_a`、`green`、`locked`，`/mnt/vendor/tvconfigs` 仍为 ro 挂载。
    - `RtkConfigsRawProbe` 读回：`InternalSwitchUsbPort` 仍为空，`ShortcutMenuHintType` 仍为 `0`。
    - 结论：locked fastboot 不允许下载/刷写；这次没有修改设备分区，也没有验证 raw Type-A passthrough。

24. bootloader unlock 前置进入路径尝试：
    - `analysis/bootloader-readonly-20260503-135025/`：执行 `adb reboot bootloader` 后 45 秒内没有枚举到 fastboot；设备回到 Android，ADB 在线。
    - Android 前置状态：`ro.boot.slot_suffix=_a`、`ro.boot.vbmeta.device_state=locked`、`ro.boot.verifiedbootstate=green`、`sys.oem_unlock_allowed=1`。
    - `analysis/fastbootd-to-bootloader-20260503-135152/`：先 `adb reboot fastboot` 可进入 fastbootd，`is-userspace=yes`；再 `fastboot reboot bootloader` 返回 OK。
    - `fastboot devices` 曾短暂看到 `18acc2bbef2a fastboot`，但随后的 `fastboot getvar is-userspace` 卡在 `< waiting for any device >`，说明真正 bootloader 不是稳定可交互状态，或很快回到 Android/USB 重新枚举失败。
    - 现在 Android 已恢复，ADB 在线；未执行 `fastboot flashing unlock`、`fastboot oem unlock`，没有 wipe。
    - 如果继续 unlock，可能需要在 `fastboot reboot bootloader` 后立刻发 unlock 命令，或让用户在屏幕 boot menu 里手动选择 `reboot to bootloader` 并确认 USB 枚举稳定。unlock 属于会清空数据和改变安全状态的操作，必须单独确认。

25. unlock 尝试未成功执行，设备仍 locked：
    - 记录目录：`analysis/unlock-attempt-20260503-135639/`。
    - 路径：`adb reboot fastboot` 进入 fastbootd 成功，`is-userspace=yes`；`fastboot reboot bootloader` 返回 OK。
    - `fastboot devices` 短暂看到 `18acc2bbef2a fastboot`，随后执行 `fastboot flashing unlock` 只输出 `< waiting for any device >`，没有连上真正 bootloader。
    - 用户确认设备已回到 Android 后，本机 `fastboot flashing unlock` 等待进程已被停止。
    - Android 读回：`ro.boot.vbmeta.device_state=locked`、`ro.boot.verifiedbootstate=green`、`sys.oem_unlock_allowed=1`、`sys.boot_completed=1`。
    - 结论：没有触发 wipe，没有改变 bootloader 状态。当前自动命令路径无法稳定进入可执行 unlock 的 bootloader。

26. 后续解锁与 `tvconfigs_a` 刷写已成功：
    - 记录目录：`analysis/unlock-fastbootd-direct-20260503-140640/`。
    - 在 fastbootd 中 `fastboot flashing unlock` 返回 `Unrecognized command flashing unlock`。
    - `fastboot oem unlock` 返回 `OKAY`，当时 `fastboot getvar unlocked` 仍为 `no`，但重启回 Android 后变为 `ro.boot.vbmeta.device_state=unlocked`、`ro.boot.verifiedbootstate=orange`。
    - 记录目录：`analysis/flash-tvconfigs-a-unlocked-20260503-140839/`。
    - 解锁后 `fastboot getvar unlocked=yes`；`fastboot flash tvconfigs_a build/tvconfigs-patched-20260503-034333/V043-tvconfigs-internal-switch-usb-port.img` 成功：send OK、write OK。
    - 回 Android 后 `/mnt/vendor/tvconfigs` 正常 ro 挂载，`RtkConfigsRawProbe` 读回 `InternalSwitchUsbPort=true:0,1`，`ShortcutMenuHintType` 为空。

27. 配置生效后 raw passthrough 仍未自动完成：
    - `settings put global usb_redirect_switch 2` 已设置。
    - 重启 `com.realtek.tv` 后日志显示 stock 路径仍只走 `setKVMControl -> setUSBAControl -> enableReverseMode/selectHub`，未看到 `setTypeCControl -> seUSBAPortSwitch -> setTypeAPortSwitchMode`。
    - macOS USB 树仍只看到 `C3APRO` 和 VIA Hub，未看到 Logitech `046d:c54d`。
    - Android `dumpsys usb` 仍可重新枚举 Logitech receiver，说明 receiver 仍会回到 Android host 侧。
    - 直接用 shell `app_process` 调 `TypeCControl`/`setTypeAPortSwitchMode` 仍被系统 `Killed`，即使 bootloader 已 unlock，`adb root` 仍不可用：`adbd cannot run as root in production builds`。
    - 尝试释放 USB ADB：`svc usb setFunctions` 实测后 `sys.usb.config/state` 仍为 `adb`；60 秒 macOS 扫描未出现 Logitech。记录：`analysis/usb-adb-release-test-20260503-141418/`。
    - 下一步最低风险执行路径是安装本地 `TclAgentBridge.apk`，通过 exported `tclagent` service 写结果并在 app 进程内反射调用 `TypeCControl.setTypeAPortSwitchMode(hub, port, mode)`；这属于安装 APK，需要用户确认。

28. 后续已通过 Magisk 拿到 root，且 root 回滚材料完整：
    - root 调用方式：`/debug_ramdisk/magisk su -c '<cmd>'`。
    - `su` 不在普通 PATH；不要假设 `adb shell su` 可用。
    - root 身份曾验证为 `uid=0(root)`，SELinux context 为 `u:r:magisk:s0`。
    - 原始 init_boot：`analysis/root-images-20260503/V043-init_boot.img`。
    - patched init_boot：`analysis/root-images-20260503/V043-init_boot-magisk-v30.7.img`。
    - root 回滚命令：
      ```bash
      ADB=/Users/cuijianxiong/Library/Android/sdk/platform-tools/adb
      FASTBOOT=/Users/cuijianxiong/Library/Android/sdk/platform-tools/fastboot
      $ADB reboot fastboot
      $FASTBOOT flash init_boot_a analysis/root-images-20260503/V043-init_boot.img
      $FASTBOOT reboot
      ```
    - 当前 bootloader 已是 unlocked/orange，不应再把问题归因到 locked 状态。

29. stock raw Type-A 分支已经被触发，但没有实现 Logitech raw passthrough：
    - 记录目录：`analysis/stock-raw-trigger-20260503-150221/`。
    - 日志已出现 `setTypeCControl ... usba:true ... hasSwitchHubPorts:true`、`set port 0/1/2/3 to 2 mode`、`enableReverseMode: 0, true`、`selectHub: 0`。
    - root 直调 `RtkTypecRawProbe probe` 读回：hub0 的 `getTypeAPortSwitchMode(0,0..3)=2`，`getOutputPort=0`，`isReverseModeEnable(0)=1`，`isHIDGModeEnable(0)=1`。
    - macOS 仍只看到 Generic `USB2.1 Hub`、`C3APRO` gadget、Realtek `802.11ac NIC` 和 VIA Labs USB2/USB3 hub；没有 Logitech `046d:c54d`。
    - Android `dumpsys usb` 仍看到 Logitech USB Receiver 和 CHERRY 键盘，说明物理 Type-A 设备仍终止在 Android host 侧。
    - 结论：`InternalSwitchUsbPort + usb_redirect_switch=2 + typea_port_switch_mode=2` 在当前板级连线/固件组合下不足以把 Type-A 口电气切给 Mac。

30. sysfs/HAL/kprobe 已经确认的 USB hub 行为：
    - vendor USB 二进制备份：`analysis/vendor-usb-bin-current/`。
    - `librtk_hal_usb.so` 导出 `RHAL_USB_SET/GET_TYPEA_SWITCH_MODE`、`RHAL_USB_SET/GET_TYPEA_PORT_SWITCH_MODE`、`RHAL_USB_Typec_Select_Hub`、`RHAL_USB_Typec_Reverse_mode_enable` 等。
    - `RHAL_USB_SET_TYPEA_PORT_SWITCH_MODE` 对 `/sys/usb_hub0/typea_port_switch_mode` 写入格式是 `port,mode`，不是空格分隔。
    - `/sys/usb_hub1` 在当前设备不存在；`selectHub(1)` 返回过 true，但没有对应 hub1 sysfs 能实际设置 Type-A port。
    - kprobe 记录：`analysis/root-kprobe-usb-hub-deeper-20260503-151253/`。
    - `select_hub=1` 未触发 `rtk_usb_hub_select_cur_hub()`，`select_hub=0` 会触发；说明只有 hub0 是有效 hub。
    - `switch_upstream_port`、`switch_downstream_port` 会触发 `rtk_usb_hub_specail_dsp_enable()`，但稳定状态测试后 Mac 仍没有 Logitech，Android 仍拥有 Logitech。
    - `force_upstream_port_only`、`typea_switch_mode=0/1/2`、`typea_port_switch_mode=0/1/2` 矩阵都未让 Logitech 出现在 Mac。

31. 当前最新物理/USB 状态：
    - `selectHub(1)` / hub1 方向测试后，USB ADB 掉线。
    - 当前 `adb devices` 为空；无线 ADB `192.168.50.134:36719` 也曾返回 `No route to host`。
    - macOS 当前只看到 VIA Labs `USB2.0 Hub` 和 `USB3.0 Hub`，没有 `C3APRO` gadget，也没有 Logitech。
    - 这说明 hub1/selectHub 类操作可以摘掉 Android gadget/Generic hub 路径，但不会把 Logitech receiver 带到 Mac 的 VIA hub 下。
    - 继续动态验证前，需要用户物理切换/重插/电源循环让 ADB 重新枚举；如果用户明确要求“不恢复”，只能继续做本地静态分析。

32. TypeC AIDL/native service 的下一批候选控制点：
    - TypeC AIDL 交易号已确认：`enableHIDG=1`、`enableTypecDP_AutoWakeup=2`、`setAutoMode=3`、`getAutoMode=4`、`enableTypec_PDDrving=5`、`enableReverseMode=6`、`enableHIDGMode=7`、`selectHub=10`、`setTypeAPortSwitchMode=12`、`setOutputPort=14`、`switchToType_B_C=16`。
    - native service 字符串显示 `setOutputPort` 相关落点是 `PIN_TYPCC_SW` + `RHAL_GPIO_SetPortOutput/GetPortOutput`，值得在 ADB 恢复后单独验证 `setOutput 0/1/2` 对 Mac USB 树的影响。
    - `setAutoMode(port, mode)` 走 `RHAL_USB_SET_TYPEA_SWITCH_MODE`，等价于全局 `/sys/usb_hub0/typea_switch_mode`，此前 sysfs 矩阵已基本证明单独无效，但仍应用 AIDL 再测一次以排除 service 额外 side effect。
    - `enableTypec_PDDrving` 走 `RHAL_EMCU_ENABLE_PD_DRVING`，更像 PD/供电控制，不是首要 USB data mux 候选。
    - `switchToType_B_C(mode)` 是 stock KVM 会调用的路径，仍应以最小步进验证 `0/1/2`，但它之前没有带出 Logitech。
    - `switchToType_B_C` / `setOutputPort` / factory `PIN_NAME_SWITCH_USB_HUB` 都可能断开当前 ADB 上游；测试时每次只改一个变量，并用 macOS `ioreg -p IOUSB -l -w0` 立即确认是否出现 Logitech。
    - 本地 `tools/RtkTypecRawProbe.java` 已补齐上述缺失命令并重建：`build/rtk-typec-raw-probe/RtkTypecRawProbe.zip`。
    - `vendor.rtk.tv.IAidlRtkFactory` 还暴露 `PIN_NAME_SWITCH_USB_HUB=1`、`SetPinMuxFunc()`、`setPinGpio()`、`GetPinMuxFunc()`。
    - 本地 `tools/RtkTvRawProbe.java` 已补齐 `factory-pin-mux-get`、`factory-pin-mux-set`、`factory-pin-gpio`，重建产物：`build/rtk-tvraw-probe/RtkTvRawProbe.zip`。
    - ADB 恢复后应先只读 `factory-pin-mux-get 1`，再谨慎测试 `factory-pin-gpio 1 0/1`；这可能对应 TypeC service 中的 `PIN_TYPCC_SW` 或厂商 USB hub switch GPIO。
    - 后续命令里 root 必须用 `/debug_ramdisk/magisk su -c`，不要写成普通 `su -c`。
    - 已新增 `tools/probe_typec_mux_candidates.sh`：默认只跑只读/低风险验证，`--risky` 才会测可能断 ADB 的 `setOutput`、`switchBC`、`factory-pin-gpio`，每步都会保存 macOS/Android USB 证据。

33. 重启后 ADB 恢复，并已证伪 `setOutputPort(1)` 方向：
    - 用户断电/重启后，USB ADB 恢复，设备重新枚举为 `18acc2bbef2a device ... model:C3APRO`。
    - root 仍可用：`/debug_ramdisk/magisk su -c id` 返回 `uid=0(root)`；boot 状态仍是 `unlocked/orange/_a`。
    - 重启后 `usb_redirect_switch=2` 仍在，但 hub0 回到默认：`select_hub=0`、`typea_switch_mode=0`、`typea_port_switch_mode port0..3=0`。
    - 低风险 probe 输出目录：`analysis/typec-mux-candidates-after-scriptfix-20260503-163840/`。
    - 低风险 probe 结论：`setAuto 0 0/1/2` 全部返回 `false`，hub0 sysfs 没变化，Mac 侧始终只有 `C3APRO + VIA USB2/USB3 hub`，没有 Logitech；Android 侧仍持有 Logitech receiver。
    - 已修复 `tools/probe_typec_mux_candidates.sh` 的 sysfs 采集：`echo ### $f` 会被 Android shell 当成注释，已改成 `echo "### $f"`，并调整 root 命令传参。
    - 单变量风险测试输出目录：`analysis/typec-output1-single-risk-20260503-164036/`。
    - 测试步骤：先设置 `setTypeA hub0 port0..3 mode=2`、`enableReverse 0 true`、`enableHIDG 0 true`、`selectHub 0`，再只调用 `setOutput 1`。
    - 结果：`setOutputPort(1)` 会让 Mac USB 树中的 `C3APRO` Android gadget 消失，只剩 VIA Labs `USB2.0 Hub` / `USB3.0 Hub`；Mac 侧仍未出现 Logitech `046d:c54d`。
    - `setOutputPort(1)` 后 USB ADB 掉线，rollback 段未能执行；无线 ADB mDNS 仍能看到 `192.168.50.134:5555`，但 `adb connect`/`nc` 返回 `No route to host`。
    - 结论：`setOutputPort/PIN_TYPCC_SW` 更像控制 Type-C Android gadget/上游 GPIO，不是 Type-A receiver raw passthrough 目标；后续不要重复测试 `setOutputPort(1)`，除非只是为了验证断开 Android gadget。

34. `多屏互动` / T-Cast 已确认不是当前 USB KVM raw passthrough 主路径：
    - 设备上的应用包是 `com.tcl.MultiScreenInteraction_TV`，APK 路径 `/product/app/nScreen_srv/nScreen_srv.apk`，本地备份为 `pulled_apks/nScreen_srv/nScreen_srv.apk`。
    - 应用标签英文为 `T-Cast`，中文为 `多屏互动`；运行中主要服务包括 `com.tcl.tcast.service.CastService` 和 `com.tcl.allcast.sdk.service.ProtocolService`。
    - 该应用权限很高，包含 `INJECT_EVENTS`、`CAPTURE_VIDEO_OUTPUT`、`WRITE_SECURE_SETTINGS`、`CONFIGURE_WIFI_DISPLAY` 等；这能解释投屏/远程控制输入注入能力，但不等于 USB 设备直通能力。
    - 已反编译到 `analysis/nscreen-smali/`；在 smali 中未发现 `TypeCControl`、`IRtkTypeCManager`、`setTypeAPortSwitchMode`、`selectHub`、`enableReverseMode`、`setOutputPort`、`InternalSwitchUsbPort`、`usb_redirect_switch`、`com/realtek` 或 `vendor/realtek` 的 KVM/Type-C raw 控制调用。
    - 它的 `UsbManager` 引用集中在 `com/hpplay/sdk/sink/business/usbmirror/PhoneMux`、`UsbScreen`、`UsbAoaDataCenter`，逻辑是枚举 Android/iOS 手机并走 AOA/usbmirror；不是把显示器 Type-A 口切给 Mac/Windows。
    - 它的键鼠相关代码集中在 UIBC/HIDC、Huawei/HPPlay/TCL 投屏 remote control 和 `Instrumentation.sendKeySync/sendPointerSync`；这是 Android 本地输入注入或投屏输入回传，不能让 Mac/Windows G HUB 枚举到 Logitech receiver。
    - `com.realtek.tv` 里的 `MpsUtils` 会根据 `ro.product.multi.platform.package` 查询 `LiveStreamControlProvider/ServiceState`，但当前属性为空，查询 provider 无效；`settings global mps_settings_key` 也是 `null`，所以没有证据表明 T-Cast 的 MPS 状态正在阻塞 raw USB 分支。
    - Realtek `com.realtek.multiview.source` provider 属于 `com.android.systemui:rtksplitscreen`，当前 `sourceInfoMain/sourceInfoSub` 为 NULL，`splitInBackground=0`；它更像 PBP/multiview 状态，不是 Type-A receiver raw passthrough。
    - 结论：`多屏互动` 是投屏/远程控制输入层，不是最终目标的 USB descriptor/raw passthrough 层。继续在这里改只能影响 Android 本地输入或投屏控制，不能让 G HUB 识别 Logitech receiver。

35. 最新 USB 物理拓扑表明 Type-A 设备终止在 Android host 侧：
    - 记录目录：`analysis/root-usb-topology-20260503-170309/`。
    - Android xHCI 下有 GenesysLogic USB2.1/USB3.1 hub：`3-1` 是 `05e3:0610`，`4-1` 是 `05e3:0626`。
    - Logitech receiver 在 Android 侧枚举为 `3-1.1`，VID/PID `046d:c54d`，manufacturer `Logitech`，product `USB Receiver`，serial `3089335D3335`。
    - 键盘在 Android 侧枚举为 `3-1.2`，VID/PID `046a:01e6`，manufacturer `CHERRY`。
    - U 盘在 Android 侧枚举为 `4-1.3`，VID/PID `058f:6387`。
    - macOS 同时只看到 `C3APRO` gadget 和 VIA Labs USB2/USB3 hub，没有 Logitech。
    - 结论：当前 KVM 很可能是 Android host 读 Type-A HID，再通过 USB gadget/rtk_hid 暴露给上游主机；不是把 Type-A 物理设备原样切给 Mac/Windows。

36. 当前上游主机看到的是 configfs USB gadget，而不是 Logitech receiver：
    - 记录目录：`analysis/root-gadget-readonly-20260503-170359/`。
    - 当前 gadget 是 `/config/usb_gadget/g1`，`UDC=18090000.dwc2`。
    - 当前 USB device id 是 `idVendor=0x18d1`、`idProduct=0x4ee7`，字符串是 manufacturer `TCL`、product `C3APRO`、serial `18acc2bbef2a`。
    - 当前 function 是 `rtk_hid.Mouse1`、`rtk_hid.KeyBoard0` 和 `ffs.adb`；Mac 看到的 `C3APRO` 就来自这个 gadget。
    - `rtk_hid.*` 是厂商自定义 gadget function，现有实例有 report descriptor 和 dev 编号，但不能动态新建。
    - 这解释了为什么键鼠可用但 G HUB 不识别：主机枚举到的是 TCL composite HID gadget，不是 `046d:c54d` 的 Logitech receiver。

37. generic HID gadget function 可用，具备做 Logitech descriptor 伪装实验的基础：
    - 记录目录：`analysis/root-gadget-function-create-probe-20260503-170500/`。
    - root 下 `mkdir /config/usb_gadget/g1/functions/hid.usb_test` 成功，生成 `protocol`、`subclass`、`report_length`、`report_desc`、`no_out_endpoint`、`dev`。
    - root 下 `mkdir /config/usb_gadget/g1/functions/rtk_hid.LogiProbe` 返回 `Invalid argument`，说明 `rtk_hid` 不能像 generic HID 一样动态创建。
    - 结论：可以用 generic `hid.usb*` 创建 Logitech mouse/keyboard/HID++ 三个接口的近似 gadget，但需要解绑/重绑 UDC，会临时断 USB ADB；必须用设备端定时回滚脚本测试。

38. Logitech receiver 的真实 descriptor 已捕获，完整兼容仍需要 HID++ 代理：
    - 记录目录：`analysis/root-hid-descriptors-20260503-170432/`。
    - USB device descriptor 是 `046d:c54d`，`bcdDevice=14.03`，一个配置包含 3 个 HID interface，interrupt IN 端点分别是 `0x81`、`0x82`、`0x83`。
    - interface 0 是 mouse report descriptor；interface 1 是 keyboard/consumer/power report descriptor；interface 2 是 Logitech HID++ vendor descriptor。
    - HID++ vendor interface 有 report ID `0x10`（6 字节）和 `0x11`（19 字节）。
    - descriptor-only gadget 可能让 macOS/G HUB 看见一个 `046d:c54d` 形状的设备，但如果没有 userspace 代理把 `/dev/hidg*` 和 Android 侧 `/dev/hidraw0..2` 的 HID++ 报告互通，G HUB 很可能仍无法完整连接。
    - 当前 Android 侧真实 receiver 的 hidraw 节点是 `/dev/hidraw0`、`/dev/hidraw1`、`/dev/hidraw2`；其中 `hidraw2` 对应 `0003:046D:C54D.0003` 的 HID++ vendor interface。

39. 独立 `codex_logi` configfs gadget 已证明 Mac/G HUB 可识别 Logitech receiver 形态：
    - 测试脚本：`tools/run_logitech_g2_gadget_test.sh`。
    - 成功记录目录：`analysis/logitech-g2-gadget-test-20260503-173318/`。
    - 测试中先临时 `setprop sys.usb.config none`、`stop adbd`，解绑 stock `/config/usb_gadget/g1`，再创建独立 `/config/usb_gadget/codex_logi`。
    - `codex_logi` 使用 `idVendor=0x046d`、`idProduct=0xc54d`、manufacturer `Logitech`、product `USB Receiver`，并创建三个 generic HID function：mouse、keyboard、HID++ vendor。
    - 设备端日志显示 `bind attempt=1 rc=0 codex_logi_udc=18090000.dwc2`，并出现 `/dev/hidg0`、`/dev/hidg1`、`/dev/hidg2`。
    - macOS `hidutil` 连续看到 `0x46d 0xc54d USB Receiver`，包含 mouse、keyboard 和 vendor usage page `65280` 接口；用户同时确认 G HUB 已识别到设备。
    - 这是当前最强正向证据：最终目标可以不靠网络、不靠 ADB，通过 Type-C USB gadget 让 Mac 枚举到 Logitech receiver 形态。

40. 当前 shell 双向代理不稳定，会导致显示器系统重启，不能作为常驻方案：
    - 同一轮测试启用了六个 shell `cat` 代理：`/dev/hidraw0..2 <-> /dev/hidg0..2`。
    - 测试结束后设备确实发生系统重启；重启后 `/proc/uptime` 只有几十秒。
    - boot reason 读回为 `kernel_panic,oops:_fatal_exception` 和 `sys.boot.reason=kernel_panic`。
    - `/sys/fs/pstore` 为空，未留下可读 kernel panic 栈；重启后 tombstone 主要是 `com.android.bluetooth` 启动失败，属于 boot 后现象，不像根因。
    - 高概率风险点是 USB gadget/UDC 动态解绑恢复和 shell `cat` 对 hidraw/hidg 的粗糙双向转发叠加触发内核/驱动异常。
    - 已将 `tools/run_logitech_g2_gadget_test.sh` 改为默认不启动 shell 代理；只有显式 `ENABLE_SHELL_PROXY=1` 才会复现该高风险路径。

41. gadget 路线的下一步应转为 native 代理和受控切换：
    - 不再重复使用 shell `cat` 作为长期代理。
    - 优先实现小型 native/Rust 或 C 代理：非阻塞 `poll/epoll`，明确 report 长度，分别处理 HID++ vendor 接口和普通 mouse/keyboard report。
    - 代理应先只打通 `/dev/hidraw2 <-> /dev/hidg2` 的 HID++，验证 G HUB 电量/连接状态，再扩大到 mouse/keyboard。
    - gadget 切换应避免反复抢占 stock `g1`：需要明确停止/恢复 Android USB service 的顺序，或把 `codex_logi` 作为当前 Type-C 上游的常驻 gadget。
    - Windows 兼容性仍需单独验证，因为 Windows 走 DP + USB-B 上游，可能对应另一个 UDC 或 Realtek/VIA 上游 mux；Mac 成功只能证明 Type-C 路线。

42. 已准备 Java `app_process` 版 HID report 代理，尚未在真实 hidg/hidraw 上运行：
    - 源码：`tools/HidReportProxy.java`。
    - 构建脚本：`tools/build_hid_report_proxy.sh`。
    - 构建产物：`build/hid-report-proxy/HidReportProxy.zip`。
    - 冒烟测试已通过：root 下 `CLASSPATH=/data/local/tmp/HidReportProxy.zip app_process /system/bin HidReportProxy --duration 1 --pair /dev/null:/dev/null:64` 返回 `rc=0`。
    - `tools/run_logitech_g2_gadget_test.sh` 已支持 `ENABLE_JAVA_PROXY=1`，只代理 `/dev/hidraw2 <-> /dev/hidg2` 的 HID++ vendor 通道；默认仍不启用任何代理。
    - 真实 HID++ 测试仍可能触发 USB/gadget 驱动问题，下一次运行前应明确测试窗口和回滚预期。

43. 鼠标“瞬移/丢帧”的关键不是 DPI 或简单限速，而是 report 调度和背压：
    - 无节制 input forward 记录：`analysis/logitech-g2-gadget-test-20260503-175235/`，前 80 条鼠标 report 在约 155ms 内写出，约 516Hz，p50 间隔 1ms，并有 0ms 同毫秒突发。
    - 稳定但用户反馈跳动的记录：`analysis/logitech-g2-gadget-test-20260503-175726/`，输出被压到约 230Hz，p50 间隔 4ms，但旧实现只保留限频窗口最后一帧，会丢相对位移。
    - 更重要的是旧实现有调度 bug：存在 pending report 时，如果之后没有新输入，主循环仍可能在 `poll(..., 500)` 中睡满 500ms 才 flush，表现为突然跳动。
    - `tools/HidInputForwarder.java` 已改为 `--mouse-pair` 模式：对 Logitech 13 字节鼠标 report 聚合 X/Y/滚轮相对增量，使用动态 poll timeout 到点 flush，并在源端醒来时 drain hidraw backlog。
    - `tools/run_logitech_g2_gadget_test.sh` 已改用 `--mouse-pair /dev/hidraw0:/dev/hidg0:4`。
    - 构建已通过：`build/hid-input-forwarder/HidInputForwarder.zip`。
    - 最新短测：`analysis/logitech-g2-gadget-test-20260503-180503/`，45 秒内无重启，结束后恢复 stock `g1` 和 ADB；Mac 侧测试期间枚举到 `046d:c54d USB Receiver`，但该窗口未捕获实际鼠标 report，仍需用户移动鼠标的交互验证。
    - 长期方案应改成 native/Rust/C 守护进程：按 gadget endpoint 可写状态和 monotonic timer 发送，不用 Java 热路径日志和非确定调度；HID++ 通道必须 transaction 化或 replay/emulate，不能再把 G HUB 请求无控制地写回真实 `/dev/hidraw2`。

44. native 方案已开始落地，库选择原则：
    - 没有一个现成库能直接完成“Android host 侧真实 Logitech receiver -> 上游 Mac/Windows 原生 Logitech receiver”的无损 USB 桥；现成库只能分层复用。
    - `libusbgx` 适合替代 shell echo 管 configfs gadget 创建/销毁，但不处理 `/dev/hidg*` report 热路径。
    - `hidapi`/`libusb` 可用于真实 Logitech receiver host 侧访问；但 `/dev/hidg*` gadget device 侧仍要走 Linux gadget/FunctionFS/f_hid。
    - `libratbag`/Solaar 可参考 Logitech HID++ 协议解析和 feature/battery 逻辑；不能直接让 G HUB 通过伪造 receiver。
    - 已新增 C++ 单进程 native bridge：`tools/native_hid_bridge.cpp`，功能覆盖 mouse13 聚合、raw keyboard forward、HID++ replay 和 `10ff8002000000` async device-present 事件。
    - 已新增构建脚本：`tools/build_native_hid_bridge.sh`，目标默认 `armeabi-v7a`，依赖 Android NDK。
    - 已把 `tools/run_logitech_g2_gadget_test.sh` 接入 `ENABLE_NATIVE_BRIDGE=1`：native bridge 可同时接管 HID++ replay 和 input forward；收集日志段为 `---native-log---`。
    - `tools/run_logitech_g2_gadget_test.sh` 现支持 `MOUSE_FORWARD_MODE`：
      - `aggregate` 默认：鼠标 13 字节 report 聚合相对位移，目标是稳定和低延迟。
      - `raw`：逐 report 原样写 `/dev/hidg0`，不主动限频，最接近 report 层无损，但复现过 500Hz+ 突发和重启风险。
      - `raw-1ms`：逐 report 原样转发但最小 1ms 间隔；仍不是 USB transaction 级原生 passthrough。
    - 当前本机没有 Android NDK，`./tools/build_native_hid_bridge.sh` 会明确报 `Android NDK not found`；C++ 源码已用本机 clang 做语法级验证，Android ARM 产物还未生成。

45. root 下“自己实现 raw Type-A 分支”的运行态验证已完成，仍不能带出 Logitech：
    - 新增脚本：`tools/force_raw_typea_branch_root.sh`。
    - 记录目录：`analysis/force-raw-typea-root-20260503-182706/`。
    - 脚本执行内容：`settings global usb_redirect_switch=2`、`mouse_keyboard_redirect_status=1`、`enableHIDGGlobal(true)`、`enableReverse(0,true)`、`enableHIDG(0,true)`、`selectHub(0)`、`setOutput(0)`、`setTypeA(0,0..3,2)`，最后直接写 `/sys/usb_hub0/typea_switch_mode=2` 和 `typea_port_switch_mode p,2` 做对齐。
    - AIDL 结果：`enableHIDGGlobal=true`、`enableReverse=true`、`enableHIDG=true`、`selectHub=true`、`setOutput=true`、四个 `setTypeA=true`；`setAuto=false` 但随后 sysfs 直写成功。
    - 执行后读回：`typea_switch_mode=2`，`typea_port_switch_mode port0=2;port1=2;port2=2;port3=2`，`getOutputPort=0`，`isReverseModeEnable(0)=1`，`isHIDGModeEnable(0)=1`，`getTypeAPortSwitchMode(0,0..3)=2`。
    - macOS 执行后仍只看到 `USB2.1 Hub`、`C3APRO`、`802.11ac NIC`、VIA Labs USB2/USB3 hub；未看到 Logitech `046d:c54d`。
    - Android 执行后 `dumpsys usb` 仍看到 Logitech `USB Receiver` 和 CHERRY `PIXIU98`。
    - 结论：可见的 Realtek raw Type-A 分支已经被完整复刻，问题不是缺 root 调用；当前板级/驱动暴露的 mux 没有把 Android xHCI 下的 Genesys Type-A hub 电气切给 Mac/Windows。

46. gadget 稳定化第一轮已经落地：
    - `tools/run_logitech_g2_gadget_test.sh` 默认保持真实 Logitech receiver 的三接口形态：mouse、keyboard/consumer、HID++ vendor；不再默认添加 CHERRY 第四接口。
    - `ENABLE_SHELL_PROXY=1` 现在会被默认阻断，必须显式 `ALLOW_UNSAFE_SHELL_PROXY=1` 才会运行已知高风险的 shell `cat` 双向代理。
    - `ENABLE_JAVA_PROXY=1` 的真实 HID++ receiver proxy 在复现 kernel panic 后也被默认阻断，必须显式 `ALLOW_UNSAFE_HIDPP_PROXY=1` 才会运行。
    - `ENABLE_NATIVE_BRIDGE=1` 且 `ENABLE_INPUT_FORWARD=1` 时，不再额外启动 Java input forwarder，避免两个进程竞争 `/dev/hidraw0 -> /dev/hidg0`。
    - 设备端脚本改为 `setsid nohup` 启动，降低 `stop adbd` 把后台 gadget 测试进程一起带掉的概率。
    - `restore()` 现在先 SIGTERM 代理进程，等待退出，超时再 SIGKILL，然后才拆 `codex_logi` 和恢复 stock `g1`，避免活跃 fd 持有 `/dev/hidg*` 时拆 gadget。
    - 低风险 descriptor-only 验证：`analysis/logitech-g2-gadget-test-20260503-184216/`。15 秒内 Mac 稳定看到 `046d:c54d USB Receiver` 三接口，结束后 `g1` 恢复为 `0x18d1:0x4ee7 C3APRO`，ADB 在线。

47. 键盘路径已从“额外接口”改成“转译进 Logitech 自带键盘接口”：
    - `tools/HidInputForwarder.java` 和 `tools/native_hid_bridge.cpp` 新增 `--keyboard8-to-logi17 source:gadget[:minIntervalMs]`。
    - CHERRY `hidraw3` 的 8 字节 boot keyboard report 会被转成 Logitech receiver interface 1 的 17 字节 report ID `0x01` 位图格式，写入 `/dev/hidg1`。
    - 这样不会创建 `hid.usb3`，Mac/G HUB 仍只看到 Logitech receiver 的原始三接口形态。
    - 如确实要回到额外接口实验，可设置 `ENABLE_EXTERNAL_KEYBOARD=1 EXTERNAL_KEYBOARD_MODE=extra-interface`，但这会偏离真实 `046d:c54d` descriptor，不作为默认稳定路线。
    - Java 构建已通过：`build/hid-input-forwarder/HidInputForwarder.zip`。C++ 源码已通过本机 clang 语法检查，但 Android native binary 仍依赖 NDK。

48. HID++ 从 replay 过渡到受控真实 receiver proxy：
    - `tools/HidReportProxy.java` 已改成非阻塞 poll + 有界 pending 队列，只代理 `/dev/hidraw2 <-> /dev/hidg2` 的 HID++ vendor 通道。
    - 这比 shell `cat` 风险低：只处理 HID++，不碰 mouse/keyboard 热路径；遇到 `/dev/hidg2` 背压会排队并等待 `POLLOUT`，不会无控制写入。
    - 受控测试：`analysis/logitech-g2-gadget-test-20260503-185103/`。30 秒内 Mac 持续枚举 `046d:c54d USB Receiver`，HID++ 请求被真实 receiver 响应，`g1` 和 ADB 均恢复。
    - 但后续复测 `analysis/logitech-g2-gadget-test-20260503-185446/` 后设备重启，读回 `/proc/uptime` 约 99 秒且 `sys.boot.reason=kernel_panic`；该轮设备日志只保留到关闭 ADB 前，`/sys/fs/pstore` 为空，没有 panic 栈。
    - 结论：真实 receiver HID++ proxy 虽然比 shell `cat` 更可控，但仍不能作为默认稳定路径；默认应回退到 descriptor-only 或 replay/仿真，继续做更小步的单变量验证。
    - replay 测试 `analysis/logitech-g2-gadget-test-20260503-184628/` 证明基础握手可用，但 G HUB 后续会发出 replay 未覆盖的 feature 查询；因此 replay 只适合作兜底。真实 HID++ proxy 要继续前必须拆成更小单变量测试，先不要和 input forward/键盘转译一起跑。

49. 为什么 TV 原生 KVM 稳定，以及 gadget 路线应参考什么：
    - 原生 KVM 不是 raw USB passthrough；真实 Logitech 和 CHERRY 继续终止在 Android xHCI/Genesys hub 侧。
    - 上游主机看到的是 TCL/Realtek 固定 composite gadget 和 `rtk_hid`/`rtk_composite` 事件通道，不是动态伪造的 Logitech receiver。
    - 稳定性来自固定 topology、固定 gadget、vendor 内核路径和高层 HID 事件输出；它避免频繁解绑/重绑 UDC，也避免 userspace 无背压双向转发。
    - 对我们有用的参考是：让 Android 继续持有真实 receiver；上游固定枚举一个 receiver 形态；数据面用受控 daemon 管 report、背压、事务和 watchdog；控制面只做可回滚的一次性 gadget 切换。
    - 对我们没法直接复用的是 `rtk_hid` 动态 function：实测 generic `hid.usb*` 可创建，但 `rtk_hid.LogiProbe` 创建失败，说明 vendor 私有稳定 function 不能直接拿来生成 Logitech descriptor。

50. `codex_logi` 第二 gadget 路线应停止作为主线：
    - `codex_logi` 能让 Mac/G HUB 识别 Logitech，但连续测试中出现过多次 `kernel_panic,oops:_fatal_exception`。
    - 最新一次 reboot 发生在日志只落到 `test begin/run_id`、Mac 侧 `C3APRO` 消失但未出现 Logitech 的阶段，说明问题更接近 UDC/第二 gadget 抢占和早期 teardown/rebind，不是键盘/鼠标 report 逻辑本身。
    - `tools/run_logitech_g2_gadget_test.sh` 已加 stage sync 和 HID++ real fallback，但后续不要优先继续跑它，除非只是复查旧路线。

51. `g1` in-place 路线已成为当前稳定主线：
    - 新脚本：`tools/run_logitech_g1_inplace_test.sh`。
    - 它保存 stock `/config/usb_gadget/g1`，解绑同一个 `g1`，把 `g1` 临时改成 Logitech `046d:c54d` 三接口，再恢复；不再新建第二个 gadget 抢同一个 UDC。
    - 短测 `analysis/logitech-g1-inplace-test-20260503-212119/`：G HUB 在线，DPI/HITS 页面可展开，HID++ unknown 请求通过 `/dev/hidraw2` real fallback，结束恢复 C3APRO，未重启。
    - 鼠标短测 `analysis/logitech-g1-inplace-test-20260503-212238/`：`/dev/hidraw0 -> /dev/hidg0` 以 `--mouse-pair ...:4` 聚合转发，G HUB 在线，结束恢复，未重启。
    - 键盘短测 `analysis/logitech-g1-inplace-test-20260503-212403/`：`/dev/hidraw3 -> /dev/hidg1` 通过 `--keyboard8-to-logi17` 转译，实际键盘 report 写入，结束恢复，未重启。
    - 组合短测 `analysis/logitech-g1-inplace-test-20260503-212533/`：G HUB + HID++ real fallback + mouse aggregate + keyboard translate 同时运行 45 秒，real HID++ 交易 135 个、鼠标 report 80 个、键盘 report 12 个、无 input backpressure、未重启。

52. 当前 active 状态：
    - 已用 `RESTORE_AFTER_TEST=0` 启动 `tools/run_logitech_g1_inplace_test.sh`，目录 `analysis/logitech-g1-inplace-test-20260503-212752/`。
    - macOS 当前枚举到 `046d:c54d USB Receiver` 的 mouse、keyboard 和 HID++ vendor 三个接口，G HUB 显示 `PRO X2 SUPERSTRIKE`、84% 电量、`LIGHTSPEED`。
    - USB ADB 当前为空是预期，因为 `g1` 已常驻成 Logitech receiver；重启显示器会回到 stock `C3APRO`，因为这是 configfs 运行态修改，不写分区。
    - 这条路线理论上更适合最终 KVM：显示器 Android 继续持有真实 receiver，上游 Mac/Windows 看到同一个 Logitech 形态的 `g1`；切换输入源时应由硬件上游切换让同一个 `g1` 重新枚举到目标主机。
    - 用户随后切换到 DP 输出，反馈“也很稳定”，说明 DP/USB-B 上游路径同样能识别并使用当前 `g1` Logitech receiver 形态。

53. 持久化脚本已落地但尚未安装：
    - 安装脚本：`tools/install_logitech_g1_service.sh`，用于在 ADB 可用时把 `g1` Logitech 常驻服务安装到 Magisk `/data/adb/service.d/99-codex-logitech-g1.sh`。
    - 恢复脚本：`tools/restore_logitech_g1_stock.sh`，用于在 ADB 可用时调用设备侧 restore，禁用服务并恢复 stock `C3APRO` gadget。
    - 当前 active 状态下 USB ADB 为空是预期，所以本轮只完成本地脚本和语法验证，未实际安装 Magisk service。
    - `bash -n tools/install_logitech_g1_service.sh` 和 `bash -n tools/restore_logitech_g1_stock.sh` 已通过。

54. 2026-05-03 21:37 左右出现一次“打开 KVM/重新打开 ADB 后 TV 崩溃重启”：
    - 采集目录：`analysis/tv-crash-logs-20260503-213820/`。
    - 重启后 `ro.boot.bootreason=kernel_panic,bug`、`sys.boot.reason=kernel_panic`、`sys.boot.reason.last=kernel_panic`。
    - `/sys/fs/pstore` 为空，没有保留 pre-crash kernel panic 栈；当前 dmesg/logcat 只能看到 reboot 后证据。
    - reboot 后 `g1` 已恢复 stock：`idVendor=0x18d1`、`idProduct=0x4ee7`、product `C3APRO`、UDC `18090000.dwc2`。
    - reboot 后约 50 秒 ADB 重建时，vendor/system init 脚本会对 `/config/usb_gadget/g1` 执行拆链、解绑、重绑：`init.rtd2885p.usb.rc` 和 `init.usb.configfs.rc` 有 `rm .../Mouse2`、`write .../UDC none`、`rm .../f1/f2/f3`、重启 `adbd` 等动作。
    - 推断：在 `g1` 被我们常驻改成 Logitech 时重新打开 ADB/KVM，容易触发 vendor init USB configfs 管理逻辑和自定义 `g1` 状态竞争；这可能是 kernel panic 的触发条件，但本次缺少 pstore 栈，不能定成唯一根因。
    - tombstone 中最新 native crash 主要是 `com.android.bluetooth` 启动 HciHalHidl 失败，时间早于本次 21:37 reboot，不作为 KVM/USB 直接根因。

55. 已安装独立 crash logger 和 Logitech g1 持久化服务：
    - crash logger 服务：`/data/adb/service.d/98-codex-crash-logger.sh`，本地安装器 `tools/install_tv_crash_logger.sh`。
    - crash logger 当前目录：`/data/adb/codex-crash-logger/current`，会持续保存 `logcat`、`dmesg-current.txt`、`current-summary.txt`、boot snapshot、少量 tombstone/anr/pstore。
    - crash logger 空间策略：`logcat` 每个文件 1MB、最多 4 个；boot snapshot 最多 8 个并按 7 天清理；`service.log` 超过 1MB 截尾到 256KB。
    - Logitech g1 常驻服务：`/data/adb/service.d/99-codex-logitech-g1.sh`，本地安装器 `tools/install_logitech_g1_service.sh`。
    - Logitech g1 服务已加入自身日志清理：`service.log`、`hidpp.log`、`input.log` 单文件超过 2MB 会截尾到 512KB。
    - 当前安装只把服务放入 Magisk `service.d`；不会在安装瞬间抢占当前 USB ADB。下次 reboot 后 `99-codex-logitech-g1.sh` 会自动尝试把 stock `g1` 切成 Logitech `046d:c54d`。
    - 恢复/禁用 Logitech 常驻服务仍用 `tools/restore_logitech_g1_stock.sh` 或设备侧 `/data/adb/codex-logitech-g1/restore-logitech-g1-stock.sh`。
    - 2026-05-03 后续实测确认：TV 的 KVM/Logitech gadget 模式和“USB 调试/ADB”不能同时开启；两者都会抢 `/config/usb_gadget/g1`/UDC。KVM active 时再开启 USB 调试，或关闭 KVM 后立即开启 USB 调试，都可能触发 vendor init USB configfs 重配并导致 kernel panic。
    - 结论：最终稳定使用时必须把 `USB 调试/ADB` 和 Logitech/KVM 模式做互斥。需要调试时先恢复 stock `C3APRO`，不要在 Logitech/KVM active 状态下开 USB 调试。
    - 已把本地 `tools/install_logitech_g1_service.sh` 改成互斥保护版：activate 前关闭 `adb_enabled`/`adb_wifi_enabled`/`sys.usb.config adb` 并 `stop adbd`；active 后有 guard 监控并关闭被重新拉起的 ADB。这个版本尚需在 ADB 恢复后重装到设备侧。
    - 因当前无 ADB 时无法执行恢复脚本，已生成 Magisk U 盘恢复包：`build/rescue/codex-logitech-g1-rescue.zip`，并已复制到 `/Volumes/ESD-USB/codex-logitech-g1-rescue.zip`。在 TV 上用 Magisk App 安装该 zip 后重启，会删除 `/data/adb/service.d/99-codex-logitech-g1.sh` 并写 `/data/adb/codex-logitech-g1/disabled`，从而恢复 USB 调试入口。
    - 如果 Magisk App 无法安装恢复包，最后兜底是进 recovery 执行 wipe data/factory reset；这会清掉 `/data/adb/service.d`，但属于破坏性恢复，只在无其它入口时使用。

56. TV 预装应用处理策略：
    - 审计目录：`analysis/tv-app-audit-20260503-214624/`。
    - `com.tcl.ffeducation` 已确认应用标签是 `雷咚咚少儿` / `LeiDongDong`。当前没有整包禁用或删除，只限制 appops：`RUN_IN_BACKGROUND`、`RUN_ANY_IN_BACKGROUND`、`START_FOREGROUND`、`WAKE_LOCK`、`SYSTEM_ALERT_WINDOW` 均为 `ignore`，并已 `force-stop`。
    - 用户明确同意关闭 `天气预报`、`有线频道`、`消息盒子` 后，已对以下包做同样后台限制并 `force-stop`：`com.tcl.common.weather`、`com.tcl.tliveplay`、`com.tcl.c2dm.client`。
    - 已精确禁用启动/后台接收器组件，不禁用整包：
      - `com.tcl.common.weather/com.tcl.common.weather.receiver.MyBroadCastReceiver`
      - `com.tcl.tliveplay/androidx.work.impl.background.systemalarm.RescheduleReceiver`
      - `com.tcl.c2dm.client/com.tcl.c2dm.client.receiver.StartServiceReceiver`
    - 当前 `pm list packages -d` 为空，说明没有整包 disabled；系统设置、桌面、应用商店、VOD、多屏互动、输入法、升级、用户中心、Realtek/TCL 核心界面包均未禁用。
    - 背景限制脚本：`tools/restrict_tv_package_background.sh`；启动组件脚本：`tools/disable_tv_startup_components.sh`。恢复启动组件用 `tools/disable_tv_startup_components.sh --reset`，恢复 appops 用 `tools/restrict_tv_package_background.sh --reset <package>`。

57. 2026-05-03 22:20 已补上 Android 本机控制时的输入转发 gate：
    - bug 现象：控制 Android/TV 端时，真实键鼠事件仍被 `HidInputForwarder` 从 `/dev/hidraw*` 转发到 `/dev/hidg*`，导致 Mac/Windows 同步被控制。
    - 根因：当前 Logitech g1 gadget 路线让 Android host 继续持有真实 receiver；Android 本机输入和上游 gadget 转发是并行路径，旧 forwarder 无条件写上游主机。
    - `tools/HidInputForwarder.java` 新增 `--gate-file` 和 `--gate-check-ms`：gate 值为 `0/off/false/android/tv/local` 时，只 drain 输入并丢弃，不写 `/dev/hidg*`；切到禁用瞬间会发一次 release report，降低主机端卡键/卡鼠标按钮风险。
    - Logitech g1 持久化服务已接入 gate 文件：`/data/adb/codex-logitech-g1/input_forward_enabled`。默认不存在时创建为 `1`，保持主机转发；写 `0` 即进入 Android 本机控制模式。
    - `tools/run_logitech_g1_inplace_test.sh` 也已接入测试 gate，默认测试文件为 `/data/local/tmp/codex_input_forward_enabled`。
    - 本地验证：`./tools/build_hid_input_forwarder.sh` 已通过，产物 `build/hid-input-forwarder/HidInputForwarder.zip`；相关 shell 脚本 `bash -n` 通过。
    - 因当前 ADB 不在线，带 gate 的 Magisk 服务尚未重新安装到设备；需要先恢复 ADB 后再运行 `tools/install_logitech_g1_service.sh`。

58. 无 ADB 场景的 U 盘 APK 已构建：
    - APK 源码：`tools/rescue-apk/`，构建脚本：`tools/build_usb_rescue_apk.sh`。
    - 产物：`build/usb-rescue-apk/CodexUsbRescue.apk`，已复制到 U 盘 `/Volumes/ESD-USB/CodexUsbRescue.apk`。
    - APK 功能：
      - `安卓模式：停止转发`：root 写 `/data/adb/codex-logitech-g1/input_forward_enabled=0`。
      - `主机模式：转发给 Mac/Windows`：root 写 `/data/adb/codex-logitech-g1/input_forward_enabled=1`。
      - `安装/更新 Logitech 服务`：从 APK assets 写入新版 `99-codex-logitech-g1.sh`、`HidInputForwarder.zip`、`HidppReplayEmulator.zip`、descriptor bin 和 replay TSV 到 `/data/adb/codex-logitech-g1`/`/data/adb/service.d`，重启后生效。
      - `执行恢复并禁用服务`：删除 `/data/adb/service.d/99-codex-logitech-g1.sh`，写 disabled 标记，停止 adbd/USB 调试配置，供重启后恢复 stock USB/ADB 入口。
    - 这个 APK 需要 TV 侧能安装普通 APK，并在首次执行时允许 Magisk root 授权；它不是 Magisk 模块 zip。当前 APK 内已打入新版服务 payload，适合 ADB 不在线时更新 gate 版本。

59. 2026-05-03 22:45 bootloop 已止血并修复为安全启动模型：
    - 现象：用户反馈“一开机就重启”。ADB 短暂上线后，已立即禁用 `/data/adb/service.d/99-codex-logitech-g1.sh`，杀掉残留代理；设备恢复为 stock `g1`：`0x18d1:0x4ee7 C3APRO`，`UDC=18090000.dwc2`，`sys.usb.config/state=adb`。
    - 证据：boot reason 为 `watchdog,TVservice`；`/data/adb/codex-logitech-g1/service.log` 中旧版 `adb conflict guard` 在 22:40-22:41 每秒检测 `adb_enabled=1` 并调用 settings，持续出现 `Failed transaction (2147483646)`，随后 restore。判断 bootloop 主要由开机阶段 USB/KVM 服务与 TVservice/settings/adbd 竞争触发。
    - 修复：`tools/install_logitech_g1_service.sh` 生成的新服务默认不自启：
      - 安装后保留 `/data/adb/codex-logitech-g1/disabled`。
      - 只有存在 `/data/adb/codex-logitech-g1/enable_autostart` 且无 disabled 时，开机 `start` 才会自动 activate；默认不存在该 marker。
      - `adb conflict guard` 默认不启动；只有显式创建 `/data/adb/codex-logitech-g1/enable_adb_guard` 才运行，正常不要启用。
      - 新增 `force-start` 模式，用于系统启动稳定后由 APK/ADB 手动进入 Logitech 主机模式。
    - 已通过 ADB 安装安全版服务和新版 `CodexUsbRescue` APK：`pm path com.codex.logitechrescue` 正常，`lastUpdateTime=2026-05-03 22:48:18`。
    - 受控重启验证通过：重启后 ADB 在约 24 秒上线；`/data/adb/service.d` 中存在安全版 `99-codex-logitech-g1.sh`，但日志只新增 `disabled; exit`；g1 仍是 `0x18d1:0x4ee7 C3APRO`，configs 只有 `ffs.adb`，未再开机循环。
    - 新版 APK 按钮语义：
      - `安装/更新 Logitech 服务`：只安装 payload，默认 disabled，不自启。
      - `启动 Logitech 主机模式`：手动执行 `sh /data/adb/service.d/99-codex-logitech-g1.sh force-start`；会断开 USB ADB，让 Mac/Windows 枚举 Logitech。
      - `恢复 Stock USB/ADB`：执行 restore 并触摸 disabled，恢复调试入口。
      - `安卓模式/主机模式`：只切换 input forward gate，不改 USB gadget。

60. 2026-05-03 22:56 已改成延迟自启，并完成重启验证：
    - 用户反馈每次手动点 `启动 Logitech 主机模式` 影响日常使用，因此改为延迟自启，而不是回到旧的 boot 早期抢 USB。
    - 新服务开机默认执行 `autostart_delay_then_activate()`：
      - 需要 `/data/adb/codex-logitech-g1/enable_autostart` 存在。
      - 如果 `/data/adb/codex-logitech-g1/disabled` 存在则直接退出。
      - 读取 `/data/adb/codex-logitech-g1/autostart_delay_seconds`，默认 90 秒，限制在 30-300 秒。
      - 延迟后再次检查 disabled，然后用 `FORCE_START=1` 调用 activate。
      - `enable_adb_guard` 仍默认不存在，不启动 ADB guard。
    - 安装器 `tools/install_logitech_g1_service.sh` 现在默认安装后启用延迟自启：移除 disabled、创建 `enable_autostart`、写 `autostart_delay_seconds=90`、不创建 `enable_adb_guard`。
    - APK 的 `安装/更新 Logitech 服务` 同步上述语义；`恢复 Stock USB/ADB` 会触摸 disabled 并删除 `enable_autostart`，用于进入调试/恢复模式。
    - 已通过 ADB 安装新版服务和新版 `CodexUsbRescue.apk`。
    - 重启验证目录：`analysis/delayed-autostart-20260503-225629/`。
      - 22:56:33-22:56:36：开机早期先从 NONE 进入 ADB，说明无 bootloop。
      - 22:56:36 到 22:58:05：ADB 持续在线，等待 90 秒延迟。
      - 22:58:08：ADB 断开，Mac 侧出现 Logitech `046d:c54d USB Receiver`。
    - 稳定采样目录：`analysis/delayed-autostart-stability-20260503-225817/`，22:58:17-22:59:01 连续 15 次、约 45 秒均为 `LOGITECH_PRESENT`。
    - 当前推荐日常语义：正常开机自动进入 Logitech 主机模式；需要 ADB/调试时用 APK 点 `恢复 Stock USB/ADB`，这会关闭下次自启，调试完成后点 `安装/更新 Logitech 服务` 或手动恢复 autostart。

61. 2026-05-04 路径 1：继续静态逆向未暴露的板级 mux/GPIO/MCU 控制，只读验证结果：
    - 本轮只做“路径 1”，没有做“路径 2”的厂商 system app/vendor service 替换或修改。
    - `librtk_tvhal.so` 不是本项目实现的 native，而是设备 `/vendor/lib` 里的 Realtek 原厂 HAL；其中确实存在隐藏类 `tvhal::McuHalUsbSwitch`。
    - 关键调用链：
      - `android::SourceClient::{Set,Get}UsbCAltMode()` / `{Set,Get}UsbHubMode()` 在 `librtk_tvsystem.so`。
      - `android::TvService::Source::{Set,Get}UsbCAltMode()` / `{Set,Get}UsbHubMode()` 在 `librtk_tvservice.so`。
      - `CSystemControl::SetUsbCAltMode()` / `SetUsbHubMode()` 在 `librtk_tvapi.so`，先写 `TvDatabase`，再调用 `McuHalMgr`。
      - `McuHalMgr` 通过 `this + 28` 的 `McuHalUsbSwitch*` 调到底层；如果该指针为空，setter 直接返回 `0`，不会触发 GPIO/EMCU。
    - `McuHalUsbSwitch` 构造时使用 MCU type `7`，对应字符串 `USB_SWITCH`；当前 `/mnt/vendor/tvconfigs/mcu` 和 `/mnt/vendor/tvdata/mcu` 只发现 HDMI switch、光感、R32U91 等 XML，没有 `MCU_USB_SWITCH*.xml` 或 USB switch 配置。
    - `clienttest` 是原厂自带 native 测试入口，TvSource 菜单中存在：
      - `093.SetUsbCAltMode`
      - `094.GetUsbCAltMode`
      - `095.SetUsbHubMode`
      - `096.GetUsbHubMode`
      本轮只执行了 getter，未执行 setter。
    - getter 当前结果：
      - `GetUsbCAltMode` -> `DP4LANE_USB2`，枚举值 `0`。
      - `GetUsbHubMode` -> `SOC_AND_EXTERNAL_DEVICE`，枚举值 `0`。
      - `USBC_ALT_MODE` 枚举静态映射：`0=DP4LANE_USB2`、`1=DP2LANE_USB3`。
      - `USB_HUB_MODE` 枚举静态映射：`0=SOC_AND_EXTERNAL_DEVICE`、`1=EXTERNAL_DEVICE`、`2=SOC`。
    - `McuHalUsbSwitch` 的直接 GPIO 路径不是之前 public raw Type-A sysfs 分支：
      - `SetUsbCAltModeGpio()` 使用 `PIN_U2_SW_EN2`；mode `0` 写 `1`，mode `1` 写 `0`。
      - `SetUsbHubModeGpio()` 使用 `PIN_U2_SW_SEL2`；mode `0` 写 `0`，mode `1` 写 `1`。
      - 旁支字符串中还有 `PIN_USB3_0_SWITCH_1/2`，但本轮直接反汇编没有看到它们落在 `SetUsbCAltModeGpio()` / `SetUsbHubModeGpio()` 的主调用路径。
    - 新增只读 GPIO probe `tools/gpio_read_probe.c`，仅 `dlopen("librtk_hal_gpio.so")` 并调用 `RHAL_GPIO_GetPortOutput/Input/GetGPIOList`，不写 GPIO。
    - root 下枚举当前 PCB GPIO 表只有 32 个 pin，USB/Type-C 相关项包括：
      - `PIN_USB_5V_EN`
      - `PIN_TYPCC_SW`
      - `PIN_VCONN_SW1`
      - `PIN_VCONN_SW2`
      - `PIN_TYPEC_PD_STOP`
      - `PIN_DP_HOT_PLUG`
      - `PIN_DP_SINK_ASS_P`
      - `PIN_DP_SINK_ASS_N`
    - 当前 PCB GPIO 表里不存在 `PIN_U2_SW_EN2`、`PIN_U2_SW_SEL2`、`PIN_U2_SW_EN`、`PIN_U2_SW_SEL`、`PIN_SWITCH_USB_HUB`、`PIN_USB3_0_SWITCH_1`、`PIN_USB3_0_SWITCH_2`；root 读取这些候选 pin 的 output/input 全部返回 `-1`。
    - 实际存在的 Type-C 相关 pin 当前只读值：
      - `PIN_TYPCC_SW output=0 input=0`
      - `PIN_USB_5V_EN output=1 input=1`
      - `PIN_VCONN_SW1 output=0 input=0`
      - `PIN_VCONN_SW2 output=0 input=0`
      - `PIN_TYPEC_PD_STOP output=0 input=0`
      - `PIN_DP_HOT_PLUG output=1 input=1`
    - `/sys/devices/platform/rtk_switch_gpio` 存在，但只暴露标准 platform device 属性；device-tree 节点只有 `compatible=realtek, rtk-switch_gpio` 和 `name=rtk_switch_gpio`，没有额外 USB mux GPIO 属性。
    - `/sys/devices/virtual/misc/venus_gpio/usb` 只显示 `USB_5V_EN` 一个 USB GPIO，当前 `[OUT] Value:1`。
    - `/sys/usb_hub0` 仍是已知 public raw Type-A 分支，当前 native 状态为 `typea_port_switch_mode port0..3=0`、`select_hub=0`、`force_upstream_port_only=0`。
    - 已定向搜索官方 V043、低版本 V027/V029 的 tvconfigs strings 和当前 MCU XML，未发现 `USB_SWITCH`、`MCU_USB`、`PIN_U2_SW_EN2`、`PIN_U2_SW_SEL2`、`PIN_USB3_0_SWITCH*`、`UsbHubMode` 或 `UsbCAltMode` 配置项。
    - 结论：`McuHalUsbSwitch` 是原厂通用库里的高价值隐藏路径，但当前 27C3APRO 板级配置没有启用 `USB_SWITCH`，PCB GPIO 表也没有它要写的 U2/USB3 switch pin；因此它目前不能直接作为 raw Logitech passthrough 落地点。继续路径 1 时，应重点找是否存在工程配置/隐藏 project 能把这些 pin 加入 PCB 表，而不是直接写 GPIO。

62. 2026-05-04 路径 1 补充：PCB config、rtkconfigs、device-tree、USB HAL 只读复核：
    - 两个子 agent 结论一致：当前 V027/V029/V043、allprojects dump、MCU XML、已拉取 vendor/native 样本中，未发现能启用 `USB_SWITCH`、`UsbHubMode`、`UsbCAltMode`、`PIN_U2_SW_*` 或 `PIN_USB3_0_SWITCH*` 的工程配置；原厂 HAL 能力存在，但当前板级配置没有实例化。
    - 当前 model ini 的 `[BOARD] PcbPath = "/tvconfigs/pcb/dias_pcb_PID21.config"`，但该 PCB config 不是 GPIO enum 表；它只提供 `TYPEC_PD_MAX`、`KEYPAD_TABLE_NUM`、Type-C PMIC 等宏。
    - `vendor.realtek.rtkconfigs.IRtkProjectConfigs` 的 `getPcbConfigValue(String)` 是真实 AIDL 方法，transaction code 为 `55`；`tools/RtkConfigsRawProbe.java` 新增只读 `pcb <key...>` 子命令并已重建。
    - 设备只读验证结果：
      - `getPcbConfigValue(KEYPAD_TABLE_NUM)` 返回 `true:5`。
      - `getPcbConfigValue(PIN_TYPCC_SW)`、`PIN_USB_5V_EN`、`USB_CONNECTOR_MAP`、`PIN_U2_SW_EN2`、`PIN_U2_SW_SEL2`、`PIN_USB3_0_SWITCH_1/2` 都返回 `true:` 空值。
      - 结论：这个 AIDL 读取的是 PCB config 宏，不是 `/sys/realtek_boards/pcb_enum` GPIO 表，不能用来注入或读取隐藏 mux pin。
    - 已通过 `getTvFile()` 只读导出 `/mnt/vendor/tvconfigs/pcb/*.config`：
      - `dias_hk_pcb.config`、`dias_hk_rtd2885pid_pcb.config`、`dias_pcb.config`、`dias_pcb_PID21.config`、`dias_tpv_pcb.config`、`pcb.config`。
      - 这些文件没有 `PIN_U2_SW*`、`PIN_USB3_0_SWITCH*`、`GEN_GPIOS`、`USB_SWITCH` 或 `USB_CONNECTOR_MAP`。
    - `/sys/realtek_boards/pcb_enum` 只读确认：
      - `PIN_TYPCC_SW=0x16603`。
      - `USB_CONNECTOR_MAP=0x6290905`。
      - `PIN_U2_SW_EN2` 和 `PIN_USB3_0_SWITCH_1` 没有 sysfs 节点。
    - `/sys/firmware/devicetree/base` 只读字符串搜索未发现 `PIN_U2_SW_EN2`、`PIN_U2_SW_SEL2`、`PIN_USB3_0_SWITCH_1/2`、`PIN_TYPCC_SW`、`PIN_USB_5V_EN`、`USB_CONNECTOR_MAP` 或 `INPUT_USB` 字符串，说明当前运行态 device-tree 也没有以这些名字直接声明 mux pin。
    - `librtk_hal_usb.so` 只实现 public raw Type-A sysfs wrapper：
      - `RHAL_USB_SET_TYPEA_SWITCH_MODE` 写 `/sys/usb_hub0/typea_switch_mode` 或 `/sys/usb_hub1/typea_switch_mode`。
      - `RHAL_USB_SET_TYPEA_PORT_SWITCH_MODE` 以 `%u,%u` 写 `/sys/usb_hub0/typea_port_switch_mode` 或 `/sys/usb_hub1/typea_port_switch_mode`。
      - `RHAL_USB_Typec_Select_Hub` 写 `/sys/usb_hub0/select_hub`。
      - 该库不解析 `USB_CONNECTOR_MAP`，也没有额外板级 GPIO/MCU mux 控制。
    - 结论：当前材料下，“自己实现 raw Type-A 分支”只能复刻已证伪的 `/sys/usb_hub0` 写法，不能让 Logitech receiver 从 Android host 原生迁移到 Mac/Windows host。除非拿到包含这些 pin/MCU 配置的工程包、替换 kernel/dtb/board config，或发现新的物理 mux 控制器入口，否则 raw passthrough 路径暂时没有可安全落地点。

## 重要产物

- 原始 APK：`pulled_apks/com.realtek.tv.apk`。
- 原始备份：`backups/rtk-livetv-20260502-044418/com.realtek.tv.apk`。
- 多屏互动 APK：`pulled_apks/nScreen_srv/nScreen_srv.apk`，反编译目录 `analysis/nscreen-smali/`。
- 原始 smali：`analysis/rtklivetv-smali-original/`。
- 已 patch smali：`analysis/rtklivetv-smali/`。
- 已构建 debug 签名 patch APK：`build/rtklivetv-patched/RtkLiveTv-kvm-raw-debugsigned.apk`。
- root 后可用的保守配置脚本：`tools/apply_raw_usb_passthrough.sh`。
- TypeC HAL wrapper：`analysis/jadx-framework/sources/com/realtek/system/TypeCControl.java`。
- TypeC AIDL：`analysis/jadx-framework/sources/vendor/realtek/aidl/typec/IRtkTypeCManager.java`。
- TypeC raw AIDL probe：`tools/RtkTypecRawProbe.java`，构建产物 `build/rtk-typec-raw-probe/RtkTypecRawProbe.zip`。
- 运行时配置 probe：`tools/RtkConfigProbe.java`。
- raw rtkconfigs probe：`tools/RtkConfigsRawProbe.java`，已新增只读 `pcb` 子命令；构建产物 `build/rtk-configs-raw-probe/RtkConfigsRawProbe.zip`。
- raw tv/factory probe：`tools/RtkTvRawProbe.java`，构建产物 `build/rtk-tvraw-probe/RtkTvRawProbe.zip`。
- TypeC mux 候选验证脚本：`tools/probe_typec_mux_candidates.sh`。
- root USB mux 只读采集脚本：`tools/collect_root_mux_readonly.sh`。
- root raw Type-A 运行态复刻脚本：`tools/force_raw_typea_branch_root.sh`。
- Logitech 独立 gadget 测试脚本：`tools/run_logitech_g2_gadget_test.sh`，默认 descriptor-only；高风险 shell 双向代理需要同时设置 `ENABLE_SHELL_PROXY=1 ALLOW_UNSAFE_SHELL_PROXY=1`，真实 HID++ proxy 需要同时设置 `ENABLE_JAVA_PROXY=1 ALLOW_UNSAFE_HIDPP_PROXY=1`。
- Logitech g1 in-place 稳定主线脚本：`tools/run_logitech_g1_inplace_test.sh`；当前推荐命令是 `ENABLE_HIDPP_REPLAY=1 ENABLE_HIDPP_REAL_FALLBACK=1 ENABLE_INPUT_FORWARD=1 MOUSE_FORWARD_MODE=aggregate ENABLE_EXTERNAL_KEYBOARD=1 EXTERNAL_KEYBOARD_MODE=translate RESTORE_AFTER_TEST=0 ./tools/run_logitech_g1_inplace_test.sh 0`。
- Logitech g1 Magisk 持久化安装器：`tools/install_logitech_g1_service.sh`；恢复入口：`tools/restore_logitech_g1_stock.sh`。
- Logitech g1 Magisk U 盘恢复包构建脚本：`tools/build_logitech_g1_rescue_zip.sh`，包源目录：`tools/magisk-rescue-logitech-g1/`，当前产物：`build/rescue/codex-logitech-g1-rescue.zip`。
- Logitech g1 U 盘控制/恢复 APK：`tools/rescue-apk/`，当前产物 `build/usb-rescue-apk/CodexUsbRescue.apk`，U 盘副本 `/Volumes/ESD-USB/CodexUsbRescue.apk`。
- TV crash logger 安装器：`tools/install_tv_crash_logger.sh`；手动采集脚本：`tools/collect_tv_crash_logs.sh`。
- TV 应用审计脚本：`tools/audit_tv_apps.sh`；后台限制脚本：`tools/restrict_tv_package_background.sh`；启动组件禁用脚本：`tools/disable_tv_startup_components.sh`。
- Java HID report 代理：`tools/HidReportProxy.java`，构建脚本 `tools/build_hid_report_proxy.sh`，产物 `build/hid-report-proxy/HidReportProxy.zip`。
- Java 输入转发/键盘转译：`tools/HidInputForwarder.java`，构建脚本 `tools/build_hid_input_forwarder.sh`，产物 `build/hid-input-forwarder/HidInputForwarder.zip`。
- C++ native bridge 草案：`tools/native_hid_bridge.cpp`，构建脚本 `tools/build_native_hid_bridge.sh`；当前缺 Android NDK，只有语法级验证通过。
- tclagent bridge：`tools/tclagentbridge/TclAgentBridgeReceiver.java`。
- 原厂 TV mux/native 逆向样本：`analysis/vendor-tv-mux-libs-20260504-024534/device_tmp_copy/`。
- 原厂 MCU 配置样本：`analysis/mcu-configs-20260504-025401/device_tmp_copy/`。
- 原厂 GPIO/MCU/TypeC 库样本：`analysis/vendor-gpio-mcu-libs-20260504-025905/device_tmp_copy/`。
- 原厂 native 入口样本：`analysis/vendor-bin-entrypoints-20260504-readonly/device_tmp_copy/`。
- 原厂 PCB/config 库样本：`analysis/vendor-pcb-config-libs-20260504/device_tmp_copy/`。
- rtkconfigs PCB AIDL 只读验证：`analysis/rtkconfigs-pcb-probe-20260504-0323/`。
- 设备 PCB config 只读导出：`analysis/pcb-config-device-20260504-0330/decoded/`。
- device-tree/sysfs PCB 只读验证：`analysis/device-tree-pcb-readonly-20260504-0335/`。
- 只读 GPIO 枚举/读值 probe：`tools/gpio_read_probe.c`，构建产物 `build/gpio_read_probe_armv7`。
- 输入层关键类：`analysis/jadx-mousekey/sources/com/realtek/mousekeyintercept/manager/WiredHidManager.java`。
- 输入层服务：`analysis/jadx-mousekey/sources/com/realtek/mousekeyintercept/RtkMouseKeyInterceptService.java`。

## 下一步主线

1. 继续找不刷机落地点：
   - 检查 factory/settings/systemservice/tclagent 等 system 或 vendor UID 应用是否有可调用入口。
   - 重点找能调用 `TypeCControl.setTypeAPortSwitchMode()`、写 `InternalSwitchUsbPort`、reload project config、设置 vendor property 的路径。
   - 只做只读分析和可逆 probe，不先写系统分区。
   - 目前更值得继续追的是“有没有能在 `com.realtek.tv` 进程内动态注入/反射 TypeCControl 的路径”，而不是 HID agent。

2. 继续验证官方/工程配置路线：
   - 搜索更多官方包、工程包、隐藏配置、project id 分支。
   - 重点关键词：`InternalSwitchUsbPort`、`usb_redirect_switch`、`setTypeAPortSwitchMode`、`enableReverseMode`、`selectHub`。
   - 继续找是否存在不依赖 remount 的 overlay、impdata、settings/property 或工程服务动态覆盖路径。
   - 当前优先级最高的是 `tvfactory` 的 `Upgrade Model` 证据链；需要确认是否存在工程模式、factory property、临时 unlock 窗口或 vendor 权限路径能让它真正写入 tvconfigs。

3. 继续追输入层和 HID agent：
   - 检查 `com.realtek.mousekeyintercept`、`com.realtek.hid.agent` 是否只是 Android 本地输入监听、蓝牙 HID 或软件注入。
   - 重点确认它们是否出现 `TypeCControl`、`setTypeAPortSwitchMode`、`UsbManager`、`HIDG`、`uhid` 或原生 USB descriptor/passthrough 逻辑。
   - 如果只是监听 Logitech HID++ 或注入键鼠事件，它不能让 G HUB 原生识别 receiver。

4. 如果拿到 root 或 vendor 写权限：
   - 先备份当前 model ini。
   - 尝试写入 `InternalSwitchUsbPort` 并设置 `usb_redirect_switch=2`。
   - 通过切换 Type-C/DP 后看 Mac/Windows 是否枚举到 Logitech receiver。
   - 若配置法不够，再考虑替换/注入 `com.realtek.tv` patch。

4a. 当前已拿到 unlocked bootloader 和 Magisk root：
    - `adb root` 仍不可用，但可用 `/debug_ramdisk/magisk su -c` 执行 root 命令。
    - shell direct `app_process` 会被 kill；root `app_process` 可调 TypeC AIDL。
    - 已确认 stock raw Type-A 分支和 root AIDL/sysfs 复刻都能把 hub0 typeA port mode 设为 `2`，但 Logitech 仍没有 raw passthrough 到 Mac。
    - 后续不要再重复 `typea_port_switch_mode=2` 本身；若继续 raw 方向，只剩工程配置/隐藏 project 是否能启用 `USB_SWITCH` 或新增 PCB GPIO 表项，以及内核驱动逆向。当前本机板级 GPIO 表没有 `McuHalUsbSwitch` 要写的 U2/USB3 switch pin。

4b. 2026-05-05 设备侧 hidden mux 实测结论：
    - 已新增安全 PTY driver：`tools/clienttest_pty_driver.c`，构建产物 `build/clienttest-pty-driver/clienttest_pty_driver`；它在设备端独立驱动 `/vendor/bin/clienttest`，执行 `set -> hold -> rollback`，避免 USB/ADB 掉线时来不及回滚。
    - 已新增 trace 脚本：`tools/device_trace_usb_mux.sh`；只启用 tracefs/kprobe 观察点，结束后关闭 trace 并清空 kprobe，不写分区。
    - `GetUsbHubMode=SOC_AND_EXTERNAL_DEVICE`，`GetUsbCAltMode=DP4LANE_USB2`。
    - `SetUsbHubMode(1)->rollback 0`、`SetUsbCAltMode(1)->rollback 0`、`SetUSB_SwitchPort(1)->rollback 0` 均返回 `E_TEST_CASE_PASS`，但 Mac USB 树始终只有 `C3APRO`、VIA `USB2.0 Hub`、VIA `USB3.0 Hub`，没有 Logitech `046d:c54d`；Android `dumpsys usb` 仍持有 Logitech receiver 和 CHERRY 键盘。
    - 同步 kprobe/gpio/gadget/regulator trace 只看到后台 `_usb_hub_status` 触发 `rtk_usb_hub_check_and_set_hub_downstream_port_state`，没有 `rtk_usb_hub_switch_hub`、`rtk_usb_hub_dsp_enable`、`rtk_usb_hub_specail_dsp_enable`、`rtk_gpio_output`、`i2c_rtk_switch_gpio`、`gpiod_set_value*` 或 gadget/role side effect。
    - live FDT 已拉取到 `analysis/native-source-usb-probe-runs/20260505-203911/live-fdt.dtb` 并反编译为 `live-fdt.dts`；其中只有 `usb_hub@b805E000`、`rtk_switch_gpio` 空节点、`USB_5V_EN`，没有 U2/USB3 外置 mux GPIO。
    - live sysfs 里 `/sys/realtek_boards/pcb_enum/USB_CONNECTOR_MAP=0x6290905`、`INPUT_USB=0x4`、`PIN_TYPCC_SW=0x16603`、`PIN_USB_5V_EN=0x100010810`；这证明 kernel PCB 枚举存在，但不等于存在 Type-A raw passthrough mux。
    - `/sys/usb_hub0/dphy_mux` root 读写都返回 `Operation not permitted`，不能作为安全运行时入口。
    - 当前结论：这些 hidden/native setter 更像 tvservice database 或未实例化 HAL 路径；在本机板级配置下不能打通 raw USB passthrough。继续 raw 方向只能找工程固件/板级 GPIO/MCU XML 或逆向并验证 `USB_CONNECTOR_MAP` 格式，不能靠反复调用现有 setter 解决。

4c. 2026-05-05 kernel `USB_CONNECTOR_MAP` 与工程配置复核：
    - 已用 `vmlinux-to-elf` 从 `analysis/native-source-usb-probe-runs/20260505-203911/boot-unpack/kernel.bin` 恢复 ELF：`analysis/native-source-usb-probe-runs/20260505-203911/kernel-recovered/vmlinux.elf`。
    - `rtk_usb_init()` 里 `USB_CONNECTOR_MAP` 解析已经闭合：它从 PCB enum 读取一个 packed integer，按低字节优先扫描非零 byte，每个 connector 分配 16 字节结构。
    - 每个 byte 的格式是：`connector1 = index + 1`，`hcd = byte & 0x3`，`u2_port1 = (byte >> 2) & 0x7`，`u3_port1 = (byte >> 5) & 0x7`。
    - 当前 live 值 `0x06290905` 解码为：connector1 `{hcd=1,u2=1,u3=0}`，connector2 `{hcd=1,u2=2,u3=0}`，connector3 `{hcd=1,u2=2,u3=1}`，connector4 `{hcd=2,u2=1,u3=0}`。
    - 这说明 `USB_CONNECTOR_MAP` 是内核 USB host/hub 拓扑描述，不是简单 raw passthrough 开关；盲改该值可能导致 USB host 初始化异常，不应作为下一步写入目标。
    - `/sys/usb_hub0` 的 `usb_hub_attrs_store()` 也已反汇编确认：`dphy_mux`、`typea_switch_mode`、`typea_port_switch_mode`、`switch_downstream_port` 最终都落到 `rtk_usb_hub_specail_dsp_enable()` / `rtk_usb_hub_usp_enable()`，没有发现未测的独立 raw passthrough 分支。
    - `typea_port_switch_mode` 的 mode `2` 只被转成 `special_dsp_enable(port, true)`；mode `0/1` 都是 disable 分支，不是三个不同物理目标。
    - 当前本地官方 V043/V029/V027、`tvconfigs/mcu`、PCB config、live FDT 仍未发现 `MCU_USB_SWITCH*.xml`、`PIN_U2_SW_EN2`、`PIN_U2_SW_SEL2`、`PIN_USB3_0_SWITCH_1/2` 的可用板级配置。
    - 公开官方 TCL 下载入口没有直接暴露 27C3APRO 工程固件；若后续拿到工程包，优先搜索 `USB_SWITCH`、`USB_CONNECTOR_MAP`、`MCU_USB_SWITCH`、`PIN_U2_SW_*`、`PIN_USB3_0_SWITCH*`、`UsbHubMode`、`UsbCAltMode`。

5. 如果走 fastboot/tvconfigs 镜像路线：
   - 第一阶段 `fastboot getvar all` 已完成；locked 状态下 flash 已被拒绝，未写入。
   - 当前 active slot 是 `a`，`tvconfigs` 是 A/B，`tvconfigs_a/b` 分区大小等于 `V043-tvconfigs.img`。
   - 若继续必须进入 bootloader unlock/OEM unlock 路线，先接受会 wipe data 的风险，并准备官方原始 `V043-tvconfigs.img` 的回刷命令；不要在未确认情况下 unlock。
   - 当前自动进入真正 bootloader 不稳定：`adb reboot bootloader` 不枚举，`fastbootd -> reboot bootloader` 只短暂枚举后消失。
   - `fastboot flashing unlock` 已尝试，但因没有稳定 bootloader 设备，仅卡在等待设备，未实际执行。
   - 优先只刷 active slot 对应的 `tvconfigs_a`；不要同时刷两个 slot，保留 `tvconfigs_b` 作为未修改参照。
   - 刷入后先验证 `/mnt/vendor/tvconfigs` 能挂载、`RtkProjectConfigs.getInternalSwitchUsbPort()` 是否变为 `[0,1]`，再设置 `usb_redirect_switch=2` 和测试 Type-C/DP 枚举。

6. USB gadget 伪装路线只作为备选：
   - 需要 root 或 system/vendor 权限。
   - 需要模拟 Logitech receiver 的 USB descriptor、HID report descriptor、HID++ vendor report。
   - 当前已确认 generic `hid.usb*` 可动态创建，因此技术上可以做 descriptor 伪装实验。
   - 实验必须用设备端定时回滚，因为解绑/重绑 UDC 会断开 USB ADB。
   - descriptor-only 只能验证 G HUB/系统是否开始按 `046d:c54d` 识别；最终稳定方案需要 Android native/Rust 代理 `/dev/hidg*` 与真实 `/dev/hidraw0..2`。
   - 风险和兼容性明显高于 raw Type-A passthrough，但在本机型 raw mux 证伪越来越多后，它已经从“备选”上升为主要可工程化路线之一。

6a. 当前 gadget 路线已经从“可行性未知”推进到“Mac/G HUB 已识别”：
   - `codex_logi` 独立 gadget + Logitech descriptor 已让 macOS 和 G HUB 识别 `046d:c54d USB Receiver`。
   - 不能继续依赖 shell `cat` 代理；下一步是写 native HID++ 代理并把切换/恢复做成可控状态机。
   - 先验证 HID++ vendor 通道和电量读取，再处理键鼠 report 和 Windows 上游兼容。
   - 当前已有 Java `app_process` 代理作为第一版受控实现；如果仍触发重启，再切到 C/Rust native 代理或重新设计 gadget 恢复顺序。

6b. 当前持久化 gadget 主线已进入可用状态：
   - Magisk 服务 `/data/adb/service.d/99-codex-logitech-g1.sh` 已安装，开机不再固定等待 45/90 秒，而是等 `sys.boot_completed`、`g1` UDC 和输入源稳定；当前配置是 `autostart_delay_seconds=30` 作为最大等待，`autostart_ready_settle_seconds=8` 作为稳定窗口。
   - 服务会把 stock `g1` 改为 Logitech `046d:c54d USB Receiver`，启动后 ADB 会断开，这是预期行为。
   - 输入源变化 watcher 已启用：`enable_source_rebind` + `source_rebind_delay_seconds=3`；它会在检测到 Realtek/TCL 输入源状态变化后重绑 UDC，让当前上游主机重新枚举 receiver。
   - APK `CodexUsbRescue.apk` 已更新，包含“安卓模式：停止转发”“主机模式：转发给 Mac/Windows”“启动 Logitech 主机模式”“重绑当前主机”“恢复 Stock USB/ADB”等按钮。
   - 重要约束：显示器 KVM 必须开启，否则 USB 上游路由可能一直停在 Mac Type-C；仅切换画面到 Windows 不一定会把 gadget 路由到 DP+USB-B。实测 KVM 开启后 Mac/Windows 切换可以正常跟随。
   - 当前推荐使用方式：正常使用时保持显示器 KVM 开启；Android 本机不需要键鼠时，用 APK 的“主机模式”保持输入转发；需要控制 Android UI 时点“安卓模式”；需要恢复 ADB 时点“恢复 Stock USB/ADB”。

6c. `rtk_hid2` / `kvm2` 内核模块路线当前状态：
    - 已定位官方参考源码 `TCLOpenSource/rt2881`，其中 generic `f_hid.c` 可作为 fork 基础；但它是 Android U / kernel `5.15.176` 参考源，不是当前设备 `5.15.170-g77a64bcb66df-dirty` 的精确源码。
    - 设备支持外置模块与 configfs HID：`CONFIG_MODULES=y`、`CONFIG_MODVERSIONS=y`、`CONFIG_USB_CONFIGFS_F_HID=y`；`usb_function_register()`、`usb_function_unregister()`、`alloc_ep_req()` 等 gadget 符号已导出。
    - 已备份设备 kheaders：`analysis/kernel-module-feasibility/kheaders-5.15.170.tar.xz`；kheaders 本身缺 `Module.symvers` 和完整 Kbuild `Makefile`，但已通过 `vmlinux.elf` 的 `__ksymtab_*` 与现有设备模块 `__versions` 合成 `analysis/kernel-module-feasibility/synthesized-Module.symvers`。
    - 合成符号表校验已通过：`ksymtab_symbols=16029`、`known_module_symbols=1368`、`validation_checked=1097`、`validation_mismatches=0`；关键 gadget 符号 CRC 已恢复。
    - 已新增本地源码生成与检查工具：`kernel/rtk_hid2/generate_rtk_hid2.sh`、`kernel/rtk_hid2/module.Makefile`、`tools/build_rtk_hid2_module.sh`、`tools/synthesize_module_symvers.py`、`tools/prepare_rtk_hid2_kbuild.sh`、`tools/build_rtk_hid2_linux.sh`、`tools/probe_rtk_hid2_module.sh`。
    - 生成的 `rtk_hid2.c` 会把 configfs function 注册名改成 `rtk_hid2`，字符设备名改成 `rtkhid2g%d`，class/chrdev 名改成 `rtk_hid2`，避免和内置 generic `hid`、现有 `/dev/hidg*`、厂商 `rtk_hid` 抢命名空间。
    - 已新增 `tools/kvm2_rtk_hid2_manager.sh` dry-run 管理脚本：默认只打印将要执行的 configfs 操作；commit 前会先 probe `rtk_hid2.__codex_probe`，若 function type 不可创建，会在解绑 UDC 前停止。
    - 已在阿里云 Linux 用 Android NDK r26d clang 17.0.2 编译出 `rtk_hid2.ko`，产物位于 `analysis/kernel-module-feasibility/remote-ndk-r26d-build/rtk_hid2-ndk-r26d.ko`，SHA256 `f48ab53f975e158c240cce9854094ee2fdb214a40b4cb2b2f7afbc4d10668486`。
    - `modinfo` 显示 `alias: usbfunc:rtk_hid2`、`vermagic: 5.15.170-g77a64bcb66df-dirty SMP preempt mod_unload modversions aarch64`、`depends:` 为空。
    - 受控实机 probe 已通过，记录目录 `analysis/kernel-module-feasibility/device-probe-20260505-233238`：`insmod` 成功、`/sys/module/rtk_hid2/initstate=live`、`refcnt=0`、`/config/usb_gadget/g1/functions/rtk_hid2.__codex_probe` 创建/删除成功、`rmmod` 成功，ADB 未掉线。
    - probe 后置检查：`/sys/module/rtk_hid2` 与 probe function 均无残留；`g1` function 列表仍为 `ffs.adb`、`rtk_hid.KeyBoard0`、`rtk_hid.Mouse1`。
    - `stage-functions --commit` 已通过，记录目录 `analysis/kernel-module-feasibility/device-stage-functions-20260505-234003`：能创建/删除 `rtk_hid2.Mouse0`、`rtk_hid2.Keyboard1`、`rtk_hid2.Hidpp2`，并能卸载模块；未绑定 UDC。
    - `activate-timed --commit` 第一次失败点是 configfs 链接名/stock `f1` 冲突；已确认根因是 `sys.usb.config=adb` 会自动抢回 `f1 -> ffs.adb`。修复后脚本会临时 `setprop sys.usb.config none`，恢复时再交回 `adb`。
    - 短时绑定已成功，记录目录 `analysis/kernel-module-feasibility/device-activate-timed-20260505-235319`：`rtk_hid2.ko` 加载成功，`f1/f2/f3` 链接到 `rtk_hid2.Mouse0/Keyboard1/Hidpp2`，UDC 绑定后设备端出现 `/dev/rtkhid2g0..2`，Mac 侧持续枚举到 `Logitech USB Receiver`。
    - 成功短测结束后已自动恢复 stock：`sys.usb.config=adb`、`sys.usb.state=adb`、`g1` 身份回到 `18d1:4ee7 TCL C3APRO`，config link 回到 `f1 -> ffs.adb`，无 `rtk_hid2` 模块、无 `rtk_hid2.*` function、无 `/dev/rtkhid2g*` 残留。
    - 当前没有删除原厂 `rtk_hid` 或 KVM 目录；重启后默认不使用 `rtk_hid2`。
    - `tools/kvm2_rtk_hid2_manager.sh` 已按“重启后默认不使用 hid2”加固：默认 dry-run，状态目录默认 `/data/local/tmp/codex-kvm2-rtk-hid2`，检测到疑似 `rtk_hid2/kvm2` 自启脚本会拒绝激活，`activate --commit` 失败会自动 restore，`restore --commit` 会清理 `rtk_hid2.*` function 并尝试 `rmmod rtk_hid2`。
    - `tools/kvm2_rtk_hid2_manager.sh` 现支持非持久 `BRIDGE_CMD` 钩子，只在 `activate-timed` 窗口内启动 native bridge，窗口结束后自动停止并 restore；也支持手动 `start-host` / `stop-host` 和只恢复不自启的 `boot-guard`。
    - 设备 userland 是 `armeabi-v7a,armeabi`，不是 arm64；`native_hid_bridge` 必须编译为 32 位。当前可运行产物是 `build/native-hid-bridge/native_hid_bridge-armeabi-v7a`，已推到 `/data/local/tmp/native_hid_bridge`。
    - native bridge 短测已通过，记录目录 `analysis/kernel-module-feasibility/device-bridge-timed-20260506-000120`：bridge 打开真实 Logitech `/dev/hidraw0`、`/dev/hidraw1`，打开 gadget `/dev/rtkhid2g0..2`，并抓取 `/dev/input/event2`、`/dev/input/event3` 防止 Android 本机同步吃输入。
    - 同次短测中 Mac 侧持续枚举 `Logitech USB Receiver`，bridge 日志出现大量 HID++ host 请求和 replay 响应，证明 gadget vendor output/input 通道已经通到 native bridge。
    - 已实现并验证真实 HID++ proxy，记录目录 `analysis/kernel-module-feasibility/device-bridge-proxy-timed-20260506-000458`：`--hidpp-source /dev/hidraw2` 会把主机/G HUB 经 `/dev/rtkhid2g2` 发来的 HID++ output report 写到真实 receiver，再把真实响应写回 gadget。短测统计 `proxy host->real=27`、`proxy real->host=28`、错误数 `0`。
    - 当前 HID++ 设置通路已从“replay 伪响应”推进到“真实 receiver 双向转发”；剩余未实测的是 mouse/keyboard 实际移动/按键 report 是否稳定，因为这需要激活窗口内有实际输入或合成输入。
    - 已新增安装脚本 `tools/install_kvm2_rtk_hid2_guard.sh`，设备侧安装到 `/data/adb/codex-kvm2/`：`kvm2_rtk_hid2_manager.sh`、`native_hid_bridge`、`rtk_hid2.ko`、`start-host.sh`、`stop-host.sh`。
    - 已安装 Magisk 恢复守卫 `/data/adb/service.d/99-codex-usb-restore-guard.sh`。它不是 hid2 自启；开机只检查 `/data/adb/codex-kvm2/runtime/state/active`，无 marker 时不触碰 USB，有 marker 时恢复 stock `g1`/ADB、停止 bridge、`rmmod rtk_hid2` 并清 marker。
    - 已验证设备侧手动 start/stop，记录目录 `analysis/kernel-module-feasibility/installed-start-stop-20260506-001800`：`start-host.sh` 后 Mac 侧枚举 `Logitech USB Receiver`，`stop-host.sh` 后恢复 `0x18d1:0x4ee7 TCL C3APRO`、`sys.usb.config=adb`、`sys.usb.state=adb`，无 `rtk_hid2` 模块、无 active marker、无 `/dev/rtkhid2g*`。
    - 已验证异常恢复守卫，记录目录 `analysis/kernel-module-feasibility/boot-guard-sim-20260506-001920`：手工写入 active marker 后执行 boot-guard，日志显示 `detected unclean kvm2 active marker; restoring stock rtk_hid`，最终恢复 stock `ffs.adb + rtk_hid.KeyBoard0 + rtk_hid.Mouse1` 并清除 marker。
    - 已新增轻量恢复 APK：`tools/kvm2-rescue-apk/`，构建脚本 `tools/build_kvm2_rescue_apk.sh`，产物 `build/kvm2-rescue-apk/CodexKvm2Rescue.apk`。包名 `com.codex.kvm2rescue`，按钮“恢复官方 KVM / rtk_hid”会优先调用 `/data/adb/codex-kvm2/stop-host.sh`，脚本缺失时 fallback 到直接恢复 `g1` 为 `18d1:4ee7 TCL C3APRO`、清理 `rtk_hid2`、启用 ADB。
    - 该 APK 已安装到 TV，并复制到 U 盘 `/Volumes/ESD-USB/CodexKvm2Rescue.apk`；启动命令是 `monkey -p com.codex.kvm2rescue -c android.intent.category.LAUNCHER 1`。
    - 2026-05-06 00:31 已按用户要求执行一次本次重启内有效的 `start-host`，记录目录 `analysis/kernel-module-feasibility/kvm2-live-test-20260506-003106`。Mac 侧从第 7 秒开始稳定枚举 `USB Receiver` / `Logitech` / serial `3089335D3335`；ADB 为空是预期，因为 `g1` 已切到 Logitech gadget。

6d. 2026-05-06 `kvm2/rtk_hid2` 最新问题与保护修正：
    - 最新实测中 Mac IOUSB 能看到 `046d:c54d USB Receiver`，但 `hidutil`/`AppleUserHIDDevice` 没有绑定 Logitech HID；这说明问题优先在 `rtk_hid2` function/descriptor/host HID 绑定，不是 G HUB UI 或 HID++ bridge 单点问题。
    - 同次失败还暴露出 `--grab-logitech-input` 过早启用：host HID 未绑定时，Android 侧真实键鼠被 bridge 抓走，导致 TV/Android 和 Mac 侧都不可用。后续默认禁止 grab，只有确认 host HID 已绑定后才允许 `GRAB_LOGITECH_INPUT=1`。
    - `tools/kvm2_rtk_hid2_manager.sh` 已加固：`activate-timed` 一开始写 active marker，并对 `EXIT/HUP/INT/TERM` 做恢复；异常退出会 stop bridge、restore stock、clear marker。
    - `tools/install_kvm2_rtk_hid2_guard.sh` 已新增设备侧 `/data/adb/codex-kvm2/timed-test.sh`，短测必须用设备后台 `nohup` 跑，避免 USB ADB 断开时前台 shell 被杀导致 timed restore 不执行。
    - 管理脚本已支持 `GADGET_BACKEND=rtk_hid2|hid`。默认仍是 `rtk_hid2`；短测 wrapper 默认用内核自带 `hid` backend 做对照验证，不启动 bridge、不抓输入。若 `hid` backend 能绑定 Apple HID 而 `rtk_hid2` 不能，下一步应修 `rtk_hid2` 模块而不是继续调 bridge。

6e. 2026-05-06 推荐回到 HID++ only 混合模式：
    - 重新验证旧 `g1` in-place 路径：只要切换时 `setprop sys.usb.config none` 并 `stop adbd`，macOS `hidutil` 能绑定 Logitech `046d:c54d` 的 mouse、keyboard 和 HID++ vendor interface。
    - 新 manager 的 `hid` backend 在 `SKIP_BRIDGE=1` 时虽能让 macOS IOUSB 看到 `USB Receiver`，但没有 `AppleUserHIDDevice`；差异是旧路径/混合路径会启动 `HidppReplayEmulator` 打开 HID++ gadget 并回复枚举期请求。
    - 当前更优路径不是 `rtk_hid2`/自研鼠标转发，而是保留厂商稳定的 `rtk_hid.KeyBoard0`、`rtk_hid.Mouse1` 作为键鼠 KVM，只额外挂 `hid.codex2` HID++ vendor function，并把 g1 identity 改成 `046d:c54d Logitech USB Receiver`。
    - 2026-05-06 非持久复测目录 `build/hidpp-only-hybrid-20260506-012716`：激活 1 秒内 macOS `hidutil` 出现 `046d:c54d` mouse、keyboard、`UsagePage 65280` vendor interface；60 秒后自动恢复 `18d1:4ee7 C3APRO`、`sys.usb.config=adb`、`f1 -> ffs.adb`。
    - `tools/install_logitech_hidpp_only_service.sh` 已调整：host 激活时默认只释放 USB gadget function 并 `stop adbd`，不再默认 `settings put global adb_enabled 0` 或关闭无线调试；如确实要改设置页开关，需显式 `TOGGLE_ADB_SETTINGS=1`。
    - 该路径不启动 Java/native input forwarder，不抓真实 Logitech 输入，因此不应引入之前高频鼠标 report 丢包、漂移、卡顿问题；G HUB 写入是否完全等价仍依赖 HID++ proxy 对真实 `/dev/hidraw2` 的覆盖度。
    - 用户手动关闭/打开 USB 调试后出现过异常重启；重启后 `ro.boot.bootreason=sys.boot.reason=kernel_panic,bug`，pstore 为空。日志显示 USB framework、vendor `init.rtd2885p.usb.rc` 和服务同时改 `g1`，出现 `Device or resource busy`、`No such device`、`f1 File exists`，判断是 configfs/UDC 竞态而不是普通 app 崩溃。
    - 已给 HID++ only 服务补保护：watch loop 每轮检查 `disabled`，失败后退出不再反复激活；host active 时如果 `sys.usb.config` 不再是 `none` 或 `adbd` 被系统拉起，会 `restore_adb_only` 并写入 `state/manual_adb_hold`，避免继续和 Android USB 调试框架抢 `g1`。
    - 已修复 stale PID 问题：`state/watch.pid` 不能只用 `kill -0` 判断，必须检查 `/proc/<pid>/cmdline` 包含 `96-codex-logitech-hidpp-only.sh`/`codex-logitech-hidpp-only`；否则会误判旧 PID 仍在运行，导致新版服务不启动。
    - 2026-05-06 已先执行新版 `disable` 杀掉旧 watch，再 `enable` 启动新版服务；当前 macOS 连续多轮 `hidutil` 都看到 `046d:c54d` 的 mouse/keyboard/HID++，ADB 为空是 host 模式预期。

6f. 2026-05-06 HID++ only 最新保护修正：
    - 用户反馈新版 G HUB 显示“停用”并发生两次重启；ADB 恢复后只读确认 `sys.boot.reason=kernel_panic`、`ro.boot.bootreason=kernel_panic,bug`。
    - 当时设备并没有加载 `rtk_hid2`，`/proc/modules` 无 `rtk_hid2`，`/data/adb/codex-kvm2/runtime/state/active` 不存在；也就是说当前不是“新内核/kvm2 每次重启生效”。
    - 实际问题是 HID++ only 服务状态文件仍写着 `mode=active`，但真实 `g1` 已回到 `18d1:4ee7 TCL C3APRO` 且 config 只有 `f1 -> ffs.adb`，watch 误以为已经激活，导致 G HUB 侧看不到有效 Logitech。
    - `tools/install_logitech_hidpp_only_service.sh` 已补 `hybrid_bound_active()` 健康检查：`mode=active` 时必须同时满足 `046d:c54d`、`KeyBoard0/Mouse1/codex_hidpp` link、UDC 已绑定和 `/dev/hidg*` 存在，否则自动 stop HID++ 并把 mode 降回 `idle`。
    - 已补 `panic_boot_guard()`：如果上一轮 active USB 状态后发生 `kernel_panic`/`watchdog` 重启，下一次开机会禁用 HID++ only 自启、恢复 stock `g1`/ADB，并把 stage 写成 `panic-boot-disabled`，避免无限重启。
    - 已补 USB framework 稳定等待：激活前至少等 boot uptime 28 秒，并要求 `sys.usb.config=adb`、`sys.usb.state=adb`、`init.svc.adbd=running`、UDC 和 config links 连续稳定 6 秒，降低和 Android USB init 抢 `g1` 的概率。
    - 已安装新版服务到 `/data/adb/service.d/96-codex-logitech-hidpp-only.sh`，保留 `enable_autostart`，随后手动 `enable` 验证当前会话；macOS 从第 2 轮开始持续枚举 `046d:c54d USB Receiver`，含 mouse、keyboard 和 `UsagePage 65280` vendor HID；USB ADB 为空是 host 模式预期。
    - 用户重启显示器后 Windows G HUB 曾先显示“已停用”，切换几次 KVM 后恢复；判断是 Windows/G HUB 在 HID++ 应答器启动前过早查询，后续重枚举时才完整识别。
    - `tools/install_logitech_hidpp_only_service.sh` 已补 `post_activate_reenumerate()`：激活/重绑后启动 HID++ 应答器，再延迟 2 秒主动 unbind/bind 一次 UDC，让主机第二次枚举时 HID++ 已就绪。2026-05-06 02:31 已通过 ADB 更新到设备，`START_NOW=0`，未立即抢占 USB。
    - 已新增精简恢复 APK：`tools/usb-restore-apk/`，构建脚本 `tools/build_usb_restore_apk.sh`，产物 `build/usb-restore-apk/CodexUsbRestore.apk`，并复制到 U 盘 `/Volumes/ESD-USB/CodexUsbRestore.apk`。包名 `com.codex.usbrestore`，只保留“恢复 Stock USB/ADB”和“查看 USB 状态”。
    - `CodexUsbRestore` 恢复动作会禁用 HID++ only、旧 g1 和 kvm2 自启/active marker，杀残留 pid，清理 `hid.codex*`、`rtk_hid2.*`，恢复 `g1` 为 stock identity + `ffs.adb`，再 `settings put global adb_enabled 1`、`setprop sys.usb.config adb`、`start adbd`。2026-05-06 02:31 已通过 ADB 安装到设备，`pm path com.codex.usbrestore` 正常。
    - 2026-05-06 02:35 用户反馈显示器重启；日志显示 `02:35:40 post activate reenumerate reason=activate` 后直接 `kernel_panic`，下一轮 `panic_boot_guard` 生效并禁用自启。结论：不能在 HID++ 进程持有 `/dev/hidg0` 时主动重绑 UDC。
    - 已把 `POST_ACTIVATE_REENUMERATE` 默认改回 `0` 并重新安装到设备；随后用旧稳定路径 `enable` 启动 host，macOS 连续 18 轮看到 `046d:c54d USB Receiver` 的 mouse、keyboard、HID++ vendor interface，未再回落到 C3APRO。当前 ADB 为空是 host 模式预期。

7. root/刷机路线要求：
   - 先确认 fastboot/recovery 只读信息和回刷路径。
   - 不自动解锁 bootloader，不执行不确定 OTA/分区写入。
   - 所有写操作前保存原始文件、hash、路径和恢复命令。

## 当前技术判断

当前 raw Type-A passthrough 分支已多轮证伪，最接近最终目标的工程路线是 USB gadget 伪装加 HID++/HID 代理，并依赖显示器原生 KVM 完成 Type-C 与 USB-B 上游切换。G HUB 需要主机直接枚举到 Logitech receiver；当前 Mac 侧已经稳定枚举为 `046d:c54d USB Receiver`，KVM 开启后切到 Windows 侧也能跟随。

root 权限可以复刻厂商 raw 分支、写 sysfs、调 AIDL，但不能凭空创建未连到上游主机的 USB D+/D-/SuperSpeed 物理通道。当前证据显示 Type-A 外设挂在 Android `18050000.xhci_top` 下的 Genesys hub，Mac 看到的是另一条 `C3APRO` gadget/VIA hub 路径；因此“再实现一遍 raw 分支”不能单独达成最终目标。

能监听 Logitech HID++ 并不等于能“覆写 27C3APRO 协议”来骗过 G HUB。G HUB 看到的是 Mac/Windows USB host 侧枚举出的设备描述符、接口、端点和 HID++ 报告；如果 receiver 仍终止在 Android 侧，再改 Android 输入事件或显示器内部控制协议，也不会让主机枚举成 Logitech receiver。

如果要“覆写它发送给 27C3APRO/Realtek HAL 的控制协议”，落点必须在 `com.realtek.tv` 的 KVM/TypeC 控制路径之前或同一权限域里，例如 patch `setKVMControl()`、拿到 platform 签名 helper、root 注入、或厂商工程固件。普通 APK 监听 HID++ 协议位于 Android USB host 之后，已经晚于 Mac/Windows 枚举阶段。
