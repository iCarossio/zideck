from __future__ import annotations

import csv
import json
import sqlite3
from contextlib import closing
from datetime import date
from pathlib import Path

import pytest

from hanzi_tools import build_db, cedict, config, rank, readings, verify_content

FIXTURES = Path(__file__).parent / "fixtures" / "cedict"
CHARACTERS = ("你", "行", "宁", "花", "友")
WORDS = ("你", "朋友", "你好", "迷你", "花", "一点", "一点儿", "广州")
BUILD_DATE = date(2026, 12, 15)


@pytest.fixture(scope="module")
def inputs():
    return (
        CHARACTERS,
        WORDS,
        cedict.load(FIXTURES / "cedict.txt"),
        readings.load_unihan_mandarin(FIXTURES / "Unihan_Readings.txt"),
        rank.load_wordfreq_words(),
    )


@pytest.fixture
def database(tmp_path, inputs):
    return build_db.build_db(tmp_path, *inputs, build_date=BUILD_DATE)


def test_build_schema_and_exports(database):
    with closing(sqlite3.connect(database)) as db:
        assert db.execute("PRAGMA user_version").fetchone() == (1,)
        meta = dict(db.execute("SELECT key, value FROM meta"))
        assert meta["schema_version"] == "1"
        assert meta["build_date"] == "2026-12-15"
        assert meta["character_count"] == "5"
        assert meta["word_count"] == "8"
        assert meta["word_card_count"] == "6"
        assert any(
            source["name"] == "CC-CEDICT" and source["licence"] == "CC BY-SA 4.0"
            for source in json.loads(meta["sources"])
        )
        assert db.execute("SELECT COUNT(*) FROM category").fetchone() == (0,)
        assert db.execute("SELECT COUNT(*) FROM sentence").fetchone() == (0,)
        assert db.execute(
            "SELECT DISTINCT has_translations, category FROM word"
        ).fetchall() == [(0, None)]
        assert db.execute(
            "SELECT word, is_card FROM word WHERE length(word) = 1 ORDER BY rank"
        ).fetchall() == [("你", 0), ("花", 0)]

        assert db.execute("""
            SELECT wc.position, c.char
            FROM word_char AS wc JOIN word AS w ON w.id = wc.word_id
            LEFT JOIN character AS c ON c.id = wc.character_id
            WHERE w.word = '朋友' ORDER BY wc.position
        """).fetchall() == [(0, None), (1, "友")]

        assert db.execute("""
            SELECT p.pinyin, p.pinyin_marks, p.audio_key
            FROM pronunciation AS p JOIN character AS c ON c.id = p.item_id
            WHERE p.item_kind = 'character' AND c.char = '行' AND p.variety = 'standard'
            ORDER BY p.position
        """).fetchall() == [
            ("xing2", "xíng", "syl/xing2"),
            ("hang2", "háng", "syl/hang2"),
            ("heng2", "héng", "syl/heng2"),
        ]
        assert db.execute("""
            SELECT p.variety, p.pinyin, p.audio_key
            FROM pronunciation AS p JOIN word AS w ON w.id = p.item_id
            WHERE p.item_kind = 'word' AND w.word = '朋友' ORDER BY p.variety
        """).fetchall() == [
            ("full_tone", "peng2 you3", "var/full_tone/朋友"),
            ("standard", "peng2 you5", "word/朋友"),
        ]
        assert db.execute("""
            SELECT p.pinyin
            FROM pronunciation AS p JOIN character AS c ON c.id = p.item_id
            WHERE p.item_kind = 'character' AND c.char = '宁' AND p.variety = 'taiwan'
        """).fetchall() == []

        assert db.execute("""
            SELECT e.word, e.word_id IS NULL, e.en, COALESCE(g.text, e.en)
            FROM example_word AS e
            JOIN character AS c ON c.id = e.character_id
            LEFT JOIN gloss AS g ON g.item_kind = 'word' AND g.item_id = e.word_id
                AND g.lang = 'en' AND g.position = 0
            WHERE c.char = '你' ORDER BY e.position
        """).fetchall() == [
            ("你好", 0, None, "hello; hi"),
            ("迷你", 0, None, "(loanword) mini-; miniature; very small"),
            ("你们", 1, "you (plural)", "you (plural)"),
        ]
        assert db.execute("""
            SELECT g.kind, g.text FROM gloss AS g JOIN character AS c ON c.id = g.item_id
            WHERE g.item_kind = 'character' AND c.char = '花' AND g.lang = 'en'
            ORDER BY g.position LIMIT 2
        """).fetchall() == [("primary", "flower"), ("synonym", "blossom")]

    for filename, items in (("chars.tsv", CHARACTERS), ("words.tsv", WORDS)):
        with (database.parent / "items" / filename).open(encoding="utf-8", newline="") as file:
            exported = list(csv.DictReader(file, delimiter="\t"))
        assert [(row["rank"], row["item"]) for row in exported] == [
            (str(rank), item) for rank, item in enumerate(items, start=1)
        ]
        assert exported[0]["pinyin_marks"] == "nǐ"
        assert "you (informal" in exported[0]["en"]
        if filename == "chars.tsv":
            assert exported[1]["pinyin_marks"] == "xíng / háng / héng"
        else:
            assert exported[1]["pinyin_marks"] == "péng you"
            assert exported[1]["en"] == "friend"


def test_rebuild_is_byte_identical(database, tmp_path, inputs):
    rebuilt = build_db.build_db(tmp_path / "rebuild", *inputs, build_date=BUILD_DATE)
    assert database.read_bytes() == rebuilt.read_bytes()
    for name in ("chars.tsv", "words.tsv"):
        assert (database.parent / "items" / name).read_bytes() == (
            rebuilt.parent / "items" / name
        ).read_bytes()

    later = build_db.build_db(tmp_path / "later", *inputs, build_date=date(2026, 12, 16))
    assert database.read_bytes() != later.read_bytes()
    assert database.read_bytes().replace(b"2026-12-15", b"2026-12-16") == later.read_bytes()


def verify_fixture(database, dictionary):
    return verify_content.verify(
        database,
        expected_chars=len(CHARACTERS),
        expected_words=len(WORDS),
        dictionary=dictionary,
    )


def test_verify_enforces_min_three_or_usable_examples(database, inputs):
    dictionary = inputs[2]
    result = verify_fixture(database, dictionary)
    assert result.failures == []
    assert [(item.rank, item.char, len(item.examples), item.expected) for item in result.example_exceptions] == [
        (2, "行", 2, 2),
        (3, "宁", 0, 0),
        (4, "花", 1, 1),
        (5, "友", 1, 1),
    ]

    # Removing one example from a character with N < 3 still fails verification.
    with closing(sqlite3.connect(database)) as db, db:
        db.execute("DELETE FROM example_word WHERE character_id = 2 AND position = 1")
    failed = verify_fixture(database, dictionary)
    assert "character 行 has 1 example word(s), expected 2" in failed.failures


def test_verify_cli_writes_exception_report_and_kpi_count(database, tmp_path, monkeypatch, capsys):
    report = tmp_path / "example-exceptions.md"
    monkeypatch.setattr(config, "N_CHARS", len(CHARACTERS))
    monkeypatch.setattr(config, "N_WORDS", len(WORDS))
    exit_code = verify_content.main([
        "--database", str(database),
        "--cedict", str(FIXTURES / "cedict.txt"),
        "--report", str(report),
    ])
    captured = capsys.readouterr()
    assert exit_code == 0
    assert captured.out.splitlines() == ["KPI_COUNT examples short=4", "KPI_COUNT gloss_references=0"]
    assert captured.err == ""
    text = report.read_text(encoding="utf-8")
    assert "Characters with fewer than three example words in the database: 4." in text
    assert "| 3 | 宁 | 0/3 | 0 | none |" in text
    assert "| 2 | 行 | 2/3 | 2 | 行为, 行长 |" in text


@pytest.mark.parametrize(
    ("mutation", "failure"),
    [
        (
            "UPDATE word SET rank = 99 WHERE word = '朋友'",
            "word ranks must be consecutive",
        ),
        (
            "DELETE FROM pronunciation WHERE item_kind = 'character' AND item_id = 1",
            "character 你 has no valid standard pronunciation",
        ),
        (
            "DELETE FROM gloss WHERE item_kind = 'character' AND item_id = 1",
            "character 你 has no English gloss",
        ),
        (
            "UPDATE pronunciation SET pinyin = 'peng2', pinyin_marks = 'péng' "
            "WHERE item_kind = 'word' AND item_id = 2 AND variety = 'standard'",
            "word 朋友 standard pronunciation 0 must have 2 numbered syllable(s)",
        ),
        (
            "UPDATE pronunciation SET pinyin_marks = '' "
            "WHERE item_kind = 'word' AND item_id = 2 AND variety = 'standard'",
            "word 朋友 has inconsistent marked pinyin",
        ),
        (
            "UPDATE gloss SET text = 'see 廣州市|广州市[Guang3 zhou1 Shi4]' "
            "WHERE item_kind = 'word' AND item_id = 8",
            "word 广州 has no usable English gloss",
        ),
        (
            "INSERT INTO gloss VALUES ('word', 2, 'en', 'used for 師傅|师傅 (in Taiwan)', 'synonym', 1)",
            "word 朋友 English gloss 1 is unusable",
        ),
        (
            "INSERT INTO gloss VALUES ('word', 2, 'en', 'abbr. of 中國人民政治協商會議|中国人民政治协商会议[Zhong1 guo2 Ren2 min2 Zheng4 zhi4 Xie2 shang1 Hui4 yi4]', 'synonym', 1)",
            "word 朋友 English gloss 1 is unusable",
        ),
        (
            "UPDATE gloss SET text = 'dialectal equivalent of 什麼|什么[shen2 me5]' "
            "WHERE item_kind = 'character' AND item_id = 1 AND position = 0",
            "character 你 English gloss 0 is unusable",
        ),
        (
            "INSERT INTO gloss VALUES ('word', 2, 'en', 'just now (variant of 剛才|刚才[gang1 cai2])', 'synonym', 1)",
            "word 朋友 English gloss 1 is unusable",
        ),
        (
            "INSERT INTO gloss VALUES ('word', 2, 'en', 'friend', 'synonym', 1)",
            "word 朋友 has duplicate en gloss 1",
        ),
        (
            "UPDATE pronunciation SET pinyin = 'peng2 you5', pinyin_marks = 'péng you' "
            "WHERE item_kind = 'word' AND item_id = 2 AND variety = 'full_tone'",
            "word 朋友 full_tone duplicates a standard reading",
        ),
        (
            "UPDATE gloss SET item_id = 99 WHERE item_kind = 'word' AND item_id = 2",
            "Orphan gloss for word id 99",
        ),
        (
            "UPDATE word_char SET character_id = 99 WHERE word_id = 2 AND position = 0",
            "Orphan row in word_char",
        ),
        (
            "INSERT INTO sentence VALUES (1, '你好。', 'nǐ hǎo', 'Hello.', 'Bonjour.', 'Hola.')",
            "Orphan sentence for word id 1",
        ),
        (
            "UPDATE word SET word = '颜' WHERE word = '你'",
            "Single-character word 颜 is missing from the character deck",
        ),
        (
            "DELETE FROM example_word WHERE character_id = 1 AND position = 2",
            "character 你 has 2 example word(s), expected 3",
        ),
        (
            "INSERT INTO example_word VALUES (3, 0, '宁可', 'nìng kě', NULL, 'would rather')",
            "character 宁 has invalid example 0 (宁可)",
        ),
        (
            "UPDATE example_word SET en = 'hello; hi' WHERE word = '你们'",
            "character 你 example 2 (你们) has an incorrect English gloss",
        ),
    ],
)
def test_verify_rejects_broken_content(database, inputs, mutation, failure):
    with closing(sqlite3.connect(database)) as db, db:
        db.execute(mutation)
    assert any(line.startswith(failure) for line in verify_fixture(database, inputs[2]).failures)


def test_verify_missing_file_does_not_create_database(tmp_path, inputs):
    missing = tmp_path / "missing.sqlite"
    assert verify_fixture(missing, inputs[2]).failures
    assert not missing.exists()


def test_cross_reference_glosses_resolved_or_dropped_in_database(tmp_path, inputs):
    _, _, dictionary, mandarin, frequencies = inputs
    chars = ("啥",)
    words = ("啥", "哥们儿", "师父", "政协", "刚才", "香烟")
    db_path = build_db.build_db(
        tmp_path, chars, words, dictionary, mandarin, frequencies, build_date=BUILD_DATE
    )
    assert verify_content.verify(
        db_path, expected_chars=len(chars), expected_words=len(words), dictionary=dictionary
    ).failures == []
    with closing(sqlite3.connect(db_path)) as db:
        glosses = {}
        for item, text in db.execute("""
            SELECT COALESCE(c.char, w.word), g.text
            FROM gloss AS g
            LEFT JOIN character AS c ON g.item_kind = 'character' AND g.item_id = c.id
            LEFT JOIN word AS w ON g.item_kind = 'word' AND g.item_id = w.id
            WHERE g.lang = 'en'
            ORDER BY g.item_kind, g.item_id, g.position
        """):
            glosses.setdefault(item, []).append(text)
    assert glosses == {
        "啥": ["what?", "something; anything"],
        "哥们儿": ["(coll.) dude; buddy; bro"],
        "师父": ["master", "qualified worker"],
        "政协": ["CPPCC (Chinese People's Political Consultative Conference)"],
        "刚才": ["just now", "a moment ago"],
        "香烟": [
            "smoke from incense (burned as an offering to one's ancestors); (fig.) continuation of family line",
            "cigarette",
        ],
    }
