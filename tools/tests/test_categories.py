from __future__ import annotations

import csv
import random
import re
import sqlite3
from contextlib import closing
from pathlib import Path

import pytest

from hanzi_tools import categories, config, verify_categories

GUIDE = config.ROOT / "docs/category-guide.md"
SHARD_SIZE = 30
SAMPLE_PER_SHARD = 1
SAMPLE_SIZE = 4


def write_tsv(path: Path, rows) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    with path.open("w", encoding="utf-8", newline="") as file:
        csv.writer(file, delimiter="\t", lineterminator="\n").writerows(rows)


@pytest.fixture
def labelled_deck(tmp_path):
    db_path = tmp_path / "fixture.sqlite"
    categories.build_fixture(db_path)
    mapping = categories.read_labels(categories.FIXTURE_LABELS)
    with closing(sqlite3.connect(db_path)) as db:
        cards = categories.read_cards(db)
    for name, shard in categories.input_shards(cards, SHARD_SIZE):
        write_tsv(tmp_path / name, [(word, mapping[word]) for _, word, _, _, _ in shard])
    sample = categories.blind_sample(
        cards, shard_size=SHARD_SIZE, sample_per_shard=SAMPLE_PER_SHARD,
    )
    write_tsv(tmp_path / "blind/sample.tsv", [categories.CARD_HEADER, *sample])
    write_tsv(
        tmp_path / "blind/labels.tsv",
        [(word, mapping[word]) for _, word, _, _, _ in reversed(sample)],
    )
    return db_path, tmp_path


def verify(labelled_deck):
    return verify_categories.verify(
        *labelled_deck, shard_size=SHARD_SIZE, sample_per_shard=SAMPLE_PER_SHARD,
        sample_size=SAMPLE_SIZE, min_category_count=4, max_ideas_fraction=5 / 120,
        min_agreement=0.8,
    )


def test_labelled_fixture_passes(labelled_deck):
    result = verify(labelled_deck)
    assert result.failures == []
    assert sum(result.counts.values()) == 120
    assert (result.matches, result.sample_size, result.agreement) == (4, 4, 1.0)

    db_path, _ = labelled_deck
    with closing(sqlite3.connect(db_path)) as db, closing(sqlite3.connect(config.CONTENT_DB)) as source:
        schema = "SELECT name, sql FROM sqlite_schema WHERE type = 'table' ORDER BY name"
        assert db.execute(schema).fetchall() == source.execute(schema).fetchall()
        assert db.execute("PRAGMA user_version").fetchone() == source.execute("PRAGMA user_version").fetchone()
        assert db.execute("PRAGMA foreign_key_check").fetchall() == []
        assert db.execute("PRAGMA integrity_check").fetchone() == ("ok",)
        assert db.execute("SELECT COUNT(*) FROM word WHERE is_card = 0").fetchone() == (1,)


def test_apply_categories_is_idempotent(labelled_deck):
    db_path, _ = labelled_deck
    definitions = categories.load_categories()
    mapping = categories.read_labels(categories.FIXTURE_LABELS)
    with closing(sqlite3.connect(db_path)) as db:
        before = list(db.iterdump())
    categories.apply_categories(db_path, definitions, mapping)
    with closing(sqlite3.connect(db_path)) as db:
        assert list(db.iterdump()) == before


def test_missing_target(labelled_deck):
    path = labelled_deck[1] / "words-0001.tsv"
    rows = categories.read_tsv(path)
    word, _ = rows.pop(0)
    write_tsv(path, rows)
    with pytest.raises(ValueError, match=f"words-0001.tsv: missing target: {word}"):
        verify(labelled_deck)


def test_unknown_category_id(labelled_deck):
    path = labelled_deck[1] / "words-0001.tsv"
    rows = categories.read_tsv(path)
    rows[0][1] = "unknown"
    write_tsv(path, rows)
    with pytest.raises(ValueError, match="unknown category ID: unknown"):
        verify(labelled_deck)


def test_duplicate_target(labelled_deck):
    path = labelled_deck[1] / "words-0001.tsv"
    rows = categories.read_tsv(path)
    rows.insert(1, rows[0])
    write_tsv(path, rows)
    with pytest.raises(ValueError, match=f"duplicate target: {rows[0][0]}"):
        verify(labelled_deck)


def test_wrong_order(labelled_deck):
    path = labelled_deck[1] / "words-0001.tsv"
    rows = categories.read_tsv(path)
    first, second = rows[:2]
    rows[0], rows[1] = second, first
    write_tsv(path, rows)
    with pytest.raises(ValueError, match=f"wrong order: expected {first[0]}, found {second[0]}"):
        verify(labelled_deck)


def test_empty_database_column(labelled_deck):
    with closing(sqlite3.connect(labelled_deck[0])) as db, db:
        word, = db.execute("SELECT word FROM word WHERE is_card = 1 ORDER BY rank LIMIT 1").fetchone()
        db.execute("UPDATE word SET category = NULL WHERE word = ?", (word,))
    with pytest.raises(ValueError, match=f"word.category is empty for card: {word}"):
        verify(labelled_deck)


def test_category_row_missing(labelled_deck):
    with closing(sqlite3.connect(labelled_deck[0])) as db, db:
        db.execute("DELETE FROM category WHERE id = 'ideas'")
    with pytest.raises(ValueError, match="category table differs .*expected 24 rows, found 23"):
        verify(labelled_deck)


def test_non_card_word_with_category(labelled_deck):
    with closing(sqlite3.connect(labelled_deck[0])) as db, db:
        db.execute("UPDATE word SET category = 'people' WHERE is_card = 0")
    with pytest.raises(ValueError, match="non-card word has a category"):
        verify(labelled_deck)


def test_database_label_differs_from_shard(labelled_deck):
    with closing(sqlite3.connect(labelled_deck[0])) as db, db:
        db.execute("UPDATE word SET category = 'ideas' WHERE category = 'people' AND word = '爸爸'")
    with pytest.raises(ValueError, match="word.category differs from shard label for 爸爸: ideas != people"):
        verify(labelled_deck)


def reassign(labelled_deck, old_label, new_label):
    """Change one unsampled word's assignment in both the shard and the database."""
    db_path, shard_dir = labelled_deck
    sampled = {row[1] for row in categories.read_tsv(shard_dir / "blind/sample.tsv")[1:]}
    for path in sorted(shard_dir.glob("words-*.tsv")):
        rows = categories.read_tsv(path)
        for row in rows:
            word, label = row
            if label == old_label and word not in sampled:
                row[1] = new_label
                write_tsv(path, rows)
                with closing(sqlite3.connect(db_path)) as db, db:
                    db.execute("UPDATE word SET category = ? WHERE word = ?", (new_label, word))
                return
    pytest.fail(f"No unsampled card in {old_label}")


def test_too_small_category(labelled_deck):
    reassign(labelled_deck, "people", "work")
    assert verify(labelled_deck).failures == ["category people has too few cards: 3 < 4"]


def test_too_many_ideas(labelled_deck):
    reassign(labelled_deck, "work", "ideas")
    assert verify(labelled_deck).failures == ["too many ideas cards: 5.00% > 4.17%"]


def test_missing_blind_label(labelled_deck):
    path = labelled_deck[1] / "blind/labels.tsv"
    rows = categories.read_tsv(path)
    word, _ = rows.pop()
    write_tsv(path, rows)
    with pytest.raises(ValueError, match=f"blind/labels.tsv: missing target: {word}"):
        verify(labelled_deck)


def test_substituted_sample(labelled_deck):
    db_path, directory = labelled_deck
    path = directory / "blind/sample.tsv"
    rows = categories.read_tsv(path)
    sampled = {row[1] for row in rows[1:]}
    card_number = int(rows[1][0])
    shard_start = ((card_number - 1) // SHARD_SIZE) * SHARD_SIZE
    with closing(sqlite3.connect(db_path)) as db:
        shard = categories.read_cards(db)[shard_start:shard_start + SHARD_SIZE]
    rows[1] = next(row for row in shard if row[1] not in sampled)
    write_tsv(path, rows)
    with pytest.raises(ValueError, match="blind sample differs from seed 20261215"):
        verify(labelled_deck)


def test_low_agreement(labelled_deck):
    path = labelled_deck[1] / "blind/labels.tsv"
    rows = categories.read_tsv(path)
    rows[0][1] = next(label for label in categories.CATEGORY_IDS if label != rows[0][1])
    write_tsv(path, rows)
    assert verify(labelled_deck).failures == ["blind agreement too low: 75.00% < 80.00%"]


@pytest.fixture
def deck_inputs():
    with closing(sqlite3.connect(config.CONTENT_DB)) as db:
        cards = {word for word, in db.execute("SELECT word FROM word WHERE is_card = 1")}
    blind = categories.read_tsv(categories.CATEGORY_DIR / "blind/sample.tsv")
    return cards, {row[1] for row in blind[1:]}


def assert_guide_examples(guide: str, cards: set[str], blind: set[str]):
    guide_words = set(re.findall(r"[\u3400-\u9fff]+", guide))
    assert not (exposed := blind & guide_words), f"sampled word used as a guide example: {min(exposed)}"
    sections = re.findall(r"^## `([a-z]+)`\n\n([^\n]+)", guide, re.M)
    assert tuple(label for label, _ in sections) == categories.CATEGORY_IDS
    for label, paragraph in sections:
        examples = set(re.findall(r"`([\u3400-\u9fff]+)`", paragraph))
        assert len(examples) == 8, label
        assert examples <= cards, label


def test_guide_and_fixture_use_unsampled_deck_cards(deck_inputs):
    cards, blind = deck_inputs
    assert_guide_examples(GUIDE.read_text(encoding="utf-8"), cards, blind)
    fixture_words = categories.read_labels(categories.FIXTURE_LABELS).keys()
    assert fixture_words <= cards
    assert not (fixture_words & blind)


def test_sampled_word_used_as_guide_example(deck_inputs):
    cards, blind = deck_inputs
    word = min(blind)
    guide = GUIDE.read_text(encoding="utf-8").replace("`爸爸`", f"`{word}`", 1)
    with pytest.raises(AssertionError, match=f"sampled word used as a guide example: {word}"):
        assert_guide_examples(guide, cards, blind)


def test_generated_input_files_and_sample(tmp_path):
    categories.write_inputs(categories_dir=tmp_path)
    categories.write_blind_sample(categories_dir=tmp_path)
    inputs = tmp_path / "inputs"
    shipped = categories.CATEGORY_DIR / "inputs"
    assert sorted(p.name for p in inputs.iterdir()) == sorted(p.name for p in shipped.iterdir())
    for path in inputs.iterdir():
        assert path.read_bytes() == (shipped / path.name).read_bytes()

    manifest = categories.read_tsv(inputs / "MANIFEST.tsv")
    assert manifest[0] == ["word", "file"]
    rng = random.Random(20261215)
    all_cards = []
    manifest_rows = []
    sample = []
    for path in sorted(inputs.glob("words-*.tsv")):
        header, *rows = categories.read_tsv(path)
        assert header == list(categories.CARD_HEADER)
        assert path.name == f"words-{len(all_cards) + 1:04d}.tsv"
        all_cards.extend((row[1], int(row[2])) for row in rows)
        manifest_rows.extend([row[1], path.name] for row in rows)
        sample.extend(rng.sample(rows, 70))

    with closing(sqlite3.connect(config.CONTENT_DB)) as db:
        assert all_cards == db.execute("SELECT word, rank FROM word WHERE is_card = 1 ORDER BY rank").fetchall()
    assert manifest[1:] == manifest_rows
    sample_path = tmp_path / "blind/sample.tsv"
    assert categories.read_tsv(sample_path) == [list(categories.CARD_HEADER), *sample]
    assert len({row[1] for row in sample}) == 700
    assert sample_path.read_bytes() == (categories.CATEGORY_DIR / "blind/sample.tsv").read_bytes()


def test_input_only_accepts_exact_prefix(tmp_path):
    input_path = categories.CATEGORY_DIR / "inputs/words-0001.tsv"
    path = tmp_path / input_path.name
    rows = [(row[1], "people") for row in categories.read_tsv(input_path)[1:]]
    write_tsv(path, rows)
    verify_categories.verify_input(path)
    with pytest.raises(ValueError, match="unexpected target"):
        verify_categories.verify_input(path, prefix=50)

    write_tsv(path, rows[:50])
    verify_categories.verify_input(path, prefix=50)
    with pytest.raises(ValueError, match="missing target"):
        verify_categories.verify_input(path)
