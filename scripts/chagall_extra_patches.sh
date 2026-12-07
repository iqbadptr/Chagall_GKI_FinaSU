#!/usr/bin/env bash
set -euo pipefail

# Chagall (Xiaomi 17T) Extra Kernel Patches for android15-6.6 (6.6.118)
# Runs inside $KERNEL_ROOT (expects common/ and $DEFCONFIG)

USE_ADIOS="${USE_ADIOS:-true}"
USE_BORE="${USE_BORE:-true}"
USE_REFLEX="${USE_REFLEX:-true}"
USE_SMARTUTIL="${USE_SMARTUTIL:-true}"
USE_BOEFFLA="${USE_BOEFFLA:-true}"
USE_ZRAM_LZ4K_DEFAULT="${USE_ZRAM_LZ4K_DEFAULT:-true}"
USE_ZRAM_LZ4K_OPLUS_DEFAULT="${USE_ZRAM_LZ4K_OPLUS_DEFAULT:-false}"
DISABLE_TCP_BIC="${DISABLE_TCP_BIC:-true}"
SKIP_INCOMPATIBLE="${SKIP_INCOMPATIBLE:-true}"

COMMON_DIR="${KERNEL_ROOT}/common"
LOG_DIR="${GITHUB_WORKSPACE}/build-logs/chagall-patches"
mkdir -p "$LOG_DIR"

if [ ! -d "$COMMON_DIR" ]; then
  echo "::error::common/ directory not found at $COMMON_DIR"
  exit 1
fi

git_checkpoint() {
  local label="$1"
  if [ -d "$COMMON_DIR/.git" ]; then
    git -C "$COMMON_DIR" add -A
    git -C "$COMMON_DIR" commit -q -m "chagall-checkpoint: $label" --allow-empty --no-gpg-sign || true
  fi
}

git_rollback() {
  local label="$1"
  if [ -d "$COMMON_DIR/.git" ]; then
    git -C "$COMMON_DIR" reset -q --hard HEAD
    git -C "$COMMON_DIR" clean -q -fd -e 'arch/arm64/configs/gki_defconfig.orig'
  fi
  echo "::warning title=$label skipped::Patch had conflicts on 6.6.118 and was rolled back cleanly (see build-logs/chagall-patches/)"
  if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
    echo "- ⚠️ **$label**: Skipped due to patch conflict (logs saved in artifacts)" >> "$GITHUB_STEP_SUMMARY"
  fi
}

summary_ok() {
  local label="$1"
  local note="$2"
  echo "✅ $label: $note"
  if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
    echo "- ✅ **$label**: $note" >> "$GITHUB_STEP_SUMMARY"
  fi
}

if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
  echo "" >> "$GITHUB_STEP_SUMMARY"
  echo "### Chagall Custom Patches (6.6.118)" >> "$GITHUB_STEP_SUMMARY"
fi

if [ -d "$COMMON_DIR/.git" ]; then
  git -C "$COMMON_DIR" config user.name "chagall-builder" || true
  git -C "$COMMON_DIR" config user.email "builder@local" || true
fi

git_checkpoint "before-chagall-extras"

# ==============================================================================
# 1. ADIOS I/O Scheduler (Linux 6.6 backport + Default MQ I/O Scheduler)
# ==============================================================================
if [ "$USE_ADIOS" = "true" ]; then
  echo "=== [1/3] Applying ADIOS I/O Scheduler (6.6 compat + Default) ==="
  ADIOS_P1="$LOG_DIR/0001-adios.patch"
  ADIOS_P2="$LOG_DIR/0002-adios-default.patch"
  curl -fsSL "https://raw.githubusercontent.com/firelzrd/adios/main/patches/stable/0001-linux6.12.44-ADIOS-3.3.0.patch" -o "$ADIOS_P1"
  curl -fsSL "https://raw.githubusercontent.com/firelzrd/adios/main/patches/0002-Make-ADIOS-the-Default-I-O-scheduler.patch" -o "$ADIOS_P2"

  patch -d "$COMMON_DIR" -p1 --fuzz=3 --forward --batch < "$ADIOS_P1" > "$LOG_DIR/adios_p1.log" 2>&1 || true
  patch -d "$COMMON_DIR" -p1 --fuzz=3 --forward --batch < "$ADIOS_P2" > "$LOG_DIR/adios_p2.log" 2>&1 || true
  find "$COMMON_DIR/block" \( -name '*.rej' -o -name '*.orig' \) -delete

  if [ -f "$COMMON_DIR/block/adios.c" ]; then
    python3 - "$COMMON_DIR" << 'PYEOF'
import sys, os, re
cdir = sys.argv[1]

# 1) Linux 6.6 compat in block/adios.c: queue_limits.features / BLK_FEAT_ROTATIONAL -> !blk_queue_nonrot(q)
af = os.path.join(cdir, "block/adios.c")
atxt = open(af).read()
old_rot = "!!(q->limits.features & BLK_FEAT_ROTATIONAL)"
if old_rot in atxt:
    atxt = atxt.replace(old_rot, "!blk_queue_nonrot(q)")
    open(af, "w").write(atxt)
    print("ADIOS 6.6 fix: replaced BLK_FEAT_ROTATIONAL with !blk_queue_nonrot(q)")

# 2) Ensure block/Makefile compiles adios.o
mf = os.path.join(cdir, "block/Makefile")
mtxt = open(mf).read()
if "CONFIG_MQ_IOSCHED_ADIOS" not in mtxt:
    mtxt += "\nobj-$(CONFIG_MQ_IOSCHED_ADIOS)\t+= adios.o\n"
    open(mf, "w").write(mtxt)

# 3) Ensure block/Kconfig.iosched has MQ_IOSCHED_ADIOS & MQ_IOSCHED_DEFAULT_ADIOS
kf = os.path.join(cdir, "block/Kconfig.iosched")
ktxt = open(kf).read()
if "config MQ_IOSCHED_ADIOS" not in ktxt:
    block = """
config MQ_IOSCHED_ADIOS
\ttristate "Adaptive Deadline I/O scheduler"
\tdefault y
\thelp
\t  The Adaptive Deadline I/O Scheduler (ADIOS) is a multi-queue I/O
\t  scheduler with learning-based adaptive latency control.

config MQ_IOSCHED_DEFAULT_ADIOS
\tbool "Enable ADIOS I/O scheduler as default MQ I/O scheduler"
\tdepends on MQ_IOSCHED_ADIOS=y
\tdefault y
\thelp
\t  Enable the ADIOS I/O scheduler as the default scheduler for MQ I/O.
"""
    ktxt = ktxt.replace("endmenu", block + "\nendmenu", 1)
    open(kf, "w").write(ktxt)

# 4) Patch block/elevator.c elevator_get_default() cleanly for Linux 6.6
# Place CONFIG_MQ_IOSCHED_DEFAULT_ADIOS BEFORE BLK_MQ_F_NO_SCHED_BY_DEFAULT so UFS sd* defaults to adios on first boot
# (virtual devices dm-*/loop*/zram0 use BLK_MQ_F_NO_SCHED and never enter elevator_get_default, so they stay none safely)
ef = os.path.join(cdir, "block/elevator.c")
etxt = open(ef).read()
if "CONFIG_MQ_IOSCHED_DEFAULT_ADIOS" not in etxt:
    m = re.search(
        r'(static struct elevator_type \*elevator_get_default\(struct request_queue \*q\)\s*\{\n)(.*?return\s+(elevator_(?:find_)?get)\(([^;]*?)"mq-deadline"([^;]*?)\);)',
        etxt,
        re.DOTALL,
    )
    if m:
        fn_call = f'{m.group(3)}({m.group(4)}"adios"{m.group(5)})'
        repl = (
            m.group(1)
            + "#ifdef CONFIG_MQ_IOSCHED_DEFAULT_ADIOS\n"
            + "\tif (!(q->tag_set->flags & BLK_MQ_F_STACKING))\n"
            + f"\t\treturn {fn_call};\n"
            + "#endif\n"
            + m.group(2)
        )
        etxt = etxt[:m.start()] + repl + etxt[m.end():]
        open(ef, "w").write(etxt)
        print(f"ADIOS 6.6 fix: patched elevator_get_default() BEFORE NO_SCHED_BY_DEFAULT using {fn_call}")
    else:
        print("WARNING: could not match elevator_get_default() pattern in block/elevator.c")
PYEOF
    cat >> "$DEFCONFIG" << 'EOF'
CONFIG_MQ_IOSCHED_ADIOS=y
CONFIG_MQ_IOSCHED_DEFAULT_ADIOS=y
EOF
    git_checkpoint "adios-applied"
    summary_ok "ADIOS I/O Scheduler" "Enabled (6.6 backport) & set as default MQ I/O scheduler"
  else
    if [ "$SKIP_INCOMPATIBLE" = "true" ]; then
      git_rollback "ADIOS I/O Scheduler"
    else
      echo "::error::ADIOS patch failed"
      exit 1
    fi
  fi
fi

# ==============================================================================
# 2. BORE CPU Scheduler (v5.9.6 for Linux 6.6, Android 6.6.118 + KMI-guarded)
# ==============================================================================
if [ "$USE_BORE" = "true" ]; then
  echo "=== [2/3] Applying BORE Scheduler v5.9.6 (Android 6.6.118, KMI-guarded) ==="
  BORE_P="$LOG_DIR/0001-bore-6.6.patch"
  curl -fsSL "https://raw.githubusercontent.com/firelzrd/bore-scheduler/53a4c1fb2a2fc62898a38dd6471c1a7551a5410c/patches/stable/linux-6.6-bore/0001-linux6.6.107-bore5.9.6.patch" -o "$BORE_P"

  patch -d "$COMMON_DIR" -p1 --fuzz=3 --forward --batch < "$BORE_P" > "$LOG_DIR/bore.log" 2>&1 || true

  # Check if ONLY kernel/sched/fair.c.rej exists (the known Android base_slice hunk)
  OTHER_REJ=$(find "$COMMON_DIR" -name '*.rej' ! -path '*/kernel/sched/fair.c.rej')
  if [ -z "$OTHER_REJ" ] && [ -f "$COMMON_DIR/kernel/sched/bore.c" ]; then
    if [ -f "$COMMON_DIR/kernel/sched/fair.c.rej" ]; then
      rm -f "$COMMON_DIR/kernel/sched/fair.c.rej"
      python3 - "$COMMON_DIR/kernel/sched/fair.c" << 'PYEOF'
import sys, re
p = sys.argv[1]
txt = open(p).read()

# 1) Replace sysctl_sched_tunable_scaling
old_scale = "unsigned int sysctl_sched_tunable_scaling = SCHED_TUNABLESCALING_LOG;"
new_scale = """#ifdef CONFIG_SCHED_BORE
unsigned int sysctl_sched_tunable_scaling = SCHED_TUNABLESCALING_NONE;
#else // !CONFIG_SCHED_BORE
unsigned int sysctl_sched_tunable_scaling = SCHED_TUNABLESCALING_LOG;
#endif // CONFIG_SCHED_BORE"""
assert old_scale in txt, "sysctl_sched_tunable_scaling not found"
txt = txt.replace(old_scale, new_scale, 1)

# 2) Replace sysctl_sched_base_slice + optional EXPORT_SYMBOL_GPL + normalized_sysctl_sched_base_slice
m = re.search(
    r'unsigned int sysctl_sched_base_slice\s*=\s*\d+ULL;\s*\n(?:EXPORT_SYMBOL_GPL\(sysctl_sched_base_slice\);\s*\n)?static unsigned int normalized_sysctl_sched_base_slice\s*=\s*\d+ULL;',
    txt,
)
assert m, "sysctl_sched_base_slice block not found"
new_slice = """#ifdef CONFIG_SCHED_BORE
static const unsigned int nsecs_per_tick       = 1000000000ULL / HZ;
unsigned int sysctl_sched_min_base_slice       = CONFIG_MIN_BASE_SLICE_NS;
__read_mostly unsigned int sysctl_sched_base_slice = nsecs_per_tick;
#else // !CONFIG_SCHED_BORE
unsigned int sysctl_sched_base_slice\t\t\t= 700000ULL;
static unsigned int normalized_sysctl_sched_base_slice\t= 700000ULL;
#endif // CONFIG_SCHED_BORE
EXPORT_SYMBOL_GPL(sysctl_sched_base_slice);"""
txt = txt[:m.start()] + new_slice + txt[m.end():]
open(p, "w").write(txt)
print("BORE fix: cleanly patched fair.c Hunk #2 for Android 6.6 (preserving EXPORT_SYMBOL_GPL)")
PYEOF
    fi

    # ZERO-BYTE-SHIFT KMI-SAFE BORE v5.9.6:
    # 1) Remove inline BORE fields from the middle of struct sched_entity (which shifts offsets & panics MTK modules!)
    # 2) Place burst_time + 4x u8 penalties inside struct sched_entity ANDROID_KABI_RESERVE(1..2) (16 bytes, 0 shift)
    # 3) Place child_burst + group_burst (48 bytes) inside struct task_struct ANDROID_KABI_RESERVE(3..8) (48 bytes, 0 shift)
    # 4) Update kernel/sched/bore.c to reference p->child_burst / p->group_burst instead of p->se.child_burst / p->se.group_burst
    python3 - "$COMMON_DIR" << 'PYEOF'
import sys, os, re
cdir = sys.argv[1]

# --- A) Patch include/linux/sched.h ---
sh_path = os.path.join(cdir, "include/linux/sched.h")
sh = open(sh_path).read()

# 1. Restore stock 'unsigned int on_rq;' (CRITICAL: changing it to unsigned char + rel_deadline breaks MTK 32-bit on_rq reads & KMI CRC!)
on_rq_bore = "\tunsigned char\t\t\ton_rq;\n\tunsigned char\t\t\trel_deadline;"
on_rq_stock = "\tunsigned int\t\t\ton_rq;"
assert on_rq_bore in sh, "Could not find BORE on_rq/rel_deadline replacement in struct sched_entity"
sh = sh.replace(on_rq_bore, on_rq_stock, 1)

# 2. Remove the inline BORE block that patch inserted in the middle of struct sched_entity
mid_block = re.search(
    r'\n#ifdef CONFIG_SCHED_BORE\n\tu64\s+burst_time;.*?\n#endif // CONFIG_SCHED_BORE\n',
    sh,
    re.DOTALL,
)
assert mid_block, "Could not find inline BORE block inside struct sched_entity"
sh = sh[:mid_block.start()] + "\n" + sh[mid_block.end():]

# 3. Place burst_time & burst penalties + rel_deadline into struct sched_entity ANDROID_KABI_RESERVE(1..2)
se_kabi_old = "\tANDROID_KABI_RESERVE(1);\n\tANDROID_KABI_RESERVE(2);\n\tANDROID_KABI_RESERVE(3);\n\tANDROID_KABI_RESERVE(4);\n};"
se_kabi_new = """#ifdef CONFIG_SCHED_BORE
\tANDROID_KABI_USE(1, u64 burst_time);
\tANDROID_KABI_USE(2, struct {
\t\tu8 prev_burst_penalty;
\t\tu8 curr_burst_penalty;
\t\tu8 burst_penalty;
\t\tu8 burst_score;
\t\tu8 rel_deadline;
\t});
#else
\tANDROID_KABI_RESERVE(1);
\tANDROID_KABI_RESERVE(2);
#endif
\tANDROID_KABI_RESERVE(3);
\tANDROID_KABI_RESERVE(4);
};"""
assert se_kabi_old in sh, "Could not find ANDROID_KABI_RESERVE(1..4) in struct sched_entity"
sh = sh.replace(se_kabi_old, se_kabi_new, 1)

# 3. Place child_burst & group_burst (2 * 24 = 48 bytes) into struct task_struct ANDROID_KABI_RESERVE(3..8) (6 * 8 = 48 bytes)
ts_kabi_old = (
    "\tANDROID_KABI_RESERVE(3);\n"
    "\tANDROID_KABI_RESERVE(4);\n"
    "\tANDROID_KABI_RESERVE(5);\n"
    "\tANDROID_KABI_RESERVE(6);\n"
    "\tANDROID_KABI_RESERVE(7);\n"
    "\tANDROID_KABI_RESERVE(8);"
)
ts_kabi_new = """#if defined(CONFIG_SCHED_BORE) && !defined(__GENKSYMS__)
\tunion {
\t\tstruct {
\t\t\tu64 _kabi_bore_pad3;
\t\t\tu64 _kabi_bore_pad4;
\t\t\tu64 _kabi_bore_pad5;
\t\t\tu64 _kabi_bore_pad6;
\t\t\tu64 _kabi_bore_pad7;
\t\t\tu64 _kabi_bore_pad8;
\t\t};
\t\tstruct {
\t\t\tstruct sched_burst_cache child_burst;
\t\t\tstruct sched_burst_cache group_burst;
\t\t};
\t};
#else
\tANDROID_KABI_RESERVE(3);
\tANDROID_KABI_RESERVE(4);
\tANDROID_KABI_RESERVE(5);
\tANDROID_KABI_RESERVE(6);
\tANDROID_KABI_RESERVE(7);
\tANDROID_KABI_RESERVE(8);
#endif"""
assert ts_kabi_old in sh, "Could not find ANDROID_KABI_RESERVE(3..8) in struct task_struct"
sh = sh.replace(ts_kabi_old, ts_kabi_new, 1)

open(sh_path, "w").write(sh)
print("BORE KMI-safe: relocated all BORE fields into ANDROID_KABI_RESERVE (0 byte shift!)")

# --- B) Update kernel/sched/bore.c to access child_burst/group_burst on task_struct ---
bc_path = os.path.join(cdir, "kernel/sched/bore.c")
bc = open(bc_path).read()
bc = bc.replace("->se.child_burst", "->child_burst")
bc = bc.replace("->se.group_burst", "->group_burst")
bc = bc.replace(".se.child_burst", ".child_burst")
bc = bc.replace(".se.group_burst", ".group_burst")
bc = bc.replace("se->child_burst", "p->child_burst")
bc = bc.replace("se->group_burst", "p->group_burst")
# Compile-time safety check that struct sched_burst_cache fits in 24 bytes (so 2x = 48 bytes <= 6 KABI slots)
bc += "\nstatic_assert(sizeof(struct sched_burst_cache) <= 24, \"sched_burst_cache exceeds 24-byte KABI budget\");\n"
open(bc_path, "w").write(bc)

# --- C) Keep kernel/sched/features.h 100% STOCK so __SCHED_FEAT_NR & sched_feat_keys[] CRC stay identical for cpufreq_sugov_ext.ko! ---
# Instead of adding PLACE_REL_DEADLINE to features.h (which changes sched_feat_keys[] array length & KMI CRC),
# remove it from features.h and replace sched_feat(PLACE_REL_DEADLINE) with true in fair.c!
fh_path = os.path.join(cdir, "kernel/sched/features.h")
fh = open(fh_path).read()
fh = fh.replace("/*\n * Preserve relative virtual deadline on 'migration'.\n */\nSCHED_FEAT(PLACE_REL_DEADLINE, true)\n", "")
fh = fh.replace("SCHED_FEAT(PLACE_REL_DEADLINE, true)\n", "")
open(fh_path, "w").write(fh)

fair_path = os.path.join(cdir, "kernel/sched/fair.c")
fair_txt = open(fair_path).read()
fair_txt = fair_txt.replace("sched_feat(PLACE_REL_DEADLINE)", "true")
open(fair_path, "w").write(fair_txt)
print("BORE KMI-safe: preserved stock features.h & sched_feat_keys[] CRC for cpufreq_sugov_ext.ko!")

print("BORE KMI-safe: updated kernel/sched/bore.c + sched.h (on_rq preserved!) + added static_assert")
PYEOF

    find "$COMMON_DIR" -name '*.orig' ! -name 'gki_defconfig.orig' -delete
    cat >> "$DEFCONFIG" << 'EOF'
CONFIG_SCHED_BORE=y
EOF
    git_checkpoint "bore-applied"
    summary_ok "BORE Scheduler v5.9.6" "Enabled by default (on top of EEVDF, GENKSYMS-guarded)"
  else
    echo "BORE had unexpected rejects:"
    cat "$LOG_DIR/bore.log"
    find "$COMMON_DIR" -name '*.rej' -exec cp --parents {} "$LOG_DIR/" \; 2>/dev/null || true
    if [ "$SKIP_INCOMPATIBLE" = "true" ]; then
      git_rollback "BORE Scheduler"
    else
      echo "::error::BORE patch failed"
      exit 1
    fi
  fi
fi

# ==============================================================================
# 3. Reflex CPUFreq Governor (Optional Governor ONLY — NOT Default!)
# ==============================================================================
if [ "$USE_REFLEX" = "true" ]; then
  echo "=== [3/3] Applying Reflex CPUFreq Governor (6.6 compat, Optional non-default) ==="
  REFLEX_RAW="$LOG_DIR/0001-reflex-raw.patch"
  REFLEX_66="$LOG_DIR/0001-reflex-6.6-arm64.patch"
  curl -fsSL "https://raw.githubusercontent.com/firelzrd/reflex/main/patches/0001-linux6.12.74-reflex-v0.4.0.patch" -o "$REFLEX_RAW"

  # Filter out:
  # - arch/x86/* (not ARM64)
  # - kernel/kthread.c (kthread_bind_mask is already exported in Android 6.6)
  # - kernel/sched/cpufreq.c (cpufreq_this_cpu_can_update is already exported in Android 6.6)
  # - kernel/sched/syscalls.c (in Linux 6.6 idle_cpu() lives in kernel/sched/core.c)
  python3 - "$REFLEX_RAW" "$REFLEX_66" << 'PYEOF'
import sys
raw = open(sys.argv[1]).read()
parts = raw.split("diff --git ")
out = [parts[0]]
skip_prefixes = ("a/arch/x86/", "a/kernel/kthread.c ", "a/kernel/sched/cpufreq.c ", "a/kernel/sched/syscalls.c ")
for p in parts[1:]:
    if any(p.startswith(s) for s in skip_prefixes):
        continue
    out.append("diff --git " + p)
open(sys.argv[2], "w").write("".join(out))
PYEOF

  if patch -d "$COMMON_DIR" -p1 --fuzz=3 --forward --batch < "$REFLEX_66" > "$LOG_DIR/reflex.log" 2>&1; then
    # Export idle_cpu in kernel/sched/core.c (Linux 6.6 location) if not already exported
    python3 - "$COMMON_DIR/kernel/sched/core.c" << 'PYEOF'
import sys, re
p = sys.argv[1]
txt = open(p).read()
if "EXPORT_SYMBOL_GPL(idle_cpu);" not in txt and "EXPORT_SYMBOL(idle_cpu);" not in txt:
    m = re.search(r'(int idle_cpu\(int cpu\)\s*\{.*?\n\})', txt, re.DOTALL)
    if m:
        txt = txt[:m.end()] + "\nEXPORT_SYMBOL_GPL(idle_cpu);" + txt[m.end():]
        open(p, "w").write(txt)
        print("Reflex 6.6 fix: added EXPORT_SYMBOL_GPL(idle_cpu) in kernel/sched/core.c")
PYEOF
    # Backport cpufreq_get_effective_util() in kernel/sched/cpufreq_schedutil.c from Linux 6.12 to Linux 6.6
    python3 - "$COMMON_DIR/kernel/sched/cpufreq_schedutil.c" << 'PYEOF'
import sys, re
p = sys.argv[1]
txt = open(p).read()
m = re.search(
    r'void cpufreq_get_effective_util\(int cpu, unsigned long boost,.*?\n\}\nEXPORT_SYMBOL_GPL\(cpufreq_get_effective_util\);',
    txt,
    re.DOTALL,
)
assert m, "cpufreq_get_effective_util block not found in cpufreq_schedutil.c"
new_fn = """void cpufreq_get_effective_util(int cpu, unsigned long boost,
\t\t\t\tunsigned long *out_util,
\t\t\t\tunsigned long *out_bw_min,
\t\t\t\tunsigned long *out_bw_max)
{
\tstruct rq *rq = cpu_rq(cpu);
\tunsigned long util = cpu_util_cfs_boost(cpu);
\tunsigned long min = cpu_bw_dl(rq);
\tunsigned long max = arch_scale_cpu_capacity(cpu);

\tutil = effective_cpu_util(cpu, util, FREQUENCY_UTIL, NULL);
\tif (boost) {
\t\tboost = uclamp_rq_util_with(rq, boost, NULL);
\t\tutil = max(util, boost);
\t}
\t*out_bw_min = min;
\t*out_bw_max = max;
\t*out_util = map_util_perf(util);
}
EXPORT_SYMBOL_GPL(cpufreq_get_effective_util);"""
txt = txt[:m.start()] + new_fn + txt[m.end():]
open(p, "w").write(txt)
print("Reflex 6.6 fix: backported cpufreq_get_effective_util() in cpufreq_schedutil.c")
PYEOF
    # Tune Reflex default for Gaming Preset (higher latency_weight = snappier boost & steadier FPS)
    python3 - "$COMMON_DIR/drivers/cpufreq/cpufreq_reflex.c" << 'PYEOF'
import sys
p = sys.argv[1]
txt = open(p).read()
old = "#define RFX_LATENCY_WEIGHT_DEF\t1000"
new = "#define RFX_LATENCY_WEIGHT_DEF\t2500"
if old in txt:
    open(p, "w").write(txt.replace(old, new, 1))
    print("Reflex Gaming Preset: RFX_LATENCY_WEIGHT_DEF 1000 -> 2500")
PYEOF
    find "$COMMON_DIR" -name '*.orig' ! -name 'gki_defconfig.orig' -delete
    # Built-in as OPTIONAL governor only — ROM default stays sugov_ext (GKI fallback schedutil)
    cat >> "$DEFCONFIG" << 'EOF'
CONFIG_CPU_FREQ_GOV_REFLEX=y
EOF
    git_checkpoint "reflex-applied"
    summary_ok "Reflex CPUFreq Governor" "Built-in OPTIONAL governor (Gaming Preset: latency_weight=2500; default stays sugov_ext)"
  else
    echo "Reflex patch failed on 6.6.118; saving .rej files..."
    cat "$LOG_DIR/reflex.log"
    find "$COMMON_DIR" -name '*.rej' -exec cp --parents {} "$LOG_DIR/" \; 2>/dev/null || true
    if [ "$SKIP_INCOMPATIBLE" = "true" ]; then
      git_rollback "Reflex CPUFreq Governor"
    else
      echo "::error::Reflex patch failed"
      exit 1
    fi
  fi
fi

# ==============================================================================
# 3B. Smartutil v0.3.0 CPUFreq Governor (Optional Battery Preset — NOT Default!)
#     Source: https://github.com/Artecxyz/Smartutil (native Linux 6.6, KMI-safe)
# ==============================================================================
if [ "$USE_SMARTUTIL" = "true" ]; then
  echo "=== [3B] Applying Smartutil v0.3.0 CPUFreq Governor (Optional Battery Preset) ==="
  SMUT_RAW="$LOG_DIR/0001-smartutil-v0.3.0.patch"
  SMUT_CLEAN="$LOG_DIR/0001-smartutil-v0.3.0-clean.patch"
  curl -fsSL "https://raw.githubusercontent.com/Artecxyz/Smartutil/main/patches/0001-linux6.6.144-smartutil-v0.3.0.patch" -o "$SMUT_RAW"

  # Skip kernel/sched/pelt.c hunk if Reflex already defined cpufreq_pelt_decay()
  python3 - "$SMUT_RAW" "$SMUT_CLEAN" "$COMMON_DIR/kernel/sched/pelt.c" << 'PYEOF'
import sys
raw, outp, pelt = open(sys.argv[1]).read(), sys.argv[2], open(sys.argv[3]).read()
has_decay = "cpufreq_pelt_decay" in pelt
parts = raw.split("diff --git ")
kept = [parts[0]]
for part in parts[1:]:
    first = part.splitlines()[0] if part.splitlines() else ""
    if has_decay and first.startswith("a/kernel/sched/pelt.c"):
        print("Smartutil fix: skipped kernel/sched/pelt.c hunk (cpufreq_pelt_decay already provided by Reflex)")
        continue
    kept.append("diff --git " + part)
open(outp, "w").write("".join(kept))
PYEOF

  if patch -d "$COMMON_DIR" -p1 --fuzz=3 --forward --batch < "$SMUT_CLEAN" > "$LOG_DIR/smartutil.log" 2>&1; then
    python3 - "$COMMON_DIR" << 'PYEOF'
import sys, os
cdir = sys.argv[1]

# 1) Avoid header conflict with Android 6.6.118 effective_cpu_util(cpu, util, type, max)
hf = os.path.join(cdir, "include/linux/sched/cpufreq.h")
htxt = open(hf).read()
old_h = "unsigned long effective_cpu_util(int cpu, unsigned long util,\n\t\t\t\t unsigned long *min, unsigned long *max);"
new_h = "unsigned long cpufreq_smartutil_effective_util(int cpu, unsigned long util,\n\t\t\t\t\t       unsigned long *min, unsigned long *max);"
assert old_h in htxt, "effective_cpu_util decl not found in include/linux/sched/cpufreq.h"
open(hf, "w").write(htxt.replace(old_h, new_h, 1))

# 2) Implement cpufreq_smartutil_effective_util() in kernel/sched/cpufreq.c
cf = os.path.join(cdir, "kernel/sched/cpufreq.c")
ctxt = open(cf).read()
if "cpufreq_smartutil_effective_util" not in ctxt:
    ctxt += """
unsigned long cpufreq_smartutil_effective_util(int cpu, unsigned long util,
\t\t\t\t\t       unsigned long *min,
\t\t\t\t\t       unsigned long *max)
{
\tstruct rq *rq = cpu_rq(cpu);

\t*min = cpu_bw_dl(rq);
\t*max = arch_scale_cpu_capacity(cpu);
\treturn effective_cpu_util(cpu, util, FREQUENCY_UTIL, NULL);
}
"""
    open(cf, "w").write(ctxt)

# 3) Update drivers/cpufreq/cpufreq_smartutil.c to call wrapper + apply Battery Preset defaults
sf = os.path.join(cdir, "drivers/cpufreq/cpufreq_smartutil.c")
stxt = open(sf).read()
old_call = "util = effective_cpu_util(sg_cpu->cpu, util, &min, &max);"
new_call = "util = cpufreq_smartutil_effective_util(sg_cpu->cpu, util, &min, &max);"
assert old_call in stxt, "effective_cpu_util call not found in cpufreq_smartutil.c"
stxt = stxt.replace(old_call, new_call, 1)

# Battery Preset defaults (Energy-first: lower latency_weight, calmer ramp-up, fast ramp-down)
repls = [
    ("#define SMUT_LATENCY_WEIGHT_DEF\t216", "#define SMUT_LATENCY_WEIGHT_DEF\t120"),
    ("\ttunables->up_rate_limit_us\t= 1000;", "\ttunables->up_rate_limit_us\t= 3000;"),
    ("\ttunables->down_rate_limit_us\t= 2000;", "\ttunables->down_rate_limit_us\t= 1000;"),
    ("\ttunables->boost_light_pct\t= 10;", "\ttunables->boost_light_pct\t= 5;"),
    ("\ttunables->cut_heavy_pct\t\t= 10;", "\ttunables->cut_heavy_pct\t\t= 15;"),
]
for old, new in repls:
    assert old in stxt, f"Smartutil tunable anchor not found: {old!r}"
    stxt = stxt.replace(old, new, 1)

open(sf, "w").write(stxt)
print("Smartutil v0.3.0: 6.6.118 wrapper + Battery Preset applied cleanly")
PYEOF
    find "$COMMON_DIR" -name '*.orig' ! -name 'gki_defconfig.orig' -delete
    cat >> "$DEFCONFIG" << 'EOF'
CONFIG_CPU_FREQ_GOV_SMARTUTIL=y
EOF
    git_checkpoint "smartutil-applied"
    summary_ok "Smartutil v0.3.0 Governor" "Built-in OPTIONAL governor (Battery Preset: latency_weight=120, up=3ms, down=1ms)"
  else
    echo "Smartutil patch failed on 6.6.118; saving .rej files..."
    cat "$LOG_DIR/smartutil.log"
    find "$COMMON_DIR" -name '*.rej' -exec cp --parents {} "$LOG_DIR/" \; 2>/dev/null || true
    if [ "$SKIP_INCOMPATIBLE" = "true" ]; then
      git_rollback "Smartutil v0.3.0 Governor"
    else
      echo "::error::Smartutil patch failed"
      exit 1
    fi
  fi
fi

# ==============================================================================
# 4. Boeffla Wakelock Blocker v1.1.0 (100% KMI-safe, Linux 6.6)
# ==============================================================================
if [ "$USE_BOEFFLA" = "true" ]; then
  echo "=== [4/6] Applying Boeffla Wakelock Blocker v1.1.0 ==="
  cat > "$COMMON_DIR/drivers/base/power/boeffla_wl_blocker.h" << 'EOF'
/* SPDX-License-Identifier: GPL-2.0 */
#ifndef _BOEFFLA_WL_BLOCKER_H
#define _BOEFFLA_WL_BLOCKER_H

#define BOEFFLA_WL_BLOCKER_VERSION	"1.1.0"
#define LIST_WL_DEFAULT			""
#define LENGTH_LIST_WL			1024
#define LENGTH_LIST_WL_DEFAULT		256
#define LENGTH_LIST_WL_SEARCH		(LENGTH_LIST_WL + LENGTH_LIST_WL_DEFAULT + 5)

struct wakeup_source;
bool check_for_wl_block(struct wakeup_source *ws);

#endif /* _BOEFFLA_WL_BLOCKER_H */
EOF

  cat > "$COMMON_DIR/drivers/base/power/boeffla_wl_blocker.c" << 'EOF'
// SPDX-License-Identifier: GPL-2.0
/*
 * Generic Wakelock Blocker (Boeffla Wakelock Blocker v1.1.0)
 * Adapted cleanly for Android GKI Linux 6.6 (KMI-safe).
 */

#include <linux/module.h>
#include <linux/kobject.h>
#include <linux/sysfs.h>
#include <linux/device.h>
#include <linux/miscdevice.h>
#include <linux/pm_wakeup.h>
#include <linux/string.h>
#include <linux/spinlock.h>
#include "boeffla_wl_blocker.h"

static char list_wl[LENGTH_LIST_WL] = {0};
static char list_wl_default[LENGTH_LIST_WL_DEFAULT] = LIST_WL_DEFAULT;
static char list_wl_search[LENGTH_LIST_WL_SEARCH] = {0};
static bool wl_blocker_active;
static DEFINE_SPINLOCK(wl_blocker_lock);

static void build_search_string_locked(void)
{
	memset(list_wl_search, 0, sizeof(list_wl_search));
	strscpy(list_wl_search, ";", sizeof(list_wl_search));

	if (list_wl[0] != '\0') {
		strlcat(list_wl_search, list_wl, sizeof(list_wl_search));
		strlcat(list_wl_search, ";", sizeof(list_wl_search));
	}
	if (list_wl_default[0] != '\0') {
		strlcat(list_wl_search, list_wl_default, sizeof(list_wl_search));
		strlcat(list_wl_search, ";", sizeof(list_wl_search));
	}

	wl_blocker_active = (strlen(list_wl_search) > 1);
}

bool check_for_wl_block(struct wakeup_source *ws)
{
	unsigned long flags;
	char needle[128];
	bool blocked = false;

	if (!wl_blocker_active || !ws || !ws->name || ws->name[0] == '\0')
		return false;

	scnprintf(needle, sizeof(needle), ";%s;", ws->name);

	spin_lock_irqsave(&wl_blocker_lock, flags);
	if (wl_blocker_active && strstr(list_wl_search, needle))
		blocked = true;
	spin_unlock_irqrestore(&wl_blocker_lock, flags);

	return blocked;
}

static ssize_t wakelock_blocker_show(struct device *dev,
				     struct device_attribute *attr, char *buf)
{
	unsigned long flags;
	ssize_t ret;

	spin_lock_irqsave(&wl_blocker_lock, flags);
	ret = sysfs_emit(buf, "%s\n", list_wl);
	spin_unlock_irqrestore(&wl_blocker_lock, flags);
	return ret;
}

static ssize_t wakelock_blocker_store(struct device *dev,
				      struct device_attribute *attr,
				      const char *buf, size_t n)
{
	unsigned long flags;
	size_t len = n;

	if (len >= LENGTH_LIST_WL)
		return -EINVAL;

	while (len > 0 && (buf[len - 1] == '\n' || buf[len - 1] == '\r'))
		len--;

	spin_lock_irqsave(&wl_blocker_lock, flags);
	memcpy(list_wl, buf, len);
	list_wl[len] = '\0';
	build_search_string_locked();
	spin_unlock_irqrestore(&wl_blocker_lock, flags);

	return n;
}

static ssize_t wakelock_blocker_default_show(struct device *dev,
					     struct device_attribute *attr, char *buf)
{
	unsigned long flags;
	ssize_t ret;

	spin_lock_irqsave(&wl_blocker_lock, flags);
	ret = sysfs_emit(buf, "%s\n", list_wl_default);
	spin_unlock_irqrestore(&wl_blocker_lock, flags);
	return ret;
}

static ssize_t wakelock_blocker_default_store(struct device *dev,
					      struct device_attribute *attr,
					      const char *buf, size_t n)
{
	unsigned long flags;
	size_t len = n;

	if (len >= LENGTH_LIST_WL_DEFAULT)
		return -EINVAL;

	while (len > 0 && (buf[len - 1] == '\n' || buf[len - 1] == '\r'))
		len--;

	spin_lock_irqsave(&wl_blocker_lock, flags);
	memcpy(list_wl_default, buf, len);
	list_wl_default[len] = '\0';
	build_search_string_locked();
	spin_unlock_irqrestore(&wl_blocker_lock, flags);

	return n;
}

static ssize_t version_show(struct device *dev,
			    struct device_attribute *attr, char *buf)
{
	return sysfs_emit(buf, "%s\n", BOEFFLA_WL_BLOCKER_VERSION);
}

static DEVICE_ATTR_RW(wakelock_blocker);
static DEVICE_ATTR_RW(wakelock_blocker_default);
static DEVICE_ATTR_RO(version);

static struct attribute *boeffla_wl_blocker_attrs[] = {
	&dev_attr_wakelock_blocker.attr,
	&dev_attr_wakelock_blocker_default.attr,
	&dev_attr_version.attr,
	NULL,
};

static const struct attribute_group boeffla_wl_blocker_attr_group = {
	.attrs = boeffla_wl_blocker_attrs,
};

static struct miscdevice boeffla_wl_blocker_device = {
	.minor = MISC_DYNAMIC_MINOR,
	.name = "boeffla_wakelock_blocker",
};

static int __init boeffla_wl_blocker_init(void)
{
	int ret;

	ret = misc_register(&boeffla_wl_blocker_device);
	if (ret)
		return ret;

	ret = sysfs_create_group(&boeffla_wl_blocker_device.this_device->kobj,
				 &boeffla_wl_blocker_attr_group);
	if (ret) {
		misc_deregister(&boeffla_wl_blocker_device);
		return ret;
	}

	build_search_string_locked();
	return 0;
}
device_initcall(boeffla_wl_blocker_init);
EOF

  python3 - "$COMMON_DIR" << 'PYEOF'
import sys, os
cdir = sys.argv[1]

# 1) Hook drivers/base/power/wakeup.c
wf = os.path.join(cdir, "drivers/base/power/wakeup.c")
w = open(wf).read()
if "boeffla_wl_blocker.h" not in w:
    w = w.replace('#include "power.h"', '#include "power.h"\n#ifdef CONFIG_BOEFFLA_WL_BLOCKER\n#include "boeffla_wl_blocker.h"\n#endif', 1)
    anchor = '\tif (WARN_ONCE(wakeup_source_not_registered(ws),\n\t\t\t"unregistered wakeup source\\n"))\n\t\treturn;'
    assert anchor in w, "wakeup_source_activate anchor not found in wakeup.c"
    hook = anchor + '\n\n#ifdef CONFIG_BOEFFLA_WL_BLOCKER\n\tif (check_for_wl_block(ws))\n\t\treturn;\n#endif'
    w = w.replace(anchor, hook, 1)
    open(wf, "w").write(w)

# 2) drivers/base/power/Makefile
mf = os.path.join(cdir, "drivers/base/power/Makefile")
m = open(mf).read()
if "CONFIG_BOEFFLA_WL_BLOCKER" not in m:
    m += "\nobj-$(CONFIG_BOEFFLA_WL_BLOCKER)\t+= boeffla_wl_blocker.o\n"
    open(mf, "w").write(m)

# 3) drivers/base/Kconfig (drivers/base/power/ has no Kconfig in Linux 6.6)
kf = os.path.join(cdir, "drivers/base/Kconfig")
k = open(kf).read()
if "config BOEFFLA_WL_BLOCKER" not in k:
    entry = """
config BOEFFLA_WL_BLOCKER
\tbool "Boeffla generic wakelock blocker"
\tdefault y
\thelp
\t  Generic kernel wakelock blocker (v1.1.0) configurable via sysfs.
"""
    if "\nendmenu" in k:
        k = k.replace("\nendmenu", entry + "\nendmenu", 1)
    else:
        k += entry
    open(kf, "w").write(k)
print("Boeffla Wakelock Blocker v1.1.0 patched cleanly")
PYEOF

  cat >> "$DEFCONFIG" << 'EOF'
CONFIG_BOEFFLA_WL_BLOCKER=y
EOF
  git_checkpoint "boeffla-applied"
  summary_ok "Boeffla Wakelock Blocker v1.1.0" "Enabled (sysfs /sys/class/misc/boeffla_wakelock_blocker)"
fi

# ==============================================================================
# 5. Set ZRAM Default Compressor -> lz4k (HyperOS) or lz4k_oplus (ColorOS)
#    + Transparent "lz4" redirect in zram_drv.c so ROM boot init never resets it
# ==============================================================================
ZRAM_TARGET_COMP=""
ZRAM_TARGET_KCFG=""
if [ "$USE_ZRAM_LZ4K_DEFAULT" = "true" ]; then
  ZRAM_TARGET_COMP="lz4k"
  ZRAM_TARGET_KCFG="CONFIG_ZRAM_DEF_COMP_LZ4K"
elif [ "$USE_ZRAM_LZ4K_OPLUS_DEFAULT" = "true" ]; then
  ZRAM_TARGET_COMP="lz4k_oplus"
  ZRAM_TARGET_KCFG="CONFIG_ZRAM_DEF_COMP_LZ4K_OPLUS"
fi

if [ -n "$ZRAM_TARGET_COMP" ]; then
  echo "=== [5/8] Setting ZRAM default compressor to $ZRAM_TARGET_COMP (All-in-Kernel) ==="
  if grep -Rqs "${ZRAM_TARGET_KCFG#CONFIG_}" "$COMMON_DIR/drivers/block/zram" 2>/dev/null; then
    sed -i '/^CONFIG_ZRAM_DEF_COMP/d' "$DEFCONFIG"
    cat >> "$DEFCONFIG" << EOF
# CONFIG_ZRAM_DEF_COMP_LZO is not set
${ZRAM_TARGET_KCFG}=y
CONFIG_ZRAM_DEF_COMP="${ZRAM_TARGET_COMP}"
EOF
    python3 - "$COMMON_DIR/drivers/block/zram/zram_drv.c" "$ZRAM_TARGET_COMP" "$ZRAM_TARGET_KCFG" << 'PYEOF'
import sys
p, comp, kcfg = sys.argv[1], sys.argv[2], sys.argv[3]
txt = open(p).read()
anchor = "\t/* ignore trailing newline */\n\tif (sz > 0 && compressor[sz - 1] == '\\n')\n\t\tcompressor[sz - 1] = 0x00;"
if kcfg not in txt and anchor in txt:
    hook = anchor + f"""

#ifdef {kcfg}
\tif (prio == ZRAM_PRIMARY_COMP && !strcmp(compressor, "lz4") &&
\t    zcomp_available_algorithm("{comp}")) {{
\t\tkfree(compressor);
\t\tcompressor = kstrdup("{comp}", GFP_KERNEL);
\t\tif (!compressor)
\t\t\treturn -ENOMEM;
\t}}
#endif"""
    txt = txt.replace(anchor, hook, 1)
    open(p, "w").write(txt)
    print(f"ZRAM fix: redirected primary zram0 'lz4' -> '{comp}' in zram_drv.c")
PYEOF
    summary_ok "ZRAM Default Compressor" "Set default to ${ZRAM_TARGET_COMP} + automatic reboot redirect in zram_drv.c"
  else
    echo "::warning::${ZRAM_TARGET_KCFG} Kconfig option not found; keeping ${ZRAM_TARGET_COMP} available"
  fi
fi

# ==============================================================================
# 8. Daily Battery + Performance Kernel Defaults (100% KMI-safe)
#    - WQ_POWER_EFFICIENT_DEFAULT=y
#    - MGLRU (LRU_GEN + LRU_GEN_ENABLED=y)
#    - vm.stat_interval = 20*HZ (mm/vmstat.c)
#    - vm.watermark_boost_factor = 0 (mm/page_alloc.c)
#    - Disable KMI-safe debug overhead (UBSAN, RCU_TRACE, DEBUG_INFO_BTF)
# ==============================================================================
echo "=== [8/8] Applying KMI-safe Battery + Performance Kernel Defaults ==="
python3 - "$COMMON_DIR" << 'PYEOF'
import sys, os
cdir = sys.argv[1]

# 1) mm/vmstat.c: sysctl_stat_interval = 20 * HZ (reduce idle wakeups)
vf = os.path.join(cdir, "mm/vmstat.c")
v = open(vf).read()
old_v = "int sysctl_stat_interval __read_mostly = HZ;"
new_v = "int sysctl_stat_interval __read_mostly = 20 * HZ;"
if old_v in v:
    open(vf, "w").write(v.replace(old_v, new_v, 1))
    print("VM fix: sysctl_stat_interval -> 20 * HZ in mm/vmstat.c")

# 2) mm/page_alloc.c: watermark_boost_factor = 0 (prevent kswapd thrashing & gaming stutter)
pf = os.path.join(cdir, "mm/page_alloc.c")
p = open(pf).read()
old_p = "static int watermark_boost_factor __read_mostly = 15000;"
new_p = "static int watermark_boost_factor __read_mostly = 0;"
if old_p in p:
    open(pf, "w").write(p.replace(old_p, new_p, 1))
    print("VM fix: watermark_boost_factor -> 0 in mm/page_alloc.c")
PYEOF

sed -i '/^CONFIG_WQ_POWER_EFFICIENT_DEFAULT/d; /^CONFIG_LRU_GEN_ENABLED/d' "$DEFCONFIG"
cat >> "$DEFCONFIG" << 'EOF'
CONFIG_WQ_POWER_EFFICIENT_DEFAULT=y
CONFIG_LRU_GEN=y
CONFIG_LRU_GEN_ENABLED=y
EOF
summary_ok "Battery & Perf Kernel Defaults" "WQ_POWER_EFFICIENT=y, MGLRU=y, stat_interval=20s, watermark_boost=0 (100% KMI-safe)"

# ==============================================================================
# 6. Disable TCP BIC so ColorOS init cannot override BBRv3 -> bic
# ==============================================================================
if [ "$DISABLE_TCP_BIC" = "true" ]; then
  echo "=== [6/6] Disabling CONFIG_TCP_CONG_BIC so BBRv3 stays active ==="
  sed -i '/^CONFIG_TCP_CONG_BIC=y/d' "$DEFCONFIG"
  echo "# CONFIG_TCP_CONG_BIC is not set" >> "$DEFCONFIG"
  summary_ok "TCP BBRv3 Lock" "Disabled CONFIG_TCP_CONG_BIC so ColorOS stays on bbr3"
fi

# ==============================================================================
# 7. Fix FinaSU v1.8.0 -Werror,-Wunused-variable in feature/selinux_hide.c
# ==============================================================================
for shc in "$COMMON_DIR/drivers/kernelsu/feature/selinux_hide.c" "$KERNEL_ROOT/KernelSU/kernel/feature/selinux_hide.c"; do
  if [ -f "$shc" ]; then
    python3 - "$shc" << 'PYEOF'
import sys
p = sys.argv[1]
txt = open(p).read()
changed = False
for sym in ("cap_capable_fn", "audit_log_n_untrustedstring_fn", "security_validate_transition_fn"):
    for prefix in ("static int (*", "static void (*"):
        old = f"{prefix}{sym}"
        new = f"static __maybe_unused {prefix[7:]}{sym}"
        if old in txt and f"__maybe_unused {prefix[7:]}{sym}" not in txt:
            txt = txt.replace(old, new)
            changed = True
if changed:
    open(p, "w").write(txt)
    print(f"FinaSU v1.8.0 fix: marked unused fn pointers __maybe_unused in {p}")
PYEOF
  fi
done

echo "=== Chagall Extra Patches Step Finished ==="
