#!/usr/bin/env python3
"""Rewrite the isolated tee_km keymaster libs so they can live flat in
/vendor/lib64 without colliding with the AOSP software-keymaster set.

Background: the vendor linker namespace is `isolated = true`, which makes
bionic ignore both LD_LIBRARY_PATH and DT_RPATH/DT_RUNPATH, so a lib that only
exists in /vendor/lib64/tee_km can never satisfy a DT_NEEDED from
/vendor/bin/hw/android.hardware.keymaster@4.0-service. The only search paths
are /vendor/lib64, /vendor/lib64/hw, /vendor/lib64/egl.

Samsung's libs share sonames with the AOSP software keymaster libs
(libkeymaster_messages.so, libkeymaster_portable.so,
libpuresoftkeymasterdevice.so). Rename just those to libtee_* in both the
soname and every DT_NEEDED that references them, then the whole set can be
flattened into /vendor/lib64.

Usage: flatten_tee_km.py <src_dir> <out_dir>
"""
import os
import shutil
import subprocess
import sys

PATCHELF = "/tmp/pfenv/bin/patchelf"
CONFLICT = {
    "libkeymaster_messages.so",
    "libkeymaster_portable.so",
    "libpuresoftkeymasterdevice.so",
}
# same file as the platform libc++; never ship a second copy
SKIP = {"libc++.so", "libc.so", "libm.so", "libdl.so"}


def needed(path):
    out = subprocess.run(["readelf", "-dW", path], capture_output=True, text=True).stdout
    import re
    return re.findall(r"\[([^\]]+\.so[^\]]*)\]", out)


def main():
    src, dst = sys.argv[1], sys.argv[2]
    os.makedirs(dst, exist_ok=True)
    libs = [f for f in os.listdir(src) if f.endswith(".so") and f not in SKIP]
    rename = {f: ("libtee_" + f if f in CONFLICT else f) for f in libs}

    for f in libs:
        s = os.path.join(src, f)
        d = os.path.join(dst, rename[f])
        shutil.copy2(s, d)
        if rename[f] != f:
            subprocess.run([PATCHELF, "--set-soname", rename[f], d], check=True)

    for f in libs:
        d = os.path.join(dst, rename[f])
        for n in needed(d):
            if n in rename and rename[n] != n:
                subprocess.run([PATCHELF, "--replace-needed", n, rename[n], d], check=True)

    print("renamed:", {k: v for k, v in rename.items() if k != v})
    print("shipped:", sorted(rename.values()))


if __name__ == "__main__":
    main()
