"""Tests for the character parts extraction from Make Me a Hanzi and CJKVI IDS."""

from __future__ import annotations

import sqlite3
import unicodedata
from contextlib import closing

import pytest

from hanzi_tools import config, parts

# Lines copied byte for byte from the pinned sources (makemeahanzi bddc96d, cjkvi-ids 86b4d16).
DICTIONARY = [
    '{"character":"什","definition":"what? mixed, miscellaneous","pinyin":["shén"],"decomposition":"⿰亻十","etymology":{"type":"ideographic","hint":"A file of ten 十 people 亻"},"radical":"亻","matches":[[0],[0],[1],[1]]}',
    '{"character":"亻","definition":"man, person; people","pinyin":["rén"],"decomposition":"？","etymology":{"type":"ideographic","hint":"Visual abbreviation of 人"},"radical":"亻","matches":[null,null]}',
    '{"character":"十","definition":"ten, tenth; complete; perfect","pinyin":["shí"],"decomposition":"⿻一丨","radical":"十","matches":[[0],[1]]}',
    '{"character":"冖","definition":"cover","pinyin":["mì"],"decomposition":"？","etymology":{"type":"pictographic","hint":"A cover-cloth"},"radical":"冖","matches":[null,null]}',
    '{"character":"右","definition":"right; right-wing","pinyin":["yòu"],"decomposition":"⿸？口","radical":"口","matches":[null,null,[1],[1],[1]]}',
    '{"character":"不","definition":"no, not, un-; negative prefix","pinyin":["bù"],"decomposition":"⿱一？","etymology":{"type":"ideographic","hint":"A bird flying toward the sky 一"},"radical":"一","matches":[[0],null,null,null]}',
    '{"character":"士","definition":"scholar, gentleman; soldier","pinyin":["shì"],"decomposition":"？","radical":"士","matches":[null,null,null]}',
    '{"character":"学","definition":"learning, knowledge, science; to study, to go to school; -ology","pinyin":["xué"],"decomposition":"⿱⿱⺍冖子","etymology":{"type":"ideographic","hint":"A building 冖 where children 子 study; ⺍ provides the pronunciation"},"radical":"子","matches":[[0,0],[0,0],[0,0],[0,1],[0,1],[1],[1],[1]]}',
    '{"character":"垂","definition":"to hang, to dangle; to hand down, to bequeath; almost, near","pinyin":["chuí"],"decomposition":"⿻⿱？士卄","etymology":{"type":"pictographic","hint":"A tree with drooping branches"},"radical":"土","matches":[null,null,[0,1],[1],[1],[1],[0,1],[0,1]]}',
    '{"character":"面","definition":"face; surface, side; plane, dimension","pinyin":["miàn"],"decomposition":"⿱？？","etymology":{"type":"pictographic","hint":"A person\'s face"},"radical":"面","matches":[null,null,null,null,null,null,null,null,null]}',
]
IDS = [
    "U+4E0D\t不\t⿱一③\n",
    "U+4EBB\t亻\t亻\n",
    "U+5196\t冖\t冖\n",
    "U+53F3\t右\t⿸𠂇口\n",
    "U+58EB\t士\t⿱十一\n",
    "U+5782\t垂\t⿳丿⑥一\n",
    "U+9762\t面\t⿱丆囬\n",
    "U+7950\t祐\t⿰礻右[GTJ]\t⿰示右[K]\n",
]
# Unihan 18.0.0 kDefinition values.
UNIHAN = {"口": "mouth; open end; entrance, gate", "礻": "cult; radical number 113"}


@pytest.mark.parametrize(
    ("char", "expected"),
    [
        ("什", [("亻", "man, person; people"), ("十", "ten, tenth; complete; perfect")]),
        ("冖", [("冖", "pictograph: A cover-cloth")]),
        ("亻", [("亻", "ideograph: Visual abbreviation of 人")]),
        ("右", [("𠂇", "component"), ("口", "mouth; open end; entrance, gate")]),
        ("不", [("不", "ideograph: A bird flying toward the sky 一")]),
        ("士", [("十", "ten, tenth; complete; perfect"), ("一", "component")]),
        ("学", [("⺍", "small"), ("冖", "cover"), ("子", "component")]),
        ("祐", [("礻", "cult; radical number 113"), ("右", "right; right-wing")]),
        ("面", [("面", "pictograph: A person's face")]),
        ("垂", [("垂", "pictograph: A tree with drooping branches")]),
    ],
    ids=[
        "leaves-with-meanings", "pictograph", "basic-ideograph", "partial-ids-fallback",
        "partial-ids-basic", "unknown-ids-fallback", "nested-ids", "off-deck-fallback",
        "pictograph-keeps-hint", "incomplete-ids-basic",
    ],
)
def test_character_parts(char: str, expected: list[tuple[str, str]]) -> None:
    dictionary = parts.parse_dictionary(DICTIONARY)
    ids = parts.parse_ids(IDS)
    assert parts.character_parts(char, dictionary, ids, UNIHAN) == expected


@pytest.mark.parametrize(
    ("part", "expected"),
    [("⺈", "knife"), ("⺊", "divination"), ("⻗", "rain"), ("⽔", "water"), ("㇇", "stroke")],
)
def test_part_meaning_falls_back_to_unicode_name(part: str, expected: str) -> None:
    assert parts.part_meaning(part, {}, {}) == expected


def test_every_deck_and_example_character_has_parts(capsys: pytest.CaptureFixture[str]) -> None:
    with closing(sqlite3.connect(f"file:{config.CONTENT_DB}?mode=ro", uri=True)) as connection:
        deck = {char for char, in connection.execute("SELECT char FROM character")}
        examples = connection.execute("""
            SELECT word FROM example_word
            UNION SELECT hanzi FROM sentence
            UNION SELECT word FROM word
        """)
        required = deck | {
            char
            for text, in examples
            for char in text
            if unicodedata.name(char, "").startswith(("CJK UNIFIED IDEOGRAPH-", "CJK COMPATIBILITY IDEOGRAPH-"))
        }
    with closing(sqlite3.connect(f"file:{parts.DATABASE}?mode=ro", uri=True)) as connection:
        covered = {row[0] for row in connection.execute("SELECT DISTINCT char FROM char_part")}
        defined = {row[0] for row in connection.execute("SELECT char FROM char_def")}
        lone_leaves = connection.execute(
            "SELECT char, min(part) FROM char_part GROUP BY char HAVING count(*) = 1 AND min(part) != char"
        ).fetchall()
        empty_meanings = connection.execute(
            "SELECT char, part FROM char_part WHERE trim(meaning) = ''"
        ).fetchall()
        pinned = {
            char: [row[0] for row in connection.execute(
                "SELECT part FROM char_part WHERE char = ? ORDER BY position", (char,)
            )]
            for char in ("什", "生", "学")
        }
    missing = required - (covered & defined)
    with capsys.disabled():
        print(f"\nparts coverage: {len(required) - len(missing)}/{len(required)} characters "
              f"({len(deck)} deck, {len(required - deck)} off-deck)")
    assert not missing, sorted(missing)
    assert not lone_leaves, lone_leaves
    assert not empty_meanings, empty_meanings
    assert pinned == {"什": ["亻", "十"], "生": ["一", "土"], "学": ["⺍", "冖", "子"]}
