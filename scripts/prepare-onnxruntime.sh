#!/usr/bin/env bash
# The ASR helper is a separate process. Only that executable links ONNX Runtime.
set -euo pipefail
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
name=onnxruntime-linux-x64-1.23.2
sha256=1fa4dcaef22f6f7d5cd81b28c2800414350c10116f5fdd46a2160082551c5f9b
archive="$root/.build/downloads/$name.tgz"
mkdir -p "$root/.build/downloads" "$root/.deps"
exec {lock}>"$root/.deps/onnxruntime.lock"
flock "$lock"
if ! printf '%s  %s\n' "$sha256" "$archive" | sha256sum --check --status 2>/dev/null; then
    pending=$(mktemp "$archive.XXXXXX")
    trap 'rm -f -- "$pending"' EXIT
    curl --proto '=https' --proto-redir '=https' --retry 3 --connect-timeout 20 --max-time 300 \
        -fsSL "https://github.com/microsoft/onnxruntime/releases/download/v1.23.2/$name.tgz" -o "$pending"
    printf '%s  %s\n' "$sha256" "$pending" | sha256sum --check
    mv -- "$pending" "$archive"
fi
tar --no-same-owner -xzf "$archive" -C "$root/.deps"
