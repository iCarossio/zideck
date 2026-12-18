"""Add jieba parts of speech to the existing Content/parts.sqlite."""

from __future__ import annotations

import argparse
import json
import sqlite3
from collections.abc import Iterable, Sequence
from contextlib import closing
from pathlib import Path

from . import config, parts, sources

# English labels for jieba tag families. A tag takes the label of its longest
# listed prefix, so sub-tags such as vn, uj or the proper-noun tags nr, nrt,
# nrfg, ns, nt and nz follow their family, and the entries below the family
# letter override it. Non-lexical and English tags (x, eng) are omitted.
LABELS = {
    "n": "noun",
    "v": "verb",
    "a": "adjective",
    "ad": "adverb",
    "b": "adjective",
    "z": "adjective",
    "d": "adverb",
    "r": "pronoun",
    "m": "numeral",
    "mq": "numeral and measure word",
    "q": "measure word",
    "p": "preposition",
    "c": "conjunction",
    "u": "particle",
    "y": "particle",
    "e": "interjection",
    "t": "time word",
    "f": "locative",
    "s": "place word",
    "i": "idiom",
    "l": "idiom",
    "j": "abbreviation",
    "o": "onomatopoeia",
    "h": "affix",
    "k": "affix",
    "g": "component",
}


def label(tag: str) -> str | None:
    """Return the English label of the longest listed prefix of a jieba tag."""
    if tag in {"x", "eng"}:
        return None
    for end in range(len(tag), 0, -1):
        if tag[:end] in LABELS:
            return LABELS[tag[:end]]
    return None


def parse_dictionary(lines: Iterable[str]) -> dict[str, tuple[int, str]]:
    """Keep the highest-frequency entry per spelling, preferring the first entry on ties."""
    entries: dict[str, tuple[int, str]] = {}
    for line in lines:
        if not line.strip():
            continue
        text, frequency, tag = line.split()
        count = int(frequency)
        if text not in entries or count > entries[text][0]:
            entries[text] = (count, tag)
    return entries


def tag_for(text: str, entries: dict[str, tuple[int, str]]) -> str | None:
    """Return the label of the jieba entry for the whole spelling, if any."""
    entry = entries.get(text)
    return label(entry[1]) if entry is not None else None


def fetch_dictionary() -> Path:
    record = json.loads((config.CONTENT_SOURCES / "jieba.json").read_text(encoding="utf-8"))
    spec = config.SourceSpec(
        name="jieba", url=record["url"], filename=record["filename"], sha256=record["sha256"]
    )
    return sources.fetch(spec.name, sources={spec.name: spec})


def build(content_db: Path = config.CONTENT_DB, parts_db: Path = parts.DATABASE) -> tuple[int, int]:
    """Replace the POS rows and return the tagged and total word-card counts."""
    with fetch_dictionary().open(encoding="utf-8") as dictionary:
        entries = parse_dictionary(dictionary)
    with (
        closing(sqlite3.connect(f"{content_db.resolve().as_uri()}?mode=ro", uri=True)) as content,
        closing(sqlite3.connect(f"{parts_db.resolve().as_uri()}?mode=rw", uri=True)) as database,
    ):
        cards = {text for text, in content.execute("SELECT word FROM word WHERE is_card = 1")}
        examples = {text for text, in content.execute("SELECT DISTINCT word FROM example_word")}
        with database:
            database.execute("BEGIN IMMEDIATE")
            characters = {text for text, in database.execute("SELECT char FROM char_def")}
            labels = {
                text: tag
                for text in cards | examples | characters
                if (tag := tag_for(text, entries)) is not None
            }
            database.execute("CREATE TABLE IF NOT EXISTS pos (text TEXT PRIMARY KEY, tag TEXT)")
            database.execute("DELETE FROM pos")
            database.executemany(
                "INSERT INTO pos (text, tag) VALUES (?, ?)",
                sorted(labels.items()),
            )
    return len(cards & labels.keys()), len(cards)


def main(argv: Sequence[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--content", type=Path, default=config.CONTENT_DB)
    parser.add_argument("--parts", type=Path, default=parts.DATABASE)
    args = parser.parse_args(argv)
    covered, total = build(args.content, args.parts)
    coverage = covered / total if total else 0
    print(f"word card POS coverage: {covered}/{total} ({coverage:.2%})")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
