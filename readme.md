# Dog

Dog 是一套 macOS 快捷键，参考了 [capslock-yes](https://github.com/lianginx/capslock-yes)。[Karabiner-Elements](https://karabiner-elements.pqrs.org/) 处理组合键，直接完成光标移动、行首行尾跳转和换行。8 个窗口动作和 2 个亮度动作通过 [`send_user_command`](https://karabiner-elements.pqrs.org/docs/json/complex-modifications-manipulator-definition/to/send-user-command/) 发送给当前用户的常驻 Swift 进程。每次按键都复用同一进程、平铺选择器和亮度浮层。Dog 不监听键盘。

## 安装与更新

### 从 GitHub Release 安装

Dog 支持 macOS 13 及以上版本，通用 DMG 同时包含 Apple 芯片和 Intel 版本。先安装并启动 Karabiner-Elements 16 或更新版本，再从 [GitHub Releases](https://github.com/iuxt/Dog/releases/latest) 下载 DMG，把 Dog.app 拖入「应用程序」。推出磁盘镜像后，从「应用程序」打开 Dog，按系统提示授予辅助功能权限。发布包使用 Apple Development 证书签名，未经 Apple 公证，首次打开可能受到 Gatekeeper 限制。也可使用下方的源码安装方式。

首次安装或快捷键规则有变动时，打开 Dog 的「设置 → 工具 → CapsLock → 快捷键」，确认底部的 Karabiner 配置名称，点「同步规则」。读取和同步规则使用系统的 Python 3，需要安装 Xcode 命令行工具。也可用以下命令同步并检查服务状态。

```bash
/Applications/Dog.app/Contents/MacOS/Dog sync-rules
/Applications/Dog.app/Contents/MacOS/Dog status
```

DMG 安装后可直接用应用内的程序运行下文中的 `dog` 命令。已有源码安装时，请退出 Dog 并替换原位置的应用，以保留已有命令行链接。避免同时运行两份 Dog。

### 设置与自动更新

点击菜单栏黑柴图标，选择「设置…」。CapsLock 快捷键在点击「应用到当前配置」后写入当前 Karabiner 配置。窗口和亮度偏好保存在 UserDefaults 中，下次操作即生效。右键菜单配置保存在 Dog 的应用支持目录。重复打开 Dog 可以回到设置窗口。

- **常规**可控制登录时启动和菜单栏图标。隐藏图标后快捷键仍然可用，从「应用程序」重新打开 Dog，可在「常规」中恢复图标。登录项状态来自 macOS，若显示「待批准」，Dog 当前不会自动启动，可前往系统设置批准或取消注册。
- **关于 Dog**显示当前版本和第三方软件声明，也可设置自动检查频率（每小时、每天或每周）和是否自动下载并安装。默认每天通过 Sparkle 检查更新，下载完成后在退出 Dog 时安装。
- 无论是否开启自动检查，都可在「关于 Dog」或菜单栏点「检查更新…」。只有手动检查发现新版本时，Dog 才会下载更新日志并在更新弹窗中显示。打开设置和后台检查均不会加载日志。

侧栏「工具」下的每一页都有三个标签。切换工具或关闭设置窗口后，Dog 会在本次运行期间保留各页选中的标签。编辑排除规则或文件模板时，如果从访达或菜单栏打开其他设置，Dog 会等你保存或取消后再跳转到最后选择的页面。

| 工具 | 第一个标签 | 第二个标签 | 第三个标签 |
| --- | --- | --- | --- |
| [CapsLock](#快捷键) | 快捷键 | 窗口 | 亮度 |
| [右键菜单](#访达右键菜单) | 扩展与显示 | 菜单项目 | 文件模板 |
| [压缩与解压](#压缩与解压) | 压缩偏好 | 快捷操作 | 文件关联 |
| [OpenPGP](#openpgp) | 密钥管理 | 加密偏好 | 文件关联 |

在「压缩与解压」和「OpenPGP」的任意标签中，点窗口右上角的「文件操作」即可选择文件。菜单栏也有打开压缩包、压缩、自动解压、签名或加密、解密和验签入口，无需启用访达扩展。

Sparkle 替换应用包，保留已保存的自定义套接字地址。它不会自动改写 Karabiner 配置。如果本机与发布包使用不同的签名证书，自动更新后可能需要重新授予辅助功能权限。希望一直使用本机证书时，请关闭「自动检查更新」并继续通过 `./build.sh` 更新应用。

### 从源码安装

在仓库根目录按需运行两个独立的脚本。首次安装并启用快捷键时，依次运行两条命令。以后只需运行对应的脚本。

```bash
./build.sh     # 构建、签名、安装并启动 Dog.app
./update.sh    # 同步 Karabiner 快捷键规则
```

**构建应用**需要 Xcode 或命令行工具（`xcode-select --install`）、Go 1.26.12 或更新版本（`brew install go`），以及钥匙串中有效的 **Apple Development** 证书和对应私钥。若有多个证书，请按下方[代码签名](#代码签名)说明指定。首次构建会下载并校验 Sparkle 和 `Vendor/OpenPGP/go.sum` 中的依赖。使用打包好的应用无需安装 Go、GnuPG 或 7-Zip。

`./build.sh` 每次都为本机重新打包并验签。验签通过后，脚本会请求正在运行的 Dog 退出，等待进程结束，再将新包安装到 `/Applications/Dog.app`，启动它并检查服务状态。已有的系统安装会被原子替换。如果原来从 `~/Applications/Dog.app` 启动，脚本也会退出该实例，保留用户目录下的旧副本。构建和安装无需 Karabiner，也不会修改它的配置。

脚本在 `~/.local/bin/dog` 创建指向应用内程序的符号链接。命令行和后台服务共用同一份程序。要自定义命令目录，可用 `DOG_BIN_DIR="$HOME/bin" ./build.sh`，后续更新时也需指定同一目录。如果命令位置已有同名普通文件，脚本会先将它备份到 `~/Library/Application Support/Dog/Backups/`。

**同步快捷键**前，请安装并打开一次支持 `send_user_command` 的 Karabiner-Elements 16 或更新版本，按提示启用后台服务、虚拟键盘驱动和辅助功能。`./update.sh` 用系统 Python 3 同步仓库中的规则到当前 Karabiner profile 和规则资源目录。无需签名证书或正在运行的 Dog，脚本不会构建或重启应用。

设置页、`sync-rules` 和 `./update.sh` 共用同步脚本。同步保留各个 profile 的键位、单按行为、开关和排除列表，也保留配置文件的符号链接、其他规则的优先级和周围的注释。脚本会按模板重建 Dog 规则，手动添加到这些规则内部的其他改动可能被覆盖。切换并同步其他 profile 时，只清理能识别为 Dog 的废弃规则。

配置有变化时，脚本先准备规则资源和备份，最后替换当前键盘配置。原文件备份至 `~/.config/karabiner/karabiner.json.dog.backup`。如果写入失败，脚本会尝试还原已更新的辅助文件，并提示哪些文件未能还原。

**请通过设置页或脚本安装规则。** 仓库中的 JSON 是模板。直接导入会使用 Karabiner 默认地址，无法连接 Dog。脚本会写入本机的 Unix 数据报套接字绝对路径，默认为 `~/Library/Application Support/Dog/run/commands.sock`。如需自定义，每次运行 `./build.sh` 时用 `DOG_SOCKET` 指定独立私有目录下的绝对路径。路径最长 103 个 UTF-8 字节，父目录路径最长 92 个 UTF-8 字节。地址变更后运行 `./update.sh`，它会优先使用 `DOG_SOCKET`，其次读取安装时保存的地址，最后使用默认地址。

**配置窗口权限**时，在系统设置中允许 **Dog** 控制窗口。macOS 27.3 起的入口是「隐私与安全 → 系统与 App 保护覆盖」。macOS 27.0–27.2 中叫「设备控制和数据访问」，旧版系统中叫「辅助功能」。也可执行以下命令直接打开权限页。

```bash
open 'x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility'
```

若列表中没有该应用，点「+」，按 ⇧⌘G 输入 `/Applications/Dog.app`，回车选中应用后点「添加」。请核对系统提示的[授权范围](https://support.apple.com/zh-cn/guide/mac-help/mchl211c911f/27/mac/27)。完整授权允许程序控制整台 Mac 和所有 App。当前版本在操作窗口前会检查全局权限，按 App 授权时可能无法通过检查。再次运行 `~/.local/bin/dog status` 查看 `accessibility` 是否为 `true`。通过终端直接运行窗口命令还需要终端的相应权限。

### 启动与退出

双击 `/Applications/Dog.app` 即可在后台运行。应用没有 Dock 图标，重复打开会在已运行的实例中显示设置。也可以在终端执行以下命令。

```bash
open -g /Applications/Dog.app
~/.local/bin/dog status
```

在 macOS 13 及以上系统，App 首次启动时通过 [SMAppService.mainApp](https://developer.apple.com/documentation/servicemanagement/smappservice/mainapp) 注册登录项。可在「系统设置 → 通用 → 登录项 → 登录时打开」中管理 **Dog**。手动移除登录项后，后续更新仍会打开应用，但会保留关闭自启的选择。

如需临时停止，点击菜单栏的黑柴图标，选择「退出 Dog」。退出或崩溃后，应用不会立即自动重启。双击应用可重新启动。调试时可在退出应用后运行 `~/.local/bin/dog serve`，按 Ctrl+C 停止。命令行调试不会显示菜单栏图标或注册登录项。

### 代码签名

`./build.sh` 和 `./scripts/build.py` 共用 [签名逻辑](scripts/signing.py)。本机优先使用 `MACOS_SIGN_IDENTITY`，其次使用 `./build.sh` 成功安装后保存在 `~/Library/Application Support/Dog/signing-identity` 的 SHA-1 指纹。没有指定或保存的指纹时，自动选择唯一有效的 Apple Development 身份。单独运行 `./scripts/build.py` 打包 DMG 不会改变安装时保存的指纹。

构建时依次签名 Sparkle.framework、内置工具（7zz、pigz、dog-pgp）、DogFinder.appex 和 Dog.app。生成 DMG 时还会签名磁盘镜像。访达扩展标识为 `iuxt.dog.finder`，架构、版本和签名身份与主程序一致。应用和镜像分别使用 `iuxt.dog` 和 `iuxt.dog.dmg` 标识符，验签时核对证书指纹。找不到匹配身份或验签失败都会停止构建，`--no-check` 也不会跳过签名。

如果有多个有效身份，或需要更换证书，先列出钥匙串中的身份，再将下方示例中的占位文字替换成所选 Apple Development 证书的 40 位指纹。也可以使用完整证书名称。

```bash
security find-identity -v -p codesigning
MACOS_SIGN_IDENTITY="<40 位 SHA-1 指纹>" ./build.sh
MACOS_SIGN_IDENTITY="<40 位 SHA-1 指纹>" ./scripts/build.py
```

找不到指定证书、有多个匹配项、签名失败或新程序验签失败时，脚本会在替换程序和重启服务前退出。

固定安装路径、证书和签名标识符有助于 macOS 在更新后识别同一程序并保留窗口控制权限。首次从临时签名切换到开发者签名、更换证书或移动程序后，可能需要重新授权。有关程序身份的判断方式，参见 [Apple 的代码签名说明](https://developer.apple.com/documentation/technotes/tn3127-inside-code-signing-requirements/)。

### 换一台 Mac 构建

复制项目源码到新 Mac 即可，不需要复制原电脑的私钥或 `signing-identity` 文件。安装 Xcode 或命令行工具以及 Go，确保新机钥匙串有有效的 Apple Development 签名身份。缺少证书时，可在 [Xcode 的账户设置](https://developer.apple.com/documentation/xcode/sharing-your-teams-signing-certificates)中选中团队，打开「Manage Certificates」，点「+」创建 Apple Development 证书。

在项目根目录运行 `./build.sh` 即可在新机上编译、签名并安装。启动一次 Karabiner-Elements 后，运行 `./update.sh` 同步规则。若迁移助理带来了旧证书指纹，或新机有多个证书，用上面的 `MACOS_SIGN_IDENTITY` 选择新机证书。首次在新机使用窗口快捷键时，请在该机确认窗口控制权限。

### 服务检查

```bash
codesign --verify --strict --verbose=2 /Applications/Dog.app
~/.local/bin/dog status
tail -n 20 ~/Library/Logs/Dog/service.log
```

`status` 会显示进程 ID、登录项状态、窗口控制权限和本次启动后收到的命令数。`login` 为 `enabled` 表示已开启自启，`requiresApproval` 表示需要在系统设置中确认。计数增加表示命令到达，动作可能因窗口忙、焦点变化或未连接外接显示器而跳过。应用未运行期间的按键不会补发。

## 访达右键菜单

打开 Dog 的「设置 → 工具 → 右键菜单 → 扩展与显示」，点击「管理扩展…」，在系统设置中启用 Dog 的访达扩展。回到设置页确认状态已变为「访达扩展已启用」。保持 Dog 在后台运行，在访达或桌面点按右键即可使用。退出 Dog 后，扩展提供「打开 Dog…」入口。仅运行 `dog serve` 不会启动右键菜单服务。

| 右键位置 | 可用操作 |
| --- | --- |
| 桌面、当前目录空白处 | 新建文件、在终端或编辑器中打开当前目录、复制目录路径 |
| 单个文件夹 | 在该文件夹内新建文件、打开、复制路径或名称、压缩、隐藏与取消隐藏 |
| 单个文件 | 在终端打开所在目录、用编辑器打开文件、复制路径或文件名、计算哈希值、压缩、OpenPGP、隐藏与取消隐藏，压缩包还可解压 |
| 多个项目 | 用编辑器打开、复制路径或名称、压缩、隐藏与取消隐藏。全为文件时可使用 OpenPGP、复制不含扩展名的名称或计算哈希值，全为压缩包时可批量解压 |

- **排列菜单**。在「菜单项目」中单独开关各项。将鼠标移到每行最左侧的三横线上，光标变成手形后拖动即可调整顺序，也可右键选择「上移」「下移」。在「扩展与显示」中可关闭图标，或将全部操作收纳到「Dog」子菜单。下次弹出菜单时生效，具体插入位置由访达决定。
- **新建文件**。内置 TXT、Markdown、Shell、Python、JSON、YAML 六种空白文件。重名时自动追加序号。创建后 Dog 打开重命名框，默认选中文件名主体，按 Esc 保留已创建的文件和原名。完成后在访达选中它。
- **管理模板**。从访达的「新建文件」菜单选择「管理模板…」会直接打开「文件模板」标签。可添加或编辑 UTF-8 文本模板，设置名称、默认文件名和内容。也能导入已有文件，例如 DOCX 或 XLSX。Dog 保存一份独立副本，之后修改原文件不会同步修改模板。导入的模板可改名称和默认文件名。拖动模板左侧的三横线即可调整顺序。
- **打开方式**。分别选择已安装的终端和编辑器，也可以从「选择其他应用…」指定应用。Dog 通过 macOS 打开文件或目录，具体行为取决于目标应用对这些类型的支持。
- **复制**。多选时每行一个结果。「不含扩展名」只去掉最后一个扩展名。
- **计算哈希值**默认关闭。支持 SHA-256、SHA-512、SHA-1 和 MD5。后台分块读取普通文件，完成后可复制结果。
- **隐藏与取消隐藏**默认关闭。通过文件系统的隐藏标记操作，不更改名称。按 ⇧⌘. 显示隐藏项目，再右键选择「取消隐藏」。以点开头的文件仍会按访达规则隐藏。某些外置盘和网络文件系统不支持修改隐藏标记。

扩展注册系统卷和可见挂载卷，并在卷挂载、卸载或更名后刷新。访达可能改变被注册卷的侧边栏图标。受系统权限或其他访达扩展影响，部分位置可能不显示菜单。首次访问受保护目录时按系统提示授权。

扩展在沙盒内运行。菜单配置放在 `~/Library/Application Support/Dog/Finder/menu.json`，模板内容单独保存在 `~/Library/Application Support/Dog/Templates/`。扩展只读取菜单配置，复制操作直接在扩展内完成。其余操作通过 `Finder/menu.sock` 发送给主程序，双方校验当前用户和对端代码签名。该连接独立于 Karabiner 的 `DOG_SOCKET`。

如果右键配置读取失败，编辑功能会暂停。修复配置后可点「重新载入」，也可以选择「备份并重置」。原配置会备份到同一目录下的 `menu-*.json.bak`，模板文件会保留。

扩展通过系统提供的进程身份和构建时写入扩展的签名要求验证 Dog，无需读取外层应用包。如果提示「无法验证 Dog 的签名」，文件路径尚未发送。请确认访达加载的扩展与运行中的 Dog 来自同一份安装，可用 `pluginkit -m -A -D -v -i iuxt.dog.finder` 查看扩展路径。

## 压缩与解压

在访达选中文件或文件夹，右键选择「压缩」。可快速创建 ZIP、7Z、TAR.GZ 或加密 ZIP、7Z。合并压缩的项目需要在同一目录。选「分别压缩为 ZIP」或「分别压缩为 7Z」时，每个项目在原目录单独生成压缩包，保留完整文件名，例如 `notes.txt.zip`。某项失败不会中断其余项目。

在「压缩与解压 → 压缩偏好」中设置默认格式、级别和线程数。开启「跳过指定文件和文件夹」后，可添加多行排除规则，点按已有规则编辑，点按旁边的 × 移除。「快捷操作」可单独开关各项，也可将子菜单展开。拖动左侧的三横线可分别调整「压缩」和「解压」组内的顺序。要开关整个压缩或解压菜单，点「管理菜单项目…」。恢复压缩默认值或重置菜单均不会更改文件关联。

### 自定义压缩

- 选择「自定义压缩…」，点按项目名称右侧的格式按钮，在 ZIP、7Z、TAR.GZ 和 DMG 之间切换。窗口会根据格式显示可用选项。支持分别打包多个项目、仅打包或选择压缩级别、排除 Mac 资源文件和压缩后校验。7Z 还支持固实压缩和 Windows 自解压文件。
- 排除规则每行一条。不含 `/` 的规则匹配任意层级的名称，例如 `??.log` 可匹配 `文档.log`。含 `/` 的规则按压缩包内的相对路径匹配，例如 `draft/*.txt` 只匹配 `draft` 直属的文件名。通配符不跨目录。ZIP 和 7Z 遇到需要排除的名称含换行符时会提示错误并停止。
- 开启「密码保护」后输入并确认密码，关闭后会清空两次输入。加密 ZIP 默认使用 AES-256，文件名仍可见。需要兼容旧软件时可关闭「使用 AES-256 加密」，改用 ZipCrypto。ZIP 密码限 1–99 个可打印 ASCII 字符。需要中文密码或加密文件名时可用 7Z。TAR.GZ 不支持密码。
- ZIP 和 7Z 支持分卷。在「分卷大小」里选择预设，或点「自定义…」输入 `1.5 GiB` 这样的大小，留空不分卷。Windows 自解压文件不支持分卷。解压时将分卷放在同一目录，选择 `.zip.001` 或 `.7z.001`。

### 打开和解压

在菜单栏选「打开压缩包…」，或在访达右键选择「解压 → 打开压缩包…」。可浏览 ZIP、7Z、RAR、TAR、TAR.GZ 等格式。解压或校验时若需要密码，输入正确密码后会继续原操作。关闭提示或更改选择可取消重试。要双击打开，在「压缩与解压 → 文件关联」选择 ZIP、7Z、RAR、TAR 或 TGZ，再点「关联所选格式」。Dog 不会在启动时更改默认打开方式。

- 可按名称、大小和时间排序，搜索包内路径，预览文本、图片或按空格快速查看。预览上限为 64 MiB，内嵌文本上限为 2 MiB。「校验」会检查压缩包，无需解压。普通 ZIP 的文件名乱码时可尝试 GBK、GB18030、Big5 等编码，选择只在当前窗口生效。
- 按住 Command 或 Shift 多选，可拖到访达或按 ⌘E 选择解压目录，按 ⇧⌘E 解压到压缩包所在目录。右键可复制文件、名称或包内路径，查看简介，或用其他应用打开临时副本。要保留副本的修改，请另存文件。
- 打开 ZIP 或 7Z 后可先浏览、搜索和解压。Dog 在后台检查能否编辑，通过后启用编辑操作。可编辑路径明确、未加密、使用自动编码的可写单卷 ZIP 和 7Z。支持添加、重命名、替换和删除，替换或删除时可保留备份。Dog 会先在副本上修改并校验，原包在此期间发生变化会停止更新。
- 选择解压、拖出或复制文件时，Dog 会还原 ZIP 和 TAR 中可识别的 Mac 资源分支。编辑 ZIP 和 7Z 时，若要添加或替换的文件带有资源分支，Dog 会停止操作并保留原包。
- 访达的「自动解压」在只有一个可直接放出的文件或文件夹时省去外层目录。「解压到同名文件夹」总是创建目录。两者均保留源文件，重名时自动编号。

**删除原件的五个快捷操作默认关闭**，可在「压缩与解压 → 快捷操作」中启用。自定义压缩也可勾选「压缩并校验成功后删除源文件」。执行前会再次确认，删除会跳过废纸篓。压缩后删除会强制校验并核对源文件，解压后删除会核对解压结果和分卷范围。若有项目被排除、源文件变化或无法确认内容完整，Dog 会保留相应任务的原件并显示原因。解压时若发现链接，Dog 会保留原压缩包，以免链接目标变化后无法恢复。

正常退出 Dog 时，应用会取消未完成的压缩、解压和 OpenPGP 文件任务，等待辅助进程结束并清理临时目录。

## OpenPGP

选中普通文件，右键选择「OpenPGP → 签名或加密…」。无需密钥即可使用密码加密。多个文件默认分别处理，也可合成 ZIP 后加密。加密输出可选 `.pgp`、`.gpg` 或 ASCII 文本 `.asc`。文件夹请先压缩。新窗口会读取「OpenPGP → 加密偏好」中的默认输出格式和分组方式。各窗口可独立修改选项及目标位置。

1. 在「设置 → 工具 → OpenPGP → 密钥管理」生成密钥对或批量导入公钥、私钥。切换标签后仍能查看导入结果和失败原因，手动刷新密钥列表可清除提示。可搜索姓名、邮箱、密钥 ID 或指纹，筛选含私钥或仅公钥的条目。双击查看详情，右键可复制指纹。请与收件人核对指纹。
2. 按住 Command 可多选，按住 Shift 可连续选择。点「导出公钥…」会把所选公钥写入同一份 `.asc` 文件。
3. 在「签名与加密」窗口中，打开「为他人加密」后可按姓名、邮箱或指纹搜索，点收件人右侧的短指纹可查看完整指纹。可同时开启「为自己加密」「使用密码加密」和「签名身份」。任何一个对应私钥或文件密码都能解密。只开启签名时，每个文件单独生成分离签名。加密时可在文件名右侧切换输出格式，在底部预览目标文件并更改位置。
4. 选中密文使用「解密…」，结果保存在原目录。批量解密时，即使仍有文件等待输入密码，也能点「在访达中显示」查看已解密的文件。可在「OpenPGP → 文件关联」将 Dog 设为 `.pgp` 和 `.gpg` 的默认打开方式。对 `.asc` 加密消息请使用「解密…」。
5. 验证 `.sig` 或 `.asc` 分离签名时选择「验证分离签名…」。如果同一目录下有去掉签名扩展名后同名的文件，Dog 会预先选中它。核对路径或点「选择文件…」更换原文件，再点「验证签名」。密文或签名使用自定义扩展名、没有扩展名时，也可以从菜单栏或设置中手动选择。

Dog 的独立密钥环位于 `~/Library/Application Support/Dog/OpenPGP/`，不会自动导入 Cat 或 GnuPG 的密钥。**请单独备份私钥和口令**，导出公钥无法恢复私钥。密码和口令只通过主程序与内置工具间的管道传递，不写入访达菜单配置或命令行。

## 窗口平铺

打开「设置 → 工具 → CapsLock → 窗口」查看窗口控制权限，点「打开系统设置…」可前往授权。居中缩放的两档宽高占比可在 30% 到 100% 中选择，默认 80% 和 50%，大档必须高于小档。如果应用限制了窗口大小，Dog 会根据实际尺寸切换。两档都被限制为同一尺寸时，只能居中。

三窗口平铺时，主窗口宽度可设为 30% 到 80%。缩放比例和主窗口宽度也适用于命令行。平铺方式只影响快捷键，命令行 `tile` 和 `tile-select` 仍分别执行自动平铺与手动选择。

默认按 `CapsLock + G` 可以从当前显示器的所有可平铺窗口里选 1 到 4 个。点击窗口或按左侧数字键（1–9）勾选，再按一次取消勾选。也可以用 `↑` / `↓` 移动，按空格勾选。右侧圆圈里的数字表示平铺顺序。将「平铺方式」改为「自动平铺」后，按快捷键直接排列最多四个窗口。

按回车或点「平铺」立即排列选中的窗口，未选中的窗口保持原位。按 `Esc` 取消。平铺后再按一次 `CapsLock + G` 恢复原来的位置和尺寸。

| 窗口数 | 布局 |
| --- | --- |
| 1 | 铺满可用区域 |
| 2 | 左右各一半 |
| 3 | 第一个窗口默认占左侧 60%，其余两个在右侧上下平分 |
| 4 | 排成 2 × 2，第一个窗口在左上 |

只恢复仍在平铺位置的窗口。手动移动或缩放过的窗口保留你调整后的位置和尺寸。如果所有窗口都已手动调整，再按 `CapsLock + G` 会按当前偏好开始新一轮平铺。
切换虚拟桌面后，原桌面上暂时不可见的窗口会保留恢复记录。工作区变化时，恢复的位置和尺寸会限制在新的工作区内。
没有窗口焦点时（例如点击桌面后），会平铺或恢复鼠标所在显示器上的窗口。
平铺会略过最小化、隐藏、全屏和不可调整的窗口，并避开菜单栏与 Dock。
窗口尺寸受限时会先调整分割线或尝试其他布局，再减少参与窗口的数量，优先保留第一个窗口。
退出布局的窗口会回到原位。支持的最大尺寸小于分区时，窗口可以在分区内保留留白。
自动平铺时先尝试前四个窗口，也可用第五个窗口替补。手动选择时只使用勾选的窗口。被遮挡的平铺窗口会尝试提到前面。
窗口列表只查询当前屏幕。应用长时间无响应时，其窗口可能暂时不在列表中，待应用恢复后可以重新选择。
服务还在处理窗口操作时，会忽略重复按键。没有可平铺窗口或恢复失败时会显示提示。

## 快捷键

打开「设置 → 工具 → CapsLock → 快捷键」。页面底部显示当前 Karabiner 配置和同步状态。只打开页面不会写入配置。首次使用可直接点「同步规则」，也可以先修改设置再点「应用到当前配置」。切换标签或工具会保留本次运行期间的草稿。

若编辑期间切换了 Karabiner 配置，或配置文件、Dog 规则资源、废弃规则记录有变化，Dog 会停止写入并保留草稿。点「撤销更改」或确认刷新后，页面会重新读取当前配置。

- **总开关**关闭时停用全部八组 Dog 规则，再次开启会恢复各组之前的选择。切换大写锁定和四个方向键随总开关启停，其他七组可单独开关。
- **自定义键位**可修改下表全部 18 个动作。点按右侧的键名，选一个新键。选中已有绑定的键时，确认后两个动作会交换键位。按键前缀固定为 CapsLock。Karabiner 中的规则描述用默认键名识别分组，实际绑定以 Dog 中已应用的键位为准。
- **单按 CapsLock** 默认无操作，也可选发送 Esc 或切换大写锁定。使用组合键时不会额外触发[单按动作](https://karabiner-elements.pqrs.org/docs/json/complex-modifications-manipulator-definition/to-if-alone/)。
- **排除的应用**支持一次选择多个应用。Dog 按[前台应用的标识符](https://karabiner-elements.pqrs.org/docs/json/complex-modifications-manipulator-definition/conditions/frontmost-application/)匹配，匹配时停用整套 Dog 按键规则，保留原有 CapsLock 行为。
- **恢复快捷键默认值**会重置键位、开关和单按行为并清空排除列表，应用前可撤销。窗口和亮度有各自的恢复默认值按钮，偏好由所有 Karabiner 配置共用。

以下说明使用默认键位。使用 `CapsLock + Esc` 切换大写锁定。单独按下或长按 CapsLock 不会切换大写锁定。

同一次按住 CapsLock 期间，使用过其他已启用的 Dog 快捷键后，
再按 Esc 会正常发送 Esc，不切换大写。需要切换时，先松开 CapsLock 和 Esc，
再重新按住 CapsLock 并按 Esc。每轮按住 CapsLock 最多切换一次。
默认在 `~/Library/Logs/Dog/caps-lock-toggle.log` 记录切换请求的时间和触发方式，不记录输入内容。关闭「记录大写锁定切换请求」并应用后，单按和组合键都停止记录，已有日志保留。
若异常发生时没有对应记录，需继续排查系统或其他程序设置大写状态的路径。

| 快捷键 | 功能 |
| --- | --- |
| CapsLock + Esc | 切换大写锁定 |
| CapsLock + h / j / k / l | 左 / 下 / 上 / 右 |
| CapsLock + u / i | 行首 / 行尾（Mac 风格） |
| CapsLock + o | 在下方新起一行 |
| CapsLock + F1 / F2 | 外接显示器硬件亮度降低 / 提高 5 个百分点（Apple Silicon、DDC/CI） |
| CapsLock + f | 切换当前窗口的原生全屏状态 |
| CapsLock + r | 将当前窗口居中，并在屏幕 80% 和 50% 两档大小之间切换 |
| CapsLock + G | 选择当前显示器上的窗口，按回车平铺，再按一次快捷键恢复 |
| CapsLock + n | 把当前窗口移动到下一个屏幕 |
| CapsLock + p | 把当前窗口移动到上一个屏幕 |
| CapsLock + 1 / 2 / 3 | 把当前窗口移动到第 1 / 2 / 3 个屏幕 |

## 外接显示器亮度

同步规则后，默认用 `CapsLock + F1` 降低亮度，`CapsLock + F2` 提高亮度。
该组合键会在 Karabiner 的功能键转换前处理，通常无需额外按 Fn；未按 CapsLock 时，
F1/F2 保持原有行为。若外接键盘在固件层将 F1/F2 转为多媒体键，可能需要按 Fn
或切换键盘的功能键模式。
在「设置 → 工具 → CapsLock → 亮度」中可选每次调节 1、2、5 或 10 个百分点，默认 5 个百分点（四舍五入，至少一个硬件单位），到达边界后停止。每次按键使用当时的步长。浮层默认显示，关闭后仍会提交调节。命令行 `dog brightness up/down` 共用这些偏好。设置页的加减按钮仅用于预览，不会改变实际亮度。
按键后先在目标显示器底部中央更新目标亮度百分比和进度条，显示“调节中”。
连续点按只修改预览；最后一次按键后 1 秒没有新输入，再合并提交最终目标亮度，
显示器实际亮度此时才改变。每轮开始会读取一次硬件亮度校准预览，提交后再读回确认；
首次使用或缓存超过 60 秒时，会先显示“…”直到初次读取完成。
写入期间的新按键仍会立即更新预览，并在下一次停止输入后提交，不被旧结果覆盖。
读写失败时浮层显示“失败”，能读回时显示实际亮度，不能读回时显示“…”；错误同时写入日志。
最后一次调节完成约 1.3 秒后浮层隐藏，常驻服务会在下次调节时复用它。
浮层不抢焦点，也不阻挡鼠标操作。
这是 DDC/CI 硬件亮度调节，需要显示器开启 DDC/CI，且当前连接支持该协议。
只接一个外接屏时直接控制它；多个外接屏时控制鼠标所在外接屏，鼠标位于内置屏时不执行。
不需要运行第三方显示器管理软件，也不需要额外的辅助功能权限。

常驻进程仅在收到调节命令时启动显示器读写任务。
登录、唤醒或重连显示器时不会自动改写亮度。

当前实现支持 Apple Silicon，通过私有 IOKit/CoreDisplay 接口工作；系统升级和不同
显示器/转接器可能影响兼容性。已实测 M1 Pro 的机身 HDMI 连接 F27G10U，支持亮度读写。
包含 MCDP29xx HDMI 桥接芯片的特殊寻址处理，不能据此保证所有 HDMI 显示器均可用。
暂不支持 Intel Mac，不提供软件遮罩降亮度。

```bash
# 查看外接屏 ID（ID 可能随重新连接变化）
~/.local/bin/dog brightness list
# 读取当前亮度，或调高/调低
~/.local/bin/dog brightness get
~/.local/bin/dog brightness up
~/.local/bin/dog brightness down
# 可在命令末尾指定 list 输出的显示器 ID
~/.local/bin/dog brightness get 3
```

快捷键先将输入写入每个屏幕独立的目标状态，由后台任务合并调节，硬件读写串行进行。
等待硬件锁超过 3 秒的操作报错退出。支持反复点按；目前不提供按住 F1/F2 自动连调。
快捷键错误见 `~/Library/Logs/Dog/service.log`，命令行 `--background` 的亮度日志见同目录下的 `brightness.log`。
若读取失败，检查显示器的 DDC/CI 设置、HDR/预设模式和连接方式。
代码来源及 MIT 许可见 [第三方声明](THIRD_PARTY_NOTICES.md)。

## 窗口命令

Swift 程序也支持直接调用。窗口操作期间会忽略新的窗口命令，避免积压后误操作其他窗口。亮度调节独立处理。命令行用 `--background` 时，子进程日志位于 `~/Library/Logs/Dog/window.log`。

```bash
~/.local/bin/dog window next
~/.local/bin/dog window prev
~/.local/bin/dog window 1
~/.local/bin/dog window fullscreen
~/.local/bin/dog window resize
~/.local/bin/dog window tile
~/.local/bin/dog window tile-select
~/.local/bin/dog window --help
```

### 跨屏行为

跨屏操作由 [Swift 窗口模块](src/move-window-display.swift) 实现。

- 跨屏时保持窗口原尺寸；只有目标屏幕放不下时才会等比缩小，不会主动放大小窗口；
- 尽量保持窗口在屏幕中的相对位置，并自动校正到菜单栏和 Dock 之外的可视区域；
- 已铺满当前屏幕可用区域的窗口，跨屏后会尝试重新铺满目标屏幕；如果应用限制尺寸而无法铺满，只要窗口中心已进入目标屏幕，就保留实际大小，不会移回原屏幕；
- 最大化按窗口几何尺寸识别。应用自身仅放大到内容大小、没有铺满屏幕的 Zoom 窗口，按普通窗口处理；
- 只会使用屏幕的可视区域，不会压到菜单栏和 Dock；
- 遇到原生全屏窗口时，会自动退出全屏、移动到目标显示器，然后在目标显示器恢复全屏。如果应用或 macOS 拒绝切换，会响一声提示音。
- 常驻服务在收到命令时记录前台应用，超过 250 毫秒仍无法定位目标就跳过。缩放、全屏和跨屏操作开始前会核对进程 ID 与窗口 ID，焦点已变化则忽略。操作中始终绑定同一窗口。

## 应用图标

菜单栏使用独立的 [单色黑柴 SVG](Resources/DogMenuTemplate.svg)，画布为 20 × 20 点。AppKit 按模板图像绘制，颜色随菜单栏背景自动调整。

访达右键菜单和设置中的「菜单项目」共用[单色线条图标](Resources/FinderIcons)，按 16 × 16 点显示。「Dog」子菜单和「打开 Dog…」沿用菜单栏的黑柴。构建时，主应用和访达扩展各自打包一份图标。扩展在每次打开菜单时按当前外观为图标着色，深色模式下使用浅色线条。

浅色模式下，访达把扩展图标当作固定图片显示。Dog 使用已有的辅助功能权限，在访达选中 Dog 菜单项时，在原图标位置显示同一图标的白色版本。这个透明图层不接收点击，移出选中行或关闭菜单时消失。未授权或菜单布局不匹配时保留原图标。目前适配行高为 24 点的菜单。

黑柴图标的源文件是 [AppIcon.icon](Resources/AppIcon.icon)，可用 Icon Composer 打开。[五个 SVG 图层](Resources/AppIcon.icon/Assets) 共用 1024 × 1024 画布，圆角由 macOS 裁切。修改图形时编辑 SVG，调整图层顺序和外观时使用 Icon Composer。

`./build.sh` 使用 Xcode 26 或更新版本的 `actool` 编译图标。只有命令行工具或使用旧版 Xcode 时，脚本会打包 [AppIcon.icns](Resources/AppIcon.icns)。修改源文件后，在仓库根目录用完整的 Xcode 同步这份备用图标。

```bash
(
    set -e
    output="$(mktemp -d)"
    trap 'rm -rf "$output"' EXIT
    xcrun actool Resources/AppIcon.icon --compile "$output" --platform macosx \
        --target-device mac --minimum-deployment-target 13.0 --app-icon AppIcon \
        --standalone-icon-behavior all --output-partial-info-plist "$output/icon.plist"
    cp "$output/AppIcon.icns" Resources/AppIcon.icns
)
```

## 回归检查

在仓库根目录运行 `python3 tests/test_macos.py` 检查合并编译、访达扩展编译与通信、模板和文件操作、窗口操作、亮度防抖与互斥、签名与验签失败处理、重复安装、规则同步和服务通信。安装测试会模拟钥匙串查询、签名工具和应用的退出与启动。测试使用临时目录、模拟显示器和独立的测试接收器，不修改现用配置，也不移动窗口或调节显示器亮度。

运行 `python3 tests/test_file_tools.py` 验证压缩与分卷、原件保护、浏览与编辑、选择解压、密钥管理、密码和公钥加解密及签名验签。测试临时打包真实工具，在独立的临时目录生成测试密钥。OpenPGP 引擎测试可运行 `(cd Vendor/OpenPGP && go test -mod=readonly ./...)`。

在有图形界面的 Mac 上运行 `python3 tests/test_settings.py`，验证设置窗口、菜单栏、文件打开与预览、登录项状态、更新偏好和更新日志的下载条件。测试还会检查访达请求能否打开文件模板、编辑排除规则时能否延后跳转，以及切换标签后能否保留密钥导入提示。测试应用使用独立的应用标识和构建所用的 Sparkle 框架，模拟登录项、访达扩展和 OpenPGP 引擎。首次运行会下载并校验 Sparkle。

## 性能压测

在仓库根目录运行 `python3 tests/benchmark.py`。默认每个场景运行 3 轮，可用 `--runs 5` 指定轮数。脚本按发布版优化参数编译，在临时目录测试快捷键通信、访达批量菜单筛选、压缩包索引和搜索、文件 SHA-256 校验及 ZIP 压缩和解压。解压后逐个核对文件内容。压测不依赖已安装的 Dog，也不会移动窗口或调节亮度。

快捷键延迟从实际发送前算到接收回调，只统计发送成功的报文。不限速压测单独报告系统拒收数，并核对成功发送数和回调数。文件测试使用刚写入的样本，可能命中系统缓存。峰值内存是各轮测试进程的最大常驻内存，包含测试数据，同一进程内的指标共享此值，不含 7-Zip 子进程。

## 版本与发布

根目录 `VERSION` 是唯一版本来源。使用三段十进制数字，每段范围为 0 到 65534。脚本同步 `Info.plist` 的显示版本与构建版本。菜单、命令行 `dog --version`、磁盘镜像和更新清单都从这些信息取值。

```bash
./scripts/version.py get         # 查看版本
./scripts/version.py check       # 只读检查
./scripts/version.py sync        # 手动修改 VERSION 后同步
./scripts/build.py               # 在 macOS 生成 dist/Dog-<版本>-macOS-universal.dmg
./scripts/release.py --notes-only
```

构建默认先检查版本，仅显式传入 `--no-check` 可跳过一致性检查。本地构建需要 Apple Development 身份，无需 Sparkle 私钥。发布前可运行 `python3 tests/test_release.py` 和 `python3 tests/test_macos.py`。

1. 任选一条命令递增版本，分别为 `./scripts/version.py bump-patch`、`./scripts/version.py bump-minor` 或 `./scripts/version.py bump-major`。要添加本次补充说明，可在根目录编写 `RELEASE_NOTES.md`，下次发布前更新或移除。安装说明维护在 [installation.md](.github/installation.md)。
2. 提交 `VERSION`、`Info.plist` 及其他相关改动。**任何分支的推送只要变更根目录的 `VERSION`，都会触发公开发布**。首次加入该文件也会触发。只有版本号高于所有已发布的稳定版时，才会将该版本设为最新版本并切换 Sparkle 更新源。
3. 在 [Actions](https://github.com/iuxt/Dog/actions/workflows/release.yml) 确认构建和签名成功，核对 [Releases](https://github.com/iuxt/Dog/releases) 中的 `v<版本>` 标签、发布说明、通用 DMG、同名的 `.md` 更新日志和 `appcast.xml`。

GitHub Actions 使用 `xcode-27` 运行器，签名前校验 Xcode 和 macOS SDK 主版本均为 27。最低部署版本仍为 macOS 13。

GitHub Actions 从仓库密钥 `MACOS_CERTIFICATE_P12`（Base64 编码的 Apple Development 证书及其私钥）和 `MACOS_CERTIFICATE_PASSWORD`（副本的导入密码）加载签名身份。工作流通过 [ci-build.sh](scripts/ci-build.sh) 创建临时钥匙串，仅从中选证，调用 `./scripts/build.py` 完成构建和验签，退出时清理。换证时同时更新这两个密钥。切勿提交证书包或密码。

工作流从上一个可达的正式版本标签开始提取最多 100 条非合并、非纯版本号提交，按时间倒序排列。首次发布读取全部历史。更新日志单独发布为 Markdown 文件，安装说明仅附在 GitHub 发布页。DMG 和更新日志的签名分别放在更新清单对应的 `sparkle:edSignature` 属性中，清单本身也签名。应用仅内置对应公钥。仓库 Actions 密钥 `SPARKLE_PRIVATE_KEY` 只在签名步骤传给 Sparkle 工具，勿将私钥放进项目。
