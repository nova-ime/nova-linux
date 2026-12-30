# 应用兼容性

Nova Linux 是 Fcitx 5 输入法。应用通过桌面环境、工具包输入法模块或 XIM 与 Fcitx 通信，候选窗的位置和样式取决于这条连接。

## KDE Plasma Wayland

将系统设置中的「虚拟键盘」设为 Fcitx 5。原生 Wayland 应用通过 KWin 接收输入，彩色候选窗可以跟随文本光标。Qt 6.7 及以上可用 `QT_IM_MODULES="wayland;fcitx;ibus"` 设置回退顺序。Firefox 需要运行在 Wayland 后端并使用原生 Wayland 文本输入。全局 `GTK_IM_MODULE=fcitx` 或 `QT_IM_MODULE=fcitx` 会让部分应用走工具包模块，候选列表可能由应用自己的组件绘制。可在单个应用的启动环境中选择所需模块。参见 [Fcitx 的 KDE Wayland 配置说明](https://fcitx-im.org/wiki/Using_Fcitx_5_on_Wayland#KDE_Plasma)。

## Niri Wayland

Arch x86_64 的 [Niri 独立包](https://github.com/nova-ime/nova-linux/issues/5) 配有专用前端，安装后独立登录 Niri 即可使用。让 Fcitx 继承登录会话的 Wayland 连接，保留应用自己的沙箱设置。原生 Qt 和 GTK 优先使用 Wayland。通过 xwayland-satellite 运行的 X11 客户端可按需指定工具包模块或 XIM。

## GNOME Wayland 和 IBus

GNOME Shell 可通过 Fcitx 5 的 IBus 前端接收预编辑和上屏。按 Fcitx 文档启动 Fcitx 5 后，在 Fcitx 中选择 Nova。建议先使用 `--standard-panel` 安装，候选显示随 GNOME Shell、工具包和 Kimpanel 扩展的配置而定。[Fcitx 的 GNOME Wayland 配置说明](https://fcitx-im.org/wiki/Using_Fcitx_5_on_Wayland#GNOME)

## XWayland 和 Minecraft

使用 XIM 的 XWayland 程序需要 `XMODIFIERS=@im=fcitx`。以 Forge 1.20.1 为例，游戏的 GLFW 窗口在初始化时建立 XIM 上下文。如果只输入拉丁字母，先用 `xprop -root XIM_SERVERS` 检查当前 X 显示是否注册了 `@server=fcitx`。在 Plasma Wayland 中，可将虚拟键盘先切为「无」，应用后再切回 Fcitx 5，然后重开游戏。Minecraft 26.3 在 Linux 改用 SDL3，并优先使用原生 Wayland。[Minecraft 26.3 官方说明](https://www.minecraft.net/en-us/article/minecraft-java-edition-26-3)
