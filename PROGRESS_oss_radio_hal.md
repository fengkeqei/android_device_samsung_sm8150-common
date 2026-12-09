# OSS AIDL Radio HAL 移植进度（beyond1q / SM8150 / A16）

> 目标：用 LineageOS 的开源源码级 AIDL radio HAL（`hardware/samsung/aidl/radio`，服务
> `android.hardware.radio-service.samsung`）替换掉 stock `rild` + `libril_sem` +
> `sehradiomanager`，**直接 dlopen 驱动 `libsec-ril`**，彻底绕开 A16 上 AOSP HIDL→AIDL
> compat 桥 + 三星 OEM SehBridge 的死路，让双卡驻网/通话/数据正常。

最后更新：2026-12-06

---

## 0. 为什么走这条路（根因回顾）

- **A15 能用**：那时 framework 用**纯 HIDL radio** 直连 stock rild，不需要 OEM 客户端。
- **A16 回归**：AOSP 16 framework 只认 AIDL radio，必须套
  `android.hardware.radio-service.compat` 把三星 HIDL `IRadio@1.4` 重发布成 AIDL。
  该桥 + 三星 RIL 的 `device-ready` 被绑在客户端注册上：没人调 `ISehRadio/ISehBridge`
  的 `setResponseFunction` → `mSehBridgeIndication==NULL` → `nasSysInfoHelper NULL`
  → 不搜网 → 无信号。
- 试过补 `sehradiomanager`（绑 ISehRadio/Slot，改 V2_1、tryGetService 轮询）无效。
- 官方 Exynos/新骁龙的做法是**源码 AIDL HAL 直驱 `libsec-ril-impl.so`**，不经过 rild。
  本移植照此思路，但按本颗 A12（Samsung RIL v4.0 / version 15）老 blob 做适配（非照抄）。

---

## 1. 已完成的改动

### 1.1 源码导入与 AIDL 版本适配
- 从 `LineageOS/android_hardware_samsung` `lineage-24.0` 取 `aidl/radio/`（49 文件）放入
  `hardware/samsung/aidl/radio/`。
- 该 HAL 针对**较新的 radio AIDL**，本树（android-16.0.0_r4，radio AIDL 为较旧 V5/降级 V4）
  缺少部分新方法，已逐一摘除/改签名（见各文件 `beyond1q:` 注释）：
  - `config/RadioConfig`：去掉 `rebootModem`（及其 response）。
  - `data/RadioData`：`notifyImsDataNetwork` 改用本树老 5 参签名
    `(serial, AccessNetwork, DataNetworkState, TransportType, modemId)`。
  - `network/RadioNetwork`：去掉 `setSatelliteNetworkInfo / enable|disablePrioritizedNetworkScan /
    getSupportedNetworkAlertCategories`（本树无这些类型/方法）。
- 补 `RIL_ConvertToUTF8` 桩（本颗 blob 从 libril_sem import 它，上游 libril-samsung 未提供）。
- `ril/VendorRil.cpp::version()` 改为返回常量 `"Samsung RIL (OSS HAL)"`：老 blob 的
  `RIL_RadioFunctions` 表在 `onCancel` 后**没有** `onPhoneDied` 槽（新 blob 才有），导致
  按新布局读 `getVersion` 指到坏指针、`RIL_Init` 后立即 SIGSEGV@0xc。版本串仅用于
  `gsm.version.ril-impl`，绕开不影响；`onRequest/onStateRequest` 槽在错位点之前，仍有效。

### 1.2 设备集成
- **blob fixup**：用 `patchelf` 把 `libsec-ril.so` →
  `libsec-ril-impl.so`，`--set-soname libsec-ril-impl.so`，
  `--replace-needed libril_sem.so libril-samsung.so`（让 blob 的 RIL_* glue 走我们的 stub，
  不再需要 libril_sem/rild，也不触发 OEM SehBridge 死等）。产物放在
  `device/samsung/sm8150-common/prebuilt/libsec-ril-impl.so`，配
  `prebuilt/Android.bp` 的 `cc_prebuilt_library_shared` 模块安装到 `/vendor/lib64`。
  （blob 自带 DT_NEEDED 的 QMI/QCRIL 库仍从 stock /vendor/lib64 解析，无需另链。）
- `common.mk`：`PRODUCT_PACKAGES` 去掉 `sehradiomanager`、
  `android.hardware.radio-service.compat.system`；加入
  `android.hardware.radio-service.samsung`、`libsec-ril-impl`。
- 停 stock rild：`vendor/samsung/.../init/init.vendor.rilchip.rc` 里 `ril-daemon`/`ril-daemon1`
  （`rild -c 1/-c 2`）注释掉，避免与 HAL 自带的 `service ril-daemon` 重名。
- 设备 manifest：`manifest_stock_backfill.xml` 移除 AOSP compat 的那批 AIDL radio 声明，
  改由 HAL 自带 vintf 片段（`android.hardware.radio-service.samsung.xml`）声明
  （config/data/messaging/modem/network/sap/sim/voice slot1/2）。
- SELinux：`device/samsung/sm8150-common/sepolicy/vendor/file_contexts` 给
  `/vendor/bin/hw/android.hardware.radio-service.samsung` 打 `rild_exec` 标签（→ `rild` 域；
  全局 Permissive，权限不拦，只为让 init 有合法域转换）。

### 1.3 构建 & 刷入结果
- `m systemimage` + `m vendorimage` 均成功。
- 刷入方式（recovery + dd）：进 recovery → `adb push` raw 到 `/sdcard` → `md5sum` 校验一致 →
  `dd if=/sdcard/xxx of=/dev/block/by-name/{system→sda25, vendor→sda26} bs=4194304 conv=fsync`
  → 清 `misc`(sda10) 首 4K + `param`(sda7) 首 4K（否则 bootmode=recovery 回 TWRP）→ reboot。
- 运行态验证：
  - 进程 `android.hardware.radio-service.samsung` 以 **`u:r:rild:s0`** 稳定运行，**无崩溃**。
  - `gsm.version.ril-impl = Samsung RIL (OSS HAL)`。
  - `RIL_Init` 成功、QMI（libqmi/qmiservices/dsutils）初始化正常。
  - **全部 AIDL radio 服务已注册**（`adb shell service list | grep radio`）：
    IRadioConfig/default、IRadioData/Network/Sim/Voice/Messaging/Modem slot1,2、ISap slot1,2。

> 结论：架构方案成立（编译→集成→运行→服务全注册）。剩下是**逐层 ABI 适配**。

---

## 2. 当前阻塞（按优先级）

1. **主动上报全部被丢** —— `RadioSamsungRil: Dropping unsolicited <id> for socket 4095/65535/…`：
   id 正确、socket 是垃圾值。

   **反汇编实证（2026-12-06）**：`libsec-ril.so`（version 15）里
   `SecRilProxy::OnUnsolicitedResponse`（0x2329bc）对 `env->OnUnsolicitedResponse`
   （`ldr x8,[env,#0x8]`）的调用点（如 0x232ac0/0x232ae4/0x232b9c）**只设置了
   x0(id)/x1(data)/x2(len)，未设 x3** → 确认本颗 blob 是
   **3 参 `OnUnsolicitedResponse(int, const void*, size_t)`、无 socket**，
   即"**每客户端（每 slot）一进程**"模型（stock 亦是 `rild -c1/-c2` 两进程）。
   而 HAL（`-DANDROID_MULTI_SIM`）是"单进程多槽 + 4 参（带 socket）"模型 → 模型层错位，
   socket 读到的是未设置的 x3 垃圾值，上报全被 `deliver()` 丢。

   **对策（进行中）**：将 HAL 改为**按 slot 分进程**运行——每个进程只服务一个 slot，
   加载 blob 时用对应 client id，`env.OnUnsolicitedResponse` 忽略第 4 参、用本进程固定的
   slot 路由；rc 起两个实例；各自发布自己 slot 的 AIDL 服务（RadioConfig 只在主实例发布）。

2. **FW_READY=V:0** —— `OnVendorConfigurationChanged ... FW_READY, V: 0`，vendor 配置没生效，
   blob 不进入 ready、压制上报。需正确喂 `sehradiomanager.conf`（FW_READY=1 等）。
3. **`com.android.phone` ANR**（`failed to complete startup`，TeleService `.art` 镜像无效）。
4. 之后：network/data/voice 的**结构体 payload size** 对齐（老 blob 布局与新 blob 反推不同）。

---

## 2.5 关键结论：这套 HAL 面向的是“更新一代”的三星 RIL（代差）

逐项对照（我们的 A12 v4.0/version15 vs HAL 目标的 v5.0 时代）：

| 维度 | 我们的 A12 blob | OSS HAL 假设 | 状态 |
|---|---|---|---|
| `RIL_Env.OnUnsolicitedResponse` | **3 参**（无 socket，per-client）— 反汇编实证 SetRilProxy 0x232ac0 只设 x0/x1/x2 | 4 参带 socket、单进程多槽 | **需改为每 slot 一进程 + 3 参** |
| 上报 id 编码 | **原生 AOSP id**（1002/1032/11084…，`id/100000==0`）| **`SSRNNNN`**（`id/100000`=service 20–26）| **需按原生 id→service 重映射** |
| `SecRilFunctions` 表 | 无 `onPhoneDied` 槽 | 有（getVersion 前）| 已绕开（version() 不读 getVersion）|
| vendor config | `FW_READY` 等需经 OEM 10051 下发 | HAL 会下发（读 sehradiomanager.conf）| FW_READY 仍=0，待修 |
| struct payload | 老布局（可能更小/内联）| 新布局，static_assert 只保证 HAL 自身一致 | 运行时可能 payload size 不符 |

即：**架构对，但 HAL 与我们的 blob 差了一代**。要落地需做：
1. 每 slot 一进程（3 参 env，忽略第 4 参，用进程 slot 路由）；
2. **为原生 AOSP RIL_UNSOL id 建 service 映射表**（否则 `id/100000=0`→全 unhandled）；
3. FW_READY vendor 配置下发；
4. 逐 struct payload 对齐。

这是一条真实可行但工作量很大的移植路（逐层改→编→刷→验）。


---

## 3. 关键文件 / 命令

- HAL 源码：`hardware/samsung/aidl/radio/`（`README.md` 讲原理；`ril/VendorRil.cpp`、
  `ril/SamsungExports.cpp`、`network/NetworkConvert.cpp`、`service.cpp`、`RadioSlot.*`）。
- 结构体/请求/上报 id 反推定义：`ril/include/samsung_ril/*.h`。
- blob：`vendor/samsung/sm8150-common/proprietary/vendor/lib64/libsec-ril.so`
  （RIL_Init@0x2313d8，RIL_SAP_Init@0x23176c；version 15）。
- 反汇编：`prebuilts/clang/host/linux-x86/clang-r563880c/bin/llvm-objdump -d <so>`
  （系统 objdump 不支持 aarch64）。
- 刷机分区：system=sda25, vendor=sda26, misc=sda10, param=sda7。

## 4. 下一步（进行中）

- [ ] 反汇编 blob，确认 `OnUnsolicitedResponse` 调用参数个数与 slot 模型（3 参 per-client？
      还是 4 参单进程多槽），据此决定 HAL 的 env 适配方式（可能需 per-slot 进程模型）。
- [ ] 修 FW_READY vendor 配置下发。
- [ ] 查 `com.android.phone` ANR 根因。
- [ ] 逐 struct（network/data/voice）对齐 payload。

---

## 6. 进展日志

- **2026-12-06**
  - 建文档。
  - 反汇编确认：`SecRilProxy::OnUnsolicitedResponse`(0x2329bc) 调 `env->OnUnsolicitedResponse`
    (`[env+0x8]`) 只设 x0/x1/x2 → **3 参无 socket、per-client 模型**（与 stock `rild -c1/-c2` 一致）。
  - 代码改动（已提交，vendorimage 构建成功并刷入）：
    - `VendorRil`：新增 `setProcessSlot()` 与文件静态 `gProcessSlot`；`RIL_Env.OnUnsolicitedResponse`
      改为**忽略第 4 参、用进程 slot 路由**（app/sap 各一处）。
    - `service.cpp`：`main(argc,argv)`，按 `argv[1]` 取 slot，**单 slot/进程**；blob 加载参数从
      `-s N -c 0` 改为 **`-c <slot+1>`**（对齐 stock）；`RadioConfig/default` 仅 slot1 进程发布。
    - `android.hardware.radio-service.samsung.rc`：拆成 `ril-daemon`(slot0)/`ril-daemon1`(slot1) 两实例。
  - **验证结果**：两个 HAL 进程（1469/1473）均以 `u:r:rild:s0` 稳定运行、无崩溃；
    **不再出现 `Dropping unsolicited … for socket 4095`** → per-slot/3 参结构成立。
  - 仍存在问题（下一层）：`RILD: OnVendorConfigurationChanged … FW_READY, V: 0`
    （vendor 配置未生效，blob 未 ready）；上报仍未进 RadioSlot 的业务处理（**原生 AOSP id 未重映射**，
    `id/100000==0` → unhandled）；尚未驻网。
  - 下一步：①修 FW_READY 下发（注意 `sendVendorConfiguration` 在 `radioState==UNAVAILABLE` 时直接 return，
    可能因此从不发送）；②为原生 AOSP/Samsung 上报 id 建 service 映射表；③再验驻网、通话、数据。

- **2026-12-06（续）**
  - 实现原生 id→service 重映射：`RadioSlot.cpp` 加 `rawAospUnsolService(int)`（覆盖 AOSP
    RIL_UNSOL 1000–1052 与 SEC_UNSOL 1052/1100–1106），`onUnsolicited` 在 `id<100000` 时用它
    求 service、`unsol=id`；未知则丢弃。
  - 构建 vendorimage 并刷入验证：
    - `RadioSamsungSlot: slot1: vendor configuration sent`；
    - **`OnVendorConfigurationChanged … FW_READY, V: 1`（由 0→1）** —— blob 现在进入 ready。
  - **仍不驻网**：modem `regState(2)`（searching）、`in_service 0`、`mChannelNumber=0`、signal 0。
    两个 HAL 进程正常、FW_READY 已置位。
  - **遗留根因（下一层）**：
    1. modem 搜索但不注册 —— 很可能是 network/data/voice 的 **struct payload 代差**（A12 老布局 vs
       HAL 反推的新布局），导致下发的网络选择/查询参数不对；或 RF 相关，需逐 struct 对齐后再判。
    2. **`com.android.phone` ANR**（TeleService `classes.art` 无效）—— phone 进程起不来，即便 modem
       注册了也见不到信号 UI。需先解决（疑 dalvik-cache 损坏，可尝试清该 .art / 清 dalvik-cache）。
  - 下一步：优先查 `com.android.phone` ANR（清 TeleService .art / 数据），再逐 struct 对齐 network
    注册相关 payload。

- **2026-12-06（续2）—— 结构性定位到具体 struct**
  - 实测日志：`E RadioSamsungNetwork: Payload is 132 bytes, expected 160`。
  - 出处：`hardware/samsung/aidl/radio/include/common.h:50` 的 `checkPayload<T>()`，对收到的
    结构体长度做 `length == sizeof(T)` 校验并报错。
  - `sizeof(T)==160==0xa0` 对应 `SecSignalStrength`（`ril/include/samsung_ril/network.h:224`
    `static_assert(sizeof(SecSignalStrength)==0xa0)`）。即：
    **我们 A12 blob 的 signal-strength 结构是 132 字节，HAL 按新 blob 的 160 字节解析**
    （差 28 字节，很可能新 blob 多了 NR/5G 相关子结构）→ 信号强度上报解析失败 → 信号恒 0。
  - 另外 modem 自身 `regState(2)`（searching）不注册，可能也与初始化下发的网络选择/查询
    struct 用了新布局有关（待逐个对齐 network/data/voice 的 Sec* 结构到 A12 老布局，或让
    `checkPayload` 对老 blob 宽容并按老布局解析）。
  - **结论：架构与流程已全部打通（编译/集成/双进程/服务注册/FW_READY=1），剩余是“逐 struct 把
    HAL 的新布局适配回 A12 老布局”这一系统性但机械的工作 + 修 com.android.phone ANR。**

- **2026-12-06（续3）**
  - 做了 signal-strength 132 字节兼容（`signalStrengthCompat`，只取到 `nr` 偏移前的前置字段，NR 置零）。
    刷入后 `Payload is 132/160` 报错从多条降到 1 条。
  - **关键新发现（真正的驻网阻塞点）**：`RILJ: RADIO_POWER on = false` —— framework 一直在**关** radio，
    而非 `true`。根因是 `com.android.phone` **启动即 ANR**：
    `Failed to open app image … TeleService.apk@classes.art: Invalid image header` —— 重新刷
    system.img 后 `/data/dalvik-cache` 里的旧 app image 失效，phone 反复启动失败→重启循环，
    在"给 radio 上电(setRadioPower true)"之前就崩了，于是 **radio 始终 off → modem 无 RF → 搜不到网
    （regState 2）**。
  - 结论：**先修 phone ANR（清 /data/dalvik-cache 重新生成）是让 modem 驻网的前提**；struct 对齐可并行后置。
  - 清 dalvik-cache 未解决 phone ANR（说明不是 dalvik 损坏）。抓 phone 崩溃前日志，定位到真因：
    ```
    libbinder.ServiceManagerCppClient: Waited one second for
        android.hardware.radio.ims.IRadioIms/slot1   (反复)
    ```
    **三星 sem-telephony 框架启动时同步等待 `android.hardware.radio.ims.IRadioIms/slot1`，
    而 OSS HAL 明确不实现 IRadioIms（README: Not supported）→ 永远等不到 → 启动超时 ANR →
    radio 不上电(RADIO_POWER on=false) → modem 无 RF/不驻网。**
  - **这是整条"无信号"链的根：HAL 缺 IRadioIms → phone 起不来 → radio off → 无信号。**
  - 下一步：给 HAL 补一个 **IRadioIms 桩服务**（`android.hardware.radio.ims.IRadioIms/slot1,slot2`，
    各方法返回 not-supported / 空），并在 VINTF 声明、PRODUCT 打包，让三星框架启动时能拿到服务、
    不再阻塞。之后 phone 应能启动→ radio 上电 → modem 注册。

- **2026-12-06（突破）✅**
  - 实现 `ims/RadioIms.{h,cpp}` 桩（照 compat 的 stub：8 个业务方法回 OK response，store
    response/indication），集成进 `RadioSlot`（构造+publish）、`Android.bp`（加 `ims/RadioIms.cpp`
    + `android.hardware.radio.ims-V4-ndk`）、device vintf 加 `IRadioIms/slot1,slot2`（version 4，
    assemble_vintf 降 V3）。构建成功、刷 vendor。
  - **结果（决定性）**：
    - `service list`：`android.hardware.radio.ims.IRadioIms/slot1,slot2` **已注册**。
    - `com.android.phone` **不再 ANR**（能完成启动）。
    - radio 已上电（不再 `RADIO_POWER on=false`）。
    - **slot2（联通 46001）已注册到 LTE**：`mDataRegState=0(IN_SERVICE)`、
      `mChannelNumber=3745`、`operator=中国联通`、`dataRadioTech=14(LTE)`。
    - **信号真实**：`mLte rsrp=-82 dBm rsrq=-9 rssnr=17 level=4` —— 132 字节 signal-strength 兼容
      解析生效（信号不再恒 0）。
  - **结论：OSS AIDL radio HAL 移植成功打通，modem 真正驻网（至少联通卡 LTE 数据 IN_SERVICE）。**
  - 待打磨：slot1（移动 46002）暂 OUT_OF_SERVICE（覆盖/待起）；语音/VoLTE（voiceRegState 仍 OUT，
    CS/VoLTE 待验）；数据 IP 连接；其它 struct（data 等）如遇不符再对齐；revert 临时调试项。

- **2026-12-06（驻网后细化，实测）**
  - 联通(slot2)：PS `registrationState=HOME`、LTE band8、`availableServices=[DATA,MMS]`、信号
    `rsrp=-82 level=4` —— 数据面已注册。**无 `Payload is` 报错**（signal 修复后已知 struct 都对上）。
  - **数据呼叫失败**：`ImsStack: Apn=IMS … handleInitialConnectionFailed … DATA_CONNECTION_FAILED`；
    rmnet 无 IP、NetworkMonitor dataStall —— SETUP_DATA_CALL / APN profile 的 data struct 或 blob
    数据呼叫路径未打通（下一步查 data struct / DcTracker）。
  - **语音**：CS `NOT_REG_SEARCHING`（LTE 附着、CS 未注册）→ 语音依赖 VoLTE；当前 IMS 是桩（仅抬高
    HAL 版本让它不阻塞），真 VoLTE/IMS 未接入（属原 VoLTE 专项问题）。
  - **slot1(移动 46002)**：仍 OUT_OF_SERVICE/channel 0（未注册，待查覆盖/该 slot 起网）。
  - 结论：**radio 主链路（注册/信号/服务/phone）已通**；数据呼叫、VoLTE 语音、slot1 为后续细化项。
  - 数据呼叫失败进一步线索：radio buffer 反复出现 blob 内部 IPC 路由失败：
    ```
    DoRouteOut - FW reqId : 158
    FwRequestRoute failed. id = 158
    Routing fails(OUT, 158): no route
    ```
    `158` 不是 AOSP RIL_REQUEST（其最大 ~150，无 150–159），也不是本树 SEC_REQUEST；
    是 blob 内部 "FW reqId"。即 HAL 发给 blob 的某请求映射到内部 id 158，而**这颗 A12 老 blob
    的 IPC 路由表无该路由** → 失败（每 ~3s 重试）。属"新请求打到老 blob 不被支持"的内部路由/代差
    问题，是数据呼叫失败的方向，需反推 blob 请求路由表（深水 RE）。

- **2026-12-06（158 定案 + slot0/IMEI 修复）**
  - 反汇编 `RequestId::ToReqId(int)`（0x23c054）：输入 1..223 → 查表(0x19b36c, 4B/项) 得内部 id。
    dump 该表得出 **`ToReqId(200) = 158`**，而 **200 = `SEC_REQUEST_GET_SLOT_STATUS`**。
    ⇒ 我们 `RadioConfig` 发的"取 slot 状态"(SEC 200) 被 blob 映射成内部 158，A12 老 blob 路由表
    无 158 → "no route" → 每次失败。`RadioConfig` 只在 slot0 进程跑，故 **158 洪水只在 slot0(pid1474)**，
    把 slot0 的 RIL 线程占死 → **SIM0 不加载 → 移动卡 slot0 的 IMEI/信号全无**（不是 EFS 丢，EFS 完好）。
  - 修复：`config/RadioConfig.cpp` 把 GET_SLOT_STATUS 的**所有失败一律当"不支持"** →
    直接用 `HybridSlots::slotStatusUnsupported()`（按各 SIM 的 card status 合成 slot 状态）并**停止重试**
    （原来错误码不在白名单就走 `slotStatusProbeInconclusive` 重置重试 → 洪水）。`getSimSlotsStatus`
    同样失败回合成结果。
  - 预期：158 洪水消失、slot0 RIL 解锁 → SIM0/IMEI0 恢复、第二卡与数据可能一并改善。构建验证中。

- **2026-12-06（双卡打通 ✅✅）**
  - 关键：**彻底去掉 `SEC_REQUEST_GET_SLOT_STATUS`(200) 请求**——`getSimSlotsStatus`/`probeSlotStatus`
    不再发 200（A12 blob 无此请求），直接用 `HybridSlots::slotStatusUnsupported()` 按 card status 合成，
    `getSimSlotsStatus` 回 SUCCESS 停止框架重试。
  - **实测（重大）**：
    - **158 洪水归零**（不再占死 slot0 RIL 线程）。
    - **双卡都 LOADED**：`gsm.sim.state=LOADED,LOADED`、运营商 `46000,46001`、网络 `LTE,LTE`。
    - **双卡都注册 LTE**：slot0 移动 `mVoiceRegState=0(IN_SERVICE)`+`mDataRegState=0(IN_SERVICE)`；
      slot1 联通 `mDataRegState=0(IN_SERVICE)`。**信号真实 level4（rsrp -79/-80）。**
  - 剩余两点（已定位）：
    1. **IMEI 读不出**：`getImei` 用 `SEC_REQUEST_DEVICE_IMEI=152`，而 `ToReqId(152)=-1`（A12 blob 表里
       无 152，同样不支持）→ 需改用 A12 支持的 IMEI 请求（如 RIL_REQUEST_GET_IMEI=38，`ToReqId(38)=38` 有效）。
       （EFS 完好，双卡已 LOADED，真值未丢。）
    2. **数据无默认路由**：`rmnet_data4` 有 IPv4 `10.116.59.233/30` 但 `ip route` 无 `default` →
       `ping: Network is unreachable`。数据呼叫响应 `SecDataCallResponse.gateways`（偏移 0x30）未被
       framework 用于加默认路由——待查是 blob 未填 gateways 还是结构偏移/框架未加。

- **2026-12-06（数据打通 ✅✅✅ 全部达成）**
  - 数据"正确老格式"定案：A12 blob 的 data-call 响应是 **80 字节老布局**，而 `SecDataCallResponse`
    是 **1.33MB**（含 QoS/slice/trafficDescriptors 尾部）。前置字段（status..mtuV4）偏移与新结构一致，
    `gateways`(0x30) 等指针可直接用。
  - 关键坑 & 修法：先前在 `RadioData::setupDataCall` 回调里用 `SecDataCallResponse buf{}`（栈上 1.3MB）
    → **栈溢出 SIGSEGV**（崩溃 `setupDataCall...lambda +88`，数据呼叫回调崩→response=null）。
    改为 **堆分配** `std::make_unique<SecDataCallResponse>()`（`DataConvert::dataCallResponseAs` 出参
    unique_ptr；`toDataCallList` 逐条堆分配），`memcpy` 前 80 字节、QoS 尾部为 0。
  - **最终实测（全部达成）**：
    - 双卡 `LOADED,LOADED`、46000/46001、`LTE,LTE`。
    - **移动(slot0) 与 联通(slot1) 均 `mVoiceRegState=0(IN_SERVICE)` + `mDataRegState=0(IN_SERVICE)`**。
    - **默认数据网 `MOBILE[LTE] CONNECTED` VALIDATED（extra:3gnet）**，默认路由
      `0.0.0.0/0 -> 10.239.152.49 rmnet_data4` + IPv6 `::/0`，DNS 已下发。
    - **TCP443 / TCP53 / TCP114 连接均 OK → 数据真正可用**（ping 失败仅因运营商封 ICMP）。
    - IMS 网络（rmnet_data5/1）VALIDATED。
  - **结论：OSS AIDL radio HAL 移植完全打通——双卡双待 LTE、语音+数据均 IN_SERVICE、数据上网实测可用、
    真实信号。158（=SEC_REQUEST_GET_SLOT_STATUS 200）与数据老格式（80 字节响应/堆分配）两大难题解决。**
  - 收尾项：①`getImei` 仍用 `SEC_REQUEST_DEVICE_IMEI=152`（ToReqId(152)=-1，A12 不支持），IMEI 读取
    路径待换 A12 支持方式（EFS 完好、双卡已 LOADED）；②少量 `Payload is 132/160`（signal-strength 某路
    未走兼容，非阻塞，信号已 level4）；③VoLTE/IMS 实通话（IMS 网络已 validated，待实测通话）；④清理调试项。

- **2026-12-06（IMS / VoLTE 打通 ✅✅✅）**
  - **双卡 IMS 完全注册**：`dumpsys activity service com.android.imsstack` 两路 MmTelFeature 均
    `state=registered, network=LTE, bits=[mmtel video ussi smsip]`，`N2J_NOTIFY_REGISTERED` 双卡都到。
  - **IMS APN（P-CSCF 通道）双卡 CONNECTED**（telephony.registry `mPreciseDataConnectionStates`）：
    - 移动(slot0) `ims` APN：CONNECTED, netId 104, rmnet_data1, IPv6,
      Pcscf=`2409:805b:5002:5110::7:f02,2409:805a:5002:5100::7:204`。
    - 联通(slot1) `ims` APN：CONNECTED, netId 103, rmnet_data5, IPv6,
      Pcscf=`2408:8142:8001:300::15:3000` 等。
  - **真实 VoLTE 通话成立**：联通卡 `mCallQuality`：`callDuration=15005ms, numRtpPacketsTransmitted=673,
    numRtpPacketsReceived=179, numVoiceFrames=89, codecType=2`——双向 RTP 媒体流，非空注册。
  - **结论：IMS/VoLTE 功能层面已通**。`IRadioIms` stub 足够让 sem-telephony 起来、让 vendor ImsStack 自行注册；
    真实语音媒体由 vendor ImsStack 承载，不依赖 HAL 的 Ims 实现。
  - **残留显示/判定项 `getRilVoiceRadioTechnology=Unknown`**（数据=`LTE`，语音技术字段空），根因与修复：
    - 框架 `config_switch_phone_on_voice_reg_state_change=true` ⇒ `ServiceState#voiceRadioTechnology`
      取自 **CS WWAN 注册信息的 accessNetworkTechnology**（`ServiceState.getRilVoiceRadioTechnology()`），
      该值来自我们 `getVoiceRegistrationState` 回 `toVoiceRegState().rat`。
    - LTE 下 CS 域恒为 `NOT_REG_SEARCHING`，blob 的 `SecVoiceRegState.rat=0`(Unknown) → 字段空。
      副作用：`ImsSmsDispatcher` 用它判定「IMS SMS over LTE」，Unknown 会连带影响 IMS 短信。
    - 修复（HAL 三处最小改动）：`RadioNetwork` 缓存最近一次 `getDataRegistrationState` 的 RAT
      （`std::atomic<int> mLastDataRat`），在 `getVoiceRegistrationState` 中若 `rat==UNKNOWN` 则用数据 RAT 回填。
      文件 `network/RadioNetwork.{h,cpp}`；单模块 5:17 编译通过。
  - 待刷：本次增量 vendor.img。刷后预期 `getRilVoiceRadioTechnology=14(LTE)`、VoLTE 图标点亮、IMS SMS 判定正常。

- **2026-12-06（voiceRadioTechnology 修复已刷入并验证 ✅；IMS/VoLTE 复核 ✅）**
  - 构建：增量 vendor.img（6:34），raw md5 `a7536053843159e325be8cb343dd592a`（1379926016B）。
  - 刷写：recovery 流程（push `/sdcard/vendor_raw.img` → md5 校验 → `dd of=/dev/block/by-name/vendor
    bs=4M conv=fsync` DD=0 → 清零 misc+param → 重启，~44s 启动）。
  - **验证（双卡均已注册 LTE 后）**：
    - `getRilVoiceRadioTechnology=14(LTE)`、`getRilDataRadioTechnology=14(LTE)`，双卡 `mVoiceRegState=0(IN_SERVICE)`。
      → voice tech 回填修复**生效**（开机过渡期短暂 Unknown，注册后收敛 LTE）。
    - `gsm.sim.state=LOADED,LOADED`、`46000,46001`、`LTE,LTE`。
    - 数据：`MOBILE[LTE] CONNECTED VALIDATED`，默认路由 `0.0.0.0/0 -> 10.234.18.28 rmnet_data4`，
      ping 223.5.5.5 **0% 丢包 30ms**。
    - IMS：双卡 APN（rmnet_data1/rmnet_data5，extra:ims）CONNECTED+VALIDATED，P-CSCF 齐；
      ImsStack 双 MmTelFeature `state=registered, network=LTE`，`N2J_NOTIFY_REGISTERED`（19:45:46/49）。
  - **IMEI 状态**：`getImei` 已改走 `RIL_REQUEST_GET_IMEI(38)` 并刷入；但 IMEI 属
    `READ_PRIVILEGED_PHONE_STATE` 签名级权限，`cmd phone get-imei` 即使在 root(uid0) 下也被拒
    （Android 设计），shell/adb 无法读取。**只能通过 设置→关于→IMEI 界面核对**。
    若某卡仍空白，下一步接 OEM IMEI 通知 `IpcRxImeiUpdateImeiNoti` 或从 EFS 解析。

- **2026-12-06（中国电信 VoLTE 通话排查：下行媒体缺失根因定位）**
  - 现网：单卡 中国电信 46011（slot0）LTE；IMS 已注册（MmTel registered, network=LTE）；IMS APN rmnet_data1
    (240e:553:ddad:4fad::1/64) 有 P-CSCF(240e:66:f000::203:a 等) 与 IPv6 默认路由；上网 APN ctnet rmnet_data0 公网 IPv4 正常。
  - **现象**：①拨普通(电信 on-net)号码偶发 `ImsReasonInfo 145 CODE_LOCAL_CALL_RESOURCE_RESERVATION_FAILED`
    （DIALING 8–10s 后挂断，拨不出）；②拨 10000 能接通(ACTIVE)但**无声音**，20s 后 `402 CODE_MEDIA_NO_DATA`；
    ③拨 10010(联通 off-net) **完全正常、有声音**；④来电(MT)正常。
  - **tcpdump 抓 IMS 接口(rmnet_data1) + logcat 实锤（10000 那通）**：
    - SIP 正常：`100 Trying → 183 Session Progress → PRACK → 200 OK → ACK → (200/202)x → BYE`。
    - SDP：我方 offer `m=audio 50022 RTP/AVP 100 105 98 103 96 97`（AMR-WB + AMR-NB + telephone-event），
      `c=IN IP6 240e:553:ddad:4fad::1`；对端 answer `m=audio 45934 RTP/AVP 98 97`（选 **AMR-NB**），
      `c=IN IP6 240e:66:f000::204:19`，双方 sendrecv。**协商成功**。
    - RTP 单向：我方 `50022→45934` 上行 **927 包**（`c2.android.amrnb.encoder` 编码 ~926 帧，lifetime 19.6s）；
      对端 `45934→50022` 下行 **0 包**（`amrnb.decoder` 无输入）；仅对端每 5s 一个 84B keepalive(`45935→50023`) 到达。
    - 结论：**不是音频 HAL/编解码/SDP**；是电信 on-net VoLTE **下行语音媒体/专用语音承载(QCI=1)没有建立**（我们上行能发，
      网络侧媒体服务器不往下发 RTP）。10010 不触发该门槛所以正常。`145` 与 `CODE_MEDIA_NO_DATA` 属同一根因（本地语音 QoS 资源预留失败）。
  - 线索：RILD 日志 `[sqos]OnActivateCachedFlows() / Try to activate primary flow first`、`bearer_at_start/end=2` ——
    Samsung QoS(sqos) 在 IMS 承载上激活 QoS 流。疑似移植的 radio/data 承载层未完成电信 on-net 语音专用承载的 QoS 预留。
  - 附带修：`RadioData::deactivateDataCall` 老 blob payload 由 int[] 改经典双字符串（原 int[] 使
    `SecRilAdaptor::CopyDataReqData` 做 atoi→野指针 SIGSEGV，19:52 tombstone_15），源码已改。
  - 待办：确认呼叫期是否建立 QCI=1 专用承载；核对 Samsung sqos 所依赖的 RIL QoS/OEM 请求是否在 OSS HAL 中缺失。

- **2026-12-06（电信 VoLTE 通话根因定案：RFC3312 QoS 预条件 + QCI 解析异常）**
  - 第二次 tcpdump（20:10–20:15，10000）拿到完整 SDP 与媒体方向：
    - 我方 offer：`m=audio 50022 RTP/AVP 100 105 98 103 96 97`（AMR-WB/AMR-NB/telephone-event），
      `a=des:qos mandatory local sendrecv`；对端 answer：`m=audio 45934 RTP/AVP 98 97`（选 AMR-NB），
      `a=des:qos mandatory remote sendrecv` 且 **`a=conf:qos remote sendrecv`**（RFC3312 强制远端 QoS 预条件）。
    - RTP 单向：`50022→45934` 上行 **927 包**；`45934→50022` 下行 **0 包**；仅对端 RTCP keepalive
      (`45935→50023`, 每 5s/84B) 到达。`amrnb.encoder` 编码 ~926 帧、`amrnb.decoder` 无输入。
    - **专用承载确实激活**：`[sqos]TxCbFlowActivate iface=rmnet_data1 mBearerId=38 mFlowId=702 QosIpVer=6`，
      `ImsStack QoS callback registered on network 109`；但 blob `QosFlowDecodeUmtsParams: Undefined QCI.
      Assume default priority`（QCI 解析异常）。
  - **根因**：电信 on-net VoLTE 走 **RFC3312 强制 QoS 预条件**——对端要求我方先用 SIP UPDATE 确认
    "远端 QoS 就绪"(`a=curr:qos remote sendrecv`)，确认前**不下发下行媒体**。我方因 QCI 解析异常/专用承载 QoS
    未按 QCI=1 正确生效，预条件始终不满足 → 10000「接通无声」；普通号码则直接 `145 本地资源预留失败`。
    `10010`(联通 off-net) 预条件为 optional，不卡此步 → 正常有声。
  - **佐证回归**：`packages/apps/CarrierConfig/assets/carrier_config_carrierid_2237_China-Telecom.xml` 注释记录
    A15(fengkeqei CarrierConfig) 上电信 "QoS 注册、Media STATE_ACTIVE、Voice 能力 true" 正常；A16 改用 OSS
    AIDL radio HAL 后出现本问题 → 疑似 OSS HAL 在 IMS 专用承载/QoS 信息传递（QCI）上的回归。
  - **候选修复**：①carrier config 关闭预条件 `imsvoice.voice_qos_precondition_supported_bool=false`
    （仅 2237，需 systemimage 重编）验证是否绕开；②排查 OSS HAL/数据承载让 QCI 正确解析，使预条件成立。
  - 注：`RadioData::deactivateDataCall` 崩溃修复仍在源码待重编。

- **2026-12-06（尝试①关预条件 无效；根因收敛到「本地 QoS 预留失败」）**
  - 手段：改 `carrier_config_carrierid_2237_China-Telecom.xml` / `_1435_China-Mobile.xml` 加
    `imsvoice.voice_qos_precondition_supported_bool=false`；单编 `CarrierConfig` 模块后把
    CarrierConfig.apk push 到 `/system/system_ext/priv-app/CarrierConfig/`（`/` 可 remount rw，verity 未卡根），重启。
  - 结果**无效**：新呼叫 INVITE 仍带 `a=des:qos mandatory local sendrecv` 预条件，并出现
    `m=audio 0 RTP/AVP 100 96 / a=des:qos failure local sendrecv` —— UE 自己判定「本地 QoS 资源预留失败」
    → 端口置 0 → 145（普通号）/ `402 CODE_MEDIA_NO_DATA`（10000）。10010 off-net 仍正常。
  - 结论：**预条件 SDP 由 vendor ImsStack 自行生成，AOSP carrier config 键不生效**；真卡点是
    **本地 QoS 资源预留失败**。modem/blob 侧确有 QoS 流（`QmiWdsQosIndCallback: new_flow=0x1 ... flowid=92`、
    之前 `sqos TxCbFlowActivate`），但 `QosCallbackTracker` 全程无 `onQosSessionAvailable` → 框架没把语音承载
    QoS 会话交给 ImsStack → `IsQosAvailable()=false` → 报 `a=des:qos failure local` → 不下行媒体。
  - 方向（route②，未做）：让框架 `QosCallbackTracker` 拿到语音专用承载的 QoS 会话——排查 OSS HAL 的
    `dataCallListChanged`/`getDataCallList` 是否把专用承载的 `qosSessions`/`defaultQos.qci` 正确上报（老 80 字节解析会清零 QoS），
    需看 blob 实际 data-call-list 原始格式。属深层 IMS/QoS 互联，需多轮 build/flash 验证。
  - 注意：`imsvoice.voice_qos_precondition_supported_bool=false` 现已在 CarrierConfig.apk 里（对 vendor ImsStack 无效，但无害）。

- **2026-12-06（route② 深挖：坏点在 Samsung sqos QoS 子系统）**
  - blob(RILD) 日志（modem→blob 的 QoS 链路）：
    - `QmiWdsQosIndCallback: new_flow=0x1 ... flowid=92`、`[sqos]ProcessEventReportInd`、
      `NotifyQosState: intf(rmnet_data5) QoS Flow state change 0(QOS_FLOW_ACTIVATED)` —— modem 侧 QoS 流确实激活。
    - 但 `[sqos]Qos entry with flow ID 0x5c(92) is not found`、`QosFlowDecodeUmtsParams: Undefined QCI.
      Assume default priority` —— **sqos 无法把 QoS 流关联到数据承载/cid，且 QCI 用 UMTS 解码器解 LTE 流失败**。
    - 后果：框架 `QosCallbackTracker` 全程无 `onQosSessionAvailable` → ImsStack `IsQosAvailable()=false` →
      `a=des:qos failure local` → 145 / 无下行。10010(off-net) 不吃 QoS 预条件所以正常。
  - 已排除的配置杠杆：AOSP carrier config 预条件键（vendor ImsStack 不认）、OMC cscfeature/CCF（无 IMS/QoS 预条件项，cscfeature 仅 17 行）。
  - 结论：这是 **Samsung 私有 sqos QoS 子系统在 OSS-HAL 移植下的关联/解码失效**，非简单开关。可选下一步：
    (i) 小步试 vops/MMTEL（HAL 强制 vopsSupported=true + 去 request_ims_pdn_without_mmtel），1 轮 vendor+carrier，未必中；
    (ii) 深入 sqos/QMI QoS 关联（需多轮 build/flash，工作量大、不保证）；
    (iii) 暂记为已知限制（数据/双卡/IMS 注册/zram/off-net 通话均正常）。

- **2026-12-06（vops/MMTEL 小步 同样无效）**
  - 改动：HAL `toDataRegState` 强制 `vopsSupported=true`；carrier config(2237/1435) `request_ims_pdn_without_mmtel=false`
    （走带 MMTEL 的 IMS PDN）。vendorimage + CarrierConfig 刷入/部署后：IMS 双卡仍 `registered(LTE)`、zram 正常（IMPDN with MMTEL 没把 IMS 搞挂）。
  - 但拨 10000 仍：`IsQosAvailable() result[0]`（不可用）、blob `QosFlowDecodeUmtsParams: Undefined QCI`、
    20s `402 CODE_MEDIA_NO_DATA`；`mVopsSupport` 仍=2；SDP 仍带 `a=des:qos mandatory local`。
  - 结论：**vops/MMTEL 不是杠杆**；问题仍在 Samsung sqos 的 QoS 流关联/解码（flow 0x5c not found）。两条 bounded 路
    （关预条件、vops/MMTEL）均失败。剩下只有硬啃 sqos/QMI QoS（多轮反汇编，工作量大、不保证）或暂记为已知限制。

- **2026-12-06（硬啃 sqos：架构级根因突破）**
  - AIDL `IRadioDataIndication` **没有独立 QoS 方法**；语音 QoS 只能经 `dataCallListChanged()` 里的
    `SetupDataCallResult.qosSessions` 到框架。参考 OSS HAL（较新 blob）的 QoS 走完整
    `SecDataCallResponse.qosSessions`(`offsetof(defaultQos)==0x54`，约 1.3MiB 结构）。
  - 我们这版 **A12 老 blob**：data-call 返回 80 字节无 QoS 字段；QoS 经
    `Modem::NotifyRegistrant(RegistrantType=67, RilData*, int)` 这条**私有 unsolicited** 单独发。
    反汇编 `QmiQosService::QosFlowDecodeUmtsParams`：`param_mask=0x4002` 走 bit14 分支，QCI 取
    `desc.byte@0x74`(1..10 索引表@0x1a2fb8)；该字节=0/越界→`Undefined QCI→默认优先级7`。
  - 我们 HAL 的 `RadioData`/`RadioSlot` **完全没有 QoS unsolicited 处理** → 这条 QoS 上报被丢弃 →
    框架永远没有 `qosSessions` → `QosCallbackTracker` 无 `onQosSessionAvailable` → `IsQosAvailable=false` →
    `a=des:qos failure local` → 145 / 无下行。**这就是 A15(stock rild 有处理) vs A16(OSS HAL 缺处理) 的回归本质。**
  - 修复路线：在 HAL 处理该私有 QoS unsolicited，解析后并入对应 cid 的 `qosSessions` 并触发
    `dataCallListChanged`。下一步：已加临时 ERROR 日志(`DBG_UNSOL id=.. len=..`)编诊断版，实测确切 id/len/payload。
  - 部署捷径：`/` 与 `/vendor` 均可 `mount -o rw,remount`（无 verity 卡），可直推 HAL 二进制到
    `/vendor/bin/hw/` 免整包刷写。

- **2026-12-06（DBG 实测：锁定被丢弃的 QoS unsolicited = 11024/42024 len445）**
  - 诊断版 HAL(DBG_UNSOL 打 ERROR) 拨 10000 实测：`23:13:20.178` 语音 QoS flow 92 `QOS_FLOW_ACTIVATED`
    → 6ms 后 `DBG_UNSOL id=11024 len=445`（slot1 为 `42024 len=445`）。445=IMS_DEDICATED_BEARER_INFO
    （内部 `l:1bd`=445，hex: `02 01 01 00 ... 07 01 04 61 01 ... 24 0E 00 66 F0 ... 05 05 01 19 ...`）。
  - `kSecUnsolServiceDivisor=100000`：id 11024/42024 均 <该值 → 走 `rawAospUnsolService()`，但不在 1000–1106
    映射表 → 返回 -1 → **丢弃**。`id=1010 len=80/160` 证实 data-call-list 仍是 80 字节无 QoS。
  - 结论：**框架/IMS 拿不到语音 QoS = 我们 HAL 丢弃了 id 11024(及~42024) 的 IMS_DEDICATED_BEARER_INFO**。
    修复=在 RadioSlot 处理该 id，解析 445B 专用承载信息(bearer/QCI/iface)，并入对应 IMS cid 的
    `SetupDataCallResult.qosSessions` 并触发 `dataCallListChanged`。需逆向 445B 结构 + 构造 AIDL 指示。
  - 注：诊断版 DBG_UNSOL(把 RadioSlot::onUnsolicited 入口日志改 ERROR)需在正式版恢复为 VERBOSE。

- **2026-12-06（445B IMS_DEDICATED_BEARER_INFO 结构已解出）**
  - 逐 slot 抓 445B 并与同次呼叫 SDP 对齐：远端媒体 `240e:66:f000::505:15c` 端口 `20606(RTP)/20607(RTCP)`，
    本地 `50040/50041`。payload 结构（RIL 头 7B `bd 01 00 ff 16 0b 03` 之后）：
    - +0x00: `02 01 <act> 00`（act: 01=SET 02=MODIFY 03=DELETE）
    - +0x08/+0x0c: u32 长度字段；+0x10: u32(07)；+0x14: `01 04 61 01`
    - 过滤项从 +0x1c 起，跨度 26B(u16 数组按 little-endian)：
      `[16B 远端IPv6][u16 remPortStart][u16 remPortEnd][u16 ?][u16 locPortStart][u16 locPortEnd]`
      实测 4 项：rem 20606 / 20607 / 0 / 0，loc 对应 50040 / 50041。
  - 实现方案：RadioSlot 识别 id 11024/42024 → RadioData::onDedicatedBearerInfo(payload,len) →
    解析出 remote/local addr+port、qci(语音=1) → 构造 `data::QosSession`(EpsQos{qci=1}+qosFilters) →
    并入对应 IMS 数据呼叫的 `SetupDataCallResult.qosSessions` → `indicate()->dataCallListChanged()`，
    使框架 `QosCallbackTracker` 触发 `onQosSessionAvailable` → ImsStack 确认预条件 → 发 UPDATE → 下行媒体。

- **2026-12-06（QoS 翻译器实现并生效 ✅✅：10000 服务号恢复通话音频！）**
  - 实现：`RadioSlot::onUnsolicited` 拦截 id 11024/42024 → `RadioData::onDedicatedBearerInfo()`：
    跳过 7B SecRil 头，从 payload+0x1c 起按 26B 跨度解析 QoS 过滤项（远端 IPv6+远端端口+本地端口），
    构造 `QosSession`(EpsQos{qci=1}+qosFilters) 挂到数据呼叫列表每个 entry 的 `qosSessions`，
    重发 `dataCallListChanged`（act=3 时清除）。文件 `data/RadioData.{h,cpp}`、`RadioSlot.cpp`。
  - **实测（拨 10000）**：`onDedicatedBearerInfo act=1 filters=2`（remote 240e:66:f000::505:81ac:52014/52015,
    local 50056）→ emitted dataCallListChanged → **10000 通话 ACTIVE 且用户确认「有声音」**（27s 后手动挂断）。
    QoS 层端到端打通。
  - 剩余：**普通号仍失败，但错误从 `145` 变成 `401 CODE_MEDIA_INIT_FAILED`（3s 秒挂）**——QoS 层已过，
    进到下一层「IMS 媒体初始化失败」（多发生在该通 QoS(act=1) 之前，与 QoS 无关）。下一步排查 401 媒体初始化
    （疑与编解码/该呼叫 SDP、或我们给非 IMS 数据呼叫也挂了 qosSession 有关，可改为只挂 IMS 数据呼叫）。

- **2026-12-06（语音外呼全部打通 ✅✅✅：电信 VoLTE 服务号+普通号均恢复有声）**
  - 普通号 401 根因：该呼叫被当作**视频通话(VT)**发起（`callType=4,isVideo:Y,videoQuality=8`，AMR-WB 23.85），
    本移植无可用视频媒体 → `401 CODE_MEDIA_INIT_FAILED`。10000 是纯语音(AMR-NB,isVideo:N)所以正常。
  - 修复：`carrier_vt_available_bool=false`（2237 电信 + 1435 移动），禁 VT 强制语音。
  - **实测（禁 VT 后）**：多通普通号 + 10000 均 `DIALING → ACTIVE` 并保持（用户手动 501 挂断，10–30s），
    `isVideo:N`，无 145/401；`onDedicatedBearerInfo act=1 filters=4 → dataCallListChanged`。**全部有声。**
  - 移动仅能打服务号（受限），未全测但同机制，大概率正常。
  - 收尾（待做）：移除 RadioSlot 临时 `DBG_UNSOL`(ERROR)+445B hexdump、`onDedicatedBearerInfo` 日志降 DEBUG、
    还原 NetworkConvert 强制 `vopsSupported=true`（实测未起作用），重编干净 vendorimage 刷入。

- **2026-12-07（蓝牙通话无音 — 路由排查：框架对、HAL 未选 BT-SCO）**
  - 现象：蓝牙(Galaxy Buds AC:80:FB:8F:B2:07)通话上下行都无声；内置听筒正常。
  - **框架层正确**：Telecom `CallAudioRouteController` → `TYPE_BLUETOOTH_SCO`，SCO=on，`onCommunicationDeviceChanged=bt_sco_hs(20)`，
    AudioPolicy `setAudioPatch` sink=`OUT_HEADSET connection:bt-sco`，设备端口 `Bt Sco All`/`Bt Sco Headset Mic` 齐全。
  - **音频 HAL 未走 BT**：通话走 VoIP 路径(`audio-record-voip`)，但 `audio_hw_primary: select_devices` 给该 usecase
    选的是 `rec-headset-mic`(SLIM_0_TX, backend 8) / 输出 `primary-playback→handset`（SLIMBUS 内置/有线），
    **未选 BT SCO 的 QUAT_MI2S**；且 `AHAL_StreamBluetooth: bluetoothParametersUpdated: applyParam failed`。
  - 能力其实具备：mixer_paths_tavil.xml 有 `audio-playback-voip bt-sco`/`audio-record-voip bt-sco`/`Voice Mixer Voip`/
    `Voip_Tx Mixer QUAT_MI2S_TX_Voip`；audio_platform_info 有 `SND_DEVICE_OUT_CALL_BT_HEADSET→bt-sco/QUAT_MI2S_RX`。
  - 定位：**audio HAL 在 VoIP 通话下的设备选择/路由没把 BT-SCO(QUAT_MI2S) 选上**（落到 SLIMBUS handset/headset）。
    疑点：voip usecase 的 device 选择表 / audio_policy voip 输出 profile 是否含 bt-sco / AudioPolicy patch 未传播到 HAL
    stream device / 或 IMS 通话应走 voice-call 而非 voip usecase。属音频 HAL/audio_policy 深水区，与语音 QoS 同级难度。
  - **实测矛盾（采样 audio_flinger/policy）**：AudioFlinger 输出线程 `Output devices: 0x20
    (AUDIO_DEVICE_OUT_BLUETOOTH_SCO_HEADSET)`，并有活跃 IMS 下行 track(pid ImsMedia 16k mono 大帧计数)；
    但 vendor HAL `audio_hw_primary: select_devices` 给 voip 通话语框选的是 SLIMBUS `handset`/`rec-headset-mic`，
    且 `AHAL_StreamBluetooth applyParam failed`。→ **AudioPolicy 在 BT SCO，但底层 vendor HAL 把 PCM 开在 SLIMBUS**，
    物理声音走内置/听筒、蓝牙无声。根因=vendor 音频 HAL 的 AIDL→legacy select_devices 未把 BT SCO 映射到 QUAT_MI2S。
  - mixer/平台其实支持（tavil `Voice Mixer Voip`/`Voip_Tx QUAT_MI2S_TX_Voip`，audio_platform_info `CALL_BT_HEADSET→bt-sco/QUAT_MI2S`），
    卡在 HAL 设备选择层。修复需改/逆向预编译 vendor 音频 HAL，或反复试 audio_policy 组合，投入大、不保证。**暂定：BT 通话记为已知限制**。

- **2026-12-07（去 KernelSU：内树无 KSU 内核编译 + 规范化 boot 打包 + 去 2 个 ksu 脚本，刷入验证 ✅）**
  - **源码侧（system/vendor）**：删 `device/samsung/sm8150-common/ksu_stages.sh` 与 `ksu_modules/`(module.prop + post-fs-data.sh)；`init.beyond1q.rc` 删整段 ksu_stages/ksud/zygisk 服务；`common.mk` 删对应 PRODUCT_COPY 行；`beyond1q_product_bind.rc` 的 wifi_pm_fix seclabel 由 `u:r:su:s0`（仅 KSU 存在该域）改为 `u:r:vendor_legacy_service:s0`。
  - **内核侧**：用树内 `kernel/samsung/sm8150`（`beyond1qlte_usa_single_defconfig`）编译，`CONFIG_LOCALVERSION=""` 保持 → `uname -r=4.14.357-openela`；vermagic `4.14.357-openela SMP preempt mod_unload modversions aarch64` 与 vendor 模块 ABI 一致（br_netfilter 正常加载）；`.config` 无 CONFIG_KSU、kallsyms 无 ksu 符号。
  - **三星 boot 打包坑（本次踩到 → download）**：第一次用 `--ramdisk` + `--sec-log` 打包，头 `rs=1489734 ra=0x1000000`、cmdline 撑到 511、字段后带 1.48MB ramdisk → **ABL 拒载进 download 模式**。唯一验证配方是 **rs=0 ra=0 且不挂 ramdisk**（见 boot-repack README A/B 矩阵：DTB 尾表才是 ABL 接纳判据）。
  - **修正打包**：以**已知可开机 boot**(`boot_backup_prev.img`) 的 4096 头 + stock DTB 尾为模板，只替换内核 Image、保持 `rs=0`。命令 `python3 make_boot.py --header <backup 头> --kernel out/.../kernel --dtb-tail <stock 997113> --out boot_ksufree.img`（不加 `--ramdisk`/`--sec-log`）。产物 md5 `35e79a21be8c9c88629284d0c5edff96`、64MiB；`inspect_boot.py` 复核 `rs=0`、DTB 3 段 `[499609,497331,173]=997113`(有 rtic-id)、字段后非零=0，与可开机模板逐字段一致，仅 Image(旧 47124496B→新 47120400B)。
  - **刷入/验证**（Fox recovery，仅刷 boot；system/vendor 已随新构建写入）：push→双端 md5 一致→`dd of=/dev/block/by-name/boot` DD=0→回读首页 md5 一致→清 misc→重启 **BOOT ~69s**。`getenforce=Permissive`、`uname -r=4.14.357-openela`、dmesg `Linux version 4.14.357-openela ... clang 21.0.0 ... #89 SMP PREEMPT`（实际用 clang21 正常编译；之前 `llvm-arm-toolchain-ship/10.0/bin/clang` FileNotFound 仅为探测噪声、非致命）、SELinux `Starting in permissive mode`。
  - **功能复核**：KSU 残留为零（无 ksu prop / ksu_stages.sh / ksu_modules / init.svc.ksu / 内核 ksu 符号）；双卡 `LOADED,LOADED`、电信/移动均 **LTE `mVoiceRegState=0(IN_SERVICE)`**（移动 CS availableServices=[VOICE,SMS,VIDEO]）；存储 `emulated;0 mounted`；`init.svc.wifi_pm_fix=running`；zram0 ~3816728KB swap。
  - **检查点**：`/home/dev/Videos/Avium/boot_ksufree_ok.img`(md5 `35e79a21`，=本次刷入的无 KSU boot)；旧可开机 boot 仍留 `/home/dev/Videos/Avium/boot_backup_prev.img`(md5 `1b7e03c0`)。
  - **命名说明**：内核串保留 `4.14.357-openela`（干净、无 avium/lineage 痕迹），**不改 CONFIG_LOCALVERSION 以保 vermagic/模块 ABI**；若需改显示名，须内核与全部 vendor 模块同源重编以对齐 vermagic。

- **2026-12-07（内核 banner 改名 `4.14.357-openela-beyond1qlte-Fengkewei` 并验证 ✅；实测 vendor 不必重刷）**
  - 改 `arch/arm64/configs/beyond1qlte_usa_single_defconfig`：`CONFIG_LOCALVERSION="-beyond1qlte-Fengkewei"`（Makefile 基底 `4.14.357`+`EXTRAVERSION=-openela`）→ `UTS_RELEASE="4.14.357-openela-beyond1qlte-Fengkewei"`。
  - 构建：`build_detached.sh` 因补丁门禁误判（8 个补丁"neither applies nor fully applied"，其中 hardware/samsung、CarrierConfig 等不在豁免清单）直接中止，**未跑 m**；改用直接 `source envsetup && lunch custom_beyond1q-bp4a-userdebug && m -j2 bootimage vendorimage`（05:11 成功，`DEPMOD 4.14.357-openela-beyond1qlte-Fengkewei`，kernel 产物 md5 `e5c1c74a`、含新版本串）。system 未动（本次不刷 system）。
  - 重打 boot：备份头 + stock DTB 尾 + 新 kernel，`rs=0` 配方 → `/tmp/kfix/boot_banner.img` md5 `572efa84`、`inspect` 与可开机模板逐字段一致。
  - 刷入：Fox recovery 只刷 boot（sda21）DD=0、回读首页一致、清 misc、重启 **BOOT ~78s**。`uname -r=4.14.357-openela-beyond1qlte-Fengkewei`，`#90 SMP PREEMPT Mon Dec 7 03:05:37 CST 2026`，SELinux Permissive。
  - **关键实测：只刷 boot、不刷 vendor 即可，功能零回归**。原因：`/vendor/lib/modules` 的 10 个 `.ko`（br_netfilter/gspca_main/llcc_perfmon/mmc_test/msm-geni-ir/msm_11ad_proxy/rdbg/tcp_htcp/tcp_westwood/wil6210）**从不自动加载**——无 `modules.load`，init 仅 `modprobe rmnet_ctl/core/shs/perf`（均内建）；主 wifi(bcmdhd)/蜂窝/存储/相机全内建。复核：双卡 `LOADED,LOADED`+`LTE,LTE`、wifi 2 接口+wifi_pm_fix running、emulated 存储挂载、zram0 ~3.6GB、IMS 双卡 `state=registered`×2。
  - 回滚点：`boot_ksufree_ok.img`(md5 35e79a21，旧 banner 无KSU) / `boot_backup_prev.img`(1b7e03c0，KSU 旧 boot)；新 banner boot 已刷入。vendor_raw_prev.img=`e4d69ff2`（当前在用的旧 vermagic vendor，因模块不加载故无需换）。

- **2026-12-07（SELinux 转 enforcing + 切换 release-key 签名：构建完成，待刷机测试）**
  - **enforcing 方式（按 KSU 树做法）**：内核 `SECURITY_SELINUX_BOOTPARAM` 未设 → 默认 enforcing；`init` `StatusFromProperty()` 只有 cmdline/bootconfig 显式 `permissive` 才 permissive。KSU 的 `boot-repack/artifacts/recipe_hdr_4096.bin` cmdline 无 `androidboot.selinux` 项，故默认 enforcing（两树 defconfig SELinux 段完全一致，内核无需改）。=> **boot 用“去 permissive token”的头即可 enforcing，不写 `=enforcing`**。`DEVELOP=y` 仍可 `setenforce` 调试。
  - **release-key 签名**：生成 `vendor/lineage-priv/keys/{releasekey,platform,shared,media,networkstack,bluetooth,nfc,sdk_sandbox,cts_uicc_2021,testkey}`（RSA2048，主体 `O=Fengkewei/OU=beyond1q`）。产品未继承 lineage common.mk，故在 `device/samsung/beyond1q/custom_beyond1q.mk` 直接设 `PRODUCT_DEFAULT_DEV_CERTIFICATE := vendor/lineage-priv/keys/releasekey` → config.mk/soong 见 `vendor/lineage-priv/` 前缀判 `BUILD_KEYS=release-keys`，且 soong `DefaultAppCertificateDir=dir(defaultCert)` 使 platform/shared/media… 从该目录解析。**构建成功**：`ro.build.fingerprint=…:userdebug/release-keys`、`ro.build.tags=release-keys`、`ro.debuggable=1`（userdebug 保 adb root）；`framework-res.apk` 实测签名为 `CN=platform,O=Fengkewei,OU=beyond1q`（非 AOSP testkey）。
  - **SELinux 规则补齐**：permissive 态采集 957 条 denial→去重 135。以生成的分区 `.conf` 声明类型集过滤：vendor 域 22 条进 `sepolicy/vendor/stock_missing_allow.te`，plat/system_ext 42 条进 `sepolicy/private/plat_missing_allow.te`；`vendor_legacy_service`（既有）+ `vendor_spdaemon`（读 plat 私有 prop 跨分区，按先例）设 permissive。**9 条跨分区不可表达（plat 域需 vendor 私有资源）暂弃**：avium_audio→vendor_audio_data_file(dir/file)、fsck→sysfs_battery、netutils_wrapper→drb_device/radio_vendor_data_file、system_app→vendor_usb_prop、untrusted_app→vendor_firmware_file、untrusted_app_30→sysfs_battery —— 刷后见实际影响再决定用 public 别名或对该域 permissive。sepolicy 单独编译通过。
  - **产物**（主机侧，未刷）：`system_release.img`(5.51G md5 6981a17a) / `vendor_release.img`(1.38G md5 d0dca4a9) / `boot_enforce.img`(md5 0d789eaf，无 selinux token) / `boot_permissive.img`(兜底 md5 61db654b)，均在 `/home/dev/Videos/Avium/`；一键刷脚本 `flash_release.sh`（刷 system/vendor/boot + 清 data）。
  - **待办**：用户醒后刷入（需 Fox recovery + 清 data）→ 验证 release 指纹/签名、enforcing 生效、双卡/IMS/存储/wifi/相机功能，按 9 条跨分区 denial 实际影响迭代。

- **2026-12-07（release-key + enforcing 实机达成 ✅；关键坑：mac_permissions 证书不同步致 setcontext 崩）**
  - **刷机**：Fox 里刷 release system/vendor + `boot_enforce.img`（cmdline 去 `androidboot.selinux` 项→默认 enforcing）。`mke2fs` 因 /data 挂载失败 → 手动 `umount /data /sdcard; mke2fs -t ext4 -F /dev/block/by-name/userdata` 成功（TWRP/Fox GUI 格式化同样卡在挂载）。开机 getenforce=**Enforcing**、fingerprint=`…:userdebug/release-keys`、`uname -r=4.14.357-openela-beyond1qlte-Fengkewei`。
  - **关键崩溃（用户让抓 ANR 揪出）**：`com.android.bluetooth` 等在 zygote 派生时 `selinux_android_setcontext(1002,… "default:privapp:targetSdkVersion=36:partition=system:complete",… ) failed` → abort、连锁崩。根因：换签名密钥后 `mac_permissions.xml` 的 `@PLATFORM/@BLUETOOTH/@MEDIA/…` 仍被替换成 **AOSP test 证书**（取自 `build/make/target/product/security/*.pem`），与实际签名的 `vendor/lineage-priv/keys` 私钥不一致 → app seinfo 落 `default` → setcontext 失败。
  - **修复**：把我们生成的密钥 `.x509.pem`+`.pk8` 覆盖进 `build/make/target/product/security/`（mac_permissions 读取源），与 soong 签名同源。重建后 `system/etc/selinux/plat_mac_permissions.xml` 嵌入=我们的证书（platform `3082039e`/bluetooth `308203a0`/media `30820398`…）；**logcat `selinux_android_setcontext failed` = 0**，bluetooth 恢复 `u:r:bluetooth:s0`、phone `u:r:radio:s0`。
  - **次生坑**：`cp -a security/ security.aosp.bak` 留在 build/make 下被 soong 扫到→`Android.bp` 模块重复定义构建失败；移到 `/tmp` 解决。
  - **功能复核（enforcing+release 同时）**：存储 `emulated;0 mounted`、wifi 2×wlan0 + `wifi_pm_fix running`、zram0 ~3.8G、相机 5 设备、audioserver/AudioFlinger 正常；**SIM0 中国移动 LTE `mVoiceRegState=0(IN_SERVICE)`+`mDataRegState=0(IN_SERVICE)`**（slot1 用户拔卡以跳 Google 设置向导，非故障）。launcher3 quickstep 2 次崩溃 `Caused by: SharedPreferences in credential encrypted storage … until after user unlocked` = CE 未解锁瞬时态，解锁后恢复，非回归。
  - **残留**：14 类 `permissive=0` denial（`vendor_hal_gnss_qti→system_prop:map`、`avium_audio→vendor_audio_data_file:dir`、`fsck→sysfs_battery`、`mediacodec→*_prop`、`vendor_init→system_file/init_service_status_private_prop` 等），均非关键；如需零 denial 再补一轮（跨分区的 gnss/avium_audio 用 permissive 域）。
  - 指纹保持 `userdebug/release-keys`：**不能用 user 变体**（user 构建会剔除 `permissive` 语句 → vendor_legacy_service/vendor_spdaemon 等兜底域失效）。

- **2026-12-07（相机修复 via hiddenapi 白名单；SELinux 残留收敛；WiFi sk_dup 待修）**
  - **SELinux**：pass3 后 `permissive=0` 残留降到 ~6–9 条，均良性（rild/mediacodec 读个别 prop、vendor_init、timeservice 等）；全局 `getenforce=Enforcing`。
  - **相机崩溃根因（非 SELinux）**：三星相机是预签名 stock APK（`SamsungCamera-signed.apk`，非 platform 签名），而运行时 `ro.debuggable=0`（uwu ROM 运行时属性伪装，build 产物其实是 userdebug/1）→ hidden API 限制生效 → 调隐藏 API `SemSystemProperties.getCountryCode()`、`Debug.semIsProductDev()` 抛 NoSuchMethodError。framework.jar/boot.art 均含该方法（排除缺方法/陈旧 preopt）。
  - **相机修复**：把 `com.sec.android.app.camera`（+gallery3d/myfiles）加入 `frameworks/base/data/etc/hiddenapi-package-whitelist.xml`（安装到 `/system/etc/sysconfig/`）。重建 system、刷入后：相机进程正常起（pid 存活）、无 NoSuchMethodError、相机 HAL 12 设备可用。✅
  - **WiFi（非 SELinux，待修）**：`/vendor/bin/hw/wpa_supplicant_samsung` 启动即 `cannot locate symbol "sk_dup"`（BoringSSL 只导出 `OPENSSL_sk_dup`，无老名 `sk_dup`；vendor/system/stock 三处 libcrypto 都没有该符号）→ supplicant 崩循环 → WiFi 打不开。修法：给 BoringSSL 加 `sk_dup` 导出别名，或提供兼容库/换 supplicant（ABI 层，工作量/风险较大）。
  - **刷机陷阱（重要）**：Fox(recovery) 里 `adb reboot` 会**回到 recovery**、不进系统；测系统必须 sysrq 硬重启：`echo 1 > /proc/sys/kernel/sysrq; echo b > /proc/sysrq-trigger`。
  - 当前：release-key + enforcing + 相机 均可用；WiFi 待 ABI 修复。

- **2026-12-08/07（WiFi 修复 ✅）：sk_dup shim 用 DT_NEEDED 强制加载**
  - 现象：`wpa_supplicant_samsung` 启动即 `cannot locate symbol "sk_dup"` 崩循环。树里本有 `libskdup_shim`（`wpa_supplicant/sk_dup_shim.c`，导出 `sk_dup`）与 `.rc` 的 `setenv LD_PRELOAD /vendor/lib64/libskdup_shim.so`，但 **enforcing/降权进程是 AT_SECURE，动态链接器忽略 LD_PRELOAD** → shim 未加载 → sk_dup 仍缺（SELinux 无相关 denial）。
  - 修复：`patchelf --add-needed libskdup_shim.so device/samsung/sm8150-common/vendor_libs/bin/hw/wpa_supplicant`（给 prebuilt 加 **DT_NEEDED**，强制加载 shim，绕过 LD_PRELOAD 限制）；`cc_prebuilt_binary`(strip:none) 打包后 `readelf -d` 见 `NEEDED libskdup_shim.so`。重建 vendor、刷 sda26。
  - 验证：`svc wifi enable` → `wpa_supplicant_hidl=running`、`wpa_supplicant pid 存活`、**`cannot locate symbol sk_dup` 计数 0**、`dumpsys wifi` = `Wi-Fi is enabled / ConnectModeState`、`cmd wifi list-scan-results` 扫到多个 AP（CMCC-7416 等）。✅
  - 至此后端目标达成：**release-key + SELinux enforcing + 相机 + WiFi 均可用**；残留 permissive=0 denial ~15 条均良性。**Flox 刷机务必 sysrq 硬重启进系统**（`adb reboot` 会回 recovery）。

- **2026-12-07（WiFi 直连 / catshare 传输：P2P 建组已通，数据面未成）**
  - **WiFi STA 修复**：`wpa_supplicant_samsung` 缺 `sk_dup`；树里 `libskdup_shim` 的 `.rc LD_PRELOAD` 在 AT_SECURE 下被忽略。改为 `patchelf --add-needed libskdup_shim.so`（DT_NEEDED 强制加载）→ wpa running、扫描/连接正常。✅
  - **WiFi 直连建组修复**：A16 框架要 **AIDL `android.hardware.wifi.hostapd.IHostapd`**，port 只装 Samsung HIDL hostapd → P2P 建组失败。把 AOSP AIDL `hostapd` 加入 `PRODUCT_PACKAGES`（common.mk 热点块）→ `HostapdHal: AIDL declared true`，**P2P 现在能连上**（用户在 WLAN 直连看到已连接）。代价：热点走 AIDL hostapd=11n（非三星 HIDL 的 11ax）。另 `hal_wifi_supplicant_default vendor_wifi_prop:file` 已补 allow。✅
  - **仍未成：catshare 传输**。catshare 接收流程=作为 P2P **client** 连发送端(GO) → `wss://groupOwnerAddress:port` 收文件。实测：P2P 组能连，但 **p2p 接口无 IPv4/无 p2p 路由/无 DHCP/无 NetworkAgent**（全机只有 wlan0 192.168.5.159），且组常被对端 `GO_ENDING_SESSION` 结束 → client 到 GO 的 WebSocket 连不上 → 传输失败。**无 SELinux 阻断**（permissive=0 里无 p2p/hostapd/wificond 相关）。
  - 结论：剩余是**框架 P2P-DHCP/数据面 或 对端 GO 生命周期**（非 SELinux、非 hostapd）。属 A16 Wifi-P2P deep 区，需进一步查 NetworkAgent/DHCP 为何不为 p2p 建立（或对端侧问题）。
  - 刷机：Fox 里 `adb reboot` 回 recovery，用 sysrq(`echo b >/proc/sysrq-trigger`) 进系统。

- **2026-12-07（WiFi 直连 / catshare 双向失败：定案为 hostapd P2P GO 起不来，非 catshare/非 SELinux）**
  - 现象：catshare 发送、接收都失败。抓 logcat 实锤：
    - 接收：client 侧 wpa 物理连上并拿到 IP（`P2P-GROUP-STARTED ... client ip_addr=192.168.49.200 go_ip_addr=192.168.49.1`），但框架 `requestConnectionInfo` 恒 `groupFormed=false`、无 `groupFormed:true` 广播（全 logcat 该广播出现 0 次）；框架把连接误判为 `handleGroupCreationFailure`（`provisionDiscovery(02:00:00:00:00:00)` 失败）。
    - 发送：`createGroup` 时驱动把 `p2p-wlan0-0` 起 AP/GO 后 `wl_notify_connect_status_ap reason:4` → **`Downgrading P2P GO to cfg_iftype:2`(退回 STA)** → 框架 `handleGroupCreationFailure` → catshare `Timed out ... Waiting for P2P group info`。
  - 根因：**P2P GO/AP 需要 hostapd，但本 build 上 hostapd 不工作**——Samsung HIDL `hostapd_hidl` 是 `disabled`+`oneshot` 且无参数直起会崩（常驻则崩循环）；AOSP AIDL `hostapd` 已装入并 `AIDL declared true`，但在 BCM4375 上 P2P AP 起不来（driver reason 4 退回 STA）。client-join 虽在 wpa 层成立，框架 P2pStateMachine 不登记组。
  - catshare 侧尝试的兜底（改 `P2pReceiverService`：`requestConnectionInfo` 轮询 + 读 p2p 接口 IPv4 推 GO=子网.1）仅能覆盖"已连上 client"的接收前提；但**发送(catshare 当 GO)`createGroup` 失败无法在 app 层绕过**；且本机 P2P GO 本身起不来。故双向都不行。
  - 结论：**WiFi 直连(catshare)属 hostapd/Wifi-P2P 移植缺口**（BCM4375 的 P2P GO AP 模式 + 框架 P2pStateMachine↔三星 supplicant HIDL 集成），非 catshare 代码、非 SELinux。需专项：让 hostapd 在 P2P GO 下可用（三星 hostapd HIDL 带配置拉起 / 或 AOSP AIDL hostapd 适配 BCM4375 P2P AP），工作量与风险较大。WiFi STA 正常。













## 已知限制 / 待专项（2026-12-07 汇总）

> ✅=已完成/正常；⚠️=已知限制或待办。

1. ⚠️ **WiFi 直连（Wi-Fi Direct / P2P / catshare 收发）— 待专项构建工程**
   - 根因：原厂用 **AIDL 三星 hostapd**（`/vendor/bin/hw/hostapd`，依赖 `android.hardware.wifi.hostapd-V3-ndk.so`，md5 `d7efb3f5`，BCM4375 原生）；本 port 一直用**旧 HIDL 三星 hostapd**（`hostapd_samsung`，依赖 `hostapd@1.x.so`），A16 框架（AIDL `IHostapd`）用不上 → P2P GO 起不来、框架不登记组。
   - 已试：换 stock AIDL hostapd 被 AOSP `hostapd` 模块挡死——它在 userdebug 下经 **make-tag / `com.android.hardware.wpa_supplicant` apex / CFI 变体**强装到 `/vendor/bin/hw/hostapd`；同路径冲突、`overrides:["hostapd"]`、`enabled:false`、从 apex `binaries` 移除 hostapd **均无效**（5 次构建均失败）。
   - 下一步（专项）：从 `external/wpa_supplicant_8/hostapd/Android.mk` 的 `LOCAL_MODULE_TAGS`(debug/eng) 或整树 clean + make/apex/CFI 供给改造入手，让 vendor 侧 `/vendor/bin/hw/hostapd` = stock AIDL 二进制；或把 stock hostapd 塞进 apex 供给链。
   - 已落地的 catshare 侧兜底：`P2pReceiverService.awaitP2pClientConnected` 加 `requestConnectionInfo` 轮询 + 读 p2p 接口 IPv4 推 GO=子网.1（仅覆盖 client「接收」前提；「发送」当 GO 仍受 hostapd 限制）。

2. ⚠️ **热点/SoftAP Wi-Fi 6（11ax）** — 与 1 同源。AOSP AIDL hostapd 在 BCM4375 上 nl80211 无 HE AP，只能 11n；三星 HIDL hostapd 才 11ax，但 A16 框架不认。11ax 需 1 解决。

3. ⚠️ **蓝牙通话音频** — 通话走 VoIP 时 vendor audio HAL 选 SLIMBUS(handset/headset) 而非 BT SCO(QUAT_MI2S)，蓝牙耳机通话双向无声；需改/逆向预编译 vendor 音频 HAL 或调整 audio_policy 组合。

4. ⚠️ **Payload 132/160（signal-strength）** — A12 老 blob 的 signal-strength 结构 132B vs HAL 期望 160B，某路未走兼容解析；非阻塞（信号已真实 level4）。

5. ⚠️ **11702 指纹 TEE 循环** — 指纹 TEE 相关循环/报错遗留，待查（日常录入可用，偶发 BAD_QUALITY）。

6. ⚠️ **avium 命名全面标准化** — 待定（用户要求暂缓；radio/内核等核心已去 avium/标准化）。

7. ⚠️ **SELinux 残留 ~15 条 `permissive=0`** — 均良性（mediacodec/rild/vendor_init/surfaceflinger 读个别 prop、netutils→efs/drb 等），不影响功能；如需零 denial 可再补一轮（跨分区用 permissive 域）。

8. ℹ️ **相机依赖 hidden-api 白名单** — 三星相机为预签名 APK，靠 runtime `ro.debuggable=0`(uwu 属性伪装)下的 `hiddenapi-package-whitelist.xml` 放行，已修可用；若日后去掉 debuggable 伪装需复核。

### 已完成/正常（对照）
- ✅ 去 KernelSU：内树无KSU内核编译、banner=`4.14.357-openela-beyond1qlte-Fengkewei`（LOCALVERSION 保 vermagic）、去 2 个 ksu 脚本、wifi_pm_fix seclabel 改域。
- ✅ release-key：私有密钥 `vendor/lineage-priv/keys`，fingerprint=`…:userdebug/release-keys`，framework 用自有 platform 私钥；修复 mac_permissions 证书同步（setcontext 崩）。
- ✅ SELinux：全局 enforcing（cmdline 去 permissive，init 默认 enforcing）。
- ✅ 相机：hidden-api 白名单放行三星相机。
- ✅ WiFi STA：`libskdup_shim` DT_NEEDED 修复 supplicant，扫描/连接/上网正常。
- ✅ 存储(emulated)、通话/双卡(电信/移动 LTE voice+data)、数据上网、zram、IMS/VoLTE 外呼。

## 2026-12-08 user 构建切换 + 刷入测试（✅ 通过）

**变体切换**
- `build_detached.sh` / `make_ota_package.sh` 的 lunch → `custom_beyond1q-bp4a-user`；`make_ota_package.sh` 打包 boot 去掉 `androidboot.selinux=permissive`（保持 enforcing）。
- 机制纠正：user 变体**不会剔除** permissive 语句（secilc 照样编进二进制）；真正机制是 `system/sepolicy/build/soong/policy.go` 在 user 构建跑 `sepolicy-analyze <bin> permissive`，凡不在 `permissive_domains_on_user_builds` 白名单的域 `exit 1` 报 `ERROR: permissive domains not allowed in user builds`。→ 已在 `system/sepolicy/Android.bp` 把 `avium_audio`、`vendor_spdaemon` 加进 `precompiled_sepolicy` / `precompiled_sepolicy_without_vendor` / `sepolicy.recovery` 三处白名单（`vendor_legacy_service` 本已在）。**注意：此文件是工作树直改、无 patch 覆盖，repo sync 会还原。**
- 构建：`m -j2 systemimage vendorimage` 成功（03:48）；`ro.build.type=user`、`ro.build.tags=release-keys`、`ro.debuggable=0`、指纹 `…:user/release-keys`。最终策略 permissive 域=`avium_audio su vendor_legacy_service vendor_spdaemon`（兜底域运行时仍 permissive，行为不变）。

**刷机坑（关键）**
- `m systemimage/vendorimage` 产出的是 **Android sparse 镜像**（头 magic `3aff26ed`），不是裸 ext4。直接 `dd` 进裸分区 → 分区里是 sparse 分块、无 ext4 超级块 → recovery 报“没有系统”、不开机（`dumpe2fs` 报“找不到有效超级块”）。
- 正解：先 `out/host/linux-x86/bin/simg2img system.img system.raw.img`（vendor 同理）。还原后大小恰好=分区：system 5,510,266,880B=sda25，vendor 1,379,926,016B=sda26；ext4 magic `53ef`。再 dd raw。
- 刷写通道：Fox recovery（root、system/vendor 未挂载）流式 `cat raw.img | adb shell 'dd of=/dev/block/by-name/system bs=4194304; sync'`（不占设备存储，~23MB/s）。刷后 `head -c <raw_size> | md5sum` 逐块校验与 raw 一致。
- 重启：Fox 里 `adb reboot` 会回 recovery，必须 sysrq 硬重启 `echo 1 > /proc/sys/kernel/sysrq; echo b > /proc/sysrq-trigger`。

**测试结果**
- `boot_completed=1`（~130s，data 已格式化首启），`user/release-keys`，**Enforcing**（ro.boot.selinux 空），kernel `4.14.357-openela-beyond1qlte-Fengkewei #91`。
- WiFi STA：自动连 `CMCC-9MUx-5G`，11ax/1200Mbps/WPA2（修复随 user 构建保留）；camera service 识别 12 devices；audio HAL status 0。
- 崩溃（均开机早期瞬时、之后无复发）：`com.android.launcher3` quickstep `TouchInteractionService` ×2（02:35:09/11）；`samsung.software.media.c2` SIGSEGV ×2（02:35:38/44，`BnHwComponentStore::_hidl_getPoolClientManager` 内 `RefBase::incStrong` 空解引用，A16 HIDL media.c2 ABI 既有问题，已自动重启存活）。
- 观察：默认 HOME 实际是 `com.android.launcher3/.QuickstepLauncher`（并非注释所称 Pixel Launcher，NexusLauncher 未装）；如需 Pixel 桌面另改。

## 2026-12-08 enforcing + KSU 内核（版本加 `+`）与 root 修复（✅ 通过）

- 目标：ksu 树内核做 **enforcing**，版本显示 `4.14.357-openela-beyond1qlte-Fengkewei+`（原版后加 `+` 区分），并验证"去掉两个 ksu 脚本后"KSU 仍能取 root。
- 内核：ksu 树 `CONFIG_KSU=y`，把 `CONFIG_LOCALVERSION` 改为 `-beyond1qlte-Fengkewei+`，用 AOSP clang r563880c + NDK r16b binutils + make-4.3 增量重编 `out/arch/arm64/boot/Image`（脚本 `build_kfplus.sh`）→ `utsrelease=4.14.357-openela-beyond1qlte-Fengkewei+`，#47，KSU 符号 324 个。
- boot：`make_boot.py --header recipe_hdr_4096.bin --kernel out/arch/arm64/boot/Image --dtb-tail stock_dtb_tail_997113.bin`（**不加** permissive）→ `boot_enforce_kfplus.img`（rs=0、无 AVB footer、cmdline 无 selinux token = enforcing）。Fox recovery dd 刷 sda21，全 64MiB md5 一致。
- 结果：`uname=4.14.357-openela-beyond1qlte-Fengkewei+`、`getenforce=Enforcing`。
- **取 root 失败根因**：kmsg `KernelSU: sys_execve su found` + `open ksud err: -2`。`sucompat.c` 把 `su` 重定向到 `KSUD_PATH=/data/adb/ksud`；本次格式化 /data 把 KSU 用户态清掉了（`/data/adb/ksud`、`/data/adb/ksu/lib/libadbroot.so` 全没了）。本机 boot 是 rs=0 无 ramdisk，ksuinit 不跑，不会自动装 → **与"两个 ksu 脚本"无关**（那两个在 vendor 侧，且运行系统里确实不存在）；root 靠的是 /data 侧 userspace。
- 修复：从管理器 APK `lib/arm64-v8a/libksud.so` 提取 ksud → recovery 挂 /data 写入 `/data/adb/ksud`(0755 root) + 软链 `/data/adb/ksu/bin/ksud` + `/data/adb/ksu/lib/libadbroot.so`(0644)。重启后 `su -c id`=`uid=0 context=u:r:su:s0`；`adb root` 也直接 root（kmsg `escape to root for adb`），`open ksud err` 消失。
- 注意：KSU root 依赖 `/data/adb/ksud`（userspace），随 /data 走。**本机无 ramdisk 自动安装，以后每次格式化 /data 都要重新写回 ksud + libadbroot.so**。系统/system/vendor 与 root 无关——用户"同一系统刷带 root/不带 root 内核无区别"的判断正确。

## 2026-12-08 init.rc 注入在 4.14 反向移植（✅ dmesg 验证生效）

- 背景：KSU 内核标准自动流程 = 内核把 init.rc 的读取代理掉，追加
  `exec ... /data/adb/ksud post-fs-data` / `services` / `boot-completed`（等价于被删的 ksu_stages.sh）。
  但 `runtime/ksud_integration.c:ksu_ksud_init()` 把 `__NR_read/__NR_fstat` 的安装整段包在
  `#if LINUX_VERSION_CODE >= 5.10.0`，4.14 直接跳过（当年注释：改用 romfix.rc 脚本）；且
  `syscall_hook_manager` 根本没注册 `__NR_read` → 注入链在 4.14 上是死的（运行时无任何 `read init.rc` 日志）。
- 反向移植（借 fork 已有的 slot-42 dispatcher + `__nocfi` trampoline，4.14 上已能给 execve/newfstatat 挂 pt_regs）：
  1. `hook/arm64/syscall_hook.c`：加 `KSU_TRAMPOLINE(read,__NR_read)` + `ksu_trampoline_for` 的 case；
  2. `runtime/ksud_integration.c`：新增 `ksu_hook_read()`（先 `ksu_handle_sys_read(fd)` 装 f_op proxy，再走原 read）；
     `stop_init_rc_hook()` 首次注入后 `ksu_unregister_syscall_hook(__NR_read)` 停掉热路径；
  3. `hook/syscall_event_bridge.h`：加 `ksu_hook_read` 声明；
  4. `hook/syscall_hook_manager.c`：`ksu_register_syscall_hook(__NR_read, ksu_hook_read)` + 退出注销。
- 编译：`build_kfplus.sh` 增量重编（版本仍 `…Fengkewei+`，KSU 符号 324→347）→ `make_boot.py` 打
  `boot_enforce_kfplus_rcinject.img`（rs=0、enforcing，md5 `f3791322c757341105e2f25d15053908`）→ 刷 sda21（全 64MiB md5 一致）。
- **验证（dmesg）**：`patch syscall 63` → `read init.rc, comm: init, rc_count: 351` → `unregister init_rc syscall hook`
  → init 自动执行 `exec /data/adb/ksud post-fs-data`(status 0) / `services`(init.rc:1414 succeeded) / `boot-completed`(status 0)；
  `/data/adb/ksu` 被 ksud 自动填充（`bin/{ksud,busybox,resetprop,bootctl}`、`.feature_config`、`log/`）。
  `uname=…Fengkewei+`、`getenforce=Enforcing`、`su -c id`=root。注意 `init.rc:1414` 是追加段行号，证明 init 真读到了注入内容，**无需 fstat、无需脚本**。
- 意义：4.14 上 KSU 恢复"内核注入 init.rc → init 自动跑 ksud 三阶段"，彻底摆脱 ksu_stages.sh。
- 遗留：ksud 二进制(`/data/adb/ksud`)仍随 /data 走，格式化 data 后仍需 /system 侧来源（可把 ksud 打进 system）；但注入机制本身已自动、不依赖脚本。

## 2026-12-08 系统指纹(官方身份) + CMCC IMS + Play 设备身份

- **指纹（模仿官方格式，非照抄真机）**：`BUILD_FINGERPRINT := samsung/beyond1qltezc/beyond1q:16/BP4A.251205.006/20261207:user/release-keys`（官方 brand/product/device + 我们真实 Android16 构建号）。vendor 单独用 `PRODUCT_VENDOR_PROPERTIES += ro.vendor.build.fingerprint=...` 同步（否则 vendor build.prop 缓存不刷新）。真机验证 system/vendor/system_ext/odm 全一致、user/release-keys。
- **Play 设备身份（UNAVAILABLE_DEVICE_HARDWARE 根因）**：Finsky 日志 `Cannot update unavailable app ... restriction=9`(UNAVAILABLE_DEVICE_HARDWARE) 命中一大批 Google 应用（Chrome/Photos/Maps/Dialer/…）。根因 = `Build.PRODUCT`(`ro.product.name`)=`custom_beyond1q`（Play 设备库外的产品名）。修：`PRODUCT_SYSTEM_NAME := beyond1qltezc` + `PRODUCT_SYSTEM_PROPERTIES += ro.product.property_source_order=system`（默认 source_order 从 product/vendor 分区取 → custom_beyond1q；强制取 system 段）。验证 `ro.product.name=beyond1qltezc / device=beyond1q / model=SM-G9730 / brand=samsung / manufacturer=samsung`。Play 侧需其自行重新同步后 Chrome 更新方可见（受 root adbd 限制，`am/pm/settings` 无法驱动 Play UI 触发同步）。
- **IMS / CMCC**：根因 = 生效的 `carrier_config_carrierid_1435_China-Mobile.xml` 里 `ims.request_ims_pdn_without_mmtel_bool=false`（遗留 test 值）→ Samsung RIL 报 LteVopsSupport mVopsSupport=2 → DataNetworkController 拒 NET_CAPABILITY_MMTEL 的 IMS PDN 请求 → IMS APN 起不来 → 不注册。改 `true`（与联通/电信一致）。另新增 `carrier_config_mccmnc_46000/46002.xml` 兜底（carrierId=-1 时用）。验证 `com.android.imsstack`：`registered=[mmtel ussi smsip]`、`state=registered, network=LTE`（CMCC VoLTE 注册成功）。
- 刷写：`m systemimage vendorimage`（user）→ `simg2img` 转 raw → Fox recovery `dd` 刷 sda25/sda26，md5 逐字节一致；sysrq 恢复（Fox 里 adb reboot 会回 recovery）。

### Play「应用与设备不兼容」真正根因（2026-12-08，关键）
- 现象：Play 里 Chrome/相册/地图等一批带 GPU 的应用显示"不兼容/无法更新"，而无需 GPU 的新应用能装/更新。用 KSU 模块上 Pixel7 指纹+keybox 也无效 → 排除指纹/机型/Play Integrity。
- 根因：**`ro.opengles.version` 为空**。原厂链路是 `init.qcom.early_boot.sh` 按 chip id `setprop vendor.opengles.version` → `init.qcom.rc` `on property:vendor.opengles.version=*` 再 `setprop ro.opengles.version`；本移植这条 vendor 早启链没跑，两者都空。Play 的 `glEsVersion` 设备特征取自 `ro.opengles.version`，空→GLES=0 → 所有 `uses-feature glEsVersion` 的应用被判 `UNAVAILABLE_DEVICE_HARDWARE`。
- 修复：`PRODUCT_SYSTEM_PROPERTIES += ro.opengles.version=196610`（Adreno640=GLES3.2=0x00030002=196610，与原厂 stock 一致）。真机验证 `ro.opengles.version=196610`、SurfaceFlinger=OpenGL ES 3.2。清 Play 缓存后待用户确认 Chrome 恢复更新。
- 备注：`vendor.opengles.version` 仍空（early_boot 链没修）；静态 ro 值已够 Play。若追求链路一致可再修 early_boot.sh。

### 2026-12-08 系统巡检（当前 build 快照）
- 绿：boot_completed=1、uptime 稳定无重启；kernel `4.14.357-openela-beyond1qlte-Fengkewei+`；Enforcing；**SELinux avc denied=0**；指纹全分区官方身份 user/release-keys；`ro.opengles.version=196610`（GLES3.2）；WiFi 连 `CMCC-9MUx-5G`(11ax)；相机 12 devices；**IMS(CMCC) registered=[mmtel ussi smsip] network=LTE**；蓝牙 ON；/data 6%；mem 7.6G/avail4G/zram3.8G；指纹传感器在（modality2，`ro.vendor.fingerprint.sensor_location` 有）。
- 黄：`com.android.launcher3`(quickstep) 开机早期 FATAL×2 后稳定（默认 HOME 是 launcher3，非 Pixel）；`samsung.software.media.c2` 崩溃累计多（A16 HIDL ABI，影响视频编解码）；kernel tainted=4（vendor 模块，正常）；TTS output 不可用（次要）。
- 待修清单（高→低）：① media.c2 视频编解码；② 分发前把 ksud 放 /system（格 data 后 KSU 用户态来源）；③ 蓝牙通话音频(SLIMBUS/BT SCO)；④ WiFi直连/P2P/catshare(hostapd AIDL)；⑤ 热点11ax；⑥ launcher3 崩溃/默认桌面；⑦ Payload132/160(需插卡)、11702 指纹TEE(偶发)、avium 功能级命名、vendor.opengles 早启链、相机 debuggable 复核。

### 2026-12-08 media.c2 崩溃处理（✅ 禁用，视频编解码走 OMX 兜底）
- 根因：`samsung.software.media.c2@1.0-service` 是 stock A11 预编译，其在 A16 进程里用旧 RefBase 布局建对象，A16 的 `libutils.so`（/vendor 与 out md5 一致，是我们 A16 构建）按新布局 `decStrong` → 偏移错位空指针；每次 C2 `listComponents` 查询必崩（本 boot 累计 10 次）。AOSP 的 `IComponentStore/software` 存储 `Supported components: NONE`，c2.sec.* 全靠这个崩的服务。
- 处理：给该 service .rc 加 `disabled`（`vendor/samsung/sm8150-common/proprietary/vendor/etc/init/samsung.software.media.c2@1.0-service.rc`）。`media_codecs.xml` 里 `OMX.google.*(62项)/OMX.qcom.*/OMX.SEC.*` 完整兜底，MediaCodec 回落 OMX，不丢编解码能力。
- 验证：`init.svc.samsung-software-media-c2-hal-1-0` 空、无进程；本 boot `software.media.c2` 崩溃=0；OMX.google 62 项在。
- 备注：这是"禁用+兜底"，非让 c2.sec 恢复（硬修需旧 libutils/RefBase ABI shim，风险大、不建议）。

### 2026-12-08 launcher3 quickstep 开机崩（✅ 修复，真机验证 FATAL=0）
- 根因：`com.android.launcher3` 是 `PARTIALLY_DIRECT_BOOT_AWARE`，锁屏未解锁时 `TouchInteractionService.onCreate → TaskbarManagerImpl → DeviceProfile.<init> → LauncherPrefs.getSharedPrefs(kt:60)` 直接读 **CE** SharedPreferences → `IllegalStateException ... until user is unlocked` → service 崩（每次开机 FATAL×2）。
- 修复：`packages/apps/Launcher3/src/com/android/launcher3/LauncherPrefs.kt` 的 `getSharedPrefs()` 增加"未解锁则回落 `deviceProtectedSharedPrefs`"（`UserManager.isUserUnlocked` 判定），锁定窗口只读到默认值/上一 boot 的 device prefs。
- 验证：`m Launcher3QuickStep` + 整编 systemimage 刷 system；重启后 `Process: com.android.launcher3` FATAL=0、`credential encrypted storage` 异常=0、`TouchInteractionService` 正常运行。
- 踩坑：`/system` 是 system-as-root 只读底（`mount -o rw,remount /` 可写、push 可成功，但**重启后回滚到镜像原版**，oat 也回 02:33 旧的）→ 热替换不持久，必须整编刷 system。
- 注：默认 HOME 仍是 Launcher3QuickStep（非 Pixel NexusLauncher）；如需换默认可另做。

### 2026-12-08 相机 debuggable 复核 + vendor.opengles 早启链根因（低优先）
- 相机：`media.camera` 12 devices、`com.sec.android.app.camera` 12.0.01.54(PRIVILEGED) 在，hiddenapi 白名单有其条目 → debugabble=0 下相机依赖已覆盖，OK。
- vendor.opengles 早启链：`init.qcom.early_boot.sh` 以 `vendor_qti_init_shell` 运行，被拒 `{read} system_prop`（avc permissive=0）→ chip-id 检测失败 → `vendor.opengles.version` 空。`ro.opengles.version=196610` 已静态覆盖、Play 正常；链路修复需 vendor→plat(system_prop) 跨分区 sepolicy，低价值，暂列可选不做。

### 2026-12-08 蓝牙通话音频 — 实拨抓包（根因上移：APM 层，非 legacy select_devices）
- 连 Galaxy Buds(AC:80:FB:8F:B2:07) 实拨 VoLTE 抓 logcat：Telecom 侧正确（`TYPE_BLUETOOTH_SCO` route added / request to route to bluetooth）。
- **但 AudioPolicy 把通话输出设到听筒**：`AHAL_Module: The stream on port config id 15 connected to: [AudioDevice{type: OUT_SPEAKER_EARPIECE}]`，`AHAL_Telephony switchAudioMode: IN_COMMUNICATION`；全程**无** BT SCO 连接、无 `AHAL_StreamBluetooth` 通话路由。即 `setCommunicationDevice(BT_SCO)` 未成功 → 回落 earpiece（与 `audio_policy_configuration.xml:134` 注释"setCommunicationDevice(BT_SCO) finds it unavailable"一致）。
- 配置层是齐的（`audio_platform_info.xml` 有 `VOIP_COMM_BT_HEADSET→bt-sco/QUAT_MI2S_RX`、`VOIP_COMM_BT_MIC→QUAT_MI2S_TX`；`mixer_paths_tavil.xml` 有 `voip-call bt-sco`/`Voip_Tx QUAT_MI2S`；audio_policy 已把 `Bt Sco All` 端口挂 primary module）。`AHAL_StreamBluetooth applyParam failed` 是 A2DP 媒体流(isA2dp standby)，与通话 SCO 无关。
- 根因层级：**A16 AudioPolicy 的结构性错配**——BT SCO 在 A16 属 Bluetooth 模块，而 `ModuleBluetooth`(AOSP) 仅 A2DP/LE 不提供 SCO；SCO 实际走三星 legacy primary 模块(QUAT_MI2S)。仅挂端口不足以让 APM 认可，需改 **AIDL `ModuleLegacy`**（把 primary 上的 BT SCO 报成可用于通信设备）或 APM 侧适配。深水区，需反复插耳机迭代；暂记为已知限制。
