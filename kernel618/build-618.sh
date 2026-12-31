#!/usr/bin/env bash
# MIX 2S (polaris) Linux 6.18 "new kernel" build script.
#
# Usage (from the repository root):
#   KERNEL_SRC=/abs/path/to/linux-6.18.71 OUT=/abs/fresh/out-dir JOBS=4 \
#     bash kernel618/build-618.sh
#
# What it does:
#   1. adds the JDI NT35596S (Novatek) panel driver that upstream 6.18 lacks
#      (driver taken from sdm845-mainline tag sdm845-6.18.2-r0, a49cccfa)
#   2. configures: arm64 defconfig + sdm845.config + polaris-618-extra.config
#   3. builds Image.gz, qcom/sdm845-xiaomi-polaris.dtb and modules
#   4. collects artifacts into ./dist with SHA256SUMS
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
K618="$ROOT/kernel618"
: "${KERNEL_SRC:?set KERNEL_SRC to the extracted/checked-out 6.18 source tree}"
: "${OUT:?set OUT to a fresh output directory outside KERNEL_SRC}"
: "${JOBS:=$(nproc)}"
export ARCH=arm64
export LLVM=1

test -d "$KERNEL_SRC" || { echo "KERNEL_SRC not a directory: $KERNEL_SRC" >&2; exit 1; }
case "$OUT" in "$KERNEL_SRC"/*) echo "OUT must be outside KERNEL_SRC" >&2; exit 1;; esac

cd "$KERNEL_SRC"

# --- 1. JDI NT35596S panel driver (upstream 6.18 does not have it) -----------
DRV=drivers/gpu/drm/panel/panel-novatek-nt35596s.c
if [ ! -f "$DRV" ]; then
  cp "$K618/panel-novatek-nt35596s.c" "$DRV"
  python3 - "$K618" <<'PY'
import sys, pathlib
k = pathlib.Path(sys.argv[1])
kc = pathlib.Path("drivers/gpu/drm/panel/Kconfig")
t = kc.read_text()
if "config DRM_PANEL_NOVATEK_NT35596S" not in t:
    stanza = (k / "kconfig-nt35596s.stanza").read_text()
    anchor = "config DRM_PANEL_NOVATEK_NT35950"
    if anchor in t:
        t = t.replace(anchor, stanza + "\n" + anchor, 1)
    else:
        i = t.rfind("endmenu")
        t = t[:i] + stanza + "\n" + t[i:]
    kc.write_text(t)
mk = pathlib.Path("drivers/gpu/drm/panel/Makefile")
m = mk.read_text()
line = "obj-$(CONFIG_DRM_PANEL_NOVATEK_NT35596S) += panel-novatek-nt35596s.o"
if line not in m:
    if not m.endswith("\n"):
        m += "\n"
    m += line + "\n"
    mk.write_text(m)
PY
fi
test -f "$DRV"
grep -q "config DRM_PANEL_NOVATEK_NT35596S" drivers/gpu/drm/panel/Kconfig
grep -q "panel-novatek-nt35596s.o" drivers/gpu/drm/panel/Makefile
echo "[k618] panel driver in place: $DRV"

# --- 2. configuration ---------------------------------------------------------
mkdir -p "$OUT"
make O="$OUT" defconfig
scripts/kconfig/merge_config.sh -m -O "$OUT" "$OUT/.config" \
  "$K618/sdm845.config" "$K618/polaris-618-extra.config"
make O="$OUT" olddefconfig
make O="$OUT" kernelrelease | tee "$OUT/kernelrelease.txt"

# --- 3. build -----------------------------------------------------------------
make O="$OUT" -j"$JOBS" Image.gz qcom/sdm845-xiaomi-polaris.dtb modules

# --- 4. sanity checks ---------------------------------------------------------
echo "[k618] key config:"
grep -E '^CONFIG_(ARCH_QCOM|DRM_MSM|DRM_PANEL_NOVATEK_NT35596S|RMI4_CORE|RMI4_I2C|ANDROID_BINDER_IPC|ANDROID_BINDERFS|EROFS_FS|SECURITY_SELINUX|BATTERY_QCOM_FG|CHARGER_QCOM_SMB2|QCOM_SPMI_RRADC|DM_VERITY|IP_NF_IPTABLES)=' "$OUT/.config" || true
ls -l "$OUT/arch/arm64/boot/Image.gz" "$OUT/arch/arm64/boot/dts/qcom/sdm845-xiaomi-polaris.dtb"

# --- 5. collect ---------------------------------------------------------------
DIST="$ROOT/dist"
rm -rf "$DIST"
mkdir -p "$DIST/modules"
cp "$OUT/arch/arm64/boot/Image.gz" "$DIST/Image.gz"
cp "$OUT/arch/arm64/boot/dts/qcom/sdm845-xiaomi-polaris.dtb" "$DIST/"
cp "$OUT/.config" "$DIST/kernel.config"
cp "$OUT/kernelrelease.txt" "$DIST/"
cp "$OUT/modules.order" "$DIST/modules.order"
[ -f "$OUT/modules.builtin" ] && cp "$OUT/modules.builtin" "$DIST/modules.builtin"
make O="$OUT" INSTALL_MOD_PATH="$DIST/modules" modules_install >/dev/null
(cd "$DIST" && sha256sum Image.gz sdm845-xiaomi-polaris.dtb kernel.config > SHA256SUMS && cat SHA256SUMS)
echo "[k618] done"
