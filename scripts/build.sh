#!/usr/bin/env bash
set -euo pipefail
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
build="$root/.build"
jobs=${NOVA_JOBS:-6}
mode=${1:---nova-panel}
case "$mode" in
    --nova-panel|--standard-panel) ;;
    *) printf 'Usage: %s [--nova-panel|--standard-panel]\n' "$0" >&2; exit 2 ;;
esac

"$root/scripts/sources.sh"
"$root/scripts/prepare-onnxruntime.sh"
prefix=${NOVA_DEP_PREFIX:-}
if [[ -d "$build/arch/usr" && -z "$prefix" ]]; then
    prefix="$build/arch/usr"
fi
cmake -S "$root" -B "$build/engine" -DCMAKE_BUILD_TYPE=Release "-DCMAKE_PREFIX_PATH=$prefix"
cmake --build "$build/engine" --parallel "$jobs"
cmake --install "$build/engine" --prefix "$build/stage"
if [[ -n "$prefix" && -f "$prefix/lib/libleveldb.so.1" ]]; then
    install -Dm755 "$prefix/lib/libleveldb.so.1" "$build/stage/lib/private/libleveldb.so.1"
fi
"$root/scripts/prepare-data.sh"

if [[ "$mode" == --nova-panel ]]; then
    "$root/scripts/build-panel.sh" "$prefix"
fi
