#!/usr/bin/env bash
set -euo pipefail
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
deps="$root/.deps"
mkdir -p "$deps"

pin() {
    local name=$1 repository=$2 revision=$3
    local destination="$deps/$name" url="https://github.com/$repository.git"
    local source=${4:-$url}
    if [[ ! -d "$destination/.git" ]]; then
        git init -q "$destination"
        git -C "$destination" remote add origin "$url"
    fi
    if [[ $(git -C "$destination" rev-parse --verify HEAD 2>/dev/null || :) != "$revision" ]]; then
        git -C "$destination" fetch --depth 1 "$source" "$revision"
        git -C "$destination" checkout --detach FETCH_HEAD
    fi
}

librime_revision=$(git -C "$root" rev-parse --verify :./librime 2>/dev/null || :)
if [[ -n "$librime_revision" ]]; then
    git -C "$root" submodule update --init --depth 1 -- librime
    pin librime rime/librime "$librime_revision" "$root/librime"
else
    # A GitHub source archive has no Git index or submodule checkout.
    pin librime rime/librime a251145d3aafa33871824a40bbec04c966bd8b56
fi
pin librime-lua hchunhui/librime-lua 6da5d6cedb853380ed1b5b9b6979cb1a9c028353
pin lua-thirdparty hchunhui/librime-lua 9e5bb71db1544913f8005dadc3df8439c00d08b7
pin ggml ggml-org/ggml 417a024b4fb6bc3116d41af7c067166a039bdf12
pin rime-prelude rime/rime-prelude 082425ea0684bca36474415d4a0e8db9b016487e
pin fcitx5 fcitx/fcitx5 27cca6e0239938b2d53937061d0980c087856b22

nova_patch="$root/nova-lm/librime-nova.patch"
if ! git -C "$deps/librime" apply --reverse --check "$nova_patch" 2>/dev/null; then
    # Only retire the exact patch from v1.0.6.2. Preserve unrelated edits in a local checkout.
    previous=$(git -C "$deps/librime" diff --no-ext-diff --full-index --src-prefix=a/ --dst-prefix=b/ | sha256sum)
    if [[ ${previous%% *} == b9c5c5bdb0c5a78e5dabc676133ed2a7f8698866aba378230364f79489e66065 ]]; then
        git -C "$deps/librime" diff --no-ext-diff --full-index --src-prefix=a/ --dst-prefix=b/ |
            git -C "$deps/librime" apply -R
    fi
    git -C "$deps/librime" apply "$nova_patch"
fi
lua_patch="$root/nova-lm/librime-lua-gc.patch"
if ! git -C "$deps/librime-lua" apply --reverse --check "$lua_patch" 2>/dev/null; then
    git -C "$deps/librime-lua" apply "$lua_patch"
fi
mkdir -p "$deps/librime/plugins/nova-lm"
ln -sfn "$root/nova-lm/CMakeLists.txt" "$deps/librime/plugins/nova-lm/CMakeLists.txt"
ln -sfn "$deps/librime-lua" "$deps/librime/plugins/lua"
ln -sfn "$deps/lua-thirdparty" "$deps/librime-lua/thirdparty"
