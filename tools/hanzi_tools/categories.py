"""Generate category inputs and apply category labels to a content database."""

from __future__ import annotations

import argparse
import csv
import json
import random
import re
import sqlite3
import sys
from collections import defaultdict
from collections.abc import Iterable, Iterator, Mapping, Sequence
from contextlib import closing
from pathlib import Path
from tempfile import TemporaryDirectory

from . import config
from .gloss_inputs import read_dictionary_glosses

CATEGORY_LIST = config.CONTENT / "categories.json"
CATEGORY_DIR = config.CONTENT / "categories"
FIXTURE_LABELS = config.TOOLS / "tests/fixtures/categories/labels.tsv"
CATEGORY_FIELDS = ("id", "en", "fr", "es", "symbol")
CATEGORY_IDS = (
    "people", "body", "food", "home", "clothing", "time", "numbers", "places",
    "travel", "nature", "animals", "work", "money", "school", "language",
    "technology", "leisure", "feelings", "society", "actions", "describing",
    "grammar", "names", "ideas",
)
CARD_HEADER = ("card_number", "word", "rank", "pinyin_marks", "en")
SHARD_NAME = re.compile(r"words-[0-9]{4,}\.tsv")
SHARD_SIZE = 800
BLIND_SEED = 20261215
BLIND_PER_SHARD = 70

Card = tuple[int, str, int, str, str]
CategoryRow = tuple[str, int, str, str, str, str]


def category_rows(categories: Sequence[Mapping[str, str]]) -> list[CategoryRow]:
    """Validate the fixed list and add zero-based database positions."""
    rows = []
    for position, category in enumerate(categories):
        if not isinstance(category, Mapping) or set(category) != set(CATEGORY_FIELDS):
            raise ValueError(f"Invalid category fields at position {position}")
        if any(not isinstance(value, str) or not value.strip() for value in category.values()):
            raise ValueError(f"Invalid category value at position {position}")
        key, en, fr, es, symbol = (category[field] for field in CATEGORY_FIELDS)
        if any(len(name) > 28 for name in (en, fr, es)):
            raise ValueError(f"Category display name exceeds 28 characters: {key}")
        rows.append((key, position, en, fr, es, symbol))
    if tuple(row[0] for row in rows) != CATEGORY_IDS:
        raise ValueError("Category list must contain the 24 fixed IDs in order")
    return rows


def load_categories(path: Path = CATEGORY_LIST) -> list[dict[str, str]]:
    with path.open(encoding="utf-8") as file:
        categories = json.load(file)
    if not isinstance(categories, list):
        raise ValueError(f"{path}: expected a category list")
    category_rows(categories)
    return categories


def read_tsv(path: Path) -> list[list[str]]:
    with path.open(encoding="utf-8", newline="") as file:
        return list(csv.reader(file, delimiter="\t", strict=True))


def read_labels(
    path: Path, targets: Sequence[str] | None = None, *, ordered: bool = True,
) -> dict[str, str]:
    """Read a headerless label file, checking coverage when given targets."""
    labels = {}
    valid_ids = set(CATEGORY_IDS)
    for position, row in enumerate(read_tsv(path), start=1):
        if len(row) != 2 or not row[0]:
            raise ValueError(f"{path}:{position}: expected word and category ID")
        word, label = row
        if word in labels:
            raise ValueError(f"{path}:{position}: duplicate target: {word}")
        if label not in valid_ids:
            raise ValueError(f"{path}:{position}: unknown category ID: {label}")
        labels[word] = label

    if targets is None:
        return labels
    expected = set(targets)
    if missing := expected - labels.keys():
        raise ValueError(f"{path}: missing target: {min(missing)}")
    if unexpected := labels.keys() - expected:
        raise ValueError(f"{path}: unexpected target: {min(unexpected)}")
    if ordered:
        for position, (word, target) in enumerate(zip(labels, targets), start=1):
            if word != target:
                raise ValueError(f"{path}:{position}: wrong order: expected {target}, found {word}")
    return labels


def _write_tsv(path: Path, rows: Iterable[Sequence[int | str]]) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    with path.open("w", encoding="utf-8", newline="") as file:
        csv.writer(file, delimiter="\t", lineterminator="\n").writerows(rows)


def read_cards(db: sqlite3.Connection) -> list[Card]:
    """Read card inputs in word-rank order with standard readings and dictionary glosses."""
    pinyin = defaultdict(list)
    for item_id, reading in db.execute("""
        SELECT item_id, pinyin_marks FROM pronunciation
        WHERE item_kind = 'word' AND variety = 'standard' ORDER BY item_id, position
    """):
        pinyin[item_id].append(reading)

    glosses = read_dictionary_glosses(db)

    return [
        (number, word, rank, " / ".join(pinyin[item_id]), "; ".join(glosses["word", item_id]))
        for number, (item_id, word, rank) in enumerate(
            db.execute("SELECT id, word, rank FROM word WHERE is_card = 1 ORDER BY rank"), start=1
        )
    ]


def _load_cards(db_path: Path) -> list[Card]:
    with closing(sqlite3.connect(f"{db_path.resolve().as_uri()}?mode=ro", uri=True)) as db:
        db.execute("BEGIN")
        return read_cards(db)


def input_shards(
    cards: Sequence[Card], shard_size: int = SHARD_SIZE
) -> Iterator[tuple[str, Sequence[Card]]]:
    for offset in range(0, len(cards), shard_size):
        yield f"words-{offset + 1:04d}.tsv", cards[offset:offset + shard_size]


def blind_sample(
    cards: Sequence[Card], *, seed: int = BLIND_SEED, shard_size: int = SHARD_SIZE,
    sample_per_shard: int = BLIND_PER_SHARD,
) -> list[Card]:
    rng = random.Random(seed)
    return [
        card for _, shard in input_shards(cards, shard_size)
        for card in rng.sample(shard, sample_per_shard)
    ]


def write_inputs(db_path: Path = config.CONTENT_DB, categories_dir: Path = CATEGORY_DIR) -> None:
    inputs_dir = categories_dir / "inputs"
    shards = dict(input_shards(_load_cards(db_path)))
    for name, cards in shards.items():
        _write_tsv(inputs_dir / name, (CARD_HEADER, *cards))
    _write_tsv(inputs_dir / "MANIFEST.tsv", [
        ("word", "file"),
        *((word, name) for name, cards in shards.items() for _, word, _, _, _ in cards),
    ])
    for path in inputs_dir.glob("words-*.tsv"):
        if SHARD_NAME.fullmatch(path.name) and path.name not in shards:
            path.unlink()


def write_blind_sample(
    seed: int = BLIND_SEED, *, db_path: Path = config.CONTENT_DB,
    categories_dir: Path = CATEGORY_DIR,
) -> None:
    sample = blind_sample(_load_cards(db_path), seed=seed)
    _write_tsv(categories_dir / "blind/sample.tsv", (CARD_HEADER, *sample))


def apply_categories(
    db_path: Path, categories: Sequence[Mapping[str, str]], mapping: Mapping[str, str],
) -> None:
    """Replace the category assignments atomically and leave non-card words unlabelled."""
    rows = category_rows(categories)
    db_uri = f"{db_path.resolve().as_uri()}?mode=rw"
    with closing(sqlite3.connect(db_uri, uri=True)) as db, db:
        db.execute("PRAGMA foreign_keys = ON")
        db.execute("BEGIN IMMEDIATE")
        targets = {word for word, in db.execute("SELECT word FROM word WHERE is_card = 1")}
        if missing := targets - mapping.keys():
            raise ValueError(f"Missing target: {min(missing)}")
        if unexpected := mapping.keys() - targets:
            raise ValueError(f"Unexpected target: {min(unexpected)}")
        if unknown := set(mapping.values()) - set(CATEGORY_IDS):
            raise ValueError(f"Unknown category ID: {min(unknown)}")

        db.execute("UPDATE word SET category = NULL WHERE category IS NOT NULL")
        db.execute("DELETE FROM category")
        db.executemany("INSERT INTO category VALUES (?, ?, ?, ?, ?, ?)", rows)
        db.executemany(
            "UPDATE word SET category = ? WHERE word = ?",
            ((label, word) for word, label in mapping.items()),
        )


def build_fixture(out_path: Path) -> None:
    """Copy the labelled fixture cards and their content from the real deck."""
    source = config.CONTENT_DB.resolve(strict=True)
    if out_path.resolve() == source or (out_path.exists() and out_path.samefile(source)):
        raise ValueError("Source and output must be different files")

    mapping = read_labels(FIXTURE_LABELS)
    categories = load_categories()
    out_path.parent.mkdir(parents=True, exist_ok=True)
    with TemporaryDirectory(dir=out_path.parent) as directory:
        staged = Path(directory) / out_path.name
        with closing(sqlite3.connect(staged, uri=True)) as db:
            db.execute("ATTACH DATABASE ? AS source", (source.as_uri() + "?mode=ro",))
            db.execute("PRAGMA foreign_keys = ON")
            db.executescript(Path(__file__).with_name("schema.sql").read_text(encoding="utf-8"))
            with db:
                db.execute("BEGIN")
                db.execute("CREATE TEMP TABLE fixture_words (word TEXT PRIMARY KEY)")
                db.executemany("INSERT INTO fixture_words VALUES (?)", ((word,) for word in mapping))
                db.execute("""
                    INSERT INTO word (id, word, rank, is_card, has_translations)
                    SELECT id, word, rank, is_card, has_translations FROM source.word
                    WHERE (is_card = 1 AND word IN (SELECT word FROM fixture_words))
                       OR id = (SELECT id FROM source.word WHERE is_card = 0 ORDER BY rank LIMIT 1)
                    ORDER BY rank
                """)
                db.execute("""
                    INSERT INTO character SELECT * FROM source.character WHERE id IN (
                        SELECT character_id FROM source.word_char
                        WHERE word_id IN (SELECT id FROM main.word)
                    )
                """)
                for table in ("word_char", "sentence"):
                    db.execute(f"""
                        INSERT INTO {table} SELECT * FROM source.{table}
                        WHERE word_id IN (SELECT id FROM main.word)
                    """)
                for table in ("pronunciation", "gloss"):
                    db.execute(f"""
                        INSERT INTO {table} SELECT * FROM source.{table}
                        WHERE (item_kind = 'word' AND item_id IN (SELECT id FROM main.word))
                           OR (item_kind = 'character' AND item_id IN (SELECT id FROM main.character))
                    """)
                db.execute("""
                    INSERT INTO example_word SELECT * FROM source.example_word
                    WHERE character_id IN (SELECT id FROM main.character)
                      AND (word_id IS NULL OR word_id IN (SELECT id FROM main.word))
                """)
                db.execute("INSERT INTO meta SELECT * FROM source.meta")
                for key, query in (
                    ("character_count", "SELECT count(*) FROM character"),
                    ("word_count", "SELECT count(*) FROM word"),
                    ("word_card_count", "SELECT count(*) FROM word WHERE is_card = 1"),
                ):
                    db.execute(f"UPDATE meta SET value = ({query}) WHERE key = ?", (key,))

        apply_categories(staged, categories, mapping)
        staged.replace(out_path)


def main(argv: Sequence[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    commands.add_parser("inputs", help="Write the ranked word inputs and their manifest")
    fixture = commands.add_parser("fixture", help="Build a labelled database for Swift tests")
    fixture.add_argument("out", type=Path)
    args = parser.parse_args(argv)
    try:
        if args.command == "inputs":
            write_inputs()
        else:
            build_fixture(args.out)
    except (OSError, ValueError, csv.Error, sqlite3.Error) as exc:
        print(f"FAIL: {exc}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
