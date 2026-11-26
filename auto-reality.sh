#!/usr/bin/env bash
# 自动筛选邻居域名, 并用推荐域名安装 sing-box 的 AnyTLS + VLESS REALITY。
#
# 用法 (在 Linux VPS 上, root):
#   bash auto-reality.sh                              # 扫描后装 AnyTLS + VLESS
#   bash auto-reality.sh --mode anytls                 # 只装 AnyTLS + REALITY
#   bash auto-reality.sh --mode vless                  # 只装 VLESS + REALITY
#   bash auto-reality.sh --csv file.csv                # 用已有扫描结果, 跳过扫描
#   bash auto-reality.sh --mode anytls --csv file.csv
#   bash auto-reality.sh -- --warp-rules youtube       # 透传额外参数给 install.sh
#
# 流程: 扫本机公网 IPv4 所在 /23 → RealityChecker 筛选 → 握手最快的合格域名
# 做 AnyTLS 和 VLESS 的 dest/SNI, 再调 install.sh 装好。没有合格域名就停,
# 不退回默认域名 (install.sh 默认是 www.apple.com)。重复运行会按 install.sh
# 的增量规则刷新两个 Reality 入站, 不会覆盖其他已装协议。
#
# 扫描脚本来自 xray-reality-onekey 仓库的固定版本 (单点维护, 不用两边改):
# 扫描器/检测器是 glibc 链接的, Alpine 上跑要装 gcompat, 缺 python3 也会
# 自动装, 这些都在扫描脚本里处理 (Alpine 走 apk, Debian/Ubuntu 走 apt)。
set -Eeuo pipefail

error() { printf '[错误] %s\n' "$*" >&2; exit 1; }

usage() {
  printf '%s\n' \
    '用法: bash auto-reality.sh [--mode anytls,vless] [--csv 已有扫描结果.csv] [-- install.sh额外参数...]' \
    '默认在本机扫描公网 IPv4 所在 /23, 用推荐域名安装 AnyTLS + VLESS REALITY。' \
    '--mode 只接受 anytls / vless (1 = anytls, 3 = vless), 其他协议请直接用 install.sh 装。' \
    '--csv 使用已有扫描结果, 跳过扫描。无合格候选时停止, 不自动安装。' \
    '-- 之后的参数会原样透传给 install.sh（例如 -- --warp-rules youtube）。'
}

# ---- 参数: --mode、--csv 及 -- 透传参数 ----
modes="anytls,vless"
csv=""
extra_install_args=()
while (( $# )); do
  case "$1" in
    -h|--help)
      usage
      exit 0
      ;;
    --mode)
      shift; [[ $# -gt 0 ]] || error '--mode 需要值, 如 --mode anytls 或 --mode anytls,vless'
      modes="$1"
      ;;
    --csv)
      shift; [[ $# -gt 0 ]] || error '--csv 需要文件路径'
      csv="$1"
      ;;
    --)
      shift
      extra_install_args=("$@")
      break
      ;;
    *) error "未知参数: $1, 请用 --help 查看用法" ;;
  esac
  shift
done

# --mode 只接受 Reality 协议: 名字或菜单编号, 中英文标点均兼容
modes="${modes//，/,}"
modes="${modes//、/,}"
modes="${modes//;/,}"
modes="${modes// /,}"
has_anytls=0
has_vless=0
IFS=',' read -r -a mode_items <<< "$modes"
if (( ${#mode_items[@]} > 0 )); then
  for item in "${mode_items[@]}"; do
    [[ -n "$item" ]] || continue
    item="$(printf '%s' "$item" | tr '[:upper:]' '[:lower:]')"
    case "$item" in
      anytls|1) has_anytls=1 ;;
      vless|3) has_vless=1 ;;
      *) error "扫描只给 Reality 协议挑域名, --mode 里不能有 $item (hy2 / snell / ss2022 / direct 请直接用 install.sh 装)" ;;
    esac
  done
fi
modes=""
(( has_anytls )) && modes="anytls"
(( has_vless )) && modes="${modes:+$modes,}vless"
[[ -n "$modes" ]] || error '--mode 不能为空'

if [[ -n "$csv" ]]; then
  [[ -f "$csv" && -r "$csv" ]] || error "CSV 文件不存在或不可读: $csv (先跑扫描生成, 或确认路径)"
  csv="$(cd -- "$(dirname -- "$csv")" && pwd -P)/$(basename -- "$csv")"
fi

[[ $(uname -s) == Linux ]] || error '需要 Linux (Debian / Ubuntu / Alpine)。'
[[ $(id -u) == 0 ]] || error '请以 root 运行此脚本。'
command -v curl >/dev/null 2>&1 || error '需要 curl；请先安装 curl 和 ca-certificates。'

workdir=$(mktemp -d "${TMPDIR:-/tmp}/sbox-auto-reality.XXXXXXXX") || error '无法创建临时目录。'
trap 'rm -rf -- "$workdir"' EXIT

# 扫描脚本固定版本 (xray-reality-onekey, 含 Alpine 的 python3/gcompat 自动安装)
scan_base='https://raw.githubusercontent.com/akaagiao1/xray-reality-onekey/25f84f02c416e2c0f2bf89702abf2f11465e1dcb'
printf '[1/3] 下载扫描脚本...\n'
curl -fsSL --retry 3 --retry-delay 2 --retry-all-errors \
  --connect-timeout 15 --max-time 60 \
  -o "$workdir/scan-neighbors.sh" "$scan_base/scan-neighbors.sh" || error '扫描脚本下载失败。'

printf '[2/3] 扫描和筛选候选域名...\n'
if [[ -n "$csv" ]]; then
  (cd "$workdir" && bash ./scan-neighbors.sh --csv "$csv" --recommend-file "$workdir/recommended.txt") || error '候选检测失败，已停止安装。'
else
  printf '注意：将从本机扫描公网 IP 所在的 /23；仅扫描获授权的网段。\n'
  (cd "$workdir" && bash ./scan-neighbors.sh --recommend-file "$workdir/recommended.txt") || error '扫描或检测失败，已停止安装。'
fi
[[ -s "$workdir/recommended.txt" ]] || error '没有符合条件的推荐域名，已停止安装。'
selected=""
IFS= read -r selected < "$workdir/recommended.txt" || [[ -n "$selected" ]] || error '无法读取推荐域名。'
selected="${selected%$'\r'}"
[[ $selected =~ ^[a-zA-Z0-9]([a-zA-Z0-9.-]*[a-zA-Z0-9])?$ && $selected == *.* && $selected != *..* ]] || error '推荐域名格式无效，已停止安装。'

printf '[3/3] 采用推荐域名 %s，安装 %s ...\n' "$selected" "$modes"
install_script=""
source_path="${BASH_SOURCE[0]:-}"
if [[ -z "${SBOX_REALITY_INSTALL_REF:-}" && -z "${SBOX_REALITY_INSTALL_SHA256:-}" \
  && -n "$source_path" && -f "$source_path" ]]; then
  script_dir="$(cd -- "$(dirname -- "$source_path")" && pwd -P)"
  [[ -f "$script_dir/install.sh" ]] && install_script="$script_dir/install.sh"
fi

if [[ -z "$install_script" ]]; then
  install_ref="${SBOX_REALITY_INSTALL_REF:-main}"
  expected_sha256="${SBOX_REALITY_INSTALL_SHA256:-}"
  if [[ ! "$install_ref" =~ ^[A-Za-z0-9._/-]+$ ]] \
    || [[ "$install_ref" == *".."* || "$install_ref" == /* || "$install_ref" == */ ]]; then
    error 'SBOX_REALITY_INSTALL_REF 格式无效'
  fi
  if [[ -n "$expected_sha256" && ! "$expected_sha256" =~ ^[0-9A-Fa-f]{64}$ ]]; then
    error 'SBOX_REALITY_INSTALL_SHA256 必须是 64 位十六进制 SHA-256'
  fi
  install_script="$workdir/install.sh"
  curl -fsSL --retry 3 --retry-delay 2 --retry-all-errors \
    --connect-timeout 10 --max-time 60 \
    -o "$install_script" \
    "https://raw.githubusercontent.com/akaagiao1/sbox-reality/${install_ref}/install.sh" || error '安装脚本下载失败。'
  if [[ -n "$expected_sha256" ]]; then
    printf '%s  %s\n' "$expected_sha256" "$install_script" | sha256sum -c - >/dev/null || error 'install.sh SHA-256 校验失败'
  fi
fi

# --domain 同时定 AnyTLS 和 VLESS 的 dest/SNI; 端口不指定, install.sh 自动挑未占用高端口;
# -y 跳过交互提示。已有配置时按 install.sh 的增量规则刷新两个 Reality 入站。
if (( ${#extra_install_args[@]} > 0 )); then
  bash "$install_script" --mode "$modes" --domain "$selected" -y "${extra_install_args[@]}" || error '安装失败，请检查上面的错误。'
else
  bash "$install_script" --mode "$modes" --domain "$selected" -y || error '安装失败，请检查上面的错误。'
fi
printf '安装完成，推荐域名：%s，协议：%s\n' "$selected" "$modes"
