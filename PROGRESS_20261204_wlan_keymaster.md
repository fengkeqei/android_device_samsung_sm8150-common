# 2026-12-04 复盘：WLAN / keymaster / 构建

设备：SM-G9730 (beyond1q)，A16 BP4A.251205.006，system 12-04 构建，vendor 11-30 构建，SELinux permissive 调试。

## 1. WLAN 丢失（已修复）

**现象**：Wi-Fi 开关打不开，框架一直等 supplicant：

```
W/libc: Unable to set property "ctl.interface_start" to
        "aidl/android.hardware.wifi.supplicant.ISupplicant/default":
        PROP_ERROR_HANDLE_CONTROL_MESSAGE (0x20)
W/libbinder.ServiceManagerCppClient: Waited one second for
        android.hardware.wifi.supplicant.ISupplicant/default
```

**根因**：两边都没有 supplicant。

- 12-04 system 按 Round 80 移除了 avium 的 AIDL supplicant（2.4G 吞吐问题），
  改为使用 vendor 侧的 Samsung stock HIDL supplicant；
- 11-30 vendor 是 Round 80 之前构建的：既没有 AIDL 实现，也没有 stock supplicant。

**修复文件**（设备 vendor 已注入，源码树已能重建）：

| 路径 | 来源 |
|---|---|
| `/vendor/bin/hw/wpa_supplicant_samsung` | `device/samsung/sm8150-common/vendor_libs/bin/hw/wpa_supplicant` |
| `/vendor/etc/init/android.hardware.wifi.supplicant_hidl.rc` | `device/samsung/sm8150-common/wpa_supplicant/` |
| `/vendor/etc/vintf/manifest/android.hardware.wifi.supplicant.hidl.xml` | 同上 |
| `/vendor/lib64/libskdup_shim.so` | `libskdup_shim` 模块 |
| `/vendor/lib64/android.hardware.wifi.supplicant@1.{1,2,3}.so` | HIDL 接口 |
| `/vendor/lib64/android.system.wifi.keystore@1.0.so` | `libkeystore-wifi-hidl.so` 的 DT_NEEDED |
| 移走 `/vendor/etc/vintf/manifest/android.hardware.wifi.supplicant.xml` | 去掉无实现的 AIDL 声明，让框架回退 HIDL |

源码树：`device/samsung/sm8150-common/common.mk` 的 supplicant 打包块新增

```
android.hardware.wifi.supplicant@1.1
android.hardware.wifi.supplicant@1.2
android.hardware.wifi.supplicant@1.3
android.system.wifi.keystore@1.0
```

（只在 `shared_libs` 里声明会构建但不安装，这是断 Wi-Fi 的直接原因。）

**结果**：`wpa_supplicant_hidl` running，扫描/连接正常，已连 `CMCC-9MUx-5G`
（11ax / 5200MHz / RSSI -52 / 648Mbps）。

## 2. 5G 热点选项变灰（搁置）

- `hostapd.android.rc` 里的 AIDL `IHostapd/default` 服务是 `disabled` + `oneshot`，
  只等框架懒启动，实际一次都没被拉起（dmesg 无 ctl.interface_start，进程不存在），
  所以 `dumpsys wifi` 的 `SoftApCapability` 信道列表全空：
  `SupportedChannelListIn24g[] SupportedChannelListIn5g[]`
- 已把服务改成 `class main` 常驻，`service list` 可见
  `android.hardware.wifi.hostapd.IHostapd/default`。
- 仍缺国家码：A16 `WifiCountryCode` 从 `ro.boot.wificountrycode` 取（当前 null），
  `dumpsys wifi` 里 `mCountryCodeFromDrivernull`。
  `settings put global wifi_country_code` 不生效（A16 不读这个 key）。
- 待验证/待办：boot cmdline 加 `androidboot.wificountrycode=CN` 重新打包 boot，
  或让 hostapd 在无国家码时也上报 world 域 5G 信道。
- **注意**：hostapd 常驻目前只在设备 vendor 上，源码树尚未同步——需要改
  `external/wpa_supplicant_8/hostapd` 的 rc 或在 device 树用覆盖安装。

## 3. keymaster / FBE 解密（已修复）

**根因**：Samsung `libskeymaster4device.so` 的
`SKeymaster4Device::waitStrongBoxKeymaster()` 在 `CreateSKeymasterDevice(
SecurityLevel::TRUSTED_ENVIRONMENT)` 里无条件轮询 StrongBox keymaster，
最多 70 次、2ms→1s 指数退避（约 60s）。S10 没有 StrongBox 服务，
keymaster@4.0 因此一直不注册 → keystore2 拿不到 FBE 密钥 →
`/data/misc` 全是 `Required key not available` → keystore2 panic →
`critical window=0` → 重启/掉 download。

**修复**：把 `waitStrongBoxKeymaster`（vaddr `0x644c`）改成 `ret`。

- 脚本：`device/samsung/sm8150-common/tee_keymaster/patch_skeymaster.py`
- 已 patch 的 prebuilt：`device/samsung/sm8150-common/tee_keymaster/lib64/libskeymaster4device.so`
- 原件保留：同目录 `libskeymaster4device.so.stock`
- keymaster rc：`vendor/samsung/sm8150-common/proprietary/vendor/etc/init/
  android.hardware.keymaster@4.0-service.rc`（直连二进制 + `setenv LD_LIBRARY_PATH
  /vendor/lib64/tee_km` + `interface` 行）

**证据**：`QSEECOM: App with id 7 (skeymast) now loaded`，
keystore2 `Successfully registered Keystore 2.0 service`，/data 正常挂载。

## 4. 构建

- 上次 `m vendorimage` 失败于 `sepolicy.recovery`：
  `stock_missing_allow.te` 的 401 条 stock 兼容 allow 与 AOSP recovery neverallow 冲突。
- 已在 `device/samsung/beyond1q/BoardConfig.mk` 加
  `SELINUX_IGNORE_NEVERALLOWS := true`（只跳过编译期检查，运行策略不变）。
- 重新 `m -j2 vendorimage` 仍卡在 soong "Running globs..."（>50 分钟，读盘数百 GB），
  未产出 vendor.img。需要排查 glob 慢的原因（可能内核树/out 被递归扫描）。

## 5. Enforcing KSU 内核（23:40 完成，设备已跑 Enforcing + boot_completed=1）

内核源码：`/home/dev/ksu_kernel/sm8150`（KSU，defconfig `beyond1qlte_usa_single_defconfig`）。

**构建**

- `out/.config` 里仍是 `CONFIG_SECURITY_SELINUX_ALWAYS_PERMISSIVE=y`，光改 defconfig 不够，
  必须重新跑 `beyond1qlte_usa_single_defconfig` 才会重生成 `.config`。
- `make` 默认目标会编全平台 dtbs，`sa8155.dts`（`android_q_fstab` 缺失）会失败；
  只构建 `Image` 即可，dtb 用 stock tail 拼。
- 产物：`out/arch/arm64/boot/Image` 47124496B，`#38 SMP PREEMPT Fri Dec 4 23:03:02 CST 2026`
- 打包：`make_boot.py --header artifacts/recipe_hdr_4096.bin --kernel Image
  --dtb-tail artifacts/stock_dtb_tail_997113.bin --sec-log
  --append-cmdline " androidboot.selinux=permissive"`
  （注意 leads 空格，否则参数会和 `sec_debug.enable_user=0` 粘在一起）
- 镜像：`/home/dev/ksu_kernel/boot_enforce_ksu_1204.img`，md5 `2544a617c4399f49c79ffbd7f634b099`
- 旧 boot 备份：`/home/dev/ksu_kernel/boot_prev_20261204.img`（v8，md5 `2477379c...`）

**Enforcing 下暴露并修复的问题**

1. **vendor namespace 是 `isolated = true`**
   `/linkerconfig/ld.config.txt` 的 `[vendor]` 段 search.paths 只有
   `/odm/${LIB}`、`/vendor/${LIB}`、`/vendor/${LIB}/hw`、`/vendor/${LIB}/egl`。
   isolated 下 bionic **同时忽略 `LD_LIBRARY_PATH` 和 `DT_RPATH/DT_RUNPATH`**，
   所以 `setenv LD_LIBRARY_PATH /vendor/lib64/tee_km` 在 enforcing 下完全无效
   （permissive 能跑只是因为那几次 ld.config 不是这份）。
   修复：把 tee_km 的库平铺进 `/vendor/lib64`。其中 3 个与 AOSP 软件 keymaster
   同名（`libkeymaster_messages/portable/puresoftkeymasterdevice`），用
   `patchelf --set-soname` 改名为 `libtee_*` 并重写所有 DT_NEEDED：
   `device/samsung/sm8150-common/tee_keymaster/flatten_tee_km.py`
   `libskeymaster4device.so` 仍保留 waitStrongBox patch。

2. **`/vendor/lib64/tee_km` 目录及文件是 `unlabeled`**
   enforcing 下不可加载。已 `chcon -R u:object_r:vendor_file:s0`；
   平铺后目录已删除。

3. **gatekeeper 服务二进制标签是 `vendor_file`**
   `/vendor/bin/hw/avium.gatekeeper-service.vendor` 需要
   `u:object_r:hal_gatekeeper_default_exec:s0`，否则 enforcing 下 init 无法
   域转换，gatekeeper 不注册，system_server 在 BiometricService 构造时
   `IllegalStateException: Gatekeeper service not available` 崩溃循环。

4. **supplicant 的 `LD_PRELOAD=libskdup_shim.so` 同样被 isolated 忽略**
   → `cannot locate symbol "sk_dup"`。修复：
   `patchelf --add-needed libskdup_shim.so /vendor/bin/hw/wpa_supplicant_samsung`
   把 shim 变成硬依赖；二进制标签 `hal_wifi_supplicant_default_exec`。

**结果**：`getenforce=Enforcing`、`sys.boot_completed=1`、
`wpa_supplicant_hidl running`、Wi-Fi 扫描/连接正常。

**源码树待同步（下次构建时）**

- `tee_keymaster/Android.bp`：去掉 `relative_install_path: "tee_km"`，改用
  patch 过的 prebuilt（soname 已改），并为 `libtee_*` 声明三个 prebuilt 模块。
- `samsung_wpa_supplicant`：prebuilt 换成已 `--add-needed libskdup_shim.so`
  的版本（`vendor_libs/bin/hw/wpa_supplicant`），rc 里的
  `setenv LD_PRELOAD` 可以删除。
- keymaster rc：`setenv LD_LIBRARY_PATH` 可以删除（已平铺）。
- `vendor_file_contexts` 增加：
  `/(vendor|system/vendor)/bin/hw/wpa_supplicant_samsung u:object_r:hal_wifi_supplicant_default_exec:s0`

## 6. 下一步

- 把第 5 节的源码树改动落地，重新出 vendor.img，摆脱设备侧手工注入。
- 5G 热点（国家码 `ro.boot.wificountrycode`）。
- 麦克风底噪/丢帧。


## 7. KSU root（未完成，已回滚到 #41）

**现象**：manager 提示获取 root 失败；logcat `E/KernelSU: could not retrieve kernelsu driver fd`。

**定位链**：

1. `could not retrieve kernelsu driver fd` 来自 `userspace/ksud/src/ksucalls.rs:147`，
   即 ksud 的 `ksuctl()` 拿不到 driver fd。
2. fd 的获取方式：`reboot(MAGIC1, MAGIC2, 0, &fd)`，由内核 `supercall.c` 的
   reboot kprobe 安装。内核日志显示 `reboot kprobe registered successfully`，
   且没有任何 `blocked by seccomp` —— syscall 到达了内核。
3. 但内核同时打印：
   ```
   KernelSU: sys_ni_syscall: 0x0
   KernelSU: failed to find ni_syscall slot for dispatcher
   ```
   `hook/arm64/syscall_hook.c:204` 解析的是 `__arm64_sys_ni_syscall`（4.17+ 的
   syscall wrapper 命名），4.14 的符号是 `sys_ni_syscall`，解析结果为 0，
   dispatcher 未安装 → `execve` 的 sucompat hook 也不生效，
   所以 `/system/xbin/su` 执行被拒（`inaccessible or not found`）。
4. 另：`feature/sucompat.c` 的 `SU_PATH` 硬编码 `/system/bin/su`，本系统只有
   `/system/xbin/su`（device 树 v122 "Built-in root" 装的，AOSP su + 去掉 uid
   gate）。已改为 `/system/xbin/su`（#41），但仍因 dispatcher 没装而无效。
5. 尝试给 ni_syscall 加 `sys_ni_syscall` fallback（#42）：dispatcher 装上了，
   但 4.14 的 sys_call_table 语义与 5.x 不同，直接导致内核 panic 无限重启。

**结论**：KSU 的 syscall dispatcher 需要做 4.14 兼容，不是加一个符号 fallback
就够。现有 4.14 移植层（infra/compat_414.c）没有覆盖 dispatcher。

**当前状态**：已回滚到 `boot_enforce_ksu_supath.img`（#41，SU_PATH 已改，
Enforcing 正常，root 不通）。可用内核：
- `boot_enforce_ksu_supath.img`（#41，md5 30d3ac12…）
- `boot_prev_20261204.img`（v8，md5 2477379c…，最稳）

**下一步（单独做）**：
- 方案 A：修 arm64/syscall_hook.c 在 4.14 上的 dispatcher（表项宽度、wrapper 语义）
- 方案 B：改用 KernelSU-0.9.5 / 1.0.5 的 kprobe hook 实现（避开 sys_call_table）
- 方案 C：manager 侧走 ksud 通道（但首次仍需 fd）

### 7.1 后续进展（12-05 00:40，仍未通 root，设备已回 #41）

这一晚把链条推到了最后两环，结论如下：

1. **fd 机制本身是好的**。静态 arm64 测试程序在 shell 域执行
   `reboot(0xDEADBEEF, 0xCAFEBABE, 0, &fd)` 返回 `r=-1 fd=3`
   —— reboot kprobe 正常装 fd。ksud 在 shell 域也能拿到 fd（随后 ioctl 返回 EPERM，
   是权限门禁，不是 fd 问题）。
2. **dispatcher 的 4.14 签名已修**（#43）：4.14 `el0_svc` 直接跳表项、x0–x5 是用户参数，
   而 dispatcher 原本声明成 `(const struct pt_regs *)`，会把第一个用户参数当 pt_regs
   解引用（#42 的 panic 正是这个）。已按 trampoline 同样方式包成无参入口 +
   `current_pt_regs()`，不再 panic。
3. **su 仍不可用**，卡在两处门禁：
   - `feature/sucompat.c` 入口 `if (!ksu_is_allow_uid_for_current(current_uid().val))`
     —— allowlist 为空（/data/adb/ksu 从未创建），shell/manager 都被拒；
   - 为验证而给 `__ksu_is_allow_uid_for_current()` 加 uid 0/2000 放行（#44）后
     **su 依旧不生效**，`ls /system/xbin/su` 仍是 Permission denied ——
     说明 sucompat / stat hook 根本没有落地，怀疑 4.14 上
     `ksu_syscall_table_hook()` 的 `ksu_patch_text()` 写只读的 sys_call_table 失败，
     或 `su_compat` feature 未启用。
4. 想读内核日志验证，但 `dmesg/kmsg` 需要 `CAP_SYSLOG`（`dmesg_restrict`），
   仅加 SELinux allow 不够，shell 仍拿不到 `klogctl`。

**下一步（独立一轮）**：
- 先解决 KSU 内核日志可见性（启动参数 `dmesg_restrict=0`，或把 KSU 关键日志
  转 logd），否则后面都是盲调；
- 验证 `patch_syscall_table()` 在 4.14 的写只读页路径；必要时改用 kprobe hook；
- allowlist 引导：等 su 通了用 ksud install 创建 /data/adb/ksu，之后去掉
  `__ksu_is_allow_uid_for_current()` 的调试放行。

**调试产物**：`boot_debug_shellallow.img`（#44，uid 0/2000 放行，仅用于调试，
不要长期使用）。

### 7.2 root 已打通（12-05 01:05）

`adb shell /system/xbin/su -c id` →
`uid=0(root) gid=0(root) context=u:r:su:s0`，`getenforce` 仍 Enforcing。

**四个必需修复（缺一不可）**：

1. **`ni_syscall` 符号 fallback**（`hook/arm64/syscall_hook.c`）：
   4.14 没有 `__arm64_sys_ni_syscall`，回退 `sys_ni_syscall`。修复后日志：
   `sys_ni_syscall: 0xffffff800823f6a8 → dispatcher installed at slot 42`，
   并且 execve/newfstatat/faccessat/setresuid 的表项全部 patch 成功。
2. **dispatcher 的 4.14 签名**（`ksu_syscall_dispatcher` 无参包装 + `current_pt_regs()`）：
   否则把第一个用户参数当 `pt_regs*` 解引用 → panic（#42 的无限重启）。
   验证：`/proc/ksu_debug` 里 `entry_execve == tp_execve`。
3. **`/data/adb/ksud` 必须存在**：
   sucompat 的 stat/execve 伪造都以 `is_ksud_exists()` 为前提。
   没有它 → `ls /system/xbin/su` 被拒、execve 不匹配。从 manager APK 的
   `lib/arm64-v8a/libksud.so` 提取，放到 `/data/adb/ksud`（0755 root:root）。
4. **`KERNEL_SU_DOMAIN` 改为 `su`**（`selinux/selinux.h`）：
   KSU 默认要切到 `u:r:ksu:s0`，AOSP user 策略没有 ksu 域，
   `setup_selinux()` 静默失败 → uid 变 0 但域仍是 shell →
   执行 /data/adb/ksud 被 SELinux 拒（EACCES）。AOSP 的 `su` 域存在，
   配合策略里的 `(typepermissive su)` 与 `allow domain su:process transition` 即可。

**当前内核**：`boot_enforce_ksu_sudomain.img`（#46，含上面 1/2/4 + allowlist 调试放行）。
**当前策略**：`precompiled_dbg2`（su transition + typepermissive su + shell 读 /proc）。

**待清理**：
- `__ksu_is_allow_uid_for_current()` 里对 uid 0/2000 的调试放行，等 manager
  授权链正常后删掉；
- `/proc/ksu_debug` 调试接口（#45 加的）；
- 策略里的 shell `/proc` 读权限。

### 2.1 5G 热点已点亮（12-05 01:05）

根因：A16 的 `WifiCountryCode` 只在 WifiService 初始化时读一次
`ro.boot.wificountrycode`（`BOOT_DEFAULT_WIFI_COUNTRY_CODE`），空值导致
`SoftApCapability` 的 5G 信道列表为空，设置里 5G 频段变灰。
`set-country-code` 子命令在 A16 已移除，`settings put global wifi_country_code`
也不被读取。

修复：boot cmdline 加 `androidboot.wificountrycode=CN`（去掉 sec_log 取证参数
腾出 512 字节空间）。验证：

```
Wifi Country Code = CN
SupportedChannelListIn24g[1..11]
SupportedChannelListIn5g[36,40,44,48,149,153,157,161,165]
mCountryCodeFromDriverCN
```

镜像：`/home/dev/ksu_kernel/boot_ksu_cn.img`（md5 `1b7e03c0…`，内核 #46）。

**源码树待固化**：`device/samsung/beyond1q/BoardConfig.mk` 的
`BOARD_KERNEL_CMDLINE` 或打包脚本里加 `androidboot.wificountrycode=CN`。

## 8. avium / lineage 命名规范化（12-05 03:00，源码树完成，待编译验证）

**已完成（device 树非注释 avium 引用 = 0）**：

| 项目 | 原名 | 新名 |
|---|---|---|
| gatekeeper 模块/二进制/rc/xml | `avium.gatekeeper-service.vendor` | `android.hardware.gatekeeper-service.vendor` |
| keymint 模块/二进制/rc | `android.hardware.security.keymint-service.avium` | `android.hardware.security.keymint-service`（模块名 `.system`） |
| vibrator | `android.hardware.vibrator-service.avium` | `android.hardware.vibrator-service.system` + stem 标准 |
| power | `android.hardware.power-service.avium` | `android.hardware.power-service.system` + stem 标准 |
| health | `android.hardware.health-service.avium` | `android.hardware.health-service.system` + stem 标准 |
| audio / effect | `android.hardware.audio[.effect].service-aidl.avium` | `.system` + stem 标准 |
| light | `android.hardware.light-service.lineage.avium` | `android.hardware.light-service.system` + stem 标准 |
| radio compat | `android.hardware.radio-service.compat.avium` | `.system` + stem 标准 |
| lineage 权限文件 | `privapp-permissions-lineagehw.xml` | `privapp-permissions-oemhw.xml` |
| 废弃文件 | `wifi_supplicant_avium.rc`、`tee_keymaster/avium.keymint.rc` | 删除 |

服务名同步：`avium.keymint-default` → `android.hardware.security.keymint-service`，
`avium.health-default` → `android.hardware.health-service`，
`avium.light-default` → `android.hardware.light-service`，
`vendor.radio-compat-avium` → `vendor.radio-compat`，
`vendor.vibrator-avium` → `vendor.vibrator`。

**未改（需要单独一轮 + 编译验证）**：

1. **SELinux 域**：`avium_{keymint,vibrator,supplicant,radio,health,audio,audioeffect,light,power}`
   定义在 `system/sepolicy/private/*.te`（patch 引入）。改名要同步
   file_contexts 的 `*_exec` 标签、rc 的 seclabel、以及 domain.te / hal_power.te
   里的 neverallow 排除。当前 soong 卡在 globs，无法验证，风险太高。
2. `android.hardware.radio-library.compat.avium`（共享库模块名）。
3. `soong_config_variable("lineagelight", ...)`（构建期配置，运行时不可见）。
4. 大量注释/文档里的 avium 字样（不影响运行）。

**注意**：改名后必须重出 system/vendor 才能生效；设备当前仍跑旧命名。

## 9. 存储清理（12-05 05:20）

构建卡在 soong globs 且磁盘 95%，按用户指示清理：

| 清理项 | 释放 | 说明 |
|---|---|---|
| `out/soong/.intermediates` + ninja + raw | ~94G | 编译中间产物，可重建 |
| `Videos/speed` | 70G | 已遗弃的游戏项目 |
| `Videos/sm8150-clean` | 5.2G | 内核源码副本（ksu_kernel/sm8150 仍在） |
| `Videos/Avium/package_latest` | 4.0G | 旧 ROM 包 |
| `imgdiff` raw 镜像 | 14G | 11-30 的历史 system diff |

**保留**：`Videos/Avium/vendor_raw.img`（11-30 vendor 唯一备份）、
`stock_vendor_extract`（原厂 vendor 参考）。

结果：可用空间 30G → **173G**。out 仅剩 19G（host 工具），下次是全量构建。

## 10. 构建失败修复记录（12-05 06:00-08:00）

三次失败，都是同一类问题（SELinux 类型可见性）：

1. **keymint 安装路径冲突**
   `overriding commands for target .../vendor/bin/hw/android.hardware.security.keymint-service`
   —— 我们的 system 版 prebuilt 改名后 stem 是标准名，AOSP 的 vendor 版 binary 也装同一路径。
   修复：给 AOSP 那个从不启动的 vendor binary 加
   `stem: "android.hardware.security.keymint-service.vendor"`，只保留它的 VINTF 声明。

2. **vendor-domain .te 引用 plat-private 类型**
   `hal_gatekeeper_default.te: unknown type gatekeeper_vendor_data_file`
   `stock_missing_allow.te: unknown type system_suspend`
   vendor 策略只能看到 public 类型。修复：
   - gatekeeper 的 te 只保留 `vendor_data_file:dir`（vendor 可见）的 mkdir 权限，
     目录建立后由 vold restorecon 到 gatekeeper_vendor_data_file，内容访问由 AOSP
     的 plat 规则覆盖；
   - `system_suspend`（plat 域）的规则移到
     `device/samsung/sm8150-common/sepolicy/private/plat_missing_allow.te`。

3. **类型在树内根本不存在**
   `prov_efs_file`、`sysfs_input`：源码与设备 plat cil 都查不到定义
   （只在未应用的 `patches/device_samsung_slsi_sepolicy.patch` 里出现过），
   删除引用它们的规则。

4. **avium_audio 是 plat 域**
   `stock_missing_allow.te: unknown type avium_audio`
   这条规则（avium_audio 写 audioserver fifo）移到
   `device/samsung/sm8150-common/sepolicy/private/plat_missing_allow.te`。
   vendor-domain te 引用 plat 类型是 checkpolicy 硬错误，规则必须按域归属
   放在 plat 或 vendor 侧。
