#!/usr/bin/env bash
# MIX 2S (polaris) Linux 6.18 "new kernel" build script.
#
# Usage (from the repository root):
#   KERNEL_SRC=/abs/path/to/linux-6.18.71 OUT=/abs/fresh/out-dir JOBS=4 \
#   [FRAGMENTS="polaris-618-extra.config universal.config performance.config"] \
#   [MODULES=0] bash kernel618/build-618.sh
#
# Environment:
#   FRAGMENTS  space-separated fragment files in kernel618/ merged after sdm845.config
#   MODULES    1 = also build modules and pack dist-modules/modules.tar.gz (stripped)
#
# What it does:
#   1. adds the JDI NT35596S (Novatek) panel driver that upstream 6.18 lacks
#      (driver taken from sdm845-mainline tag sdm845-6.18.2-r0, a49cccfa)
#   2. configures: arm64 defconfig + sdm845.config + FRAGMENTS
#   3. builds Image.gz, qcom/sdm845-xiaomi-polaris.dtb (+ modules if MODULES=1)
#   4. collects small "core" artifacts into ./dist with SHA256SUMS
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
K618="$ROOT/kernel618"
: "${KERNEL_SRC:?set KERNEL_SRC to the extracted/checked-out 6.18 source tree}"
: "${OUT:?set OUT to a fresh output directory outside KERNEL_SRC}"
: "${JOBS:=$(nproc)}"
: "${FRAGMENTS:=polaris-618-extra.config}"
: "${MODULES:=0}"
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

# --- 1b. QCOM fuel gauge driver (community sdm845-mainline; not in upstream 6.18) ---
FG=drivers/power/supply/qcom_fg.c
if [ ! -f "$FG" ]; then
  cp "$K618/qcom_fg.c" "$FG"
  python3 - "$K618" <<'PY'
import sys, pathlib
k = pathlib.Path(sys.argv[1])
kc = pathlib.Path("drivers/power/supply/Kconfig")
t = kc.read_text()
if "config BATTERY_QCOM_FG" not in t:
    stanza = (k / "kconfig-qcom_fg.stanza").read_text()
    anchor = "config CHARGER_QCOM_SMB2"
    if anchor in t:
        t = t.replace(anchor, stanza + "\n" + anchor, 1)
    else:
        t += "\n" + stanza + "\n"
    kc.write_text(t)
mk = pathlib.Path("drivers/power/supply/Makefile")
m = mk.read_text()
if "qcom_fg.o" not in m:
    if not m.endswith("\n"):
        m += "\n"
    m += "obj-$(CONFIG_BATTERY_QCOM_FG)\t+= qcom_fg.o\n"
    mk.write_text(m)
PY
fi
test -f "$FG"
grep -q "config BATTERY_QCOM_FG" drivers/power/supply/Kconfig
grep -q "qcom_fg.o" drivers/power/supply/Makefile
echo "[k618] qcom_fg driver in place: $FG"

# --- 2. configuration ---------------------------------------------------------
mkdir -p "$OUT"
make O="$OUT" defconfig
FRAG_ARGS=()
for f in $FRAGMENTS; do
  test -f "$K618/$f" || { echo "missing fragment: $f" >&2; exit 1; }
  FRAG_ARGS+=("$K618/$f")
done
echo "[k618] fragments: $FRAGMENTS"
scripts/kconfig/merge_config.sh -m -O "$OUT" "$OUT/.config" "$K618/sdm845.config" "${FRAG_ARGS[@]}"
make O="$OUT" olddefconfig
make O="$OUT" kernelrelease | tee "$OUT/kernelrelease.txt"

if [ "${CONFIG_ONLY:-0}" = "1" ]; then
  echo "[k618] CONFIG_ONLY=1: stop after config (no build)"
  grep -E '^(# )?CONFIG_(SND|SND_SOC|SOUNDWIRE|SND_SOC_SDM845|SND_SOC_WCD934X|BT|BT_HCIUART|BT_HCIUART_QCA|BT_HCIUART_SERDEV|SERIAL_DEV_BUS|BT_QCA|NETFILTER_XT_TARGET_CT|NETFILTER_ADVANCED|IP_NF_RAW|IP6_NF_RAW|ATH10K|ATH10K_SNOC|QCOM_Q6V5_WCSS|QCOM_Q6V5_PAS|QCOM_Q6V5_ADSP|RFKILL|CFG80211|MAC80211|IPV6|IP6_NF_IPTABLES|SND_SOC_QCOM|SND_SOC_QDSP6)=' "$OUT/.config" || true
  exit 0
fi

# --- 3. build -----------------------------------------------------------------
if [ "$MODULES" = "1" ]; then
  make O="$OUT" -j"$JOBS" Image.gz qcom/sdm845-xiaomi-polaris.dtb modules
else
  make O="$OUT" -j"$JOBS" Image.gz qcom/sdm845-xiaomi-polaris.dtb
fi

# --- 4. sanity checks ---------------------------------------------------------
echo "[k618] key config:"
grep -E '^CONFIG_(ARCH_QCOM|DRM_MSM|DRM_PANEL_NOVATEK_NT35596S|RMI4_CORE|RMI4_I2C|SECURITY_SELINUX|AUDIT|ANDROID_BINDER_IPC|ANDROID_BINDERFS|EROFS_FS|BATTERY_QCOM_FG|CHARGER_QCOM_SMB2|QCOM_SPMI_RRADC|DM_VERITY|IP_NF_IPTABLES|IP6_NF_IPTABLES|NETFILTER_XT_TARGET_CT|LRU_GEN|UCLAMP_TASK|PSI|ZRAM|ZRAM_BACKEND_LZ4|TCP_CONG_BBR|F2FS_FS_COMPRESSION|ATH10K_SNOC|QCOM_Q6V5_WCSS|SND_SOC_SDM845|SND_SOC_WCD934X|BT_QCA)=' "$OUT/.config" || true
ls -l "$OUT/arch/arm64/boot/Image.gz" "$OUT/arch/arm64/boot/dts/qcom/sdm845-xiaomi-polaris.dtb"

# --- 5. collect ---------------------------------------------------------------
DIST="$ROOT/dist"
rm -rf "$DIST"
mkdir -p "$DIST"
cp "$OUT/arch/arm64/boot/Image.gz" "$DIST/Image.gz"
cp "$OUT/arch/arm64/boot/dts/qcom/sdm845-xiaomi-polaris.dtb" "$DIST/"
cp "$OUT/.config" "$DIST/kernel.config"
cp "$OUT/kernelrelease.txt" "$DIST/"
cp "$OUT/modules.order" "$DIST/modules.order" 2>/dev/null || true
[ -f "$OUT/modules.builtin" ] && cp "$OUT/modules.builtin" "$DIST/modules.builtin"
(cd "$DIST" && sha256sum Image.gz sdm845-xiaomi-polaris.dtb kernel.config > SHA256SUMS && cat SHA256SUMS)

if [ "$MODULES" = "1" ]; then
  MODSTAGE="$OUT/_modules_install"
  rm -rf "$MODSTAGE"; mkdir -p "$MODSTAGE"
  make O="$OUT" INSTALL_MOD_PATH="$MODSTAGE" INSTALL_MOD_STRIP=1 modules_install >/dev/null
  find "$MODSTAGE" -type l -name "build" -o -type l -name "source" | xargs -r rm -f
  DISTM="$ROOT/dist-modules"
  rm -rf "$DISTM"; mkdir -p "$DISTM"
  tar -C "$MODSTAGE" -czf "$DISTM/modules.tar.gz" lib
  ls -l "$DISTM/modules.tar.gz"
  (cd "$DISTM" && sha256sum modules.tar.gz > SHA256SUMS)
fi
echo "[k618] done"
