"""Segment example sentences and store their deck references in content.sqlite."""

from __future__ import annotations

import argparse
import sqlite3
import sys
import unicodedata
from collections.abc import Iterator, Mapping, Sequence
from contextlib import closing
from pathlib import Path

from . import config


def _longest_match(
    hanzi: str, start: int, stop: int, words: Mapping[str, int],
) -> Iterator[tuple[int, str]]:
    while start < stop:
        for end in range(stop, start + 1, -1):
            if hanzi[start:end] in words:
                break
        else:
            end = start + 1
        yield start, hanzi[start:end]
        start = end


def _segment(hanzi: str, card_word: str, words: Mapping[str, int]) -> list[tuple[int, str]]:
    tokens = list(_longest_match(hanzi, 0, len(hanzi), words))
    if any(text == card_word for _, text in tokens):
        return tokens

    # Reserve the first occurrence only when the ordinary boundaries hide the card word.
    start = hanzi.find(card_word)
    if start < 0:
        raise ValueError(f"sentence {hanzi!r} is missing its card word {card_word!r}")
    return [
        *_longest_match(hanzi, 0, start, words),
        (start, card_word),
        *_longest_match(hanzi, start + len(card_word), len(hanzi), words),
    ]


def _resolve(
    text: str, hanzi: str, words: Mapping[str, int], characters: Mapping[str, int],
) -> tuple[str, int | None]:
    if text in words:
        return "word", words[text]
    if text in characters:
        return "character", characters[text]
    if len(text) == 1 and unicodedata.category(text).startswith("P"):
        return "punctuation", None
    raise ValueError(f"unresolved token {text!r} in sentence {hanzi!r}")


def build_tokens(database: Path = config.CONTENT_DB) -> None:
    """Replace all sentence tokens in one transaction."""
    uri = f"{database.resolve().as_uri()}?mode=rw"
    with closing(sqlite3.connect(uri, uri=True)) as db, db:
        db.execute("PRAGMA foreign_keys = ON")
        db.execute("BEGIN IMMEDIATE")
        words = dict(db.execute("SELECT word, id FROM word WHERE is_card = 1"))
        characters = dict(db.execute("SELECT char, id FROM character"))
        db.execute("DELETE FROM sentence_token")
        for word_id, hanzi, card_word in db.execute("""
            SELECT s.word_id, s.hanzi, w.word
            FROM sentence AS s JOIN word AS w ON w.id = s.word_id
            ORDER BY s.word_id
        """):
            db.executemany("INSERT INTO sentence_token VALUES (?, ?, ?, ?, ?, ?)", (
                (word_id, position, start, text, *_resolve(text, hanzi, words, characters))
                for position, (start, text) in enumerate(_segment(hanzi, card_word, words))
            ))


def main(argv: Sequence[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--database", type=Path, default=config.CONTENT_DB)
    args = parser.parse_args(argv)
    try:
        build_tokens(args.database)
    except (OSError, sqlite3.Error, ValueError) as error:
        print(f"FAIL: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
