"""Build the character parts database ``Content/parts.sqlite``.

Run from ``tools/``::

    uv run python -m hanzi_tools.parts

The database holds two tables, keyed by spelling rather than by content.sqlite row ids:

``char_part(char TEXT, position INTEGER, part TEXT, meaning TEXT, PRIMARY KEY(char, position))``
    The component leaves of each character in reading order. The leaves come from the
    IDS decomposition of Make Me a Hanzi ``dictionary.txt``: the IDS operators are removed
    and unknown parts (``？``) are dropped. A pictographic entry with no known leaf is a
    basic component. Otherwise, if the decomposition is missing, contains an unknown part,
    or has fewer than two leaves, try CJKVI IDS (based on CHISE IDS). A CJKVI decomposition
    is used only when every part is a Han character, CJK radical or CJK stroke and none is
    unknown (an entity reference or circled number).
    The meaning of a part is its Make Me a Hanzi definition, else its Unihan kDefinition,
    else, for a CJK or Kangxi radical, its Unicode name (``⺍`` CJK RADICAL SMALL TWO gives
    ``small``), else ``stroke`` for a CJK stroke, else ``component``. It is never empty.

    A character without at least two usable leaves is stored as a basic component.
    It gets one row whose part is the character itself and whose meaning is its
    etymology type and hint, for example
    ``pictograph: A cover``, ``ideograph: Represents heaven...``, or ``basic component``
    when Make Me a Hanzi gives no etymology.

``char_def(char TEXT PRIMARY KEY, meaning TEXT)``
    The character's own definition: Make Me a Hanzi, else Unihan kDefinition, else empty.

The database covers every character of the deck and every Han character in the word
table, the example words and the example sentences of ``Content/content.sqlite``, which
this module reads but never writes.

Licences: Make Me a Hanzi ``dictionary.txt`` is LGPL-3.0-or-later and the CJKVI IDS
``ids.txt`` follows the CHISE IDS terms (GPL-2.0). Both are pinned in ``Content/sources/``
(``makemeahanzi.json`` and ``cjkvi-ids.json``), checked against their SHA-256 on download,
and credited in Settings > Attributions. Unihan is pinned in ``config.SOURCES``.
"""

from __future__ import annotations

import argparse
import json
import re
import sqlite3
import sys
import unicodedata
import zipfile
from collections.abc import Iterable, Mapping, Sequence
from contextlib import closing
from dataclasses import dataclass
from pathlib import Path

from . import config, rank, sources

DATABASE = config.CONTENT / "parts.sqlite"
SOURCE_RECORDS = {"makemeahanzi": "makemeahanzi.json", "cjkvi_ids": "cjkvi-ids.json"}
UNKNOWN = "？"
ETYMOLOGY_LABELS = {
    "pictographic": "pictograph",
    "ideographic": "ideograph",
    "pictophonetic": "pictophonetic",
}
BASIC_COMPONENT = "basic component"
STROKE = "stroke"
COMPONENT = "component"
# Unicode radical names, without the script prefix, the simplified-form tag and the variant number.
_RADICAL_NAME = re.compile(
    r"(?:CJK|KANGXI) RADICAL (?:[CJ]-SIMPLIFIED )?(.+?)(?: (?:ONE|TWO|THREE|FOUR))?"
)
# CJKVI IDS marks components without a code point with entity references or circled numbers.
_IDS_ENTITY = re.compile(r"&[^;]+;")
_IDS_TAGS = re.compile(r"\[([^\]]*)\]$")

SCHEMA = """
PRAGMA user_version = 1;

CREATE TABLE char_part (
    char TEXT NOT NULL,
    position INTEGER NOT NULL CHECK (position >= 0),
    part TEXT NOT NULL,
    meaning TEXT NOT NULL,
    PRIMARY KEY (char, position)
);

CREATE TABLE char_def (
    char TEXT NOT NULL PRIMARY KEY,
    meaning TEXT NOT NULL
);
"""


@dataclass(frozen=True)
class Entry:
    """One Make Me a Hanzi dictionary record."""

    character: str
    definition: str
    decomposition: str
    etymology_type: str
    etymology_hint: str


def is_ids_operator(char: str) -> bool:
    """Return whether ``char`` is an Ideographic Description Character."""
    return 0x2FF0 <= ord(char) <= 0x2FFF or char == "㇯"


def is_han(char: str) -> bool:
    """Return whether ``char`` is a CJK unified or compatibility ideograph."""
    name = unicodedata.name(char, "")
    return name.startswith(("CJK UNIFIED IDEOGRAPH", "CJK COMPATIBILITY IDEOGRAPH"))


def leaves(decomposition: str) -> list[str]:
    """Return the component leaves of an IDS string in reading order.

    IDS operators are removed and unknown parts (``？``) are dropped.
    """
    return [
        char for char in decomposition
        if not is_ids_operator(char) and char != UNKNOWN and not char.isspace()
    ]


def is_component(char: str) -> bool:
    """Return whether ``char`` is a Han character, a CJK radical or a CJK stroke."""
    name = unicodedata.name(char, "")
    return is_han(char) or name.startswith(("CJK RADICAL", "KANGXI RADICAL", "CJK STROKE"))


def is_complete_ids(decomposition: str) -> bool:
    """Return whether every part of an IDS string is a known Han component.

    A CJKVI decomposition is only used when it has no unknown part, so a fallback never
    stores a breakdown with components silently dropped.
    """
    return UNKNOWN not in decomposition and all(
        is_component(char) for char in decomposition
        if not is_ids_operator(char) and not char.isspace()
    )


def parse_dictionary(lines: Iterable[str]) -> dict[str, Entry]:
    """Parse Make Me a Hanzi ``dictionary.txt`` (one JSON object per line)."""
    entries: dict[str, Entry] = {}
    for line in lines:
        if not line.strip():
            continue
        record = json.loads(line)
        etymology = record.get("etymology") or {}
        entry = Entry(
            character=record["character"],
            definition=(record.get("definition") or "").strip(),
            decomposition=record.get("decomposition") or "",
            etymology_type=(etymology.get("type") or "").strip(),
            etymology_hint=" ".join((etymology.get("hint") or "").split()),
        )
        entries[entry.character] = entry
    return entries


def parse_ids(lines: Iterable[str]) -> dict[str, str]:
    """Parse CJKVI ``ids.txt`` into one IDS string per character.

    The first decomposition tagged for mainland China (G) is preferred, else the first one.
    Region tags and components without a code point are removed.
    """
    decompositions: dict[str, str] = {}
    for line in lines:
        if not line.startswith("U+"):
            continue
        fields = line.rstrip("\n").split("\t")
        if len(fields) < 3:
            continue
        candidates = fields[2:]
        chosen = next(
            (ids for ids in candidates if (tags := _IDS_TAGS.search(ids)) and "G" in tags.group(1)),
            candidates[0],
        )
        ids = _IDS_TAGS.sub("", chosen)
        ids = _IDS_ENTITY.sub(UNKNOWN, ids)
        ids = "".join(UNKNOWN if 0x2460 <= ord(char) <= 0x24FF else char for char in ids)
        decompositions[fields[1]] = ids
    return decompositions


def load_unihan_definitions(path: Path) -> dict[str, str]:
    """Load Unihan kDefinition values from a Unihan archive or text extract."""
    if zipfile.is_zipfile(path):
        with zipfile.ZipFile(path) as archive:
            text = archive.read(rank.UNIHAN_READINGS_MEMBER).decode("utf-8")
    else:
        text = path.read_text(encoding="utf-8")
    definitions: dict[str, str] = {}
    for line in text.splitlines():
        if line.startswith("U+"):
            codepoint, field, value = line.split("\t", 2)
            if field == "kDefinition":
                definitions[chr(int(codepoint[2:], 16))] = value.strip()
    return definitions


def definition(char: str, dictionary: Mapping[str, Entry], unihan: Mapping[str, str]) -> str:
    """Return the Make Me a Hanzi definition, else the Unihan kDefinition, else empty."""
    entry = dictionary.get(char)
    if entry is not None and entry.definition:
        return entry.definition
    return unihan.get(char, "")


def part_meaning(part: str, dictionary: Mapping[str, Entry], unihan: Mapping[str, str]) -> str:
    """Return the meaning shown for a part, never empty.

    The definition comes first. A radical without one falls back to its Unicode name,
    a stroke to ``stroke`` and any other part to ``component``.
    """
    if meaning := definition(part, dictionary, unihan):
        return meaning
    name = unicodedata.name(part, "")
    if radical := _RADICAL_NAME.fullmatch(name):
        return radical.group(1).lower()
    return STROKE if name.startswith("CJK STROKE") else COMPONENT


def basic_meaning(entry: Entry | None) -> str:
    """Describe a basic component by its etymology type and hint."""
    if entry is None or entry.etymology_type not in ETYMOLOGY_LABELS:
        return BASIC_COMPONENT
    label = ETYMOLOGY_LABELS[entry.etymology_type]
    return f"{label}: {entry.etymology_hint}" if entry.etymology_hint else label


def character_parts(
    char: str,
    dictionary: Mapping[str, Entry],
    ids: Mapping[str, str],
    unihan: Mapping[str, str],
) -> list[tuple[str, str]]:
    """Return ``(part, meaning)`` rows for one character, never empty."""
    entry = dictionary.get(char)
    decomposition = entry.decomposition if entry is not None else ""
    parts = leaves(decomposition)
    if entry is not None and entry.etymology_type == "pictographic" and not parts:
        return [(char, basic_meaning(entry))]
    if UNKNOWN in decomposition or len(parts) < 2:
        fallback = ids.get(char, "")
        parts = leaves(fallback) if is_complete_ids(fallback) else []
    if len(parts) < 2:
        return [(char, basic_meaning(entry))]
    return [(part, part_meaning(part, dictionary, unihan)) for part in parts]


def required_characters(content_db: Path) -> list[str]:
    """Return the deck characters and every Han character of the words, example words and sentences."""
    with closing(sqlite3.connect(f"file:{content_db}?mode=ro", uri=True)) as connection:
        deck = [row[0] for row in connection.execute("SELECT char FROM character ORDER BY rank")]
        texts = [
            row[0]
            for query in (
                "SELECT word FROM word",
                "SELECT word FROM example_word",
                "SELECT hanzi FROM sentence",
            )
            for row in connection.execute(query)
        ]
    seen = set(deck)
    extra = sorted({char for text in texts for char in text if is_han(char)} - seen)
    return deck + extra


def write_database(
    path: Path,
    characters: Sequence[str],
    dictionary: Mapping[str, Entry],
    ids: Mapping[str, str],
    unihan: Mapping[str, str],
) -> None:
    """Write ``char_part`` and ``char_def`` rows for ``characters`` into a fresh database."""
    path.unlink(missing_ok=True)
    with closing(sqlite3.connect(path)) as connection:
        connection.executescript(SCHEMA)
        for char in sorted(set(characters)):
            connection.executemany(
                "INSERT INTO char_part (char, position, part, meaning) VALUES (?, ?, ?, ?)",
                [
                    (char, position, part, meaning)
                    for position, (part, meaning) in enumerate(
                        character_parts(char, dictionary, ids, unihan)
                    )
                ],
            )
            connection.execute(
                "INSERT INTO char_def (char, meaning) VALUES (?, ?)",
                (char, definition(char, dictionary, unihan)),
            )
        connection.commit()
        connection.execute("VACUUM")


def source_spec(name: str) -> config.SourceSpec:
    """Return the download pin recorded in ``Content/sources/`` for a parts source."""
    record = json.loads((config.CONTENT_SOURCES / SOURCE_RECORDS[name]).read_text(encoding="utf-8"))
    return config.SourceSpec(
        name=name,
        url=record["url"],
        filename=record["filename"],
        sha256=record["sha256"],
        encoding="utf-8",
    )


def fetch(name: str) -> Path:
    """Download a parts source once into the tools cache and verify its pinned SHA-256."""
    return sources.fetch(name, sources={name: source_spec(name)})


def build(content_db: Path = config.CONTENT_DB, output: Path = DATABASE) -> dict[str, int]:
    """Build the parts database from the pinned sources and return summary counts."""
    with fetch("makemeahanzi").open(encoding="utf-8") as handle:
        dictionary = parse_dictionary(handle)
    with fetch("cjkvi_ids").open(encoding="utf-8") as handle:
        ids = parse_ids(handle)
    unihan = load_unihan_definitions(sources.fetch("unihan"))
    characters = required_characters(content_db)
    write_database(output, characters, dictionary, ids, unihan)

    with closing(sqlite3.connect(f"file:{content_db}?mode=ro", uri=True)) as connection:
        deck_size = connection.execute("SELECT count(*) FROM character").fetchone()[0]
    rows = [character_parts(char, dictionary, ids, unihan) for char in characters]
    return {
        "characters": len(characters),
        "deck": deck_size,
        "off_deck": len(characters) - deck_size,
        "basic_components": sum(len(parts) == 1 and parts[0][0] == char for char, parts in zip(characters, rows)),
        "part_rows": sum(len(parts) for parts in rows),
        "parts_without_meaning": sum(not meaning for parts in rows for _, meaning in parts),
    }


def main(argv: Sequence[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        prog="python -m hanzi_tools.parts",
        description="Build Content/parts.sqlite from Make Me a Hanzi and CJKVI IDS.",
    )
    parser.add_argument("--content", type=Path, default=config.CONTENT_DB)
    parser.add_argument("--output", type=Path, default=DATABASE)
    args = parser.parse_args(argv)
    for key, value in build(args.content, args.output).items():
        print(f"{key}: {value}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
