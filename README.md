<img src="resources/brand/xingyu-512.png" width="96" alt="星语">

# Nova 星语 for Linux
项目目前处在初始阶段，欢迎协助开发。
Linux发行版本较多，因此各发行版由各自的维护者提供安装包。常规版本的下载地址如下：

| 发行版 | 维护者 | 状态 |
| --- | --- | --- |
| Arch Linux · x86_64 | [Hikari16665](https://github.com/Hikari16665) | [GitHub Releases](https://github.com/nova-ime/nova-linux/releases) |
| Arch Linux (CN Mirror) · x86_64 | [Hikari16665](https://github.com/Hikari16665) | [安装普通版](#中国大陆镜像) · [安装Niri预览版](#niri-预览版安装) |
| Ubuntu 26.04 · x86_64 | 待认领 | 最小实现，待认领* |
| Debian 13 · x86_64 | 待认领 | 最小实现，待认领* |

Arch 移植基于 Fcitx 5，使用 Nova 彩色候选窗，在使用前请先确定CPU需支持 AVX2。  
安装和源码构建参见 [Arch 说明](INSTALL.md)。如果你想新增移植和更新安装包，请参见 [目录登记方式](docs/ports.md)。  
*最小实现：当前已经在代码层面完成了实现，但还没有做前端和平台特化。

## Arch Linux 测试版安装

[v1.0.6.3-beta.15](https://github.com/nova-ime/nova-linux/releases/tag/v1.0.6.3-beta.15) · [中国大陆镜像安装脚本](https://artipub.oss-cn-beijing.aliyuncs.com/nova-linux/releases/v1.0.6.3-beta.15/install-arch-cn.sh)

本次预发布对应 [macOS](https://github.com/nova-ime/nova-macos/releases/tag/v1.0.6.3-beta.15) 和 [Windows](https://github.com/nova-ime/nova-windows/releases/tag/v1.0.6.3-beta.15) 的 `v1.0.6.3-beta.15`。使用 Niri 的用户可直接安装基于此版本的 [Niri 预览版](#niri-预览版安装)。

| 功能 | 使用方法 |
| --- | --- |
| 智能音形 2.0 | 新装默认启用，升级保留原引擎。在「输入方式」切换 1.0 与 2.0。双拼支持小写直输辅助码。 |
| 输入选项 | 在「选项」分别开启中英混输、简拼、智能纠错。每页可显示 3 至 9 个备选。 |
| 候选窗 | 在「外观」选择分词词块、经典整句、横排单行或输入框。输入框模式下按 Tab 后可用数字选词。 |
| 本地词库与短语 | 在「插件」导入搜狗细胞词库、Rime 词库或文本词表。在「高级」管理短语、恢复屏蔽的词条。 |
| 皮肤工坊 | 在「外观」预览主题，确认后点「应用主题」。[Linux 版工坊](https://github.com/Hikari16665/Nova-skin-studio-linux) 可单独安装。 |
| 离线听写 | 在「插件」下载语音包，到「语音」启用。按住右 Alt 说话，松开上屏，Esc 取消。 |
| 推理后端 | 默认使用 CPU。含 Vulkan 模块的构建可在「高级」选择核显或独显优先。 |

还可以查阅[设置与使用](docs/usage.md)和[插件说明](plugins/README.md)。

## Arch Linux 脚本一键安装

在运行下列代码前，请先按照[安装包说明](package/README.md)安装系统依赖，再从 GitHub Release 或中国大陆镜像任选其一，以普通用户安装正式版 `v1.0.6`。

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

### Niri 预览版安装

**`v1.0.6.3-beta.15-niri.1`** 面向 Arch Linux x86_64，要求 CPU 支持 AVX2，Fcitx 版本至少为 5.1.23。

[完整安装包](https://artipub.oss-cn-beijing.aliyuncs.com/nova-linux/releases/v1.0.6.3-beta.15-niri.1/nova-linux-v1.0.6.3-beta.15-niri.1-arch-x86_64.tar.gz) [配套源码](https://artipub.oss-cn-beijing.aliyuncs.com/nova-linux/releases/v1.0.6.3-beta.15-niri.1/nova-linux-v1.0.6.3-beta.15-niri.1-source.tar.gz) [SHA256SUMS](https://artipub.oss-cn-beijing.aliyuncs.com/nova-linux/releases/v1.0.6.3-beta.15-niri.1/SHA256SUMS)

按 [Niri 说明](docs/niri.md#安装) 安装系统依赖后，以普通用户运行以下命令即可安装。

```bash
(
  set -eu
  work=$(mktemp -d)
  trap 'rm -r -- "$work"' EXIT
  cd -- "$work"
  url=https://artipub.oss-cn-beijing.aliyuncs.com/nova-linux/releases/v1.0.6.3-beta.15-niri.1
  curl -fsSL "$url/install-arch-cn.sh" -o install-arch-cn.sh
  echo '15391e117370d49e8f43b61713c18021a58263cb47b66cbc79c2e99f1a3198ed  install-arch-cn.sh' | sha256sum -c -
  bash install-arch-cn.sh
)
```
默认会在会话中注册XDG自启动。如果现有session也可以运行下方代码重启：

```bash
nova="${XDG_DATA_HOME:-$HOME/.local/share}/nova-niri/nova-niri"
"$nova" --restart
"$nova" --status
```

自启动配置和回退步骤请查看 [Niri 说明](docs/niri.md)。

## 使用

普通版用户在 Fcitx 5 的「输入法」列表中，可以添加「Nova 星语（全拼）」和「Nova 星语（自然码）」。使用 KDE Wayland 时，需要注意先要在系统设置的「虚拟键盘」中选择 Fcitx 5。

| 操作 | 按键 |
| --- | --- |
| 提交整句 | 空格 |
| 切换中英文 | 单按 Shift |
| 切换当前词块 | Tab / Shift+Tab |
| 换成某个备选 | 按对应数字，或点击备选 |
| 在句内移动 | 左右方向键，或点击原始字母 |
| 翻候选页 | Page Up / Page Down，或 `-` / `=` |

彩色候选窗由 Fcitx 5 的 Classic UI 提供。应用使用原生 Wayland 输入协议时，KWin 或 Niri 会将候选窗放在文本光标附近。若 Qt 应用通过自己的 Fcitx 输入模块绘制候选窗，它会显示框架提供的普通候选列表。

## 验证

`scripts/test.sh` 为统一测试脚本。运行后会在隔离的 Fcitx 配置目录里检查以下内容：官方模型加载、全拼和自然码上屏、Shift 切换、Tab 选块、点击改词、跨应用焦点清理和密码输入透传。

- **KDE** 使用隔离的 KWin 6.8.3 会话和原生 Qt Wayland 编辑控件进行验证。
- **Niri** 使用单输出的嵌套 Niri 26.12 会话。已验证 Qt、GTK、Firefox、Chromium、DMS Spotlight、Fuzzel 及 xwayland-satellite 下的输入。

## 反馈问题

请在本仓库的 Issues 提交问题，附上发行版、桌面会话、Fcitx 5 版本和复现步骤。

## 致谢

- [Nova 星语和 `nova-ui`](https://github.com/nova-ime/nova-macos)
- [Nova 模型](https://github.com/nova-ime/nova-model) · [ONNX Runtime](https://github.com/microsoft/onnxruntime)
- [星语皮肤工坊](https://github.com/Violet-Ever86/Nova-skin-studio) · [Linux 移植](https://github.com/Hikari16665/Nova-skin-studio-linux)
- [Fcitx 5](https://github.com/fcitx/fcitx5) · [librime](https://github.com/rime/librime) · [librime-lua](https://github.com/hchunhui/librime-lua) · [ggml](https://github.com/ggml-org/ggml)
- [万象拼音词库](https://github.com/amzxyz/rime-wanxiang)（CC BY 4.0）

本移植按 [GPL v3](LICENSE.txt) 发布。星语图标来自 Nova 上游，具体组件请自行查看许可证情况。
