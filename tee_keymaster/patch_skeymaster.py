#!/usr/bin/env python3
"""Patch skeymaster::SKeymaster4Device::waitStrongBoxKeymaster() to return
immediately.

Samsung's libskeymaster4device (A12 prebuilt) polls for the HIDL StrongBox
keymaster instance from inside CreateSKeymasterDevice(SecurityLevel::TRUSTED_
ENVIRONMENT): up to 0x46 (70) attempts with exponential backoff, 2 ms -> 1 s,
so roughly a minute before it gives up. On beyond1q there is no StrongBox
hardware and no StrongBox service, so the TEE keymaster HAL stays blocked for
that minute, keystore2 never gets an FBE key, /data never decrypts, zygote
dies at ~18 s and init reboots -- the download/loop we have been chasing.

The function has signature `void waitStrongBoxKeymaster()` and only waits, so
replacing its prologue with `ret` is behaviourally safe for a TEE-only device.

Usage: patch_skeymaster.py <in.so> <out.so>
"""
import struct
import sys

FUNC_VADDR = 0x644C          # _ZN10skeymaster17SKeymaster4Device22waitStrongBoxKeymasterEv
RET_INSN = struct.pack("<I", 0xD65F03C0)  # ret


def main() -> int:
    if len(sys.argv) != 3:
        print(__doc__)
        return 2
    src, dst = sys.argv[1], sys.argv[2]
    data = bytearray(open(src, "rb").read())

    # ELF64 little endian
    if data[:4] != b"\x7fELF" or data[4] != 2 or data[5] != 1:
        print("not a 64-bit LE ELF")
        return 1
    e_phoff = struct.unpack_from("<Q", data, 0x20)[0]
    e_phentsize = struct.unpack_from("<H", data, 0x36)[0]
    e_phnum = struct.unpack_from("<H", data, 0x38)[0]

    off = None
    for i in range(e_phnum):
        base = e_phoff + i * e_phentsize
        p_type = struct.unpack_from("<I", data, base)[0]
        if p_type != 1:  # PT_LOAD
            continue
        p_offset = struct.unpack_from("<Q", data, base + 0x08)[0]
        p_vaddr = struct.unpack_from("<Q", data, base + 0x10)[0]
        p_filesz = struct.unpack_from("<Q", data, base + 0x20)[0]
        if p_vaddr <= FUNC_VADDR < p_vaddr + p_filesz:
            off = p_offset + (FUNC_VADDR - p_vaddr)
            break
    if off is None:
        print("function vaddr not mapped by any PT_LOAD")
        return 1

    print(f"patching file offset 0x{off:x} at vaddr 0x{FUNC_VADDR:x}")
    data[off:off + 4] = RET_INSN
    open(dst, "wb").write(data)
    print("written", dst)
    return 0


if __name__ == "__main__":
    sys.exit(main())
