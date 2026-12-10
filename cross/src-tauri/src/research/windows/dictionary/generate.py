"""Build a UTF-8 term index from WikDict en-zh StarDict and CC-CEDICT inputs."""
import argparse
from collections import defaultdict
import gzip
from html.parser import HTMLParser
import json
from pathlib import Path
import re
from struct import unpack_from
from zipfile import ZipFile


class TextEntry(HTMLParser):
    def __init__(self):
        super().__init__(convert_charrefs=True)
        self.pieces = []

    def handle_starttag(self, tag, attrs):
        if tag in {"br", "div", "li", "p"}:
            self.pieces.append("\n")

    def handle_endtag(self, tag):
        if tag in {"div", "li", "p"}:
            self.pieces.append("\n")

    def handle_data(self, data):
        self.pieces.append(data)

    def text(self):
        lines = (" ".join(line.split()) for line in "".join(self.pieces).splitlines())
        return "\n".join(line for line in lines if line)


def wikdict(path):
    with ZipFile(path) as source:
        index = source.read("wikdict-en-zh/stardict.idx")
        data = source.read("wikdict-en-zh/stardict.dict")
    start = 0
    while start < len(index):
        end = index.index(b"\0", start)
        word = index[start:end].decode()
        offset, length = unpack_from(">II", index, end + 1)
        parser = TextEntry()
        parser.feed(data[offset : offset + length].decode())
        yield " ".join(word.split()).lower(), parser.text()
        start = end + 9


def cedict(path):
    with gzip.open(path, "rt", encoding="utf-8-sig") as source:
        for line in source:
            line = line.rstrip()
            if not line or line.startswith("#"):
                continue
            match = re.fullmatch(r"(\S+) (\S+) \[(.*?)\] /(.+)/", line)
            if not match:
                raise ValueError(f"unexpected CC-CEDICT record: {line!r}")
            traditional, simplified, pinyin, text = match.groups()
            text = pinyin + "\n" + "; ".join(text.split("/"))
            for word in sorted({traditional, simplified}):
                yield word.lower(), text


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("wikdict", type=Path)
    parser.add_argument("cedict", type=Path)
    parser.add_argument("output", type=Path)
    args = parser.parse_args()

    sources = {}
    rows = defaultdict(dict)
    for kind, entries in [("c", cedict(args.cedict)), ("w", wikdict(args.wikdict))]:
        for word, value in entries:
            if word and value:
                if sources.get(word) != kind:
                    rows[word].clear()
                    sources[word] = kind
                rows[word][value] = None

    records = "\n".join(f"{word}\t{sources[word]}{json.dumps(chr(10).join(rows[word]), ensure_ascii=False)}" for word in sorted(rows)) + "\n"
    args.output.write_bytes(gzip.compress(records.encode(), compresslevel=9, mtime=0))
    print(f"{len(rows)} keys; {len(records.encode())} decoded bytes; {args.output.stat().st_size} compressed bytes")


if __name__ == "__main__":
    main()
