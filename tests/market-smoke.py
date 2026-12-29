"""Verify the pinned marketplace through the same download and import path as GTK."""

import argparse
from dataclasses import replace
from pathlib import Path
import os
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "settings"))
import market
from store import Store, TYPES


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("market", type=Path, help="Pinned nova-plugins checkout")
    parser.add_argument("--assets", type=Path, help="Also verify external .novaplugin archives from this cache")
    args = parser.parse_args()
    os.environ["NOVA_MARKET_URL"] = args.market.resolve().as_uri()
    with tempfile.TemporaryDirectory() as temp:
        base = Path(temp)
        os.environ.update(HOME=temp, XDG_DATA_HOME=str(base / "share"), FCITX_DATA_HOME=str(base / "data"))
        store = Store(shared=ROOT / ".build/nova-data")
        entries = market.fetch()
        if not entries or len({e.id for e in entries}) != len(entries):
            raise ValueError("The registry is empty or repeats plugin IDs")
        tested = 0
        for entry in entries:
            if not entry.compatible:
                continue
            if entry.type not in TYPES:
                raise ValueError(f"Unknown plugin type {entry.type} for {entry.id}")
            if entry.download_url:
                if args.assets is None:
                    continue
                entry = replace(entry, base=args.assets.resolve().as_uri(),
                                package=entry.id + ".novaplugin", download_url="")
            package = market.download(entry, base)
            try:
                store.import_plugin(package, expected=entry)
            finally:
                package.unlink()
            config = store.read()
            plugin = store.plugins(config)[entry.id]
            if not plugin.imported or plugin.manifest["version"] != entry.version:
                raise ValueError(f"Plugin {entry.id} was not imported correctly")
            tested += 1
            print(f"{entry.id} v{entry.version} passed", flush=True)
        if not tested:
            raise ValueError("No compatible plugins tested")
        print(f"Installed and verified {tested} marketplace archives.")


if __name__ == "__main__":
    main()
