#!/usr/bin/env bash
set -euo pipefail

run_local_main() {
  local source_path script_dir
  [[ -z "${SBOX_REALITY_INSTALL_REF:-}" && -z "${SBOX_REALITY_INSTALL_SHA256:-}" ]] || return 1
  source_path="${BASH_SOURCE[0]:-}"
  [[ -n "$source_path" && -f "$source_path" ]] || return 1
  script_dir="$(cd -- "$(dirname -- "$source_path")" && pwd -P)"
  [[ -f "$script_dir/install.sh" ]] || return 1
  exec bash "$script_dir/install.sh" "$@"
}

echo "提示：reality.sh 已合并到统一安装脚本 install.sh。" >&2
run_local_main "$@" || true

install_ref="${SBOX_REALITY_INSTALL_REF:-main}"
expected_sha256="${SBOX_REALITY_INSTALL_SHA256:-}"
if [[ ! "$install_ref" =~ ^[A-Za-z0-9._/-]+$ ]] \
  || [[ "$install_ref" == *".."* || "$install_ref" == /* || "$install_ref" == */ ]]; then
  echo "错误：SBOX_REALITY_INSTALL_REF 格式无效" >&2
  exit 1
fi
if [[ -n "$expected_sha256" && ! "$expected_sha256" =~ ^[0-9A-Fa-f]{64}$ ]]; then
  echo "错误：SBOX_REALITY_INSTALL_SHA256 必须是 64 位十六进制 SHA-256" >&2
  exit 1
fi
command -v curl >/dev/null 2>&1 || {
  echo "错误：需要 curl" >&2
  exit 1
}

temporary_script="$(mktemp)"
trap 'rm -f -- "$temporary_script"' EXIT
curl -fsSL --retry 3 --retry-delay 2 --retry-all-errors \
  --connect-timeout 10 --max-time 60 \
  -o "$temporary_script" \
  "https://raw.githubusercontent.com/akaagiao1/sbox-reality/${install_ref}/install.sh"
if [[ -n "$expected_sha256" ]]; then
  printf '%s  %s\n' "$expected_sha256" "$temporary_script" | sha256sum -c - >/dev/null || {
    echo "错误：install.sh SHA-256 校验失败" >&2
    exit 1
  }
fi
bash "$temporary_script" "$@"
