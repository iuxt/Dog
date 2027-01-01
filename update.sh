#!/bin/bash

set -euo pipefail

if [ "$#" -ne 0 ]; then
    printf '用法：%s\n' "$0" >&2
    exit 2
fi

if [ "$(uname -s)" != "Darwin" ]; then
    printf '错误：此脚本只能在 macOS 上运行。\n' >&2
    exit 1
fi

script_dir="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
karabiner_config="${DOG_KARABINER_CONFIG:-$HOME/.config/karabiner/karabiner.json}"
assets_dir="${DOG_KARABINER_ASSETS_DIR:-$HOME/.config/karabiner/assets/complex_modifications}"
if [ ! -f "$karabiner_config" ]; then
    printf '错误：找不到 Karabiner 配置：%s\n' "$karabiner_config" >&2
    printf '请先启动一次 Karabiner-Elements，再重新运行此脚本。\n' >&2
    exit 1
fi

# 沿用安装时保存的地址，单独更新规则无需启动 Dog。
support="$HOME/Library/Application Support/Dog"
endpoint="${DOG_SOCKET:-$support/run/commands.sock}"
if [ -z "${DOG_SOCKET:-}" ] && [ -f "$support/socket-path" ]; then
    endpoint="$(<"$support/socket-path")"
fi

mkdir -p "$assets_dir"
echo "正在更新 Karabiner 当前 profile……"
/usr/bin/python3 -I "$script_dir/sync_rules.py" "$script_dir/Karabiner-Elements.json" \
    "$assets_dir" "$karabiner_config" "$endpoint"
echo "命令接收地址：$endpoint"
