"""Build the bundled SQLite database and translation input files."""

from __future__ import annotations

import argparse
import csv
import json
import sqlite3
from collections import defaultdict
from collections.abc import Mapping, Sequence
from contextlib import closing
from datetime import UTC, date, datetime
from pathlib import Path
from tempfile import TemporaryDirectory

from . import cedict, config, readings, sources, variants

SCHEMA = Path(__file__).with_name("schema.sql")
VARIETIES = ("erhua", "full_tone", "taiwan", "southern")


def _insert_card(
    db: sqlite3.Connection,
    kind: str,
    item_id: int,
    item: str,
    standards: Sequence[tuple[cedict.Pinyin, str]],
    glosses: Sequence[str],
    alternatives: Sequence[variants.Variant],
) -> None:
    pronunciations = [
        ("standard", position, pinyin, source,
         f"syl/{pinyin[0]}" if kind == "character" else f"word/{item}")
        for position, (pinyin, source) in enumerate(standards)
    ]
    standard_pinyin = {pinyin for pinyin, _ in standards}
    for variety in VARIETIES:
        options = (
            row for row in alternatives
            if row.variety == variety and row.pinyin not in standard_pinyin
        )
        for position, row in enumerate(options):
            if kind == "character" and len(row.pinyin) == 1:
                audio_key = f"syl/{row.pinyin[0]}"
            else:
                audio_key = f"var/{variety}/{item}"
                if position:
                    audio_key += "/" + "-".join(row.pinyin)
            pronunciations.append((variety, position, row.pinyin, row.source, audio_key))

    for variety, position, pinyin, source, audio_key in pronunciations:
        numbered = " ".join(pinyin)
        db.execute(
            "INSERT INTO pronunciation VALUES (?, ?, ?, ?, ?, ?, ?, ?)",
            (kind, item_id, variety, position, numbered, cedict.marks(numbered), audio_key, source),
        )
    db.executemany(
        "INSERT INTO gloss VALUES (?, ?, 'en', ?, ?, ?)",
        (
            (kind, item_id, gloss, "primary" if position == 0 else "synonym", position)
            for position, gloss in enumerate(glosses)
        ),
    )


def _export_items(db: sqlite3.Connection, output_dir: Path) -> None:
    standard = defaultdict(list)
    for kind, item_id, pinyin in db.execute(
        "SELECT item_kind, item_id, pinyin_marks FROM pronunciation "
        "WHERE variety = 'standard' ORDER BY item_kind, item_id, position"
    ):
        standard[kind, item_id].append(pinyin)

    english = defaultdict(list)
    for kind, item_id, gloss in db.execute(
        "SELECT item_kind, item_id, text FROM gloss "
        "WHERE lang = 'en' ORDER BY item_kind, item_id, position"
    ):
        english[kind, item_id].append(gloss)

    output_dir.mkdir(parents=True, exist_ok=True)
    for name, query in (
        ("chars.tsv", "SELECT rank, char, 'character', id FROM character ORDER BY rank"),
        ("words.tsv", """
            SELECT w.rank, w.word, CASE w.is_card WHEN 1 THEN 'word' ELSE 'character' END,
                   CASE w.is_card WHEN 1 THEN w.id ELSE c.id END
            FROM word AS w LEFT JOIN character AS c ON c.char = w.word
            ORDER BY w.rank
        """),
    ):
        with (output_dir / name).open("w", encoding="utf-8", newline="") as file:
            writer = csv.writer(file, delimiter="\t", lineterminator="\n")
            writer.writerow(("rank", "item", "pinyin_marks", "en"))
            for rank, item, kind, item_id in db.execute(query):
                key = (kind, item_id)
                writer.writerow((rank, item, " / ".join(standard[key]), "; ".join(english[key])))


def build_db(
    output_dir: Path,
    characters: Sequence[str],
    words: Sequence[str],
    dictionary: readings.Dictionary,
    mandarin: Mapping[str, str],
    frequencies: Mapping[str, float],
    *,
    build_date: date,
) -> Path:
    """Write all artifacts from ordered deck inputs and return the database path."""
    deck = readings.build_readings(characters, words, dictionary, mandarin, frequencies)
    alternatives = defaultdict(list)
    for row in variants.build_variants(deck, dictionary, words):
        alternatives[row.item].append(row)

    character_ids = {char: rank for rank, char in enumerate(characters, start=1)}
    word_ids = {word: rank for rank, word in enumerate(words, start=1)}
    fallbacks = set(deck.unihan_fallbacks)
    meta = {
        "build_date": build_date.isoformat(),
        "character_count": str(len(characters)),
        "sources": json.dumps(sources.load_source_records(), ensure_ascii=False, sort_keys=True),
        "word_card_count": str(len(deck.words)),
        "word_count": str(len(words)),
    }

    output_dir.mkdir(parents=True, exist_ok=True)
    db_path = output_dir / config.CONTENT_DB.name
    with TemporaryDirectory(dir=output_dir) as temporary:
        staging = Path(temporary)
        with closing(sqlite3.connect(staging / db_path.name)) as db:
            db.execute("PRAGMA foreign_keys = ON")
            db.executescript(SCHEMA.read_text(encoding="utf-8"))
            meta["schema_version"] = str(db.execute("PRAGMA user_version").fetchone()[0])
            with db:
                db.executemany(
                    "INSERT INTO character VALUES (?, ?, ?, ?)",
                    (
                        (item_id, char, item_id, (item_id - 1) // config.BATCH_SIZE + 1)
                        for char, item_id in character_ids.items()
                    ),
                )
                db.executemany(
                    "INSERT INTO word (id, word, rank, is_card) VALUES (?, ?, ?, ?)",
                    ((item_id, word, item_id, word in deck.words)
                     for word, item_id in word_ids.items()),
                )
                db.executemany(
                    "INSERT INTO word_char VALUES (?, ?, ?)",
                    (
                        (item_id, position, character_ids.get(char))
                        for word, item_id in word_ids.items()
                        for position, char in enumerate(word)
                    ),
                )
                for char, row in deck.characters.items():
                    item_id = character_ids[char]
                    source = "unihan" if char in fallbacks else "cedict"
                    _insert_card(db, "character", item_id, char,
                                 [((pinyin,), source) for pinyin in row.readings],
                                 row.glosses, alternatives.get(char, ()))
                    for position, example in enumerate(row.example_words):
                        word_id = word_ids.get(example.item)
                        db.execute(
                            "INSERT INTO example_word VALUES (?, ?, ?, ?, ?, ?)",
                            (item_id, position, example.item, cedict.marks(" ".join(example.pinyin)),
                             word_id, example.glosses[0] if word_id is None else None),
                        )
                for word, row in deck.words.items():
                    _insert_card(db, "word", word_ids[word], word, [(row.pinyin, row.pinyin_source)],
                                 row.glosses, alternatives.get(word, ()))
                db.executemany("INSERT INTO meta VALUES (?, ?)", sorted(meta.items()))

            db.execute("VACUUM")
            _export_items(db, staging / "items")

        (output_dir / "items").mkdir(exist_ok=True)
        for name in ("items/chars.tsv", "items/words.tsv", db_path.name):
            (staging / name).replace(output_dir / name)
    return db_path


def main(argv: Sequence[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output-dir", type=Path, default=config.CONTENT)
    parser.add_argument("--build-date", type=date.fromisoformat, default=datetime.now(UTC).date())
    args = parser.parse_args(argv)
    build_db(args.output_dir, *readings.load_ranked_inputs(), build_date=args.build_date)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
