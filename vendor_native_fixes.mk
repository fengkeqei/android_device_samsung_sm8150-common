# Stock vendor libs that must NOT be shipped in /vendor/lib64.
#
# The eight below are also provided by the system namespace (they are LLNDK /
# public.libraries.txt entries in the system linker.config.pb). Shipping a stock
# copy in /vendor as well makes linkerconfig abort while resolving provides:
#
#   linkerconfig: duplicate: libandroid_net.so is provided by default and
#                 system in [vendor]
#   linkerconfig: Fatal signal 6 (SIGABRT)
#   init: failed to execute linkerconfig
#
# and that abort is fatal, not cosmetic: no /linkerconfig/ld.config.txt is
# generated, so every process falls back to a stub search path with only
# /system/lib64. libandroidicu.so lives in the i18n APEX, so keystore2,
# qseecomd and odsign all die with
#   library "libandroidicu.so" not found: needed by /system/lib64/libsqlite.so
# and the device hangs on the boot logo.
#
# They are therefore dropped here instead of being installed and deleted again
# by inject_vendor_hidl_libs.sh. The 1280 vendor blobs that DT_NEED them
# resolve from the system namespace at runtime (verified on device: none of
# these files exist in /vendor/lib64 and the vendor namespace still links).
#
# Removed: libandroid_net, libapexsupport, libbinder_ndk, liblog,
#          libnativewindow, libselinux, libsync, libvndksupport
PRODUCT_PACKAGES += \
    samsung_stock_lib64_android_hardware_common_V1_ndk_platform_so \
    samsung_stock_lib64_android_hardware_light_V1_ndk_platform_so \
    samsung_stock_lib64_android_hardware_power_V1_ndk_platform_so \
    samsung_stock_lib64_android_hardware_vibrator_1_0_so samsung_stock_lib64_android_hardware_vibrator_1_1_so \
    samsung_stock_lib64_android_hardware_vibrator_1_2_so samsung_stock_lib64_android_hardware_vibrator_1_3_so \
    samsung_stock_lib64_libSurfaceFlingerProp_so \
    samsung_stock_lib64_libegl_flags_so \
    samsung_stock_lib64_libgraphicsenv_so samsung_stock_lib64_libipanat_so \
    samsung_stock_lib64_libnativebridge_lazy_so samsung_stock_lib64_libnativeloader_lazy_so \
    samsung_stock_lib64_libnetd_client_so \
    samsung_stock_lib64_libpackagelistparser_so samsung_stock_lib64_libs8_so \
    samsung_stock_lib64_vendor_samsung_hardware_snap_1_2_impl_so \
    samsung_stock_lib_android_hardware_common_V1_ndk_platform_so \
    samsung_stock_lib_android_hardware_vibrator_1_0_so samsung_stock_lib_android_hardware_vibrator_1_1_so \
    samsung_stock_lib_android_hardware_vibrator_1_2_so samsung_stock_lib_android_hardware_vibrator_1_3_so \
    samsung_stock_lib_libSurfaceFlingerProp_so \
    samsung_stock_lib_libegl_flags_so \
    samsung_stock_lib_libgraphicsenv_so \
    samsung_stock_lib_libnativebridge_lazy_so \
    samsung_stock_lib_libnativeloader_lazy_so \
    samsung_stock_lib_libnetd_client_so samsung_stock_lib_libpackagelistparser_so \
    samsung_fw_CAMERA_ICP_elf \
    samsung_fw_bcmdhd_clm_blob samsung_fw_bcmdhd_mfg_bin_b1 samsung_fw_bcmdhd_mon_bin_b1 samsung_fw_bcmdhd_sta_bin_b1 \
    samsung_fw_cs35l40_bot_dsp1_spk_prot_calib_bin samsung_fw_cs35l40_bot_dsp1_spk_prot_bin \
    samsung_fw_cs35l40_bot_dsp1_spk_prot_wmfw samsung_fw_cs35l40_rcv_dsp1_spk_prot_calib_bin \
    samsung_fw_cs35l40_rcv_dsp1_spk_prot_bin samsung_fw_cs35l40_rcv_dsp1_spk_prot_wmfw samsung_fw_dax_param_bin \
    samsung_fw_ipa_fws_b00 samsung_fw_ipa_fws_b01 samsung_fw_ipa_fws_b02 samsung_fw_ipa_fws_b03 samsung_fw_ipa_fws_b04 \
    samsung_fw_ipa_fws_elf samsung_fw_ipa_fws_mdt samsung_fw_ipa_uc_b00 samsung_fw_ipa_uc_b01 samsung_fw_ipa_uc_b02 \
    samsung_fw_ipa_uc_elf samsung_fw_ipa_uc_mdt samsung_fw_nvram_txt_1rh_es11_b0 samsung_fw_nvram_txt_1rh_es12_b0 \
    samsung_fw_nvram_txt_1rh_es13_b0 samsung_fw_nvram_txt_1rh_es32_b0 samsung_fw_nvram_txt_1rh_es41_b1 \
    samsung_fw_nvram_txt_1rh_es42_b1 samsung_fw_nvram_txt_1rh_es43_b1 samsung_fw_nvram_txt_CS01_semco_b1 \
    samsung_fw_nvram_txt_ES00_semco_b0 samsung_fw_nvram_txt_ES01_semco_b0 samsung_fw_nvram_txt_ES02_semco_b0 \
    samsung_fw_nvram_txt_ES03_semco_b0 samsung_fw_nfc_libpn553_fw_so samsung_gk_gatekeeper_default \
    samsung_gk_libcrypto_gk samsung_soundtrigger_rc samsung_keep_firmware_mnt samsung_keep_firmware_modem \
    samsung_keep_dsp samsung_frag_android_hardware_bluetooth_1_0_service_xml

# TEE keymaster payloads are declared as Soong modules in
# device/samsung/sm8150-common/tee_keymaster/Android.bp. The stock HIDL
# keymaster service resolves them by original soname from /vendor/lib64 (the
# vendor namespace is isolated and does not search subdirectories), so they are
# installed flat. AOSP's clashing copies are installed with a ".aosp" stem.
#
# The five libraries also shipped by stock (libkeymaster_helper,
# libskeymaster4device, libkeymasterdeviceutils, libkeymasterutils,
# libqtikeymaster4) are patched in proprietary/vendor/lib64 and installed by
# their existing stock modules below, not by tee_keymaster/Android.bp.
# libkeymaster_portable / libpuresoftkeymasterdevice stay AOSP.
#
# These payloads used to be written into vendor.img by
# inject_vendor_tee_fixes.sh; a plain `m vendorimage` now produces an image
# whose lock screen PIN works.
#
# Without them the HIDL keymaster@4.0 HAL never registers, keystore2 has no
# TRUSTED_ENVIRONMENT device, gatekeeperd cannot issue auth tokens and every
# PIN is rejected.
PRODUCT_PACKAGES += \
    libtee_km_keymaster4 \
    libtee_km_keymaster4support \
    libtee_km_keymaster4_1support \
    libtee_km_keymaster_messages \
    libtee_km_keymaster41_anchor \
    libtee_km_tee_libkeymaster_messages \
    libtee_km_tee_libkeymaster_portable \
    libtee_km_tee_libpuresoftkeymasterdevice \
    libtee_cr_km

# Note on what is deliberately NOT here: libkeymint.so,
# lib_android_keymaster_keymint_utils.so, android.hardware.security.rkp-V3-ndk.so,
# uwu.gatekeeper-service.vendor and uwu.keymint.rc are all installed by
# existing modules (AOSP source builds in system/keymaster and
# hardware/interfaces, uwu.gatekeeper-service.vendor via common.mk, the rc via
# PRODUCT_COPY_FILES). Declaring prebuilt duplicates of any of them makes kati
# fail with "overriding commands for target".

# Stock vendor blobs declared in Android.bp (vendor_libs set).

# Stock vendor blobs without an AOSP module (vendor_libs set).

# Vendor blobs with no other install rule (vendor_libs set).

# Vendor blobs with no other install rule (vendor_libs set).
PRODUCT_PACKAGES += \
    samsung_vblob_android_hardware_gatekeeper_1_0_impl \
    samsung_vblob_libOmxSwVdec \
    samsung_vblob_libOmxSwVencMpeg4 \
    samsung_vblob_libbatching \
    samsung_vblob_libdisplaydebug \
    samsung_vblob_libdrmutils \
    samsung_vblob_libgeofencing \
    samsung_vblob_libgpu_tonemapper \
    samsung_vblob_libgralloccore \
    samsung_vblob_libgrallocutils \
    samsung_vblob_libmm_omxcore \
    samsung_vblob_libqdutils \
    samsung_vblob_libqservice \
    samsung_vblob_libsdmcore \
    samsung_vblob_libsdmutils \
    samsung_vblob_hw_android_hardware_graphics_mapper_3_0_impl_qti_display \
    samsung_vblob_hw_android_hardware_graphics_mapper_4_0_impl_qti_display

# Camera/media implementation blobs (see Android.bp).

# Stock-preferred implementation libraries (prefer: true in their AOSP packages).
PRODUCT_PACKAGES += \
    libwifi-hal \
    libdisplayconfig.qti \
    libgralloc.qti \
    libqdMetaData

# Camera implementation libraries pulled via vendor anchors.
PRODUCT_PACKAGES += \
    samsung_camera_libs64 \
    samsung_camera_libs32

# AOSP-built interface libraries for the prebuilt vendor HALs (dependency anchors).
# Round 80: android.hardware.wifi.supplicant.xml (the AIDL v5 VINTF fragment
# from external/wpa_supplicant_8) is no longer selected. It declares the AIDL
# ISupplicant instance, which made the framework prefer the removed uwu
# implementation, and it conflicts by install path with the HIDL fragment
# (samsung_vintf_wifi_supplicant_hidl).
PRODUCT_PACKAGES += \
    samsung_vendor_libs_anchor64 \
    samsung_vendor_libs_anchor32 \
    samsung_vendor_allocator_service \
    samsung_vintf_display_allocator \
    samsung_vintf_graphics_mapper \
    android.hardware.keymaster@4.0-service

# Vendor blobs with no AOSP module (GPS/loc/OpenCL/xml/syna).
PRODUCT_PACKAGES += \
    samsung_vblob_libgps_utils \
    samsung_vblob_liblocation_api \
    samsung_vblob_libloc_core \
    samsung_vblob_libOpenCL \
    samsung_vblob_libsynaFpSensorTestNwd \
    samsung_vblob_libxml \
    libqti-perfd-client_prebuilt \
    vendor.samsung.hardware.light-V1-ndk_platform

PRODUCT_PACKAGES += \
    samsung_binder_anchor32

# Camera device impl libraries (stock blob via prefer: true).
PRODUCT_PACKAGES += \
    camera.device@3.2-impl \
    camera.device@3.3-impl \
    camera.device@3.4-impl \
    camera.device@3.5-impl

# Stock Samsung camera-looper provider (see its Android.bp prefer block).
PRODUCT_PACKAGES += \
    libsensorndkbridge
