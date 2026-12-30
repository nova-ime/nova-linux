#!/usr/bin/env bash
set -euo pipefail
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
tag=${1:-}
if [[ $# != 2 || ! "$tag" =~ ^v[0-9]+(\.[0-9]+){2,3}(-(beta|rc)\.[1-9][0-9]*)?(-niri\.[1-9][0-9]*)?$ || $(uname -m) != x86_64 ]]; then
    printf 'Usage: %s vX.Y.Z[.W][-beta.N|-rc.N][-niri.N] OUTPUT_DIRECTORY (x86_64)\n' "$0" >&2
    exit 2
fi

. /etc/os-release
if [[ "$ID" != arch && " ${ID_LIKE:-} " != *" arch "* ]]; then
    printf 'Unsupported build system: %s\n' "${PRETTY_NAME:-$ID}" >&2
    exit 1
fi
target=arch
version=rolling
mode=--nova-panel

build="$root/.build"
panel="$build/stage"
niri=0
if [[ "$tag" == *-niri.* ]]; then
    niri=1
    panel="$build/niri/stage"
    if [[ ! -s "$panel/lib/libnova-waylandim.so" || ! -s "$panel/waylandim.conf" ]]; then
        echo 'Run NOVA_NIRI=1 scripts/build.sh --nova-panel first.' >&2
        exit 1
    fi
fi
if [[ ! -x "$build/stage/bin/nova-deploy" || ! -s "$build/stage/lib/libnova.so" || ! -s "$build/nova-data/build/nova.prism.bin" ||
      ! -s "$build/nova-data/nova_lm/gpt2.gguf" || ! -x "$build/stage/bin/nova-voice" ||
      ! -s "$build/nova-data/nova_aux/phonoshape.idx" || ! -s "$build/nova-data/nova_aux/phonoshape.lex" ||
      ! -s "$build/nova-data/nova_aux/phonoshape.names" || ! -s "$build/nova-data/nova_themes/theme_spec.json" ||
      ! -x "$build/stage/bin/nova-voice-engine" || ! -s "$build/stage/lib/private/libonnxruntime.so.1" ||
      ( "$mode" == --nova-panel &&
        ( ! -s "$panel/lib/libnova-classicui.so" || ! -x "$build/stage/bin/nova-preview" || ! -s "$panel/classicui.conf" ) ) ]]; then
    printf 'Build the release payload first with scripts/build.sh %s\n' "$mode" >&2
    exit 1
fi

mkdir -p -- "$2"
output=$(cd -- "$2" && pwd)
temp=$(mktemp -d "$output/.nova-package.XXXXXX")
trap 'python3 -c '\''import shutil,sys; shutil.rmtree(sys.argv[1])'\'' "$temp"' EXIT
name="nova-linux-$tag-$target-x86_64"
bundle="$temp/$name"
mkdir -p "$bundle"/{.build/stage/lib,.build/stage/bin,package,data,docs,licenses,resources/brand,settings}
install -m755 "$root/package/install.sh" "$bundle/package/install.sh"
cat >"$bundle/install.sh" <<'INSTALLER'
#!/usr/bin/env bash
set -euo pipefail
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
exec "$root/package/install.sh" "$@"
INSTALLER
if (( niri )); then
    install -m755 "$root/package/"{nova-niri,install-niri.sh} "$bundle/package/"
    sed -i 's|/package/install.sh|/package/install-niri.sh|' "$bundle/install.sh"
    install -m755 "$panel/lib/libnova-waylandim.so" "$bundle/.build/stage/lib/"
    install -m644 "$panel/waylandim.conf" "$bundle/.build/stage/"
    install -m644 "$root/docs/niri.md" "$bundle/docs/"
    install -m644 "$root/package/README.md" "$bundle/docs/arch-package.md"
fi
chmod +x "$bundle/install.sh"
printf '%s %s %s\n' "$target" "$version" "$mode" >"$bundle/package/target"
printf '%s\n' "$tag" >"$bundle/VERSION"
if (( niri )); then
    install -m644 "$root/docs/niri.md" "$bundle/README.md"
else
    install -m644 "$root/package/README.md" "$bundle/README.md"
fi
install -m644 "$root/"{LICENSE.txt,CHANGELOG.md} "$bundle/"
install -m644 "$root/docs/"{compatibility,usage}.md "$bundle/docs/"
install -m644 "$root/plugins/README.md" "$bundle/docs/plugins.md"
install -m644 "$root/data/"{nova.conf,nova-zrm.conf,nova-addon.conf.in,org.novaime.Settings.desktop,novaplugin.xml} "$bundle/data/"
install -m644 "$root/resources/brand/xingyu-512.png" "$bundle/resources/brand/"
install -m755 "$build/stage/lib/libnova.so" "$bundle/.build/stage/lib/"
install -m755 "$build/stage/bin/"{nova-deploy,nova-voice,nova-voice-engine} "$bundle/.build/stage/bin/"
install -Dm644 "$build/stage/lib/private/libonnxruntime.so.1" "$bundle/.build/stage/lib/private/libonnxruntime.so.1"
cp -R -- "$build/stage/licenses/onnxruntime" "$bundle/licenses/"
install -m755 "$root/settings/nova-settings" "$bundle/settings/"
install -m644 "$root/settings/"{store.py,novaplugin.py,market.py,phrases.py,scel2plugin.py,theme_editor.py} "$bundle/settings/"
if [[ -f "$build/stage/lib/private/libleveldb.so.1" ]]; then
    install -Dm755 "$build/stage/lib/private/libleveldb.so.1" "$bundle/.build/stage/lib/private/libleveldb.so.1"
fi
if [[ "$mode" == --nova-panel ]]; then
    install -m755 "$build/stage/bin/nova-preview" "$bundle/.build/stage/bin/"
    install -m755 "$panel/lib/libnova-classicui.so" "$bundle/.build/stage/lib/"
    install -m644 "$panel/classicui.conf" "$bundle/.build/stage/"
    install -m644 "$root/.deps/fcitx5/LICENSES/LGPL-2.1-or-later.txt" "$bundle/licenses/fcitx5.txt"
fi
if [[ "$niri" == 0 && -f "$build/stage/lib/nova-lm/libnova-vulkan.so" ]]; then
    install -Dm755 "$build/stage/lib/nova-lm/libnova-vulkan.so" "$bundle/.build/stage/lib/nova-lm/libnova-vulkan.so"
fi
cp -R -- "$build/nova-data" "$bundle/.build/"
for dependency in librime librime-lua ggml rime-prelude; do
    install -m644 "$root/.deps/$dependency/LICENSE" "$bundle/licenses/$dependency.txt"
done
install -m644 "$root/.deps/lua-thirdparty/lua5.4/lua.h" "$bundle/licenses/lua-header.txt"
install -m644 "$root/.deps/librime/include/COPYING.darts-clone" "$bundle/licenses/darts-clone.txt"
install -m644 "$build/downloads/SHA256SUMS" "$bundle/licenses/nova-model-SHA256SUMS"

tar -C "$temp" -czf "$temp/$name.tar.gz" "$name"
mv -f -- "$temp/$name.tar.gz" "$output/"
printf '%s\n' "$output/$name.tar.gz"
