#!/usr/bin/env bash
set -euo pipefail
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
commit=$(python3 -IB - "$root/upstream.json" <<'PYTHON'
import json
import re
import sys
from pathlib import Path

commit = json.loads(Path(sys.argv[1]).read_text(encoding="utf-8"))["plugins"]["commit"]
if not isinstance(commit, str) or not re.fullmatch(r"[0-9a-f]{40}", commit):
    raise SystemExit("upstream.json must pin an exact nova-plugins commit")
print(commit)
PYTHON
)
directory="$root/.build/test-market/$commit"
mkdir -p -- "$directory"
exec {lock}>"$directory.lock"
flock "$lock"
git init --quiet "$directory"
if ! git -C "$directory" cat-file -e "$commit^{commit}" 2>/dev/null; then
    git -C "$directory" fetch --quiet --no-tags --depth=1 https://github.com/nova-ime/nova-plugins.git "$commit"
fi
git -C "$directory" checkout --quiet --detach "$commit"
if [[ $(git -C "$directory" rev-parse HEAD) != "$commit" ||
      -n $(git -C "$directory" status --porcelain) ]]; then
    printf 'The marketplace test fixture differs from commit %s.\n' "$commit" >&2
    exit 1
fi
version=$(sed -nE 's/^Version=([0-9.]+).*/\1/p' "$root/data/nova-addon.conf.in")
cmp "$root/settings/scel2plugin.py" "$directory/scripts/scel2plugin.py" >&2
cmp "$root/settings/novaplugin.py" "$directory/scripts/novaplugin.py" >&2
grep -Fxq "NOVA_VERSION = \"$version\"" "$root/settings/novaplugin.py"
printf '%s\n' "$directory/plugins"
