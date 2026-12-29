# Nova 插件

随包分发的双拼和辅助码插件来自 [Nova macOS v1.0.6.3-beta.14](https://github.com/nova-ime/nova-macos/tree/v1.0.6.3-beta.14/plugins)。各插件的作者、数据来源和许可见各自的 `manifest.yaml`。

Linux 使用上游的 `manifest.yaml` 和插件文件格式。可在「Nova 星语设置 → 插件」导入 `.novaplugin`、ZIP 文件或已解压的目录。支持双拼、形码、辅助码、词库、主题、键位、短语、拼写规则、符号、Lua 钩子、整句模型、语音包和字体。[Nova 插件市场校验器](https://github.com/nova-ime/nova-plugins/blob/main/scripts/novaplugin.py)

同 ID、同类型的已导入插件优先于内置插件。正在使用的打法、辅助码和主题需要先切换才能停用或移除。词库、符号和 Lua 钩子的配置项出现在各自的插件卡片上。通过市场更新插件会保留启用状态，更新整句模型不会改变现有选择。

可直接拖入本地搜狗细胞词库、Rime 词库和制表符分隔的文本。图片主题可在应用前预览。[皮肤工坊 Linux 移植](https://github.com/Hikari16665/Nova-skin-studio-linux) 单独安装。用工坊编辑已安装主题时，先把包含图片和全部图层的副本保存到其他目录。

语音包、扩展字体和额外的整句模型由用户选装。市场先校验下载的字节数、整包 SHA-256、插件 ID、类型和版本，再校验插件内容。用户手动导入的插件没有市场提供的整包摘要，请只安装信任的插件。

升级时，已安装的旧版辅助码表会迁移到 `codes.tsv`，正在使用的辅助码会重新编译。已选用或手动启用的旧内置插件退出随包清单后，会保留为用户插件。新版随包只提供核心插件，其余可从 [Nova 插件市场](https://github.com/nova-ime/nova-plugins) 获取。
