#!/usr/bin/env bash
# Build a ColorOS 17 / MIX 2S (polaris) 4.19.325 kernel in Linux / WSL2 / Docker.
# Usage:
#   STAGE=B bash build_kernel.sh          # Stage A only (default)
#   STAGE=AB bash build_kernel.sh         # include [STAGE-B] diagnostics/tuning
#   CLANG_BIN=/path/to/clang bash build_kernel.sh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
SRC="${KERNEL_SRC:-$ROOT/kernel_src}"
OUT="${KERNEL_OUT:-$ROOT/out}"
STAGE="${STAGE:-A}"

if [ -z "$OUT" ] || [ "$OUT" = "/" ] || [ "$OUT" = "$SRC" ]; then
    echo "Refusing unsafe OUT=$OUT" >&2
    exit 1
fi

echo "=== Environment (STAGE=$STAGE KSU=${KSU:-0}) ==="
uname -a
clang --version | head -3 || true
ld.lld --version || true
which make python3 dtc bc flex bison || true

cd "$SRC"
rm -rf "$OUT"
mkdir -p "$OUT"

# 0. Optional: integrate YukiSU kernel driver (manual-hook mode, non-GKI 4.19+)
if [ "${KSU:-0}" = "1" ]; then
    echo "=== Integrating YukiSU v1.2.0 (manual hook) ==="
    curl -LSs "https://raw.githubusercontent.com/Anatdx/YukiSU/main/kernel/setup.sh" | bash -s v1.2.0
fi

# 1. Base config: EXACT running kernel config from the device (/proc/config.gz)
#    This preserves ColorOS 17 vendor ABI, drivers, cmdline and vermagic.
cp "$ROOT/baseline.config" "$OUT/.config"
make ARCH=arm64 O="$OUT" olddefconfig

# 2. Merge custom delta (Stage A / A+B / KSU)
python3 - "$ROOT/polaris_custom.config" "$OUT/.config" "$STAGE" "${KSU:-0}" <<'PY'
import sys
cfg, dotconfig, stage, ksu = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4]
lines = open(cfg, encoding='utf-8').read().splitlines()
delta = {}
for l in lines:
    s = l.strip()
    if '[STAGE-KSU]' in s:
        if ksu != '1':
            continue
        s = s.replace('# [STAGE-KSU] ', '').strip()
    elif '[STAGE-B]' in s:
        if 'B' not in stage:
            continue
        s = s.replace('# [STAGE-B] ', '').strip()
    if not s or s.startswith('#'):
        continue
    if s.startswith('# CONFIG_') and s.endswith(' is not set'):
        k, v = s[2:-11], 'N'
    elif s.startswith('CONFIG_') and '=' in s:
        k, v = s.split('=', 1)
    else:
        continue
    delta[k] = v

cur = {}
out = []
for l in open(dotconfig, encoding='utf-8').read().splitlines():
    if l.startswith('CONFIG_') and '=' in l:
        k, v = l.split('=', 1)
        cur[k] = v
        out.append((k, v))
    elif l.startswith('# CONFIG_') and l.endswith(' is not set'):
        k = l[2:-11]
        cur[k] = 'N'
        out.append((k, 'N'))
    else:
        out.append(None)
for k, v in delta.items():
    if k in cur:
        print(f'override {k}: {cur[k]} -> {v}')
    else:
        print(f'add      {k}={v}')
res = []
seen = set()
for item in out:
    if item is None:
        res.append('')
        continue
    k, v = item
    if k in delta:
        if delta[k] == 'N':
            res.append(f'# {k} is not set')
        else:
            res.append(f'{k}={delta[k]}')
        seen.add(k)
    else:
        res.append(f'{k}={v}' if v != 'N' else f'# {k} is not set')
for k, v in delta.items():
    if k not in seen:
        res.append(f'# {k} is not set' if v == 'N' else f'{k}={v}')
open(dotconfig, 'w', encoding='utf-8').write('\n'.join(res) + '\n')
PY

# 3. olddefconfig resolves dependencies cleanly
make ARCH=arm64 O="$OUT" olddefconfig

echo "=== Key config check ==="
grep -E '^(CONFIG_|# CONFIG_)(CPU_FREQ_DEFAULT_GOV|ZRAM_WRITEBACK|NFC_NQ|DEBUG_FS|KPROBES|PID_NS|PSTORE_RAM|IKCONFIG_PROC|LOCALVERSION|KSU)' "$OUT/.config"

# 4. Build (clang per polaris_defconfig / build.config.aarch64)
if [ -n "${CLANG_BIN:-}" ]; then
    CC="$CLANG_BIN"
else
    CC=clang
fi
# With LLVM=1 the LLVM toolchain provides its own target triple and binutils;
# GNU CROSS_COMPILE is only needed if your toolchain lacks LLVM binutils.
make ARCH=arm64 O="$OUT" \
    CC="$CC" \
    LLVM=1 LLVM_IAS=1 \
    ${CROSS_COMPILE:+CROSS_COMPILE="$CROSS_COMPILE"} \
    ${CLANG_TRIPLE:+CLANG_TRIPLE="$CLANG_TRIPLE"} \
    -j"$(nproc)" \
    Image.gz 2>&1 | tee "$ROOT/build.log"

IMG="$OUT/arch/arm64/boot/Image.gz"
test -s "$IMG"
echo "=== BUILT ==="
ls -lh "$IMG"
sha256sum "$IMG"
echo "Next: repack with boot_tools.py (keeps Magisk 31.1 ramdisk), then fastboot boot to test."
