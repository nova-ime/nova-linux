# 项目目录

Linux 版沿用 Nova 跨平台组件的目录名，Fcitx 相关代码放在 `sources/` 和 `nova-ui/linux/`。

| 目录 | 内容 |
| --- | --- |
| `nova-ui/` | 跨平台候选布局、Rime 接口、主题和单元测试。Linux 的 Fcitx 候选窗渲染器与 Classic UI 补丁位于 `nova-ui/linux/`。 |
| `nova-lm/` | 智能音形解码、GPT-2 重排插件、librime 补丁与 Linux 构建配置。 |
| `scripts/phonoshape/` | 从同一份万象词表和内置插件元数据生成 2.0 跨方案索引及其测试。 |
| `nova-voice/` | 离线语音助手和从 NovaVoiceApp 移植的独立识别引擎。 |
| `nova-schema/` | Nova Rime 方案、Lua 处理器与随源词表。 |
| `librime/` | 固定版本的上游 librime Git 子模块。 |
| `ports.json` | 发行版认领状态和安装包索引。 |
| `plugins/` | 遵循 Nova 跨平台格式的内置插件。 |
| `settings/` | GTK 设置应用、插件管理和校验器。 |
| `sources/` | Fcitx 输入引擎、Rime 运行时、字体检测、听写连接、预览和方案部署程序。 |
| `data/`、`resources/` | Fcitx 插件和输入法描述文件，以及品牌资源。 |
| `package/`、`scripts/` | 安装实现、构建脚本和词库转换工具。安装入口为 `scripts/install.sh`。 |
| `tests/` | Fcitx 端到端冒烟测试。 |

共享源码来自 [nova-macos v1.0.6.3-beta.15](https://github.com/nova-ime/nova-macos/tree/v1.0.6.3-beta.15)，同步版本与精确提交记录在 [upstream.json](../upstream.json)。Linux 使用内置 CPU 后端，实验性 Vulkan 模块通过 `nova-lm/linux_backend.h` 加载。自然码键表的上游来源与授权见 [插件清单](../plugins/zrm/manifest.yaml)。

`scripts/sources.sh` 根据 Git 子模块的版本准备 `.deps/librime`，并在这份构建副本中应用 Nova 补丁和接入插件。`scripts/prepare-data.sh` 下载并校验模型和万象词库，再把编译后的词库、模型和主题组装到 `.build/nova-data`。`scripts/prepare-onnxruntime.sh` 校验 ONNX Runtime，只有语音引擎链接这个私有运行库。

## 持续集成与依赖更新

推送到 `nova` 或向该分支发起 PR 时，GitHub Actions 会在 Arch Linux、Ubuntu 26.04 和 Debian 13 的 x86_64 容器里构建，运行候选窗单元测试、Fcitx 和 IBus 冒烟测试，并验证安装和升级。Arch 还会验证软件 Vulkan 后端、上游 Lua 测试、市场仓库中的插件包，以及皮肤的绘制和点击位置。也可在 Actions 页面手动运行 CI。

Dependabot 每周检查 GitHub Actions。librime 子模块随上游 Nova 正式版本核对，更新时同步修改 `scripts/sources.sh` 中供源码压缩包使用的版本。

Arch 发布流程和 `ports.json` 的更新方式见 [Linux 移植目录维护说明](ports.md)。
