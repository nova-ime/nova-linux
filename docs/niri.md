# Nova 星语 · Niri 版

`v1.0.6.3-beta.15-niri.1` 面向 Arch Linux x86_64 及声明 `ID_LIKE=arch` 的衍生系统，需要 AVX2。安装包包含经典和智能音形两种引擎、拼音整句模型、词库、四种候选窗、设置和插件管理。新装默认使用 2.0，升级保留原来的引擎选择。本版使用 CPU，不包含实验性联想模型。KDE 和普通版使用原来的目录。

## 安装

系统需已有 Niri Wayland 和 Fcitx 5.1.23 或更高版本。已验证 Niri 26.12、Fcitx 5.1.23。安装缺少的系统依赖时可用下面的命令。仅使用原生 Wayland 的桌面可以省去最后一行的 XWayland 组件。

```bash
sudo pacman -S --needed fcitx5 fontconfig python leveldb marisa opencc yaml-cpp \
  cairo pango gdk-pixbuf2 librsvg yoga libxcb xcb-util xcb-util-wm wayland \
  gtk4 python-gobject shared-mime-info systemd curl \
  fcitx5-gtk fcitx5-qt xwayland-satellite xorg-xwayland
```

在解压后的目录用普通用户运行 `./install.sh`。也可以从中国大陆镜像直接安装。脚本仅从同一版本目录获取校验文件和安装包。

```bash
(
  set -eu
  tmp=$(mktemp -d)
  trap 'rm -r -- "$tmp"' EXIT
  url=https://artipub.oss-cn-beijing.aliyuncs.com/nova-linux/releases/v1.0.6.3-beta.15-niri.1
  curl -fsSL "$url/install-arch-cn.sh" -o "$tmp/install.sh"
  bash "$tmp/install.sh"
)
```

安装不会重启当前桌面的输入法。支持 XDG 自启动的桌面会在下次独立登录 Niri 后启动。启动器只接手已核实属于当前 Niri 会话的 Fcitx。若同一用户的 D-Bus 上已有其他桌面的 Fcitx，启动器会保留原实例并退出。

若桌面没有运行 XDG 自启动，可在 Niri 配置加入以下一行，安装时传入 `--no-autostart`。只选择一种自启动方式。

```kdl
spawn-sh-at-startup "exec \"${XDG_DATA_HOME:-$HOME/.local/share}/nova-niri/nova-niri\" --autostart"
```

已经登录 Niri 时，可以手动启动。先完成正在编辑的拼音，`--restart` 会重启当前 Niri 的 Fcitx。不要在嵌套预览里切换现有桌面的输入法。

```bash
nova="${XDG_DATA_HOME:-$HOME/.local/share}/nova-niri/nova-niri"
"$nova" --restart
```

应用菜单搜索 **Nova 星语设置 (Niri)**，也可在终端查看状态和打开设置。

```bash
nova="${XDG_DATA_HOME:-$HOME/.local/share}/nova-niri/nova-niri"
"$nova" --status
"$nova" --settings
```

## 输入与排查

- 新配置提供英文键盘与 Nova 全拼。在「输入方式」选择自然码等打法。默认入口仍名为「Nova 星语（全拼）」。空格提交，数字或鼠标选备选，Tab / Shift+Tab 选词块，Page Up / Page Down 翻页，Esc 取消。
- Ctrl+空格切换英文键盘和 Nova。Fcitx 默认的左 Shift 是临时切换，未绑定全局快捷键的右 Shift 可在 Nova 内切换中英文。已有自定义热键以配置为准。
- 原生 Wayland 走 text-input-v3 和 input-method-v2。尽量不要全局指定 `GTK_IM_MODULE=fcitx` 或 `QT_IM_MODULE=fcitx`。较新 Qt 可用 `QT_IM_MODULES="wayland;fcitx;ibus"`。若 Chromium 或 Electron 没启用 Wayland 输入，可在应用启动参数中指定 `--ozone-platform=wayland --enable-wayland-ime --wayland-text-input-version=3`。
- Fcitx 应继承正常登录时 Niri 提供的 `WAYLAND_DISPLAY`。不要把它写死为某个编号。以 `-restricted` 结尾的连接不提供输入法前端所需的协议，启动器会跳过接手。沙箱应用本身继续沿用各自的权限。
- 旧 X11 客户端按需单独设置 `GTK_IM_MODULE=fcitx`、`QT_IM_MODULE=fcitx` 或 `XMODIFIERS=@im=fcitx`。xwayland-satellite 的部分带标题栏窗口需要补偿内容区偏移。Nova 在显示 X11 候选窗时异步请求 Niri 当前焦点窗口的几何信息。响应可能含窗口标题，模块只使用焦点标志和尺寸，不保存响应。无匹配时采用 Fcitx 原位置。
- 应用需要正确标记密码或敏感输入框。仅把文字画成圆点，仍向合成器报告普通文本框的控件无法可靠识别。
- 设置、词库和插件独立保存在 `$XDG_DATA_HOME/nova-niri/share/fcitx5`，Fcitx 配置在 `$XDG_CONFIG_HOME/nova-niri/fcitx5`。默认数据根目录是 `~/.local/share`，配置根目录是 `~/.config`。安装不复制其他桌面的词库和个人资料。
- 重新安装即可升级。用 `./install.sh --no-autostart` 可取消本包创建的自启动入口。若手动添加过 KDL 启动行，也请移除。下次登录后使用原来的 Fcitx，保留 Niri 专用数据。

## 来源与构建

本版与 [Nova Linux beta.15](https://github.com/nova-ime/nova-linux/tree/v1.0.6.3-beta.15) 使用同一份源码，构建时单独启用 Niri 适配。[下载配套源码](https://artipub.oss-cn-beijing.aliyuncs.com/nova-linux/releases/v1.0.6.3-beta.15-niri.1/nova-linux-v1.0.6.3-beta.15-niri.1-source.tar.gz) · [SHA256SUMS](https://artipub.oss-cn-beijing.aliyuncs.com/nova-linux/releases/v1.0.6.3-beta.15-niri.1/SHA256SUMS)

项目采用 GPL-3.0，Fcitx 5 模块及第三方依赖保留原许可，详见包内 `LICENSE.txt` 和 `licenses/`。模型、词表和词库出处见安装包的 `docs/arch-package.md`。在配套源码目录中按 `INSTALL.md` 安装构建依赖后，运行以下命令。

```bash
NOVA_NIRI=1 scripts/build.sh --nova-panel
scripts/package-release.sh v1.0.6.3-beta.15-niri.1 .build/dist
```

## 复测

在 Arch 上可用普通用户执行整包测试。测试需要已安装的 Niri 和 xwayland-satellite、构建依赖及下面的测试工具。脚本使用独立的 Xvfb、D-Bus 和临时用户目录，在断网的嵌套 Niri 里安装并输入测试文字。它不操作当前登录桌面。

```bash
sudo pacman -S --needed bubblewrap xorg-server-xvfb xorg-xauth xorg-xdpyinfo \
  xorg-xwininfo libxtst pyside6 gtk3
scripts/test-niri.sh .build/dist/*-niri.1-arch-x86_64.tar.gz
```

安装 Firefox 和 Chromium 后，给上面的测试命令加上 `NOVA_TEST_BROWSERS=1` 可验证普通框和密码框的连续切换。当前验证覆盖单输出嵌套会话，尚未覆盖物理机注销重登和多显示器。完整记录见 [nova-linux #5](https://github.com/nova-ime/nova-linux/issues/5)。
