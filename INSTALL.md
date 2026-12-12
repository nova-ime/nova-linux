# 从源码构建与安装

本仓库维护 Arch Linux 的 x86_64 移植，CPU 需支持 AVX2。接受声明 `ID_LIKE=arch` 的衍生发行版。Ubuntu 和 Debian 待认领。预编译安装包的使用方式见 [发布包说明](package/README.md)。从源码构建时，工具会下载并校验 Nova 模型与词库，然后在本机编译字典。

## 打开设置

安装后可从应用菜单或 Fcitx 托盘菜单打开「Nova 星语设置」。设置窗口需要 GTK 4 和 Python GObject，插件文件关联使用 shared-mime-info。Arch Linux 可用 `sudo pacman -S --needed gtk4 python-gobject shared-mime-info`。

「输入方式」页可在全拼、启用的双拼和形码之间切换。选择在现有「Nova 星语（全拼）」入口生效，「Nova 星语（自然码）」入口可直接使用自然码。换辅助码会在后台重新编译词库，完成后重载 Fcitx 5。「插件」页支持导入、启停和移除用户插件，也可以打开插件市场一键安装。[插件格式与分发](plugins/README.md)

「选项」页的「整句模型」可以在内置 Nova-1 和已安装的 Nova-1 Lite、Large、Ultra 之间切换。模型在插件市场安装，装好后自动切换。Linux 版只用处理器计算，Large、Ultra 需要较新的高性能处理器；觉得慢可以换回内置 Nova-1 或 Lite。

输入法本身不联网。只有设置窗口在打开或刷新插件市场、安装插件时联网，每个插件都要先通过整包 SHA-256 校验和格式检查才会安装。普通插件连不上 GitHub 时会换用 jsDelivr 或 Fastly 镜像；模型只从 GitHub 下载。

Fcitx 5 默认把左 Shift 用作「临时切换输入法」，它会在系统英文键盘与 Nova 之间切换。要让左 Shift 在 Nova 内切换中英文，在 Fcitx 5 配置的「全局选项 → 热键」中清空「临时切换输入法」，保留 Ctrl+Space。未绑定全局快捷键的右 Shift 也可在 Nova 内切换中英文。

## 安装构建依赖

在 Arch Linux 上，完整版本使用以下依赖。

```bash
sudo pacman -S --needed base-devel cmake git curl unzip python \
  fcitx5 boost leveldb marisa opencc yaml-cpp \
  extra-cmake-modules wayland wayland-protocols \
  cairo pango gdk-pixbuf2 librsvg glib2 yoga nlohmann-json \
  libxcb xcb-imdkit xcb-util xcb-util-wm xcb-util-keysyms \
  libxkbcommon-x11 libxkbfile iso-codes xkeyboard-config
```

## 构建

```bash
git clone --recurse-submodules https://github.com/nova-ime/nova-linux.git
cd nova-linux
scripts/build.sh --nova-panel
scripts/test.sh
```

构建时会自动初始化 `librime` 子模块。依赖的构建副本和生成文件分别保存在 `.deps/` 和 `.build/`。可用 `NOVA_JOBS` 调整并行数，用 `NOVA_DEP_PREFIX` 指定额外的 CMake 依赖目录。各模块的位置见 [项目目录](docs/project-layout.md)。

Arch 上也可以用 `--standard-panel`，仅需安装依赖列表前两行中的包。

## 安装和升级

```bash
scripts/install.sh --nova-panel
```

安装写入 Fcitx 的用户数据目录，无需管理员权限。然后在 Fcitx 5 的输入法列表中添加「Nova 星语（全拼）」或「Nova 星语（自然码）」。

在 KDE Wayland 的系统设置中，将「虚拟键盘」设为 Fcitx 5。安装或升级后，可以把虚拟键盘切到「无」，应用后再切回 Fcitx 5，或重新登录，让 KWin 建立新的 Wayland 连接。两种打法共用 Nova 的用户词库，默认保存在 `~/.local/share/fcitx5/nova/`。构建将定制 librime、Lua 和 ggml 链接在 Nova 模块内部，可以与其他 Rime 输入法一起使用。

升级时重新构建并运行安装命令。安装器会创建按文件内容区分的运行目录，在准备好数据后切换默认链接。相同构建可以重复安装。Nova 用户词库和系统 Rime 用户词库分别位于 Fcitx 数据目录的 `nova/` 与 `rime/`。升级后重载 Fcitx 5，让它加载新的模块和数据。

可用 `scripts/install.sh --standard-panel` 切回普通候选窗。切换后同样要重新加载 Fcitx 5。如果已经有自己维护的 `addon/classicui.conf`，使用普通候选窗，或者备份该文件后再安装彩色候选窗。有关 KDE、GNOME、Firefox 和 Minecraft 的细节见 [应用兼容性](docs/compatibility.md)。

## 验证

`scripts/test.sh` 覆盖输入引擎和交互。`scripts/test-install.sh` 使用临时目录验证完整构建的安装、升级和用户数据保留。

Arch 上安装 `python-dbus`、`python-gobject` 和 `fcitx5-rime` 后，可以用 `python3 tests/ibus-smoke.py --with-rime` 验证 IBus 上屏和 Nova 与系统 Rime 在同一 Fcitx 进程中切换。测试会启动独立的会话总线和 Fcitx 实例。
