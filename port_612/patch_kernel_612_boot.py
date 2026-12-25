#!/usr/bin/env python3
"""
Applies proven MT6899 runtime boot patches (inspired by Artecxyz rodin port)
to kernel_612 (android16-6.12 + SUSFS4KSU) before building Image.lz4:
  1. DRM_DISPLAY_HELPER / DRM_GEM_DMA_HELPER built-in for mediatek_drm.ko
  2. /odm/firmware & /vendor/firmware default firmware search paths
  3. Unconditional EXPORT_SYMBOL_GPL(cgroup_mutex) & cgroup_threadgroup_rwsem
  4. Disable colliding mainline rt5133, mtk-dvfsrc, mtk-socinfo, timer-mediatek
"""
import os
import re

KDIR = os.getcwd()


def patch_assert(rel, fn, desc):
    p = os.path.join(KDIR, rel)
    assert os.path.exists(p), f"Missing kernel file: {p}"
    orig = open(p, "r", encoding="utf-8", errors="ignore").read()
    new = fn(orig)
    assert new != orig, f"Patch had no effect on {rel} ({desc})"
    open(p, "w", encoding="utf-8").write(new)
    print(f"[k612-boot] Patched {rel}: {desc}")


def main():
    # 1. DRM display/DMA helpers built-in
    def patch_drm_kconfig(s):
        if "CHAGALL_DRM_HELPERS" in s:
            return s
        marker = "\tselect DRM_PANEL_ORIENTATION_QUIRKS\n"
        assert marker in s, "DRM_PANEL_ORIENTATION_QUIRKS marker not found"
        add = (
            marker
            + "\t# CHAGALL_DRM_HELPERS\n"
            + "\tselect DRM_DISPLAY_HELPER\n"
            + "\tselect DRM_DISPLAY_DP_HELPER\n"
            + "\tselect DRM_DISPLAY_HDMI_HELPER\n"
            + "\tselect DRM_GEM_DMA_HELPER\n"
        )
        return s.replace(marker, add, 1)

    patch_assert("drivers/gpu/drm/Kconfig", patch_drm_kconfig, "built-in DRM helpers")

    # 2. Firmware search paths (/odm/firmware, /vendor/firmware)
    def patch_fw_path(s):
        if '"/vendor/firmware"' in s:
            return s
        marker = '\t"/lib/firmware/updates/" UTS_RELEASE,\n'
        assert marker in s, "fw_path marker not found"
        return s.replace(
            marker,
            '\t"/odm/firmware",\n\t"/vendor/firmware",\n' + marker,
            1,
        )

    patch_assert("drivers/base/firmware_loader/main.c", patch_fw_path, "add /odm/firmware & /vendor/firmware")

    # 3. Unconditional EXPORT_SYMBOL_GPL(cgroup_mutex) + cgroup_threadgroup_rwsem
    def patch_cgroup(s):
        out = s
        if "DEFINE_MUTEX(cgroup_mutex);\nEXPORT_SYMBOL_GPL(cgroup_mutex);" not in out:
            # Remove conditional EXPORT_SYMBOL_GPL(cgroup_mutex) if present
            out = out.replace("EXPORT_SYMBOL_GPL(cgroup_mutex);\n", "")
            assert "DEFINE_MUTEX(cgroup_mutex);\n" in out, "DEFINE_MUTEX(cgroup_mutex) not found"
            out = out.replace(
                "DEFINE_MUTEX(cgroup_mutex);\n",
                "DEFINE_MUTEX(cgroup_mutex);\nEXPORT_SYMBOL_GPL(cgroup_mutex);\n",
                1,
            )
        if "EXPORT_SYMBOL_GPL(cgroup_threadgroup_rwsem);" not in out and "DEFINE_PERCPU_RWSEM(cgroup_threadgroup_rwsem);" in out:
            out = out.replace(
                "DEFINE_PERCPU_RWSEM(cgroup_threadgroup_rwsem);\n",
                "DEFINE_PERCPU_RWSEM(cgroup_threadgroup_rwsem);\nEXPORT_SYMBOL_GPL(cgroup_threadgroup_rwsem);\n",
                1,
            )
        return out

    patch_assert("kernel/cgroup/cgroup.c", patch_cgroup, "unconditional cgroup_mutex & cgroup_threadgroup_rwsem export")

    # 4. Disable colliding mainline rt5133 (if present), mtk-dvfsrc, mtk-socinfo, timer-mediatek
    rt_mk = os.path.join(KDIR, "drivers/regulator/Makefile")
    if os.path.exists(rt_mk) and "CONFIG_REGULATOR_RT5133" in open(rt_mk).read():
        patch_assert(
            "drivers/regulator/Makefile",
            lambda s: re.sub(
                r"^obj-\$\(CONFIG_REGULATOR_RT5133\).*$",
                "# CHAGALL: disabled mainline rt5133 in favor of vendor copy",
                s,
                flags=re.M,
            ),
            "disable mainline rt5133-regulator",
        )
    else:
        print("[k612-boot] drivers/regulator/Makefile has no mainline RT5133 (already clean)")

    patch_assert(
        "drivers/soc/mediatek/Makefile",
        lambda s: re.sub(
            r"^obj-\$\(CONFIG_MTK_(DVFSRC|SOCINFO)\).*$",
            r"# CHAGALL: disabled mainline MTK_\1 in favor of vendor copy",
            s,
            flags=re.M,
        ),
        "disable mainline mtk-dvfsrc & mtk-socinfo",
    )

    patch_assert(
        "drivers/clocksource/Makefile",
        lambda s: re.sub(
            r"^obj-\$\(CONFIG_MTK_TIMER\).*$",
            "# CHAGALL: disabled mainline timer-mediatek in favor of vendor copy",
            s,
            flags=re.M,
        ),
        "disable mainline timer-mediatek",
    )

    print("[k612-boot] ALL kernel_612 MT6899 runtime boot patches verified & applied!")


if __name__ == "__main__":
    main()
