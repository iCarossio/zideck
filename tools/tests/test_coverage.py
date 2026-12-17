from __future__ import annotations

import sqlite3
from contextlib import closing
from pathlib import Path

import pytest

from hanzi_tools import config, coverage, rank, sources

FIXTURES = Path(__file__).parent / "fixtures" / "coverage"
JUNDA = FIXTURES / "junda_mo.html"
SUBTLEX_CHR = FIXTURES / rank.SUBTLEX_CHR_MEMBER
SUBTLEX_WF = FIXTURES / rank.SUBTLEX_WF_MEMBER


def test_load_junda() -> None:
    counts = coverage.load_junda(JUNDA)
    assert len(counts) == 50
    assert counts["的"] == 7_922_684
    assert counts["里"] == 537_795
    assert sum(counts.values()) == 59_053_579


@pytest.mark.parametrize(
    ("path", "single_char", "first", "last", "total"),
    [
        (SUBTLEX_CHR, True, ("我", 2_058_980), ("样", 161_409), 21_791_485),
        (SUBTLEX_WF, False, ("的", 1_682_530), ("看", 102_546), 15_737_537),
    ],
)
def test_load_subtlex(path, single_char, first, last, total) -> None:
    counts = rank.load_subtlex(path, single_char=single_char)
    assert len(counts) == 50
    assert counts[first[0]] == first[1]
    assert counts[last[0]] == last[1]
    assert sum(counts.values()) == total


def test_coverage_counts_unique_items_against_all_tokens() -> None:
    counts = coverage.load_junda(JUNDA)
    first_three = {item: counts[item] for item in ("的", "一", "是")}
    assert coverage.coverage(["的", "是", "是", "里"], first_three) == pytest.approx(
        (7_922_684 + 2_615_490) / (7_922_684 + 3_050_722 + 2_615_490)
    )
    assert coverage.coverage([], first_three) == 0


def test_wordfreq_reference_includes_han_outside_the_ranking_range() -> None:
    words = coverage.load_wordfreq_corpus()
    assert len(words) == 297_112
    assert "nba" not in words
    assert "𥬠" in words
    assert "〇" in words

    chars = coverage.wordfreq_character_frequencies(words)
    assert chars["𥬠"] == words["𥬠"]
    assert chars["〇"] == words["〇"]
    sample = {word: words[word] for word in ("哈哈", "哈哈哈")}
    assert coverage.wordfreq_character_frequencies(sample) == {
        "哈": pytest.approx(2 * words["哈哈"] + 3 * words["哈哈哈"])
    }


def test_corpus_curve_uses_frequency_order_and_first_rank_to_reach_target() -> None:
    counts = coverage.load_junda(JUNDA)
    last_three = {item: counts[item] for item in ("里", "作", "后")}
    shares, ranks = coverage.corpus_tables([1, 2, 3], {"Jun Da": last_three})
    assert "| 1 | 34.56% |" in shares
    assert "| 3 | 100.00% |" in shares
    assert "| 95% | 3 |" in ranks


def make_deck(db_path: Path, characters: list[str], words: list[str]) -> None:
    with closing(sqlite3.connect(db_path)) as db, db:
        db.execute("CREATE TABLE character (char TEXT UNIQUE, rank INTEGER UNIQUE)")
        db.execute("CREATE TABLE word (word TEXT UNIQUE, rank INTEGER UNIQUE, is_card INTEGER)")
        db.executemany("INSERT INTO character VALUES (?, ?)", reversed([
            (item, position) for position, item in enumerate(characters, start=1)
        ]))
        db.executemany("INSERT INTO word VALUES (?, ?, ?)", reversed([
            (item, position, len(item) > 1) for position, item in enumerate(words, start=1)
        ]))


def test_database_takes_precedence_in_rank_order(tmp_path, monkeypatch) -> None:
    db_path = tmp_path / "content.sqlite"
    make_deck(db_path, ["的", "一"], ["的", "没有"])

    def unexpected_fallback(**kwargs):
        pytest.fail("The database should supply the deck")

    monkeypatch.setattr(rank, "characters", unexpected_fallback)
    monkeypatch.setattr(rank, "words", unexpected_fallback)
    deck = coverage.load_deck(db_path)
    assert deck.characters == ("的", "一")
    assert deck.words == ("的", "没有")
    assert deck.source == "Content/content.sqlite"


def test_missing_database_uses_rankings(tmp_path, monkeypatch) -> None:
    db_path = tmp_path / "content.sqlite"
    rank_fixtures = FIXTURES.parent / "rank"
    source_paths = {
        "subtlex_chr": SUBTLEX_CHR,
        "subtlex_wf": SUBTLEX_WF,
        "unihan": rank_fixtures / "Unihan_Readings_matched.txt",
        "cedict": rank_fixtures / "cedict_matched.txt",
    }
    monkeypatch.setattr(sources, "fetch", source_paths.__getitem__)
    deck = coverage.load_deck(db_path)
    assert deck.source == "rank.characters() and rank.words()"
    assert deck.characters[0] == "的"
    assert deck.words[0] == "的"
    assert "没有" in deck.words
    assert not db_path.exists()


@pytest.mark.parametrize(
    ("missing_char", "missing_word", "status", "char_share", "word_share"),
    [
        (None, None, 0, "100.00%", "100.00%"),
        ("的", None, 1, "86.58%", "100.00%"),
        (None, "的", 1, "100.00%", "89.31%"),
    ],
)
def test_check_uses_database_against_full_fixture_corpora(
    tmp_path, monkeypatch, capsys, missing_char, missing_word, status, char_share, word_share
) -> None:
    db_path = tmp_path / "content.sqlite"
    make_deck(
        db_path,
        [item for item in coverage.load_junda(JUNDA) if item != missing_char],
        [item for item in rank.load_subtlex(SUBTLEX_WF) if item != missing_word],
    )
    monkeypatch.setattr(config, "CONTENT_DB", db_path)
    source_paths = {"subtlex_chr": SUBTLEX_CHR, "subtlex_wf": SUBTLEX_WF, "junda": JUNDA}
    monkeypatch.setattr(sources, "fetch", source_paths.__getitem__)
    monkeypatch.setattr(config, "ROOT", tmp_path)
    docs = tmp_path / "docs"
    docs.mkdir()
    report_path = docs / "coverage.md"

    assert coverage.main(["--check"]) == status
    output = capsys.readouterr().out
    assert "Content/content.sqlite" in output
    assert f"**{char_share}** (target ≥ 99.5%)" in output
    assert f"**{word_share}** (target ≥ 95%)" in output
    assert not report_path.exists()

    assert coverage.main([]) == status
    report = report_path.read_text(encoding="utf-8")
    assert report.index("## Shipped deck (K2)") < report.index("## Corpus curves")
    _, char_ranks = report.split("### Character ranks needed by coverage", 1)
    char_ranks, word_curves = char_ranks.split("### Words by corpus rank", 1)
    assert "| 99.8% | 50 | 50 | 3,535 |" in char_ranks
    _, word_ranks = word_curves.split("### Word ranks needed by coverage", 1)
    assert "| 98% | 48 | 52,422 |" in word_ranks
