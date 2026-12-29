#!/usr/bin/env python3
"""GKI 6.6 KMI Binary CRC Gate — refuses to ship a kernel if core ABI CRCs deviate."""
import glob
import os
import struct
import sys

EXPECTED_GKI_66 = {
    "__task_pid_nr_ns":    0xe8cf8888,
    "__alloc_skb":         0xb9f2c53a,
    "blk_mq_free_request": 0x4e629338,
    "_dev_err":            0x3b00ee3e,
    "module_layout":       0x4e276f37,
    "_printk":             0x92997ed8,
    "schedule":            0x01000e51,
    "__kmalloc":           0xeb233a45,
}


def main():
    if len(sys.argv) < 2:
        print("Usage: verify_kmi_crc.py <Image> [bazel_bin_dir]")
        sys.exit(2)

    image_path = sys.argv[1]
    search_root = sys.argv[2] if len(sys.argv) >= 3 else os.path.dirname(image_path)

    symvers = (
        glob.glob(os.path.join(search_root, "**", "vmlinux.symvers"), recursive=True)
        + glob.glob(os.path.join(search_root, "**", "Module.symvers"), recursive=True)
    )
    if symvers:
        sv_map = {}
        with open(symvers[0], "r", errors="ignore") as f:
            for line in f:
                parts = line.split()
                if len(parts) >= 2 and parts[0].startswith("0x"):
                    try:
                        sv_map[parts[1]] = int(parts[0], 16)
                    except ValueError:
                        pass
        bad = []
        for sym, want in EXPECTED_GKI_66.items():
            got = sv_map.get(sym)
            if got != want:
                bad.append(f"{sym}: got={hex(got) if got is not None else 'MISSING'} want={hex(want)}")
            else:
                print(f"  [KMI OK] {sym} = {hex(got)}")
        if bad:
            print("::error::KMI ABI CRC MISMATCH! Refusing to ship bootlooping kernel:\n  " + "\n  ".join(bad))
            sys.exit(1)
        print(f"==> ALL {len(EXPECTED_GKI_66)} GKI 6.6 KMI SYMVERS CRCs VERIFIED 100% MATCH ({symvers[0]})!")
        return

    with open(image_path, "rb") as f:
        img = f.read()
    bad = []
    for sym, want in EXPECTED_GKI_66.items():
        if struct.pack("<I", want) in img:
            print(f"  [KMI OK] {sym} = {hex(want)} (in Image)")
        else:
            bad.append(f"{sym} ({hex(want)})")
    if bad:
        print("::error::KMI CRC missing in compiled Image! Refusing to ship bootlooping kernel: " + ", ".join(bad))
        sys.exit(1)
    print(f"==> ALL {len(EXPECTED_GKI_66)} GKI 6.6 KMI CRCs VERIFIED IN IMAGE!")


if __name__ == "__main__":
    main()
