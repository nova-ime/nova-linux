"""Import Nova/Rime phrases without replacing local priorities or comments."""

import fcntl
from pathlib import Path
import re

from store import atomic_text

LIMIT = 10 * 1024 * 1024
CODE = re.compile(r"[a-z]+")
PRIORITY = re.compile(r"(?:alt|top|low|high|[-+]?\d+(?:\.\d+)?)", re.I)


def read_source(path):
    with Path(path).open("rb") as stream:
        data = stream.read(LIMIT + 1)
    if len(data) > LIMIT:
        raise ValueError("短语文件不能超过 10 MiB。")
    try:
        if data.startswith((b"\xff\xfe", b"\xfe\xff")):
            return data.decode("utf-16")
        return data.decode("utf-8-sig")
    except UnicodeDecodeError:
        return data.decode("gb18030")


def parse_entry(line):
    if "\t" in line:
        fields = [s.strip() for s in line.split("\t")]
        text, code = fields[:2]
        if not CODE.fullmatch(code.lower()):
            text, code = code, text
        priority = fields[2] if len(fields) > 2 and PRIORITY.fullmatch(fields[2]) else ""
    else:
        key, delimiter, text = line.partition("=")
        match = re.fullmatch(r"([a-z]+)(?:\s*,\s*[0-9]+)?", key.strip().lower())
        if not delimiter or not match:
            return None
        code, text, priority = match[1], text.strip(), ""
    if not CODE.fullmatch(code.lower()) or not text or text.startswith("#") or "\0" in text:
        return None
    return text, code.lower(), priority.lower()


def merge(existing, incoming):
    seen = set()
    for line in existing.lstrip("\ufeff").splitlines():
        fields = line.split("\t")
        if len(fields) >= 2 and not line.startswith("#"):
            seen.add(tuple(fields[:2]))
    added, duplicates, invalid = [], 0, 0
    for raw in incoming.lstrip("\ufeff").splitlines():
        if not raw.strip() or raw.lstrip().startswith(("#", ";")):
            continue
        entry = parse_entry(raw)
        if not entry:
            invalid += 1
        elif entry[:2] in seen:
            duplicates += 1
        else:
            seen.add(entry[:2])
            added.append("\t".join(entry).rstrip("\t"))
    if not added and not duplicates:
        raise ValueError("未找到有效条目。支持「文字 Tab 编码」「编码 Tab 文字」或「编码=文字」。")
    text = existing
    if added:
        if text and not text.endswith("\n"):
            text += "\n"
        text += "\n".join(added) + "\n"
    return text, f"新增 {len(added)} 条，重复 {duplicates} 条，跳过无效行 {invalid} 条。"


def read_current(path):
    try:
        return path.read_text(encoding="utf-8")
    except FileNotFoundError:
        return ""


def save(path, original, edited):
    if edited == original:
        return
    if len(edited.encode()) > LIMIT or "\0" in edited:
        raise ValueError("文件应为不超过 10 MiB 的纯文本。")
    path.parent.mkdir(parents=True, exist_ok=True)
    with path.with_suffix(".lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        if read_current(path) != original:
            raise ValueError("文件已在别处修改。请复制当前编辑内容，重新打开后再合并。")
        atomic_text(path, edited)
