"""Validate the category shards and merge their labels into content.sqlite."""

from __future__ import annotations

import argparse
import csv
import sqlite3
import sys
from collections.abc import Sequence
from contextlib import closing
from pathlib import Path

from . import categories, config, verify_categories


def merge_categories(
    db_path: Path = config.CONTENT_DB,
    categories_dir: Path = categories.CATEGORY_DIR,
    *,
    category_list: Path = categories.CATEGORY_LIST,
) -> None:
    definitions = categories.load_categories(category_list)
    for path in sorted(categories_dir.glob("words-*.tsv")):
        verify_categories.verify_input(path, categories_dir=categories_dir)

    with closing(sqlite3.connect(f"{db_path.resolve().as_uri()}?mode=ro", uri=True)) as db:
        db.execute("BEGIN")
        cards = categories.read_cards(db)
        labels = verify_categories.read_shard_labels(cards, categories_dir)
        current_categories = db.execute(
            "SELECT id, position, en, fr, es, symbol FROM category ORDER BY position"
        ).fetchall()
        current_labels = dict(db.execute("SELECT word, category FROM word WHERE category IS NOT NULL"))
        if current_categories == categories.category_rows(definitions) and current_labels == labels:
            return

    categories.apply_categories(db_path, definitions, labels)


def main(argv: Sequence[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--database", type=Path, default=config.CONTENT_DB)
    parser.add_argument("--categories-dir", type=Path, default=categories.CATEGORY_DIR)
    parser.add_argument("--category-list", type=Path, default=categories.CATEGORY_LIST)
    args = parser.parse_args(argv)
    try:
        merge_categories(args.database, args.categories_dir, category_list=args.category_list)
    except (OSError, ValueError, csv.Error, sqlite3.Error) as exc:
        print(f"FAIL: {exc}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
