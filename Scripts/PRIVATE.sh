#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-only
#
# PRIVATE.sh - VIKINGYFY/OpenONU-CI 原生基线上的 AN4475-G2 增量。
#
# 由上游 Scripts/Packages.sh 在 feeds update/install 之后 source；
# 运行目录为 PonWrt 源码根目录。这里不替换 VIKINGYFY 的主题、LuCI 集合或
# GENERAL.txt 服务默认值，只补 AN4475-G2 必需的：
#   1. ONU/PON 状态界面；
#   2. IPTV/组播；
#   3. Mesh 组网；
#   4. FTTR 下行控制面与 MT7990 WiFi/NPU 固件。

set -euo pipefail

WORKSPACE="${GITHUB_WORKSPACE:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
PKG_DIR="package/custom"
QWE_PONWRT_SHA="ff653d31ce61e786e2866a132a1660554afd99e9"
FTTR_PPE_SHA="4597ae8ff58f2e6545df736d4d50575345cc4520"
FTTR_PATCH="$WORKSPACE/patches/fttr/4597ae8-fttr-ppe.patch"
FTTR_PATCH_MARKER="target/linux/airoha/patches-6.18/933-net-airoha-fttr-direction-admission.patch"

case "${WRT_CONFIG:-}" in
    AN4475-G2|AIROHA-AN7581) ;;
    *)
        echo "[private-addons] WRT_CONFIG=${WRT_CONFIG:-unknown}，跳过 AN4475 增量"
        return 0 2>/dev/null || exit 0
        ;;
esac

mkdir -p "$PKG_DIR"
TMP_ROOT="$(mktemp -d)"
trap 'rm -rf "$TMP_ROOT"' EXIT

log() { echo "[private-addons] $*"; }
die() { echo "::error::$*" >&2; exit 1; }

clone_repo() {
    local url="$1" dest="$2" branch="${3:-}"
    log "clone ${url} (${branch:-default})"
    if [ -n "$branch" ]; then
        git clone --depth 1 --single-branch --branch "$branch" "$url" "$dest"
    else
        git clone --depth 1 "$url" "$dest"
    fi
}

copy_pkg() {
    local src="$1" dst="$2"
    [ -f "$src/Makefile" ] || die "$src/Makefile 不存在，包无法进入索引"
    rm -rf "$PKG_DIR/$dst"
    cp -a "$src" "$PKG_DIR/$dst"
    rm -rf "$PKG_DIR/$dst/.git"
    log "已拷贝 $dst"
}

ensure_buildpackage_marker() {
    local mk="$1"
    if [ -f "$mk" ] && ! grep -qE 'call[[:space:]]+(Build/DefaultTargets|BuildPackage|BuildContainer|BuildCompose|KernelPackage)' "$mk"; then
        printf '\n# call BuildPackage - OpenWrt buildroot signature\n' >> "$mk"
        log "已补 BuildPackage 扫描标记: $mk"
    fi
}

# ---------------------------------------------------------------------------
# 0. FTTR PPE / 802.1ad / flowtable 补丁。
#    首选 LazuliKao/ponwrt@feat/fttr-ppe（提交 4597ae8），补丁已在树内；
#    若使用兼容的其他源码树，则尝试应用 CI 仓内归档的同一补丁。
# ---------------------------------------------------------------------------
if [ -f "$FTTR_PATCH_MARKER" ]; then
    log "FTTR PPE 补丁已在源码树中"
else
    [ -f "$FTTR_PATCH" ] || die "缺少 FTTR PPE 补丁归档: $FTTR_PATCH"
    if git apply --check "$FTTR_PATCH" 2>/dev/null; then
        git apply --whitespace=nowarn "$FTTR_PATCH"
        log "已应用 FTTR PPE 补丁 $FTTR_PPE_SHA"
    else
        die "FTTR PPE 补丁不能应用到当前源码；请使用 LazuliKao/ponwrt@feat/fttr-ppe ($FTTR_PPE_SHA)"
    fi
fi

# ---------------------------------------------------------------------------
# 1. PON 状态卡片与定制 IGMP Proxy LuCI。
#    luci-app-pon / luci-app-iptv 由 pbs05 pon_userspace feed 提供；
#    igmpproxy / rtp2httpd 由 ImmortalWrt feeds 提供。
# ---------------------------------------------------------------------------
clone_repo "https://github.com/qwe-qaq/luci-app" "$TMP_ROOT/luci-app" main
copy_pkg "$TMP_ROOT/luci-app/luci-app-pon-status" "luci-app-pon-status"
copy_pkg "$TMP_ROOT/luci-app/luci-app-igmpproxy" "luci-app-igmpproxy"

# ---------------------------------------------------------------------------
# 2. ZMesh：主控/LuCI + 受控节点 Agent。
# ---------------------------------------------------------------------------
clone_repo "https://github.com/xxxpush/xxmesh" "$TMP_ROOT/xxmesh" main
copy_pkg "$TMP_ROOT/xxmesh/zmesh" "zmesh"
copy_pkg "$TMP_ROOT/xxmesh/luci-app-zmesh" "luci-app-zmesh"
ensure_buildpackage_marker "$PKG_DIR/luci-app-zmesh/Makefile"

clone_repo "https://github.com/xxxpush/xxmesh-agent" "$TMP_ROOT/xxmesh-agent" main
copy_pkg "$TMP_ROOT/xxmesh-agent/zmesh-agent" "zmesh-agent"

# ---------------------------------------------------------------------------
# 3. AN4475-G2 FTTR 下行控制面与 WiFi 7/NPU 固件。
# ---------------------------------------------------------------------------
clone_repo "https://github.com/LazuliKao/openwrt-fttr" "$TMP_ROOT/openwrt-fttr" main
copy_pkg "$TMP_ROOT/openwrt-fttr/fiberhome-fsl" "fiberhome-fsl"

FTTR_TOOLS_SRC=""
for cand in fttr fttr-tools h3c-fttr-tools openwrt-fttr; do
    if [ -f "$TMP_ROOT/openwrt-fttr/$cand/Makefile" ]; then
        FTTR_TOOLS_SRC="$cand"
        break
    fi
done
[ -n "$FTTR_TOOLS_SRC" ] || die "openwrt-fttr 仓库中未找到 fttr 用户态包目录"
copy_pkg "$TMP_ROOT/openwrt-fttr/$FTTR_TOOLS_SRC" "openwrt-fttr"

clone_repo "https://github.com/LazuliKao/luci-app-fttr" "$TMP_ROOT/luci-app-fttr" package
[ -d "$TMP_ROOT/luci-app-fttr/htdocs/luci-static/resources/view/fttr" ] || \
    die "luci-app-fttr package 分支内容不完整"
copy_pkg "$TMP_ROOT/luci-app-fttr" "luci-app-fttr"
ensure_buildpackage_marker "$PKG_DIR/luci-app-fttr/Makefile"

# MT7990 WiFi/NPU 固件：从已验证的 qwe-qaq/ponwrt 固定提交稀疏取出。
QWE_PONWRT_DIR="$TMP_ROOT/qwe-ponwrt"
git clone --filter=blob:none --no-checkout \
    "https://github.com/qwe-qaq/ponwrt" "$QWE_PONWRT_DIR"
git -C "$QWE_PONWRT_DIR" sparse-checkout init --cone
git -C "$QWE_PONWRT_DIR" sparse-checkout set \
    package/firmware/airoha-en7581-mt7990-npu-firmware
git -C "$QWE_PONWRT_DIR" fetch --depth 1 origin "$QWE_PONWRT_SHA"
git -C "$QWE_PONWRT_DIR" checkout --detach FETCH_HEAD
copy_pkg \
    "$QWE_PONWRT_DIR/package/firmware/airoha-en7581-mt7990-npu-firmware" \
    "airoha-en7581-mt7990-npu-firmware"

# ---------------------------------------------------------------------------
# 4. Rust 预编译工具链兼容。
# ---------------------------------------------------------------------------
if [ -f include/rust-values.mk ] && \
   grep -q '!USE_RUST_TOOLCHAIN:rust/host' include/rust-values.mk; then
    sed -i 's#!USE_RUST_TOOLCHAIN:rust/host##g' include/rust-values.mk
    log "已摘除 rust-values.mk 中预编译模式无效的 rust/host 条件依赖"
fi

# ---------------------------------------------------------------------------
# 5. 生成上游 Settings.sh 会自动追加的 Config/PRIVATE.txt。
#    全局包进入唯一选中的 AN4475 rootfs；WiFi/FTTR 同时使用 per-device
#    PACKAGES，保持与上游多 profile 机制一致。
# ---------------------------------------------------------------------------
mkdir -p "$WORKSPACE/Config"
cat > "$WORKSPACE/Config/PRIVATE.txt" <<'EOF'

# ===== AN4475-G2 PRIVATE：PON/ONU =====
CONFIG_PACKAGE_kmod-airoha-xpon=y
CONFIG_PACKAGE_kmod-airoha-pon-frontend=y
CONFIG_PACKAGE_kmod-airoha-paged-bosa=y
CONFIG_PACKAGE_airoha-pond=y
CONFIG_PACKAGE_airoha-ponctl=y
CONFIG_PACKAGE_luci-app-pon=y
CONFIG_PACKAGE_luci-i18n-pon-zh-cn=y
CONFIG_PACKAGE_luci-app-pon-status=y

# ===== IPTV / 组播 =====
CONFIG_PACKAGE_luci-app-iptv=y
CONFIG_PACKAGE_luci-i18n-iptv-zh-cn=y
CONFIG_PACKAGE_igmpproxy=y
CONFIG_PACKAGE_luci-app-igmpproxy=y
CONFIG_PACKAGE_rtp2httpd=y
CONFIG_PACKAGE_luci-app-rtp2httpd=y

# ===== Mesh 组网 =====
CONFIG_PACKAGE_ip-bridge=y
CONFIG_PACKAGE_rpcd-mod-ucode=y
CONFIG_PACKAGE_zmeshd-ir=y
CONFIG_PACKAGE_zmeshd=y
CONFIG_PACKAGE_zmesh-ctl=y
CONFIG_PACKAGE_luci-app-zmesh=y
CONFIG_ZMESH_BUILD_FULL=y
CONFIG_ZMESH_ENABLE_DLOPEN=y
CONFIG_PACKAGE_zmesh-agent=y
CONFIG_ZMESH_AGENT_MOD_ZWRT=y

# ===== WiFi 7 / MT7990 + NPU 固件（单机型直接内建，便于 manifest 核验） =====
CONFIG_PACKAGE_kmod-mt76-core=y
CONFIG_PACKAGE_kmod-mt76-connac=y
CONFIG_PACKAGE_kmod-mt7996e=y
CONFIG_PACKAGE_kmod-mt7990-firmware=y
CONFIG_PACKAGE_airoha-en7581-mt7990-npu-firmware=y

# ===== FTTR 下行控制面（单机型直接内建，便于 manifest 核验） =====
CONFIG_PACKAGE_kmod-fiberhome-fsl=y
CONFIG_PACKAGE_openwrt-fttr=y
CONFIG_PACKAGE_luci-app-fttr=y
CONFIG_PACKAGE_luci-i18n-fttr-zh-cn=y

# 只保留 AN4475 Rust backend，关闭 H3C FPGA backend。
# CONFIG_FTTR_PLATFORM_H3C_HM2004_DU is not set
CONFIG_FTTR_PLATFORM_FIBERHOME_AN4475_G2=y
# CONFIG_FTTR_PLATFORM_TIANYI_TYFZA1 is not set
CONFIG_FTTR_DEVICE_HL202=y
CONFIG_FTTR_DEVICE_HWTC=y
CONFIG_FTTR_DEVICE_STAR=y
CONFIG_FTTR_DEVICE_ZTE=y
CONFIG_FTTR_DEVICE_SCTY=y
CONFIG_FTTR_DEVICE_FIBERHOME=y
CONFIG_FTTR_DEVICE_REALTEK=y
# CONFIG_FTTR_DEVICE_UMZQ is not set
# CONFIG_FTTR_DEVICE_CMIOT is not set
# CONFIG_FTTR_DEVICE_BCM68252 is not set
# CONFIG_FTTR_SMARTLINK is not set
CONFIG_FTTR_ACS=y
CONFIG_FTTR_MQTT=y
CONFIG_FTTR_NPU=y
CONFIG_FTTR_MIMALLOC=y

CONFIG_TARGET_DEVICE_PACKAGES_airoha_an7581_DEVICE_fiberhome_an4475-g2="kmod-mt7996e kmod-mt7990-firmware airoha-en7581-mt7990-npu-firmware kmod-fiberhome-fsl openwrt-fttr luci-app-fttr luci-i18n-fttr-zh-cn"
EOF

log "已生成 Config/PRIVATE.txt (WRT_CONFIG=${WRT_CONFIG:-unknown})"
