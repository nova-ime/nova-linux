"""Nova plugin market for the Linux settings app.

Only this settings process talks to the network, and only when the user opens the market or installs a plugin.
The Fcitx engine never does. A package is installed only after its whole-file SHA-256 matches registry.json;
the store then validates its contents as for any imported file.
"""

from dataclasses import dataclass
import hashlib
import json
import os
from pathlib import Path
import re
import tempfile
import urllib.parse
import urllib.request

import novaplugin

MIRRORS = (
    "https://raw.githubusercontent.com/nova-ime/nova-plugins/main",
    "https://cdn.jsdelivr.net/gh/nova-ime/nova-plugins@main",
    "https://fastly.jsdelivr.net/gh/nova-ime/nova-plugins@main",
)
MAX_REGISTRY_BYTES = 8 * 1024 * 1024
MAX_PLUGIN_BYTES = 32 * 1024 * 1024
MAX_MODEL_BYTES = 4 * 1024 * 1024 * 1024
TIMEOUT = 20
USER_AGENT = f"NovaSettings/{novaplugin.NOVA_VERSION} (Linux)"


@dataclass(frozen=True)
class Entry:
    id: str
    type: str
    name: str
    version: str
    description: str
    min_nova: str
    package: str
    download_url: str
    sha256: str
    size: int
    base: str

    @property
    def limit(self):
        return MAX_MODEL_BYTES if self.type == "model" else MAX_PLUGIN_BYTES

    @property
    def compatible(self):
        return not self.min_nova or novaplugin.compare_versions(
            self.min_nova, novaplugin.NOVA_VERSION) <= 0


def bases():
    # NOVA_MARKET_URL points the tests at a local checkout (file://); users get the public mirrors.
    custom = os.environ.get("NOVA_MARKET_URL", "").strip().rstrip("/")
    return (custom,) if custom else MIRRORS


def open_url(url):
    scheme = urllib.parse.urlsplit(url).scheme
    if scheme not in ("https", "file") or (scheme == "file" and not os.environ.get("NOVA_MARKET_URL")):
        raise ValueError(f"不支持的地址：{url}")
    request = urllib.request.Request(url, headers={"User-Agent": USER_AGENT})
    return urllib.request.urlopen(request, timeout=TIMEOUT)


def parse_registry(data, base):
    registry = json.loads(data.decode("utf-8"))
    entries = []
    for item in registry.get("plugins", []):
        if not isinstance(item, dict):
            continue
        replaced = item.get("replaced_in_nova")
        if isinstance(replaced, str) and replaced and novaplugin.compare_versions(
                novaplugin.NOVA_VERSION, replaced) >= 0:
            continue
        pid = str(item.get("id", ""))
        sha = str(item.get("sha256", "")).lower()
        if not novaplugin.ID_RE.fullmatch(pid) or not re.fullmatch(r"[0-9a-f]{64}", sha):
            continue
        try:
            size = int(item.get("size") or 0)
        except (TypeError, ValueError):
            continue
        entries.append(Entry(pid, str(item.get("type", "")), str(item.get("name", pid)),
                             str(item.get("version", "")), str(item.get("description", "")),
                             str(item.get("min_nova_version", "")), str(item.get("package", "")),
                             str(item.get("download_url", "")), sha, size, base))
    return entries


def fetch():
    """Read registry.json from the first mirror that answers. Returns the entries sorted by type and name."""
    failures = []
    for base in bases():
        try:
            with open_url(base + "/registry.json") as response:
                data = response.read(MAX_REGISTRY_BYTES + 1)
            if len(data) > MAX_REGISTRY_BYTES:
                raise ValueError("registry.json 过大")
            return sorted(parse_registry(data, base), key=lambda e: (e.type, e.name))
        except (OSError, ValueError) as error:
            failures.append(f"{urllib.parse.urlsplit(base).netloc or base}：{error}")
    raise ValueError("无法读取插件市场：" + "；".join(failures))


def candidate_urls(entry):
    direct = entry.download_url.strip()
    if direct:
        # Models live in nova-model's GitHub Release and are not mirrored.
        if urllib.parse.urlsplit(direct).scheme != "https":
            raise ValueError("插件下载地址必须是 https。")
        return [direct]
    package = entry.package.strip()
    if not package or package.startswith("/") or ".." in package.split("/") or "\\" in package:
        raise ValueError("插件市场里的包路径不合规。")
    urls = [f"{entry.base}/{package}"]
    urls += [f"{base}/{package}" for base in bases() if base != entry.base]
    return urls


def download(entry, directory, progress=None):
    """Download entry into directory and verify its size and SHA-256. Returns the package path."""
    if entry.size <= 0 or entry.size > entry.limit:
        raise ValueError(f"{entry.name}：大小超出上限。")
    failures = []
    for url in candidate_urls(entry):
        handle, name = tempfile.mkstemp(dir=directory, prefix=f".{entry.id}-", suffix=".novaplugin")
        path = Path(name)
        digest, received = hashlib.sha256(), 0
        try:
            with os.fdopen(handle, "wb") as out, open_url(url) as response:
                while chunk := response.read(1024 * 1024):
                    received += len(chunk)
                    if received > entry.size:
                        raise ValueError("下载的文件比登记的大")
                    digest.update(chunk)
                    out.write(chunk)
                    if progress:
                        progress(received, entry.size)
            if received != entry.size:
                raise ValueError("下载不完整")
            if digest.hexdigest() != entry.sha256:
                raise ValueError("SHA-256 校验未通过")
            return path
        except (OSError, ValueError) as error:
            path.unlink(missing_ok=True)
            failures.append(f"{urllib.parse.urlsplit(url).netloc or url}：{error}")
    raise ValueError(f"{entry.name}：" + "；".join(failures))
