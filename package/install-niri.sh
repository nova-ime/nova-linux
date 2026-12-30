#!/usr/bin/env bash
set -euo pipefail
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
if [[ ! -f "$root/package/target" || ! -s "$root/.build/stage/waylandim.conf" ]]; then
    echo '请使用 Niri 安装包顶层的 install.sh。' >&2
    exit 2
fi
share=${XDG_DATA_HOME:-$HOME/.local/share}
config=${XDG_CONFIG_HOME:-$HOME/.config}
base="$share/nova-niri"
profile="$config/nova-niri/fcitx5"
auto="$config/autostart/org.novaime.Niri.desktop"
desktop="$share/applications/org.novaime.Niri.Settings.desktop"
enabled=1
case "${1:-}" in
    '') ;;
    --no-autostart) enabled=0 ;;
    *) echo 'Usage: ./install.sh [--no-autostart]' >&2; exit 2 ;;
esac
if [[ $# -gt 1 || "$share" != /* || "$config" != /* || $EUID == 0 ]]; then
    echo '请以普通用户安装，并使用绝对路径的 XDG 目录。' >&2
    exit 2
fi
for f in "$desktop" "$auto"; do
    if [[ -L "$f" || ( -e "$f" && ! -f "$f" ) ]] ||
       { [[ -e "$f" ]] && ! grep -Fxq 'X-Nova-Niri-Managed=true' "$f"; }; then
        echo "已保留其他程序创建的文件，停止安装：$f" >&2
        exit 1
    fi
done
for cmd in busctl fcitx5 python3 vercmp; do
    command -v "$cmd" >/dev/null || { echo "缺少 $cmd，请安装 README.md 列出的依赖。" >&2; exit 1; }
done
minimum=$(sed -n 's/^0=core://p' "$root/.build/stage/waylandim.conf")
if [[ -z "$minimum" || $(vercmp "$(fcitx5 -v)" "$minimum") -lt 0 ]]; then
    echo "本包需要 Fcitx $minimum 或更高版本。请先更新系统。" >&2
    exit 1
fi
mkdir -p "$base" "$profile" "$share/applications"
exec {niri_lock}>"$base/install.lock"
flock "$niri_lock"
# Never install a replacement waylandim.conf in the shared Fcitx search path.
export XDG_DATA_HOME="$base/share" FCITX_DATA_HOME="$base/share/fcitx5" FCITX_CONFIG_HOME="$profile"
NOVA_NIRI_PRIVATE=1 "$root/package/install.sh" --nova-panel
install -m755 "$root/package/nova-niri" "$base/nova-niri.next"
mv -fT -- "$base/nova-niri.next" "$base/nova-niri"
install -m644 "$root/VERSION" "$base/VERSION"
if [[ ! -e "$profile/profile" ]]; then
    cat > "$profile/profile" <<'PROFILE'
[Groups/0]
Name=Nova
Default Layout=us
DefaultIM=nova

[Groups/0/Items/0]
Name=keyboard-us

[Groups/0/Items/1]
Name=nova

[GroupOrder]
0=Nova
PROFILE
fi
if [[ ! -e "$profile/config" ]]; then
    printf '[Behavior]\nActiveByDefault=True\n' >"$profile/config"
fi
python3 -IB - "$base" "$desktop" "$auto" "$enabled" <<'PY'
from pathlib import Path
import os
import sys
import tempfile

base, desktop, auto = map(Path, sys.argv[1:4])
# Desktop Entry string escaping follows Exec argument quoting.
quote = str.maketrans({'\\': '\\\\', '"': '\\"', '`': '\\`', '$': '\\$', '%': '%%'})
command = str(base / 'nova-niri').translate(quote).replace('\\', '\\\\')
icon = str(base / 'share/icons/hicolor/512x512/apps/fcitx-nova.png').replace('\\', '\\\\')
def entry(path, name, arguments, extra):
    path.parent.mkdir(exist_ok=True, parents=True)
    with tempfile.NamedTemporaryFile(mode="w", dir=path.parent, delete=False) as f:
        f.write(f"""[Desktop Entry]
Type=Application
Name={name}
Exec="{command}" {arguments}
Icon={icon}
Terminal=false
OnlyShowIn=niri;
X-Nova-Niri-Managed=true
{extra}
""")
    os.chmod(f.name, 0o644)
    os.replace(f.name, path)
entry(desktop, 'Nova 星语设置 (Niri)', '--settings %F', 'Categories=Settings;')
if sys.argv[4] == '1':
    entry(auto, 'Nova 星语 (Niri)', '--autostart', 'NoDisplay=true')
elif auto.exists():
    auto.unlink()
PY
printf '已安装 Nova Niri %s。当前桌面输入法未重启。\n' "$(cat "$base/VERSION")"
if (( enabled )); then
    printf '支持 XDG 自启动的桌面会在下次登录 Niri 时加载。\n'
fi
printf '在独立的 Niri 会话中运行 %q --restart 可立即启用，运行 %q --settings 可打开设置。\n' "$base/nova-niri" "$base/nova-niri"
