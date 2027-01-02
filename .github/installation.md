## 安装说明

1. 需要 macOS 13 或更高版本。安装 Karabiner-Elements 16 或更新版本，先打开一次并授予所需权限。
2. 下载通用 DMG，将 Dog.app 拖到「应用程序」，从那里打开 Dog，并允许辅助功能权限。此构建使用 Apple Development 证书签名，未经 Apple 公证。
3. 打开 Dog 的「设置 → 工具 → CapsLock → 快捷键」，点击「同步规则」。可在这里修改键位和排除应用，在「窗口」中检查窗口控制权限，在「亮度」中调整步长。同步使用系统 Python 3，需要 Xcode 命令行工具。

也可在终端同步当前 Karabiner 配置。

```bash
/Applications/Dog.app/Contents/MacOS/Dog sync-rules
```

从菜单栏的黑柴图标打开「设置…」，可管理登录项、菜单栏图标和软件更新。隐藏图标后，重新打开 Dog 即可返回设置。[源码安装、权限与快捷键说明](https://github.com/iuxt/Dog#安装与更新)
