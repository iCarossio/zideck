from __future__ import annotations

import json
import sqlite3
from contextlib import closing

import pytest

from hanzi_tools import build_db, config, merge_gloss
from hanzi_tools.gloss_inputs import GLOSS_DIR

from test_build_db import BUILD_DATE, inputs


def _item_keys(db):
    return set(db.execute("""
        SELECT 'character', char FROM character
        UNION ALL
        SELECT 'word', word FROM word
    """))


def _glosses(db, kind, item_id, lang):
    return db.execute("""
        SELECT position, kind, text FROM gloss
        WHERE item_kind = ? AND item_id = ? AND lang = ? ORDER BY position
    """, (kind, item_id, lang)).fetchall()


def _write(path, records):
    path.write_text("".join(json.dumps(record, ensure_ascii=False) + "\n" for record in records),
                    encoding="utf-8")


@pytest.fixture
def translation_inputs(inputs, tmp_path, monkeypatch):
    characters, words, *sources = inputs
    words = words[:4]
    monkeypatch.setattr(config, "GLOSS_WORD_RANK_MAX", 3)
    gloss_dir = tmp_path / "gloss"
    gloss_dir.mkdir()
    targets = {
        "character": dict(zip(characters, range(1, len(characters) + 1), strict=True)),
        "word": {item: rank for rank, item in enumerate(words, start=1) if 1 < rank <= 3},
    }
    records = {}
    for path in sorted(GLOSS_DIR.glob("*.jsonl")):
        for line in path.read_text(encoding="utf-8").splitlines():
            record = json.loads(line)
            kind, item = record["kind"], record["item"]
            if item in targets[kind]:
                records[kind, item] = {**record, "rank": targets[kind][item]}
    for kind, items in targets.items():
        _write(gloss_dir / f"{kind}.jsonl", [records[kind, item] for item in items])
    return (characters, words, *sources), gloss_dir, records


def test_merge_glosses_sentences_and_progress_keys(tmp_path, translation_inputs):
    ranked_inputs, gloss_dir, records = translation_inputs
    database = build_db.build_db(tmp_path, *ranked_inputs, build_date=BUILD_DATE)
    with closing(sqlite3.connect(database)) as db:
        keys = _item_keys(db)
        dictionary = _glosses(db, "character", 1, "en")
        outside_scope = _glosses(db, "word", 4, "en")

    assert merge_gloss.main(["--output-dir", str(tmp_path), "--gloss-dir", str(gloss_dir)]) == 0

    with closing(sqlite3.connect(database)) as db:
        assert _item_keys(db) == keys
        assert ("character", "你") in keys
        assert ("word", "你") in keys
        assert ("word", "朋友") in keys
        for (kind, _), record in records.items():
            for lang in ("en", "fr", "es"):
                new = list(dict.fromkeys(record[lang] + record["syn"][lang]))
                assert _glosses(db, kind, record["rank"], lang)[:len(new)] == [
                    (position, "primary" if position == 0 else "synonym", text)
                    for position, text in enumerate(new)
                ]
        record = records["character", "你"]
        reviewed = record["en"] + record["syn"]["en"]
        assert _glosses(db, "character", 1, "en")[len(reviewed):] == [
            (position, "synonym", text)
            for position, text in enumerate(
                (text for _, _, text in dictionary if text not in reviewed), start=len(reviewed)
            )
        ]
        assert db.execute("""
            SELECT w.word, s.hanzi, s.pinyin_marks, s.en, s.fr, s.es
            FROM sentence AS s JOIN word AS w ON w.id = s.word_id ORDER BY w.rank
        """).fetchall() == [
            (item, sentence["hanzi"], marks, sentence["en"], sentence["fr"], sentence["es"])
            for item, marks in (("朋友", "tā shì wǒ de péng you"), ("你好", "nǐ hǎo nǐ shì xīn lái de"))
            for sentence in (records["word", item]["sentence"],)
        ]
        assert db.execute("SELECT has_translations FROM word ORDER BY rank").fetchall() == [
            (0,), (1,), (1,), (0,),
        ]
        assert _glosses(db, "word", 4, "en") == outside_scope
        assert not _glosses(db, "word", 4, "fr")

    merged = database.read_bytes()
    merge_gloss.merge_gloss(database, gloss_dir)
    assert database.read_bytes() == merged

    rebuilt = merge_gloss.build_db(
        tmp_path / "rebuild", *ranked_inputs, build_date=BUILD_DATE, gloss_dir=gloss_dir
    )
    assert rebuilt.read_bytes() == merged

    removed = record["syn"]["en"].pop()
    _write(gloss_dir / "character.jsonl", [r for (kind, _), r in records.items() if kind == "character"])
    merge_gloss.merge_gloss(database, gloss_dir)
    with closing(sqlite3.connect(database)) as db:
        assert removed not in [text for _, _, text in _glosses(db, "character", 1, "en")]


def test_incomplete_merge_keeps_existing_database(tmp_path, translation_inputs):
    ranked_inputs, gloss_dir, records = translation_inputs
    database = build_db.build_db(tmp_path, *ranked_inputs, build_date=BUILD_DATE)
    original = database.read_bytes()
    _write(gloss_dir / "word.jsonl", [records["word", "朋友"]])

    with pytest.raises(ValueError, match="word 你好 .* missing reviewed gloss record"):
        merge_gloss.merge_gloss(database, gloss_dir)
    assert database.read_bytes() == original

    with pytest.raises(ValueError, match="word 你好 .* missing reviewed gloss record"):
        merge_gloss.build_db(tmp_path, *ranked_inputs, build_date=BUILD_DATE)
    assert database.read_bytes() == original


def test_rebuild_without_gloss_files(tmp_path, translation_inputs):
    ranked_inputs, _, _ = translation_inputs
    database = merge_gloss.build_db(tmp_path / "plain", *ranked_inputs, build_date=BUILD_DATE)
    base = build_db.build_db(tmp_path / "base", *ranked_inputs, build_date=BUILD_DATE)
    assert database.read_bytes() == base.read_bytes()
