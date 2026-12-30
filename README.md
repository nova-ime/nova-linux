<img src="resources/brand/xingyu-512.png" width="96" alt="星语">

# Nova 星语 Linux 移植目录

各发行版由各自的维护者提供安装包。常规版本的下载地址、SHA-256 和对应的星语版本登记在 [ports.json](ports.json)。

| 发行版 | 维护者 | 状态 |
| --- | --- | --- |
| Arch Linux · x86_64 | [Hikari16665](https://github.com/Hikari16665) | [GitHub Releases](https://github.com/nova-ime/nova-linux/releases) |
| Arch Linux (CN Mirror) · x86_64 | [Hikari16665](https://github.com/Hikari16665) | [普通版安装](#中国大陆镜像) · [Niri 预览版](#niri-预览版) |
| Ubuntu 26.04 · x86_64 | 待认领 | 最小实现，待认领 |
| Debian 13 · x86_64 | 待认领 | 最小实现，待认领 |

Arch 移植基于 Fcitx 5，使用 Nova 彩色候选窗，CPU 需支持 AVX2。安装和源码构建参见 [Arch 说明](INSTALL.md)。新增移植和更新安装包参见 [目录登记方式](docs/ports.md)。

Ubuntu 和 Debian 的最小实现使用 Fcitx 5 普通候选窗。本次已在本地容器中验证两个发行版的构建、安装升级和 IBus 输入。

## Arch Linux 预发布版

[v1.0.6.3-beta.14 安装包与升级说明](https://github.com/nova-ime/nova-linux/releases/tag/v1.0.6.3-beta.14) · [中国大陆镜像安装脚本](https://artipub.oss-cn-beijing.aliyuncs.com/nova-linux/releases/v1.0.6.3-beta.14/install-arch-cn.sh)

本次预发布对应 [macOS](https://github.com/nova-ime/nova-macos/releases/tag/v1.0.6.3-beta.14) 和 [Windows](https://github.com/nova-ime/nova-windows/releases/tag/v1.0.6.3-beta.14) 的 `v1.0.6.3-beta.14`。使用 Niri 的用户可直接安装基于此版本的 [Niri 预览版](#niri-预览版)。

| 功能 | 使用方法 |
| --- | --- |
| 本地词库与短语 | 在「插件」导入搜狗细胞词库、Rime 词库或文本词表。在「高级」管理短语、恢复屏蔽的词条。 |
| 皮肤工坊 | 在「外观」预览主题，确认后点「应用主题」。[Linux 版工坊](https://github.com/Hikari16665/Nova-skin-studio-linux) 可单独安装。 |
| 离线听写 | 在「插件」下载语音包，到「语音」启用。按住右 Alt 说话，松开上屏，Esc 取消。 |
| 推理后端 | 默认使用 CPU。含 Vulkan 模块的构建可在「高级」选择核显或独显优先。 |

更多说明见[设置与使用](docs/usage.md)和[插件说明](plugins/README.md)。

## Arch Linux 安装

普通版用户请先按 [安装包说明](package/README.md) 安装系统依赖，再从 GitHub Release 或中国大陆镜像任选其一，以普通用户安装正式版 `v1.0.6`。

### GitHub Release

```bash
(
  set -e
  version=v1.0.6
  package="nova-linux-$version-arch-x86_64"
  url="https://github.com/nova-ime/nova-linux/releases/download/$version"
  work=$(mktemp -d)
  trap 'rm -r -- "$work"' EXIT
  cd -- "$work"
  curl -fSLO "$url/$package.tar.gz"
  curl -fSLO "$url/SHA256SUMS"
  sha256sum --check --ignore-missing SHA256SUMS
  tar -xzf "$package.tar.gz"
  bash "$package/install.sh"
)
```

### 中国大陆镜像

```bash
(
  set -e
  work=$(mktemp -d)
  trap 'rm -r -- "$work"' EXIT
  curl -fSL https://artipub.oss-cn-beijing.aliyuncs.com/nova-linux/releases/v1.0.6/install-arch-cn.sh \
    -o "$work/install-arch-cn.sh"
  bash "$work/install-arch-cn.sh"
)
```

### Niri 预览版

**`v1.0.6.3-beta.14-niri.1`** 面向 Arch Linux x86_64，要求 CPU 支持 AVX2，Fcitx 版本至少为 5.1.23。Niri 版使用独立的配置、词库和插件目录，可以和普通版同时安装。安装时不会重启当前输入法。

[完整安装包](https://artipub.oss-cn-beijing.aliyuncs.com/nova-linux/releases/v1.0.6.3-beta.14-niri.1/nova-linux-v1.0.6.3-beta.14-niri.1-arch-x86_64.tar.gz) · [配套源码](https://artipub.oss-cn-beijing.aliyuncs.com/nova-linux/releases/v1.0.6.3-beta.14-niri.1/nova-linux-v1.0.6.3-beta.14-niri.1-source.tar.gz) · [SHA256SUMS](https://artipub.oss-cn-beijing.aliyuncs.com/nova-linux/releases/v1.0.6.3-beta.14-niri.1/SHA256SUMS)

按 [Niri 说明](docs/niri.md#安装) 安装系统依赖后，以普通用户运行以下命令。命令先校验安装脚本，脚本再从同一镜像下载并校验安装包。

```bash
(
  set -eu
  work=$(mktemp -d)
  trap 'rm -r -- "$work"' EXIT
  cd -- "$work"
  url=https://artipub.oss-cn-beijing.aliyuncs.com/nova-linux/releases/v1.0.6.3-beta.14-niri.1
  curl -fsSL "$url/install-arch-cn.sh" -o install-arch-cn.sh
  echo 'd140c164a9da76825346ffefa6af435ee8cbfcc8668de1d391a906a214420bf9  install-arch-cn.sh' | sha256sum -c -
  bash install-arch-cn.sh
)
```

支持 XDG 自启动的桌面会在下次登录 Niri 时加载。若已独立登录 Niri，想立即启用，请先提交正在编辑的文字，再运行以下命令重启当前 Niri 会话的 Fcitx。如果其他桌面的 Fcitx 正在占用同一用户的会话总线，启动器会保留原实例并退出。

```bash
nova="${XDG_DATA_HOME:-$HOME/.local/share}/nova-niri/nova-niri"
"$nova" --restart
"$nova" --status
```

新配置默认提供英文键盘和 Nova 全拼，按 **Ctrl+空格** 切换。在应用菜单中搜索 **Nova 星语设置 (Niri)**，或在上面的终端运行 `"$nova" --settings`。进入「输入方式」即可切换自然码等打法。自启动配置和回退步骤见 [Niri 说明](docs/niri.md)。

## 使用

普通版用户在 Fcitx 5 的「输入法」列表中添加「Nova 星语（全拼）」和「Nova 星语（自然码）」。使用 KDE Wayland 时，在系统设置的「虚拟键盘」中选择 Fcitx 5。

| 操作 | 按键 |
| --- | --- |
| 提交整句 | 空格 |
| 切换中英文 | 单按 Shift |
| 切换当前词块 | Tab / Shift+Tab |
| 换成某个备选 | 按对应数字，或点击备选 |
| 在句内移动 | 左右方向键，或点击原始字母 |
| 翻候选页 | Page Up / Page Down |

彩色候选窗由 Fcitx 5 的 Classic UI 提供。应用使用原生 Wayland 输入协议时，KWin 或 Niri 会将候选窗放在文本光标附近。若 Qt 应用通过自己的 Fcitx 输入模块绘制候选窗，它会显示框架提供的普通候选列表。KDE 用户将 Fcitx 5 设为虚拟键盘后，可用 `env QT_IM_MODULE=wayland kate` 启动走原生协议的 Kate。

## 验证

`scripts/test.sh` 在隔离的 Fcitx 配置目录里验证官方模型加载、全拼和自然码上屏、Shift 切换、Tab 选块、点击改词、跨应用焦点清理和密码输入透传。

- **KDE** 使用隔离的 KWin 6.8.3 会话和原生 Qt Wayland 编辑控件进行验证。
- **Niri** 使用单输出的嵌套 Niri 26.12 会话。已验证 Qt、GTK、Firefox、Chromium、DMS Spotlight、Fuzzel 及 xwayland-satellite 下的输入。独立登录和多显示器仍待验证。查看[整包复测步骤](docs/niri.md#复测)和 [#5 测试记录](https://github.com/nova-ime/nova-linux/issues/5)。

## 反馈问题

请在本仓库的 Issues 提交问题，附上发行版、桌面会话、Fcitx 5 版本和复现步骤。

## 致谢

- [Nova 星语和 `nova-ui`](https://github.com/nova-ime/nova-macos)
- [Nova 模型](https://github.com/nova-ime/nova-model) · [ONNX Runtime](https://github.com/microsoft/onnxruntime)
- [星语皮肤工坊](https://github.com/Violet-Ever86/Nova-skin-studio) · [Linux 移植](https://github.com/Hikari16665/Nova-skin-studio-linux)
- [Fcitx 5](https://github.com/fcitx/fcitx5) · [librime](https://github.com/rime/librime) · [librime-lua](https://github.com/hchunhui/librime-lua) · [ggml](https://github.com/ggml-org/ggml)
- [万象拼音词库](https://github.com/amzxyz/rime-wanxiang)（CC BY 4.0）

本移植按 [GPL v3](LICENSE.txt) 发布。星语图标来自 Nova 上游，Fcitx 5 补丁和上游依赖保留各自的许可证。
