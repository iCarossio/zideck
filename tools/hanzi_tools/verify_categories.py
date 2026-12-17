"""Verify category labels against the word deck and the pinned blind sample."""

from __future__ import annotations

import argparse
import csv
import sqlite3
import sys
from collections import Counter
from collections.abc import Sequence
from contextlib import closing
from dataclasses import dataclass
from pathlib import Path

from . import categories, config


@dataclass(frozen=True)
class Verification:
    counts: dict[str, int]
    matches: int
    sample_size: int
    failures: list[str]

    @property
    def agreement(self) -> float:
        return self.matches / self.sample_size


def verify_input(
    path: Path, *, prefix: int | None = None, categories_dir: Path = categories.CATEGORY_DIR,
) -> None:
    """Check a shard or pilot prefix against its generated input file."""
    if not categories.SHARD_NAME.fullmatch(path.name):
        raise ValueError(f"{path}: expected a shard name matching words-XXXX.tsv")
    input_path = categories_dir / "inputs" / path.name
    rows = categories.read_tsv(input_path)
    if (
        not rows or tuple(rows[0]) != categories.CARD_HEADER
        or any(len(row) != len(categories.CARD_HEADER) for row in rows[1:])
    ):
        raise ValueError(f"{input_path}: invalid input format")
    targets = [row[1] for row in rows[1:]]
    if not targets or len(set(targets)) != len(targets):
        raise ValueError(f"{input_path}: expected distinct input targets")
    if prefix is not None and not 1 <= prefix <= len(targets):
        raise ValueError(f"{path}: prefix must be between 1 and {len(targets)}")
    categories.read_labels(path, targets[:prefix])


def read_shard_labels(
    cards: Sequence[categories.Card], categories_dir: Path = categories.CATEGORY_DIR, *,
    shard_size: int = categories.SHARD_SIZE,
) -> dict[str, str]:
    """Read every shard, checking its coverage and order against the ranked cards."""
    mapping = {}
    shards = dict(categories.input_shards(cards, shard_size))
    for name, shard in shards.items():
        mapping.update(categories.read_labels(
            categories_dir / name, [word for _, word, _, _, _ in shard],
        ))
    for path in sorted(categories_dir.glob("words-*.tsv")):
        if path.name not in shards:
            raise ValueError(f"{path}: unexpected label shard")
    return mapping


def verify(
    db_path: Path = config.CONTENT_DB,
    categories_dir: Path = categories.CATEGORY_DIR,
    *,
    category_list: Path = categories.CATEGORY_LIST,
    shard_size: int = categories.SHARD_SIZE,
    sample_per_shard: int = categories.BLIND_PER_SHARD,
    sample_size: int = 700,
    min_category_count: int = 40,
    max_ideas_fraction: float = 0.15,
    min_agreement: float = 0.85,
) -> Verification:
    """Compare the database, shards, and blind labels under the category KPI."""
    expected_categories = categories.category_rows(categories.load_categories(category_list))
    with closing(sqlite3.connect(f"{db_path.resolve().as_uri()}?mode=ro", uri=True)) as db:
        db.execute("BEGIN")
        db_categories = db.execute(
            "SELECT id, position, en, fr, es, symbol FROM category ORDER BY position"
        ).fetchall()
        if len(db_categories) != len(expected_categories):
            raise ValueError(
                f"category table differs from {category_list.name}: "
                f"expected {len(expected_categories)} rows, found {len(db_categories)}"
            )
        for actual, expected in zip(db_categories, expected_categories):
            if actual != expected:
                raise ValueError(f"category table differs from {category_list.name} at {expected[0]}")

        db_labels = {}
        for word, is_card, label in db.execute("SELECT word, is_card, category FROM word ORDER BY rank"):
            if is_card:
                if label is None or label == "":
                    raise ValueError(f"word.category is empty for card: {word}")
                db_labels[word] = label
            elif label is not None:
                raise ValueError(f"non-card word has a category: {word}")
        cards = categories.read_cards(db)

    shard_labels = read_shard_labels(cards, categories_dir, shard_size=shard_size)
    for word, label in db_labels.items():
        if label != shard_labels[word]:
            raise ValueError(
                f"word.category differs from shard label for {word}: {label} != {shard_labels[word]}"
            )

    sample_path = categories_dir / "blind/sample.tsv"
    sample = categories.blind_sample(cards, shard_size=shard_size, sample_per_shard=sample_per_shard)
    if len(sample) != sample_size:
        raise ValueError(f"expected a blind sample of {sample_size} cards, regenerated {len(sample)}")
    expected_sample = [list(categories.CARD_HEADER), *([str(field) for field in row] for row in sample)]
    if categories.read_tsv(sample_path) != expected_sample:
        raise ValueError(f"{sample_path}: blind sample differs from seed {categories.BLIND_SEED}")

    blind_labels = categories.read_labels(
        categories_dir / "blind/labels.tsv", [word for _, word, _, _, _ in sample], ordered=False,
    )
    matches = sum(shard_labels[word] == label for word, label in blind_labels.items())
    agreement = matches / sample_size
    card_counts = Counter(shard_labels.values())
    counts = {key: card_counts[key] for key in categories.CATEGORY_IDS}
    failures = [
        f"category {key} has too few cards: {count} < {min_category_count}"
        for key, count in counts.items() if count < min_category_count
    ]
    ideas_fraction = counts["ideas"] / len(cards)
    if ideas_fraction > max_ideas_fraction:
        failures.append(f"too many ideas cards: {ideas_fraction:.2%} > {max_ideas_fraction:.2%}")
    if agreement < min_agreement:
        failures.append(f"blind agreement too low: {agreement:.2%} < {min_agreement:.2%}")
    return Verification(counts, matches, sample_size, failures)


def main(argv: Sequence[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--inputs-only", type=Path, metavar="FILE", help="Check a label shard before merging")
    parser.add_argument("--prefix", type=int, metavar="N", help="Check exactly the first N targets of the input")
    args = parser.parse_args(argv)
    if args.prefix is not None and args.inputs_only is None:
        parser.error("--prefix requires --inputs-only")

    try:
        if args.inputs_only is not None:
            verify_input(args.inputs_only, prefix=args.prefix)
            return 0
        result = verify()
    except (OSError, ValueError, csv.Error, sqlite3.Error) as exc:
        print(f"FAIL: {exc}", file=sys.stderr)
        return 1

    for key, count in result.counts.items():
        print(f"{key}\t{count}")
    print(f"Blind agreement: {result.matches}/{result.sample_size} ({result.agreement:.2%})")
    for failure in result.failures:
        print(f"FAIL: {failure}", file=sys.stderr)
    return 1 if result.failures else 0


if __name__ == "__main__":
    raise SystemExit(main())
