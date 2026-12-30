#!/usr/bin/env bash
set -euo pipefail
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
market=$("$root/scripts/prepare-test-market.sh")
temp=$(mktemp -d "${TMPDIR:-/tmp}/nova-skin-test.XXXXXX")
trap 'python3 -c "import shutil,sys; shutil.rmtree(sys.argv[1])" "$temp"' EXIT
export HOME="$temp" FCITX_DATA_HOME="$temp/data" XDG_CACHE_HOME="$temp/cache"
export XDG_DATA_HOME="$temp/share"
ui="$root/nova-ui"
mkdir -p "$root/.build/panel-tests"
cd "$root/.build/panel-tests"
make -C "$ui" build/libnova_ui.a
# shellcheck disable=SC2046
c++ -std=c++20 -O2 -ffp-contract=off -I"$ui/include" -I"$ui/linux" \
    "$root/tests/panel-smoke.cpp" "$ui/linux/classic-panel.cpp" "$ui/linux/skin.cpp" \
    "$ui/build/libnova_ui.a" $(pkg-config --cflags --libs Fcitx5Utils pangocairo cairo yaml-cpp) \
    -o panel-smoke
PYTHONPATH="$root/settings" python3 -B - "$root" "$market" <<'PY'
from pathlib import Path
from store import Store
import hashlib
import shutil
import struct
import sys
import zlib

root, market = map(Path, sys.argv[1:])
store = Store(shared=root / ".build/nova-data")

# A v2 fixture with distinguishable pixels for the coding line, candidates,
# ordinary words and focus. No images from an external skin are required.
def png(rgb):
    def chunk(tag, data):
        return struct.pack(">I", len(data)) + tag + data + struct.pack(">I", zlib.crc32(tag + data))
    header = struct.pack(">2I5B", 16, 16, 8, 2, 0, 0, 0)
    rows = (b"\0" + bytes.fromhex(rgb) * 16) * 16
    return b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", header) + chunk(b"IDAT", zlib.compress(rows)) + chunk(b"IEND", b"")

fixture = Path.home() / "smoke-components"
fixture.mkdir()
files = {"theme.yaml": (store.shared / "nova_themes/light.yaml").read_bytes()}
slots = ["version: 2"]
for key, color in (("preedit", "123456"), ("candidates", "654321"), ("chip", "2198ab"), ("chip_focus", "ef3456")):
    files[key + ".png"] = png(color)
    slots.append(f"{key}_skin: {{ image: {key}.png, slice: [3, 3, 3, 3] }}")
files["skin.yaml"] = ("\n".join(slots) + "\n").encode()
manifest = ("id: smoke-components\ntype: theme\nname: Components\nversion: 1.0.0\n"
            "author: Nova\nlicense: CC0-1.0\nappearance: light\nfiles:\n")
for name, data in files.items():
    (fixture / name).write_bytes(data)
    manifest += f"  {name}: {hashlib.sha256(data).hexdigest()}\n"
(fixture / "manifest.yaml").write_text(manifest)
for skin in [*sorted(market.glob("studio-*")), fixture]:
    store.import_plugin(skin)
    plugin = store.plugins(store.read())[skin.name]
    if not (plugin.path / "skin.yaml").exists():
        continue
    tampered = plugin.path.parent / "changed" / plugin.path.name
    shutil.copytree(plugin.path, tampered)
    with (tampered / ("chip_focus.png" if skin == fixture else "frame.png")).open("ab") as image:
        image.write(b"changed")
PY
themes=("$FCITX_DATA_HOME"/nova/plugins/*/*/theme.yaml "$root"/.build/nova-data/nova_themes/*.yaml)
./panel-smoke "${themes[@]}"
for i in "${!themes[@]}"; do
    "$root/.build/stage/bin/nova-preview" "${themes[i]}" > "$temp/preview.png"
    cmp "panel-$((i + 1))-100.png" "$temp/preview.png"
done
