#!/usr/bin/env bash
set -euo pipefail
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
temp=$(mktemp -d "${TMPDIR:-/tmp}/nova-fcitx-smoke.XXXXXX")
cleanup() {
    if [[ ${NOVA_KEEP_TEST:-0} == 1 ]]; then
        printf 'Test files: %s\n' "$temp"
    else
        python3 -c 'import shutil,sys; shutil.rmtree(sys.argv[1])' "$temp"
    fi
}
trap cleanup EXIT
export FCITX_DATA_HOME="$temp/data" FCITX_CONFIG_HOME="$temp/config" XDG_DATA_HOME="$temp/share"
export HOME="$temp/home" XDG_CACHE_HOME="$temp/cache" XDG_CONFIG_HOME="$temp/xdg-config"
export XDG_RUNTIME_DIR="$temp/run"
mkdir -m 700 -p "$HOME" "$XDG_RUNTIME_DIR"
unset DISPLAY WAYLAND_DISPLAY WAYLAND_SOCKET DBUS_SESSION_BUS_ADDRESS
"$root/scripts/install.sh" --standard-panel
"$root/.build/engine/nova-smoke"
timeout 30s "$root/.build/engine/nova-model-lifecycle" "$temp/data/nova-data" "$temp/reranker"

if [[ "${NOVA_TEST_SETTINGS:-0}" == 1 ]]; then
    dbus-run-session -- xvfb-run -a -n 77 env GDK_BACKEND=x11 GIO_USE_VFS=local GTK_A11Y=none GTK_USE_PORTAL=0 \
        python3 "$root/tests/settings-smoke.py"
fi
