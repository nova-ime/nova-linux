#!/usr/bin/env bash
# Run the upstream test programs against this port's Lua sources and bundled plugins.
set -euo pipefail
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
market=$("$root/scripts/prepare-test-market.sh")
revision=$(python3 -IB -c 'import json, sys; print(json.load(open(sys.argv[1]))["macos"]["commit"])' "$root/upstream.json")
[[ "$revision" =~ ^[a-f0-9]{40}$ ]] || { echo 'Expected a pinned macOS commit' >&2; exit 1; }
repo="$root/.build/test-upstream.git"
exec {lock}>"$repo.lock"
flock "$lock"
git init --bare --quiet "$repo"
if ! git -C "$repo" cat-file -e "$revision^{commit}" 2>/dev/null; then
    git -C "$repo" fetch --quiet --no-tags --depth=1 https://github.com/nova-ime/nova-macos.git "$revision"
fi
temp=$(mktemp -d "${TMPDIR:-/tmp}/nova-lua.XXXXXX")
trap 'python3 -c "import shutil,sys; shutil.rmtree(sys.argv[1])" "$temp"' EXIT
mkdir "$temp/linux"
git -C "$repo" archive "$revision" scripts | tar -x -C "$temp/linux"
flock -u "$lock"
export HOME="$temp"
ln -s "$root/nova-schema" "$temp/linux/nova-schema"
ln -s "$root/plugins" "$temp/linux/plugins"
ln -s "$(dirname "$market")" "$temp/nova-plugins"
cd "$temp/linux"
tests=(scripts/test-*.lua)
for test in "${tests[@]}"; do
    printf 'Running %s\n' "$test"
    timeout 180s "${LUA:-lua5.4}" "$test"
done
printf 'Passed %d upstream Lua suites.\n' "${#tests[@]}"
