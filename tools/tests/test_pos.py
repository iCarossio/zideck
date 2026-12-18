"""Coverage of parts of speech in the shipped word deck."""

import sqlite3
from contextlib import closing

import pytest

from hanzi_tools import config, parts, pos


def test_word_card_pos_coverage(capsys: pytest.CaptureFixture[str]) -> None:
    with closing(sqlite3.connect(f"{config.CONTENT_DB.as_uri()}?mode=ro", uri=True)) as connection:
        connection.execute("ATTACH DATABASE ? AS parts", (f"{parts.DATABASE.as_uri()}?mode=ro",))
        total, tagged = connection.execute(
            """
            SELECT COUNT(*), COUNT(pos.tag)
            FROM word
            LEFT JOIN parts.pos ON pos.text = word.word
            WHERE word.is_card = 1
            """
        ).fetchone()
    assert total > 0
    coverage = tagged / total
    with capsys.disabled():
        print(f"\nword card POS coverage: {tagged}/{total} ({coverage:.2%})")
    assert coverage >= 0.95


@pytest.mark.parametrize(
    ("tag", "expected"),
    [
        ("r", "pronoun"),
        ("vn", "verb"),
        ("nrt", "noun"),
        ("ad", "adverb"),
        ("mq", "numeral and measure word"),
        ("x", None),
        ("eng", None),
    ],
)
def test_label_uses_longest_listed_prefix(tag: str, expected: str | None) -> None:
    assert pos.label(tag) == expected


@pytest.mark.parametrize(
    ("text", "jieba_lines", "expected"),
    [
        ("什么", ["什么 59317 r"], "pronoun"),
        ("学生", ["学生 30776 n"], "noun"),
        ("李白", ["李白 374 nr"], "noun"),
        ("德国", ["德国 9604 ns"], "noun"),
        ("好", ["好 92543 a"], "adjective"),
        ("行", ["行 10 n", "行 20 v", "行 20 a"], "verb"),
        ("爱上", ["爱 14878 v", "上 258101 f"], None),
    ],
)
def test_tag_for_uses_most_frequent_entry_of_whole_spelling(
    text: str, jieba_lines: list[str], expected: str | None
) -> None:
    assert pos.tag_for(text, pos.parse_dictionary(jieba_lines)) == expected


def test_stored_tags_have_no_proper_noun_labels() -> None:
    with closing(sqlite3.connect(f"{parts.DATABASE.as_uri()}?mode=ro", uri=True)) as connection:
        labels = {tag for tag, in connection.execute("SELECT DISTINCT tag FROM pos")}
    assert not labels & {"name", "place name", "organization"}
