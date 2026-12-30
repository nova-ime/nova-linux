#!/usr/bin/env bash
set -euo pipefail
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
build="$root/.build"
data_dir=${FCITX_DATA_HOME:-${XDG_DATA_HOME:-$HOME/.local/share}/fcitx5}
runtime="$data_dir/nova-runtime"
default_mode=--nova-panel
niri=0
if [[ -f "$root/package/nova-niri" && -f "$root/package/target" ]]; then
    if [[ ${NOVA_NIRI_PRIVATE:-} != 1 || "$data_dir" != "${XDG_DATA_HOME:-}/fcitx5" ||
          "${XDG_DATA_HOME:-}" != */nova-niri/share ]]; then
        echo '请使用 Niri 包顶层的 install.sh 安装。' >&2
        exit 2
    fi
    niri=1
    if [[ -e "$data_dir/addon/waylandim.conf" ]] &&
       ! grep -Fxq '# Managed by nova-niri' "$data_dir/addon/waylandim.conf"; then
        echo "已保留自定义配置 $data_dir/addon/waylandim.conf，停止安装。" >&2
        exit 1
    fi
fi
if [[ -f "$root/package/target" ]]; then
    read -r target version default_mode <"$root/package/target"
    . /etc/os-release
    detected=$ID
    if [[ "$target" == arch && " ${ID_LIKE:-} " == *" arch "* ]]; then
        detected=arch
    fi
    if [[ $(uname -m) != x86_64 || "$detected" != "$target" ||
          ( "$version" != rolling && "${VERSION_ID:-}" != "$version" ) ]]; then
        printf 'This package requires %s %s on x86_64. Detected %s.\n' \
            "$target" "$version" "${PRETTY_NAME:-$ID} ($(uname -m))" >&2
        exit 1
    fi
    if ! command -v fcitx5 >/dev/null; then
        printf 'Install Fcitx 5 and the runtime dependencies in README.md first.\n' >&2
        exit 1
    fi
    if ! grep -Eq '^flags[[:space:]]*:.*[[:space:]]avx2([[:space:]]|$)' /proc/cpuinfo; then
        printf 'This build requires AVX2 CPU support.\n' >&2
        exit 1
    fi
fi
mode=${1:-$default_mode}
case "$mode" in
    --nova-panel|--standard-panel) ;;
    *) printf 'Usage: %s [--nova-panel|--standard-panel]\n' "$0" >&2; exit 2 ;;
esac

if [[ "$data_dir" != /* ]]; then
    printf 'The Fcitx data path must be absolute: %s\n' "$data_dir" >&2
    exit 1
fi

engine="$build/stage/lib/libnova.so"
schema="$build/nova-data/build/nova.prism.bin"
panel="$build/stage/lib/libnova-classicui.so"
for resource in nova_aux/phonoshape.{idx,lex,names} plugins/engine-{classic,phonoshape}/manifest.yaml \
                nova_themes/theme_spec.json lua/nova_{phonoshape,ps_decode}.lua; do
    if [[ ! -s "$build/nova-data/$resource" ]]; then
        printf 'Missing Nova data: %s\n' "$resource" >&2
        exit 1
    fi
done
if [[ ! -f "$engine" || ! -f "$schema" || ! -x "$build/stage/bin/nova-deploy" ||
      ! -x "$build/stage/bin/nova-voice" || ! -x "$build/stage/bin/nova-voice-engine" ||
      ! -s "$build/stage/lib/private/libonnxruntime.so.1" ||
      ( "$mode" == --nova-panel &&
        ( ! -f "$panel" || ! -f "$build/stage/classicui.conf" || ! -x "$build/stage/bin/nova-preview" ) ) ]]; then
    printf 'Build the requested version first with scripts/build.sh %s\n' "$mode" >&2
    exit 1
fi

if [[ -f "$root/package/target" ]]; then
    modules=("$engine" "$build/stage/bin/nova-deploy" "$build/stage/bin/nova-voice-engine")
    if [[ "$mode" == --nova-panel ]]; then
        modules+=("$panel" "$build/stage/bin/nova-preview")
    fi
    if (( niri )); then
        test -s "$build/stage/waylandim.conf"
        modules+=("$build/stage/lib/libnova-waylandim.so")
    fi
    for module in "${modules[@]}"; do
        if ! dependencies=$(LD_LIBRARY_PATH="$build/stage/lib/private${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}" \
                ldd -r "$module" 2>&1) ||
           grep -Eq 'not found|undefined symbol' <<<"$dependencies"; then
            printf '%s\nInstall the runtime dependencies in README.md and try again.\n' "$dependencies" >&2
            exit 1
        fi
    done
fi

mkdir -p "$runtime" "$data_dir/addon" "$data_dir/inputmethod"
exec {lock}>"$runtime/install.lock"
flock "$lock"

if [[ -e "$data_dir/addon/classicui.conf" ]] &&
   ! grep -Fxq '# Managed by nova-linux' "$data_dir/addon/classicui.conf" &&
   [[ "$mode" == --nova-panel ]]; then
    printf 'A custom classicui.conf already exists at %s. Keep that config or use --standard-panel.\n' "$data_dir/addon/classicui.conf" >&2
    exit 1
fi

if [[ -e "$data_dir/nova-data" && ! -L "$data_dir/nova-data" ]]; then
    printf 'Move the existing Nova data directory before installing: %s\n' "$data_dir/nova-data" >&2
    exit 1
fi

inputs=(stage/lib/libnova.so stage/bin/nova-deploy stage/bin/nova-voice
        stage/bin/nova-voice-engine stage/lib/private/libonnxruntime.so.1)
applications="${XDG_DATA_HOME:-$HOME/.local/share}/applications"
mime="${XDG_DATA_HOME:-$HOME/.local/share}/mime"
if [[ "$mode" == --nova-panel ]]; then
    inputs+=(stage/lib/libnova-classicui.so stage/bin/nova-preview)
fi
if [[ -f "$build/stage/lib/private/libleveldb.so.1" ]]; then
    inputs+=(stage/lib/private/libleveldb.so.1)
fi
if [[ -f "$build/stage/lib/nova-lm/libnova-vulkan.so" ]]; then
    inputs+=(stage/lib/nova-lm/libnova-vulkan.so)
fi
if (( niri )); then
    inputs+=(stage/lib/libnova-waylandim.so stage/waylandim.conf)
fi
release_id=$(
    cd -- "$build"
    {
        sha256sum -- "${inputs[@]}"
        find nova-data -type f -print0 | LC_ALL=C sort -z | xargs -0 sha256sum
    } | sha256sum | cut -d' ' -f1
)
release="$runtime/${release_id:0:16}"
if [[ ! -d "$release" ]]; then
    pending=$(mktemp -d -- "$runtime/.install.XXXXXX")
    trap 'if [[ -d "$pending" ]]; then python3 -c '\''import shutil,sys; shutil.rmtree(sys.argv[1])'\'' "$pending"; fi' EXIT
    mkdir -p "$pending/lib/private" "$pending/data" "$pending/bin"
    cp -R -- "$build/nova-data/." "$pending/data/"
    install -m 755 -- "$engine" "$pending/lib/libnova.so"
    install -m 755 -- "$build/stage/bin/"{nova-deploy,nova-voice,nova-voice-engine} "$pending/bin/"
    install -m 644 -- "$build/stage/lib/private/libonnxruntime.so.1" "$pending/lib/private/"
    if [[ "$mode" == --nova-panel ]]; then
        install -m 755 -- "$build/stage/bin/nova-preview" "$pending/bin/"
        install -m 755 -- "$panel" "$pending/lib/libnova-classicui.so"
    fi
    if [[ -f "$build/stage/lib/private/libleveldb.so.1" ]]; then
        install -m 755 -- "$build/stage/lib/private/libleveldb.so.1" "$pending/lib/private/libleveldb.so.1"
    fi
    if [[ -f "$build/stage/lib/nova-lm/libnova-vulkan.so" ]]; then
        install -Dm755 -- "$build/stage/lib/nova-lm/libnova-vulkan.so" "$pending/lib/nova-lm/libnova-vulkan.so"
    fi
    if (( niri )); then
        install -m755 "$build/stage/lib/libnova-waylandim.so" "$pending/lib/"
    fi
    mv -T -- "$pending" "$release"
fi

# Validate and rebuild user plugins against this release before changing the active paths.
python3 -IB - "$root/settings" "$data_dir" "$release" <<'PYTHON'
import sys
from pathlib import Path

tools, data, release = map(Path, sys.argv[1:])
sys.path.insert(0, str(tools))
from store import Store

Store(data, shared=release / "data", deploy=release / "bin/nova-deploy").upgrade(data / "nova-data")
PYTHON

link="$runtime/.nova-data-link"
ln -sfn -- "$release/data" "$link"
mv -fT -- "$link" "$data_dir/nova-data"

put() {
    local source=$1 destination=$2 permissions=$3 temporary
    temporary=$(mktemp -- "${destination}.XXXXXX")
    install -m "$permissions" -- "$source" "$temporary"
    mv -fT -- "$temporary" "$destination"
}
put "$root/data/nova.conf" "$data_dir/inputmethod/nova.conf" 644
put "$root/data/nova-zrm.conf" "$data_dir/inputmethod/nova-zrm.conf" 644
tools="$data_dir/nova-tools"
mkdir -p "$tools" "$applications" "$mime/packages"
put "$root/settings/store.py" "$tools/store.py" 644
put "$root/settings/scel2plugin.py" "$tools/scel2plugin.py" 644
put "$root/settings/novaplugin.py" "$tools/novaplugin.py" 644
put "$root/settings/market.py" "$tools/market.py" 644
put "$root/settings/phrases.py" "$tools/phrases.py" 644
put "$root/settings/theme_editor.py" "$tools/theme_editor.py" 644
put "$root/settings/nova-settings" "$tools/nova-settings" 755
for tool in nova-deploy nova-voice nova-voice-engine; do
    ln -sfn -- "$release/bin/$tool" "$runtime/.$tool-link"
    mv -fT -- "$runtime/.$tool-link" "$tools/$tool"
done
desktop=$(mktemp -- "$applications/.nova-settings.XXXXXX")
python3 - "$root/data/org.novaime.Settings.desktop" "$tools/nova-settings" "$desktop" <<'PYTHON'
import sys
from pathlib import Path

source, command, target = sys.argv[1:]
# Desktop Entry string escaping is applied after the Exec field's own quoting.
escape = str.maketrans({'\\': '\\\\', '"': '\\"', '`': '\\`', '$': '\\$', '%': '%%'})
quoted = '"' + command.translate(escape) + '"'
Path(target).write_text(Path(source).read_text().replace('@SETTINGS@', quoted.replace('\\', '\\\\')))
PYTHON
chmod 644 "$desktop"
mv -fT -- "$desktop" "$applications/org.novaime.Settings.desktop"
put "$root/data/novaplugin.xml" "$mime/packages/novaplugin.xml" 644
if command -v update-mime-database >/dev/null; then
    update-mime-database "$mime"
fi
if command -v update-desktop-database >/dev/null; then
    update-desktop-database "$applications"
fi

icons="${XDG_DATA_HOME:-$HOME/.local/share}/icons/hicolor/512x512/apps"
mkdir -p "$icons"
put "$root/resources/brand/xingyu-512.png" "$icons/fcitx-nova.png" 644

temporary=$(mktemp -- "$data_dir/addon/nova.conf.XXXXXX")
while IFS= read -r line; do
    printf '%s\n' "${line/@LIBRARY@/$release/lib/libnova}"
done < "$root/data/nova-addon.conf.in" > "$temporary"
chmod 644 "$temporary"
mv -fT -- "$temporary" "$data_dir/addon/nova.conf"

if [[ "$mode" == --nova-panel ]]; then
    temporary=$(mktemp -- "$data_dir/addon/classicui.conf.XXXXXX")
    printf '# Managed by nova-linux\n' > "$temporary"
    while IFS= read -r line; do
        if [[ "$line" == Library=* ]]; then
            printf 'Library=%s\n' "$release/lib/libnova-classicui"
        else
            printf '%s\n' "$line"
        fi
    done < "$build/stage/classicui.conf" >> "$temporary"
    chmod 644 "$temporary"
    mv -fT -- "$temporary" "$data_dir/addon/classicui.conf"
elif [[ -f "$data_dir/addon/classicui.conf" ]] &&
     grep -Fxq '# Managed by nova-linux' "$data_dir/addon/classicui.conf"; then
    rm -- "$data_dir/addon/classicui.conf"
fi
if (( niri )); then
    temporary=$(mktemp -- "$data_dir/addon/waylandim.conf.XXXXXX")
    {
        echo '# Managed by nova-niri'
        while IFS= read -r line; do
            if [[ "$line" == Library=* ]]; then
                printf 'Library=%s\n' "$release/lib/libnova-waylandim"
            else
                printf '%s\n' "$line"
            fi
        done < "$build/stage/waylandim.conf"
    } >"$temporary"
    chmod 644 "$temporary"
    mv -fT -- "$temporary" "$data_dir/addon/waylandim.conf"
fi
printf 'Installed Nova in %s (%s)\n' "$data_dir" "$mode"
