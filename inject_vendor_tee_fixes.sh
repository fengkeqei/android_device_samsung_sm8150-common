#!/usr/bin/env bash
#
# Merge the runtime TEE fixes into the built vendor image.
#
# The device currently runs with:
#   - stock A12 keymaster libs (NEEDED rewritten to libcr_km.so)
#   - libcr_km.so (stock A12 libcrypto renamed, SONAME libcr_km.so)
#   - patched uwu.gatekeeper-service.vendor (NEEDED libcr_km.so)
# These files live only in /vendor on the device. Without this step a fresh
# vendor image (and the built-in OTA zip) replaces them with the A16/AOSP
# versions that link against the A16 libcrypto and crash TEE.
#
# Usage: inject_vendor_tee_fixes.sh [vendor.img]
#
set -euo pipefail
cd "$(dirname "$0")/../../.."

IMG=${1:-out/target/product/beyond1q/vendor.img}
SRC=device/samsung/sm8150-common/vendor_tee_fixes
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

[ -f "$IMG" ] || { echo "no such image: $IMG" >&2; exit 1; }
[ -d "$SRC" ] || { echo "missing TEE blobs: $SRC" >&2; exit 1; }

simg2img "$IMG" "$TMP/vendor.raw"

set_selinux_label() {
    # Trailing extra NUL: debugfs 1.47 ea_set -f drops the last byte of values
    # >= 51 bytes; the kernel stops at the first NUL.
    printf '%s\0\0' "$2" > "$TMP/lbl.bin"
    debugfs -w -R "ea_set -f $TMP/lbl.bin $1 security.selinux" \
        "$TMP/vendor.raw" >/dev/null 2>&1 || true
}

install_file() {
    local src=$1 dst=$2 mode=$3 label=$4
    debugfs -w -R "rm $dst" "$TMP/vendor.raw" >/dev/null 2>&1 || true
    debugfs -w -R "write $src $dst" "$TMP/vendor.raw" >/dev/null 2>&1 || true
    debugfs -w -R "sif $dst mode $mode" "$TMP/vendor.raw" >/dev/null 2>&1 || true
    debugfs -w -R "sif $dst uid 0" "$TMP/vendor.raw" >/dev/null 2>&1 || true
    debugfs -w -R "sif $dst gid 0" "$TMP/vendor.raw" >/dev/null 2>&1 || true
    set_selinux_label "$dst" "$label"
    # debugfs swallows errors above (rm may fail on a missing inode); verify the
    # file actually landed with the right size, otherwise the image silently
    # keeps the A16 libs that crash TEE.
    local want got
    want=$(stat -c %s "$src")
    got=$(debugfs -R "stat $dst" "$TMP/vendor.raw" 2>/dev/null | \
        sed -n 's/.*Size: \([0-9]*\).*/\1/p' | head -1)
    if [ "${got:-0}" != "$want" ]; then
        echo "!! $dst missing or truncated (want $want got ${got:-0})" >&2
        return 1
    fi
    echo "  + $dst ($label, $want bytes)"
}

# --- TEE keymaster: intentionally NOT installed in /lib64 root ---------------
# Samsung's A12 TEE keymaster libs (libkeymaster4 + libskeymaster4device +
# support libs) and the AOSP software KeyMint stack export different
# AndroidKeymaster constructor ABIs:
#   stock libkeymaster4/libpuresoft : (KeymasterContext*, size_t)
#   AOSP  libpuresoftkeymasterdevice: (KeymasterContext*, size_t, int)
# and both use the same sonames, so they cannot share /vendor/lib64.
#
# A16 keystore2 only talks AIDL KeyMint (IKeyMintDevice/default). The HIDL
# keymaster@4.0 service, even when it registers TRUSTED_ENVIRONMENT, does not
# satisfy that lookup: keystore2 retries six times and then panics, leaving
# user 0 RUNNING_LOCKED (no PIN unlock, /sdcard unmounted). So the working
# configuration now is the pure-AOSP software KeyMint stack; the TEE HIDL
# stack comes back only through a real AIDL KeyMint -> libskeymaster4device
# bridge (separate work), which must isolate the stock libs under
# /vendor/lib64/tee_km/ to avoid this exact soname clash.
#
# libcr_km is still required: the patched gatekeeper service links it.
# Drop the stock TEE libs a previous injection may have left in /lib64 root.
# They share sonames with the AOSP stack but carry the other ctor ABI.
for f in libkeymaster4support.so libkeymaster4_1support.so \
         libkeymaster_helper.so libkeymasterdeviceutils.so libkeymasterutils.so \
         libqtikeymaster4.so libskeymaster4device.so \
         android.hardware.keymaster@4.1.so ; do
    debugfs -w -R "rm /lib64/$f" "$TMP/vendor.raw" >/dev/null 2>&1 || true
done

install_file "$SRC/lib64/libcr_km.so" /lib64/libcr_km.so 0100644 \
    u:object_r:vendor_file:s0

install_file "$SRC/bin/hw/avium.gatekeeper-service.vendor" \
    /bin/hw/avium.gatekeeper-service.vendor 0100755 u:object_r:vendor_file:s0

# --- stock TEE keymaster libs, isolated in /lib64/tee_km ---------------------
# keystore2's HIDL compat path needs keymaster@4.0::IKeymasterDevice/default to
# be registered (otherwise it blocks in createMintDevice and never publishes
# android.security.authorization, so gatekeeperd cannot deliver auth tokens and
# every PIN fails).
#
# Samsung's libkeymaster4/libpuresoftkeymasterdevice export
#   AndroidKeymaster(KeymasterContext*, size_t)
# while the AOSP software KeyMint libs export
#   AndroidKeymaster(KeymasterContext*, size_t, int)
# with the same sonames. The AOSP set must stay in /lib64 (keystore2's primary
# AIDL device), so the stock set lives in /lib64/tee_km and the .tee wrapper
# only overrides the library search path for this one process.
#
# This is the layout of the vendor image that was verified working on
# 2026-11-27 (package_latest/vendor_raw.img): 11 stock libs plus
# android.hardware.keymaster@4.1.so in /lib64/tee_km, the wrapper binary in
# /bin/hw, and the rc pointing at the wrapper. A later edit flattened the libs
# into /lib64 and pointed the rc at the raw stock binary; that image failed to
# register the HAL and rejected every PIN. Keep the split.
debugfs -w -R "mkdir /lib64/tee_km" "$TMP/vendor.raw" >/dev/null 2>&1 || true
for f in libkeymaster4.so libkeymaster4support.so libkeymaster4_1support.so \
         libkeymaster_helper.so libkeymaster_messages.so \
         libkeymaster_portable.so libkeymasterdeviceutils.so \
         libkeymasterutils.so libpuresoftkeymasterdevice.so \
         libqtikeymaster4.so libskeymaster4device.so ; do
    install_file "$SRC/lib64/$f" "/lib64/tee_km/$f" 0100644 \
        u:object_r:same_process_hal_file:s0
done
# libskeymaster4device.so links against the HIDL interface lib
# android.hardware.keymaster@4.1.so. A16 installs only the system variant into
# /system/lib64, and vendor processes can no longer resolve libraries from
# /system (VNDK was removed), so it must ship inside the wrapper's search path.
install_file out/target/product/beyond1q/system/lib64/android.hardware.keymaster@4.1.so \
    /lib64/tee_km/android.hardware.keymaster@4.1.so 0100644 \
    u:object_r:same_process_hal_file:s0

# The stock TEE keymaster service binary (the wrapper execs it).
install_file vendor/samsung/sm8150-common/proprietary/vendor/bin/hw/android.hardware.keymaster@4.0-service \
    /bin/hw/android.hardware.keymaster@4.0-service 0100755 \
    u:object_r:hal_keymaster_default_exec:s0

# The wrapper itself: sets LD_LIBRARY_PATH to /lib64/tee_km and execs the stock
# binary, so the stock ctor ABI wins without disturbing /lib64.
install_file "$SRC/bin/hw/android.hardware.keymaster@4.0-service.tee" \
    /bin/hw/android.hardware.keymaster@4.0-service.tee 0100755 \
    u:object_r:hal_keymaster_default_exec:s0

for f in android.hardware.security.rkp-V3-ndk.so libkeymint.so \
         lib_android_keymaster_keymint_utils.so ; do
    install_file "device/samsung/sm8150-common/keymint/lib64/$f" "/lib64/$f" \
        0100644 u:object_r:same_process_hal_file:s0
done
install_file device/samsung/sm8150-common/keymint/avium.keymint.rc \
    /etc/init/avium.keymint.rc 0100644 u:object_r:vendor_configs_file:s0
# The vendor rc may still start the HIDL keymaster service (and crash-loop
# against the AOSP libs); replace it with the post-fs-only version until the
# TEE bridge exists.
install_file vendor/samsung/sm8150-common/proprietary/vendor/etc/init/android.hardware.keymaster@4.0-service.rc \
    /etc/init/android.hardware.keymaster@4.0-service.rc 0100644 \
    u:object_r:vendor_configs_file:s0

# DSDS slot-1 bring-up fix: restart rild2 after boot_completed (see romfix.rc).
install_file device/samsung/sm8150-common/romfix.rc \
    /etc/init/romfix.rc 0100644 u:object_r:vendor_configs_file:s0

# --- strip the AIDL KeyMint declarations from the image manifest ------------
# The built manifest still declares the software service's AIDL trio. With a
# declaration present keystore2 demands that exact service as its mandatory TEE
# device and aborts ("Trying to construct mandatory security level TEE") when
# it is disabled. Removing the declarations switches keystore2 to km_compat,
# which wraps the HIDL keymaster@4.0 TEE service as KeyMint.
debugfs -R "dump /etc/vintf/manifest.xml $TMP/manifest.xml" "$TMP/vendor.raw" >/dev/null 2>&1 || true
if [ -s "$TMP/manifest.xml" ]; then
    python3 - "$TMP/manifest.xml" <<'PYINNER'
import re, sys
p = sys.argv[1]
s = open(p).read()
blocks = [
    (r'android\.hardware\.security\.keymint', '4', 'IKeyMintDevice/default'),
    (r'android\.hardware\.security\.keymint', '3', 'IRemotelyProvisionedComponent/default'),
    (r'android\.hardware\.security\.sharedsecret', None, 'ISharedSecret/default'),
    (r'android\.hardware\.security\.secureclock', None, 'ISecureClock/default'),
]
total = 0
for name, ver, fq in blocks:
    v = r'\s*<version>%s</version>' % ver if ver else r'(\s*<version>[^<]*</version>)?'
    pat = re.compile(r'[ \t]*<hal format="aidl">\s*<name>%s</name>%s\s*<fqname>%s</fqname>\s*</hal>\s*' % (name, v, fq), re.S)
    s, n = pat.subn('', s)
    total += n
open(p, 'w').write(s)
print('  ~ manifest.xml: stripped %d AIDL keymint blocks' % total)
PYINNER
    debugfs -w -R "rm /etc/vintf/manifest.xml" "$TMP/vendor.raw" >/dev/null 2>&1 || true
    debugfs -w -R "write $TMP/manifest.xml /etc/vintf/manifest.xml" "$TMP/vendor.raw" >/dev/null 2>&1 || true
    debugfs -w -R "sif /etc/vintf/manifest.xml mode 0100644" "$TMP/vendor.raw" >/dev/null 2>&1 || true
    set_selinux_label /etc/vintf/manifest.xml u:object_r:vendor_configs_file:s0
fi

echo "--- verify inside the raw image ---"
for f in /lib64/libcr_km.so /lib64/libkeymaster4.so \
         /lib64/libkeymaster_portable.so \
         /bin/hw/avium.gatekeeper-service.vendor ; do
    echo "== $f"
    debugfs -R "stat $f" "$TMP/vendor.raw" 2>/dev/null | \
        grep -E "Inode:|Size:|Mode:" | head -3 || true
done

img2simg "$TMP/vendor.raw" "$IMG"
echo "=== TEE fixes merged into $IMG ==="
