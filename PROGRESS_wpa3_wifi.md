# WPA3 / Wi-Fi 吞吐 —— 待办与现场记录（2026-11-26 夜）

明天从这里继续。构建已完成并推送（Launcher3QuickStep + SystemUI），4G 标签与抽屉
主题图标已验证。

## 已确认的事实

### 热点 WPA3（SSID: AndroidAP_9188 / 测试用 SaeTest）

生成的 hostapd 配置（/data/vendor/wifi/hostapd/hostapd_wlan0.conf）：

```
channel=36, hw_mode=a     # 5G
wpa=2, rsn_pairwise=CCMP
wpa_key_mgmt=WPA-PSK SAE   # WPA2/WPA3 过渡
ieee80211w=1, sae_require_mfp=1
sae_pwe=2                  # HnP only（不支持 H2E）
```

- AP 正常 beaconing，主机扫描可见安全类型 WPA3。
- 其他手机连不上 —— 失败点在客户端关联/SAE 握手，不在广播。
- 可疑点：dhd FullMAC AP 模式对 SAE 认证帧的支持；sae_pwe=2 与客户端 H2E 偏好；
  未启用 sae_offload。

明天要试的方向：
1. hostapd 配置生成里 `sae_pwe=0/1`（H2E）。
2. `sae_offload=1`（若 dhd 固件支持）。
3. 换回原厂 A12 hostapd（stock vendor 的 hostapd 与这套固件配套）。
4. 兜底：过渡模式里去掉 SAE（纯 WPA2），至少保证可用。

需要用户配合：用另一台手机连一次 AndroidAP_9188，报告卡在
"搜不到 / 密码错 / 一直转圈 / 连上没 IP" 哪一步。hostapd 已设 log_level DEBUG
（hostapd_cli -p /data/vendor/wifi/hostapd/ctrl -i wlan0 log_level DEBUG）。

### WPA3 客户端（用户路由器 CMCC-9MUx）

扫描结果（同位置）：

```
CMCC-9MUx      2472MHz  RSN-PSK+SAE  MFPC     ← 2.4G ch13
CMCC-9MUx-5G   5320MHz  RSN-PSK+SAE           ← 本位置 -88dBm
```

手机实际连接（cmd wifi status / iw）：

```
Security type: 2 (WPA2-PSK)，不是 SAE
freq 2472MHz, 11ax, -67..-71dBm
tx 68.5 / rx 34 Mbps, max 573
tx retries 695/3662
```

原因之一：WifiOverlay 里 `config_wifiSaeUpgradeEnabled=false`，过渡网络不会升级到
SAE，所以这张网实际走的是 PSK。

同一位置同 AP 的对照（Linux 主机 wlan0）：

```
-55dBm, 2472MHz, 40MHz MCS13, 216/162 Mbps
```

本机真实下行吞吐（主机当服务器，手机收，8s）：

```
基线            71.2 Mbps
APF 开启        92.5 Mbps
APF 关 / RPM 开  93.6 Mbps
```

→ 2.4G ch13 20MHz 下 70–93 Mbps 是 PHY 上限附近，不是 RX 塌陷；APF/RPM 开关在此
场景无影响。主机更高是因为 -55dBm + 40MHz 2SS。

未验证：5G 实际吞吐。需要用户在路由器旁连 CMCC-9MUx-5G 后抓：
`cmd wifi status`、`iw dev wlan0 link`、以及同 LAN 吞吐（主机 192.168.5.237 与手机
同网段，用 /tmp/measure_rx.py 方式：手机 nc -l，主机 python 发大流量）。

### 其他现场信息

- WiFi 驱动每次 up 都报
  `dhd_update_fw_nv_path: Couldn't find the nvram tag. current nvram path = nvram.txt`
  但 dmesg 没有 `nvram path not found`，NVRAM 实际加载情况未定。`/vendor/firmware`
  只有 `nvram.txt_1rh_esXX_bX` / `nvram.txt_*_semco_bX`，没有 `nvram.txt`。
  defconfig 里 `CONFIG_BCMDHD_NVRAM_PATH="/etc/wifi/nvram_net.txt"`，但运行中的
  kernel 参数显示 nvram.txt —— 说明跑的 kernel 与源码 defconfig 可能不一致。
  若 5G 吞吐确认异常，这里是首要排查点（缺 NVRAM 会导致天线链/功率/带宽降级）。
- hostapd DEBUG 已开（重启热点后需重设）。
- 主机 Wi-Fi 与手机 Wi-Fi 已恢复（主机连回 CMCC-9MUx）。

## 明天先做的事

1. 拿到用户"另一台手机连 WPA3 热点"的失败步骤 → 抓 hostapd DEBUG。
2. 拿到路由器旁 5G 的链路数据 → 判断是否 5G 速率真的被限。
3. 视结果改 hostapd SAE 参数 / 换 stock hostapd；5G 若异常则查 NVRAM。

## 重要：不要直接刷 vendor.img

当前设备上的 TEE 修复是运行时手工文件，尚未打包：
- /vendor/lib64：原厂 keymaster 库（NEEDED 改写成 libcr_km.so）+ libcr_km.so
- gatekeeper 服务二进制（NEEDED 改写）
- /vendor/lib64/km_tee、/vendor/lib64/a16 临时目录
- /system/bin/dnsmasq 目前是包装脚本 + dnsmasq.real
- /data/vendor/gatekeeper 手工创建

刷 vendor/system 前必须先把这些做进构建，否则热点/Wi-Fi/锁屏 PIN 会回退。

## 2026-11-27 02:25 根因：bcmdhd 的 SAE 模式选错

热点与客户端 WPA3 都栽在同一处：`bcmdhd_101_16` 当前是按 `-DWL_SAE`
（Broadcom 固件 offload 模式）编译的。这个模式假定上层是三星自家
supplicant，会消费 `BRCM_VENDOR_EVENT_SAE_KEY`；而 AOSP 的
wpa_supplicant/hostapd 在用户态做 SAE，需要的是 `-DWL_CLIENT_SAE`
（`wl_cfg80211.h` 注释原文：WL_SAE is for dongle-offload,
WL_CLIENT_SAE is for wpa_supplicant）。

两个方向的断点：

- 发送：`wl_cfg80211_mgmt_tx()` 里 `ieee80211_is_auth()` 分支和
  `wl_cfg80211_mgmt_auth_tx()` 整体被 `#ifdef WL_CLIENT_SAE` 包住。
  WL_SAE 构建下 hostapd 的 SAE commit 根本没有发送路径。
- 接收：AP 模式 `wl_notify_connect_status_ap()` 只有
  `#ifdef WL_CLIENT_SAE` 才把 `WLC_E_AUTH + DOT11_SAE` 交给
  `wl_handle_auth_event()` → `cfg80211_rx_mgmt()`。WL_SAE 构建下
  该事件被直接丢弃，hostapd 永远看不到客户端认证帧。

因此客户端在认证阶段超时，UI 只能显示“密码错误”。STA 侧之前
`MACEVENT: WLC_E_AUTH ... SAE FAILURE reason 30` 也是固件 offload
路径的失败，不是信号/密码问题。

改动：`kernel/.../bcmdhd_101_16/Makefile` 三处
`DHDCFLAGS += -DWL_SAE` → `-DWL_CLIENT_SAE`（保留
`CONFIG_CFG80211_SAE_BKPORT` 与 cfg80211 的 SAE 回移）。

验证方式：只刷 boot.img（不动 vendor/system，TEE 手工修复不受影响）。
刷前已备份当前 boot 到 `/home/dev/uwuaosp16/boot_backup_*.img`。
刷完后热点用原配置（AndroidAP_9188，WPA2/WPA3 过渡）复测，hostapd
日志会直接出现在 logcat 的 `hostapd` tag 里。

## 2026-11-27 04:16 最终结论：WL_SAE + hostapd offload 补丁，WPA3 热点通过

WL_CLIENT_SAE 的外部 SAE 在 BCM4375 上不可用：固件对 assoc_mgr
SEND_AUTH 直接回 `WLC_E_AUTH status 1 reason 1`，AP 侧也不上报认证帧。
正确路径是回到 WL_SAE（固件 SAE offload），由 hostapd 补 vendor 事件处理。

内核：
- `bcmdhd_101_16/Makefile` 三处恢复 `-DWL_SAE`。
- `wl_cfgvendor.c` `wl_cfgvendor_set_sae_password`：AP 已 START 后重设
  wpa_auth 会返回 -23；改为记录后继续设置 `WLC_SET_WSEC_PMK`（PMK 才是
  固件真正需要的）。

hostapd（AOSP）：
- `beacon.c`：SAE 时总是填 `params->sae_password`（不再要求驱动声明
  SAE_OFFLOAD_AP）。
- `driver_nl80211.c` `nl80211_set_ap`：START_AP 成功后用
  `OUI_BRCM 0x1018 / BRCM_VENDOR_SCMD_BCM_PSK(3)` 把密码下发给固件。
- `driver_nl80211_event.c`：处理 `BRCM_VENDOR_EVENT_SAE_KEY(34)`，解析
  peer/pmk，调用 `wpa_auth_pmksa_add_sae()` 注入 PMKSA（忽略固件 PMKID，
  让 hostapd 自己算）。
- `wpa_auth_ie.c`：客户端 assoc 里的 PMKID 与固件/自算不一致时，按 STA
  地址匹配 PMKSA 并采用客户端 PMKID，避免 INITPSK "No PSK" 与 M3
  reason 17。
- `hostapd/aidl/hostapd.cpp`：SAE 与过渡模式的 `sae_pwe` 改为 0
  （HnP-only），使 beacon 与 M3 的 RSNXE 一致；H2E 会让 S23 在 M3 后
  reason 17。
- WPA2 模式补 `wpa_key_mgmt=WPA-PSK`（否则 hostapd 默认 802.1X AKM）。

验证：S23（Android 16，随机 MAC 6e:10:db:f4:26:d8）连 AndroidAP_9188
（WPA3-SAE，2.4G ch2）：
```
AP-STA-CONNECTED, flags AUTH/ASSOC/AUTHORIZED/MFP
AKMSuiteSelector=00-0f-ac-8 (SAE), TKIP MIC failures=0
DHCP 10.12.243.75 (ip neigh REACHABLE)
```
内核版本 `4.14.357-openela+ #41`。

遗留：STA 侧（本机连 WPA3 路由器）仍需 supplicant 消费
`BRCM_VENDOR_EVENT_SAE_KEY` 的 PMK 注入；本次只完成 AP 侧。

注意：补丁版 hostapd 已直接写入 `/vendor/bin/hw/hostapd`（root shell
mv + restorecon）。刷 vendor.img 会把它覆盖回旧版，需重新推送或把补丁
纳入构建。

## 2026-11-27 05:20 WPA3 STA offload 完成

内核：`wl_cfg80211.c` 在 WL_SAE 下声明
`NL80211_EXT_FEATURE_SAE_OFFLOAD`。

supplicant：
- `driver.h` / `driver_nl80211_event.c`：新增 `EVENT_SAE_KEY`，解析
  Broadcom vendor event 34 的 peer/pmk；
- `sme.c`：SAE offload 时跳过本地软件 SAE（`sme_send_authentication`），
  `sme_associate` 带 `sae_password/passphrase`；`wpas_sae_offload_pmk`
  用固件 PMK 计算标准 PMKID 并 `wpa_sm_set_pmk`；
- `events.c` / `driver_common.c` 对应事件分发/字符串。

验证：`CMCC-9MUx-5G`（WPA3-SAE，5320MHz，-41..-48dBm）：
`Security type: 4`，PHY 960Mbps（max 1200，11ax），TCP 主机→手机
294Mbps。boot #43；supplicant md5 `c027cfbd82e4663ae23544cd6de1d802`
已写入 `/system/bin/hw/wpa_supplicant_avium`。

### 2.4G WPA3 现场

- 强制 2.4G WPA3（`CMCC-9MUx`，20:3a:eb:e7:48:98，ch13）：能连，
  SAE（Security type 4），PHY 130–172Mbps，RSSI -54..-59。
- 同 BSS 对照：2.4G WPA2 **50.4Mbps** / WPA3 **45.1Mbps**（另一次 23.9，
  速率控制/信道波动）。
- 2.4G 频段本身受限（ch13 拥塞 + 20/40MHz + 手机 Rx rate control），
  不是 SAE 特有的 10 倍衰减。用户仍报告“2.4G WPA3 没修好”，待明确是
  连不上、速率 1/10，还是自动不选 2.4G WPA3。
- **Tx/Rx 不对等**：`cmd wifi status` 显示 Tx 154 / Rx 34（同位置 2.4G
  WPA2 对照也出现）。`Rx Link speed` 是驱动上报的 last-Rx rate，不是
  带宽/能力上限；50MB 下载实测 45–50Mbps > 34，说明 34 不是数据上限。
  5G 也有同类的 Tx 680 / Rx 864（方向相反），Wi-Fi 两个方向是独立
  rate control。待下次 2.4G 下载时用 `iw dev wlan0 link` 的 rx/tx
  bitrate 在传输中复核；若 Rx 长期 34，再查 AP 对手机的 rate control
  和手机 2.4G Tx power（NVRAM 已确认加载），与 SAE 无关。

## 待修复清单（2026-11-27）

1. **2.4G WPA3**：复现用户实际失败点（连不上 / 速率 / 自动选择），抓
   supplicant 日志；必要时锁定 2.4G BSSID 或单独网络。
2. **WPA3 补丁纳入镜像**：
   - kernel：bcmdhd Makefile(WL_SAE)、wl_cfgvendor.c、
     wl_cfg80211.c(SAE_OFFLOAD)；
   - hostapd：beacon.c、driver_nl80211.c、driver_nl80211_event.c、
     wpa_auth_ie.c、hostapd/aidl/hostapd.cpp；
   - supplicant：driver.h、driver_nl80211_event.c、driver_common.c、
     events.c、sme.c/sme.h。
   当前设备 = boot #43 + 手工 hostapd(/vendor) + supplicant(/system)。
3. **Settings 振动强度档位 RRO（levels=3）**构建/推送；充电、电源键、
   录屏震动的来源仍未定位。
   - 桌面长按图标震动：Launcher3 `WorkspaceTouchListener.java:213` /
     `dragndrop/LauncherDragController.java:181` 的 `LONG_PRESS` haptic
     （`performHapticFeedback`），待定关闭或降强度/跟随滑轨。
4. **TEE/指纹**：VK `-10032`、TA `qsapp 48`，切换到三星 TEE
   keymaster/strongbox；KeyMint vendor 包、crypto/keymaster 拆分未进镜像。
5. **DPI 460、bionic close_range** 等系统改动待刷镜像持久。
6. **相机**：人像（SingleBokeh）、2x 长焦；录音底噪/断续。
7. **不要刷 vendor.img**：TEE 手工文件 + 补丁 hostapd 会被覆盖。

## Wi-Fi 速率基线（2026-11-27 实测）

```
2.4G WPA2 同 BSS:      50.4 Mbps
2.4G WPA3 同 BSS:      45.1 Mbps（另一次 23.9）
5G WPA2 (-wifi5):      255.7 Mbps（585 PHY）
5G WPA3 (CMCC-9MUx-5G):294.3 Mbps（960 PHY, 11ax）
主机 5G:               866/780 Mbps（VHT-MCS9 80MHz 2SS）
主机 2.4G:             135 Mbps tx（40MHz MCS7）
NVRAM:                 Download/Upload/compare succeeded（nvram.txt_1rh_es43_b1）
```

5G 的 TCP 约为半 PHY（WLAN↔WLAN 经同一信道两次）的 68–87%，属正常；
2.4G 的瓶颈是频段/信道/速率控制，不是 SAE。


## 2026-11-27 07:30 OTA 打包流程修正（boot + vendor TEE）

今晚发现两个会把包做废的坑：

1. `m bacon`/`m otapackage` 里的 `m` 会重编 boot.img（AOSP kernel+ramdisk，
   DTB 0 段、带 AVB footer），ABL 拒绝。必须在打包前 repack。
2. OTA 里的 vendor 不是 `out/.../vendor.img`：`add_img_to_target_files.py`
   如果 `IMAGES/vendor.img` 不存在，就从 target_files 的 `VENDOR/` 文件树
   重建（`AddVendor()`）。所以在 `out/.../vendor.img` 上做的 TEE 注入
   （simg2img/debugfs/img2simg）在 OTA 里会被**静默丢弃**——之前的
   `custom_beyond1q-ota.zip` 里根本没有 `libcr_km.so`。

正确做法（已写成 `make_ota_package.sh`）：

```
build_detached.sh            # 镜像 + vendor TEE 注入（HIDL 之后）
make_ota_package.sh
  ├─ repack boot（recipe_hdr_4096 + stock_dtb_tail_997113，osver 0x18000173）
  ├─ m -j2 target-files-package
  ├─ inject_vendor_tee_fixes.sh <target_files>/IMAGES/vendor.img
  ├─ cp boot_repacked.img     <target_files>/IMAGES/boot.img
  └─ ota_from_target_files <target_files 目录> out/.../custom_beyond1q-ota.zip
```

`ota_from_target_files` 传**目录**（Makefile 里也是
`$(patsubst %.zip,%,$(BUILT_TARGET_FILES_PACKAGE))`）；`AddVendor()` 看到
`IMAGES/vendor.img` 已存在就直接用，不会再从 VENDOR/ 重建（源码
`add_img_to_target_files.py` 里的 `if os.path.exists(img.name): return`）。

签名：`signapk` 包装脚本只 `exec java -jar`，必须给它配好
- `PATH` 加 `prebuilts/jdk/jdk21/linux-x86/bin`
- `LD_LIBRARY_PATH` 指到
  `prebuilts/module_sdk/conscrypt/current/host-exports/linux_glibc/x86_64/lib`
  （`prebuilts/sdk/tools/linux/lib64` 里的 conscrypt 与 signapk.jar
  RegisterNatives 不匹配；系统 JDK 完全没有 conscrypt）。

已校验：签名包 `boot.img` md5 = `9bd059133765e26d8b6137a53b80e2a9`
（3 段 DTB 997113、无 AVB、ks=48115485），`unzip -t` 通过，
vendor.new.dat 里能 grep 到 `libcr_km.so` / `gatekeeper-service.vendor`。

## 2026-11-27 07:30 2.4G 排查：NVRAM 根本没加载

设备上：

```
/sys/module/dhd/parameters/nvram_path = ""        # 空
/vendor/etc/wifi/nvram_net.txt                     # 不存在
dmesg 无 nvram 加载记录
```

内核 defconfig 默认是 `CONFIG_BCMDHD_NVRAM_PATH="/etc/wifi/nvram_net.txt"`
（`VENDOR_PATH` 拼成 `/vendor/etc/wifi/nvram_net.txt`），文件不存在，驱动
静默回退到 `nvram.txt`（也不存在），最终不加载任何板级校准。stock A12 是靠
内核里编译死的具体变体名（本机推测 `nvram.txt_1rh_es43_b1`）加载的；
AOSP 的 vendor 里没有任何组件会写 `nvram_path`（只有 `wifi_brcm.rc` chown）。

运行时实测（写 param + `svc wifi disable/enable`，会触发重新下载）：

| 变体 | ch13 (CMCC-9MUx) | 2.4G 下行 TCP |
|---|---|---|
| 无 NVRAM（默认） | 可见 | 67.6 Mbps |
| 1rh_es43_b1 (boardrev 0x1101) | **扫描不到** | — |
| 1rh_es41_b1 (boardrev 0x1401) | 可见 | 74.4 Mbps |

- 所有 1rh 变体 `ccode=CN`、`txchain=rxchain=3`、`aa2g=3`；es43 的
  boardrev 0x1101 明显比其他（0x1401/0x1402）老，加载后 ch13 消失，
  说明它和本机 RF/board rev 不匹配，不能硬编码。
- `Rx Link speed` 长期显示 34 Mbps，但同一时刻 TCP 实测 67–74 Mbps，
  证明这个字段是驱动上报的 last-rx-rate，不是实际速率上限；之前
  “Tx229/Rx34 不对等”是假象。
- 2.4G 的剩余差距（手机 74 vs 主机同位置 93）没有定论；下一步可试
  1rh_es42_b1、CS01_semco_b1，以及 AP 侧 20MHz/换信道对比。不要为了
  速率把不匹配的 NVRAM 写死进内核。

## 2026-11-27 07:30 卡二（CMCC，subId 1 / slot 1）定位

- 双 rild 都在跑：`rild -c 1`（slot0 电信）、`rild -c 2`（slot1 CMCC）；
  `ril.RildInit=1,1`，两张卡 `mSimState=LOADED`，subId 1 在
  SubscriptionManagerService 里是 available。
- `RILJ [PHONE1] > RADIO_POWER on=true` 得到 `< RADIO_POWER`，
  `UNSOL_RESPONSE_RADIO_STATE_CHANGED: 1`，RILD2 日志也有
  `DoRadioPower(): mPowerState(2) mRadioState(0)` / `Radio_Power State(1,0,3)`
  —— modem 电源是开的。
- 但 `[PHONE1] > DATA_REGISTRATION_STATE / VOICE_REGISTRATION_STATE /
  OPERATOR / QUERY_NETWORK_SELECTION_MODE` **没有任何 `<` 响应**，
  framework 因此停在 `mVoiceRegState=3(POWER_OFF)`、
  `mDataRegState=1(OUT_OF_SERVICE)`；`gsm.operator.numeric=46011,`（slot1 空）。
- RILD2 里有 `lazyInit failed, because of CP is not ready status. Request init
  again` 和 `IsRegisteredNetworkType(): netType[1] feature[00] state[0]`，
  请求路由表把 slot1 的请求丢了。方向是 Samsung rild 的 slot1 初始化
  （CP ready 判定 / sehBridge），不是 SIM 识别、不是 Settings 开关
  （`mobile_data2=1`、双卡设置都是开的）。

## 2026-11-27 08:00 刷机后卡 logo 的根因：OTA vendor 两处 post-build 处理全丢了

`add_img_to_target_files.py` 的 `AddVendor()` 会从 target_files 的 `VENDOR/`
文件树重建 `IMAGES/vendor.img`，而 `build_detached.sh` 对 vendor 的两处手术
都是在 out/.../vendor.img 上做的、只存在于镜像里：

1. `inject_vendor_hidl_libs.sh` —— 30 个没有 Soong 模块的 stock 库
   （libgralloc.qti.so、libdisplayconfig.qti.so、libqdMetaData.so、
   memtrack.msmnile.so、libaudioroute.so …）、QTI display allocator 服务、
   vendor 固件挂载点、`fstab.qcom` 的 keydata/keyrefuge 补丁
   （去掉 check、`errors=panic`）、logd restart。
2. `inject_vendor_tee_fixes.sh` —— libcr_km.so、原厂 A12 keymaster 库、
   patched gatekeeper。

前一版 OTA 只补了 TEE，没补 HIDL/挂载点/fstab。设备刷完后卡在开机 logo、
无 adb；回读分区确认 system=1795734377（新）、vendor 里有 libcr_km 但
`libgralloc.qti.so` / `libdisplayconfig.qti.so` / `libqdMetaData.so` /
`memtrack.msmnile.so` / `libaudioroute.so` 全部缺失，allocator 服务也不在
—— 显示 HAL 无法 link，fstab 也没打 keydata 补丁，足以造成卡 logo/panic。

修正：`make_ota_package.sh` 现在对 `IMAGES/vendor.img` 依次跑
`inject_vendor_hidl_libs.sh` → `inject_vendor_tee_fixes.sh`，再替换
`IMAGES/boot.img`、补 `INSTALL/bin/backuptool.sh`，最后
`ota_from_target_files`（目录输入）签名出包。校验时除了 boot md5，
还要在 vendor.new.dat 里 grep `libcr_km.so`、`libgralloc.qti.so`、
`vendor.qti.hardware.display.allocator-service`、`backuptool.sh`。

## 2026-11-27 14:00 TEE keymaster 通的关键：/firmware 符号链接

刷完 TEE 注入的 vendor 后，两个 keymaster HAL 都挂了：

```
android.hardware.keymaster@4.0-service_aosp:
  cannot locate symbol _ZN9keymaster16AndroidKeymasterC1EPNS_16KeymasterContextEm
  referenced by /vendor/lib64/libkeymaster4.so
android.hardware.security.keymint-service.avium:
  library android.hardware.security.rkp-V3-ndk.so not found
```

`_aosp` 是 AOSP 软件实现，链接的是 AOSP 的 libkeymaster4（ctor 只带
KeymasterContext*）；TEE 注入把 libkeymaster4 换成了原厂 A12 版（ctor 是
KeymasterContext*, size_t），ABI 对不上，必然起不来。

把原厂 A12 的 `android.hardware.keymaster@4.0-service` 手动推到
/data/local/tmp 运行（带 /vendor/lib64 + AOSP 的
android.hardware.keymaster@4.1.so）发现它卡在：

```
keymaster_tee: [ERR] QSEECom_start_app failed
keymaster_tee: [ERR] qc_handle is NULL
skeymaster4dev: can't open connection to trustlet; error: -49
```

原因是 `libskeymaster4device` 通过 `/firmware/image` 找 TA，而 rootfs 里没有
`/firmware`。stock `init.qcom.rc` 有 `symlink /vendor/firmware_mnt /firmware`，
但这套 system-as-root 镜像在那一拍 rootfs 只读，符号链接没建出来。

手工 `mount -o remount,rw / && ln -sfn /vendor/firmware_mnt /firmware` 后
重启该服务，日志变成：

```
skeymaster4dev: StrongBox keymaster is not registered yet (可忽略)
android.hardware.keymaster@4.0-service: Successfully generated hw keymater 4.0
HidlServiceManagement: Registered android.hardware.keymaster@4.0::IKeymasterDevice/default
keystore2: found android.hardware.keymaster@4.0::IKeymasterDevice with interface name default and seclevel TRUSTED_ENVIRONMENT
```

即真正的 TEE keymaster 起来了。之前 v131 把 rc 改成 `_aosp` 是因为当时
stock 服务报 `Could not register service (-2147483648)`，根因就是这个符号
链接，不是 A16 的 servicemanager。

### 改动（2026-11-27）

- `system/core/rootdir/create_root_structure.mk`：rootfs 里增加
  `firmware -> /vendor/firmware_mnt`（构建时生成，不靠 init 在只读 root 上
  创建）。这是树外补丁，`repo sync` 后要重新打。
- `vendor/samsung/sm8150-common/proprietary/vendor/etc/init/android.hardware.keymaster@4.0-service.rc`：
  服务改回 `/vendor/bin/hw/android.hardware.keymaster@4.0-service`（原厂
  TEE 服务）。
- `device/samsung/sm8150-common/keymaster_service/`：原厂 keymaster 服务
  二进制，Soong 模块 `avium_keymaster40_service`（stem 保持原文件名，
  vendor: true，装到 /vendor/bin/hw）。
- `common.mk`：`_aosp` 从 PRODUCT_PACKAGES 移除，换成
  `avium_keymaster40_service`。
- `keymint/avium.keymint.rc`：加 `disabled`。那个服务是 AOSP 软件
  KeyMint（libpuresoftkeymasterdevice），启动也缺
  rkp-V3/libkeymint/keymint utils 的 vendor 变体；留着只会 crash-loop，
  而且会让 keystore2 选到 SOFTWARE 级别。禁用后 keystore2 用 HIDL
  keymaster 的 TEE 实现。
- `inject_vendor_tee_fixes.sh`：额外把 AOSP 的
  `android.hardware.keymaster@4.1.so` 从 out/system/lib64 注入
  /vendor/lib64（libskeymaster4device 运行时需要它，Soong 只出 system
  变体）。
- `make_ota_package.sh`：打包前把 `out/.../vendor.img`（m 真正构建的镜像）
  直接拷成 `IMAGES/vendor.img`，不再让 add_img_to_target_files 从 VENDOR/
  树重建——实测那条路径会把 VENDOR/ 里存在的 libbinder_ndk.so 等文件丢掉。

### 2026-11-27 15:30 实现修正（上面的“改动”清单）

- 原厂 keymaster 服务**没有**用 Soong 模块装：vendor/samsung 的 blob 模块
  `android.hardware.keymaster@4.0-service` 本身已经生成安装规则，再加一个
  同 stem 的模块会让 kati 报
  `overriding commands for target .../vendor/bin/hw/android.hardware.keymaster@4.0-service`。
  但那个 blob 模块并不在本产品的安装集里，镜像里始终没有这个二进制。
  最终改成由 `inject_vendor_tee_fixes.sh` 直接注入：
  `vendor/samsung/.../proprietary/vendor/bin/hw/android.hardware.keymaster@4.0-service
   -> /bin/hw/android.hardware.keymaster@4.0-service`（0755，
  `hal_keymaster_default_exec`）。`vendor_file_contexts` 里本来就有这个
  路径的规则。
- `/firmware` 符号链接在构建时就写进 system 镜像需要两步：
  1. `system/core/rootdir/create_root_structure.mk` 里加
     `ln -sfn /vendor/firmware_mnt $(TARGET_ROOT_OUT)/firmware`；
  2. `system/sepolicy/private/file_contexts` 加
     `/firmware u:object_r:rootfs:s0`。否则 e2fsdroid 报
     `set_selinux_xattr: No such file or directory searching for label "/firmware"`，
     system.img 直接构建失败。
  这两个和 create_root_structure.mk 都是树外补丁，`repo sync` 后要重打。
- `common.mk` 只移除 `_aosp`，不新增 keymaster 服务包。
- 构建后 boot 的 md5 会随内核构建号变化（本次 99a12f2a…）；kernel 源没改，
  DTB 仍是 3 段 997113、无 AVB。

## 2026-11-27 17:30 能解锁了：keystore2 需要两套 keymaster，且必须隔离

现象：gatekeeper TEE 验签成功（`GK Verify End [0]`），但
`gatekeeperd: Cannot deliver auth token. Unable to communicate with Keystore.`
（5s binder 超时），LockSettings 判密码错。

根因链：

1. A16 keystore2 启动时必须拿到
   `android.hardware.security.keymint.IKeyMintDevice/default`（AIDL），
   否则 6 次重试后 Rust panic，user 0 永远 RUNNING_LOCKED。
2. 光有软件 KeyMint 还不够：keystore2 的 compat 路径还会去拿 HIDL
   `android.hardware.keymaster@4.0::IKeymasterDevice/default` 作为 TEE 设备。
   它不在时 keystore2 卡在 `createMintDevice(...)`，永远不注册
   `android.security.authorization`；gatekeeperd 需要这个服务才能把
   auth token 交给 keystore → 密码必错。
3. 两套库 soname 相同、`AndroidKeymaster` 构造函数 ABI 不同：
   AOSP `(KeymasterContext*, size_t, int)` vs 三星 `(KeymasterContext*, size_t)`，
   不能共用 /vendor/lib64。

最终布局：

```
/vendor/lib64/                AOSP 软件 KeyMint 栈（keystore2 的 AIDL 设备）
  libkeymaster4.so            （AOSP soong vendor 变体，102904 B）
  libpuresoftkeymasterdevice.so
  libkeymaster_messages.so
  libkeymaster_portable.so
  libsoft_attestation_cert.so
  libkeymint.so
  android.hardware.security.rkp-V3-ndk.so
  lib_android_keymaster_keymint_utils.so
  libcr_km.so                 （gatekeeper 用）

/vendor/lib64/tee_km/         三星 A12 TEE 栈，只给 keymaster@4.0 进程
  libkeymaster4.so + support/helper/messages/portable/deviceutils/utils
  libpuresoftkeymasterdevice.so libqtikeymaster4.so libskeymaster4device.so
  android.hardware.keymaster@4.1.so

/vendor/bin/hw/android.hardware.keymaster@4.0-service.tee   （wrapper）
  #!/system/bin/sh
  export LD_LIBRARY_PATH=/vendor/lib64/tee_km
  exec /vendor/bin/hw/android.hardware.keymaster@4.0-service "$@"
```

rc 里 `vendor.keymaster-4-0` exec 的是 wrapper（`hal_keymaster_default_exec`
标签由注入脚本写）。`/firmware -> /vendor/firmware_mnt` 仍是 TEE TA 打开的
前提。

验证成功日志：

```
I/HidlServiceManagement: Registered android.hardware.keymaster@4.0::IKeymasterDevice/default
I/keystore2: Shared secret negotiation concluded successfully.
I/keystore2: No StrongBox Keymint available, so no RoT transfer
Service android.security.authorization: found
```

之后 PIN 可以解锁。

注意：vaultkeeper 仍然 `-10032 / There is no VK ID`，是独立的 VK/TA 问题；
KNOX/FBE 高级功能另说。TEE 真正被 keystore 用于日常密钥，还需要 AIDL
KeyMint → libskeymaster4device 的桥；当前 HIDL TEE 设备是 keystore2 的兼容
设备，软件 KeyMint 是主设备。

## 2026-11-27 18:00 不需要自己写桥：AOSP 的 km_compat 已经能包 HIDL TEE

结论先行：A16 keystore2 自带 `keystore2_km_compat`，它会把 HIDL
keymaster@4.0 包装成 AIDL KeyMint。前提是**设备 manifest 里不要声明
`android.hardware.security.keymint.IKeyMintDevice/default`**：

- 声明了 → `keymint_service_name()` 返回 Some，keystore2 走
  `retry_get_interface` 6 次，找不到就
  `Failed to create service ... mandatory security level TEE` 直接 panic；
  这就是之前停掉软件 KeyMint 就必崩的原因。
- 不声明 → 走 `keystore2_km_compat::add_keymint_device_service()`，日志：
  ```
  Add emulation wrapper around Keymaster device for security level:
  TRUSTED_ENVIRONMENT
  Successfully registered Keystore 2.0 service.
  ```
  这条路径的底层就是 HIDL keymaster@4.0（三星 TEE）。

实测（设备上）：

```
keystore_cli_v2 generate --name=ztest --seclevel=tee
keystore_cli_v2 get-chars --name=ztest
  Hardware:  ALGORITHM ORIGIN PURPOSE ... KEY_SIZE OS_VERSION ...
  Software:  CREATION_DATETIME USER_ID
keystore_cli_v2 sign-verify --name=ztest   -> Sign: 256 bytes / Verify: OK
```

即密钥确实生成在 TEE 里，签名走 TEE。

因此最终配置（替代“自己写 AIDL→libskeymaster4device 桥”）：

- `device/samsung/sm8150-common/manifest_stock_backfill.xml`：删掉
  `IKeyMintDevice/default`、`IRemotelyProvisionedComponent/default`、
  `ISharedSecret/default`、`ISecureClock/default` 四个 AIDL 声明。
- `keymint/avium.keymint.rc`：软件 KeyMint 服务 `disabled`（二进制还在，
  但绝不能再成为 mandatory TEE）。
- HIDL keymaster 4.0（三星 TEE）保留，走 `tee_km` 隔离 + wrapper。
- `inject_vendor_tee_fixes.sh`：除了注入库/rc，还会从镜像的
  `/etc/vintf/manifest.xml` 里剥掉这四个 AIDL 块（构建产物里仍有）。

副作用：`ISharedSecret` 不再存在，keystore2 会周期性打
`Unable to connect 'android.hardware.security.sharedsecret.ISharedSecret/default'`
的 warn（RKP/RoT transfer 用），不影响普通密钥操作；要消除得给 TEE 写
IRemotelyProvisionedComponent，那是另一个工程。

VK 仍然是 `-10032 / There is no VK ID`，与本路径无关。

## 2026-11-27 18:30 换 KeyMint 实现会让旧 PIN 失效（已处理）

把 keystore 从软件 KeyMint 切到 TEE km_compat 后，解锁报错但不是密码错：

```
keystore2: upgrade_keyblob_if_required_with(key_id=...) -> Error::Km(INVALID_KEY_BLOB)
SyntheticPasswordCrypto: Failed to decrypt blob / InvalidKeyException
```

gatekeeper 验签本身成功（`GK Verify End [0]`），auth token 也成功
`add_auth_token`，坏在 synthetic password 的 keystore keyblob 是软件
KeyMint 包的，TEE 解不开。

因为 `/data` 没有 FBE（fstab 里 userdata 只有 `latemount,wait`，无
`fileencryption=`），处理方式是重置锁屏与 keystore，不动用户文件：

```
rm -f /data/system/locksettings.db*
rm -rf /data/system/gatekeeper /data/system/users/0/gatekeeper /data/system/users/0/spblob
rm -f /data/vendor/gatekeeper/gatekeeper.*
rm -f /data/misc/keystore/*
```

重启后 `State: RUNNING_UNLOCKED`，`/sdcard` 正常；用户需重新设置 PIN，
新 PIN 直接建在 TEE 上。代价：所有应用里用 AndroidKeyStore 的密钥失效
（需要重新登录/重建），文件与照片不受影响。

## 2026-11-27 18:35 指纹也随之好了（TEE keymaster 的直接收益）

重置锁屏后用户重新录入指纹成功。`dumpsys fingerprint`：

```
prints: count=1 accept=2 reject=0
authEndedFor(... wasSuccessful=true)
HAL deaths since last reboot: 0
```

之前 BAuth_Hat_OP rv 28 / “无法完成指纹设置”是因为 gatekeeper/keymaster 的 TEE
链断（软件 KeyMint 没有 TEE HAT）。现在 keystore2 用 km_compat + 三星
keymaster@4.0 TEE，HAT 正常，指纹注册/认证都通过。

VaultKeeper 仍然 `-10032 / There is no VK ID`，但它不再阻断指纹。

## 2026-11-27 18:45 卡二修好：rild2 需要开机后重启一次

现象（修复前）：slot1 subId=1、CMCC SIM LOADED、rild2 正常收
RADIO_POWER、也回 REGISTRATION_STATE，但一直是
`NOT_REG_MT_NOT_SEARCHING_OP` / `NOT_REG_MT_SEARCHING_OP`，
`mChannelNumber=-1`、signal 全 unknown，`gsm.operator.numeric` 只有
`46011,`（slot1 空）。modem 日志里 NAS_SYS_INFO_IND 在正常上报，
`Initialize(): stackId = 1` 也对——不是 RIL 挂掉，是第二套栈没真正开始搜网。

修复：在设备上执行一次

```
setprop ctl.restart ril-daemon1
```

约 10 秒后 slot1 变成 `IN_SERVICE`，operator CMCC、`46000`、
`mChannelNumber=3590`，之后保持注册。

固化到 `romfix.rc`：

```
on property:sys.boot_completed=1
    exec - root root -- /system/bin/sh -c "sleep 8; setprop ctl.restart ril-daemon1"
```

已验证完整重启后 slot1 自动 IN_SERVICE，无需人工干预。
`inject_vendor_tee_fixes.sh` 会把 romfix.rc 注入 vendor 镜像。

## 2026-11-27 19:30 状态栏被应用侵占（A16 E2E 强制）与长按/录屏振动

### 状态栏

QQ 主页头像/昵称/加号画在状态栏下面，和时钟、信号图标重叠。`dumpsys window`
里该窗口带 `EDGE_TO_EDGE_ENFORCED`：A16 对 targetSdk >= 35 的应用强制
edge-to-edge，`mDecorFitsSystemWindows=false`、状态栏透明，应用若没做 inset
就会侵占状态栏。

ROM 级处理：`frameworks/base/core/java/com/android/internal/policy/PhoneWindow.java`
的 `isEdgeToEdgeEnforced()` 直接返回 false（保留显式
`setDecorFitsSystemWindows(false)` 的应用仍可 E2E）。这样所有应用回到
A12 式布局：内容从系统栏下方开始，状态栏保持自己的底色。
`mEdgeToEdgeEnforced=false` → 不设 `PRIVATE_FLAG_EDGE_TO_EDGE_ENFORCED`，
`mDecorFitsSystemWindows` 保持 true。

### 振动

`dumpsys vibrator_manager` 显示两类：

```
launcher3 performHapticFeedback(constant=0) -> HEAVY_CLICK(STRONG) scale HIGH(1.40)
systemui  performHapticFeedback(constant=1) -> CLICK(STRONG)       scale HIGH(1.40)
```

- Launcher 长按（空白处菜单 + 图标拖拽）原来用
  `HapticFeedbackConstants.LONG_PRESS`，映射到 `EFFECT_HEAVY_CLICK`，在
  强度 HIGH(1.4×) 下很震手。改成 `CONTEXT_CLICK`（映射
  `EFFECT_TICK`），仍然走 TOUCH usage，跟随“触摸反馈”强度滑轨。
  三个位置：WorkspaceTouchListener、LauncherDragController、
  SecondaryDragController。
- 录屏的震动不是按键 haptic，而是 `RecordingService` 给录屏常驻通知建的
  channel：`channel.enableVibration(true)`。改成 false，录屏开始/结束不再
  震通知振动。

## 2026-11-27 21:10 空心信号修复并验证

根因两条：

1. 三星 rild 不发 AOSP `UNSOL_SIGNAL_STRENGTH`（它发 OEM unsol 11084），
   `SET_SIGNAL_STRENGTH_REPORTING_CRITERIA` 又返回 error 6；
2. A16 `SignalStrengthController.shouldRefreshSignalStrength()` 只对
   opportunistic 订阅轮询，普通卡永不主动拉取，所以框架 `SignalStrength`
   一直是 `Integer.MAX_VALUE`（4636 里 2147483647 dBm / 99 asu）。

修复：

- `SignalStrengthController` 构造后 5s 主动 poll 一次；
  `shouldRefreshSignalStrength()` 在 stale 且 data/voice IN_SERVICE 时也返回
  true；原有 CellInfo 兜底逻辑保留（RIL 返回空时用注册小区补）。
- `romfix.rc` 开机序列改为
  `stop vendor.radio-compat-avium → restart ril-daemon1 → start ...`：
  rild 一死，AOSP radio compat 的 death recipient 会 `LOG(FATAL)` 退出，
  先停掉它再重启 rild2 就不会把信号更新带崩。

刷入验证（完整重启后）：

```
gsm.operator.numeric = 46011,46000
phone0: IN_SERVICE, LTE rssi=-53 rsrp=-79 level=4
phone1: IN_SERVICE, LTE rssi=-55 rsrp=-79 level=4
```

即 4636 与状态栏都会显示真实电平，双卡同时在线。

## 2026-11-27 22:40 2.4G 复核：瓶颈在 AP 下行速率控制

本机 Wi-Fi 模块标识（/sys/wifi/cid）：
```
murata_mur_1rh_es43
Nv_info: BCM4375 Beyond1_US, MURATA 1RH ES4.3_20181201_BCM4375B1_FW259.1
CLM_ver: 9.9.5_SS_BY1Q201020
```
即 es43 就是本机正确的 NVRAM 变体，且现在开机自动加载成功
（dmesg: Download, Upload and compare of NVRAM succeeded）。

实测（AP = CMCC-9MUx，ch13 2472MHz，40MHz，手机 -50dBm）：

| 变量 | 下行 TCP | rx bitrate |
|---|---|---|
| es43 NVRAM | 17.3 Mbps | 34 |
| es41 NVRAM | 16.3 Mbps | 34 |
| 无 NVRAM | 18.2 Mbps | 34 |
| 关蓝牙 | 16.7 Mbps | 34 |
| 主机也切到 2.4G 同 BSS | 13.9 Mbps | 34 |
| 当前 WPA2（非 SAE） | 同上 | 34 |

对照：主机同 BSS/ch13 `rx 360 Mbps VHT-MCS9 40MHz 2SS`、`-39 dBm`；
手机 Tx 206–229 Mbps、txpower 31 dBm、country CN。5G 同路由 294 Mbps。

结论：NVRAM 变体、BT 共存、SAE/PMF、发射功率都已排除；AP→手机的
2.4G 下行被 AP 的 rate control 压在 34 Mbps。手机 2.4G 接收比主机弱
11 dB，可能是位置/天线差异。软件侧无剩余可调项。

待用户在路由器侧验证：2.4G 改 20MHz 或换 1/6/11 信道；或换另一个
2.4G AP 对比。若换 AP 仍 34 Mbps，则要查手机 2.4G Rx 天线/RF。

## 2026-11-28 23:30 夜间自测结果（E2E/4636/振动/信号）

刷入 23:22 的包（md5 549d22bf…，boot 99a12f2a…）后自测：

- 双卡：`gsm.operator.numeric=46011,46000`，两卡 LTE `level=4`、
  rsrp≈-80/-81；`android.security.authorization` 正常；TEE 密钥
  generate/sign-verify 通过。
- Launcher3QuickStep.apk / SystemUI.apk 的设备上 md5 与构建产物一致
  （30acfc5d… / 0d0aea11…），振动补丁确在包里。
- framework.jar 里存在补丁字符串 `ignoring edge-to-edge request`，
  E2E 强制内缩代码确在镜像中。
- 设备有锁屏凭据（`cmd lock_settings get-disabled` = false），
  adb shell 启动 Activity 被 keyguard 拒绝（result -92），因此
  QQ 主界面截图、4636 的 dBm 显示、长按手感这三项无法在锁屏下自测，
  留给用户解锁后确认。
- 无内核 panic；radio compat 未再出现死亡重启；
  adb 断连看门狗（10 分钟阈值，zh-CN-XiaoxiaoNeural 女声播报）已启动。

### 2.4G 结论（已尽量排除）

AP→手机下行被 AP rate control 固定在 34 Mbps（实测 14–18 Mbps TCP），
手机 Tx 172–229 Mbps；es43/es41/无 NVRAM、关 BT、WPA2 均无变化；
主机同 BSS 为 360 Mbps。需要路由器侧改 20MHz/换信道或换 AP 复测。

## 2026-11-28 23:40 VK 与相机的静态结论

### VaultKeeper

`/vendor/bin/vendor.samsung.hardware.security.vaultkeeper@2.0-service` 与
`/vendor/bin/vaultkeeperd` 的 md5 和原厂 A12 dump 完全一致（e0e7bb68… /
b202dc7f…），运行用户 system，/keydata、/keyrefuge 权限也是 system:system 700。
但 TA 侧仍返回 -10032 / "There is no VK ID"。

关键证据：**原厂 baseline 里 `init.svc.vaultkeeper` 就是 `restarting`**
（props_all.txt），即这个问题在 A12 原厂状态下已经存在，不是本移植引入的。
/keydata 里的 ID blob 已失效（可能此前解锁/维修/跨版本导致）。
要修只能重新 provision VK ID，属于 Samsung 安全链的独立课题，风险高于收益，
暂不动。

### 相机

`dumpsys media.camera`：back 逻辑相机有
`android.logicalMultiCamera.physicalIds`（多摄）和 `android.control.zoomRatioRange`，
长焦物理相机存在；Portrait/SingleBokeh 依赖三星相机 App + HAL 扩展 key，
必须在解锁后实际打开相机复现日志才能定位。
