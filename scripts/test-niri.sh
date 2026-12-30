#!/usr/bin/env bash
# Run the shipped installer and exercise a nested compositor. No host input.
set -euo pipefail
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
if [[ $# != 1 || ! -f "$1" || $EUID == 0 ]]; then
    echo "Usage: $0 nova-linux-VERSION-niri.N-arch-x86_64.tar.gz (as a regular user)" >&2
    exit 2
fi
temp=$(mktemp -d /tmp/nova-niri-test.XXXXXXXX)
trap 'rm -r -- "$temp"' EXIT
mkdir "$temp/package" "$temp/work"
tar -xzf "$1" -C "$temp/package" --strip-components=1
test -x "$temp/package/package/nova-niri"
prefix=()
if [[ -n ${NOVA_DEP_PREFIX:-} ]]; then
    prefix=(-isystem "$NOVA_DEP_PREFIX/include")
fi
# shellcheck disable=SC2046
c++ -std=c++20 -O2 -Wall -Wextra "${prefix[@]}" -I"$root/nova-ui/linux" \
    "$root/tests/niri-popup.cpp" "$root/nova-ui/linux/niri-popup.cpp" \
    $(pkg-config --cflags --libs Fcitx5Utils xcb-ewmh xcb) -o "$temp/popup-test"
"$temp/popup-test"
tools=()
for program in niri xwayland-satellite; do
    binary=$(command -v "$program") || { echo "Missing $program" >&2; exit 2; }
    tools+=(--ro-bind "$(realpath "$binary")" "/tools/bin/$program")
done
if [[ -n ${NOVA_NIRI_TEST_LIBDIR:-} ]]; then
    tools+=(--ro-bind "$NOVA_NIRI_TEST_LIBDIR" /tools/lib)
fi
# Expose the package, test fixtures, and system dependencies only. Xvfb,
# the session bus and all synthesised input stay in private namespaces.
env -i PATH=/tools/bin:/usr/bin HOME=/work/home XDG_RUNTIME_DIR=/work/run \
    USER="$(id -un)" LANG=zh_CN.UTF-8 XDG_CURRENT_DESKTOP=niri XDG_SESSION_TYPE=wayland \
    XMODIFIERS=@im=fcitx QT_IM_MODULES='wayland;fcitx;ibus' GTK_A11Y=none NO_AT_BRIDGE=1 \
    QT_ACCESSIBILITY=0 GSETTINGS_BACKEND=memory GIO_USE_VFS=local GSK_RENDERER=cairo \
    LIBGL_ALWAYS_SOFTWARE=1 LP_NUM_THREADS=2 NOVA_TEST_BROWSERS="${NOVA_TEST_BROWSERS:-0}" \
    __EGL_VENDOR_LIBRARY_FILENAMES=/usr/share/glvnd/egl_vendor.d/50_mesa.json \
    timeout 180s bwrap --unshare-pid --unshare-net --unshare-ipc --unshare-uts --die-with-parent \
    --ro-bind /usr /usr --ro-bind /etc /etc --ro-bind /sys /sys --symlink usr/bin /bin \
    --symlink usr/lib /lib64 --symlink usr/lib /lib --symlink usr/bin /sbin --dev /dev --proc /proc \
    --tmpfs /tmp --dir /tmp/.X11-unix --tmpfs /run --tmpfs /var --dir /var/cache \
    --dir /var/lib/xkb --dir /var/tmp --dir /tools/bin "${tools[@]}" \
    --ro-bind "$root/tests" /tests --ro-bind "$temp/package" /package \
    --bind "$temp/work" /work --chdir /work bash /tests/niri-session.sh
