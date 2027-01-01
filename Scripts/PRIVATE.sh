#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-only
#
# PRIVATE.sh - VIKINGYFY/OpenONU-CI 最小驱动/功能补充钩子。
#
# 由上游 Scripts/Packages.sh 在 feeds update/install 之后 source，
# 运行目录为 ponwrt 源码根目录。只补充以下几类：
#   1. ONU/PON 状态界面补充包；
#   2. IPTV（定制 igmpproxy LuCI；其余包来自现有 feeds）；
#   3. ZMesh / EasyMesh 组网；
#   4. FiberHome AN4475-G2 的 FTTR 下行控制面与 MT7990 WiFi/NPU 包。
#
# 不引入主题、代理插件等与上述目标无关的第三方仓库。

set -euo pipefail

WORKSPACE="${GITHUB_WORKSPACE:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
PKG_DIR="package/custom"
QWE_PONWRT_SHA="ff653d31ce61e786e2866a132a1660554afd99e9"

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
# 1+2. qwe-qaq/luci-app：PON 光模块卡片、定制 IGMP Proxy 界面
# ---------------------------------------------------------------------------
clone_repo "https://github.com/qwe-qaq/luci-app" "$TMP_ROOT/luci-app" main
copy_pkg "$TMP_ROOT/luci-app/luci-app-pon-status" "luci-app-pon-status"
copy_pkg "$TMP_ROOT/luci-app/luci-app-igmpproxy" "luci-app-igmpproxy"

# ---------------------------------------------------------------------------
# 3. ZMesh：主控/LuCI + 受控节点 Agent
# ---------------------------------------------------------------------------
clone_repo "https://github.com/xxxpush/xxmesh" "$TMP_ROOT/xxmesh" main
copy_pkg "$TMP_ROOT/xxmesh/zmesh" "zmesh"
copy_pkg "$TMP_ROOT/xxmesh/luci-app-zmesh" "luci-app-zmesh"
ensure_buildpackage_marker "$PKG_DIR/luci-app-zmesh/Makefile"

clone_repo "https://github.com/xxxpush/xxmesh-agent" "$TMP_ROOT/xxmesh-agent" main
copy_pkg "$TMP_ROOT/xxmesh-agent/zmesh-agent" "zmesh-agent"

# ---------------------------------------------------------------------------
# 4. 仅 AN7581 / AN4475-G2 需要的 FTTR 与 WiFi 7 外部包
# ---------------------------------------------------------------------------
if [ "${WRT_CONFIG:-}" = "AIROHA-AN7581" ]; then
    # FTTR 后端：fiberhome-fsl 内核驱动 + openwrt-fttr 用户态。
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

    # FTTR LuCI（package 分支是 CI 生成的完整包，前端文件已提交）。
    clone_repo "https://github.com/LazuliKao/luci-app-fttr" "$TMP_ROOT/luci-app-fttr" package
    [ -d "$TMP_ROOT/luci-app-fttr/htdocs/luci-static/resources/view/fttr" ] || \
        die "luci-app-fttr package 分支内容不完整"
    copy_pkg "$TMP_ROOT/luci-app-fttr" "luci-app-fttr"
    ensure_buildpackage_marker "$PKG_DIR/luci-app-fttr/Makefile"

    # MT7990 WiFi/NPU 固件：pbs05 主仓当前只有 MT7916 NPU 固件；
    # 从 qwe-qaq/ponwrt 固定提交稀疏取出，避免整仓下载。
    # 注意：git clone --branch <sha> 不接受裸 commit SHA，必须先 fetch 再 checkout。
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
else
    log "WRT_CONFIG=${WRT_CONFIG:-unknown}，跳过 AN4475 专属 FTTR/WiFi 外部包"
fi

# ---------------------------------------------------------------------------
# 5. Rust 预编译工具链兼容。
#
# VIKINGYFY 的 AIROHA 配置启用 CONFIG_RUST_TOOLCHAIN_PREBUILT；新 Rust 布局的
# rust-values.mk 仍保留 !USE_RUST_TOOLCHAIN:rust/host 条件依赖，但该模式下
# 不存在名为 rust/host 的包，会在包索引阶段报 build dependency 不存在。
# cargo/rustc/std 已由 tools/rust 与预编译工具链提供，摘除该无效 token。
# ---------------------------------------------------------------------------
if [ -f include/rust-values.mk ] && \
   grep -q '!USE_RUST_TOOLCHAIN:rust/host' include/rust-values.mk; then
    sed -i 's#!USE_RUST_TOOLCHAIN:rust/host##g' include/rust-values.mk
    log "已摘除 rust-values.mk 中预编译模式无效的 rust/host 条件依赖"
fi

# ---------------------------------------------------------------------------
# 6. 生成 Settings.sh 会自动追加的 Config/PRIVATE.txt。
#    通用功能对 AN7581/AN7583 生效；AN4475 专属包通过 per-device packages
#    只进入 fiberhome_an4475-g2 镜像，避免污染其他机型。
# ---------------------------------------------------------------------------
mkdir -p "$WORKSPACE/Config"
cat > "$WORKSPACE/Config/PRIVATE.txt" <<'EOF'

# ===== PRIVATE.sh: ONU/PON、IPTV、Mesh 通用补充 =====
CONFIG_PACKAGE_luci-app-pon=y
CONFIG_PACKAGE_luci-i18n-pon-zh-cn=y
CONFIG_PACKAGE_luci-app-pon-status=y

CONFIG_PACKAGE_luci-app-iptv=y
CONFIG_PACKAGE_luci-i18n-iptv-zh-cn=y
CONFIG_PACKAGE_igmpproxy=y
CONFIG_PACKAGE_luci-app-igmpproxy=y
CONFIG_PACKAGE_rtp2httpd=y
CONFIG_PACKAGE_luci-app-rtp2httpd=y
CONFIG_PACKAGE_luci-i18n-rtp2httpd-zh-cn=y

CONFIG_PACKAGE_ip-bridge=y
CONFIG_PACKAGE_rpcd-mod-ucode=y
CONFIG_PACKAGE_zmeshd-ir=y
CONFIG_PACKAGE_zmeshd=y
CONFIG_PACKAGE_zmesh-ctl=y
CONFIG_PACKAGE_luci-app-zmesh=y
CONFIG_PACKAGE_luci-i18n-zmesh-zh-cn=y
CONFIG_ZMESH_BUILD_FULL=y
CONFIG_ZMESH_ENABLE_DLOPEN=y
CONFIG_PACKAGE_zmesh-agent=y
CONFIG_ZMESH_AGENT_MOD_ZWRT=y
EOF

if [ "${WRT_CONFIG:-}" = "AIROHA-AN7581" ]; then
    cat >> "$WORKSPACE/Config/PRIVATE.txt" <<'EOF'

# ===== AN4475-G2 专属：WiFi 7 + FTTR 下行控制面 =====
# 先以模块形式编入；TARGET_DEVICE_PACKAGES 决定实际装入 AN4475 镜像。
CONFIG_PACKAGE_kmod-mt76-core=m
CONFIG_PACKAGE_kmod-mt76-connac=m
CONFIG_PACKAGE_kmod-mt7996e=m
CONFIG_PACKAGE_kmod-mt7990-firmware=m
CONFIG_PACKAGE_airoha-en7581-mt7990-npu-firmware=m

CONFIG_PACKAGE_kmod-fiberhome-fsl=m
CONFIG_PACKAGE_openwrt-fttr=m
CONFIG_PACKAGE_luci-app-fttr=m
CONFIG_PACKAGE_luci-i18n-fttr-zh-cn=m

# FTTR Cargo features：只保留 AN4475 平台后端，关闭 H3C FPGA 后端。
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
fi

log "已生成 Config/PRIVATE.txt (WRT_CONFIG=${WRT_CONFIG:-unknown})"
