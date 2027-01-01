#!/bin/bash

set -euo pipefail

script_dir="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"

app_dir="${DOG_APP_DIR:-/Applications}"
bin_dir="${DOG_BIN_DIR:-$HOME/.local/bin}"
support="$HOME/Library/Application Support/Dog"
default_endpoint="$support/run/commands.sock"
endpoint="${DOG_SOCKET:-$default_endpoint}"
log_dir="$HOME/Library/Logs/Dog"
identity_file="$support/signing-identity"

if [ "$#" -ne 0 ]; then
    printf '用法：%s\n' "$0" >&2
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

mkdir -p "$app_dir" "$bin_dir" "$log_dir" "$support"
app_dir="$(CDPATH= cd -- "$app_dir" && pwd)"
app="$app_dir/Dog.app"
binary="$app/Contents/MacOS/Dog"
bin_dir="$(CDPATH= cd -- "$bin_dir" && pwd)"
cli="$bin_dir/dog"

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

temporary_directory="$(mktemp -d "$app_dir/.dog.XXXXXX")"
staged_app="$temporary_directory/Dog.app"
cleanup() {
    /usr/bin/python3 -I -c 'import shutil, sys; shutil.rmtree(sys.argv[1])' "$temporary_directory"
}
trap cleanup EXIT

# Finder 和登录项不会继承安装时的环境，将自定义地址写入待签名的应用。
info="$temporary_directory/Info.plist"
/usr/bin/python3 -I "$script_dir/sync_rules.py" --check-endpoint "$endpoint"
cp "$script_dir/Info.plist" "$info"
# Xcode 26 起可编译 Icon Composer 文档。仅安装命令行工具时使用独立图标。
if xcrun --find actool >/dev/null 2>&1 && sdk="$(xcrun --sdk macosx --show-sdk-version)" &&
   (( ${sdk%%.*} >= 26 )); then
    plutil -replace CFBundleIconName -string AppIcon "$info"
fi
if [ "$endpoint" != "$default_endpoint" ]; then
    plutil -insert DogSocket -string "$endpoint" "$info"
fi

# 本机安装和通用 DMG 共用选证规则。固定本次构建的身份，避免中途换证。
identity="$(python3 "$script_dir/scripts/signing.py")"
export MACOS_SIGN_IDENTITY="$identity"
saved_identity=""
if [ -f "$identity_file" ]; then
    saved_identity="$(<"$identity_file")"
fi

# build.py 对新包及其嵌套程序签名并验签，失败时保持旧应用运行。
echo "正在构建并签名 Dog.app……"
"$script_dir/scripts/build.py" --stage-app "$staged_app"

# 同时处理从用户 Applications 启动的 Dog，等它退出后再替换并启动新包。
echo "正在等待 Dog 退出……"
swift -e '
import AppKit
let paths = CommandLine.arguments.dropFirst().map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path }
let running = NSRunningApplication.runningApplications(withBundleIdentifier: "iuxt.dog")
    .filter { app in
        guard let url = app.bundleURL else { return false }
        return paths.contains(url.resolvingSymlinksInPath().path)
    }
for app in running { _ = app.terminate() }
let deadline = Date().addingTimeInterval(8)
while running.contains(where: { !$0.isTerminated }) {
    guard Date() < deadline else {
        FileHandle.standardError.write(Data("Dog 未能退出，已取消更新。\n".utf8))
        exit(1)
    }
    RunLoop.current.run(until: Date().addingTimeInterval(0.05))
}
' "$HOME/Applications/Dog.app" "$app"

# 同一卷内原子交换目录，旧包随本次临时目录清理。
echo "正在安装到 ${app}……"
/usr/bin/python3 -I - "$staged_app" "$app" <<'PYTHON'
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

# 命令行入口和后台服务共用同一份应用内程序。
if [ -f "$cli" ] && [ ! -L "$cli" ]; then
    backups="$support/Backups"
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

# Sparkle 会整体替换应用包，保留自定义地址供更新后的应用和命令行读取。
socket_file="$support/socket-path"
if [ "$endpoint" != "$default_endpoint" ]; then
    printf '%s' "$endpoint" > "$temporary_directory/socket-path"
    install -S -m 0600 "$temporary_directory/socket-path" "$socket_file"
elif [ -f "$socket_file" ]; then
    rm -f "$socket_file"
fi

# 与 Finder 双击、登录时打开共用无参数启动入口。
echo "正在启动 Dog……"
open -g "$app"

# 确认新启动的常驻进程已就绪。
status=""
for ((i=0; i<50; ++i)); do
    if status="$(DOG_SOCKET="$endpoint" "$binary" status 2>/dev/null)"; then break; fi
    sleep 0.1
done
if [[ "$status" != *'"pid":'* ]]; then
    echo "Dog 服务未响应。请检查 $log_dir/service.log" >&2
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

echo "应用：$app"
echo "命令行入口：$cli"
echo "命令接收地址：$endpoint"
