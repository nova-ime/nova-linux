"""Linux storage and activation for Nova's platform-neutral data plugins."""

from collections import Counter
from contextlib import ExitStack, contextmanager
from dataclasses import dataclass
import fcntl
import gzip
import hashlib
import itertools
import json
import mmap
import os
from pathlib import Path
import re
import shutil
import stat
import subprocess
import tempfile
import zipfile

import novaplugin
import scel2plugin

OPTIONS = {
    "full_shape": ("全角字符", False),
    "ascii_punct": ("中文状态下使用英文标点", False),
    "english": ("中英混输", False),
    "jianpin": ("简拼", False),
    "typo_correct": ("智能纠错", False),
    "inline_candidate": ("在输入框中显示首选", True),
}
FUZZY_PAIRS = ("z-zh", "c-ch", "s-sh", "an-ang", "en-eng", "in-ing",
               "ian-iang", "uan-uang", "n-l", "f-h", "r-l")
TYPES = {
    "engine": "输入引擎", "phonoshape": "智能音形声明",
    "shuangpin": "双拼", "table": "形码", "aux": "辅助码", "dict": "词库",
    "theme": "主题", "keymap": "键位", "phrase": "短语", "algebra": "拼写规则", "punct": "符号与标点",
    "hook": "Lua 钩子", "model": "整句模型", "voice": "离线语音", "font": "字体",
}
CLASSIC = "engine-classic"
PHONOSHAPE = "engine-phonoshape"
ENGINES = {PHONOSHAPE: "输入法引擎 2.0（智能音形）", CLASSIC: "输入法引擎 1.0（经典）"}
LEADS = {"": "无", ";": "分号 ;", "[": "左方括号 [", "/": "前置斜杠 /"}
DEFAULT_ENABLED = {"zrm", "flypy", "mspy", "sogou", "aux-zrm", "aux-flypy", "aux-moqi"}
THEMES = {"auto": "跟随系统", "light": "浅色", "dark": "深色",
          "colorblind-light": "浅色高辨识度", "colorblind": "深色高辨识度",
          "classic-light": "经典整句 · 浅色", "classic-dark": "经典整句 · 深色",
          "horizontal-light": "横排单行 · 浅色", "horizontal-dark": "横排单行 · 深色",
          "inputbox-light": "输入框 · 浅色", "inputbox-dark": "输入框 · 深色"}
LAYOUT_TYPES = {"shuangpin", "table"}
PROPERTIES = {"dict": "nova_dicts", "keymap": "nova_keymap_dirs",
              "phrase": "nova_phrases_dirs", "algebra": "nova_algebra_dirs",
              "punct": "nova_punct_dirs", "hook": "nova_hooks"}
MAX_BYTES = 32 * 1024 * 1024
# Large payloads are streamed to disk and memory-mapped for validation.
PACKAGE_LIMITS = {"model": 4096 * 1024**2, "voice": 1024 * 1024**2, "font": 128 * 1024**2}
DICT_SUFFIXES = (".dict.yaml", ".scel", ".txt", ".tsv", ".yaml")
MAX_FILES = 128
MODEL_PROPERTIES = ("nova_lm_model", "nova_lm_tau", "nova_lm_repick_tau",
                    "nova_lm_reranker", "nova_lm_reranker_weight")


def fcitx_data():
    return Path(os.environ.get("FCITX_DATA_HOME") or
                Path(os.environ.get("XDG_DATA_HOME") or Path.home() / ".local/share") / "fcitx5")


def setting_choices(spec):
    return {value.strip(): label.strip()
            for item in spec["options"].split("|")
            for value, _, label in [item.partition(":")]}


@dataclass(frozen=True)
class Plugin:
    manifest: dict
    path: Path
    imported: bool = False

    @property
    def id(self):
        return self.manifest["id"]

    @property
    def type(self):
        return self.manifest["type"]


def read_package(path):
    if path.is_dir():
        if path.is_symlink():
            raise ValueError("请选择普通文件夹。")
        members = [p for p in path.iterdir() if p.name not in novaplugin.IGNORED]
        if any(p.is_symlink() or not p.is_file() for p in members):
            raise ValueError("插件只能包含普通文件。")
        sizes = [p.stat().st_size for p in members]
        reader = novaplugin.read_folder
    else:
        with zipfile.ZipFile(path) as archive:
            members = archive.infolist()
            if len({info.filename for info in members}) != len(members):
                raise ValueError("压缩包里有重复文件名。")
            if any(stat.S_IFMT(info.external_attr >> 16) not in
                   {0, stat.S_IFREG, stat.S_IFDIR} for info in members):
                raise ValueError("压缩包只能包含目录和普通文件。")
            sizes = [info.file_size for info in members]
        reader = novaplugin.read_zip
    if len(members) > 128 or sum(sizes) > MAX_BYTES:
        raise ValueError("插件最多包含 128 个文件，解压后不得超过 32 MiB。")
    files, manifest, errors = reader(path)
    if errors or manifest is None:
        raise ValueError("\n".join(errors or ["缺少 manifest.yaml。"]))
    return files, manifest


def read_theme(path, expected=None):
    files, text = read_package(path)
    manifest, errors, _ = novaplugin.check(files, text)
    if errors or manifest.get("type") != "theme":
        raise ValueError("\n".join(errors) or "需要主题插件。")
    check_identity(manifest, expected)
    return files, text


def export_theme(plugin, destination):
    """Keep the installed snapshot immutable, including its frame and image layers."""
    if destination.suffix.lower() != ".novaplugin":
        raise ValueError("请使用 .novaplugin 文件名。")
    if destination.resolve().is_relative_to(plugin.path.resolve()):
        raise ValueError("请在已安装的插件目录之外保存副本。")
    files, manifest = read_theme(plugin.path)
    with tempfile.TemporaryDirectory(dir=destination.parent, prefix=".nova-export-") as work:
        temporary = Path(work) / "theme.novaplugin"
        with zipfile.ZipFile(temporary, "w", compression=zipfile.ZIP_DEFLATED) as archive:
            archive.writestr("manifest.yaml", manifest)
            for name, data in files.items():
                archive.writestr(name, data)
        temporary.replace(destination)


def builtin_fuzzy_pairs(path):
    """Only migrate algebra plugins fully expressible by the built-in switches."""
    pairs = set()
    try:
        lines = (path / "rules.tsv").read_text(encoding="utf-8-sig").splitlines()
    except (OSError, UnicodeError):
        return set()
    for line in lines:
        if not line.strip() or line.startswith("#"):
            continue
        fields = line.split("\t")
        if len(fields) not in (3, 4) or (len(fields) == 4 and fields[3] != "1"):
            return set()
        kind, left, right = fields[:3]
        pair = f"{left}-{right}"
        if pair not in FUZZY_PAIRS:
            pair = f"{right}-{left}"
        if pair not in FUZZY_PAIRS or kind != ("final" if pair[0] in "aeiu" else "initial"):
            return set()
        pairs.add(pair)
    return pairs


def setting_specs(plugin):
    if plugin.type == "dict" and plugin.manifest.get("lang") != "en":
        return {"boost": {"type": "bool", "label": "优先出词", "default": "false"}}
    return plugin.manifest.get("settings", {})


def model_role(plugin):
    return plugin.manifest.get("role") or "primary"


def dictionary_id(stem):
    """Match DictImporter.swift and NovaDictImport.h, including mixed Han/ASCII names."""
    slug = re.sub(r"[^a-z0-9_-]+", "-", stem.lower()).strip("-_")
    digest = hashlib.sha256(stem.encode()).hexdigest()[:8]
    if not slug:
        return "dict-" + digest
    prefix = slug if slug.startswith("dict-") else "dict-" + slug
    return prefix[:64] if stem.isascii() else prefix[:55].rstrip("-_") + "-" + digest


def convert_dictionary(source, syllables):
    if not source.is_file() or source.stat().st_size > MAX_BYTES:
        raise ValueError("词库必须是 32 MiB 以内的普通文件。")
    raw = source.read_bytes()
    if source.suffix.lower() == ".scel" or raw[:8] in scel2plugin.SCEL_MAGICS:
        meta, entries = scel2plugin.parse_scel(raw)
    else:
        meta, entries = scel2plugin.parse_text_dict(raw.decode("utf-8-sig"))
    words = {}
    for word, spelling, weight in entries:
        if (not any(c in word for c in "\t\n\r") and
                all(s in syllables for s in spelling.split())):
            key = word, spelling
            words[key] = max(words.get(key, 0), weight)
    if not words:
        raise ValueError("没有有效词条。文本词库每行应为词语、制表符、以空格分隔的全拼。")
    rows = sorted(words, key=lambda key: (-words[key], key[1], key[0]))
    data = "".join(f"{word}\t{py}\t{words[word, py]}\n" for word, py in rows).encode()
    if len(data) > MAX_BYTES:
        raise ValueError("转换后的词库超过 32 MiB。")
    stem = source.name[:-10] if source.name.lower().endswith(".dict.yaml") else source.stem
    quote = scel2plugin.yaml_quote
    name = meta.get("name") or stem
    desc = meta.get("description") or f"本地导入词库，共 {len(words)} 条词条"
    manifest = (f"id: {dictionary_id(stem)}\ntype: dict\nname: {quote(name)}\n"
                f"description: {quote(desc[:80])}\nversion: 1.0.0\nauthor: 用户导入\n"
                f"license: Custom\nsource: {quote(source.name)}\nfiles:\n"
                f"  words.tsv: {hashlib.sha256(data).hexdigest()}\n")
    return {"words.tsv": data}, manifest


def check_identity(manifest, entry):
    if entry and any(manifest.get(k) != getattr(entry, k) for k in ("type", "id", "version")):
        raise ValueError("插件的 ID、类型或版本与市场登记不一致。")


def package_manifest(path):
    """Return the manifest text of a package without unpacking its payload."""
    if path.is_dir():
        manifest = path / "manifest.yaml"
        if manifest.is_file() and not manifest.is_symlink() and manifest.stat().st_size <= 1024**2:
            return manifest.read_text(encoding="utf-8")
        return None
    with zipfile.ZipFile(path) as archive:
        names = {info.filename: info for info in archive.infolist()}
        for name in ("manifest.yaml", *[n for n in names if n.count("/") == 1 and n.endswith("/manifest.yaml")]):
            info = names.get(name)
            if info is not None and info.file_size <= 1024 * 1024:
                return archive.read(info).decode("utf-8", errors="replace")
    return None


def unpack(path, destination, limit):
    """Copy a folder or .novaplugin into destination with the rules of novaplugin.read_zip, streaming each file.

    Returns the manifest text and the payload file names.
    """
    names, text, total = [], None, 0

    def accept(name, size):
        nonlocal total
        if not novaplugin.FILE_RE.fullmatch(name) and name != "manifest.yaml":
            raise ValueError(f"{name}：文件名不合规")
        if name == "manifest.yaml" and size > 1024**2:
            raise ValueError("插件清单超过 1 MiB。")
        total += size
        if len(names) >= MAX_FILES or total > limit:
            raise ValueError(f"插件最多包含 {MAX_FILES} 个文件，解压后不得超过 {limit // (1024 * 1024)} MiB。")

    def copy(stream, name, size):
        written = 0
        with (destination / name).open("xb") as out:
            while chunk := stream.read(1024 * 1024):
                written += len(chunk)
                if written > size:
                    raise ValueError(f"{name}：解压后的大小和记录不符")
                out.write(chunk)
        if written != size:
            raise ValueError(f"{name}：解压后的大小和记录不符")

    destination.mkdir(parents=True, exist_ok=True)
    if path.is_dir():
        if path.is_symlink():
            raise ValueError("请选择普通文件夹。")
        for member in sorted(path.iterdir()):
            if member.name in novaplugin.IGNORED:
                continue
            if member.is_symlink() or not member.is_file():
                raise ValueError("插件只能包含普通文件。")
            size = member.stat().st_size
            accept(member.name, size)
            with member.open("rb") as stream:
                copy(stream, member.name, size)
            names.append(member.name)
    else:
        with zipfile.ZipFile(path) as archive:
            infos = [i for i in archive.infolist()
                     if i.filename.split("/")[0] not in novaplugin.IGNORED and not i.filename.endswith("/.DS_Store")]
            if len({i.filename for i in infos}) != len(infos):
                raise ValueError("压缩包里有重复文件名。")
            listed = {i.filename for i in infos}
            prefix = ""
            if "manifest.yaml" not in listed:
                tops = {n.split("/")[0] for n in listed}
                if len(tops) == 1 and f"{next(iter(tops))}/manifest.yaml" in listed:
                    prefix = next(iter(tops)) + "/"
            for info in infos:
                name = info.filename
                if prefix and name == prefix:
                    continue
                if name.startswith("/") or ".." in name.split("/"):
                    raise ValueError(f"{name}：zip 里的路径不合规")
                name = name[len(prefix):] if prefix and name.startswith(prefix) else name
                kind = stat.S_IFMT(info.external_attr >> 16)
                if info.is_dir() or "/" in name or "\\" in name or kind not in {0, stat.S_IFREG}:
                    raise ValueError(f"{info.filename}：插件只能包含普通文件")
                accept(name, info.file_size)
                with archive.open(info) as stream:
                    copy(stream, name, info.file_size)
                names.append(name)
    if "manifest.yaml" in names:
        names.remove("manifest.yaml")
        text = (destination / "manifest.yaml").read_text(encoding="utf-8", errors="replace")
        (destination / "manifest.yaml").unlink()
    if text is None:
        raise ValueError("缺少 manifest.yaml。")
    return text, names


def upgrade_aux_payload(files, text):
    manifest, errors = novaplugin.parse_manifest(text)
    if errors:
        raise ValueError("\n".join(errors))
    if manifest.get("type") != "aux" or "aux.tsv" not in files or "codes.tsv" in files:
        return files, text

    # Preserve the hash from the old manifest. The current validator checks
    # it after the rename, so an altered file cannot be silently re-sealed.
    hashes = manifest.get("files")
    if not isinstance(hashes, dict) or "aux.tsv" not in hashes or "codes.tsv" in hashes:
        raise ValueError("辅助码插件的清单缺少唯一的 aux.tsv 条目。")
    renamed = {("codes.tsv" if filename == "aux.tsv" else filename): checksum
               for filename, checksum in hashes.items()}
    if any(not novaplugin.FILE_RE.fullmatch(name) or not isinstance(checksum, str)
           or not re.fullmatch(r"[0-9a-fA-F]{64}", checksum)
           for name, checksum in renamed.items()):
        raise ValueError("辅助码插件的清单包含无效的文件名或 SHA-256。")
    mapping = "files:\n" + "".join(f"  {name}: {checksum}\n" for name, checksum in sorted(renamed.items()))
    updated, count = re.subn(r"(?m)^files:[^\n]*(?:\n[ \t]+[^\n]*)*\n?", lambda _: mapping, text)
    if count != 1:
        raise ValueError("辅助码插件的清单缺少唯一的 aux.tsv 条目。")
    files = dict(files)
    files["codes.tsv"] = files.pop("aux.tsv")
    return files, updated


def atomic_text(path, text):
    with tempfile.NamedTemporaryFile(mode="w", encoding="utf-8", dir=path.parent,
                                     prefix=".pending-", delete=False) as stream:
        temporary = Path(stream.name)
        try:
            stream.write(text)
            stream.flush()
            os.fsync(stream.fileno())
            temporary.replace(path)
        finally:
            temporary.unlink(missing_ok=True)


def snapshot(parent, key, populate):
    target = parent / key
    if not target.exists():
        parent.mkdir(parents=True, exist_ok=True)
        with tempfile.TemporaryDirectory(dir=parent, prefix=".pending-") as work:
            pending = Path(work) / "payload"
            pending.mkdir()
            populate(pending)
            pending.rename(target)
    return target


class Store:
    def __init__(self, data=None, *, shared=None, deploy=None):
        self.data = (Path(data) if data is not None else fcitx_data()).absolute()
        self.user = self.data / "nova"
        self.shared = Path(shared) if shared is not None else self.data / "nova-data"
        self.deploy = Path(deploy) if deploy is not None else self.data / "nova-tools/nova-deploy"
        self.settings = self.user / "settings.json"

    def read(self):
        try:
            config = json.loads(self.settings.read_text(encoding="utf-8"))
        except FileNotFoundError:
            return {"engine": PHONOSHAPE}
        # Before beta.15 no engine choice was stored. Preserve the old decoder.
        config.setdefault("engine", CLASSIC)
        return config

    @contextmanager
    def edit(self):
        self.user.mkdir(parents=True, exist_ok=True)
        with (self.user / "settings.lock").open("a") as lock:
            fcntl.flock(lock, fcntl.LOCK_EX)
            settings = self.read()
            yield settings
            self.write(settings)

    def plugins(self, config):
        found = {}
        paths = [(p, False) for p in (self.shared / "plugins").glob("*/manifest.yaml")]
        for pid, fingerprint in config.get("imported", {}).items():
            if novaplugin.ID_RE.fullmatch(pid) and re.fullmatch("[0-9a-f]{64}", fingerprint):
                paths.append((self.user / "plugins" / pid / fingerprint / "manifest.yaml", True))
        for path, imported in paths:
            try:
                manifest, errors = novaplugin.parse_manifest(path.read_text(encoding="utf-8"))
                if (not errors and manifest.get("type") in TYPES and
                        not (imported and (manifest["type"] == "engine" or manifest.get("id") in ENGINES)) and
                        novaplugin.ID_RE.fullmatch(manifest.get("id", ""))):
                    found[manifest["id"]] = Plugin(manifest, path.parent, imported)
            except OSError:
                if not imported:
                    raise
        return dict(sorted(found.items()))

    def enabled(self, config, plugin):
        if plugin.type == "engine":
            return config.get("engine", PHONOSHAPE) == plugin.id
        return config.get("enabled", {}).get(plugin.id, plugin.imported or plugin.id in DEFAULT_ENABLED)

    def write(self, config):
        if config.get("engine") not in ENGINES:
            config["engine"] = PHONOSHAPE
        plugins = self.plugins(config)
        enabled = {pid: p for pid, p in plugins.items() if self.enabled(config, p)}
        layout = enabled.get(config.get("layout"))
        properties = {}
        if layout and layout.type in LAYOUT_TYPES:
            properties.update(nova_layout_dir=self.plugin_dir(layout),
                              nova_layout_type=layout.type,
                              nova_layout_override="1" if layout.imported else "")
        elif config.get("layout") != "quanpin":
            config["layout"] = "quanpin"
        aux = enabled.get(config.setdefault("aux", "aux-zrm"))
        if not aux or aux.type != "aux" or not (aux.path / "codes.tsv").is_file():
            config["aux"] = "aux-zrm"
            config.pop("aux_build", None)
            aux = enabled.get("aux-zrm")
        properties["nova_ps_aux_dir"] = self.plugin_dir(aux) if aux else ""
        if config.get("ps_aux_mode") not in ("explicit", "lower"):
            config["ps_aux_mode"] = "explicit"
        if config.get("ps_lead") not in LEADS:
            config["ps_lead"] = ""
        count = config.get("candidate_count", 8)
        config["candidate_count"] = min(9, max(3, count)) if type(count) is int else 8
        replaced = config.get("migrated_fuzzy", {})
        for kind, prop in PROPERTIES.items():
            properties[prop] = "\n".join(
                self.plugin_dir(p) for p in enabled.values() if p.type == kind and
                not (kind == "algebra" and replaced.get(p.id) == p.path.name))
        properties["nova_fuzzy"] = ",".join(pair for pair in FUZZY_PAIRS if config.get("fuzzy", {}).get(pair))
        properties["nova_phrases_mode"] = "alt" if config.get("phrases_as_alts") else "top"
        properties["nova_aux_scheme"] = config.get("aux", "aux-zrm").removeprefix("aux-")
        properties.update(self.model_properties(config, enabled))
        if properties["nova_hooks"]:
            for directory in ("plugin_data", "plugin_settings"):
                (self.user / directory).mkdir(mode=0o700, exist_ok=True)
        config["properties"] = properties
        theme = config.get("theme", "auto")
        path = self.theme_file(theme, enabled)
        if path is not None and ("\n" in str(path) or "\r" in str(path)):
            raise ValueError("主题路径不能包含换行。")
        config["theme_path"] = str(path) if path else ""
        voices = {p.id: p for p in enabled.values() if p.type == "voice"}
        voice = voices.get(config.get("voice_pack")) or next(iter(voices.values()), None)
        if not voice or (config.get("voice_pack") and voice.id != config["voice_pack"]):
            config["voice_enabled"] = False
        config["voice_pack"] = voice.id if voice else ""
        config["voice_dir"] = self.plugin_dir(voice) if voice else ""
        config["voice_models"] = {p.id: self.plugin_dir(p) for p in enabled.values()
                                  if p.type == "model" and p.id in {"nova-1-large", "nova-1-ultra"}}
        if "nova-1-ultra" not in config["voice_models"]:
            config["voice_ultra"] = False
        with self.sync_fonts(enabled) as generation:
            config["font_set"] = generation
            atomic_text(self.settings, json.dumps(config, ensure_ascii=False, sort_keys=True) + "\n")

    @contextmanager
    def sync_fonts(self, enabled):
        """Publish one immutable set under XDG fonts, without replacing user files."""
        files = [plugin.path / name for plugin in enabled.values() if plugin.type == "font"
                 for name in plugin.manifest["files"] if Path(name).suffix.lower() in novaplugin.FONT_ONLY_EXTS]
        xdg = Path(os.environ.get("XDG_DATA_HOME") or Path.home() / ".local/share")
        profile = hashlib.sha256(os.fsencode(self.user)).hexdigest()[:16]
        link = xdg / "fonts" / f"nova-ime-{profile}"
        sets = self.user / "font-sets"
        previous = link.readlink() if link.is_symlink() else None
        if (previous is not None and (previous.parent != sets or not re.fullmatch("[0-9a-f]{64}", previous.name))
                or previous is None and link.exists()):
            if files:
                raise ValueError(f"字体路径被占用，保留原有文件：{link}")
            yield ""
            return

        def publish(target):
            if target is None:
                link.unlink(missing_ok=True)
                return
            link.parent.mkdir(parents=True, exist_ok=True)
            with tempfile.TemporaryDirectory(dir=link.parent, prefix=".nova-") as directory:
                pending = Path(directory) / "fonts"
                pending.symlink_to(target, target_is_directory=True)
                pending.replace(link)

        target = None
        if files:
            key = hashlib.sha256(b"\0".join(os.fsencode(f) for f in files)).hexdigest()

            def populate(directory):
                for i, font in enumerate(files):
                    (directory / f"{i}-{font.name}").symlink_to(font)

            target = snapshot(sets, key, populate)
        if previous != target:
            publish(target)
        try:
            yield target.name if target else ""
        except Exception:
            if previous != target:
                publish(previous)
            raise

    def has_vulkan(self):
        return (self.shared.resolve().parent / "lib/nova-lm/libnova-vulkan.so").is_file()

    def model_properties(self, config, enabled):
        """The primary model is the one chosen in settings; a reranker is any enabled reranker plugin."""
        properties = dict.fromkeys(MODEL_PROPERTIES, "")
        primary = enabled.get(config.get("model"))
        if primary is not None and primary.type == "model" and model_role(primary) == "primary":
            properties["nova_lm_model"] = self.plugin_dir(primary) + "model.gguf"
            properties["nova_lm_tau"] = str(primary.manifest.get("tau", ""))
            properties["nova_lm_repick_tau"] = str(primary.manifest.get("repick_tau", ""))
        elif config.get("model"):
            config.pop("model")
        reranker = next((p for p in enabled.values() if p.type == "model" and model_role(p) == "reranker"), None)
        if reranker is not None:
            properties["nova_lm_reranker"] = self.plugin_dir(reranker) + "model.gguf"
            properties["nova_lm_reranker_weight"] = str(reranker.manifest.get("reranker_weight", ""))
        return properties

    def select_model(self, pid):
        with self.edit() as config:
            if pid:
                plugin = self.plugins(config).get(pid)
                if (not plugin or plugin.type != "model" or model_role(plugin) != "primary"
                        or not self.enabled(config, plugin)):
                    raise ValueError("整句模型当前不可用。")
                config["model"] = pid
            else:
                config.pop("model", None)

    def theme_file(self, selection, plugins):
        if selection == "custom":
            return self.user / "theme.yaml"
        if selection in THEMES:
            return self.shared / "nova_themes" / f"{selection}.yaml" if selection != "auto" else None
        if selection.startswith("plugin:"):
            plugin = plugins.get(selection.removeprefix("plugin:"))
            if plugin and plugin.type == "theme":
                return plugin.path / "theme.yaml"
        return None

    def edit_theme(self, text):
        with self.edit() as config:
            atomic_text(self.user / "theme.yaml", text)
            config["theme"] = "custom"

    def plugin_settings(self, plugin):
        specs = setting_specs(plugin)
        values = {key: spec["default"] for key, spec in specs.items()}
        path = self.user / "plugin_settings" / f"{plugin.id}.tsv"
        try:
            saved = {}
            for line in path.read_text(encoding="utf-8").splitlines():
                key, sep, value = line.partition("\t")
                if sep:
                    saved[key] = value
            if "boost" in specs and saved.get("priority") == "boost":
                values["boost"] = "true"
            values.update((key, saved[key]) for key in specs if key in saved)
        except FileNotFoundError:
            pass
        return values

    def set_plugin_setting(self, plugin, key, value):
        with self.edit():
            spec = setting_specs(plugin).get(key, {})
            if not spec or any(char in value for char in "\t\r\n"):
                raise ValueError("无效的插件设置。")
            kind = spec["type"]
            if kind == "select":
                valid = value in setting_choices(spec)
            elif kind == "bool":
                valid = value in {"true", "false"}
            else:
                number = novaplugin.parse_finite_num(value)
                valid = number is not None and float(spec["min"]) <= number <= float(spec["max"])
            if not valid:
                raise ValueError("插件设置值超出范围。")
            directory = self.user / "plugin_settings"
            directory.mkdir(mode=0o700, exist_ok=True)
            path = directory / f"{plugin.id}.tsv"
            fields = path.read_text(encoding="utf-8").splitlines() if path.is_file() else []
            fields = [line for line in fields if not line.startswith(f"{key}\t")]
            fields.append(f"{key}\t{value}")
            atomic_text(path, "\n".join(fields) + "\n")

    def aux_statistics(self):
        occurrence, frequency = Counter(), Counter()
        with gzip.open(self.shared / "aux-base.tsv.gz", "rt", encoding="utf-8") as entries:
            for line in entries:
                word, _, weight = line.rstrip("\n").split("\t")
                for char in word.replace("·", ""):
                    occurrence[char] += 1
                    frequency[char] += int(weight)
        return occurrence, frequency

    @staticmethod
    def plugin_dir(plugin):
        path = str(plugin.path.resolve())
        if "\n" in path or "\r" in path:
            raise ValueError("插件路径不能包含换行。")
        return path + "/"

    def import_plugin(self, source, *, expected=None):
        if source.is_file() and source.name.lower().endswith(DICT_SUFFIXES):
            files, text = convert_dictionary(source, novaplugin.load_syllables(self.shared / "nova_quanpin.txt"))
        else:
            text = package_manifest(source)
            if text is None:
                raise ValueError("缺少有效的 manifest.yaml。")
            kind = novaplugin.parse_manifest(text)[0].get("type")
            if isinstance(kind, str) and kind in PACKAGE_LIMITS:
                return self.import_large(source, kind, expected)
            files, text = upgrade_aux_payload(*read_package(source))
        manifest, errors = novaplugin.parse_manifest(text)
        if errors:
            raise ValueError("\n".join(errors))
        if manifest.get("type") not in TYPES:
            raise ValueError("此版本尚未支持该插件类型。")
        if manifest["type"] == "engine":
            raise ValueError("请在「输入方式」选择内置引擎，暂不支持外部输入引擎。")
        manifest, errors, warnings = novaplugin.check(
            files, text, syllables=novaplugin.load_syllables(self.shared / "nova_quanpin.txt"),
            base=self.aux_statistics() if manifest["type"] == "aux" else None)
        if errors:
            raise ValueError("\n".join(errors))
        check_identity(manifest, expected)
        fingerprint = hashlib.sha256(text.encode()).hexdigest()
        pid = manifest["id"]
        with self.edit() as config:
            old = self.plugins(config).get(pid)
            if old and old.type != manifest["type"]:
                raise ValueError("同 ID 插件的类型必须一致。")
            if config.get("aux") == pid and config.get("engine") == CLASSIC:
                raise ValueError("请先切换到其他辅助码，再替换正在使用的插件。")

            def populate(path):
                (path / "manifest.yaml").write_text(text, encoding="utf-8")
                for name, content in files.items():
                    (path / name).write_bytes(content)

            snapshot(self.user / "plugins" / pid, fingerprint, populate)
            config.setdefault("imported", {})[pid] = fingerprint
            config.setdefault("enabled", {})[pid] = self.enabled(config, old) if expected and old else True
        return manifest["name"], warnings

    def import_large(self, source, kind, expected):
        staging = self.user / "plugins"
        staging.mkdir(parents=True, exist_ok=True)
        with tempfile.TemporaryDirectory(dir=staging, prefix=".import-") as work:
            payload = Path(work) / "payload"
            text, names = unpack(source, payload, PACKAGE_LIMITS[kind])
            with ExitStack() as stack:
                files = {}
                for name in names:
                    stream = stack.enter_context((payload / name).open("rb"))
                    size = os.fstat(stream.fileno()).st_size
                    if size > MAX_BYTES:
                        files[name] = stack.enter_context(mmap.mmap(stream.fileno(), 0, access=mmap.ACCESS_READ))
                    else:
                        files[name] = stream.read()
                manifest, errors, warnings = novaplugin.check(files, text)
            if errors:
                raise ValueError("\n".join(errors))
            check_identity(manifest, expected)
            if manifest.get("type") != kind:
                raise ValueError("插件类型和清单不一致。")
            fingerprint = hashlib.sha256(text.encode()).hexdigest()
            pid = manifest["id"]
            with self.edit() as config:
                old = self.plugins(config).get(pid)
                if old and old.type != kind:
                    raise ValueError("同 ID 插件的类型必须一致。")

                def populate(path):
                    (path / "manifest.yaml").write_text(text, encoding="utf-8")
                    for name in names:
                        os.replace(payload / name, path / name)

                snapshot(self.user / "plugins" / pid, fingerprint, populate)
                config.setdefault("imported", {})[pid] = fingerprint
                config.setdefault("enabled", {})[pid] = self.enabled(config, old) if expected and old else True
        return manifest["name"], warnings

    def upgrade(self, previous_shared=None):
        with self.edit() as config:
            # Older installers didn't create settings.json until the first edit.
            if (not self.settings.exists() and previous_shared is not None and
                    (previous_shared / "nova.schema.yaml").is_file() and
                    not (previous_shared / "nova_aux/phonoshape.idx").is_file()):
                config["engine"] = CLASSIC
            plugins = self.plugins(config)
            sources = {pid: plugin.path for pid, plugin in plugins.items()
                       if plugin.imported and plugin.type == "aux" and (plugin.path / "aux.tsv").is_file()}
            if previous_shared is not None:
                # Keep plugins the user already selected when they leave the bundled set.
                active = {pid for pid, enabled in config.get("enabled", {}).items() if enabled}
                active.update((config.get("layout"), config.get("aux")))
                theme = config.get("theme", "")
                if theme.startswith("plugin:"):
                    active.add(theme.removeprefix("plugin:"))
                for pid in active:
                    if (not isinstance(pid, str) or not novaplugin.ID_RE.fullmatch(pid) or
                            pid in plugins or pid in config.get("imported", {})):
                        continue
                    path = previous_shared / "plugins" / pid
                    if (path / "manifest.yaml").is_file():
                        sources[pid] = path

            for pid, source in sorted(sources.items()):
                files, before = read_package(source)
                if pid == "wubi86" and pid not in plugins:
                    before = re.sub(r"(?m)^name: 极点五笔 86$", "name: 五笔 86", before)
                files, updated = upgrade_aux_payload(files, before)
                manifest, errors, _ = novaplugin.check(files, updated)
                if errors or manifest.get("id") != pid:
                    raise ValueError(f"{pid}：{', '.join(errors) or '插件 ID 不匹配'}")
                fingerprint = hashlib.sha256(updated.encode()).hexdigest()

                def populate(path):
                    (path / "manifest.yaml").write_text(updated, encoding="utf-8")
                    for name, content in files.items():
                        (path / name).write_bytes(content)

                snapshot(self.user / "plugins" / pid, fingerprint, populate)
                config.setdefault("imported", {})[pid] = fingerprint

            if "migrated_fuzzy" not in config:
                # Keep the old files and enable state for a downgrade. Track the
                # exact version so a later update with custom rules still loads.
                replaced = config["migrated_fuzzy"] = {}
                for plugin in plugins.values():
                    if plugin.type != "algebra" or not self.enabled(config, plugin):
                        continue
                    pairs = builtin_fuzzy_pairs(plugin.path)
                    if pairs:
                        replaced[plugin.id] = plugin.path.name
                        for pair in pairs:
                            config.setdefault("fuzzy", {}).setdefault(pair, True)
            for key in ("sp_abbrev", "last_alts", "quanpin_partial"):
                config.get("options", {}).pop(key, None)
            config.pop("overview", None)
            self.sync_aux(config)

    def change_plugin(self, pid, enabled=None):
        with self.edit() as config:
            plugin = self.plugins(config)[pid]
            if plugin.type == "engine":
                if not enabled:
                    raise ValueError("请启用另一个内置引擎。")
                config["engine"] = pid
                self.sync_aux(config)
                return
            active = {config.get("layout"), config.get("aux"), config.get("model"),
                      config.get("theme", "").removeprefix("plugin:")}
            if enabled is not True and pid in active:
                raise ValueError("请先切换正在使用的插件。")
            overrides = config.setdefault("enabled", {})
            if enabled is None:
                if not plugin.imported:
                    raise ValueError("内置插件无法删除。")
                config["imported"].pop(pid)
                config.get("migrated_fuzzy", {}).pop(pid, None)
                overrides.pop(pid, None)
            else:
                overrides[pid] = enabled
        if enabled is None:
            self.clean_removed_plugin(pid)

    def clean_removed_plugin(self, pid):
        with (self.user / "settings.lock").open("a") as lock:
            fcntl.flock(lock, fcntl.LOCK_EX)
            if pid not in self.read().get("imported", {}):
                shutil.rmtree(self.user / "plugins" / pid)

    def select_aux(self, pid):
        with self.edit() as config:
            if pid != "aux-zrm":
                plugin = self.plugins(config).get(pid)
                if not plugin or plugin.type != "aux" or not self.enabled(config, plugin):
                    raise ValueError("辅助码插件当前不可用。")
            config["aux"] = pid
            self.sync_aux(config)

    def sync_aux(self, config):
        # 2.0 reads codes.tsv directly. Classic dictionaries are cached by
        # release and code table, so returning to 1.0 reuses only a matching build.
        config.pop("aux_build", None)
        if config.get("engine") != CLASSIC:
            return
        plugin = self.plugins(config).get(config.get("aux"))
        if (plugin and plugin.type == "aux" and self.enabled(config, plugin)
                and (plugin.id != "aux-zrm" or plugin.imported) and (plugin.path / "codes.tsv").is_file()):
            config["aux_build"] = str(self.compile_aux(plugin))

    def compile_aux(self, plugin):
        # Read the same condensed no-aux entries used to build the stock lexicon.
        shared = self.shared.resolve(strict=True)
        source = shared / "aux-base.tsv.gz"
        aux = (plugin.path / "codes.tsv").read_bytes()
        key = hashlib.sha256(os.fsencode(shared) + b"\0" + aux).hexdigest()

        def populate(output):
            codes = {}
            for line in aux.decode("utf-8-sig").splitlines():
                if line and not line.startswith("#"):
                    char, values = line.split("\t")
                    codes[char] = values.split(",")
            with tempfile.TemporaryDirectory(dir=output.parent, prefix=".compile-") as tmp:
                work = Path(tmp)
                for path in shared.iterdir():
                    if path.name not in {"build", source.name}:
                        (work / path.name).symlink_to(path)
                header = '---\nname: {}\nversion: "wx"\nsort: by_weight\nuse_preset_vocabulary: false\n'
                with (work / "nova_wx.dict.yaml").open("w", encoding="utf-8") as main, \
                     (work / "nova_wx_jp.dict.yaml").open("w", encoding="utf-8") as short, \
                     gzip.open(source, "rt", encoding="utf-8") as entries:
                    main.write(header.format("nova_wx") + "import_tables: [nova_wx_jp]\n...\n")
                    short.write(header.format("nova_wx_jp") + "...\n")
                    for line in entries:
                        word, raw, count = line.rstrip("\n").split("\t")
                        syllables = raw.split()
                        abbrev = " ".join(s + "~" for s in syllables)
                        short.write(f"{word}\t{abbrev}\t{count}\n")
                        alternatives = [
                            [f"{sp};{a}" for a in codes.get(ch, [])] or [sp]
                            for ch, sp in zip(word, syllables)
                        ] if len(word) == len(syllables) else [[sp] for sp in syllables]
                        for sequence in itertools.islice(itertools.product(*alternatives), 4):
                            main.write(f"{word}\t{' '.join(sequence)}\t{count}\n")
                subprocess.run([str(self.deploy), str(work)], check=True, timeout=300)
                for path in (work / "build").iterdir():
                    shutil.move(path, output / path.name)

        return snapshot(self.user / "aux-builds", key, populate)
