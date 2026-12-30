#!/usr/bin/env bash
set -euo pipefail
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
temp=$(mktemp -d "${TMPDIR:-/tmp}/nova-install-test.XXXXXX")
trap 'python3 -c '\''import shutil,sys; shutil.rmtree(sys.argv[1])'\'' "$temp"' EXIT
export XDG_DATA_HOME="$temp/share" FCITX_DATA_HOME="$temp/fcitx5"
mode=${1:---nova-panel}
case "$mode" in
    --nova-panel|--standard-panel) ;;
    *) printf 'Usage: %s [--nova-panel|--standard-panel]\n' "$0" >&2; exit 2 ;;
esac

# Reuse the build payload under two paths to check that release IDs travel with it.
for tree in "$temp/source" "$temp/relocated"; do
    mkdir -p "$tree/.build"
    cp -R -- "$root/package" "$root/data" "$root/resources" "$root/settings" "$tree/"
    cp -a --reflink=auto -- "$root/.build/stage" "$root/.build/nova-data" "$tree/.build/"
done

python3 - "$temp/source/.build/nova-data/plugins/wubi86" <<'PYTHON'
import hashlib
import sys
from pathlib import Path

plugin = Path(sys.argv[1])
plugin.mkdir()
word_table = "".join(f"aa\t{chr(0x4e00 + n)}\n" for n in range(100)).encode()
(plugin / "table.tsv").write_bytes(word_table)
(plugin / "manifest.yaml").write_text(
    "id: wubi86\ntype: table\nname: 极点五笔 86\nversion: 1.0.0\n"
    "author: Nova\nlicense: CC0-1.0\nfiles:\n"
    f"  table.tsv: {hashlib.sha256(word_table).hexdigest()}\n", encoding="utf-8")
PYTHON
cp -R "$temp/source/.build/nova-data/plugins/wubi86" "$temp/relocated/.build/nova-data/plugins/"

mkdir -p "$FCITX_DATA_HOME/nova" "$FCITX_DATA_HOME/rime" "$FCITX_DATA_HOME/addon"
printf 'Nova user data\n' > "$FCITX_DATA_HOME/nova/custom_phrase.txt"
printf 'Rime user data\n' > "$FCITX_DATA_HOME/rime/default.custom.yaml"
printf '# User configuration\n' > "$FCITX_DATA_HOME/addon/classicui.conf"

"$temp/source/package/install.sh" --standard-panel
standard=$(readlink -- "$FCITX_DATA_HOME/nova-data")
test -s "$standard/build/nova.prism.bin"
python3 -IB - "$FCITX_DATA_HOME" "$temp" <<'PYTHON'
import json
import sys
from pathlib import Path

data, temp = map(Path, sys.argv[1:])
sys.path.insert(0, str(data / "nova-tools"))
from store import Store

fresh = Store(data).read()
assert fresh["engine"] == "engine-phonoshape" and fresh["candidate_count"] == 8
assert fresh["aux"] == "aux-zrm" and fresh["properties"]["nova_ps_aux_dir"]
assert not any(fresh.get("options", {}).get(k) for k in ("english", "jianpin", "typo_correct"))
old = temp / "previous"
old.mkdir()
(old / "nova.schema.yaml").touch()
store = Store(temp / "unconfigured", shared=data / "nova-data")
store.upgrade(old)
assert store.read()["engine"] == "engine-classic"
store.settings.write_text(json.dumps({"options": {"english": True}}))
store.upgrade(old)
assert store.read()["options"]["english"] and store.read()["engine"] == "engine-classic"
store.change_plugin("engine-phonoshape", True)
store.upgrade(old)
assert store.read()["options"]["english"] and store.read()["engine"] == "engine-phonoshape"
PYTHON
index="$temp/relocated/.build/nova-data/nova_aux/phonoshape.idx"
mv "$index" "$temp/saved.idx"
if "$temp/relocated/package/install.sh" --standard-panel > "$temp/missing.log" 2>&1; then
    echo 'Installed an incomplete phonoshape engine.' >&2
    exit 1
fi
grep -Fq 'phonoshape.idx' "$temp/missing.log"
test "$(readlink -- "$FCITX_DATA_HOME/nova-data")" = "$standard"
mv "$temp/saved.idx" "$index"
test -x "$FCITX_DATA_HOME/nova-tools/nova-settings"
test -x "$FCITX_DATA_HOME/nova-tools/nova-deploy"
test -x "$FCITX_DATA_HOME/nova-tools/nova-voice"
"$FCITX_DATA_HOME/nova-tools/nova-voice-engine" --self-test --charmap "$standard/nova_lm/charmap.tsv"
test -s "$XDG_DATA_HOME/applications/org.novaime.Settings.desktop"
test -s "$XDG_DATA_HOME/icons/hicolor/512x512/apps/fcitx-nova.png"
"$temp/relocated/package/install.sh" --standard-panel
test "$(readlink -- "$FCITX_DATA_HOME/nova-data")" = "$standard"
cmp -s <(printf '# User configuration\n') "$FCITX_DATA_HOME/addon/classicui.conf"

original=$standard
if [[ "$mode" == --nova-panel ]]; then
    if "$temp/source/package/install.sh" --nova-panel >"$temp/conflict.log" 2>&1; then
        printf 'The installer overwrote a user-owned candidate panel configuration.\n' >&2
        exit 1
    fi
    grep -Fq 'A custom classicui.conf already exists' "$temp/conflict.log"
    cmp -s <(printf '# User configuration\n') "$FCITX_DATA_HOME/addon/classicui.conf"
    test "$(readlink -- "$FCITX_DATA_HOME/nova-data")" = "$standard"
    mv -- "$FCITX_DATA_HOME/addon/classicui.conf" "$temp/classicui.conf"

    "$temp/source/package/install.sh" --nova-panel
    original=$(readlink -- "$FCITX_DATA_HOME/nova-data")
    test "$original" != "$standard"
    test -s "$original/nova_themes/light.yaml"
    panel=$(sed -n 's/^Library=//p' "$FCITX_DATA_HOME/addon/classicui.conf")
    test -n "$panel"
    test -s "$panel.so"
    if ! ldd -r "$panel.so" >"$temp/panel-libraries" 2>&1 ||
        grep -Eq 'not found|undefined symbol' "$temp/panel-libraries"; then
        cat "$temp/panel-libraries" >&2
        exit 1
    fi
fi

printf 'Upgrade fixture\n' > "$temp/relocated/.build/nova-data/nova-install-test.txt"
retired="$temp/relocated/.build/nova-data/plugins/wubi86"
rm -- "$retired/manifest.yaml" "$retired/table.tsv"
rmdir -- "$retired"
"$temp/relocated/package/install.sh" "$mode"
upgraded=$(readlink -- "$FCITX_DATA_HOME/nova-data")
test "$upgraded" != "$original"
test -s "$upgraded/nova-install-test.txt"
test -s "$original/build/nova.prism.bin"
test ! -e "$original/nova-install-test.txt"

"$temp/source/package/install.sh" --standard-panel
test "$(readlink -- "$FCITX_DATA_HOME/nova-data")" = "$standard"
if [[ "$mode" == --nova-panel ]]; then
    test ! -e "$FCITX_DATA_HOME/addon/classicui.conf"
else
    cmp -s <(printf '# User configuration\n') "$FCITX_DATA_HOME/addon/classicui.conf"
fi
cmp -s <(printf 'Nova user data\n') "$FCITX_DATA_HOME/nova/custom_phrase.txt"
cmp -s <(printf 'Rime user data\n') "$FCITX_DATA_HOME/rime/default.custom.yaml"
printf 'Install, relocation, upgrade and Nova/Rime user data checks passed (%s).\n' "$mode"

# The old settings record an imported aux.tsv plugin and a compiled dictionary.
user="$FCITX_DATA_HOME/nova"
legacy_build="$user/aux-builds/legacy"
legacy="$user/plugins/aux-local"
printf '\357\273\277你\twq\r\n' > "$temp/aux.tsv"
manifest="$temp/manifest.yaml"
cat > "$manifest" <<EOF
id: aux-local
type: aux
name: Local auxiliary codes
version: 1.0.0
author: Nova
license: CC0-1.0
files:
  aux.tsv: $(sha256sum < "$temp/aux.tsv" | cut -d' ' -f1)
EOF
fingerprint=$(sha256sum < "$manifest" | cut -d' ' -f1)
legacy="$legacy/$fingerprint"
mkdir -p "$legacy" "$legacy_build"
install -m 644 "$manifest" "$legacy/manifest.yaml"
printf 'Previous dictionary\n' > "$legacy_build/nova_wx.table.bin"
python3 - "$user/settings.json" "$fingerprint" "$legacy_build" <<'PYTHON'
import json
import sys
from pathlib import Path

path, fingerprint, build = sys.argv[1:]
Path(path).write_text(json.dumps({
    "layout": "wubi86", "aux": "aux-local", "aux_build": build,
    "imported": {"aux-local": fingerprint}, "enabled": {"aux-local": True, "wubi86": True},
    "options": {"sp_abbrev": True, "last_alts": True, "quanpin_partial": True, "english": False},
    "overview": "off",
}), encoding="utf-8")
PYTHON

cp "$user/settings.json" "$temp/legacy-settings.json"
cp "$FCITX_DATA_HOME/addon/nova.conf" "$temp/legacy-addon.conf"
previous_deploy=$(readlink -- "$FCITX_DATA_HOME/nova-tools/nova-deploy")
printf '你\txx\n' > "$legacy/aux.tsv"
if "$temp/relocated/package/install.sh" "$mode" > "$temp/bad-aux.log" 2>&1; then
    printf 'The installer accepted auxiliary codes with a mismatched SHA-256.\n' >&2
    exit 1
fi
grep -Fq 'SHA-256' "$temp/bad-aux.log"
test "$(readlink -- "$FCITX_DATA_HOME/nova-data")" = "$standard"
test "$(readlink -- "$FCITX_DATA_HOME/nova-tools/nova-deploy")" = "$previous_deploy"
cmp "$temp/legacy-addon.conf" "$FCITX_DATA_HOME/addon/nova.conf"
cmp "$temp/legacy-settings.json" "$user/settings.json"

install -m 644 "$temp/aux.tsv" "$legacy/aux.tsv"
"$temp/relocated/package/install.sh" "$mode"
test "$(readlink -- "$FCITX_DATA_HOME/nova-data")" = "$upgraded"
test ! -e "$upgraded/plugins/wubi86"
python3 - "$user" "$fingerprint" "$legacy_build" <<'PYTHON'
import json
import sys
from pathlib import Path

user, fingerprint, legacy_build = sys.argv[1:]
user = Path(user)
settings = json.loads((user / "settings.json").read_text(encoding="utf-8"))
base = user / "plugins/aux-local"
assert settings["aux"] == "aux-local" and settings["enabled"]["aux-local"]
assert settings["imported"]["aux-local"] != fingerprint
assert settings["options"] == {"english": False} and "overview" not in settings
assert settings["engine"] == "engine-classic"
migrated = base / settings["imported"]["aux-local"] / "codes.tsv"
assert migrated.read_bytes() == (base / fingerprint / "aux.tsv").read_bytes()
wubi = user / "plugins/wubi86" / settings["imported"]["wubi86"]
assert settings["layout"] == "wubi86" and settings["properties"]["nova_layout_dir"] == str(wubi) + "/"
assert "\nname: 五笔 86\n" in (wubi / "manifest.yaml").read_text(encoding="utf-8")
assert settings["aux_build"] != legacy_build
assert (Path(settings["aux_build"]) / "nova_wx.table.bin").stat().st_size > 0
assert (Path(legacy_build) / "nova_wx.table.bin").read_text() == "Previous dictionary\n"
PYTHON
cp "$user/settings.json" "$temp/migrated-settings.json"
"$temp/relocated/package/install.sh" "$mode"
cmp "$temp/migrated-settings.json" "$user/settings.json"
printf 'Legacy auxiliary codes and the selected Wubi layout survived the upgrade. A failed migration preserved the previous install.\n'
