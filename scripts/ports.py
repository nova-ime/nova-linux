#!/usr/bin/env python3
"""Validate the Linux ports directory or register a verified Arch release."""

import argparse
import hashlib
import hmac
import json
from pathlib import Path
import re
from urllib.parse import urlsplit

INDEX = Path(__file__).resolve().parents[1] / "ports.json"
VERSION = re.compile(r"[0-9]+(?:\.[0-9]+){2,3}(?:-(?:beta|rc)\.[1-9][0-9]*)?")
ARCHIVE = re.compile(rf"nova-linux-v({VERSION.pattern})-arch-x86_64\.tar\.gz")


def check(index):
    if index["schema_version"] != 1:
        raise ValueError("Unsupported ports.json schema_version")
    seen = set()
    for port in index["ports"]:
        key = port["id"]
        if key in seen or not re.fullmatch(r"[a-z0-9-]+", key):
            raise ValueError(f"Invalid or duplicate port ID: {key}")
        seen.add(key)
        status = port["status"]
        if status not in {"unclaimed", "pending", "available"} or not port["name"]:
            raise ValueError(f"Invalid port entry: {key}")
        if bool(port.get("maintainer")) != (status != "unclaimed"):
            raise ValueError(f"Maintainer and port status disagree: {key}")
        if bool(port["packages"]) != (status == "available"):
            raise ValueError(f"Packages and port status disagree: {key}")

        package_keys = set()
        for package in port["packages"]:
            version = package["nova_version"]
            arch = package["architecture"]
            package_key = (version, arch)
            url = urlsplit(package["download_url"])
            if (not VERSION.fullmatch(version) or arch not in port.get("architectures", [])
                    or package_key in package_keys or url.scheme != "https" or not url.hostname
                    or url.username is not None or url.fragment
                    or not re.fullmatch(r"[0-9a-f]{64}", package["sha256"])):
                raise ValueError(f"Invalid or duplicate package: {key} {version} {arch}")
            package_keys.add(package_key)


def register(index, archive, download_url, checksum, port_id):
    match = ARCHIVE.fullmatch(archive.name)
    if not match or urlsplit(download_url).path.rsplit("/", 1)[-1] != archive.name:
        raise ValueError("Expected an Arch x86_64 release archive and its matching download URL")
    with archive.open("rb") as stream:
        if not hmac.compare_digest(hashlib.file_digest(stream, "sha256").hexdigest(), checksum):
            raise ValueError("Downloaded archive does not match its published SHA-256")
    port = next(item for item in index["ports"] if item["id"] == port_id)
    record = {"nova_version": match[1], "architecture": "x86_64",
              "download_url": download_url, "sha256": checksum}
    for package in port["packages"]:
        if (package["nova_version"], package["architecture"]) == (match[1], "x86_64"):
            if package == record:
                return
            raise ValueError("This version already has a different registered asset")
    port["packages"].insert(0, record)
    port["status"] = "available"
    check(index)
    INDEX.write_text(json.dumps(index, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    commands.add_parser("check")
    command = commands.add_parser("register-arch")
    command.add_argument("archive", type=Path)
    command.add_argument("download_url")
    command.add_argument("sha256")
    command.add_argument("--port", choices=("arch", "arch-mirror"), default="arch")
    args = parser.parse_args()
    try:
        index = json.loads(INDEX.read_text(encoding="utf-8"))
        check(index)
        if args.command == "register-arch":
            register(index, args.archive, args.download_url, args.sha256, args.port)
    except (KeyError, OSError, ValueError) as error:
        parser.error(str(error))


if __name__ == "__main__":
    main()
