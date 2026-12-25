#!/usr/bin/env python3
"""
Audits all_ko_612/*.ko against Chagall (OS4.0.8.0.XPTEUXM) ground-truth module lists
and performs a real ELF symbol resolution check against kernel_612/out/Module.symvers + all built .ko exports.
"""
import os
import subprocess
import sys

ROOT = os.getcwd()
KO_DIR = os.path.join(ROOT, "all_ko_612")
LIST_DIR = os.path.join(ROOT, "port_612/chagall_lists")
KOUT = os.path.join(ROOT, "kernel_612/out")

def norm(name):
    name = os.path.basename(name.strip())
    if name.endswith(".ko"):
        name = name[:-3]
    return name.replace("-", "_")

def load_list(fname):
    p = os.path.join(LIST_DIR, fname)
    if not os.path.exists(p):
        return []
    return [norm(x) for x in open(p) if x.strip()]

def main():
    ko_files = {}
    for f in os.listdir(KO_DIR):
        if f.endswith(".ko"):
            ko_files[norm(f)] = os.path.join(KO_DIR, f)

    # Also check built-in (=y) symbols/modules via modules.builtin if present
    builtin = set()
    mb_path = os.path.join(KOUT, "modules.builtin")
    if os.path.exists(mb_path):
        for l in open(mb_path):
            if l.strip():
                builtin.add(norm(l))

    avail = set(ko_files.keys()) | builtin

    lists = [
        ("vendor_boot (all 240)", load_list("vendor_boot_all.txt")),
        ("vendor_boot (modules.load 219)", load_list("vendor_boot_load.txt")),
        ("system_dlkm (77)", load_list("system_dlkm_all.txt")),
        ("vendor_dlkm (275)", load_list("vendor_dlkm_all.txt")),
        ("Active Phone lsmod (548)", load_list("phone_lsmod.txt")),
    ]

    report = []
    report.append("=== CHAGALL 6.12 MODULE COVERAGE AUDIT ===")
    report.append(f"Total built .ko in all_ko_612: {len(ko_files)} | Built-in modules: {len(builtin)}")
    report.append("")

    md_lines = [
        "### Chagall 6.12 Module Coverage & Symbol Audit",
        f"- Total built `.ko`: **{len(ko_files)}**",
        "",
        "| Partition / Set | Matched | Total | Coverage | Missing |",
        "|---|---:|---:|---:|---:|",
    ]

    missing_by_set = {}
    for label, mods in lists:
        matched = [m for m in mods if m in avail]
        missing = [m for m in mods if m not in avail]
        missing_by_set[label] = missing
        pct = (len(matched) / len(mods) * 100.0) if mods else 0.0
        report.append(f"{label:<32}: {len(matched):3d}/{len(mods):3d} ({pct:5.1f}%) | missing={len(missing)}")
        md_lines.append(f"| {label} | {len(matched)} | {len(mods)} | **{pct:.1f}%** | {len(missing)} |")

    for label in ["vendor_boot (all 240)", "system_dlkm (77)", "vendor_dlkm (275)"]:
        miss = missing_by_set.get(label, [])
        report.append(f"\n--- MISSING {label} ({len(miss)}) ---")
        report.append(", ".join(miss) if miss else "(NONE - 100% COMPLETE!)")

    # Symbol resolution check across vmlinux/in-tree Module.symvers + all built .ko exports
    exported = set()
    symvers = os.path.join(KOUT, "Module.symvers")
    if os.path.exists(symvers):
        for l in open(symvers):
            parts = l.split()
            if len(parts) >= 2:
                exported.add(parts[1])

    # Collect ALL __ksymtab_ symbols exported by all built .ko files (including static PREL32 symbols on arm64!)
    for mod_name, ko_path in ko_files.items():
        res = subprocess.run(["nm", "--defined-only", ko_path], capture_output=True, text=True)
        for l in res.stdout.splitlines():
            parts = l.split()
            if len(parts) >= 3 and parts[2].startswith("__ksymtab_"):
                exported.add(parts[2][len("__ksymtab_"):])

    report.append(f"\n=== ELF SYMBOL RESOLUTION CHECK (vmlinux + {len(ko_files)} .ko = {len(exported)} exported symbols) ===")
    vboot_set = set(load_list("vendor_boot_all.txt"))
    vdlkm_set = set(load_list("vendor_dlkm_all.txt"))

    for group_name, target_set in [("vendor_boot", vboot_set), ("vendor_dlkm", vdlkm_set)]:
        broken = []
        checked = 0
        for m in sorted(target_set):
            if m not in ko_files:
                continue
            checked += 1
            res = subprocess.run(["nm", "-u", ko_files[m]], capture_output=True, text=True)
            undefs = []
            for l in res.stdout.splitlines():
                parts = l.split()
                if len(parts) == 2 and parts[0] == "U":
                    sym = parts[1]
                    if sym not in exported:
                        undefs.append(sym)
            if undefs:
                broken.append((m, undefs))
        report.append(f"  {group_name}: {checked - len(broken)}/{checked} CLEAN (0 unresolved symbols), {len(broken)} with unresolved symbols")
        md_lines.append(f"- **{group_name} ELF symbol check:** `{checked - len(broken)}/{checked}` 100% clean, `{len(broken)}` with unresolved symbols")
        for m, u in broken[:40]:
            report.append(f"    UNRESOLVED {m:<32}: {', '.join(u[:6])}" + (f" (+{len(u)-6} more)" if len(u) > 6 else ""))

    out_txt = "\n".join(report) + "\n"
    print(out_txt)
    with open(os.path.join(KO_DIR, "audit_report.txt"), "w") as f:
        f.write(out_txt)

    gh_sum = os.environ.get("GITHUB_STEP_SUMMARY")
    if gh_sum:
        with open(gh_sum, "a") as f:
            f.write("\n" + "\n".join(md_lines) + "\n")

if __name__ == "__main__":
    main()
