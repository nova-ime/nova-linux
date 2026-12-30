#!/usr/bin/env bash
set -euo pipefail
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
src="$root/.deps/fcitx5"
build="$root/.build"
prefix=${1:-}
patch="$root/nova-ui/linux/classicui.patch"

# Keep the Niri front end, build cache and patches out of regular builds.
targets=(classicui)
if [[ ${NOVA_NIRI:-0} == 1 ]]; then
    revision=$(git -C "$src" rev-parse HEAD)
    if [[ ! -d "$src-niri/.git" ]]; then
        git clone --quiet --no-local --no-checkout "$src" "$src-niri"
        git -C "$src-niri" checkout --quiet --detach "$revision"
    fi
    src="$src-niri"
    if [[ $(git -C "$src" rev-parse HEAD) != "$revision" ]]; then
        echo 'Fcitx revision changed. Move .deps/fcitx5-niri aside and rebuild.' >&2
        exit 1
    fi
    build="$build/niri"
    targets+=(waylandim)
fi

settings_patch="$root/nova-ui/linux/settings.patch"
cmake_file=src/ui/classic/CMakeLists.txt
# The first Niri preview patched positioning directly. Migrate only its
# exact generated files before applying the shared X11 positioning patch.
if [[ ${NOVA_NIRI:-0} == 1 &&
      $(git -C "$src" hash-object "$cmake_file") == b6a09370db440b6c53e3b98bc7e798507c2e5912 &&
      $(git -C "$src" hash-object src/ui/classic/xcbinputwindow.cpp) == 95159f101be82a9232a3982130987fa6fdf96670 &&
      $(git -C "$src" hash-object src/ui/classic/xcbinputwindow.h) == 181c376c82b2b8a596373afaf4062ad21f52826d ]]; then
    git -C "$src" restore --source=HEAD -- "$cmake_file" src/ui/classic/xcbinputwindow.{cpp,h}
    git -C "$src" apply --include="$cmake_file" "$patch"
fi
# The pre-skin build already has the settings patch. Upgrade only its
# known classicui CMake fragment, keeping any local source edits intact.
if [[ $(git -C "$src" hash-object "$cmake_file") == 96d0a7628890e1b5f1e90b3696ce3b39c7f11d32 ]]; then
    git -C "$src" restore --source=HEAD -- "$cmake_file"
    git -C "$src" apply --include="$cmake_file" "$patch"
fi
if ! git -C "$src" apply --reverse --check "$settings_patch" 2>/dev/null; then
    if ! git -C "$src" apply --reverse --check "$patch" 2>/dev/null; then
        # Replace the old path patch in existing build checkouts.
        if [[ $(git -C "$src" hash-object "$cmake_file") == 75032bd74d50e44e4b3394210f511eb04b936afb ]] &&
           git -C "$src" apply --reverse --check --exclude="$cmake_file" "$patch" 2>/dev/null; then
            git -C "$src" restore --source=HEAD -- "$cmake_file"
        fi
        if git -C "$src" apply --reverse --check --exclude="$cmake_file" "$patch" 2>/dev/null; then
            git -C "$src" apply --include="$cmake_file" "$patch"
        else
            git -C "$src" apply "$patch"
        fi
    fi
    git -C "$src" apply "$settings_patch"
fi

extras=("$root/nova-ui/linux/popup-anchor.patch")
if [[ ${NOVA_NIRI:-0} == 1 ]]; then
    extras+=("$root"/nova-ui/linux/niri-{waylandim,xwayland}.patch)
fi
for extra in "${extras[@]}"; do
    if ! git -C "$src" apply --reverse --check "$extra" 2>/dev/null; then
        git -C "$src" apply "$extra"
    fi
done

if [[ -n "$prefix" && -d "$prefix/share/pkgconfig" ]]; then
    export PKG_CONFIG_PATH="$prefix/share/pkgconfig${PKG_CONFIG_PATH:+:$PKG_CONFIG_PATH}"
fi
cmake -S "$src" -B "$build/classicui" -DCMAKE_BUILD_TYPE=Release \
      "-DNOVA_PORT=$root" "-DCMAKE_PREFIX_PATH=$prefix" \
      -DUSE_SYSTEM_YOGA=ON -DUSE_SYSTEM_PLASMA_WAYLAND_PROTOCOLS=OFF \
      -DENABLE_TEST=OFF -DENABLE_TESTING_ADDONS=OFF -DENABLE_ENCHANT=OFF -DENABLE_EMOJI=OFF
cmake --build "$build/classicui" --target "${targets[@]}" --parallel "${NOVA_JOBS:-6}"
install -Dm755 "$build/classicui/bin/libclassicui.so" "$build/stage/lib/libnova-classicui.so"
install -Dm644 "$build/classicui/src/ui/classic/classicui.conf.in" "$build/stage/classicui.conf"
if [[ ${NOVA_NIRI:-0} == 1 ]]; then
    install -Dm755 "$build/classicui/bin/libwaylandim.so" "$build/stage/lib/libnova-waylandim.so"
    install -Dm644 "$build/classicui/src/frontend/waylandim/waylandim.conf.in" "$build/stage/waylandim.conf"
fi
