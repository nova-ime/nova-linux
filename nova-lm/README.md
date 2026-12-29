# nova-lm

`nova_lm_filter` 用 GPT-2 对候选句进行重排并标记可能有歧义的词块。方案开关和参数位于 [nova.schema.yaml](../nova-schema/nova.schema.yaml)。

Linux 构建将插件和 ggml CPU 后端链接进 Nova 输入引擎。构建脚本从 [nova-model v1](https://github.com/nova-ime/nova-model/releases/tag/v1) 下载并校验 `gpt2.gguf` 和 `charmap.tsv`，将两者放在共享方案目录的 `nova_lm/` 下。更大或更小的整句模型可从插件市场安装。

可用 `NOVA_VULKAN=ON scripts/build.sh --nova-panel` 额外编译同一 ggml 版本的 Vulkan 模块。模块位于当前安装的 `lib/nova-lm/libnova-vulkan.so`。只有在用户选择 GPU 时才尝试加载，主引擎没有对 Vulkan 的硬依赖。驱动缺失、可用显存不足或加载失败时回退到 CPU。使用和验证方式见[构建说明](../INSTALL.md)。
