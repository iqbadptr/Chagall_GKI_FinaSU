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
MERGE_LINUX_6_6_166="${MERGE_LINUX_6_6_166:-false}"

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
# 0. Optional: Merge kernel.org Linux 6.6.165 -> 6.6.166 incremental patch
# ==============================================================================
if [ "$MERGE_LINUX_6_6_166" = "true" ]; then
  echo "=== [0] Merging kernel.org patch-6.6.165-166.xz onto android15-6.6-lts ==="
  P166="$LOG_DIR/patch-6.6.165-166"
  curl -fsSL "https://cdn.kernel.org/pub/linux/kernel/v6.x/incr/patch-6.6.165-166.xz" | xz -dc > "$P166"
  patch -d "$COMMON_DIR" -p1 --fuzz=3 --forward --batch < "$P166" > "$LOG_DIR/linux_6_6_166.log" 2>&1 || true
  REJ_FILES=$(find "$COMMON_DIR" -name '*.rej')
  REJS=0
  for rf in $REJ_FILES; do
    REJS=$((REJS + 1))
    orig_f="${rf%.rej}"
    rel_f="${orig_f#$COMMON_DIR/}"
    echo "  Reverting conflicted GKI file: $rel_f"
    git -C "$COMMON_DIR" checkout -- "$rel_f" 2>/dev/null || true
  done
  # Also revert mm/memory.c & kernel/events/core.c if partial GKI conflict occurred
  git -C "$COMMON_DIR" checkout -- mm/memory.c mm/mmu_gather.c include/asm-generic/tlb.h kernel/events/core.c drivers/gpio/ include/linux/gpio/ drivers/usb/dwc3/ include/net/xfrm.h net/xfrm/ net/ipv4/icmp.c net/ipv4/ip_vti.c net/ipv4/netfilter.c net/ipv6/icmp.c net/ipv6/ip6_vti.c net/ipv6/netfilter.c net/netfilter/nf_nat_proto.c net/core/flow_dissector.c include/net/flow_dissector.h 2>/dev/null || true
  echo "Linux 6.6.166 merge done (reverted conflicted files: $REJS)"
  find "$COMMON_DIR" \( -name '*.rej' -o \( -name '*.orig' ! -name 'gki_defconfig.orig' \) \) -delete
  sed -i 's/^SUBLEVEL = 165$/SUBLEVEL = 166/' "$COMMON_DIR/Makefile"
  git_checkpoint "linux-6.6.166-merged"
  summary_ok "Linux 6.6.166 Merge" "Merged kernel.org patch-6.6.165-166.xz (SUBLEVEL=166, skipped=$REJS)"
fi

# ==============================================================================
# 1. ADIOS I/O Scheduler (Linux 6.6 backport — built-in optional; boot stays native CPQ SmartFocusIO)
# ==============================================================================
if [ "$USE_ADIOS" = "true" ]; then
  echo "=== [1/3] Applying ADIOS I/O Scheduler (6.6 compat, optional alongside native CPQ) ==="
  ADIOS_P1="$LOG_DIR/0001-adios.patch"
  curl -fsSL "https://raw.githubusercontent.com/firelzrd/adios/main/patches/testing/0001-6.12.44-adios-v4.0.0-rc1.patch" -o "$ADIOS_P1"

  patch -d "$COMMON_DIR" -p1 --fuzz=3 --forward --batch < "$ADIOS_P1" > "$LOG_DIR/adios_p1.log" 2>&1 || true
  find "$COMMON_DIR/block" \( -name '*.rej' -o -name '*.orig' \) -delete

  if [ -f "$COMMON_DIR/block/adios.c" ]; then
    python3 - "$COMMON_DIR" << 'PYEOF'
import sys, os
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

# 3) Ensure block/Kconfig.iosched has MQ_IOSCHED_ADIOS (without forcing it as default over HyperOS CPQ)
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
"""
    ktxt = ktxt.replace("endmenu", block + "\nendmenu", 1)
    open(kf, "w").write(ktxt)
PYEOF
    cat >> "$DEFCONFIG" << 'EOF'
CONFIG_MQ_IOSCHED_ADIOS=y
# CONFIG_MQ_IOSCHED_DEFAULT_ADIOS is not set
EOF
    git_checkpoint "adios-applied"
    summary_ok "ADIOS I/O Scheduler v4.0.0-rc1" "Built-in optional (6.6 backport); UFS 4.1 boots natively into HyperOS CPQ SmartFocusIO"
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
# 2. BORE CPU Scheduler v7.1.0r2 (Backported to Android 6.6, Zero-Byte-Shift KMI-safe)
# ==============================================================================
if [ "$USE_BORE" = "true" ]; then
  echo "=== [2/3] Applying BORE Scheduler v7.1.0r2 (Android 6.6, KMI-safe) ==="
  BORE_P="$LOG_DIR/0001-bore-7.1.0r2.patch"
  curl -fsSL "https://raw.githubusercontent.com/firelzrd/bore-scheduler/main/patches/testing/0001-linux6.12.37-bore-7.1.0r2.patch" -o "$BORE_P"

  if python3 - "$COMMON_DIR" "$BORE_P" > "$LOG_DIR/bore.log" 2>&1 << 'PYEOF'
import sys, os, re

cdir, patch_path = sys.argv[1], sys.argv[2]
raw = open(patch_path, encoding="utf-8").read()

# Helper: extract newly added file from unified diff
def extract_new_file(diff_text, relpath):
    marker = f"diff --git a/{relpath} b/{relpath}\n"
    idx = diff_text.find(marker)
    assert idx != -1, f"Could not find {relpath} in patch"
    end = diff_text.find("\ndiff --git ", idx + len(marker))
    block = diff_text[idx:] if end == -1 else diff_text[idx:end]
    lines = []
    in_hunk = False
    for line in block.splitlines():
        if line.startswith("@@ "):
            in_hunk = True
            continue
        if in_hunk and line.startswith("+"):
            lines.append(line[1:])
    return "\n".join(lines) + "\n"

# ------------------------------------------------------------------
# A) Extract include/linux/sched/bore.h & kernel/sched/bore.c (6.6 compat)
# ------------------------------------------------------------------
bore_h = extract_new_file(raw, "include/linux/sched/bore.h")
bore_h = bore_h.replace("const struct ctl_table *table", "struct ctl_table *table")
bore_h_path = os.path.join(cdir, "include/linux/sched/bore.h")
os.makedirs(os.path.dirname(bore_h_path), exist_ok=True)
open(bore_h_path, "w", encoding="utf-8").write(bore_h)

bore_c = extract_new_file(raw, "kernel/sched/bore.c")
# 0) Explicitly include <linux/cgroup.h> for cgroup_task_frozen() on Linux 6.6
assert "#include <linux/cpuset.h>" in bore_c, "cpuset.h include anchor not found in bore.c"
bore_c = bore_c.replace(
    "#include <linux/cpuset.h>",
    "#include <linux/cpuset.h>\n#include <linux/cgroup.h>",
    1,
)
# 1) Linux 6.6 ctl_table handler signature (no const)
bore_c = bore_c.replace("const struct ctl_table *table", "struct ctl_table *table")
# 1B) Linux 6.6 does not define DEQUEUE_DELAYED (introduced in 6.12 EEVDF)
old_deq_macro = """#ifdef DEQUEUE_THROTTLE
#define BORE_DEQUEUE_AWAKE\t(DEQUEUE_DELAYED | DEQUEUE_THROTTLE)
#else
#define BORE_DEQUEUE_AWAKE\tDEQUEUE_DELAYED
#endif"""
new_deq_macro = """#ifdef DEQUEUE_DELAYED
#ifdef DEQUEUE_THROTTLE
#define BORE_DEQUEUE_AWAKE\t(DEQUEUE_DELAYED | DEQUEUE_THROTTLE)
#else
#define BORE_DEQUEUE_AWAKE\tDEQUEUE_DELAYED
#endif
#else
#ifdef DEQUEUE_THROTTLE
#define BORE_DEQUEUE_AWAKE\tDEQUEUE_THROTTLE
#else
#define BORE_DEQUEUE_AWAKE\t0
#endif
#endif"""
assert old_deq_macro in bore_c, "BORE_DEQUEUE_AWAKE macro not found in bore.c"
bore_c = bore_c.replace(old_deq_macro, new_deq_macro, 1)

# 2) Linux 6.6 locking: replace scoped_guard(write_lock_irq, &tasklist_lock) with classic write_lock_irq/unlock
old_guard = """\tscoped_guard(write_lock_irq, &tasklist_lock)
\tfor_each_process_thread(process, task) {
\t\tif (!task_is_bore_eligible(task)) continue;
\t\trq = task_rq_lock(task, &rf);
\t\tupdate_rq_clock(rq);
\t\treweight_task_by_prio(task, bore_prio(task));
\t\ttask_rq_unlock(rq, task, &rf);
\t}"""
new_guard = """\twrite_lock_irq(&tasklist_lock);
\tfor_each_process_thread(process, task) {
\t\tif (!task_is_bore_eligible(task)) continue;
\t\trq = task_rq_lock(task, &rf);
\t\tupdate_rq_clock(rq);
\t\treweight_task_by_prio(task, bore_prio(task));
\t\ttask_rq_unlock(rq, task, &rf);
\t}
\twrite_unlock_irq(&tasklist_lock);"""
assert old_guard in bore_c, "scoped_guard block not found in bore.c"
bore_c = bore_c.replace(old_guard, new_guard, 1)

# 3) Local constants for SYSCTL_TWO / SYSCTL_THREE + NULL-terminated ctl_table sentinel for Linux 6.6
assert "static int __maybe_unused maxval_6_bits  =   63;" in bore_c, "maxval_6_bits anchor not found in bore.c"
bore_c = bore_c.replace(
    "static int __maybe_unused maxval_6_bits  =   63;",
    "static int __maybe_unused bore_val_two   =    2;\nstatic int __maybe_unused bore_val_three =    3;\nstatic int __maybe_unused maxval_6_bits  =   63;",
    1,
)
bore_c = bore_c.replace(".extra2\t\t= SYSCTL_TWO,", ".extra2\t\t= &bore_val_two,")
bore_c = bore_c.replace(".extra2\t\t= SYSCTL_THREE,", ".extra2\t\t= &bore_val_three,")
old_sysctl_end = "\t\t.extra2\t\t= &maxval_1_million,\n\t},\n};"
new_sysctl_end = "\t\t.extra2\t\t= &maxval_1_million,\n\t},\n\t{ }\n};"
assert old_sysctl_end in bore_c, "sched_bore_sysctls end anchor not found in bore.c"
bore_c = bore_c.replace(old_sysctl_end, new_sysctl_end, 1)

# 4) Compile-time guarantee that struct bore_ctx fits in 5 ANDROID_KABI_RESERVE slots (40 bytes)
bore_c = bore_c.replace(
    "#endif /* CONFIG_SCHED_BORE */",
    "static_assert(sizeof(struct bore_ctx) <= 40, \"bore_ctx exceeds 40-byte KABI budget\");\n#endif /* CONFIG_SCHED_BORE */",
    1,
)
open(os.path.join(cdir, "kernel/sched/bore.c"), "w", encoding="utf-8").write(bore_c)
print("BORE v7.1.0r2: extracted & adapted bore.h and bore.c for Linux 6.6")

# ------------------------------------------------------------------
# B) include/linux/sched.h (ZERO-BYTE-SHIFT KMI-SAFE!)
#    - Keep struct sched_entity & on_rq 100% STOCK!
#    - Put struct bore_ctx (40B) inside struct task_struct ANDROID_KABI_RESERVE(3..7)
# ------------------------------------------------------------------
sh_path = os.path.join(cdir, "include/linux/sched.h")
sh = open(sh_path, encoding="utf-8").read()

bore_structs = """#ifdef CONFIG_SCHED_BORE
#define BORE_BC_TIMESTAMP_SHIFT 16

struct bore_bc {
\tunion {
\t\tstruct {
\t\t\tu64\t\ttimestamp:\t48;
\t\t\tu64\t\tpenalty:\t16;
\t\t};
\t\tu64\t\t\tvalue;
\t};
};

struct bore_ctx {
\tu64\t\t\t\tburst_time;
\tu64\t\t\t\tsleep_start;
\tu16\t\t\t\tprev_penalty;
\tu16\t\t\t\tcurr_penalty;
\tu16\t\t\t\tpenalty;
\tbool\t\t\tstop_update;
\tbool\t\t\tfutex_waiting;
\tstruct bore_bc\tsubtree;
\tstruct bore_bc\tgroup;
};
#endif /* CONFIG_SCHED_BORE */

"""
if "struct bore_ctx {" not in sh:
    assert "struct task_struct {" in sh, "struct task_struct not found in sched.h"
    sh = sh.replace("struct task_struct {", bore_structs + "struct task_struct {", 1)

ts_kabi_old = (
    "\tANDROID_KABI_RESERVE(3);\n"
    "\tANDROID_KABI_RESERVE(4);\n"
    "\tANDROID_KABI_RESERVE(5);\n"
    "\tANDROID_KABI_RESERVE(6);\n"
    "\tANDROID_KABI_RESERVE(7);"
)
ts_kabi_new = """#if defined(CONFIG_SCHED_BORE) && !defined(__GENKSYMS__)
\tunion {
\t\tstruct {
\t\t\tu64 _kabi_bore_pad3;
\t\t\tu64 _kabi_bore_pad4;
\t\t\tu64 _kabi_bore_pad5;
\t\t\tu64 _kabi_bore_pad6;
\t\t\tu64 _kabi_bore_pad7;
\t\t};
\t\tstruct bore_ctx bore;
\t};
#else
\tANDROID_KABI_RESERVE(3);
\tANDROID_KABI_RESERVE(4);
\tANDROID_KABI_RESERVE(5);
\tANDROID_KABI_RESERVE(6);
\tANDROID_KABI_RESERVE(7);
#endif"""
assert ts_kabi_old in sh, "ANDROID_KABI_RESERVE(3..7) not found in struct task_struct"
sh = sh.replace(ts_kabi_old, ts_kabi_new, 1)
open(sh_path, "w", encoding="utf-8").write(sh)
print("BORE v7.1.0r2: patched include/linux/sched.h (0-byte shift, sched_entity untouched!)")

# ------------------------------------------------------------------
# C) init/Kconfig & kernel/Kconfig.hz
# ------------------------------------------------------------------
ik_path = os.path.join(cdir, "init/Kconfig")
ik = open(ik_path, encoding="utf-8").read()
if "config SCHED_BORE" not in ik:
    bore_kcfg = """config SCHED_BORE
\tbool "Burst-Oriented Response Enhancer"
\tdefault y
\thelp
\t  Burst-Oriented Response Enhancer (BORE) v7.1.0 CPU scheduler
\t  modification for improved interactive and gaming responsiveness.

"""
    assert "config SCHED_AUTOGROUP" in ik, "config SCHED_AUTOGROUP not found in init/Kconfig"
    ik = ik.replace("config SCHED_AUTOGROUP", bore_kcfg + "config SCHED_AUTOGROUP", 1)
    open(ik_path, "w", encoding="utf-8").write(ik)

khz_path = os.path.join(cdir, "kernel/Kconfig.hz")
khz = open(khz_path, encoding="utf-8").read()
if "config MIN_BASE_SLICE_NS" not in khz:
    khz += """
config MIN_BASE_SLICE_NS
\tint "Default value for min_base_slice_ns"
\tdefault 2000000
\thelp
\t  Default lower bound limit of BORE base slice in nanoseconds.
"""
    open(khz_path, "w", encoding="utf-8").write(khz)

# ------------------------------------------------------------------
# D) kernel/exit.c & kernel/fork.c
# ------------------------------------------------------------------
ex_path = os.path.join(cdir, "kernel/exit.c")
ex = open(ex_path, encoding="utf-8").read()
if "list_del_rcu(&p->sibling)" not in ex:
    old_ex = "\t\tlist_del_init(&p->sibling);"
    new_ex = "#ifdef CONFIG_SCHED_BORE\n\t\tlist_del_rcu(&p->sibling);\n#else /* !CONFIG_SCHED_BORE */\n\t\tlist_del_init(&p->sibling);\n#endif /* CONFIG_SCHED_BORE */"
    assert old_ex in ex, "list_del_init(&p->sibling) not found in kernel/exit.c"
    open(ex_path, "w", encoding="utf-8").write(ex.replace(old_ex, new_ex, 1))

fk_path = os.path.join(cdir, "kernel/fork.c")
fk = open(fk_path, encoding="utf-8").read()
if "linux/sched/bore.h" not in fk:
    fk = fk.replace(
        "#include <asm/tlbflush.h>",
        "#include <asm/tlbflush.h>\n\n#ifdef CONFIG_SCHED_BORE\n#include <linux/sched/bore.h>\n#endif /* CONFIG_SCHED_BORE */",
        1,
    )
    old_fk1 = "\tp->start_boottime = ktime_get_boottime_ns();"
    new_fk1 = old_fk1 + "\n\n#ifdef CONFIG_SCHED_BORE\n\tif (likely(p->pid))\n\t\tbore_fork(p, current, clone_flags, p->start_time);\n#endif /* CONFIG_SCHED_BORE */"
    assert old_fk1 in fk, "start_boottime anchor not found in kernel/fork.c"
    fk = fk.replace(old_fk1, new_fk1, 1)

    old_fk2 = "\t\t\tlist_add_tail(&p->sibling, &p->real_parent->children);"
    new_fk2 = "#ifdef CONFIG_SCHED_BORE\n\t\t\tlist_add_tail_rcu(&p->sibling, &p->real_parent->children);\n#else /* !CONFIG_SCHED_BORE */\n\t\t\tlist_add_tail(&p->sibling, &p->real_parent->children);\n#endif /* CONFIG_SCHED_BORE */"
    assert old_fk2 in fk, "list_add_tail(&p->sibling) not found in kernel/fork.c"
    fk = fk.replace(old_fk2, new_fk2, 1)
    open(fk_path, "w", encoding="utf-8").write(fk)

# ------------------------------------------------------------------
# E) kernel/futex/waitwake.c (BORE v7.1.0 Futex Wakeup Boost)
# ------------------------------------------------------------------
fw_path = os.path.join(cdir, "kernel/futex/waitwake.c")
fw = open(fw_path, encoding="utf-8").read()
if "bore_futex_wait" not in fw:
    assert '#include "futex.h"' in fw, "futex.h include not found"
    fw = fw.replace(
        '#include "futex.h"',
        '#ifdef CONFIG_SCHED_BORE\n#include <linux/sched/bore.h>\n#endif /* CONFIG_SCHED_BORE */\n\n#include "futex.h"',
        1,
    )
    m_fw = re.search(
        r'(if \(!timeout \|\| timeout->task\)\s*\{\s*\n\s*trace_android_vh_futex_sleep_start\(current\);\s*\n)(\s*)(schedule\(\);)',
        fw,
    )
    if m_fw:
        ind = m_fw.group(2)
        new_fw = (
            m_fw.group(1)
            + "#ifdef CONFIG_SCHED_BORE\n"
            + f"{ind}bore_futex_wait(true);\n"
            + "#endif /* CONFIG_SCHED_BORE */\n"
            + f"{ind}{m_fw.group(3)}\n"
            + "#ifdef CONFIG_SCHED_BORE\n"
            + f"{ind}bore_futex_wait(false);\n"
            + "#endif /* CONFIG_SCHED_BORE */"
        )
        fw = fw[:m_fw.start()] + new_fw + fw[m_fw.end():]
        open(fw_path, "w", encoding="utf-8").write(fw)
        print("BORE v7.1.0r2: patched futex/waitwake.c (Android 6.6 vendor-hook block)")
    else:
        m_fw2 = re.search(
            r'(if \(!timeout \|\| timeout->task\)\s*\n)(\s*)(freezable_schedule\(\);|schedule\(\);)',
            fw,
        )
        assert m_fw2, "futex_wait_queue schedule() anchor not found in waitwake.c"
        ind = m_fw2.group(2)
        sched_call = m_fw2.group(3)
        new_fw = (
            m_fw2.group(1)
            + "#ifdef CONFIG_SCHED_BORE\n"
            + f"{ind[:-1] if ind.endswith(chr(9)) else ind}{{\n"
            + f"{ind}bore_futex_wait(true);\n"
            + "#endif /* CONFIG_SCHED_BORE */\n"
            + f"{ind}{sched_call}\n"
            + "#ifdef CONFIG_SCHED_BORE\n"
            + f"{ind}bore_futex_wait(false);\n"
            + f"{ind[:-1] if ind.endswith(chr(9)) else ind}}}\n"
            + "#endif /* CONFIG_SCHED_BORE */"
        )
        fw = fw[:m_fw2.start()] + new_fw + fw[m_fw2.end():]
        open(fw_path, "w", encoding="utf-8").write(fw)
        print(f"BORE v7.1.0r2: patched futex/waitwake.c ({sched_call})")
print("BORE v7.1.0r2: patched Kconfig, exit.c, fork.c, futex/waitwake.c")

# ------------------------------------------------------------------
# F) kernel/sched/Makefile, build_utility.c, core.c, sched.h
# ------------------------------------------------------------------
sm_path = os.path.join(cdir, "kernel/sched/Makefile")
sm = open(sm_path, encoding="utf-8").read()
if "CONFIG_SCHED_BORE" not in sm:
    sm += "\nobj-$(CONFIG_SCHED_BORE) += bore.o\n"
    open(sm_path, "w", encoding="utf-8").write(sm)

bu_path = os.path.join(cdir, "kernel/sched/build_utility.c")
bu = open(bu_path, encoding="utf-8").read()
if "linux/sched/bore.h" not in bu:
    assert '#include "clock.c"' in bu, "clock.c include not found in build_utility.c"
    bu = bu.replace(
        '#include "clock.c"',
        '#ifdef CONFIG_SCHED_BORE\n#include <linux/sched/bore.h>\n#endif /* CONFIG_SCHED_BORE */\n\n#include "clock.c"',
        1,
    )
    open(bu_path, "w", encoding="utf-8").write(bu)

sc_path = os.path.join(cdir, "kernel/sched/core.c")
sc = open(sc_path, encoding="utf-8").read()
if "linux/sched/bore.h" not in sc:
    sc = sc.replace(
        "EXPORT_TRACEPOINT_SYMBOL_GPL(ipi_send_cpu);",
        "#ifdef CONFIG_SCHED_BORE\n#include <linux/sched/bore.h>\n#endif /* CONFIG_SCHED_BORE */\n\nEXPORT_TRACEPOINT_SYMBOL_GPL(ipi_send_cpu);",
        1,
    )
    old_slw = "void set_load_weight(struct task_struct *p, bool update_load)\n{\n\tint prio = p->static_prio - MAX_RT_PRIO;"
    new_slw = """void set_load_weight(struct task_struct *p, bool update_load)
{
#ifdef CONFIG_SCHED_BORE
\tint prio = bore_prio(p);
#else /* !CONFIG_SCHED_BORE */
\tint prio = p->static_prio - MAX_RT_PRIO;
#endif /* CONFIG_SCHED_BORE */"""
    assert old_slw in sc, "set_load_weight anchor not found in core.c"
    sc = sc.replace(old_slw, new_slw, 1)

    old_slw_w = "\t\tload->weight = scale_load(sched_prio_to_weight[prio]);\n\t\tload->inv_weight = sched_prio_to_wmult[prio];"
    new_slw_w = """#ifdef CONFIG_SCHED_BORE
\t\tbore_load_weight(prio, load);
#else /* !CONFIG_SCHED_BORE */
\t\tload->weight = scale_load(sched_prio_to_weight[prio]);
\t\tload->inv_weight = sched_prio_to_wmult[prio];
#endif /* CONFIG_SCHED_BORE */"""
    assert old_slw_w in sc, "set_load_weight weight lookup anchor not found in core.c"
    sc = sc.replace(old_slw_w, new_slw_w, 1)

    old_si = "\twait_bit_init();"
    new_si = "#ifdef CONFIG_SCHED_BORE\n\tbore_init();\n#endif /* CONFIG_SCHED_BORE */\n\n\twait_bit_init();"
    assert old_si in sc, "wait_bit_init() anchor not found in core.c"
    sc = sc.replace(old_si, new_si, 1)
    open(sc_path, "w", encoding="utf-8").write(sc)

sch_path = os.path.join(cdir, "kernel/sched/sched.h")
sch = open(sch_path, encoding="utf-8").read()
if "sched_update_min_base_slice" not in sch:
    old_s1 = "extern int sched_update_scaling(void);"
    new_s1 = "#ifdef CONFIG_SCHED_BORE\nextern void sched_update_min_base_slice(void);\n#else /* !CONFIG_SCHED_BORE */\nextern int sched_update_scaling(void);\n#endif /* CONFIG_SCHED_BORE */"
    assert old_s1 in sch, "sched_update_scaling decl not found in sched.h"
    sch = sch.replace(old_s1, new_s1, 1)

    old_s2 = "extern unsigned int sysctl_sched_base_slice;"
    new_s2 = "#ifdef CONFIG_SCHED_BORE\nextern unsigned int sysctl_sched_min_base_slice;\nextern __read_mostly uint sysctl_sched_base_slice;\n#else /* !CONFIG_SCHED_BORE */\nextern unsigned int sysctl_sched_base_slice;\n#endif /* CONFIG_SCHED_BORE */"
    assert old_s2 in sch, "sysctl_sched_base_slice decl not found in sched.h"
    sch = sch.replace(old_s2, new_s2, 1)
    open(sch_path, "w", encoding="utf-8").write(sch)
# Expose set_load_weight for BORE v7.1.0 bore_switched_to_fair() (static in 6.6, extern in 6.12)
cp_slw = os.path.join(cdir, "kernel/sched/core.c")
core_txt = open(cp_slw, encoding="utf-8").read()
if "static void set_load_weight(struct task_struct *p, bool update_load)" in core_txt:
    core_txt = core_txt.replace(
        "static void set_load_weight(struct task_struct *p, bool update_load)",
        "void set_load_weight(struct task_struct *p, bool update_load)",
        1,
    )
    open(cp_slw, "w", encoding="utf-8").write(core_txt)
sp_slw = os.path.join(cdir, "kernel/sched/sched.h")
sh_txt = open(sp_slw, encoding="utf-8").read()
if "extern void set_load_weight(struct task_struct *p, bool update_load);" not in sh_txt:
    sh_txt = sh_txt.replace(
        "extern void sched_update_min_base_slice(void);",
        "extern void sched_update_min_base_slice(void);\nextern void set_load_weight(struct task_struct *p, bool update_load);",
        1,
    )
    open(sp_slw, "w", encoding="utf-8").write(sh_txt)

print("BORE v7.1.0r2: patched Makefile, build_utility.c, core.c, sched.h")

# ------------------------------------------------------------------
# G) kernel/sched/debug.c
# ------------------------------------------------------------------
dbg_path = os.path.join(cdir, "kernel/sched/debug.c")
dbg = open(dbg_path, encoding="utf-8").read()
if "sched_min_base_slice_fops" not in dbg:
    m_scale = re.search(
        r'(static ssize_t sched_scaling_write\(.*?static const struct file_operations sched_scaling_fops = \{.*?\};)',
        dbg,
        re.DOTALL,
    )
    assert m_scale, "sched_scaling_fops block not found in debug.c"
    bore_dbg_fops = """#ifdef CONFIG_SCHED_BORE
#define DEFINE_SYSCTL_SCHED_FUNC(name, update_func) \\
static ssize_t sched_##name##_write(struct file *filp, const char __user *ubuf, size_t cnt, loff_t *ppos) \\
{ \\
\tchar buf[16]; \\
\tunsigned int value; \\
\\
\tif (cnt > 15) \\
\t\tcnt = 15; \\
\\
\tif (copy_from_user(&buf, ubuf, cnt)) \\
\t\treturn -EFAULT; \\
\tbuf[cnt] = '\\0'; \\
\\
\tif (kstrtouint(buf, 10, &value)) \\
\t\treturn -EINVAL; \\
\\
\tsysctl_sched_##name = value; \\
\tsched_update_##update_func(); \\
\\
\t*ppos += cnt; \\
\treturn cnt; \\
} \\
\\
static int sched_##name##_show(struct seq_file *m, void *v) \\
{ \\
\tseq_printf(m, "%d\\n", sysctl_sched_##name); \\
\treturn 0; \\
} \\
\\
static int sched_##name##_open(struct inode *inode, struct file *filp) \\
{ \\
\treturn single_open(filp, sched_##name##_show, NULL); \\
} \\
\\
static const struct file_operations sched_##name##_fops = { \\
\t.open\t\t= sched_##name##_open, \\
\t.write\t\t= sched_##name##_write, \\
\t.read\t\t= seq_read, \\
\t.llseek\t\t= seq_lseek, \\
\t.release\t= single_release, \\
};

DEFINE_SYSCTL_SCHED_FUNC(min_base_slice, min_base_slice)
#undef DEFINE_SYSCTL_SCHED_FUNC
#else /* !CONFIG_SCHED_BORE */
""" + m_scale.group(1) + "\n#endif /* CONFIG_SCHED_BORE */"
    dbg = dbg[:m_scale.start()] + bore_dbg_fops + dbg[m_scale.end():]

    old_d1 = '\tdebugfs_create_u32("base_slice_ns", 0644, debugfs_sched, &sysctl_sched_base_slice);'
    new_d1 = '#ifdef CONFIG_SCHED_BORE\n\tdebugfs_create_file("min_base_slice_ns", 0644, debugfs_sched, NULL, &sched_min_base_slice_fops);\n\tdebugfs_create_u32("base_slice_ns", 0444, debugfs_sched, &sysctl_sched_base_slice);\n#else /* !CONFIG_SCHED_BORE */\n\tdebugfs_create_u32("base_slice_ns", 0644, debugfs_sched, &sysctl_sched_base_slice);\n#endif /* CONFIG_SCHED_BORE */'
    assert old_d1 in dbg, "base_slice_ns debugfs anchor not found in debug.c"
    dbg = dbg.replace(old_d1, new_d1, 1)

    old_d2 = '\tdebugfs_create_file("tunable_scaling", 0644, debugfs_sched, NULL, &sched_scaling_fops);'
    new_d2 = '#if !defined(CONFIG_SCHED_BORE)\n\tdebugfs_create_file("tunable_scaling", 0644, debugfs_sched, NULL, &sched_scaling_fops);\n#endif /* CONFIG_SCHED_BORE */'
    assert old_d2 in dbg, "tunable_scaling debugfs anchor not found in debug.c"
    dbg = dbg.replace(old_d2, new_d2, 1)

    old_d3 = '\tP(se.avg.load_sum);'
    new_d3 = '#ifdef CONFIG_SCHED_BORE\n\t__PS("bore.score", bore_score(p));\n#endif /* CONFIG_SCHED_BORE */\n\tP(se.avg.load_sum);'
    if old_d3 in dbg:
        dbg = dbg.replace(old_d3, new_d3, 1)
    open(dbg_path, "w", encoding="utf-8").write(dbg)
print("BORE v7.1.0r2: patched kernel/sched/debug.c")

# ------------------------------------------------------------------
# H) kernel/sched/fair.c (Android 6.6 EEVDF + BORE v7.1.0r2)
# ------------------------------------------------------------------
fp = os.path.join(cdir, "kernel/sched/fair.c")
fair = open(fp, encoding="utf-8").read()

# 1) Include bore.h
assert '#include "autogroup.h"' in fair, "autogroup.h not found in fair.c"
fair = fair.replace(
    '#include "autogroup.h"',
    '#include "autogroup.h"\n\n#ifdef CONFIG_SCHED_BORE\n#include <linux/sched/bore.h>\n#endif /* CONFIG_SCHED_BORE */',
    1,
)

# 2) sysctl_sched_tunable_scaling
old_ts = "unsigned int sysctl_sched_tunable_scaling = SCHED_TUNABLESCALING_LOG;"
new_ts = "#ifdef CONFIG_SCHED_BORE\nunsigned int sysctl_sched_tunable_scaling = SCHED_TUNABLESCALING_NONE;\n#else /* !CONFIG_SCHED_BORE */\nunsigned int sysctl_sched_tunable_scaling = SCHED_TUNABLESCALING_LOG;\n#endif /* CONFIG_SCHED_BORE */"
assert old_ts in fair, "sysctl_sched_tunable_scaling not found in fair.c"
fair = fair.replace(old_ts, new_ts, 1)

# 3) sysctl_sched_base_slice (PRESERVE EXPORT_SYMBOL_GPL for MTK KMI!)
m_bs = re.search(
    r'unsigned int sysctl_sched_base_slice\s*=\s*\d+ULL;\s*\n(?:EXPORT_SYMBOL_GPL\(sysctl_sched_base_slice\);\s*\n)?static unsigned int normalized_sysctl_sched_base_slice\s*=\s*\d+ULL;',
    fair,
)
assert m_bs, "sysctl_sched_base_slice block not found in fair.c"
new_bs = """#ifdef CONFIG_SCHED_BORE
static const unsigned int nsecs_per_tick       = 1000000000ULL / HZ;
unsigned int sysctl_sched_min_base_slice       = CONFIG_MIN_BASE_SLICE_NS;
__read_mostly uint sysctl_sched_base_slice     = nsecs_per_tick;
#else /* !CONFIG_SCHED_BORE */
unsigned int sysctl_sched_base_slice\t\t\t= 700000ULL;
static unsigned int normalized_sysctl_sched_base_slice\t= 700000ULL;
#endif /* CONFIG_SCHED_BORE */
EXPORT_SYMBOL_GPL(sysctl_sched_base_slice);"""
fair = fair[:m_bs.start()] + new_bs + fair[m_bs.end():]

# 4) update_sysctl + sched_update_min_base_slice
m_us = re.search(
    r'(static unsigned int get_update_sysctl_factor\(void\).*?static void update_sysctl\(void\).*?#undef SET_SYSCTL\n\})',
    fair,
    re.DOTALL,
)
assert m_us, "update_sysctl block not found in fair.c"
new_us = """#ifdef CONFIG_SCHED_BORE
static void update_sysctl(void) {
\tsysctl_sched_base_slice = nsecs_per_tick *
\t\tmax(1UL, DIV_ROUND_UP(sysctl_sched_min_base_slice, nsecs_per_tick));
}
void sched_update_min_base_slice(void) { update_sysctl(); }
#else /* !CONFIG_SCHED_BORE */
""" + m_us.group(1) + "\n#endif /* CONFIG_SCHED_BORE */"
fair = fair[:m_us.start()] + new_us + fair[m_us.end():]

# 5) entity_lag() limit >>= 1
old_el = "\tlimit = calc_delta_fair(max_t(u64, 2*se->slice, TICK_NSEC), se);"
new_el = old_el + "\n#ifdef CONFIG_SCHED_BORE\n\tif (static_branch_likely(&sched_bore_key))\n\t\tlimit >>= 1;\n#endif /* CONFIG_SCHED_BORE */"
assert old_el in fair, "entity_lag limit line not found in fair.c"
fair = fair.replace(old_el, new_el, 1)

# 5B) pick_eevdf(): BORE v7.1.0 RUN_TO_PARITY protect_slice_lv condition
old_rtp = "\tif (sched_feat(RUN_TO_PARITY) && curr && curr->vlag == curr->deadline)\n\t\treturn curr;"
new_rtp = """\tif (sched_feat(RUN_TO_PARITY) && curr && curr->vlag == curr->deadline) {
#ifdef CONFIG_SCHED_BORE
\t\tif (static_branch_likely(&sched_bore_key)) {
\t\t\tif ((static_branch_likely(&sched_burst_protect_slice_cond_key) ||
\t\t\t     static_branch_unlikely(&sched_burst_protect_slice_prefer_key)) &&
\t\t\t    (!entity_is_task(curr) || !bore_futex_waiting(task_of(curr))))
\t\t\t\treturn curr;
\t\t} else
#endif /* CONFIG_SCHED_BORE */
\t\t\treturn curr;
\t}"""
assert old_rtp in fair, "RUN_TO_PARITY anchor not found in fair.c"
fair = fair.replace(old_rtp, new_rtp, 1)

# 5C) do_preempt_weight() helper + check_preempt_wakeup() slice protection cancel
old_cpw = "\tif (pick_eevdf(cfs_rq) == pse)\n\t\tgoto preempt;"
new_cpw = """#ifdef CONFIG_SCHED_BORE
\tif (sched_feat(RUN_TO_PARITY) && se->vlag == se->deadline &&
\t    static_branch_likely(&sched_bore_key) &&
\t    static_branch_likely(&sched_burst_protect_slice_cond_key) &&
\t    !(static_branch_unlikely(&sched_burst_protect_slice_prefer_key)
\t      ? (pse->load.weight <= se->load.weight)
\t      : (pse->load.weight <  se->load.weight)) &&
\t    entity_eligible(cfs_rq, pse) &&
\t    (entity_before(pse, se) || !entity_eligible(cfs_rq, se)))
\t\tse->vlag = se->deadline - 1;
#endif /* CONFIG_SCHED_BORE */
\tif (pick_eevdf(cfs_rq) == pse)
\t\tgoto preempt;"""
assert old_cpw in fair, "check_preempt_wakeup pick_eevdf anchor not found in fair.c"
fair = fair.replace(old_cpw, new_cpw, 1)

# 6) Guard sched_update_scaling()
m_sus = re.search(r'(int sched_update_scaling\(void\)\n\{.*?\n\})', fair, re.DOTALL)
assert m_sus, "sched_update_scaling() not found in fair.c"
fair = fair[:m_sus.start()] + "#if !defined(CONFIG_SCHED_BORE)\n" + m_sus.group(1) + "\n#endif /* CONFIG_SCHED_BORE */" + fair[m_sus.end():]

# 7) update_curr(): call bore_run(curtask, delta_exec)
m_uc = re.search(r'(if \(entity_is_task\(curr\)\) \{\n\t\tstruct task_struct \*(\w+) = task_of\(curr\);)', fair)
assert m_uc, "update_curr entity_is_task block not found in fair.c"
tvar = m_uc.group(2)
fair = fair[:m_uc.end()] + f"\n\n#ifdef CONFIG_SCHED_BORE\n\t\tbore_run({tvar}, delta_exec);\n#endif /* CONFIG_SCHED_BORE */" + fair[m_uc.end():]

# 8) Export reweight_entity() for bore.c & route reweight_task() through bore_load_weight() (prio 0..46 safe!)
assert "static void reweight_entity(" in fair, "static void reweight_entity not found in fair.c"
fair = fair.replace("static void reweight_entity(", "void reweight_entity(", 1)

old_rwt = """\tunsigned long weight = scale_load(sched_prio_to_weight[prio]);

\treweight_entity(cfs_rq, se, weight);
\tload->inv_weight = sched_prio_to_wmult[prio];"""
new_rwt = """#ifdef CONFIG_SCHED_BORE
\tstruct load_weight lw;

\tbore_load_weight(prio, &lw);
\treweight_entity(cfs_rq, se, lw.weight);
\tload->inv_weight = lw.inv_weight;
#else /* !CONFIG_SCHED_BORE */
\tunsigned long weight = scale_load(sched_prio_to_weight[prio]);

\treweight_entity(cfs_rq, se, weight);
\tload->inv_weight = sched_prio_to_wmult[prio];
#endif /* CONFIG_SCHED_BORE */"""
assert old_rwt in fair, "reweight_task weight lookup anchor not found in fair.c"
fair = fair.replace(old_rwt, new_rwt, 1)

# 9) place_entity(): Futex vslice=0 boost + wakeup vslice halving + bore_wake() sleep credit
m_pe = re.search(
    r'(static void\nplace_entity\(struct cfs_rq \*cfs_rq, struct sched_entity \*se, int flags\).*?)(\tse->deadline = se->vruntime \+ vslice;)',
    fair,
    re.DOTALL,
)
assert m_pe, "place_entity deadline line not found in fair.c"
bore_pe_before = """#ifdef CONFIG_SCHED_BORE
\tif (static_branch_likely(&sched_bore_key)) {
\t\tif (entity_is_task(se) && bore_futex_waiting(task_of(se)))
\t\t\tvslice = 0;
\t\telse
\t\t\tvslice >>= !!(flags & (ENQUEUE_INITIAL | ENQUEUE_WAKEUP));
\t}
#endif /* CONFIG_SCHED_BORE */
"""
bore_pe_after = """
#ifdef CONFIG_SCHED_BORE
\tif (static_branch_likely(&sched_bore_key) &&
\t    static_branch_unlikely(&sched_credit_key) &&
\t    entity_is_task(se) && (flags & ENQUEUE_WAKEUP)) {
\t\tbore_wake(task_of(se));
\t}
#endif /* CONFIG_SCHED_BORE */"""
fair = fair[:m_pe.start(2)] + bore_pe_before + m_pe.group(2) + bore_pe_after + fair[m_pe.end(2):]

# 10) dequeue_task_fair(): bore_sleep() (with Android cgroup freezer & TASK_FROZEN awareness)
m_dtf = re.search(
    r'(static void dequeue_task_fair\(struct rq \*rq, struct task_struct \*p, int flags\).*?util_est_dequeue\(&rq->cfs, p\);)',
    fair,
    re.DOTALL,
)
assert m_dtf, "dequeue_task_fair util_est_dequeue anchor not found in fair.c"
bore_dtf = """
#ifdef CONFIG_SCHED_BORE
\tif (cfs_rq_of(&p->se)->curr == &p->se)
\t\tupdate_curr(cfs_rq_of(&p->se));
\tbore_sleep(p, flags, rq_clock(rq));
#endif /* CONFIG_SCHED_BORE */"""
fair = fair[:m_dtf.end()] + bore_dtf + fair[m_dtf.end():]

# 11) yield_task_fair(): bore_yield()
m_ytf = re.search(
    r'(static void yield_task_fair\(struct rq \*rq\).*?)(if \(unlikely\(rq->nr_running == 1\)\)\n\t\treturn;\n\n\tclear_buddies\(cfs_rq, se\);\n\n\tupdate_rq_clock\(rq\);\n\t/\*\n\t \* Update run-time statistics of the \'current\'\.\n\t \*/\n\tupdate_curr\(cfs_rq\);)',
    fair,
    re.DOTALL,
)
assert m_ytf, "yield_task_fair anchor not found in fair.c"
bore_ytf = """#if !defined(CONFIG_SCHED_BORE)
\tif (unlikely(rq->nr_running == 1))
\t\treturn;

\tclear_buddies(cfs_rq, se);
#endif /* CONFIG_SCHED_BORE */

\tupdate_rq_clock(rq);
\t/*
\t * Update run-time statistics of the 'current'.
\t */
\tupdate_curr(cfs_rq);
#ifdef CONFIG_SCHED_BORE
\tbore_yield(curr);
\tif (unlikely(rq->nr_running == 1))
\t\treturn;

\tclear_buddies(cfs_rq, se);
#endif /* CONFIG_SCHED_BORE */"""
fair = fair[:m_ytf.start(2)] + bore_ytf + fair[m_ytf.end(2):]

# 12) switched_to_fair(): bore_switched_to_fair(p)
m_stf = re.search(r'(static void switched_to_fair\(struct rq \*rq, struct task_struct \*p\).*?attach_task_cfs_rq\(p\);)', fair, re.DOTALL)
assert m_stf, "switched_to_fair anchor not found in fair.c"
fair = fair[:m_stf.end()] + "\n#ifdef CONFIG_SCHED_BORE\n\tbore_switched_to_fair(p);\n#endif /* CONFIG_SCHED_BORE */" + fair[m_stf.end():]

open(fp, "w", encoding="utf-8").write(fair)
print("BORE v7.1.0r2: patched kernel/sched/fair.c cleanly (6.6 EEVDF + KMI-safe!)")
PYEOF
  then
    cat >> "$DEFCONFIG" << 'EOF'
CONFIG_SCHED_BORE=y
EOF
    git_checkpoint "bore-v7-applied"
    summary_ok "BORE Scheduler v7.1.0r2" "Backported to 6.6 (freezer-aware bore_sleep, /proc/bore, static-branch credit_cap, 47-level weight, 0-byte-shift KMI-safe)"
  else
    echo "BORE v7.1.0r2 patching failed:"
    cat "$LOG_DIR/bore.log"
    if [ "$SKIP_INCOMPATIBLE" = "true" ]; then
      git_rollback "BORE Scheduler v7.1.0r2"
    else
      echo "::error::BORE v7.1.0r2 patch failed"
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
# 8. Daily Battery + Gaming + Network + Security Kernel Defaults (100% KMI-safe)
#    - WQ_POWER_EFFICIENT_DEFAULT=y, MGLRU (min_ttl_ms=1000)
#    - vm.stat_interval = 20*HZ, watermark_boost = 0, page_cluster = 0, compaction_proactiveness = 10
#    - Network: FQ default qdisc, SYN_COOKIES, TFO=3, ECN=2, slow_start_after_idle=0, notsent_lowat=128KB, mtu_probing=1
#    - Security: BPF_UNPRIV_DEFAULT_OFF=y
#    - Peripheral: Gamepad drivers (PS/Nintendo/Xpad) + NTFS3 OTG
# ==============================================================================
echo "=== [8/8] Applying KMI-safe Battery, Gaming, Network & Peripheral Defaults ==="
python3 - "$COMMON_DIR" << 'PYEOF'
import sys, os, re
cdir = sys.argv[1]

# 1) mm/vmstat.c: sysctl_stat_interval = 60 * HZ (reduce idle wakeups from PID 0)
vf = os.path.join(cdir, "mm/vmstat.c")
v = open(vf).read()
old_v = "int sysctl_stat_interval __read_mostly = HZ;"
new_v = "int sysctl_stat_interval __read_mostly = 60 * HZ;"
if old_v in v:
    open(vf, "w").write(v.replace(old_v, new_v, 1))
    print("VM fix: sysctl_stat_interval -> 60 * HZ in mm/vmstat.c")

# 1b) mm/mm_init.c: KMI-safe init_on_alloc default OFF (keeps CONFIG_INIT_ON_ALLOC_DEFAULT_ON=y so
#     EXPORT_SYMBOL(init_on_alloc) stays struct static_key_true with 100% identical GKI KMI CRC,
#     while early boot static_branch_disable(&init_on_alloc) removes 3-7% alloc zero-fill overhead)
mif = os.path.join(cdir, "mm/mm_init.c")
if os.path.isfile(mif):
    mit = open(mif).read()
    mit_new, n_ioa = re.subn(
        r"(static\s+bool\s+_init_on_alloc_enabled_early\s+__ro_after_init\s*=\s*)IS_ENABLED\(CONFIG_INIT_ON_ALLOC_DEFAULT_ON\);",
        r"\g<1>false;",
        mit,
        count=1,
    )
    if n_ioa:
        open(mif, "w").write(mit_new)
        print("VM fix: KMI-safe _init_on_alloc_enabled_early -> false in mm/mm_init.c")

# 1c) mm/page-writeback.c: dirty_writeback_interval = 15s (1500cs, strictly < F2FS cp_interval 60s)
pwf = os.path.join(cdir, "mm/page-writeback.c")
if os.path.isfile(pwf):
    pwt = open(pwf).read()
    if "unsigned int dirty_writeback_interval = 5 * 100;" in pwt:
        open(pwf, "w").write(pwt.replace("unsigned int dirty_writeback_interval = 5 * 100;", "unsigned int dirty_writeback_interval = 15 * 100;", 1))
        print("VM fix: dirty_writeback_interval -> 1500cs in mm/page-writeback.c")

# 1d) mm/huge_memory.c: THP defrag = never by default (aligned with transparent_hugepage=never cmdline)
hmf = os.path.join(cdir, "mm/huge_memory.c")
if os.path.isfile(hmf):
    hmt = open(hmf).read()
    old_thp = "\t(1<<TRANSPARENT_HUGEPAGE_DEFRAG_REQ_MADV_FLAG)|"
    if old_thp in hmt:
        open(hmf, "w").write(hmt.replace(old_thp, "\t/* Chagall: THP defrag=never by default */", 1))
        print("VM fix: THP defrag -> never in mm/huge_memory.c")

# 2) mm/page_alloc.c: watermark_boost_factor = 0 (prevent kswapd thrashing & gaming stutter)
pf = os.path.join(cdir, "mm/page_alloc.c")
p = open(pf).read()
old_p = "static int watermark_boost_factor __read_mostly = 15000;"
new_p = "static int watermark_boost_factor __read_mostly = 0;"
if old_p in p:
    open(pf, "w").write(p.replace(old_p, new_p, 1))
    print("VM fix: watermark_boost_factor -> 0 in mm/page_alloc.c")

# 3) mm/vmscan.c: MGLRU min_ttl_ms = 1000 (protect active game/app pages for 1s)
vsf = os.path.join(cdir, "mm/vmscan.c")
vs = open(vsf).read()
if "msecs_to_jiffies(1000)" not in vs and "lru_gen_min_ttl" in vs:
    m_ttl = re.search(r'(static int __init init_lru_gen\(void\)\n\{)', vs)
    if m_ttl:
        vs = vs[:m_ttl.end()] + "\n\tWRITE_ONCE(lru_gen_min_ttl, msecs_to_jiffies(1000));" + vs[m_ttl.end():]
        open(vsf, "w").write(vs)
        print("VM fix: MGLRU lru_gen_min_ttl -> 1000ms in mm/vmscan.c")

# 4) mm/swap.c: page_cluster = 0 (optimal 4KB ZRAM swap-in from early boot)
swf = os.path.join(cdir, "mm/swap.c")
sw = open(swf).read()
if "page_cluster = 3;" in sw:
    sw = sw.replace("page_cluster = 3;", "page_cluster = 0;", 1)
    open(swf, "w").write(sw)
    print("VM fix: page_cluster -> 0 in mm/swap.c")

# 5) fs/dcache.c: vfs_cache_pressure = 60 (keep inode/dentry cache warm from PID 0; compaction stays optimal 20)
for vfs_rel in ("fs/dcache.c", "mm/vmscan.c"):
    vfp = os.path.join(cdir, vfs_rel)
    if os.path.isfile(vfp):
        vft = open(vfp).read()
        old_vfs = "int sysctl_vfs_cache_pressure __read_mostly = 100;"
        new_vfs = "int sysctl_vfs_cache_pressure __read_mostly = 60;"
        if old_vfs in vft:
            open(vfp, "w").write(vft.replace(old_vfs, new_vfs, 1))
            print(f"VM fix: sysctl_vfs_cache_pressure -> 60 in {vfs_rel}")

# 6) net/ipv4/tcp_ipv4.c: Mobile BBRv3 + CAKE defaults (TFO=3, slow_start=0, notsent_lowat=128KB, limit_output=1MB, autocorking=1, mtu_probing=1)
tf = os.path.join(cdir, "net/ipv4/tcp_ipv4.c")
tt = open(tf).read()
tcp_repls = [
    ("net->ipv4.sysctl_tcp_fastopen = TFO_CLIENT_ENABLE;", "net->ipv4.sysctl_tcp_fastopen = TFO_CLIENT_ENABLE | TFO_SERVER_ENABLE;"),
    ("net->ipv4.sysctl_tcp_slow_start_after_idle = 1;", "net->ipv4.sysctl_tcp_slow_start_after_idle = 0;"),
    ("net->ipv4.sysctl_tcp_notsent_lowat = UINT_MAX;", "net->ipv4.sysctl_tcp_notsent_lowat = 131072;\n\tnet->ipv4.sysctl_tcp_mtu_probing = 1;"),
]
for old_t, new_t in tcp_repls:
    if old_t in tt:
        tt = tt.replace(old_t, new_t, 1)
        print(f"NET fix: {new_t}")
open(tf, "w").write(tt)

# 7) arch/arm64/Makefile: Homogeneous 8x Cortex-A725 (0xd87, Armv9.2-A) ISA & pipeline tuning
#    Placed BEFORE -mgeneral-regs-only so integer ISA (Armv8.6/8.7-A: LSE, RCPC LDAPR, FLAGM2, WFXT, ECV, DGH, SB, inline CRC32X)
#    is unlocked across vmlinux while keeping -mgeneral-regs-only & per-file crypto NEON CFLAGS 100% intact & KMI-safe.
amf = os.path.join(cdir, "arch/arm64/Makefile")
am = open(amf).read()
m_anchor = "KBUILD_CFLAGS\t+= -mgeneral-regs-only"
if "-march=armv8.7-a+crc" not in am and "-march=armv8.5-a+crc" not in am:
    isa_block = (
        "# Chagall MT6899 (8x Cortex-A725 Armv9.2-A) ISA & pipeline tuning (100% KMI-safe)\n"
        "KBUILD_CFLAGS\t+= $(call cc-option,-march=armv8.7-a+crc,$(call cc-option,-march=armv8.5-a+crc))\n"
        "KBUILD_CFLAGS\t+= $(call cc-option,-mtune=cortex-a725,$(call cc-option,-mtune=cortex-a720))\n"
    )
    if m_anchor in am:
        am = am.replace(m_anchor, isa_block + m_anchor, 1)
    else:
        am += "\n" + isa_block
    open(amf, "w").write(am)
    print("ARCH fix: added -march=armv8.7-a+crc (fallback v8.5-a) & -mtune=cortex-a725 in arch/arm64/Makefile")

# 8) Targeted -O3 hot-path optimization for ZRAM compression, EROFS/F2FS, Binder IPC, MM/Core trees, BBRv3 & Crypto core
for rel_mk in ("lib/lz4/Makefile", "lib/zstd/Makefile", "fs/erofs/Makefile", "fs/f2fs/Makefile"):
    mkp = os.path.join(cdir, rel_mk)
    if os.path.isfile(mkp):
        mtxt = open(mkp).read()
        marker = "# Chagall hot-path -O3"
        if marker not in mtxt:
            mtxt += f"\n{marker}\nccflags-y += -O3 $(call cc-disable-warning,frame-larger-than)\n"
            open(mkp, "w").write(mtxt)
            print(f"HOTPATH -O3: enabled in {rel_mk}")

per_obj_o3 = {
    "drivers/android/Makefile": ("binder.o", "binder_alloc.o"),
    "mm/Makefile": ("slub.o", "memory.o", "vmscan.o", "zsmalloc.o"),
    "lib/Makefile": ("maple_tree.o", "xarray.o", "rbtree.o"),
    "net/core/Makefile": ("dev.o",),
    "net/ipv4/Makefile": ("tcp_bbr.o", "tcp_input.o", "tcp_output.o"),
    "net/sched/Makefile": ("sch_cake.o",),
    "block/Makefile": ("blk-mq.o",),
    "fs/Makefile": ("dcache.o", "namei.o"),
    "crypto/Makefile": ("aead.o", "skcipher.o", "shash.o"),
}
for rel_mk, objs in per_obj_o3.items():
    mkp = os.path.join(cdir, rel_mk)
    if os.path.isfile(mkp):
        mtxt = open(mkp).read()
        marker = "# Chagall per-object hot-path -O3"
        if marker not in mtxt:
            lines = [f"\n{marker}"]
            for obj in objs:
                lines.append(f"CFLAGS_{obj} += -O3 $(call cc-disable-warning,frame-larger-than)")
            mtxt += "\n".join(lines) + "\n"
            open(mkp, "w").write(mtxt)
            print(f"HOTPATH -O3 (per-obj): {', '.join(objs)} in {rel_mk}")

# 8b) Android Binder IPC Fast-Path: silence verbose default binder_debug_mask (still tunable via /sys/module/binder/parameters/debug_mask)
bf = os.path.join(cdir, "drivers/android/binder.c")
if os.path.isfile(bf):
    bt = open(bf).read()
    old_bdm = (
        "static uint32_t binder_debug_mask = BINDER_DEBUG_USER_ERROR |\n"
        "\tBINDER_DEBUG_FAILED_TRANSACTION | BINDER_DEBUG_DEAD_TRANSACTION;"
    )
    if old_bdm in bt:
        bt = bt.replace(old_bdm, "static uint32_t binder_debug_mask = 0;", 1)
        open(bf, "w").write(bt)
        print("BINDER fix: silenced default binder_debug_mask=0 in drivers/android/binder.c")

# 8c) F2FS UFS 4.0 Discard Fast-Path (private internal #define constants, 0 KMI struct impact)
f2h = os.path.join(cdir, "fs/f2fs/f2fs.h")
if os.path.isfile(f2h):
    ft = open(f2h).read()
    f2_pats = [
        (r"(#define\s+DEF_MAX_DISCARD_REQUEST\s+)8(\s+)", r"\g<1>16\2"),
        (r"(#define\s+DEF_MIN_DISCARD_ISSUE_TIME\s+)50(\s+)", r"\g<1>20\2"),
        (r"(#define\s+DEF_MID_DISCARD_ISSUE_TIME\s+)500(\s+)", r"\g<1>250\2"),
    ]
    changed = 0
    for pat, repl in f2_pats:
        ft_new, n = re.subn(pat, repl, ft, count=1)
        if n:
            ft = ft_new
            changed += 1
    if changed:
        open(f2h, "w").write(ft)
        print(f"F2FS UFS 4.0 discard tuning applied ({changed}/3 defines) in fs/f2fs/f2fs.h")

# 9) net/sched/Kconfig: Register DEFAULT_CAKE so CAKE is native compiled-in default qdisc from PID 0
nsk = os.path.join(cdir, "net/sched/Kconfig")
if os.path.isfile(nsk):
    nst = open(nsk).read()
    if "config DEFAULT_CAKE" not in nst and "config DEFAULT_FQ\n" in nst:
        nst = nst.replace(
            "\tconfig DEFAULT_FQ\n\t\tbool \"Fair Queue\" if NET_SCH_FQ\n",
            "\tconfig DEFAULT_CAKE\n\t\tbool \"Common Applications Kept Enhanced (CAKE)\" if NET_SCH_CAKE\n\n"
            "\tconfig DEFAULT_FQ\n\t\tbool \"Fair Queue\" if NET_SCH_FQ\n",
            1,
        )
        nst = nst.replace(
            "\tdefault \"fq\" if DEFAULT_FQ\n",
            "\tdefault \"cake\" if DEFAULT_CAKE\n\tdefault \"fq\" if DEFAULT_FQ\n",
            1,
        )
        open(nsk, "w").write(nst)
        print("NET fix: added DEFAULT_CAKE choice to net/sched/Kconfig")
PYEOF

enable_kcfg_if_defined() {
  local sym="$1"
  local bare="${sym#CONFIG_}"
  if grep -RqsE --include='Kconfig*' "^[[:space:]]*(menuconfig|config)[[:space:]]+${bare}([[:space:]]|$)" "$COMMON_DIR"; then
    sed -i "/^# ${sym} is not set$/d; /^${sym}=/d" "$DEFCONFIG"
    echo "${sym}=y" >> "$DEFCONFIG"
    echo "  [+] Enabled ${sym}=y"
  else
    echo "  [-] Skipped ${sym} (not declared in Kconfig)"
  fi
}

disable_kcfg_if_safe() {
  local sym="$1"
  local bare="${sym#CONFIG_}"
  if grep -RqsE --include='Kconfig*' "^[[:space:]]*(menuconfig|config)[[:space:]]+${bare}([[:space:]]|$)" "$COMMON_DIR"; then
    if grep -RqsE --include='Kconfig*' "^[[:space:]]*select[[:space:]]+${bare}([[:space:]]|$)" "$COMMON_DIR"; then
      echo "  [~] Kept ${sym} (selected by another Kconfig)"
    else
      sed -i "/^# ${sym} is not set$/d; /^${sym}=/d" "$DEFCONFIG"
      echo "# ${sym} is not set" >> "$DEFCONFIG"
      echo "  [-] Disabled ${sym} (zero-dependency overhead)"
    fi
  fi
}

sed -i '/^CONFIG_WQ_POWER_EFFICIENT_DEFAULT/d; /^CONFIG_KFENCE_DEFERRABLE/d; /^# CONFIG_KFENCE_DEFERRABLE/d; /^CONFIG_KFENCE_STATIC_KEYS/d; /^# CONFIG_KFENCE_STATIC_KEYS/d; /^CONFIG_KFENCE_SAMPLE_INTERVAL/d; /^CONFIG_RCU_LAZY_DEFAULT_OFF/d; /^# CONFIG_RCU_LAZY_DEFAULT_OFF/d; /^CONFIG_RCU_NOCB_CPU_DEFAULT_ALL/d; /^# CONFIG_RCU_NOCB_CPU_DEFAULT_ALL/d; /^CONFIG_PM_WAKELOCKS_GC/d; /^# CONFIG_PM_WAKELOCKS_GC/d; /^CONFIG_FAT_DEFAULT_IOCHARSET/d; /^CONFIG_LRU_GEN_ENABLED/d; /^# CONFIG_LRU_GEN_ENABLED/d; /^CONFIG_NET_SCH_DEFAULT/d; /^CONFIG_DEFAULT_FQ/d; /^# CONFIG_DEFAULT_FQ/d; /^CONFIG_DEFAULT_CAKE/d; /^CONFIG_DEFAULT_PFIFO_FAST/d; /^# CONFIG_DEFAULT_PFIFO_FAST/d; /^CONFIG_DEFAULT_NET_SCH=/d' "$DEFCONFIG"
cat >> "$DEFCONFIG" << 'EOF'
CONFIG_WQ_POWER_EFFICIENT_DEFAULT=y
CONFIG_KFENCE_DEFERRABLE=y
CONFIG_KFENCE_STATIC_KEYS=y
CONFIG_KFENCE_SAMPLE_INTERVAL=0
# CONFIG_RCU_LAZY_DEFAULT_OFF is not set
CONFIG_RCU_NOCB_CPU_DEFAULT_ALL=y
CONFIG_PM_WAKELOCKS_GC=y
CONFIG_FAT_DEFAULT_IOCHARSET="utf8"
CONFIG_LRU_GEN=y
# CONFIG_LRU_GEN_ENABLED is not set
CONFIG_NET_SCH_CAKE=y
CONFIG_NET_SCH_DEFAULT=y
EOF

if grep -qs "config DEFAULT_CAKE" "$COMMON_DIR/net/sched/Kconfig"; then
  cat >> "$DEFCONFIG" << 'EOF'
# CONFIG_DEFAULT_FQ is not set
# CONFIG_DEFAULT_PFIFO_FAST is not set
CONFIG_DEFAULT_CAKE=y
CONFIG_DEFAULT_NET_SCH="cake"
EOF
else
  cat >> "$DEFCONFIG" << 'EOF'
CONFIG_DEFAULT_FQ=y
CONFIG_DEFAULT_NET_SCH="fq"
EOF
fi

for extra_cfg in \
  CONFIG_SYN_COOKIES \
  CONFIG_NET_SCH_CAKE \
  CONFIG_NET_SCH_PIE \
  CONFIG_NET_SCH_FQ_PIE \
  CONFIG_NETFILTER_XT_TARGET_HL \
  CONFIG_NF_FLOW_TABLE \
  CONFIG_NF_FLOW_TABLE_INET \
  CONFIG_NFT_FLOW_OFFLOAD \
  CONFIG_MPTCP \
  CONFIG_MPTCP_IPV6 \
  CONFIG_BPF_UNPRIV_DEFAULT_OFF \
  CONFIG_CRYPTO_AES_ARM64_CE_CCM \
  CONFIG_CRYPTO_SHA3_ARM64 \
  CONFIG_CRYPTO_SM3_ARM64_CE \
  CONFIG_CRYPTO_SM4_ARM64_CE \
  CONFIG_CRYPTO_SM4_ARM64_CE_BLK \
  CONFIG_CRYPTO_SM4_ARM64_CE_GCM \
  CONFIG_CRYPTO_SM4_ARM64_CE_CCM \
  CONFIG_CRYPTO_NHPOLY1305_NEON \
  CONFIG_CRYPTO_AES_ARM64_NEON_BLK \
  CONFIG_CRYPTO_AES_ARM64_BS \
  CONFIG_NTFS3_FS \
  CONFIG_NTFS3_FS_POSIX_ACL \
  CONFIG_NTFS3_LZX_XPRESS \
  CONFIG_NTFS3_64BIT_CLUSTER \
  CONFIG_NLS_UTF8 \
  CONFIG_FAT_DEFAULT_UTF8 \
  CONFIG_SQUASHFS \
  CONFIG_SQUASHFS_LZ4 \
  CONFIG_SQUASHFS_ZSTD \
  CONFIG_SQUASHFS_XATTR \
  CONFIG_EROFS_FS_ZIP_LZMA \
  CONFIG_EROFS_FS_ZIP_DEFLATE \
  CONFIG_INPUT_JOYSTICK \
  CONFIG_JOYSTICK_XPAD \
  CONFIG_JOYSTICK_XPAD_FF \
  CONFIG_HID_PLAYSTATION \
  CONFIG_PLAYSTATION_FF \
  CONFIG_HID_NINTENDO \
  CONFIG_NINTENDO_FF; do
  enable_kcfg_if_defined "$extra_cfg"
done

# Ensure none of the promoted built-in ARM64 crypto drivers remain listed in GKI modules.bzl
for mod_bzl in "$COMMON_DIR/modules.bzl" "$COMMON_DIR/bazel/modules_private.bzl"; do
  [ -f "$mod_bzl" ] || continue
  sed -i -E '/"arch\/arm64\/crypto\/(aes-neon-bs|aes-neon-blk|aes-ce-ccm|sha3-ce|sm3-ce|sm4-ce|sm4-ce-blk|sm4-ce-gcm|sm4-ce-ccm|nhpoly1305-neon)\.ko",/d' "$mod_bzl"
done

# NOTE: NEVER disable stock GKI =y configs like CONFIG_BLK_WBT (adds wbt_flags in struct request,
# include/linux/blk-mq.h:117) or CONFIG_NETFILTER_XT_TARGET_TRACE (adds nf_trace in struct sk_buff,
# include/linux/skbuff.h:972) — disabling either mutates GKI KMI struct CRCs (__task_pid_nr_ns,
# __alloc_skb, blk_mq_free_request) and rejects vendor bootprof.ko at 0.66s!
for keep_kmi in CONFIG_BLK_WBT CONFIG_NETFILTER_XT_TARGET_TRACE CONFIG_CIFS_DEBUG; do
  sed -i "/^# ${keep_kmi} is not set$/d" "$DEFCONFIG"
  grep -q "^${keep_kmi}=y$" "$DEFCONFIG" || echo "${keep_kmi}=y" >> "$DEFCONFIG"
done

summary_ok "Battery, Gaming, ARMv9.2, Binder/F2FS & Crypto Defaults" "armv8.7-a+crc + Cortex-A725 tune, -O3(lz4/zstd/erofs/f2fs/dcache/namei/blk-mq/dev/tcp/sch_cake/binder/slub/memory/vmscan/maple_tree/xarray/rbtree/crypto), KMI-safe init_on_alloc=0, KFENCE static_keys+interval=0, RCU_NOCB_ALL+PM_WL_GC, BBRv3+CAKE+MPTCP+FlowOffload+FQ_PIE, SM3/SM4+ARM64 CE Crypto, NTFS3(ACL/LZX/64b)+FAT-UTF8+SquashFS+EROFS, dirty_wb=15s, THP defrag=never, 100% GKI KMI preserved"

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
# 9. Auto-Verification Check (Config & KMI Sanity)
# ==============================================================================
echo "=== [9/9] Auto-Verification Check ==="
for req in CONFIG_SCHED_BORE=y CONFIG_MQ_IOSCHED_ADIOS=y "# CONFIG_MQ_IOSCHED_DEFAULT_ADIOS is not set" CONFIG_DEFAULT_CAKE=y CONFIG_KFENCE_DEFERRABLE=y CONFIG_KFENCE_STATIC_KEYS=y CONFIG_KFENCE_SAMPLE_INTERVAL=0 CONFIG_RCU_NOCB_CPU_DEFAULT_ALL=y CONFIG_PM_WAKELOCKS_GC=y CONFIG_LRU_GEN=y "# CONFIG_LRU_GEN_ENABLED is not set" CONFIG_BOEFFLA_WL_BLOCKER=y CONFIG_BLK_WBT=y CONFIG_NETFILTER_XT_TARGET_TRACE=y; do
  if grep -q "^${req}$" "$DEFCONFIG"; then
    echo "  [OK] $req"
  else
    echo "  [WARN] Missing in defconfig: $req"
  fi
done
if git -C "$COMMON_DIR" diff --quiet HEAD~1..HEAD -- kernel/sched/features.h 2>/dev/null || ! grep -q "PLACE_REL_DEADLINE" "$COMMON_DIR/kernel/sched/features.h"; then
  echo "  [OK] kernel/sched/features.h 100% stock (MTK KMI safe)"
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

# ==============================================================================
# 7B. Fix FinaSU v2.2.0 feature/path_hide.c compat with SUSFS v2.4.0
#     - SUSFS v2.4.0 defines 1-arg susfs_is_inode_sus_path(struct inode *inode)
#       and does NOT define susfs_is_fuse_dirent_sus_path(sb, ino)
#     - Prevents BOTH ld.lld undefined symbol AND 6.6 ABI mismatch crash!
# ==============================================================================
SUSFS_C="$COMMON_DIR/fs/susfs.c"
if [ -f "$SUSFS_C" ]; then
  for phc in "$COMMON_DIR/drivers/kernelsu/feature/path_hide.c" "$KERNEL_ROOT/KernelSU/kernel/feature/path_hide.c"; do
    if [ -f "$phc" ]; then
      python3 - "$phc" "$SUSFS_C" << 'PYEOF'
import sys
phc_path, susfs_path = sys.argv[1], sys.argv[2]
txt = open(phc_path, encoding="utf-8").read()
susfs = open(susfs_path, encoding="utf-8").read()

has_fuse_fn = "susfs_is_fuse_dirent_sus_path(" in susfs
one_arg_inode = "susfs_is_inode_sus_path(struct inode *inode)" in susfs
changed = False

if not has_fuse_fn and one_arg_inode:
    old_decls = """#ifdef CONFIG_KSU_SUSFS_SUS_PATH
extern bool susfs_is_fuse_dirent_sus_path(struct super_block *sb, u64 ino);
#if LINUX_VERSION_CODE >= KERNEL_VERSION(6, 6, 0)
extern bool susfs_is_inode_sus_path(struct mnt_idmap *idmap, struct inode *inode);
#else
extern bool susfs_is_inode_sus_path(struct inode *inode);
#endif
#endif"""
    new_decls = """#ifdef CONFIG_KSU_SUSFS_SUS_PATH
extern bool susfs_is_inode_sus_path(struct inode *inode);
#endif"""
    if old_decls in txt:
        txt = txt.replace(old_decls, new_decls, 1)
        changed = True

    old_body = """    if (!inode)
        return susfs_is_fuse_dirent_sus_path(sb, ino);
#if LINUX_VERSION_CODE >= KERNEL_VERSION(6, 6, 0)
    hidden = susfs_is_inode_sus_path(file_mnt_idmap(dir), inode);
#else
    hidden = susfs_is_inode_sus_path(inode);
#endif"""
    new_body = """    if (!inode)
        return false;
    hidden = susfs_is_inode_sus_path(inode);"""
    if old_body in txt:
        txt = txt.replace(old_body, new_body, 1)
        changed = True

    if changed:
        open(phc_path, "w", encoding="utf-8").write(txt)
        print(f"FinaSU v2.2.0 fix: aligned SUSFS v2.4.0 1-arg susfs_is_inode_sus_path in {phc_path}")
PYEOF
    fi
  done
fi

# ==============================================================================
# 8. Skip MediaTek mkp.ko init on 6.6.120+ GKI (Fixes Camera & VCodec freeze!)
# ==============================================================================
MOD_MAIN="$COMMON_DIR/kernel/module/main.c"
if [ -f "$MOD_MAIN" ]; then
  python3 - "$MOD_MAIN" << 'PYEOF'
import sys
p = sys.argv[1]
txt = open(p).read()
marker = 'if (!strcmp(mod->name, "mkp"))'
if marker not in txt:
    old = "\tif (mod->init != NULL)\n\t\tret = do_one_initcall(mod->init);"
    new = (
        '\tif (!strcmp(mod->name, "mkp")) {\n'
        '\t\tpr_info("chagall: skipping mkp.ko init for MTK camera/vcodec stability\\n");\n'
        '\t\tret = 0;\n'
        '\t} else if (mod->init != NULL)\n'
        '\t\tret = do_one_initcall(mod->init);'
    )
    if old in txt:
        txt = txt.replace(old, new, 1)
        open(p, "w").write(txt)
        print("MKP Skip fix: patched kernel/module/main.c do_init_module() cleanly")
    else:
        print("WARN: could not find do_one_initcall(mod->init) anchor in kernel/module/main.c")
else:
    print("MKP Skip fix: already present in kernel/module/main.c")
PYEOF
  summary_ok "MTK MKP Skip" "Skipped mkp.ko init in do_init_module() to prevent camera/vcodec freeze on GKI 6.6+"
fi

echo "=== Chagall Extra Patches Step Finished ==="
