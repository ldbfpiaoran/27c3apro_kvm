# rtk_hid2 / kvm2

目标是在不删除原厂 `rtk_hid` 和原厂 KVM 的前提下，新增一个可并存的 USB gadget HID function：

- 原厂默认路径仍保留 `rtk_hid.Mouse1`、`rtk_hid.KeyBoard0`、`ffs.adb`。
- `rtk_hid2` 作为新 configfs function 注册名，理论路径是 `/config/usb_gadget/g1/functions/rtk_hid2.*`。
- `kvm2` 只移动 `configs/b.1` 下的 symlink 和 `g1/UDC` 绑定状态，不删除原厂 function 目录。
- 默认所有脚本都是 dry-run 或生成源码，不会加载模块、不会修改开机项。

## 当前结论

设备侧具备正向条件：

- `CONFIG_MODULES=y`
- `CONFIG_MODVERSIONS=y`
- `CONFIG_USB_CONFIGFS=y`
- `CONFIG_USB_CONFIGFS_F_HID=y`
- `usb_function_register()`、`usb_function_unregister()`、`alloc_ep_req()` 等 gadget 符号已导出。
- `/sys/kernel/kheaders.tar.xz` 已备份到 `analysis/kernel-module-feasibility/kheaders-5.15.170.tar.xz`。

但还缺两个关键材料：

- 当前设备精确源码没有找到，设备内核是 `5.15.170-g77a64bcb66df-dirty`。
- kheaders 包没有 `Module.symvers` 和完整 Kbuild 树；设备启用了 `CONFIG_MODVERSIONS`，没有符号 CRC 时不能认为模块可安全加载。

所以当前实现先落在本地生成与 dry-run 层，禁止直接 `insmod`。

## 文件

- `generate_rtk_hid2.sh`：从官方参考 `external/rt2881/.../f_hid.c` 生成 `rtk_hid2.c`。
- `module.Makefile`：外置模块构建模板，会被复制到生成目录。
- `../../tools/build_rtk_hid2_module.sh`：生成源码、检查 kheaders/Module.symvers，默认不加载。
- `../../tools/kvm2_rtk_hid2_manager.sh`：设备侧 `kvm2` dry-run/restore/activate 脚本模板，默认 dry-run。

## 恢复原则

`kvm2` 的唯一恢复标准是回到保存的 stock `g1`：

1. 先停代理进程。
2. 解绑 `g1/UDC`。
3. 删除 `configs/b.1` 下由 kvm2 创建的 symlink。
4. 恢复原始 `idVendor/idProduct/strings`。
5. 恢复原始 symlink，包括 `rtk_hid.*` 和 `ffs.adb`。
6. 重新绑定原始 UDC。

不做的事情：

- 不删除 `/config/usb_gadget/g1/functions/rtk_hid.*`。
- 不覆盖 system/vendor/product。
- 不安装开机自启。
- 不在脚本默认路径里加载内核模块。
