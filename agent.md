# Dog 开发约定

- 项目只支持 macOS。安装脚本和 Karabiner 规则放在仓库根目录，Swift 源码放在 `src/`，测试放在 `tests/`。
- 不兼容 Dog 旧版本。接口、规则或数据格式变更时，直接更新实现、调用方、测试和文档，删除旧入口和迁移逻辑。
- 只安装 `dog`。窗口和亮度操作分别使用 `window` 和 `brightness` 子命令，不创建旧命令的软链接。
- 在仓库根目录运行 `python3 tests/test_macos.py` 验证改动。
