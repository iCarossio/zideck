"""Measure deck coverage and report corpus-native frequency curves."""

from __future__ import annotations

import argparse
import re
import sqlite3
import sys
import unicodedata
from bisect import bisect_left
from collections import defaultdict
from collections.abc import Iterable, Mapping, Sequence
from contextlib import closing
from dataclasses import dataclass
from itertools import accumulate
from pathlib import Path

from wordfreq import get_frequency_dict

from . import config, rank, sources

CHAR_MARKS = (1_000, 2_000, 2_500, 3_000, 3_500, config.N_CHARS)
WORD_MARKS = (1_000, 2_000, 3_000, 5_000, 8_000, config.N_WORDS)
CHAR_CURVE_MARKS = tuple(sorted(set(range(500, 5_001, 500)) | set(CHAR_MARKS)))
WORD_CURVE_MARKS = tuple(sorted(
    {500, 4_000, 6_000, 10_000, 15_000, 20_000, 30_000} | set(WORD_MARKS)
))
TARGETS = (0.95, 0.98, 0.99, 0.995, 0.998, 0.999)
CHAR_MIN = 0.995
WORD_MIN = 0.95

JUN_DA = "Jun Da (written)"
SUBTLEX = "SUBTLEX-CH (spoken)"
WORDFREQ = "wordfreq (blend)"

Frequencies = Mapping[str, int | float]


@dataclass(frozen=True)
class Deck:
    characters: tuple[str, ...]
    words: tuple[str, ...]
    source: str


def is_han_character(char: str) -> bool:
    return char == "〇" or unicodedata.name(char, "").startswith(
        ("CJK UNIFIED IDEOGRAPH-", "CJK COMPATIBILITY IDEOGRAPH-")
    )


def load_wordfreq_corpus() -> dict[str, float]:
    """Load the full Han-only reference list, including ideograph extensions."""
    raw = get_frequency_dict("zh", wordlist="large")
    return {
        word: freq
        for word, freq in raw.items()
        if freq > 0 and word and all(is_han_character(char) for char in word)
    }


def wordfreq_character_frequencies(words: Mapping[str, float]) -> dict[str, float]:
    """Sum word frequency once per character occurrence in the reference list."""
    counts: defaultdict[str, float] = defaultdict(float)
    for word, freq in words.items():
        for char in word:
            counts[char] += freq
    return dict(counts)


def load_junda(path: Path) -> dict[str, int]:
    """Read Han character counts from the Jun Da Modern Chinese list."""
    data = path.read_bytes().decode("gb18030")
    block = re.search(r"<pre\b[^>]*>(.*?)</pre>", data, re.IGNORECASE | re.DOTALL)
    if block is None:
        raise ValueError(f"No Jun Da frequency table in {path}")

    counts: dict[str, int] = {}
    for row in re.split(r"<br\s*/?>", block[1], flags=re.IGNORECASE):
        if not row.strip():
            continue
        _, item, count, *_ = row.split("\t")
        if len(item) == 1 and is_han_character(item):
            counts[item] = counts.get(item, 0) + int(count)
    return counts


def load_deck(
    db_path: Path,
    *,
    wordfreq_words: Frequencies | None = None,
    subtlex_chr_path: Path | None = None,
    subtlex_wf_path: Path | None = None,
) -> Deck:
    """Read the content database in rank order, or use the blended rankings."""
    if db_path.exists():
        with closing(sqlite3.connect(f"{db_path.resolve().as_uri()}?mode=ro", uri=True)) as db:
            with db:
                db.execute("BEGIN")
                characters = tuple(
                    char for (char,) in db.execute("SELECT char FROM character ORDER BY rank")
                )
                words = tuple(word for (word,) in db.execute("SELECT word FROM word ORDER BY rank"))
        return Deck(characters, words, "Content/content.sqlite")

    if wordfreq_words is None:
        wordfreq_words = rank.load_wordfreq_words()
    ranked_chars = rank.characters(
        wordfreq_words=wordfreq_words, subtlex_chr_path=subtlex_chr_path
    )
    characters = tuple(char for _, char, _ in ranked_chars)
    ranked_words = rank.words(
        deck_chars=characters, wordfreq_words=wordfreq_words, subtlex_wf_path=subtlex_wf_path
    )
    words = tuple(word for _, word, _ in ranked_words)
    return Deck(characters, words, "rank.characters() and rank.words()")


def corpus_total(corpus: Frequencies) -> int | float:
    total = sum(corpus.values())
    if total <= 0:
        raise ValueError("Reference corpus has no token mass")
    return total


def coverage(items: Iterable[str], corpus: Frequencies) -> float:
    """Return the share of all corpus tokens represented by the given items."""
    covered = sum(corpus.get(item, 0) for item in set(items))
    return covered / corpus_total(corpus)


def markdown_table(headers: Sequence[str], rows: Iterable[Sequence[str]]) -> str:
    def line(cells: Iterable[str]) -> str:
        return "| " + " | ".join(cells) + " |"

    return "\n".join([line(headers), line(["---"] * len(headers)), *(line(row) for row in rows)])


def deck_table(
    items: Sequence[str], marks: Sequence[int], corpora: Mapping[str, Frequencies]
) -> str:
    rows = []
    for n in marks:
        prefix = items[:n]
        shares = [
            f"{coverage(prefix, corpus):.2%}" if n <= len(items) else "—"
            for corpus in corpora.values()
        ]
        rows.append((f"{n:,}", *shares))
    return markdown_table(("First N", *corpora), rows)


def corpus_tables(marks: Sequence[int], corpora: Mapping[str, Frequencies]) -> tuple[str, str]:
    totals = [corpus_total(corpus) for corpus in corpora.values()]
    curves = [list(accumulate(sorted(corpus.values(), reverse=True))) for corpus in corpora.values()]
    share_rows = []
    for n in marks:
        shares = [
            f"{curve[n - 1] / total:.2%}" if n <= len(curve) else "—"
            for curve, total in zip(curves, totals)
        ]
        share_rows.append((f"{n:,}", *shares))
    rank_rows = []
    for target in TARGETS:
        row = [f"{target:.1%}".replace(".0%", "%")]
        for curve, total in zip(curves, totals):
            reached = bisect_left(curve, target * total)
            row.append(f"{reached + 1:,}" if reached < len(curve) else "—")
        rank_rows.append(row)
    return (
        markdown_table(("Top N", *corpora), share_rows),
        markdown_table(("Coverage", *corpora), rank_rows),
    )


def main(argv: Sequence[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        prog="python -m hanzi_tools.coverage",
        description="Measure deck coverage and write docs/coverage.md.",
    )
    parser.add_argument("--check", action="store_true", help="Check K2 without writing the report.")
    args = parser.parse_args(argv)

    wordfreq = load_wordfreq_corpus()
    subtlex_chr = sources.fetch("subtlex_chr")
    subtlex_wf = sources.fetch("subtlex_wf")
    deck = load_deck(config.CONTENT_DB, subtlex_chr_path=subtlex_chr, subtlex_wf_path=subtlex_wf)
    junda = load_junda(sources.fetch("junda"))
    spoken_chars = rank.load_subtlex(subtlex_chr, member=rank.SUBTLEX_CHR_MEMBER, single_char=True)
    spoken_words = rank.load_subtlex(subtlex_wf, member=rank.SUBTLEX_WF_MEMBER)

    char_share = coverage(deck.characters, junda)
    word_share = coverage(deck.words, spoken_words)
    passed = char_share >= CHAR_MIN and word_share >= WORD_MIN
    result = "PASS" if passed else "FAIL (blocker)"
    deck_chars = {JUN_DA: junda, SUBTLEX: spoken_chars}
    deck_words = {SUBTLEX: spoken_words, WORDFREQ: wordfreq}
    shipped = "\n\n".join((
        "## Shipped deck (K2)",
        f"Deck source: `{deck.source}`.",
        "Coverage is the share of all Han-only token mass in each reference list covered "
        "by the deck. Prefixes use deck rank. Before the database is built, the blended "
        "rankings provide a provisional measurement.",
        f"- Jun Da characters ({len(deck.characters):,} entries): "
        f"**{char_share:.2%}** (target ≥ {CHAR_MIN:.1%}).\n"
        f"- SUBTLEX-CH words ({len(deck.words):,} entries): "
        f"**{word_share:.2%}** (target ≥ {WORD_MIN:.0%}).",
        f"K2: **{result}**.",
        "### Characters",
        deck_table(deck.characters, CHAR_MARKS, deck_chars),
        "### Words",
        deck_table(deck.words, WORD_MARKS, deck_words),
    ))
    print(shipped)

    if not args.check:
        char_curve, char_ranks = corpus_tables(CHAR_CURVE_MARKS, {
            JUN_DA: junda, SUBTLEX: spoken_chars,
            WORDFREQ: wordfreq_character_frequencies(wordfreq),
        })
        word_curve, word_ranks = corpus_tables(WORD_CURVE_MARKS, deck_words)
        report = "\n\n".join((
            "# Coverage report",
            shipped,
            "## Corpus curves",
            "Each corpus is ranked by its own token frequencies. These curves provide "
            "context for the deck sizes. The wordfreq character curve counts every "
            "character occurrence in each Han-only word, weighted by word frequency.",
            "### Characters by corpus rank",
            char_curve,
            "### Character ranks needed by coverage",
            char_ranks,
            "### Words by corpus rank",
            word_curve,
            "### Word ranks needed by coverage",
            word_ranks,
            "Sources: [Jun Da](https://lingua.mtsu.edu/chinese-computing/statistics/char/list.php?Which=MO), "
            "[SUBTLEX-CH](https://www.ugent.be/pp/experimentele-psychologie/en/research/documents/subtlexch), "
            "[wordfreq 3.1.1](https://pypi.org/project/wordfreq/3.1.1/).",
        ))
        (config.ROOT / "docs" / "coverage.md").write_text(report + "\n", encoding="utf-8")

    return 0 if passed else 1


if __name__ == "__main__":
    sys.exit(main())
