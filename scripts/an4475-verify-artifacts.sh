#!/usr/bin/env bash
# AN4475-G2 产物与功能包清单硬校验。
# 用法: an4475-verify-artifacts.sh <profile> <firmware_dir> <report_md> [github_step_summary]
set -euo pipefail

PROFILE="${1:-}"
FW_DIR="${2:-}"
REPORT="${3:-}"
SUMMARY="${4:-}"

if [[ -z "$PROFILE" || -z "$FW_DIR" || -z "$REPORT" ]]; then
  echo "usage: $0 <profile> <firmware_dir> <report_md> [summary_md]" >&2
  exit 2
fi

if [[ "$PROFILE" != "fiberhome_an4475-g2" ]]; then
  echo "::error::拒绝校验非 AN4475-G2 profile: $PROFILE"
  exit 2
fi

if [[ ! -d "$FW_DIR" ]]; then
  echo "::error::固件目录不存在: $FW_DIR"
  exit 2
fi

cd "$FW_DIR"

MANIFEST="$(find . -maxdepth 1 -type f -name "*${PROFILE}.manifest" | sort | tail -1 || true)"
SYSUPG="$(find . -maxdepth 1 -type f -name '*-squashfs-sysupgrade*.itb' ! -name '*initramfs*' | sort | tail -1 || true)"
INITRAMFS="$(find . -maxdepth 1 -type f -name '*-initramfs-recovery*.itb' | sort | tail -1 || true)"

ERRORS=()
MISSING=()

if [[ -z "$MANIFEST" ]]; then
  ERRORS+=("缺少 ${PROFILE}.manifest")
fi
if [[ -z "$SYSUPG" ]]; then
  ERRORS+=("缺少 *-squashfs-sysupgrade*.itb")
fi

declare -A VERSION=()
MANIFEST_LINES=0
if [[ -n "$MANIFEST" && -f "$MANIFEST" ]]; then
  while IFS= read -r raw || [[ -n "$raw" ]]; do
    line="${raw%$'\r'}"
    [[ "$line" == *" - "* ]] || continue
    name="${line%% - *}"
    ver="${line#* - }"
    [[ -n "$name" ]] || continue
    VERSION["$name"]="$ver"
    MANIFEST_LINES=$((MANIFEST_LINES + 1))
  done < "$MANIFEST"
fi

# 只列用户明确要求补充的五类；这些包必须出现在最终 rootfs manifest 中。
PKG_GROUPS=(
  "PON/ONU 与光器件|kmod-airoha-xpon kmod-airoha-pon-frontend kmod-airoha-paged-bosa airoha-pond airoha-ponctl luci-app-pon luci-app-pon-status"
  "FTTR 下行控制面|kmod-fiberhome-fsl openwrt-fttr luci-app-fttr"
  "WiFi 7 / MT7990|kmod-mt7996e kmod-mt7990-firmware airoha-en7581-mt7990-npu-firmware"
  "IPTV / 组播|luci-app-iptv igmpproxy luci-app-igmpproxy rtp2httpd luci-app-rtp2httpd"
  "Mesh 组网|ip-bridge zmeshd zmeshd-ir zmesh-ctl luci-app-zmesh zmesh-agent"
)

PACKAGE_ROWS=""
PACKAGE_COUNT=0
FOUND_COUNT=0
for group in "${PKG_GROUPS[@]}"; do
  label="${group%%|*}"
  pkgs="${group#*|}"
  for pkg in $pkgs; do
    PACKAGE_COUNT=$((PACKAGE_COUNT + 1))
    if [[ -n "${VERSION[$pkg]:-}" ]]; then
      FOUND_COUNT=$((FOUND_COUNT + 1))
      PACKAGE_ROWS+="| ${label} | \`${pkg}\` | ${VERSION[$pkg]} | ✅ |"$'\n'
    else
      MISSING+=("$pkg")
      PACKAGE_ROWS+="| ${label} | \`${pkg}\` | — | ❌ 缺失 |"$'\n'
    fi
  done
done

IMAGE_ROWS=""
SYSUPG_SHA=""
SYSUPG_SIZE=""
SYSUPG_MAGIC=""
if [[ -n "$SYSUPG" && -f "$SYSUPG" ]]; then
  SYSUPG_SIZE="$(stat -c%s "$SYSUPG")"
  SYSUPG_SHA="$(sha256sum "$SYSUPG" | awk '{print $1}')"
  SYSUPG_MAGIC="$(od -An -tx1 -N4 "$SYSUPG" | tr -d ' \n')"
  if [[ "$SYSUPG_MAGIC" != "d00dfeed" ]]; then
    ERRORS+=("sysupgrade FIT 魔数异常: ${SYSUPG_MAGIC}（应为 d00dfeed）")
  fi
  if (( SYSUPG_SIZE < 10485760 )); then
    ERRORS+=("sysupgrade 镜像过小: ${SYSUPG_SIZE} B（低于 10 MiB，疑似未编入 rootfs）")
  fi
  IMAGE_ROWS+="| sysupgrade | \`${SYSUPG#./}\` | ${SYSUPG_SIZE} B | \`${SYSUPG_SHA:0:16}…\` | ${SYSUPG_MAGIC} |"$'\n'
fi

if [[ -n "$INITRAMFS" && -f "$INITRAMFS" ]]; then
  INIT_SIZE="$(stat -c%s "$INITRAMFS")"
  INIT_SHA="$(sha256sum "$INITRAMFS" | awk '{print $1}')"
  INIT_MAGIC="$(od -An -tx1 -N4 "$INITRAMFS" | tr -d ' \n')"
  if [[ "$INIT_MAGIC" != "d00dfeed" ]]; then
    ERRORS+=("initramfs FIT 魔数异常: ${INIT_MAGIC}")
  fi
  IMAGE_ROWS+="| initramfs recovery | \`${INITRAMFS#./}\` | ${INIT_SIZE} B | \`${INIT_SHA:0:16}…\` | ${INIT_MAGIC} |"$'\n'
fi

{
  echo "### AN4475-G2 产物核验"
  echo ""
  echo "- Manifest 包数量：${MANIFEST_LINES}"
  echo "- 指定功能包：${FOUND_COUNT}/${PACKAGE_COUNT} 已进入最终镜像"
  if (( ${#ERRORS[@]} == 0 )); then
    echo "- 镜像结构：✅ FIT 魔数与大小阈值通过"
  else
    echo "- 镜像结构：❌ ${#ERRORS[@]} 项异常"
  fi
  echo ""
  echo "| 用途 | 文件 | 大小 | SHA256 前缀 | FIT |"
  echo "|---|---|---:|---|---|"
  printf '%s' "$IMAGE_ROWS"
  echo ""
  echo "### PON / FTTR / WiFi / IPTV / Mesh 清单"
  echo ""
  echo "| 分类 | 包 | 版本 | 状态 |"
  echo "|---|---|---|---|"
  printf '%s' "$PACKAGE_ROWS"
  echo ""
  if (( ${#MISSING[@]} > 0 )); then
    echo "> ❌ 以下包未出现在 manifest：${MISSING[*]}"
  else
    echo "> ✅ PON/ONU、FTTR、WiFi、IPTV、Mesh 指定包均已进入最终 manifest。"
  fi
  if (( ${#ERRORS[@]} > 0 )); then
    echo ">"
    for err in "${ERRORS[@]}"; do
      echo "> ❌ ${err}"
    done
  fi
} > "$REPORT"

cat "$REPORT"
if [[ -n "$SUMMARY" ]]; then
  cat "$REPORT" >> "$SUMMARY"
fi

if (( ${#MISSING[@]} > 0 )); then
  echo "::error::manifest 缺少指定功能包: ${MISSING[*]}"
fi
if (( ${#ERRORS[@]} > 0 )); then
  for err in "${ERRORS[@]}"; do
    echo "::error::${err}"
  done
fi
if (( ${#MISSING[@]} > 0 || ${#ERRORS[@]} > 0 )); then
  exit 1
fi

echo "AN4475 artifact verification passed."
