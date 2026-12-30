"""Build one seekable, layout-independent index from the same base as NovaAux."""

import argparse
import collections
import itertools
import pathlib
import re
import xml.etree.ElementTree as ET


def display_names(root):
    """Only shipped metadata, never documents, evaluation examples or user input."""
    # Linux has no macOS installer XML. Use its product title for the same readings.
    xml = root / "package/nova/distribution.xml"
    title = (ET.parse(xml).findtext("title") or "") if xml.exists() else "Nova 星语输入法"
    labels = [title]
    for mf in sorted((root / "plugins").glob("*/manifest.yaml")):
        match = re.search(r"^name:[ \t]*(.+)$", mf.read_text(encoding="utf8"), re.MULTILINE)
        if match:
            labels.append(match[1].strip().strip("\"'"))
    return {
        part
        for label in labels
        for part in label.split()
        if re.fullmatch(r"[\u3400-\u9fff]{3,8}", part)
    }


def reading(label, readings):
    """Prefer the fewest attested words, then the most frequent readings."""
    best = {0: (0, 0, b"")}
    for end in range(1, len(label) + 1):
        options = []
        for start, (steps, cost, prefix) in best.items():
            hit = readings.get(label[start:end].encode())
            if hit:
                weight, code = hit
                options.append((steps + 1, cost - weight, prefix + code))
        if options:
            best[end] = min(options)
    if len(label) in best:
        return best[len(label)][2]


def build(source, target, metadata=None):
    names = display_names(metadata) if metadata else set()
    needed = {
        name[i:j].encode()
        for name in names
        for i in range(len(name))
        for j in range(i + 1, len(name) + 1)
    }
    readings = {}
    groups = collections.defaultdict(list)
    with source.open("rb") as rows:
        for row in rows:
            word, code, weight = row.rstrip(b"\r\n").split(b"\t")
            if len(code) > 16 or len(word.decode()) * 2 != len(code):
                continue
            n = re.match(rb"[0-9]+", weight)
            weight = int(n[0]) if n else 0
            if word in needed and weight > readings.get(word, (-1,))[0]:
                readings[word] = weight, code
            groups[code[:4]].append((code, word, weight))
    with (target / "phonoshape.names").open("wb") as out:
        for name in sorted(names):
            code = reading(name, readings)
            if code:
                out.write(code + b"\t" + name.encode() + b"\n")
    with (target / "phonoshape.lex").open("wb") as data, (target / "phonoshape.idx").open(
        "wb"
    ) as offsets:
        for key in sorted(groups):
            start = data.tell()
            entries = sorted(groups[key], key=lambda x: (x[0], -x[2]))
            for code, words in itertools.groupby(entries, lambda x: x[0]):
                data.write(
                    code
                    + b"\t"
                    + b"\t".join(w + b":" + str(f).encode() for _, w, f in words)
                    + b"\n"
                )
            offsets.write(b"%s\t%d\t%d\n" % (key, start, data.tell() - start))


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("source", type=pathlib.Path)
    parser.add_argument("target", type=pathlib.Path)
    parser.add_argument("--metadata", type=pathlib.Path)
    args = parser.parse_args()
    build(args.source, args.target, args.metadata)
