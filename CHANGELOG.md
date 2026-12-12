# 更新记录

## 未发布

- 支持 Nova-1 模型家族：在「选项」页切换内置 Nova-1 和已安装的 Lite、Large、Ultra。Linux 版用处理器计算。
- 设置窗口内置插件市场：浏览、安装和更新官方插件，下载后先校验整包 SHA-256。输入法本身仍不联网。

## v1.0.6

- 同步 Nova macOS 正式版的输入方案和语言模型，保留 Linux 的静态 ggml 和加载线程回收。
- 发布 Arch Linux x86_64 正式安装包，并同步中国大陆镜像。

## v1.0.5.5-rc.1

- 提供原生 GTK 设置窗口，支持切换输入方式、输入选项、候选窗主题和插件管理。
- 支持插件市场的符号、日期、表情和 Lua 钩子。旧辅助码表会在升级时迁移并重新编译。
- 增加 Arch Linux 中国大陆镜像与独立安装脚本。Ubuntu 和 Debian 保留普通候选窗的最小实现及 CI 验证。

## v0.2.0-rc.1

- 收录与其他平台共享的候选窗、模型插件和输入方案源码，并使用固定的 librime 子模块。
- 增加 Arch Linux CI，以及安装升级、IBus 上屏和系统 Rime 共存检查。
- 安装器按构建内容识别版本，支持换目录后重复安装和切换候选窗。
- 补充 KDE、GNOME、Firefox 和 Minecraft 的输入法连接说明。
- 提供 Arch Linux、Ubuntu 26.04 LTS 和 Debian 13 的 x86_64 安装包。Arch 包包含 Nova 彩色候选窗，Ubuntu 和 Debian 包使用 Fcitx 5 普通候选窗。

## v0.1.0

- 提供面向 Arch 系 x86_64 和 Fcitx 5 的 Linux 源码构建。
- 支持全拼、自然码双拼和本地 GPT‑2 整句重排。
- 支持在 KDE Wayland 下显示彩色分块候选窗，通过键盘或鼠标逐块改词。
- 支持用户级安装和升级，提供隔离的 Fcitx 5 验证脚本。
