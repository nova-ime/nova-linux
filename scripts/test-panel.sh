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
import shutil
import sys

root, market = map(Path, sys.argv[1:])
store = Store(shared=root / ".build/nova-data")
for skin in sorted(market.glob("studio-*-static")):
    store.import_plugin(skin)
    plugin = store.plugins(store.read())[skin.name]
    tampered = plugin.path.parent / "changed" / plugin.path.name
    shutil.copytree(plugin.path, tampered)
    with (tampered / "frame.png").open("ab") as image:
        image.write(b"changed")
PY
themes=("$FCITX_DATA_HOME"/nova/plugins/studio-*-static/*/theme.yaml)
./panel-smoke "${themes[@]}"
for i in "${!themes[@]}"; do
    "$root/.build/stage/bin/nova-preview" "${themes[i]}" > "$temp/preview.png"
    cmp "panel-$((i + 1))-100.png" "$temp/preview.png"
done
