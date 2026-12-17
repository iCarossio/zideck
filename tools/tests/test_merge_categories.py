from __future__ import annotations

import sqlite3
from contextlib import closing
from hashlib import sha256

import pytest

from hanzi_tools import categories, merge_categories

from test_categories import write_tsv


def _item_keys(db):
    return set(db.execute("""
        SELECT 'character', char FROM character
        UNION ALL
        SELECT 'word', word FROM word
    """))


@pytest.fixture
def merge_inputs(tmp_path):
    db_path = tmp_path / "content.sqlite"
    shard_dir = tmp_path / "categories"
    categories.build_fixture(db_path)
    with closing(sqlite3.connect(db_path)) as db, db:
        db.execute("UPDATE word SET category = NULL")
        db.execute("DELETE FROM category")
    categories.write_inputs(db_path, shard_dir)
    labels = categories.read_labels(categories.FIXTURE_LABELS)
    for input_path in sorted((shard_dir / "inputs").glob("words-*.tsv")):
        _, *rows = categories.read_tsv(input_path)
        write_tsv(shard_dir / input_path.name, [(row[1], labels[row[1]]) for row in rows])
    return db_path, shard_dir, labels


def test_merge_fills_categories_and_preserves_item_keys(merge_inputs):
    db_path, shard_dir, labels = merge_inputs
    with closing(sqlite3.connect(db_path)) as db:
        keys = _item_keys(db)
        assert db.execute("SELECT COUNT(*) FROM category").fetchone() == (0,)
        assert db.execute("SELECT COUNT(category) FROM word").fetchone() == (0,)

    args = ["--database", str(db_path), "--categories-dir", str(shard_dir)]
    assert merge_categories.main(args) == 0

    with closing(sqlite3.connect(db_path)) as db:
        assert _item_keys(db) == keys
        assert db.execute("SELECT * FROM category ORDER BY position").fetchall() == (
            categories.category_rows(categories.load_categories())
        )
        assert dict(db.execute("SELECT word, category FROM word WHERE is_card = 1")) == labels
        assert db.execute("SELECT COUNT(category) FROM word WHERE is_card = 0").fetchone() == (0,)

    merged = sha256(db_path.read_bytes()).hexdigest()
    assert merge_categories.main(args) == 0
    assert sha256(db_path.read_bytes()).hexdigest() == merged


def test_merge_rejects_input_order_mismatch_before_writing(merge_inputs):
    db_path, shard_dir, _ = merge_inputs
    original = sha256(db_path.read_bytes()).hexdigest()
    input_path = shard_dir / "inputs/words-0001.tsv"
    header, first, second, *rest = categories.read_tsv(input_path)
    write_tsv(input_path, [header, second, first, *rest])

    with pytest.raises(ValueError, match=f"wrong order: expected {second[1]}, found {first[1]}"):
        merge_categories.merge_categories(db_path, shard_dir)
    assert sha256(db_path.read_bytes()).hexdigest() == original
