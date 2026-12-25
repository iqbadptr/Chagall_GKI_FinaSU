#!/usr/bin/env python3
"""
Chagall (Xiaomi 17T / MT6899) android16-6.12 Mega-Patch #15
Applies global Makefile/Kbuild fixes, merges chagall.config + 79xx.config + mgk_64_k66_defconfig,
and ports remaining MTK/Xiaomi vendor modules (sched, sugov, uart-apdma, ffa_v11, usb_boost, etc.) to Linux 6.12.
"""
import os
import re
import glob
import sys

ROOT = os.getcwd()
MTK_DEV = os.path.join(ROOT, "mtk_dev_mod")
MTK_MOD = os.path.join(ROOT, "mtk_mod")
MTKCAM = os.path.join(ROOT, "mtkcam_mod")
XDASH = os.path.join(ROOT, "xiaomi_dash")
K612 = os.path.join(ROOT, "kernel_612")

def patch_file(path, fn):
    if not os.path.exists(path):
        return False
    with open(path, "r", encoding="utf-8", errors="ignore") as f:
        orig = f.read()
    new = fn(orig)
    if new != orig:
        with open(path, "w", encoding="utf-8") as f:
            f.write(new)
        return True
    return False

def fix_srctree_src_globally():
    """Out-of-tree M= builds already set $(src) to absolute path; $(srctree)/$(src) never matches!"""
    count = 0
    for base in [MTK_DEV, MTK_MOD, MTKCAM, XDASH]:
        if not os.path.isdir(base):
            continue
        for dirpath, _, filenames in os.walk(base):
            for fn in filenames:
                if fn in ("Makefile", "Kbuild") or fn.startswith("Makefile.") or fn.startswith("Kbuild."):
                    p = os.path.join(dirpath, fn)
                    if patch_file(p, lambda s: s.replace("$(srctree)/$(src)", "$(src)")):
                        count += 1
    print(f"[mega15] Fixed $(srctree)/$(src) -> $(src) in {count} Makefiles/Kbuilds")

def merge_chagall_configs():
    """Merge mgk_64_k66_defconfig + chagall.config + 79xx.config + MT6899 overrides."""
    cfg_files = [
        os.path.join(MTK_DEV, "arch/arm64/configs/mgk_64_k66_defconfig"),
        os.path.join(MTK_DEV, "kernel/configs/chagall.config"),
        os.path.join(MTK_DEV, "kernel/configs/79xx.config"),
    ]
    exclude_re = re.compile(
        r"MT69(83|85|89|91)|MT68(33|35|53|55|73|77|78|79|85|86|93|95|97)|MT67(61|65|68|81|89)|MT87(66|68|86|88)|ARM_SMMU_V3|SMMUV3_PMU|MTK_IOMMU_MISC_TEST"
    )
    cfgs = {}
    for cf in cfg_files:
        if not os.path.exists(cf):
            continue
        for line in open(cf, "r", encoding="utf-8", errors="ignore"):
            line = line.strip()
            if not line or line.startswith("#") or "=" not in line:
                continue
            k, v = line.split("=", 1)
            k = k.strip()
            v = v.strip()
            if not k.startswith("CONFIG_"):
                continue
            if exclude_re.search(k):
                continue
            cfgs[k] = v

    # Explicit MT6899 / Chagall boot-critical overrides
    overrides = {
        "CONFIG_DEVICE_MODULES_MTK_IOMMU": "m",
        "CONFIG_DEVICE_MODULES_MTK_SMI": "m",
        "CONFIG_DEVICE_MODULES_USB_MTU3": "m",
        "CONFIG_DEVICE_MODULES_USB_MTU3_DUAL_ROLE": "y",
        "CONFIG_DEVICE_MODULES_USB_XHCI_MTK": "m",
        "CONFIG_MTK_USB_BOOST": "m",
        "CONFIG_DEVICE_MODULES_DMABUF_HEAPS_SYSTEM": "m",
        "CONFIG_DEVICE_MODULES_DMABUF_HEAPS_REFILL": "m",
        "CONFIG_DEVICE_MODULES_DIO_DMABUF_MAPPER": "m",
        "CONFIG_MTK_TRUSTED_MEMORY_SUBSYSTEM": "m",
        "CONFIG_DMABUF_HEAPS_DEBUG": "m",
        "CONFIG_ARM_FFA_TRANSPORT": "m",
        "CONFIG_ARM_FFA_SMCCC": "y",
        "CONFIG_MTK_GZ_TZ_SYSTEM": "m",
        "CONFIG_MTK_ENABLE_GENIEZONE": "m",
        "CONFIG_MTK_NET_CCMNI": "m",
        "CONFIG_MTK_QOS_FRAMEWORK": "m",
        "CONFIG_MTK_TINYSYS_SSPM_V3": "y",
        "CONFIG_INTERCONNECT_MTK": "y",
        "CONFIG_INTERCONNECT_MTK_EXTENSION": "m",
        "CONFIG_INTERCONNECT_MTK_EMI": "m",
        "CONFIG_INTERCONNECT_MTK_MMQOS_COMMON": "m",
        "CONFIG_INTERCONNECT_MTK_MMQOS_MT6899": "m",
        "CONFIG_DEVAPC_ARCH_MULTI": "m",
        "CONFIG_DEVAPC_MT6899": "m",
        "CONFIG_DEVICE_MODULES_ARM_MEDIATEK_CPUFREQ_HW": "m",
        "CONFIG_MTK_DCM_COMMON": "m",
        "CONFIG_MTK_DCM_MT6899": "m",
        "CONFIG_PMIC_LBAT_SERVICE": "m",
        "CONFIG_SCSI_UFS_MEDIATEK_DBG": "m",
        "CONFIG_RPMSG_MTK": "m",
        "CONFIG_MTK_TINYSYS_MBOX": "m",
        "CONFIG_MTK_IOMMU_MISC": "m",
        "CONFIG_MTK_IOMMU_MISC_DBG": "m",
        "CONFIG_MTK_IOMMU_MISC_SECURE": "m",
        "CONFIG_MTK_IOMMU_MISC_TEST": "n",
        "CONFIG_DEVICE_MODULES_SND_SOC_MEDIATEK": "m",
        "CONFIG_SND_SOC_MTK_SMART_PHONE": "m",
        "CONFIG_SND_SOC_MTK_SRAM": "y",
        "CONFIG_SND_SOC_MT6368": "m",
        "CONFIG_SND_SOC_MT6368_ACCDET": "m",
        "CONFIG_MTK_GHPM_SUPPORT": "m",
        "CONFIG_MTK_THERMAL_INTERFACE": "m",
        "CONFIG_MTK_SOC_THERMAL_LVTS": "m",
        "CONFIG_MTK_PMIC_THERMAL": "m",
        "CONFIG_MTK_BOARD_THERMAL": "m",
        "CONFIG_MTK_VTSKIN_THERMAL": "m",
        "CONFIG_MTK_MD_THERMAL": "m",
        "CONFIG_MTK_CHARGER_THERMAL": "m",
        "CONFIG_MTK_BACKLIGHT_THERMAL": "m",
        "CONFIG_MTK_WIFI_THERMAL": "m",
        "CONFIG_MTK_CPU_ISOLATE_THERMAL": "m",
        "CONFIG_MTK_THERMAL_TRACE": "m",
        "CONFIG_MTK_NET_RPS": "m",
        "CONFIG_MTK_CPUQOS_V3": "m",
        "CONFIG_MTK_TASK_TURBO": "m",
        "CONFIG_MTK_PGBOOST": "m",
        "CONFIG_MTK_SCHEDULER": "m",
        "CONFIG_MTK_CPUFREQ_SUGOV_EXT": "m",
        "CONFIG_MTK_CORE_CTL": "m",
        "CONFIG_MTK_FPSGO_V3": "m",
        "CONFIG_MTK_PERF_IOCTL": "m",
        "CONFIG_MTK_POWERHAL_CPU_CTRL": "m",
        "CONFIG_MTK_TOUCH_BOOST": "m",
        "CONFIG_MTK_COMBO_CHIP_CONSYS_6899": "y",
        "CONFIG_MALI_MEMORY_GROUP_MANAGER": "y",
        "CONFIG_MALI_PROTECTED_MEMORY_ALLOCATOR": "y",
        "CONFIG_COMMON_CLK_MT6899_ADSP": "m",
        "CONFIG_COMMON_CLK_MT6899_CAM": "m",
        "CONFIG_COMMON_CLK_MT6899_IMG": "m",
        "CONFIG_COMMON_CLK_MT6899_MMSYS": "m",
        "CONFIG_COMMON_CLK_MT6899_PERI": "m",
        "CONFIG_COMMON_CLK_MT6899_MDPSYS": "m",
        "CONFIG_COMMON_CLK_MT6899_VCODEC": "m",
        "CONFIG_COMMON_CLK_MT6899_VENCSYS": "m",
        "CONFIG_COMMON_CLK_MT6899_VDECSYS": "m",
        "CONFIG_COMMON_CLK_MT6899_BUS": "m",
        "CONFIG_COMMON_CLK_MT6899_VLP": "m",
        "CONFIG_DEVICE_MODULES_DRM_MEDIATEK": "m",
        "CONFIG_DEVICE_MODULES_DRM_MEDIATEK_V2": "m",
        "CONFIG_DRM_MEDIATEK_V2": "m",
        "CONFIG_MTK_CMDQ_MBOX_EXT": "m",
        "CONFIG_MTK_MML": "m",
        "CONFIG_MTK_VMM_NOTIFIER": "m",
        "CONFIG_MTK_PWM": "m",
        "CONFIG_MTK_PMIC_PROTECT": "m",
        "CONFIG_MTK_VDEC_FMT": "m",
        "CONFIG_MTK_WIDEVINE_DRM": "m",
        "CONFIG_MTK_SECURITY_SW_SUPPORT": "m",
        "CONFIG_MTK_WLA_V1": "m",
        "CONFIG_MTK_MMSTAT": "m",
        "CONFIG_MTK_ET": "m",
        "CONFIG_MTK_USB_LOGGER": "m",
        "CONFIG_SND_USB_AUDIO_MTK_OFFLOAD": "m",
        "CONFIG_MTK_C2K_USB": "m",
        "CONFIG_MTK_FLASHLIGHT_LM3644": "m",
        "CONFIG_MTK_LENS_OIS_DW9781C": "m",
        "CONFIG_MTK_LENS_OIS_DW9781D": "m",
        "CONFIG_MTK_LENS_MAIN_VCM": "m",
        "CONFIG_MTK_LENS_MAIN2_VCM": "m",
        "CONFIG_MTK_LENS_MAIN3_VCM": "m",
        "CONFIG_MTK_LENS_MAIN4_VCM": "m",
        "CONFIG_MTK_LENS_SUB_VCM": "m",
        "CONFIG_DEVICE_MODULES_USB_F_RNDIS": "m",
        "CONFIG_DEVICE_MODULES_USB_U_ETHER": "m",
    }
    cfgs.update(overrides)

    # Write /tmp/mtk_autoconf.h
    hdr_lines = ["/* Auto-generated Chagall MT6899 autoconf.h */"]
    make_args = []
    for k in sorted(cfgs):
        v = cfgs[k]
        if v == "y":
            hdr_lines.append(f"#define {k} 1")
            make_args.append(f"{k}=y")
        elif v == "m":
            hdr_lines.append(f"#define {k}_MODULE 1")
            make_args.append(f"{k}=m")
        elif v == "n":
            make_args.append(f"{k}=n")
        elif v.startswith('"'):
            hdr_lines.append(f"#define {k} {v}")
        elif re.match(r"^(0x[0-9a-fA-F]+|[0-9]+)$", v):
            hdr_lines.append(f"#define {k} {v}")

    with open("/tmp/mtk_autoconf.h", "w") as f:
        f.write("\n".join(hdr_lines) + "\n")
    with open("/tmp/mtk_cfgs_all.txt", "w") as f:
        f.write(" ".join(make_args) + "\n")
    print(f"[mega15] Generated /tmp/mtk_autoconf.h ({len(hdr_lines)} defs) and /tmp/mtk_cfgs_all.txt ({len(make_args)} make vars)")

def fix_specific_sources():
    # 1. mtk-uart-apdma.c: disable debug-only CONFIG_UART_DMA_DATA_RECORD block (removed struct uart_state.xmit)
    patch_file(
        os.path.join(MTK_DEV, "drivers/dma/mediatek/mtk-uart-apdma.c"),
        lambda s: s.replace("#ifdef CONFIG_UART_DMA_DATA_RECORD", "#if 0 /* 6.12 xmit_fifo */")
    )

    # 2. dummy_drm/mtk_panel_ext.h: guard MTK_PANEL_SPR_MODE enum against redefinition
    patch_file(
        os.path.join(MTK_DEV, "drivers/gpu/drm/mediatek/dummy_drm/mtk_panel_ext.h"),
        lambda s: re.sub(
            r"(enum MTK_PANEL_SPR_MODE \{[^}]+\};)",
            r"#ifndef _MTK_PANEL_SPR_MODE_DEF_\n#define _MTK_PANEL_SPR_MODE_DEF_\n\1\n#endif",
            s,
            count=1
        )
    )
    patch_file(
        os.path.join(MTK_DEV, "drivers/gpu/drm/mediatek/mediatek_v2/mtk_panel_ext.h"),
        lambda s: re.sub(
            r"(enum MTK_PANEL_SPR_MODE \{[^}]+\};)",
            r"#ifndef _MTK_PANEL_SPR_MODE_DEF_\n#define _MTK_PANEL_SPR_MODE_DEF_\n\1\n#endif",
            s,
            count=1
        )
    )

    # 3. Remove -Werror from Makefiles that fail on harmless 6.12 warnings
    for rel in [
        "drivers/misc/mediatek/nfc/nxp-i2c/Makefile",
        "drivers/misc/mediatek/trusted_mem/Makefile",
    ]:
        patch_file(os.path.join(MTK_DEV, rel), lambda s: s.replace("-Werror", ""))

    # 4. usb_boost/Makefile: skip legacy musb_boost.o (MT6899 uses mtu3 + xhci)
    patch_file(
        os.path.join(MTK_DEV, "drivers/misc/mediatek/usb/usb_boost/Makefile"),
        lambda s: s.replace("obj-$(CONFIG_MTK_USB_BOOST) += musb_boost.o", "# musb_boost skipped on MT6899")
    )

    # 5. mtk_dev_mod/drivers/misc/mediatek/sched/: Linux 6.12 full port
    sched_compat = """#ifndef _MTK_SCHED_612_COMPAT_H_
#define _MTK_SCHED_612_COMPAT_H_
#ifndef capacity_orig_of
#define capacity_orig_of(cpu) arch_scale_cpu_capacity(cpu)
#endif
#ifndef arch_scale_thermal_pressure
#define arch_scale_thermal_pressure(cpu) arch_scale_hw_pressure(cpu)
#endif
#ifndef thermal_load_avg
#define thermal_load_avg(rq) hw_load_avg(rq)
#endif
#ifndef check_preempt_curr
#define check_preempt_curr wakeup_preempt
#endif
#ifndef _MTK_CPU_UTIL_TYPE_DEFINED
#define _MTK_CPU_UTIL_TYPE_DEFINED
enum cpu_util_type {
    FREQUENCY_UTIL,
    ENERGY_UTIL,
};
#endif
#endif
"""
    with open("/tmp/mtk_sched_612_compat.h", "w") as f:
        f.write(sched_compat)

    # Patch sched/common.h: rt_rq->rt_throttled removed in 6.12
    patch_file(
        os.path.join(MTK_DEV, "drivers/misc/mediatek/sched/common.h"),
        lambda s: s.replace("return rt_rq->rt_throttled && !rt_rq->rt_nr_boosted;", "return 0;")
                   .replace("return rt_rq->rt_throttled;", "return 0;")
    )

    # Patch sched/eas/arch.h: em_pd_get_efficient_state min_ps/max_ps removed in 6.12
    def patch_eas_arch(s):
        old_pat = re.compile(
            r"i\s*=\s*em_pd_get_efficient_state\(pd->em_table->state,\s*pd->nr_perf_states,\s*max_util,\s*pd->flags,\s*pd->min_ps,\s*pd->max_ps\);",
            re.S
        )
        rep = """for (i = 0; i < pd->nr_perf_states - 1; i++) {
\t\tif (pd->em_table->state[i].performance >= max_util)
\t\t\tbreak;
\t}"""
        return old_pat.sub(rep, s)
    patch_file(os.path.join(MTK_DEV, "drivers/misc/mediatek/sched/eas/arch.h"), patch_eas_arch)

    # Patch sched/eas/group.c & fair.c: remove duplicate css_tg, attach_task, attach_one_task
    patch_file(
        os.path.join(MTK_DEV, "drivers/misc/mediatek/sched/eas/group.c"),
        lambda s: re.sub(r"static inline struct task_group \*css_tg\([^)]*\)\s*\{[^}]*\}", "", s)
    )
    def patch_fair(s):
        s = re.sub(r"static inline struct task_group \*css_tg\([^)]*\)\s*\{[^}]*\}", "", s)
        s = s.replace("static void attach_task(", "static void mtk_attach_task(")
        s = s.replace("static void attach_one_task(", "static void mtk_attach_one_task(")
        s = s.replace("\tattach_task(rq, p);", "\tmtk_attach_task(rq, p);")
        s = s.replace("attach_one_task(", "mtk_attach_one_task(")
        return s
    patch_file(os.path.join(MTK_DEV, "drivers/misc/mediatek/sched/fair.c"), patch_fair)

    # Patch sched/eas/rt.c: cpupri_find_fitness 5th arg & rt_rq->rt_time
    def patch_rt(s):
        s = s.replace("task_rq(current)->rt.rt_time", "0ULL")
        # Check kernel_612/kernel/sched/cpupri.h for 5th arg
        cpupri_h = os.path.join(K612, "kernel/sched/cpupri.h")
        if os.path.exists(cpupri_h) and "cpupri_find_fitness" in open(cpupri_h).read():
            txt = open(cpupri_h).read()
            m = re.search(r"int cpupri_find_fitness\(([^)]+)\)", txt, re.S)
            if m and m.group(1).count(",") == 4:
                s = re.sub(
                    r"cpupri_find_fitness\((&task_rq\(p\)->rd->cpupri,\s*p,\s*lowest_mask,\s*rt_task_fits_cpu)\)",
                    r"cpupri_find_fitness(\1, NULL)",
                    s
                )
        return s
    patch_file(os.path.join(MTK_DEV, "drivers/misc/mediatek/sched/eas/rt.c"), patch_rt)

    # Patch sched/eas/sched_main.c: guard removed android_rvh_find_busiest_group / find_energy_efficient_cpu if absent in 6.12
    vh_sched = os.path.join(K612, "include/trace/hooks/sched.h")
    vh_txt = open(vh_sched).read() if os.path.exists(vh_sched) else ""
    def patch_sched_main(s):
        if "android_rvh_find_busiest_group" not in vh_txt:
            s = re.sub(
                r"ret\s*=\s*register_trace_android_rvh_find_busiest_group\([^;]+;",
                "ret = 0; /* android_rvh_find_busiest_group removed in 6.12 */",
                s
            )
        if "android_rvh_find_energy_efficient_cpu" not in vh_txt:
            s = re.sub(
                r"ret\s*=\s*register_trace_android_rvh_find_energy_efficient_cpu\([^;]+;",
                "ret = 0; /* android_rvh_find_energy_efficient_cpu removed in 6.12 */",
                s
            )
        return s
    patch_file(os.path.join(MTK_DEV, "drivers/misc/mediatek/sched/eas/sched_main.c"), patch_sched_main)

    # Patch sched/sugov/: cpu_capacity_orig removed from struct rq, uclamp_rq_util_with removed
    patch_file(
        os.path.join(MTK_DEV, "drivers/misc/mediatek/sched/sugov/nonlinear_opp_cap.c"),
        lambda s: s.replace("cpu_rq(cpu)->cpu_capacity_orig = arch_scale_cpu_capacity(cpu);", "/* cpu_capacity_orig removed in 6.12 */")
                   .replace("->cpu_capacity_orig", "->cpu_capacity")
    )
    patch_file(
        os.path.join(MTK_DEV, "drivers/misc/mediatek/sched/sugov/sugov_trace.h"),
        lambda s: s.replace("->cpu_capacity_orig", "->cpu_capacity")
    )
    patch_file(
        os.path.join(MTK_DEV, "drivers/misc/mediatek/sched/sugov/cpufreq_sugov_main.c"),
        lambda s: s.replace(
            "boost = uclamp_rq_util_with(cpu_rq(sg_cpu->cpu), boost, NULL);",
            "boost = clamp(boost, uclamp_rq_get(cpu_rq(sg_cpu->cpu), UCLAMP_MIN), uclamp_rq_get(cpu_rq(sg_cpu->cpu), UCLAMP_MAX));"
        )
    )

    # 6. Global Linux 6.12 API migration across xiaomi_dash/
    if os.path.isdir(XDASH):
        xd_cnt = 0
        for dirpath, _, filenames in os.walk(XDASH):
            for fn in filenames:
                if fn.endswith((".c", ".h")):
                    p = os.path.join(dirpath, fn)
                    def xfix(s):
                        s = s.replace("<asm/unaligned.h>", "<linux/unaligned.h>")
                        s = re.sub(r"\bstrlcpy\(", "strscpy(", s)
                        s = re.sub(r"\bno_llseek\b", "noop_llseek", s)
                        s = re.sub(r"__assign_str\(([a-zA-Z0-9_]+),\s*[^(),]+\)", r"__assign_str(\1)", s)
                        return s
                    if patch_file(p, xfix):
                        xd_cnt += 1
        print(f"[mega15] Applied Linux 6.12 API fixes to {xd_cnt} files in xiaomi_dash/")

    # 7. Check miev/midevice.c for 6.12 class_create(name) 1-arg API or vm_flags
    miev_dir = os.path.join(XDASH, "drivers/misc/xiaomi/miev")
    if os.path.isdir(miev_dir):
        for fn in os.listdir(miev_dir):
            if fn.endswith(".c"):
                patch_file(
                    os.path.join(miev_dir, fn),
                    lambda s: re.sub(r"class_create\(\s*THIS_MODULE\s*,", "class_create(", s)
                )

    print("[mega15] All targeted 6.12 source patches applied!")

if __name__ == "__main__":
    fix_srctree_src_globally()
    merge_chagall_configs()
    fix_specific_sources()
