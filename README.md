<img src="resources/brand/xingyu-512.png" width="96" alt="星语">

# Nova 星语 Linux 移植目录

本分支提供 **Arch Linux x86_64 的 Niri 专用包** `v1.0.6.3-beta.14-niri.1`。安装、设置和回退请看 [Niri 说明](docs/niri.md)，测试记录见 [#5](https://github.com/nova-ime/nova-linux/issues/5)。下方普通版的安装命令和下载索引保持原样。

各发行版由各自的维护者提供安装包。下载地址、SHA-256 和对应的星语版本登记在 [ports.json](ports.json)。

| 发行版 | 维护者 | 状态 |
| --- | --- | --- |
| Arch Linux · x86_64 | [Hikari16665](https://github.com/Hikari16665) | [GitHub Releases](https://github.com/nova-ime/nova-linux/releases) |
| Arch Linux (CN Mirror) · x86_64 | [Hikari16665](https://github.com/Hikari16665) | 下载见 [ports.json](ports.json) 和对应的 Release |
| Ubuntu 26.04 · x86_64 | 待认领 | 最小实现，待认领 |
| Debian 13 · x86_64 | 待认领 | 最小实现，待认领 |

Arch 移植基于 Fcitx 5，使用 Nova 彩色候选窗，CPU 需支持 AVX2。安装和源码构建参见 [Arch 说明](INSTALL.md)。新增移植和更新安装包参见 [目录登记方式](docs/ports.md)。

Ubuntu 和 Debian 的最小实现使用 Fcitx 5 普通候选窗。本次已在本地容器中验证两个发行版的构建、安装升级和 IBus 输入。

## Arch Linux 预发布版

[v1.0.6.3-beta.14 安装包与升级说明](https://github.com/nova-ime/nova-linux/releases/tag/v1.0.6.3-beta.14) · [中国大陆镜像安装脚本](https://artipub.oss-cn-beijing.aliyuncs.com/nova-linux/releases/v1.0.6.3-beta.14/install-arch-cn.sh)

本次预发布对应 [macOS](https://github.com/nova-ime/nova-macos/releases/tag/v1.0.6.3-beta.14) 和 [Windows](https://github.com/nova-ime/nova-windows/releases/tag/v1.0.6.3-beta.14) 的 `v1.0.6.3-beta.14`。下方两条安装命令仍指向 Linux 正式版 `v1.0.6`。

| 功能 | 使用方法 |
| --- | --- |
| 本地词库与短语 | 在「插件」导入搜狗细胞词库、Rime 词库或文本词表。在「高级」管理短语、恢复屏蔽的词条。 |
| 皮肤工坊 | 在「外观」预览主题，确认后点「应用主题」。[Linux 版工坊](https://github.com/Hikari16665/Nova-skin-studio-linux) 可单独安装。 |
| 离线听写 | 在「插件」下载语音包，到「语音」启用。按住右 Alt 说话，松开上屏，Esc 取消。 |
| 推理后端 | 默认使用 CPU。含 Vulkan 模块的构建可在「高级」选择核显或独显优先。 |

更多说明见[设置与使用](docs/usage.md)和[插件说明](plugins/README.md)。

## Arch Linux 安装

按 [安装包说明](package/README.md) 安装 Arch 系统依赖后，任选一种方式，以普通用户安装 `v1.0.6`。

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

## 使用

在 Fcitx 5 的「输入法」列表中添加「Nova 星语（全拼）」和「Nova 星语（自然码）」。KDE 的「虚拟键盘」选择 Fcitx 5。

| 操作 | 按键 |
| --- | --- |
| 提交整句 | 空格 |
| 切换中英文 | 单按 Shift |
| 切换当前词块 | Tab / Shift+Tab |
| 换成某个备选 | 按对应数字，或点击备选 |
| 在句内移动 | 左右方向键，或点击原始字母 |
| 翻候选页 | Page Up / Page Down |

彩色候选窗由 Fcitx 5 的 Classic UI 提供。应用走原生 Wayland 输入协议时，KWin 将它放在文本光标附近。若 Qt 应用通过自己的 Fcitx 输入模块绘制候选窗，它会显示框架提供的普通候选列表。可用 `env QT_IM_MODULE=wayland kate` 启动走原生协议的 Kate，前提是 KDE 已把 Fcitx 5 设为虚拟键盘。

## 验证

`scripts/test.sh` 在隔离的 Fcitx 配置目录里验证官方模型加载、全拼和自然码上屏、Shift 切换、Tab 选块、点击改词、跨应用焦点清理和密码输入透传。桌面验证使用隔离的 KWin 6.8.3 会话和原生 Qt Wayland 编辑控件。

## 反馈问题

请在本仓库的 Issues 提交问题，附上发行版、桌面会话、Fcitx 5 版本和复现步骤。

## 致谢

- [Nova 星语和 `nova-ui`](https://github.com/nova-ime/nova-macos)
- [Nova 模型](https://github.com/nova-ime/nova-model) · [ONNX Runtime](https://github.com/microsoft/onnxruntime)
- [星语皮肤工坊](https://github.com/Violet-Ever86/Nova-skin-studio) · [Linux 移植](https://github.com/Hikari16665/Nova-skin-studio-linux)
- [Fcitx 5](https://github.com/fcitx/fcitx5) · [librime](https://github.com/rime/librime) · [librime-lua](https://github.com/hchunhui/librime-lua) · [ggml](https://github.com/ggml-org/ggml)
- [万象拼音词库](https://github.com/amzxyz/rime-wanxiang)（CC BY 4.0）

本移植按 [GPL v3](LICENSE.txt) 发布。星语图标来自 Nova 上游，Fcitx 5 补丁和上游依赖保留各自的许可证。
