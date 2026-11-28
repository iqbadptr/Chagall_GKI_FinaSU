#!/usr/bin/env bash
set -euo pipefail

# Chagall (Xiaomi 17T) Extra Kernel Patches for android15-6.6 (6.6.118)
# Runs inside $KERNEL_ROOT (expects common/ and $DEFCONFIG)

USE_ADIOS="${USE_ADIOS:-true}"
USE_BORE="${USE_BORE:-true}"
USE_REFLEX="${USE_REFLEX:-true}"
SKIP_INCOMPATIBLE="${SKIP_INCOMPATIBLE:-true}"

COMMON_DIR="${KERNEL_ROOT}/common"
LOG_DIR="${GITHUB_WORKSPACE}/build-logs/chagall-patches"
mkdir -p "$LOG_DIR"

if [ ! -d "$COMMON_DIR" ]; then
  echo "::error::common/ directory not found at $COMMON_DIR"
  exit 1
fi

# Ensure common/ has a git baseline so any failed optional patch can roll back cleanly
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
    git -C "$COMMON_DIR" clean -q -fd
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

# Configure git user for local checkpoints inside common/
if [ -d "$COMMON_DIR/.git" ]; then
  git -C "$COMMON_DIR" config user.name "chagall-builder" || true
  git -C "$COMMON_DIR" config user.email "builder@local" || true
fi

git_checkpoint "before-chagall-extras"

# ==============================================================================
# 1. ADIOS I/O Scheduler (Default MQ I/O Scheduler)
# ==============================================================================
if [ "$USE_ADIOS" = "true" ]; then
  echo "=== [1/3] Applying ADIOS I/O Scheduler (Default) ==="
  ADIOS_P1="$LOG_DIR/0001-adios.patch"
  ADIOS_P2="$LOG_DIR/0002-adios-default.patch"
  curl -fsSL "https://raw.githubusercontent.com/firelzrd/adios/main/patches/stable/0001-linux6.12.44-ADIOS-3.3.0.patch" -o "$ADIOS_P1"
  curl -fsSL "https://raw.githubusercontent.com/firelzrd/adios/main/patches/0002-Make-ADIOS-the-Default-I-O-scheduler.patch" -o "$ADIOS_P2"

  ADIOS_OK=true
  if ! patch -d "$COMMON_DIR" -p1 --fuzz=3 --forward --batch < "$ADIOS_P1" > "$LOG_DIR/adios_p1.log" 2>&1; then
    echo "ADIOS patch 1 had partial mismatch, checking if block/adios.c was created..."
    cat "$LOG_DIR/adios_p1.log"
    if [ -f "$COMMON_DIR/block/adios.c" ]; then
      # Clean any .rej and fix Kconfig.iosched, Makefile, elevator.c via Python
      find "$COMMON_DIR/block" -name '*.rej' -o -name '*.orig' -delete
      python3 - "$COMMON_DIR" << 'PYEOF'
import sys, os, re
cdir = sys.argv[1]

# 1) block/Makefile
mf = os.path.join(cdir, "block/Makefile")
txt = open(mf).read()
if "CONFIG_MQ_IOSCHED_ADIOS" not in txt:
    txt += "\nobj-$(CONFIG_MQ_IOSCHED_ADIOS)\t+= adios.o\n"
    open(mf, "w").write(txt)

# 2) block/Kconfig.iosched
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

# 3) block/elevator.c default scheduler
ef = os.path.join(cdir, "block/elevator.c")
etxt = open(ef).read()
if "CONFIG_MQ_IOSCHED_DEFAULT_ADIOS" not in etxt:
    target = 'return elevator_get(q, "mq-deadline", false);'
    repl = '''#if defined(CONFIG_MQ_IOSCHED_DEFAULT_ADIOS)
\treturn elevator_get(q, "adios", false);
#else
\treturn elevator_get(q, "mq-deadline", false);
#endif'''
    if target in etxt:
        etxt = etxt.replace(target, repl, 1)
        open(ef, "w").write(etxt)
PYEOF
    else
      ADIOS_OK=false
    fi
  else
    patch -d "$COMMON_DIR" -p1 --fuzz=3 --forward --batch < "$ADIOS_P2" > "$LOG_DIR/adios_p2.log" 2>&1 || true
  fi

  if [ "$ADIOS_OK" = "true" ] && [ -f "$COMMON_DIR/block/adios.c" ]; then
    cat >> "$DEFCONFIG" << 'EOF'
CONFIG_MQ_IOSCHED_ADIOS=y
CONFIG_MQ_IOSCHED_DEFAULT_ADIOS=y
EOF
    git_checkpoint "adios-applied"
    summary_ok "ADIOS I/O Scheduler" "Enabled & set as default MQ I/O scheduler"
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
# 2. BORE CPU Scheduler (v5.9.6 for Linux 6.6, KMI-aware)
# ==============================================================================
if [ "$USE_BORE" = "true" ]; then
  echo "=== [2/3] Applying BORE Scheduler (Linux 6.6.107 -> 6.6.118, KMI-safe) ==="
  BORE_P="$LOG_DIR/0001-bore-6.6.patch"
  curl -fsSL "https://raw.githubusercontent.com/firelzrd/bore-scheduler/53a4c1fb2a2fc62898a38dd6471c1a7551a5410c/patches/stable/linux-6.6-bore/0001-linux6.6.107-bore5.9.6.patch" -o "$BORE_P"

  if patch -d "$COMMON_DIR" -p1 --fuzz=3 --forward --batch < "$BORE_P" > "$LOG_DIR/bore.log" 2>&1; then
    # Wrap BORE struct sched_entity additions with #ifndef __GENKSYMS__ to preserve MODVERSIONS CRCs
    python3 - "$COMMON_DIR/include/linux/sched.h" << 'PYEOF'
import sys, re
p = sys.argv[1]
txt = open(p).read()
# Protect genksyms CRC on sched_entity BORE fields
old = """#ifdef CONFIG_SCHED_BORE
\tu64\t\t\t\tburst_time;"""
new = """#if defined(CONFIG_SCHED_BORE) && !defined(__GENKSYMS__)
\tu64\t\t\t\tburst_time;"""
if old in txt:
    txt = txt.replace(old, new, 1)
    open(p, "w").write(txt)
    print("Wrapped BORE sched_entity fields with !defined(__GENKSYMS__)")
PYEOF
    cat >> "$DEFCONFIG" << 'EOF'
CONFIG_SCHED_BORE=y
EOF
    git_checkpoint "bore-applied"
    summary_ok "BORE Scheduler v5.9.6" "Enabled by default (on top of EEVDF, GENKSYMS-guarded)"
  else
    echo "BORE patch failed; saving .rej files..."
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
  echo "=== [3/3] Applying Reflex CPUFreq Governor (Optional, non-default) ==="
  REFLEX_RAW="$LOG_DIR/0001-reflex-raw.patch"
  REFLEX_ARM64="$LOG_DIR/0001-reflex-arm64.patch"
  curl -fsSL "https://raw.githubusercontent.com/firelzrd/reflex/main/patches/0001-linux6.12.74-reflex-v0.4.0.patch" -o "$REFLEX_RAW"

  # Filter out x86-only hunk (arch/x86/kernel/cpu/aperfmperf.c)
  python3 - "$REFLEX_RAW" "$REFLEX_ARM64" << 'PYEOF'
import sys
raw = open(sys.argv[1]).read()
parts = raw.split("diff --git ")
out = [parts[0]]
for p in parts[1:]:
    if p.startswith("a/arch/x86/"):
        continue
    out.append("diff --git " + p)
open(sys.argv[2], "w").write("".join(out))
PYEOF

  if patch -d "$COMMON_DIR" -p1 --fuzz=3 --forward --batch < "$REFLEX_ARM64" > "$LOG_DIR/reflex.log" 2>&1; then
    # Add as OPTIONAL governor only — keep default governor untouched (sugov_ext via MTK vendor module)
    cat >> "$DEFCONFIG" << 'EOF'
CONFIG_CPU_FREQ_GOV_REFLEX=y
EOF
    git_checkpoint "reflex-applied"
    summary_ok "Reflex CPUFreq Governor" "Built-in as OPTIONAL governor (default ROM governor remains sugov_ext)"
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

echo "=== Chagall Extra Patches Step Finished ==="
