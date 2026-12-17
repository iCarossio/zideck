"""Merge reviewed glosses into content.sqlite, optionally rebuilding the base first."""

from __future__ import annotations

import argparse
import json
import sqlite3
import sys
from collections.abc import Mapping, Sequence
from contextlib import closing
from datetime import UTC, date, datetime
from pathlib import Path
from tempfile import TemporaryDirectory

from . import build_db as base_build
from . import cedict, config, readings, verify_content
from .gloss_inputs import DICTIONARY_META_KEY, GLOSS_DIR, Target, read_dictionary_glosses, read_targets

LANGUAGES = ("en", "es", "fr")


def _preserve_dictionary_glosses(
    db: sqlite3.Connection, targets: Mapping[Target, int],
) -> dict[tuple[str, int], list[str]]:
    glosses = read_dictionary_glosses(db)
    keys = {(target.kind, item_id) for target, item_id in targets.items()}
    # Keep the original English rows so subsequent merges can replace reviewed glosses.
    db.execute(
        "INSERT INTO meta VALUES (?, ?) ON CONFLICT(key) DO NOTHING",
        (DICTIONARY_META_KEY, json.dumps(
            [(kind, item_id, texts) for (kind, item_id), texts in glosses.items()
             if (kind, item_id) in keys],
            ensure_ascii=False, separators=(",", ":"),
        )),
    )
    return glosses


def _nonempty(value: object) -> bool:
    return isinstance(value, str) and bool(value.strip())


def _gloss_list(values: object) -> list[str]:
    if not isinstance(values, list) or not values or not all(map(_nonempty, values)):
        raise ValueError("expected a non-empty list of glosses")
    return values


def _merge_record(
    db: sqlite3.Connection, target: Target, item_id: int, record: dict,
    dictionary_glosses: Sequence[str],
) -> None:
    rows = []
    for lang in LANGUAGES:
        texts = _gloss_list(record[lang]) + _gloss_list(record["syn"][lang])
        if lang == "en":
            # Apply the same dictionary-reference cleanup used by the base build.
            texts = [
                readings._gloss_parts(text)[0] if verify_content._has_gloss_reference(text) else text
                for text in texts
            ]
            texts.extend(dictionary_glosses)
        rows.extend(
            (lang, gloss, "primary" if position == 0 else "synonym", position)
            for position, gloss in enumerate(dict.fromkeys(filter(None, texts)))
        )

    key = (target.kind, item_id)
    current = db.execute("""
        SELECT lang, text, kind, position FROM gloss
        WHERE item_kind = ? AND item_id = ? AND lang IN ('en', 'fr', 'es')
        ORDER BY lang, position
    """, key).fetchall()
    if rows != current:
        db.execute("""
            DELETE FROM gloss WHERE item_kind = ? AND item_id = ? AND lang IN ('en', 'fr', 'es')
        """, key)
        db.executemany("INSERT INTO gloss VALUES (?, ?, ?, ?, ?, ?)", ((*key, *row) for row in rows))

    if target.kind == "word":
        _merge_sentence(db, item_id, record)
        db.execute("UPDATE word SET has_translations = 1 WHERE id = ? AND has_translations = 0", (item_id,))
    elif "sentence" in record or "sentence_review" in record:
        raise ValueError("character records cannot have sentence or sentence_review")


def _merge_sentence(db: sqlite3.Connection, item_id: int, record: dict) -> None:
    review = record["sentence_review"]
    if review["natural"] is not True or not _nonempty(review["by"]) or not isinstance(review["note"], str):
        raise ValueError("sentence needs an affirmative naturalness review")
    sentence = record["sentence"]
    hanzi, pinyin, en, fr, es = (sentence[field] for field in ("hanzi", "pinyin", "en", "fr", "es"))
    if not all(map(_nonempty, (hanzi, pinyin, en, fr, es))) or not (marks := cedict.marks(pinyin)):
        raise ValueError("sentence needs hanzi, numbered pinyin and translations")
    row = (hanzi, marks, en, fr, es)
    current = db.execute(
        "SELECT hanzi, pinyin_marks, en, fr, es FROM sentence WHERE word_id = ?", (item_id,)
    ).fetchone()
    if row != current:
        db.execute("INSERT OR REPLACE INTO sentence VALUES (?, ?, ?, ?, ?, ?)", (item_id, *row))


def _check_coverage(
    db: sqlite3.Connection, targets: Mapping[Target, int], seen: set[Target],
) -> None:
    primaries = set(db.execute("""
        SELECT item_kind, item_id, lang FROM gloss
        WHERE lang IN ('fr', 'es') AND kind = 'primary' AND position = 0 AND trim(text) <> ''
    """))
    sentences = {word_id for word_id, in db.execute("SELECT word_id FROM sentence")}
    for target, item_id in targets.items():
        label = f"{target.kind} {target.item} (rank {target.rank})"
        if target not in seen:
            raise ValueError(f"{label}: missing reviewed gloss record")
        for lang in ("fr", "es"):
            if (target.kind, item_id, lang) not in primaries:
                raise ValueError(f"{label}: missing {lang} primary gloss")
        if target.kind == "word" and item_id not in sentences:
            raise ValueError(f"{label}: missing sentence")


def merge_gloss(database: Path, gloss_dir: Path = GLOSS_DIR) -> None:
    """Apply all gloss shards in a single transaction."""
    db_uri = f"{database.resolve().as_uri()}?mode=rw"
    with closing(sqlite3.connect(db_uri, uri=True)) as db, db:
        db.execute("PRAGMA foreign_keys = ON")
        db.execute("BEGIN IMMEDIATE")
        targets = read_targets(db)
        if not targets:
            raise ValueError("content database has no translation targets")
        dictionary = _preserve_dictionary_glosses(db, targets)
        seen = set()
        for path in sorted(gloss_dir.glob("*.jsonl")):
            with path.open(encoding="utf-8") as file:
                for line_number, line in enumerate(file, start=1):
                    try:
                        record = json.loads(line)
                        target = Target(record["kind"], record["item"], record["rank"])
                        if type(target.rank) is not int or target not in targets:
                            raise ValueError(f"unknown translation target: {target}")
                        if target in seen:
                            raise ValueError(f"duplicate {target.kind} {target.item}")
                        item_id = targets[target]
                        _merge_record(db, target, item_id, record, dictionary.get((target.kind, item_id), ()))
                        seen.add(target)
                    except (KeyError, TypeError, ValueError) as error:
                        raise ValueError(f"{path}:{line_number}: {error}") from error
        _check_coverage(db, targets, seen)


def build_db(
    output_dir: Path,
    characters: Sequence[str],
    words: Sequence[str],
    dictionary: readings.Dictionary,
    mandarin: Mapping[str, str],
    frequencies: Mapping[str, float],
    *,
    build_date: date,
    gloss_dir: Path | None = None,
) -> Path:
    """Run the base build and merge any gloss shards before publishing the artifacts."""
    gloss_dir = output_dir / "gloss" if gloss_dir is None else gloss_dir
    inputs = (characters, words, dictionary, mandarin, frequencies)
    if not any(gloss_dir.glob("*.jsonl")):
        return base_build.build_db(output_dir, *inputs, build_date=build_date)

    output_dir.mkdir(parents=True, exist_ok=True)
    with TemporaryDirectory(dir=output_dir) as temporary:
        staging = Path(temporary)
        database = base_build.build_db(staging, *inputs, build_date=build_date)
        merge_gloss(database, gloss_dir)
        (output_dir / "items").mkdir(exist_ok=True)
        for name in ("items/chars.tsv", "items/words.tsv", database.name):
            (staging / name).replace(output_dir / name)
    return output_dir / database.name


def main(argv: Sequence[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output-dir", type=Path, default=config.CONTENT)
    parser.add_argument("--gloss-dir", type=Path, default=GLOSS_DIR)
    parser.add_argument("--rebuild", action="store_true", help="Build the base database before merging.")
    parser.add_argument("--build-date", type=date.fromisoformat, default=datetime.now(UTC).date())
    args = parser.parse_args(argv)
    try:
        if args.rebuild:
            build_db(args.output_dir, *readings.load_ranked_inputs(), build_date=args.build_date,
                     gloss_dir=args.gloss_dir)
        else:
            merge_gloss(args.output_dir / config.CONTENT_DB.name, args.gloss_dir)
    except (OSError, sqlite3.Error, ValueError) as error:
        print(f"failure: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
