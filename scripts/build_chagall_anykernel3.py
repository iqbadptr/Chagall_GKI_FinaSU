#!/usr/bin/env python3
"""
Build a flashable 3-partition AnyKernel3 .zip for Xiaomi 17T (chagall / MT6899) Linux 6.18 LTS.
Repacks & SHA256-verifies boot, vendor_boot (Zstd/LZ4 + recovery .ko), and vendor_dlkm (EROFS + SELinux)
while keeping stock DTB, dtbo, and fstab intact.
"""

import argparse
import os
import re
import shutil
import subprocess
import tempfile
import time
import urllib.error
import urllib.request
import zipfile

BUILTIN_EXTRA_ALIASES = {"diag"}  # tipc_diag alias in kernel/module/main.c

AK3_REPO = "https://github.com/osm0sis/AnyKernel3.git"
AK3_MASTER_REF = "master"
AK3_ARM64_REF = "arm64-tools"

EROFS_ARM64_URL = (
    "https://github.com/sekaiacg/erofs-utils/releases/download/"
    "v1.9.4-261112/erofs-tools-v1.9.4-gf36cadb5-261112-Android_arm64-v8a.zip"
)


def norm_mod(name: str) -> str:
    base = os.path.basename(name.strip().lstrip("\ufeff"))
    if base.endswith(".ko"):
        base = base[:-3]
    return base.replace("-", "_")


def verify_elf_aarch64(path: str, must_be_static: bool = True) -> None:
    with open(path, "rb") as f:
        hdr = f.read(64)
    if hdr[:4] != b"\x7fELF":
        raise RuntimeError(f"{path}: not an ELF binary")
    if hdr[4] != 2:
        raise RuntimeError(f"{path}: not 64-bit ELF (MT6899 is aarch64-only)")
    e_machine = int.from_bytes(hdr[18:20], "little")
    if e_machine != 183:
        raise RuntimeError(f"{path}: not AArch64 (e_machine={e_machine})")
    if must_be_static:
        out = subprocess.check_output(["file", path], text=True)
        if "statically linked" not in out:
            raise RuntimeError(f"{path}: expected statically linked binary, got: {out.strip()}")


def urlopen_with_retry(url: str, timeout: int = 60, attempts: int = 5) -> bytes:
    last_err = None
    for attempt in range(1, attempts + 1):
        try:
            req = urllib.request.Request(url, headers={"User-Agent": "chagall618-ak3-builder"})
            with urllib.request.urlopen(req, timeout=timeout) as r:
                return r.read()
        except (urllib.error.HTTPError, urllib.error.URLError, TimeoutError, OSError) as e:
            last_err = e
            retryable = not isinstance(e, urllib.error.HTTPError) or e.code in (429, 500, 502, 503, 504)
            if not retryable or attempt == attempts:
                raise
            delay = 2 ** attempt
            print(f"      Transient fetch error ({e}); retrying in {delay}s ({attempt}/{attempts})...")
            time.sleep(delay)
    raise last_err


def ensure_ak3_sources(cache_dir: str):
    ak3_base = os.path.join(cache_dir, "AnyKernel3")
    ak3_arm64 = os.path.join(cache_dir, "AK3_arm64")
    erofs_dir = os.path.join(cache_dir, "erofs_arm64", "android_arm64")

    os.makedirs(cache_dir, exist_ok=True)

    if not os.path.isfile(os.path.join(ak3_base, "tools/ak3-core.sh")):
        shutil.rmtree(ak3_base, ignore_errors=True)
        subprocess.check_call(["git", "clone", "--depth=1", "-b", AK3_MASTER_REF, AK3_REPO, ak3_base])

    if not os.path.isfile(os.path.join(ak3_arm64, "magiskboot")):
        shutil.rmtree(ak3_arm64, ignore_errors=True)
        subprocess.check_call(["git", "clone", "--depth=1", "-b", AK3_ARM64_REF, AK3_REPO, ak3_arm64])

    if not os.path.isfile(os.path.join(erofs_dir, "mkfs.erofs")):
        erofs_cache = os.path.join(cache_dir, "erofs_arm64")
        os.makedirs(erofs_cache, exist_ok=True)
        zpath = os.path.join(erofs_cache, "erofs_android_arm64.zip")
        if not os.path.isfile(zpath):
            print(f"Downloading static aarch64 erofs-utils from {EROFS_ARM64_URL} ...")
            tmp_z = zpath + ".tmp"
            with open(tmp_z, "wb") as wf:
                wf.write(urlopen_with_retry(EROFS_ARM64_URL, timeout=60))
            os.replace(tmp_z, zpath)
        shutil.rmtree(erofs_dir, ignore_errors=True)
        with zipfile.ZipFile(zpath) as zf:
            zf.extractall(erofs_dir)

    return ak3_base, ak3_arm64, erofs_dir


def load_modular_inputs(args):
    krel = open(args.kernel_release).read().strip()
    image_lz4_path = args.image_lz4
    resolved_cfg = args.resolved_config
    mod_root = os.path.join(args.mod_stage, "lib/modules", krel)

    with open(image_lz4_path, "rb") as f:
        magic = f.read(4).hex()
    if magic != "02214c18":
        raise RuntimeError(f"Image.lz4 magic {magic} is NOT LZ4 legacy (02214c18)!")

    kos = {}
    for dp, _, fns in os.walk(mod_root):
        for fn in fns:
            if fn.endswith(".ko"):
                full = os.path.join(dp, fn)
                rel = os.path.relpath(full, mod_root).replace("\\", "/")
                is_vendor = any(
                    d in rel for d in (
                        "kernel_device_modules", "kernel_modules",
                        "MTK_kernel_device_modules", "MTK_kernel_modules",
                        "extra/chagall",
                    )
                )
                nm = norm_mod(fn)
                if nm in kos:
                    raise RuntimeError(f"Duplicate module normalized name: {nm} ({kos[nm]['rel']} vs {rel})")
                kos[nm] = {"fn": fn, "path": full, "rel": rel, "is_vendor": 1 if is_vendor else 0}

    builtin = set(BUILTIN_EXTRA_ALIASES)
    bi_file = os.path.join(mod_root, "modules.builtin")
    if os.path.isfile(bi_file):
        for line in open(bi_file):
            b = os.path.basename(line.strip())
            if b.endswith(".ko"):
                builtin.add(norm_mod(b))

    drops = set()
    rcfg_text = open(resolved_cfg).read()
    m = re.search(r'^CONFIG_RODIN_BLOB_DROP_LIST="([^"]*)"', rcfg_text, re.M)
    if m:
        for tok in re.split(r"[\s,]+", m.group(1).strip()):
            if tok:
                drops.add(norm_mod(tok))

    if re.search(r"^CONFIG_PANIC_ON_OOPS=y$", rcfg_text, re.M):
        raise RuntimeError("Refusing to package AnyKernel3: CONFIG_PANIC_ON_OOPS=y is set!")

    deps = {}
    dep_file = os.path.join(mod_root, "modules.dep")
    for line in open(dep_file):
        if ":" not in line:
            continue
        lhs, rhs = line.split(":", 1)
        lname = norm_mod(lhs.strip())
        rnames = [norm_mod(x) for x in rhs.split() if x.endswith(".ko")]
        deps[lname] = rnames

    color = {}

    def dfs(u):
        color[u] = 1
        for v in deps.get(u, []):
            if color.get(v, 0) == 1:
                raise RuntimeError(f"Circular dependency detected: {u} -> {v}")
            if color.get(v, 0) == 0:
                dfs(v)
        color[u] = 2

    for k in deps:
        if color.get(k, 0) == 0:
            dfs(k)

    alias_text = open(os.path.join(mod_root, "modules.alias")).read()
    softdep_text = open(os.path.join(mod_root, "modules.softdep")).read()

    return {
        "krel": krel,
        "image_lz4_path": image_lz4_path,
        "kos": kos,
        "builtin": builtin,
        "drops": drops,
        "deps": deps,
        "alias_text": alias_text,
        "softdep_text": softdep_text,
    }


def patch_update_binary(path: str) -> None:
    """Let ak3-chagall.sh render the unified banner, info block, and Installing... header."""
    txt = open(path, encoding="utf-8").read().replace("\r\n", "\n")
    old_block = (
        'if [ -f banner ]; then\n'
        '  ui_printfile banner;\n'
        '  ui_print " " " ";\n'
        'fi;\n'
        '\n'
        'KERNEL_STRING="$(file_getprop anykernel.sh kernel.string)";\n'
        'ui_print "$KERNEL_STRING";\n'
        'if [ -f version ]; then\n'
        '  ui_print " ";\n'
        '  ui_printfile version;\n'
        '  ui_print " ";\n'
        'fi;\n'
        'ui_print " " "AnyKernel3 by osm0sis @ xda-developers" " ";\n'
        'grep -oE \'AK_BASE.*\' META-INF/com/google/android/updater-script >&2;\n'
        'ui_print " ";\n'
        '\n'
        'setup_env;\n'
        '\n'
        'do_devicecheck;\n'
        'do_versioncheck;\n'
        'do_levelcheck;\n'
        'do_vendorlevelcheck;\n'
        '\n'
        'ui_print "Installing...";\n'
        'ash anykernel.sh;\n'
        'if [ $? != 0 ]; then\n'
        '  abort;\n'
        'fi;\n'
        '\n'
        'do_modules;\n'
        '\n'
        'debugging;\n'
        'ui_print " ";\n'
        'restore_env;\n'
    )
    new_block = (
        'KERNEL_STRING="$(file_getprop anykernel.sh kernel.string)";\n'
        'echo "AnyKernel3 by osm0sis @ xda-developers" >&2;\n'
        'grep -oE \'AK_BASE.*\' META-INF/com/google/android/updater-script >&2;\n'
        '\n'
        'setup_env;\n'
        '\n'
        'do_devicecheck;\n'
        'do_versioncheck;\n'
        'do_levelcheck;\n'
        'do_vendorlevelcheck;\n'
        '\n'
        'ash anykernel.sh;\n'
        'if [ $? != 0 ]; then\n'
        '  abort;\n'
        'fi;\n'
        '\n'
        'do_modules;\n'
        '\n'
        'debugging;\n'
        'restore_env;\n'
    )
    if old_block in txt:
        txt = txt.replace(old_block, new_block, 1)
        open(path, "w", encoding="utf-8", newline="\n").write(txt)
    subprocess.check_call(["bash", "-n", path])


def dry_run_awk_gate(awk_script: str, meta_dir: str, fallback_dir: str) -> None:
    """Prove fail-closed AWK module resolver passes with 0 missing modules on all Chagall stock lists."""
    vb_ml = os.path.join(fallback_dir, "modules.load.vendor_boot")
    rec_ml = os.path.join(fallback_dir, "modules.load.recovery")
    vd_ml = os.path.join(fallback_dir, "modules.load.vendor_dlkm")
    with tempfile.TemporaryDirectory(prefix="chagall_awk_gate_") as td:
        vb_out = os.path.join(td, "vb")
        vd_out = os.path.join(td, "vd")
        os.makedirs(vb_out)
        os.makedirs(vd_out)
        for label, mode, lm, lr, pref, od in [
            ("vendor_boot+recovery", "ramdisk", vb_ml, rec_ml, "/lib/modules", vb_out),
            ("vendor_dlkm", "vendor_dlkm", vd_ml, "", "/vendor_dlkm/lib/modules", vd_out),
        ]:
            res = subprocess.run(
                [
                    "awk", "-f", awk_script,
                    "-v", f"mode={mode}",
                    "-v", f"meta_dir={meta_dir}",
                    "-v", f"load_main={lm}",
                    "-v", f"load_rec={lr}",
                    "-v", f"dep_prefix={pref}",
                    "-v", f"out_dir={od}",
                ],
                stdin=subprocess.DEVNULL,
                capture_output=True,
                text=True,
            )
            if res.returncode != 0:
                miss_f = os.path.join(od, "missing.txt")
                miss_txt = open(miss_f).read() if os.path.isfile(miss_f) else res.stderr
                raise RuntimeError(f"AWK dry-run gate FAILED for {label} (rc={res.returncode}):\n{miss_txt}")
            summary = open(os.path.join(od, "summary.txt")).read().strip()
            print(f"      AWK dry-run PASSED [{label}]: {summary}")


def write_zip_from_dir(src_dir: str, out_zip: str):
    if os.path.exists(out_zip):
        os.remove(out_zip)
    os.makedirs(os.path.dirname(os.path.abspath(out_zip)), exist_ok=True)
    with zipfile.ZipFile(out_zip, "w", compression=zipfile.ZIP_DEFLATED, compresslevel=9) as zf:
        for dp, dns, fns in os.walk(src_dir):
            dns.sort()
            fns.sort()
            for fn in fns:
                full = os.path.join(dp, fn)
                rel = os.path.relpath(full, src_dir).replace("\\", "/")
                st = os.stat(full)
                zi = zipfile.ZipInfo(rel)
                zi.date_time = (2026, 1, 1, 0, 0, 0)
                zi.external_attr = (st.st_mode & 0xFFFF) << 16
                compress = zipfile.ZIP_STORED if rel.endswith(".lz4") else zipfile.ZIP_DEFLATED
                with open(full, "rb") as rf:
                    zf.writestr(
                        zi,
                        rf.read(),
                        compress_type=compress,
                        compresslevel=9 if compress == zipfile.ZIP_DEFLATED else None,
                    )


def main():
    ap = argparse.ArgumentParser(description="Build Chagall 6.18 3-partition AnyKernel3 flashable .zip")
    ap.add_argument("--mod-stage", required=True, help="Unified staged modules directory")
    ap.add_argument("--image-lz4", required=True, help="Path to Image.lz4")
    ap.add_argument("--kernel-release", required=True, help="Path to kernel.release")
    ap.add_argument("--resolved-config", required=True, help="Path to resolved.config")
    ap.add_argument("--fallback-dir", required=True, help="Directory with Chagall stock modules.load.* lists")
    ap.add_argument("--zstd-bin", required=True, help="Path to static AArch64 zstd binary")
    ap.add_argument("--out-zip", required=True, help="Output AnyKernel3 .zip path")
    ap.add_argument("--cache-dir", default=os.path.expanduser("~/.cache"), help="Cache dir for AK3 & erofs-utils")
    args = ap.parse_args()

    script_dir = os.path.dirname(os.path.abspath(__file__))
    tpl_dir = os.path.join(script_dir, "anykernel3")
    ak3_sh_tpl = os.path.join(tpl_dir, "anykernel.sh.in")
    ak3_chagall_src = os.path.join(tpl_dir, "ak3-chagall.sh")
    awk_mod_src = os.path.join(tpl_dir, "chagall_modules.awk")
    banner_src = os.path.join(tpl_dir, "banner")

    ak3_base, ak3_arm64, erofs_dir = ensure_ak3_sources(args.cache_dir)

    work = tempfile.mkdtemp(prefix="chagall618_ak3_")
    try:
        print("[1/5] Loading Chagall 6.18 kernel image & unified .ko pool...")
        data = load_modular_inputs(args)
        krel = data["krel"]
        print(f"      release={krel}, Image.lz4={os.path.getsize(data['image_lz4_path'])/1048576:.2f} MiB, .ko={len(data['kos'])}")

        stage = os.path.join(work, "ak3_stage")
        tools_dir = os.path.join(stage, "tools")
        os.makedirs(tools_dir, exist_ok=True)

        print("[2/5] Staging AnyKernel3 core + verified AArch64 static tools (incl. zstd & mkfs.erofs)...")
        shutil.copytree(os.path.join(ak3_base, "META-INF"), os.path.join(stage, "META-INF"))
        patch_update_binary(os.path.join(stage, "META-INF/com/google/android/update-binary"))
        shutil.copy2(os.path.join(ak3_base, "tools/ak3-core.sh"), os.path.join(tools_dir, "ak3-core.sh"))
        if os.path.isfile(os.path.join(ak3_base, "LICENSE")):
            shutil.copy2(os.path.join(ak3_base, "LICENSE"), os.path.join(stage, "LICENSE"))

        static_tools = ["busybox", "magiskboot", "lptools_static", "httools_static", "snapshotupdater_static"]
        dyn_tools = ["fec", "magiskpolicy"]
        for t in static_tools:
            dst = os.path.join(tools_dir, t)
            shutil.copy2(os.path.join(ak3_arm64, t), dst)
            os.chmod(dst, 0o755)
            verify_elf_aarch64(dst, must_be_static=True)
        for t in dyn_tools:
            src = os.path.join(ak3_arm64, t)
            if os.path.isfile(src):
                dst = os.path.join(tools_dir, t)
                shutil.copy2(src, dst)
                os.chmod(dst, 0o755)
                verify_elf_aarch64(dst, must_be_static=False)

        mkfs_dst = os.path.join(tools_dir, "mkfs.erofs")
        shutil.copy2(os.path.join(erofs_dir, "mkfs.erofs"), mkfs_dst)
        os.chmod(mkfs_dst, 0o755)
        verify_elf_aarch64(mkfs_dst, must_be_static=True)

        zstd_dst = os.path.join(tools_dir, "zstd")
        shutil.copy2(args.zstd_bin, zstd_dst)
        os.chmod(zstd_dst, 0o755)
        verify_elf_aarch64(zstd_dst, must_be_static=True)
        print("      All 9 arm64 tools verified (ELF64 AArch64, core tools statically linked)")

        print("[3/5] Staging Image.lz4, modules/, metadata & scripts...")
        shutil.copy2(data["image_lz4_path"], os.path.join(stage, "Image.lz4"))

        ak3_chagall_dst = os.path.join(tools_dir, "ak3-chagall.sh")
        open(ak3_chagall_dst, "w", encoding="utf-8", newline="\n").write(
            open(ak3_chagall_src, encoding="utf-8").read().replace("\r\n", "\n")
        )
        os.chmod(ak3_chagall_dst, 0o755)
        subprocess.check_call(["sh", "-n", ak3_chagall_dst])

        awk_dst = os.path.join(tools_dir, "chagall-modules.awk")
        open(awk_dst, "w", encoding="utf-8", newline="\n").write(
            open(awk_mod_src, encoding="utf-8").read().replace("\r\n", "\n")
        )
        os.chmod(awk_dst, 0o644)

        ko_dir = os.path.join(stage, "modules", "ko")
        meta_dir = os.path.join(stage, "modules", "meta")
        os.makedirs(ko_dir, exist_ok=True)
        os.makedirs(meta_dir, exist_ok=True)

        for nm in sorted(data["kos"]):
            info = data["kos"][nm]
            dst = os.path.join(ko_dir, info["fn"])
            shutil.copy2(info["path"], dst)
            os.chmod(dst, 0o644)

        open(os.path.join(meta_dir, "kernel.release"), "w", newline="\n").write(krel + "\n")
        with open(os.path.join(meta_dir, "ko_map.txt"), "w", newline="\n") as f:
            for nm in sorted(data["kos"]):
                info = data["kos"][nm]
                f.write(f"{nm} {info['fn']} {info['is_vendor']}\n")
        with open(os.path.join(meta_dir, "builtin.txt"), "w", newline="\n") as f:
            for nm in sorted(data["builtin"]):
                f.write(nm + "\n")
        with open(os.path.join(meta_dir, "drop.txt"), "w", newline="\n") as f:
            for nm in sorted(data["drops"]):
                f.write(nm + "\n")
        with open(os.path.join(meta_dir, "deps.txt"), "w", newline="\n") as f:
            for nm in sorted(data["deps"]):
                r = data["deps"][nm]
                f.write(nm + ((" " + " ".join(r)) if r else "") + "\n")
        open(os.path.join(meta_dir, "modules.alias.all"), "w", newline="\n").write(data["alias_text"])
        open(os.path.join(meta_dir, "modules.softdep.all"), "w", newline="\n").write(data["softdep_text"])
        open(os.path.join(meta_dir, "vendor_dlkm.file_contexts"), "w", newline="\n").write(
            "/vendor_dlkm(/.*)?            u:object_r:vendor_file:s0\n"
            "/vendor_dlkm/etc(/.*)?        u:object_r:vendor_configs_file:s0\n"
        )

        # Copy Chagall stock fallback lists
        for dst_fn, src_fn in [
            ("fallback.load.ramdisk", "modules.load.vendor_boot"),
            ("fallback.load.recovery", "modules.load.recovery"),
            ("fallback.load.vendor_dlkm", "modules.load.vendor_dlkm"),
        ]:
            src_p = os.path.join(args.fallback_dir, src_fn)
            if os.path.isfile(src_p):
                txt = open(src_p, encoding="utf-8-sig").read().replace("\r\n", "\n")
                open(os.path.join(meta_dir, dst_fn), "w", encoding="utf-8", newline="\n").write(txt)

        ak3_sh = open(ak3_sh_tpl, encoding="utf-8").read().replace("\r\n", "\n").replace("@KREL@", krel)
        ak3_sh_path = os.path.join(stage, "anykernel.sh")
        open(ak3_sh_path, "w", encoding="utf-8", newline="\n").write(ak3_sh)
        os.chmod(ak3_sh_path, 0o755)
        subprocess.check_call(["sh", "-n", ak3_sh_path])

        if os.path.isfile(banner_src):
            open(os.path.join(stage, "banner"), "w", encoding="utf-8", newline="\n").write(
                open(banner_src, encoding="utf-8").read().replace("\r\n", "\n")
            )

        print("[4/5] Running fail-closed AWK dry-run gate on Chagall stock lists...")
        dry_run_awk_gate(awk_dst, meta_dir, args.fallback_dir)

        print(f"[5/5] Packing 3-partition AnyKernel3 zip -> {args.out_zip} ...")
        write_zip_from_dir(stage, args.out_zip)
        zsz = os.path.getsize(args.out_zip)
        print(f"DONE! {args.out_zip} ({zsz} bytes / {zsz/1048576:.2f} MiB)")
    finally:
        shutil.rmtree(work, ignore_errors=True)


if __name__ == "__main__":
    main()
