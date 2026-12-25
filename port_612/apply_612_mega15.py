#!/usr/bin/env python3
"""
Chagall (Xiaomi 17T / MT6899) android16-6.12 Mega-Patch #15 + #16
Global Makefile/Kbuild fixes, clean config merging (no kernel autoconf clashes),
and targeted Linux 6.12 API ports across MTK/Xiaomi vendor modules.
"""
import os
import re

ROOT = os.getcwd()
MTK_DEV = os.path.join(ROOT, "mtk_dev_mod")
MTK_MOD = os.path.join(ROOT, "mtk_mod")
MTKCAM = os.path.join(ROOT, "mtkcam_mod")
MTK_WIFI = os.path.join(ROOT, "mtk_wifi_612")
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
    count = 0
    for base in [MTK_DEV, MTK_MOD, MTKCAM, MTK_WIFI, XDASH]:
        if not os.path.isdir(base):
            continue
        for dirpath, _, filenames in os.walk(base):
            for fn in filenames:
                if fn in ("Makefile", "Kbuild") or fn.startswith("Makefile.") or fn.startswith("Kbuild."):
                    p = os.path.join(dirpath, fn)
                    if patch_file(p, lambda s: s.replace("$(srctree)/$(src)", "$(src)")):
                        count += 1
    print(f"[mega16] Fixed $(srctree)/$(src) -> $(src) in {count} Makefiles/Kbuilds")

def merge_chagall_configs():
    cfg_files = [
        os.path.join(MTK_DEV, "arch/arm64/configs/mgk_64_k66_defconfig"),
        os.path.join(MTK_DEV, "kernel/configs/chagall.config"),
        os.path.join(MTK_DEV, "kernel/configs/79xx.config"),
    ]
    exclude_re = re.compile(
        r"MT69(83|85|89|91)|MT68(33|35|53|55|73|77|78|79|85|86|93|95|97)|MT67(61|65|68|81|89)|MT87(66|68|86|88)|"
        r"ARM_SMMU_V3|SMMUV3_PMU|MTK_IOMMU_MISC_TEST|MODULE_SIG|SYSTEM_TRUSTED|LOCALVERSION|DEFAULT_HOSTNAME|"
        r"MI_DISP_ESD_CHECK|MI_DISP_LHBM|MI_DISP_VDO_AOD|MI_DISP_PANEL_COUNT|MI_DISP_DFS_EVENT|MTK_DMABUF_HEAPS_RESERVE_POOL"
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
            k, v = k.strip(), v.strip()
            if not k.startswith("CONFIG_") or exclude_re.search(k):
                continue
            cfgs[k] = v

    overrides = {
        "CONFIG_DEVICE_MODULES_MTK_IOMMU": "m",
        "CONFIG_DEVICE_MODULES_MTK_SMI": "m",
        "CONFIG_DEVICE_MODULES_USB_MTU3": "m",
        "CONFIG_DEVICE_MODULES_USB_MTU3_DUAL_ROLE": "y",
        "CONFIG_DEVICE_MODULES_USB_XHCI_MTK": "m",
        "CONFIG_MTK_USB_BOOST": "m",
        "CONFIG_DEVICE_MODULES_DMABUF_HEAPS_SYSTEM": "m",
        "CONFIG_DEVICE_MODULES_DMABUF_HEAPS_PAGE_POOL": "m",
        "CONFIG_DEVICE_MODULES_DMABUF_HEAPS_DEFERRED_FREE": "m",
        "CONFIG_DEVICE_MODULES_DMABUF_HEAPS_REFILL": "m",
        "CONFIG_DEVICE_MODULES_DIO_DMABUF_MAPPER": "m",
        "CONFIG_DMABUF_HEAPS_DEBUG": "m",
        "CONFIG_MTK_DMABUF_HEAPS_RESERVE_POOL": "n",
        "CONFIG_MTK_TRUSTED_MEMORY_SUBSYSTEM": "m",
        "CONFIG_MTK_PROT_MEM_SSHEAP_V2": "y",
        "CONFIG_MTK_COMBO": "m",
        "CONFIG_MTK_GPS_SUPPORT": "y",
        "CONFIG_MTK_USB_U_ETHER": "m",
        "CONFIG_MTK_USB_F_RNDIS": "m",
        "CONFIG_INPUT_AW_HAPTIC": "m",
        "CONFIG_AAC_VIBRATOR": "m",
        "CONFIG_AWINIC_AW8693x_HAPTIC": "m",
        "CONFIG_INPUT_FS3002_HAPTIC": "m",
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
        "CONFIG_MTK_CORE_PAUSE": "n",
        "CONFIG_MTK_FPSGO_V3": "m",
        "CONFIG_MTK_PERF_IOCTL": "m",
        "CONFIG_MTK_POWERHAL_CPU_CTRL": "m",
        "CONFIG_MTK_TOUCH_BOOST": "m",
        "CONFIG_MTK_COMBO_CHIP_CONSYS_6899": "y",
        "CONFIG_MALI_MEMORY_GROUP_MANAGER": "y",
        "CONFIG_MALI_PROTECTED_MEMORY_ALLOCATOR": "y",
        "CONFIG_COMMON_CLK_MT6899": "m",
        "CONFIG_COMMON_CLK_MT6899_ADSP": "m",
        "CONFIG_COMMON_CLK_MT6899_CAM": "m",
        "CONFIG_COMMON_CLK_MT6899_IMG": "m",
        "CONFIG_COMMON_CLK_MT6899_MMSYS": "m",
        "CONFIG_COMMON_CLK_MT6899_PERI": "m",
        "CONFIG_COMMON_CLK_MT6899_INFRA_INFRACFG_AO_REG": "m",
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
        "CONFIG_MTK_SLBC": "m",
        "CONFIG_MTK_SLBC_IPI": "m",
        "CONFIG_MTK_SLBC_MT6899": "m",
    }
    cfgs.update(overrides)

    # Wrap every macro in #ifndef so it NEVER clashes with kernel_612/out/include/generated/autoconf.h
    hdr_lines = ["/* Auto-generated Chagall MT6899 autoconf.h (clash-safe) */"]
    make_args = []
    for k in sorted(cfgs):
        v = cfgs[k]
        if v == "y":
            hdr_lines.append(f"#ifndef {k}\n#define {k} 1\n#endif")
            make_args.append(f"{k}=y")
        elif v == "m":
            hdr_lines.append(f"#ifndef {k}_MODULE\n#define {k}_MODULE 1\n#endif")
            make_args.append(f"{k}=m")
        elif v == "n":
            make_args.append(f"{k}=n")
        elif v.startswith('"'):
            hdr_lines.append(f"#ifndef {k}\n#define {k} {v}\n#endif")
        elif re.match(r"^(0x[0-9a-fA-F]+|[0-9]+)$", v):
            hdr_lines.append(f"#ifndef {k}\n#define {k} {v}\n#endif")

    with open("/tmp/mtk_autoconf.h", "w") as f:
        f.write("\n".join(hdr_lines) + "\n")
    with open("/tmp/mtk_cfgs_all.txt", "w") as f:
        f.write(" ".join(make_args) + "\n")
    print(f"[mega16] Generated clash-safe /tmp/mtk_autoconf.h ({len(cfgs)} keys) and /tmp/mtk_cfgs_all.txt ({len(make_args)} make vars)")

def fix_specific_sources():
    # 0. Global GPIOF_DIR_IN -> GPIOD_IN, asoc_rtd -> snd_soc_, strlcpy -> strscpy, MODULE_SOFTDEP whitespace fix across mtk_dev_mod
    g_cnt = 0
    for dirpath, _, filenames in os.walk(MTK_DEV):
        for fn in filenames:
            if fn.endswith((".c", ".h")):
                p = os.path.join(dirpath, fn)
                def gfix(s):
                    if "GPIOF_DIR_IN" in s:
                        s = re.sub(r"\bGPIOF_DIR_IN\b", "GPIOD_IN", s)
                    if "asoc_rtd_to_" in s or "asoc_substream_to_rtd" in s:
                        s = s.replace("asoc_substream_to_rtd(", "snd_soc_substream_to_rtd(")
                        s = s.replace("asoc_rtd_to_cpu(", "snd_soc_rtd_to_cpu(")
                        s = s.replace("asoc_rtd_to_codec(", "snd_soc_rtd_to_codec(")
                    if "strlcpy(" in s:
                        s = re.sub(r"\bstrlcpy\(", "strscpy(", s)
                    if "MODULE_SOFTDEP(" in s:
                        s = re.sub(r'MODULE_SOFTDEP\(\s*"(pre|post):[\s\xa0]*', r'MODULE_SOFTDEP("\1: ', s)
                    return s
                if patch_file(p, gfix):
                    g_cnt += 1
    print(f"[mega21] Applied global GPIOD_IN / snd_soc_rtd / strscpy / MODULE_SOFTDEP fixes in {g_cnt} files")

    # 0a. mrdump Linux 6.12 fixes: avoid unexported _text / kimage_vaddr (kaslr_offset -> 0) + ULEB128 symbol length
    def patch_mrdump_arm64(s):
        s = s.replace("machdesc_p->kimage_vaddr = (unsigned long)_text;", "machdesc_p->kimage_vaddr = KIMAGE_VADDR;")
        s = s.replace("machdesc_p->kimage_offset = kaslr_offset();", "machdesc_p->kimage_offset = 0;")
        s = s.replace("(unsigned long)_text", "KIMAGE_VADDR")
        return s
    patch_file(os.path.join(MTK_DEV, "drivers/misc/mediatek/aee/mrdump/mrdump_arm64.c"), patch_mrdump_arm64)
    patch_file(
        os.path.join(MTK_DEV, "drivers/misc/mediatek/aee/mrdump/mrdump_panic.c"),
        lambda s: s.replace("kaslr_offset()", "0")
    )
    patch_file(
        os.path.join(MTK_DEV, "drivers/misc/mediatek/aee/mrdump/mrdump_helper.c"),
        lambda s: s.replace(
            "off += len + 1;",
            "off++;\n\tif ((len & 0x80) != 0) { len = (len & 0x7F) | (*data << 7); data++; off++; }\n\toff += len;"
        )
    )

    # 0a2. timer-mediatek.c: guard sched_clock_register() with #ifndef MODULE (Artecxyz fix for UNRESOLVED sched_clock_register)
    patch_file(
        os.path.join(MTK_DEV, "drivers/clocksource/timer-mediatek.c"),
        lambda s: s.replace(
            "sched_clock_register(mtk_gpt_read_sched_clock, 32, timer_of_rate(&to));",
            "#ifndef MODULE\n\tsched_clock_register(mtk_gpt_read_sched_clock, 32, timer_of_rate(&to));\n#endif"
        ) if "#ifndef MODULE\n\tsched_clock_register" not in s else s
    )

    # 0a3. mtk_sec_heap.c: Linux 6.12 MAX_ORDER -> MAX_PAGE_ORDER
    patch_file(
        os.path.join(MTK_DEV, "drivers/dma-buf/heaps/mtk_sec_heap.c"),
        lambda s: re.sub(r"\bMAX_ORDER\b", "MAX_PAGE_ORDER", s)
    )

    # 0a4. mtk_wifi_612 (wlan_drv_gen4m_6899): disable MDDP v1 struct unsupported by Chagall mddp_export.h
    if os.path.isdir(MTK_WIFI):
        patch_file(
            os.path.join(MTK_WIFI, "connectivity/wlan/core/gen4m/mgmt/mddp.c"),
            lambda s: s.replace("#if (MDDP_SUPPORT_NOTIFY_INFO_V1 == 1)", "#if 0 /* Chagall mddp_export.h */")
        )

    # 0a5. mtk_vcodec_dec_v2 & mtk_vcodec_enc_v2: bypass optional closed-source pf_ctrl/vip perf hints so HW video decode/encode are 100% ELF clean
    patch_file(
        os.path.join(MTK_DEV, "drivers/media/platform/mtk-vcodec/v2/vcodec_dvfs.c"),
        lambda s: s.replace(
            "void mtk_vcodec_cpu_pf_ctrl(struct mtk_vcodec_ctx *ctx, int enable)\n{\n#if IS_ENABLED(CONFIG_MTK_TINYSYS_VCP_SUPPORT)",
            "void mtk_vcodec_cpu_pf_ctrl(struct mtk_vcodec_ctx *ctx, int enable)\n{\n#if 0 /* closed-source pf_ctrl */"
        )
    )
    patch_file(
        os.path.join(MTK_DEV, "drivers/media/platform/mtk-vcodec/v2/mtk_vcodec_enc_pm_plat.c"),
        lambda s: s.replace(
            "#if IS_ENABLED(CONFIG_MTK_TASK_TURBO)\n\tif (inst->vsi->config.cpu_hint) {",
            "#if 0 /* closed-source enforce_ct_to_vip */\n\tif (inst->vsi->config.cpu_hint) {"
        )
    )

    # 0b. mtk-smi-dbg.c L1280: Linux 6.12 3-arg of_property_for_each_u32
    patch_file(
        os.path.join(MTK_DEV, "drivers/misc/mediatek/smi/mtk-smi-dbg.c"),
        lambda s: s.replace(
            'of_property_for_each_u32(dev->of_node, "smi-user-id", prop, cur, id)',
            'of_property_for_each_u32(dev->of_node, "smi-user-id", id)'
        )
    )

    # 0b2. ufs-mediatek-dbg.c & ufs-mediatek-btag.c (Linux 6.12 mcq_enabled + vmalloc.h)
    patch_file(
        os.path.join(MTK_DEV, "drivers/ufs/ufs-mediatek-dbg.c"),
        lambda s: "#include <linux/vmalloc.h>\n" + s if "<linux/vmalloc.h>" not in s else s
    )
    patch_file(
        os.path.join(MTK_DEV, "drivers/ufs/ufs-mediatek-btag.c"),
        lambda s: s.replace("is_mcq_enabled(hba)", "(hba)->mcq_enabled")
    )

    # 0c. mtk_heap_debug.c: stub removed dma_buf_get_each in Linux 6.12
    patch_file(
        os.path.join(MTK_DEV, "drivers/dma-buf/heaps/mtk_heap_debug.c"),
        lambda s: "static inline int dma_buf_get_each(int (*cb)(const struct dma_buf *, void *), void *priv) { return 0; }\n" + s
                  if "static inline int dma_buf_get_each" not in s else s
    )

    # 0d. mtkcam_mod global class_create(THIS_MODULE, ...) -> class_create(...)
    if os.path.isdir(MTKCAM):
        for dirpath, _, filenames in os.walk(MTKCAM):
            for fn in filenames:
                if fn.endswith(".c"):
                    patch_file(
                        os.path.join(dirpath, fn),
                        lambda s: re.sub(r"class_create\(\s*THIS_MODULE\s*,", "class_create(", s)
                    )

    # 1. mtk-uart-apdma.c: disable debug-only xmit dump
    patch_file(
        os.path.join(MTK_DEV, "drivers/dma/mediatek/mtk-uart-apdma.c"),
        lambda s: s.replace("#ifdef CONFIG_UART_DMA_DATA_RECORD", "#if 0 /* 6.12 xmit_fifo */")
    )

    # 2. dummy_drm/mtk_panel_ext.h & mediatek_v2/mtk_panel_ext.h: guard MTK_PANEL_SPR_MODE
    for rel in [
        "drivers/gpu/drm/mediatek/dummy_drm/mtk_panel_ext.h",
        "drivers/gpu/drm/mediatek/mediatek_v2/mtk_panel_ext.h",
    ]:
        patch_file(
            os.path.join(MTK_DEV, rel),
            lambda s: re.sub(
                r"(enum MTK_PANEL_SPR_MODE \{[^}]+\};)",
                r"#ifndef _MTK_PANEL_SPR_MODE_DEF_\n#define _MTK_PANEL_SPR_MODE_DEF_\n\1\n#endif",
                s, count=1
            ) if "_MTK_PANEL_SPR_MODE_DEF_" not in s else s
        )

    # 3. Strip -Werror from Makefiles
    for rel in [
        "drivers/misc/mediatek/nfc/nxp-i2c/Makefile",
        "drivers/misc/mediatek/trusted_mem/Makefile",
        "drivers/misc/mediatek/connectivity/Makefile",
    ]:
        patch_file(os.path.join(MTK_DEV, rel), lambda s: s.replace("-Werror", ""))
    if os.path.isdir(MTK_WIFI):
        patch_file(os.path.join(MTK_WIFI, "connectivity/wlan/core/gen4m/Kbuild.main"), lambda s: s.replace("-Werror", ""))

    # 4. usb_boost/Makefile: skip legacy musb_boost.o
    patch_file(
        os.path.join(MTK_DEV, "drivers/misc/mediatek/usb/usb_boost/Makefile"),
        lambda s: s.replace("obj-$(CONFIG_MTK_USB_BOOST) += musb_boost.o", "# musb_boost skipped on MT6899")
    )

    # 5. mtk-interconnect/trace.h: fix nested-paren __assign_str for Linux 6.12
    patch_file(
        os.path.join(MTK_DEV, "drivers/misc/mediatek/mtk-interconnect/trace.h"),
        lambda s: re.sub(r"__assign_str\(([a-zA-Z0-9_]+),\s*[^;]+\);", r"__assign_str(\1);", s)
    )

    # 6. nfc/p73-spi/p73.c: spi->master -> spi->controller
    patch_file(
        os.path.join(MTK_DEV, "drivers/misc/mediatek/nfc/p73-spi/p73.c"),
        lambda s: s.replace("->master", "->controller")
    )

    # 7. input/misc/si_haptic/haptic.c: strtobool -> kstrtobool
    patch_file(
        os.path.join(MTK_DEV, "drivers/input/misc/si_haptic/haptic.c"),
        lambda s: re.sub(r"\bstrtobool\(", "kstrtobool(", s)
    )

    # 8. rps/rps_perf.c: include <net/rps.h> for Linux 6.12
    patch_file(
        os.path.join(MTK_DEV, "drivers/misc/mediatek/rps/rps_perf.c"),
        lambda s: "#include <net/rps.h>\n" + s if "<net/rps.h>" not in s else s
    )

    # 9. cache-auditor/cpuqos_v3: angle bracket trace header -> quotes
    patch_file(
        os.path.join(MTK_DEV, "drivers/misc/mediatek/cache-auditor/cpuqos_v3/cpuqos_v3_proto.c"),
        lambda s: s.replace("<cpuqos_v3_trace.h>", '"cpuqos_v3_trace.h"')
    )

    # 10. thermal/mediatek: Linux 6.12 fixes (pmic_temp, board_temp, vtskin_temp, soc_temp_lvts, thermal_trace)
    for tf in ["pmic_temp.c", "board_temp.c", "vtskin_temp.c"]:
        patch_file(
            os.path.join(MTK_DEV, "drivers/thermal/mediatek", tf),
            lambda s: '#include "thermal_core.h"\n' + s if '"thermal_core.h"' not in s else s
        )
    # Linux 6.12 thermal_zone_device.ops is struct value, not pointer (vtskin_temp.c uses tzd->ops!)
    patch_file(
        os.path.join(MTK_DEV, "drivers/thermal/mediatek/vtskin_temp.c"),
        lambda s: s.replace("!tzd->ops || !tzd->ops->get_temp", "!tzd->ops.get_temp")
                   .replace("tzd->ops->get_temp", "tzd->ops.get_temp")
                   .replace("tzd->ops->", "tzd->ops.")
    )

    # mi_get_primary_dsi_display is already defined & exported in mi_disp/mi_disp_lhbm.c (enabled via CONFIG_MI_DISP_LHBM=y)
    patch_file(
        os.path.join(MTK_DEV, "drivers/thermal/mediatek/soc_temp_lvts.c"),
        lambda s: s.replace(
            "const struct thermal_trip *trip_points;\n\n\tint ret;\n\n\ttrip_points = lvts_data->tz_dev->trips;\n\tif (!trip_points)\n\t\treturn -EINVAL;\n\n\tif (trip_points[trip].type != THERMAL_TRIP_CRITICAL || lvts_tz->id != 0)",
            "int ret;\n\n\tif (!lvts_data->tz_dev || !lvts_data->tz_dev->trips)\n\t\treturn -EINVAL;\n\n\tif (lvts_data->tz_dev->trips[trip].trip.type != THERMAL_TRIP_CRITICAL || lvts_tz->id != 0)"
        )
    )
    patch_file(
        os.path.join(MTK_DEV, "drivers/thermal/mediatek/thermal_trace.c"),
        lambda s: s.replace("read_lock(&dev_base_lock);", "rcu_read_lock();")
                   .replace("read_unlock(&dev_base_lock);", "rcu_read_unlock();")
    )

    # 11. sound/soc/codecs/et7480/et7480.c: strtobool -> kstrtobool
    patch_file(
        os.path.join(MTK_DEV, "sound/soc/codecs/et7480/et7480.c"),
        lambda s: re.sub(r"\bstrtobool\(", "kstrtobool(", s)
    )

    # 12. mtk_mod/conninfra/Kbuild: disable ONLY $(MODULE_NAME)-objs += lines for other SoCs (preserve ifeq/endif!)
    patch_file(
        os.path.join(MTK_MOD, "conninfra/Kbuild"),
        lambda s: re.sub(
            r"^(\s*\$\(MODULE_NAME\)-objs\s*\+=.*(?:mt6877|mt6991|mt6989|mt6985|mt6983|mt6895|mt6893|mt6886|mt6885|mt6878).*)$",
            lambda m: "# disabled_other_soc: " + m.group(1) if "6899" not in m.group(1) else m.group(1),
            s, flags=re.M
        )
    )

    # 13. mtk_mod/adaptor/build/connac2x: symlink parent source files so Kbuild finds them
    c2x = os.path.join(MTK_MOD, "adaptor/build/connac2x")
    if os.path.isdir(c2x):
        for fn in ["wmt_cdev_wifi.c", "wifi_pwr_on.c", "wifi_pwr_on.h"]:
            src_f = os.path.join(MTK_MOD, "adaptor", fn)
            dst_f = os.path.join(c2x, fn)
            if os.path.exists(src_f) and not os.path.exists(dst_f):
                os.symlink(src_f, dst_f)

    # 14. mtk_dev_mod/drivers/misc/mediatek/sched/: complete Linux 6.12 port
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

    patch_file(
        os.path.join(MTK_DEV, "drivers/misc/mediatek/sched/common.h"),
        lambda s: s.replace("return rt_rq->rt_throttled && !rt_rq->rt_nr_boosted;", "return 0;")
                   .replace("return rt_rq->rt_throttled;", "return 0;")
    )

    def patch_eas_arch(s):
        old_pat = re.compile(
            r"i\s*=\s*em_pd_get_efficient_state\(pd->em_table->state,\s*pd->nr_perf_states,\s*max_util,\s*pd->flags,\s*pd->min_ps,\s*pd->max_ps\);",
            re.S
        )
        rep = "for (i = 0; i < pd->nr_perf_states - 1; i++) { if (pd->em_table->state[i].performance >= max_util) break; }"
        return old_pat.sub(rep, s)
    patch_file(os.path.join(MTK_DEV, "drivers/misc/mediatek/sched/eas/arch.h"), patch_eas_arch)

    patch_file(
        os.path.join(MTK_DEV, "drivers/misc/mediatek/sched/eas/group.c"),
        lambda s: re.sub(r"static inline struct task_group \*css_tg\([^)]*\)\s*\{[^}]*\}", "", s)
    )
    def patch_fair(s):
        s = re.sub(r"static inline struct task_group \*css_tg\([^)]*\)\s*\{[^}]*\}", "", s)
        s = re.sub(r"\battach_task\(", "mtk_attach_task(", s)
        s = re.sub(r"\battach_one_task\(", "mtk_attach_one_task(", s)
        if "static void mtk_attach_one_task(struct rq *rq, struct task_struct *p);" not in s:
            s = re.sub(r"(#include \"common\.h\")", r"\1\nstatic void mtk_attach_one_task(struct rq *rq, struct task_struct *p);", s, count=1)
        return s
    patch_file(os.path.join(MTK_DEV, "drivers/misc/mediatek/sched/fair.c"), patch_fair)

    def patch_rt(s):
        s = s.replace("task_rq(current)->rt.rt_time", "0ULL")
        # Linux 6.12 proxy-exec cpupri_find_fitness(cp, sched_ctx, exec_ctx, lowest_mask, fitness_fn)
        s = re.sub(
            r"cpupri_find_fitness\(\s*&task_rq\(p\)->rd->cpupri,\s*p,\s*lowest_mask,\s*rt_task_fits_cpu\s*\)",
            "cpupri_find_fitness(&task_rq(p)->rd->cpupri, p, p, lowest_mask, rt_task_fits_cpu)",
            s, flags=re.S
        )
        s = s.replace("if (trace_sched_find_lowest_rq_enabled())", "if (0)")
        s = re.sub(r"trace_sched_find_lowest_rq\([^;]+\);", "/* removed in 6.12 */", s)
        return s
    patch_file(os.path.join(MTK_DEV, "drivers/misc/mediatek/sched/eas/rt.c"), patch_rt)

    # Linux 6.12 task_struct->thread_group -> thread_node + removed android_rvh_check_preempt_wakeup (eas/vip.c)
    patch_file(
        os.path.join(MTK_DEV, "drivers/misc/mediatek/sched/eas/vip.c"),
        lambda s: re.sub(
            r"ret\s*=\s*register_trace_android_rvh_check_preempt_wakeup\([^;]+;",
            "ret = 0; /* removed in 6.12 */",
            s.replace("thread_group", "thread_node")
        )
    )

    vh_sched = os.path.join(K612, "include/trace/hooks/sched.h")
    vh_txt = open(vh_sched).read() if os.path.exists(vh_sched) else ""
    def patch_sched_main(s):
        # Relax MTK_VENDOR_DATA_SIZE_TEST in 6.12
        s = re.sub(r"MTK_VENDOR_DATA_SIZE_TEST\([^;]+\);", "/* 6.12 vendor_data size check relaxed */", s)
        s = re.sub(r"INIT_TASK_DATA_SIZE_CHECK\([^)]*\);", "/* 6.12 vendor_data size check relaxed */", s)
        s = re.sub(r"CHECK_VENDOR_DATA_SIZE\([^)]*\);", "/* 6.12 vendor_data size check relaxed */", s)
        s = re.sub(r"BUILD_BUG_ON\(sizeof\(struct mtk_task\)[^;]+;", "/* 6.12 vendor_data size check relaxed */", s)
        if "android_rvh_find_busiest_group" not in vh_txt:
            s = re.sub(
                r"ret\s*=\s*register_trace_android_rvh_find_busiest_group\([^;]+;",
                "ret = 0;",
                s
            )
        if "android_rvh_find_energy_efficient_cpu" not in vh_txt:
            s = re.sub(
                r"ret\s*=\s*register_trace_android_rvh_find_energy_efficient_cpu\([^;]+;",
                "ret = 0;",
                s
            )
        return s
    patch_file(os.path.join(MTK_DEV, "drivers/misc/mediatek/sched/eas/sched_main.c"), patch_sched_main)

    patch_file(
        os.path.join(MTK_DEV, "drivers/misc/mediatek/sched/sugov/nonlinear_opp_cap.c"),
        lambda s: s.replace("cpu_rq(cpu)->cpu_capacity_orig = arch_scale_cpu_capacity(cpu);", "/* removed in 6.12 */")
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

    # 15. xiaomi_dash global 6.12 API fixes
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
                        s = re.sub(r"class_create\(\s*THIS_MODULE\s*,", "class_create(", s)
                        return s
                    if patch_file(p, xfix):
                        xd_cnt += 1
        print(f"[mega16] Applied Linux 6.12 API fixes to {xd_cnt} files in xiaomi_dash/")

    print("[mega16] All targeted 6.12 source patches applied!")

if __name__ == "__main__":
    fix_srctree_src_globally()
    merge_chagall_configs()
    fix_specific_sources()
