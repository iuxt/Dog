#!/bin/bash

set -euo pipefail

script_dir="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
rules_source="$script_dir/Karabiner-Elements.json"

bin_dir="${DOG_BIN_DIR:-$HOME/.local/bin}"
app="$HOME/Applications/Dog.app"
executable="Contents/MacOS/Dog"
karabiner_config="${DOG_KARABINER_CONFIG:-$HOME/.config/karabiner/karabiner.json}"
assets_dir="${DOG_KARABINER_ASSETS_DIR:-$HOME/.config/karabiner/assets/complex_modifications}"
default_endpoint="$HOME/Library/Application Support/Dog/run/commands.sock"
endpoint="${DOG_SOCKET:-$default_endpoint}"
log_dir="$HOME/Library/Logs/Dog"
identity_file="$HOME/Library/Application Support/Dog/signing-identity"
force_rebuild=false

if [ "${1:-}" = "--force" ]; then
    force_rebuild=true
    shift
fi
if [ "$#" -ne 0 ]; then
    printf '用法：%s [--force]\n' "$0" >&2
    exit 2
fi

if [ "$(uname -s)" != "Darwin" ]; then
    printf '错误：此脚本只能在 macOS 上运行。\n' >&2
    exit 1
fi

if ! command -v swiftc >/dev/null 2>&1; then
    printf '错误：找不到 swiftc，请先运行 xcode-select --install。\n' >&2
    exit 1
fi

if [ ! -f "$karabiner_config" ]; then
    printf '错误：找不到 Karabiner 配置：%s\n' "$karabiner_config" >&2
    printf '请先启动一次 Karabiner-Elements，再重新运行此脚本。\n' >&2
    exit 1
fi

mkdir -p "$bin_dir" "$assets_dir" "$log_dir" "${identity_file%/*}" "$HOME/Applications"
bin_dir="$(CDPATH= cd -- "$bin_dir" && pwd)"
cli="$bin_dir/dog"
binary="$app/$executable"
sources=("$script_dir"/src/*.swift)
notices="$script_dir/THIRD_PARTY_NOTICES.md"
temporary_directory="$(mktemp -d "$HOME/Applications/.dog.XXXXXX")"
staged_app="$temporary_directory/Dog.app"
cleanup() {
    /usr/bin/python3 -c 'import shutil, sys; shutil.rmtree(sys.argv[1])' "$temporary_directory"
}
trap cleanup EXIT

# 只替换本项目的应用。
label=iuxt.dog
if [ -L "$app" ] || { [ -e "$app" ] && [ "$(plutil -extract CFBundleIdentifier raw "$app/Contents/Info.plist" 2>/dev/null || true)" != "$label" ]; }; then
    echo "目标位置已有其他应用或链接，已取消安装：$app" >&2
    exit 1
fi
if [ -d "$cli" ]; then
    echo "命令路径已被目录占用：$cli" >&2
    exit 1
fi
# Finder 和登录项不会继承安装时的环境，将自定义地址写入待签名的应用。
info="$temporary_directory/Info.plist"
if [[ "$endpoint" != /* ]] || (( $(printf '%s' "$endpoint" | wc -c) > 103 )); then
    echo "套接字路径必须为绝对路径且不能超过 103 个 UTF-8 字节" >&2
    exit 1
fi
cp "$script_dir/Info.plist" "$info"
# Xcode 26 起可编译 Icon Composer 文档。仅安装命令行工具时使用独立图标。
icon="$script_dir/Resources/AppIcon.icon"
fallback_icon="$script_dir/Resources/AppIcon.icns"
menu_icon="$script_dir/Resources/DogMenuTemplate.svg"
compile_icon=false
icon_inputs=("$fallback_icon")
if xcrun --find actool >/dev/null 2>&1 && sdk="$(xcrun --sdk macosx --show-sdk-version)" &&
   (( ${sdk%%.*} >= 26 )); then
    compile_icon=true
    icon_inputs=("$icon/icon.json" "$icon"/Assets/*.svg)
    plutil -replace CFBundleIconName -string AppIcon "$info"
fi
if [ "$endpoint" != "$default_endpoint" ]; then
    plutil -insert DogSocket -string "$endpoint" "$info"
fi

# 首次安装只自动选择唯一的 Apple Development 身份。之后按指纹匹配，避免静默换证。
saved_identity=""
if [ -f "$identity_file" ]; then
    saved_identity="$(<"$identity_file")"
    if [[ -z "${MACOS_SIGN_IDENTITY:-}" && ! "$saved_identity" =~ ^[[:xdigit:]]{40}$ ]]; then
        echo "签名指纹文件无效，请用 MACOS_SIGN_IDENTITY 重新指定证书：$identity_file" >&2
        exit 1
    fi
fi
select_signing_identity() {
    local requested="$1" identities line fingerprint name selected=""
    local pattern='^[[:space:]]*[0-9]+\)[[:space:]]+([[:xdigit:]]{40})[[:space:]]+"(Apple Development: [^"]+)"$'
    if [[ "$requested" =~ ^[[:xdigit:]]{40}$ ]]; then
        requested="$(printf '%s' "$requested" | tr '[:lower:]' '[:upper:]')"
    fi
    identities="$(security find-identity -v -p codesigning)" || return 1
    while IFS= read -r line; do
        [[ "$line" =~ $pattern ]] || continue
        fingerprint="${BASH_REMATCH[1]}"
        name="${BASH_REMATCH[2]}"
        [[ -z "$requested" || "$requested" == "$fingerprint" || "$requested" == "$name" ]] || continue
        if [[ -n "$selected" && "$selected" != "$fingerprint" ]]; then
            echo "匹配到多个 Apple Development 身份，请用 MACOS_SIGN_IDENTITY 指定完整的 SHA-1 指纹。" >&2
            return 1
        fi
        selected="$fingerprint"
    done <<< "$identities"
    if [ -z "$selected" ]; then
        echo "找不到匹配的 Apple Development 身份。请运行 security find-identity -v -p codesigning 检查，换证时用 MACOS_SIGN_IDENTITY 指定新指纹。" >&2
        return 1
    fi
    printf '%s\n' "$selected"
}

identity="$(select_signing_identity "${MACOS_SIGN_IDENTITY:-$saved_identity}")"
verify_signature() {
    codesign --verify --strict -R="identifier \"$label\" and anchor apple generic and certificate leaf = H\"$identity\"" "$1"
}

# 对完整的应用包验签。只签名从本仓库新编译的程序。
if [ ! -x "$binary" ] || ! cmp -s "$info" "$app/Contents/Info.plist" ||
   ! verify_signature "$app" >/dev/null 2>&1; then
    force_rebuild=true
fi
for source in "${sources[@]}" "$notices" "$menu_icon" "${icon_inputs[@]}"; do
    if [ "$source" -nt "$binary" ]; then force_rebuild=true; fi
done
if [ "$force_rebuild" = true ]; then
    echo "正在构建 Dog.app……"
    resources="$staged_app/Contents/Resources"
    mkdir -p "$staged_app/Contents/MacOS" "$resources"
    install -m 0644 "$info" "$staged_app/Contents/Info.plist"
    if [ "$compile_icon" = true ]; then
        xcrun actool "$icon" --compile "$resources" --platform macosx --target-device mac \
            --minimum-deployment-target 13.0 --app-icon AppIcon \
            --output-partial-info-plist "$temporary_directory/icon.plist" \
            --output-format human-readable-text --warnings --errors
    else
        install -m 0644 "$fallback_icon" "$resources/AppIcon.icns"
    fi
    install -m 0644 "$menu_icon" "$resources/DogMenuTemplate.svg"
    swiftc -O -whole-module-optimization "${sources[@]}" \
        -Xlinker -sectcreate -Xlinker __TEXT -Xlinker __notices -Xlinker "$notices" \
        -o "$staged_app/$executable"
    echo "正在使用 Apple Development 证书签名并验证 Dog.app……"
    codesign --force --options runtime --timestamp=none --identifier "$label" \
        --sign "$identity" "$staged_app"
    verify_signature "$staged_app"
fi

# 更新前只关闭此安装路径的 App。等待退出，避免 open 复用旧进程。
swift -e '
import AppKit
let target = URL(fileURLWithPath: CommandLine.arguments[1]).resolvingSymlinksInPath()
let running = NSRunningApplication.runningApplications(withBundleIdentifier: "iuxt.dog")
    .filter { $0.bundleURL?.resolvingSymlinksInPath().path == target.path }
for app in running { _ = app.terminate() }
let deadline = Date().addingTimeInterval(8)
while running.contains(where: { !$0.isTerminated }) {
    guard Date() < deadline else {
        FileHandle.standardError.write(Data("Dog 未能退出，已取消更新。\n".utf8))
        exit(1)
    }
    RunLoop.current.run(until: Date().addingTimeInterval(0.05))
}
' "$app"

if [ "$force_rebuild" = true ]; then
    # 同一卷内原子交换目录，旧包随本次临时目录清理。
    /usr/bin/python3 - "$staged_app" "$app" <<'PYTHON'
import ctypes, os, sys
source, target = sys.argv[1:]
if os.path.exists(target):
    RENAME_SWAP = 0x00000002
    libc = ctypes.CDLL(None, use_errno=True)
    if libc.renamex_np(os.fsencode(source), os.fsencode(target), RENAME_SWAP):
        error = ctypes.get_errno()
        raise OSError(error, os.strerror(error), target)
else:
    os.rename(source, target)
PYTHON
fi

# 命令行入口和后台服务共用同一份应用内程序。
if [ -f "$cli" ] && [ ! -L "$cli" ]; then
    backups="$HOME/Library/Application Support/Dog/Backups"
    mkdir -p "$backups"
    backup_dir="$(mktemp -d "$backups/upgrade.XXXXXX")"
    cp -p "$cli" "$backup_dir/"
    echo "现有文件备份：$backup_dir"
fi
if [ "$(readlink "$cli" 2>/dev/null || true)" != "$binary" ]; then
    ln -sfn "$binary" "$cli"
fi
if [ "$saved_identity" != "$identity" ]; then
    printf '%s\n' "$identity" > "$temporary_directory/signing-identity"
    install -S -m 0600 "$temporary_directory/signing-identity" "$identity_file"
fi

# 与 Finder 双击、登录时打开共用无参数启动入口。
echo "正在启动 Dog……"
open -g "$app"

# 确认常驻进程已就绪后再同步快捷键。
status=""
for ((i=0; i<50; ++i)); do
    if status="$(DOG_SOCKET="$endpoint" "$binary" status 2>/dev/null)"; then break; fi
    sleep 0.1
done
if [[ "$status" != *'"pid":'* ]]; then
    echo "服务未响应，尚未更新快捷键。请检查 $log_dir/service.log" >&2
    exit 1
fi
echo "服务已就绪：$status"
if [[ "$status" != *'"login":"enabled"'* ]]; then
    echo "登录自启未开启。可在「系统设置 → 通用 → 登录项 → 登录时打开」中管理 Dog。" >&2
fi
if [[ "$status" == *'"accessibility":false'* ]]; then
    IFS=. read -r major minor _ <<< "$(sw_vers -productVersion)"
    if (( major > 27 || (major == 27 && minor >= 3) )); then
        pane="隐私与安全 → 系统与 App 保护覆盖"
    elif (( major == 27 )); then
        pane="隐私与安全 → 设备控制和数据访问"
    else
        pane="隐私与安全性 → 辅助功能"
    fi
    echo "要使用窗口快捷键，请在「系统设置 → ${pane}」中添加 $app 并确认授权范围。" >&2
    echo "直接打开权限页可执行 open 'x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility'" >&2
fi

echo "正在更新 Karabiner 当前 profile……"
/usr/bin/python3 "$script_dir/sync_rules.py" "$rules_source" "$assets_dir" "$karabiner_config" "$endpoint"
echo "应用：$app"
echo "命令行入口：$cli"
echo "命令接收地址：$endpoint"
