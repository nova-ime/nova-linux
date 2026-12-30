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
python3 -B "$root/scripts/phonoshape/test_index.py"
"$root/scripts/install.sh" --standard-panel
"$root/.build/engine/nova-smoke"
smoke="$root/.build/engine/nova-vulkan-smoke"
model="$temp/data/nova-data/nova_lm/gpt2.gguf"
timeout 30s "$smoke" "$model" "$temp/no-backend" cpu
if [[ -n "${NOVA_TEST_VULKAN_ICD:-}" ]]; then
    modules=$(realpath "$temp/data/nova-data/../lib/nova-lm")
    test -s "$modules/libnova-vulkan.so"
    test -s "$NOVA_TEST_VULKAN_ICD"
    export LP_NUM_THREADS=2 GGML_VK_VISIBLE_DEVICES=0
    VK_DRIVER_FILES=/dev/null timeout 30s "$smoke" "$model" "$modules" cpu
    VK_DRIVER_FILES="$NOVA_TEST_VULKAN_ICD" GGML_DISABLE_VULKAN=1 timeout 30s "$smoke" "$model" "$modules" cpu
    VK_DRIVER_FILES="$NOVA_TEST_VULKAN_ICD" timeout 180s "$smoke" "$model" "$modules" vulkan
    # Exercise the same relative backend lookup and runtime properties as the installed addon.
    ln -s "$modules" "$temp/nova-lm"
    cp "$root/.build/engine/nova-model-lifecycle" "$temp/"
    VK_DRIVER_FILES="$NOVA_TEST_VULKAN_ICD" timeout 120s "$temp/nova-model-lifecycle" \
        "$temp/data/nova-data" "$temp/vulkan-reload" --vulkan
fi
timeout 30s "$root/.build/engine/nova-model-lifecycle" "$temp/data/nova-data" "$temp/reranker"

if [[ "${NOVA_TEST_SETTINGS:-0}" == 1 ]]; then
    dbus-run-session -- xvfb-run -a -n 77 env GDK_BACKEND=x11 GIO_USE_VFS=local GTK_A11Y=none GTK_USE_PORTAL=0 \
        python3 "$root/tests/settings-smoke.py"
fi
