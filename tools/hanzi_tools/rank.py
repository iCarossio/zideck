"""Blended character and word rankings with official-list and CC-CEDICT filters."""

from __future__ import annotations

import argparse
import gzip
import re
import sys
import zipfile
from collections.abc import Collection, Iterable, Mapping, Sequence
from dataclasses import dataclass
from pathlib import Path

from wordfreq import get_frequency_dict

from . import config, sources

HAN_RE = re.compile(r"[\u4e00-\u9fff]+")
CEDICT_LINE_RE = re.compile(r"^(\S+)\s+(\S+)\s+\[([^\]]+)\]\s+/(.+)/\s*$")
UNIHAN_READINGS_MEMBER = "Unihan_Readings.txt"
SUBTLEX_CHR_MEMBER = "SUBTLEX-CH-CHR"
SUBTLEX_WF_MEMBER = "SUBTLEX-CH-WF"
TRADITIONAL_FORBIDDEN: tuple[str, ...] = ("國", "們", "這")


def is_han_only(text: str) -> bool:
    """Return True if ``text`` is non-empty and consists only of CJK unified ideographs (U+4E00-U+9FFF)."""
    return bool(HAN_RE.fullmatch(text))


def normalise(frequencies: Mapping[str, float | int]) -> dict[str, float]:
    """Normalise a positive frequency mapping so its values sum to 1.0."""
    positive: dict[str, float] = {}
    for item, raw_value in frequencies.items():
        value = float(raw_value)
        if value < 0:
            raise ValueError(f"Negative frequency for {item!r}: {value}")
        if value > 0:
            positive[item] = value

    total = sum(positive.values())
    if total == 0.0:
        return {}
    return {item: value / total for item, value in positive.items()}


def blend(
    left: Mapping[str, float],
    right: Mapping[str, float],
    *,
    candidates: Iterable[str] | None = None,
) -> dict[str, float]:
    """Compute the sum of two normalised frequency mappings (0.0 when absent)."""
    pool = set(left) | set(right)
    if candidates is not None:
        pool &= set(candidates)
    return {item: left.get(item, 0.0) + right.get(item, 0.0) for item in pool}


def rank_items(
    scores: Mapping[str, float],
    n: int | None = None,
) -> list[tuple[int, str, float]]:
    """Sort items by score descending, then item ascending, returning 1-based ``(rank, item, score)`` tuples."""
    if n is not None and n < 0:
        raise ValueError(f"n must be non-negative, got {n}")
    ordered = sorted(scores.items(), key=lambda pair: (-pair[1], pair[0]))
    if n is not None:
        ordered = ordered[:n]
    return [(rank, item, score) for rank, (item, score) in enumerate(ordered, start=1)]


def load_wordfreq_words() -> dict[str, float]:
    """Load Han-only Chinese word frequencies from ``wordfreq`` (``zh``, ``large``)."""
    raw = get_frequency_dict("zh", wordlist="large")
    return {word: float(freq) for word, freq in raw.items() if is_han_only(word) and freq > 0}


def wordfreq_char_frequencies(word_frequencies: Mapping[str, float]) -> dict[str, float]:
    """Derive character frequencies by summing each Han-only word's frequency once per character occurrence."""
    char_freqs: dict[str, float] = {}
    for word, raw_freq in word_frequencies.items():
        freq = float(raw_freq)
        if freq <= 0 or not is_han_only(word):
            continue
        for ch in word:
            char_freqs[ch] = char_freqs.get(ch, 0.0) + freq
    return char_freqs


def _read_subtlex_text(path: Path, member: str | None = None) -> str:
    """Read GB18030 text from a SUBTLEX-CH zip archive or plain text file."""
    if zipfile.is_zipfile(path):
        with zipfile.ZipFile(path) as archive:
            target = member
            if target is None:
                text_members = [
                    name
                    for name in archive.namelist()
                    if not name.endswith("/") and not name.lower().endswith(".xlsx")
                ]
                if len(text_members) != 1:
                    raise ValueError(
                        f"Expected 1 text member in {path}, found: {archive.namelist()}"
                    )
                target = text_members[0]
            return archive.read(target).decode("gb18030")
    return path.read_bytes().decode("gb18030")


def load_subtlex(
    path: Path,
    *,
    member: str | None = None,
    single_char: bool = False,
) -> dict[str, int]:
    """Read Han-only item counts from a SUBTLEX-CH text file or zip archive."""
    lines = _read_subtlex_text(path, member=member).splitlines()
    counts: dict[str, int] = {}
    for line_index, line in enumerate(lines[2:], start=2):
        if not line.strip():
            continue
        parts = line.split("\t")
        if len(parts) < 2:
            continue
        item = parts[0]
        if line_index == 2 and item in {"Character", "Word"}:
            continue
        if not is_han_only(item):
            continue
        if single_char and len(item) != 1:
            continue
        count = int(parts[1])
        if count > 0:
            counts[item] = counts.get(item, 0) + count
    return counts


def load_unihan_tghz2013(path: Path | None = None) -> set[str]:
    """Load the official 通用规范汉字表 character set (Unihan ``kTGHZ2013`` entries)."""
    source_path = sources.fetch("unihan") if path is None else path
    if zipfile.is_zipfile(source_path):
        with zipfile.ZipFile(source_path) as archive:
            text = archive.read(UNIHAN_READINGS_MEMBER).decode("utf-8")
    else:
        text = source_path.read_text(encoding="utf-8")

    official: set[str] = set()
    for line in text.splitlines():
        if not line or line.startswith("#"):
            continue
        parts = line.split("\t")
        if len(parts) >= 3 and parts[1] == "kTGHZ2013":
            codepoint = parts[0]
            if not codepoint.startswith("U+"):
                continue
            official.add(chr(int(codepoint[2:], 16)))
    return official


def load_cedict_headwords(path: Path | None = None) -> set[str]:
    """Read simplified headwords from CC-CEDICT (lines ``trad simp [pinyin] /.../``)."""
    source_path = sources.fetch("cedict") if path is None else path
    if source_path.suffix == ".gz":
        with gzip.open(source_path, "rt", encoding="utf-8") as handle:
            lines = handle.read().splitlines()
    else:
        lines = source_path.read_text(encoding="utf-8").splitlines()

    headwords: set[str] = set()
    for line in lines:
        stripped = line.strip()
        if not stripped or stripped.startswith("#"):
            continue
        match = CEDICT_LINE_RE.match(stripped)
        if match is not None:
            headwords.add(match.group(2))
    return headwords


def characters(
    n: int = config.N_CHARS,
    *,
    wordfreq_words: Mapping[str, float] | None = None,
    subtlex_chr_path: Path | None = None,
    unihan_path: Path | None = None,
    official_chars: Collection[str] | None = None,
) -> list[tuple[int, str, float]]:
    """Return the top ``n`` ranked characters as ``(rank, char, score)`` tuples.

    Score is the sum of each character's normalised frequency share in
    ``wordfreq`` and ``SUBTLEX-CH-CHR`` (0.0 when absent), restricted to characters
    in Unihan ``kTGHZ2013`` (通用规范汉字表).
    """
    if n < 0:
        raise ValueError(f"n must be non-negative, got {n}")

    wf_words = load_wordfreq_words() if wordfreq_words is None else wordfreq_words
    wf_char_shares = normalise(wordfreq_char_frequencies(wf_words))

    sub_path = sources.fetch("subtlex_chr") if subtlex_chr_path is None else subtlex_chr_path
    sub_char_shares = normalise(
        load_subtlex(sub_path, member=SUBTLEX_CHR_MEMBER, single_char=True)
    )

    official = load_unihan_tghz2013(unihan_path) if official_chars is None else official_chars
    scores = blend(wf_char_shares, sub_char_shares, candidates=official)
    return rank_items(scores, n=n)


def words(
    n: int = config.N_WORDS,
    *,
    deck_chars: Collection[str] | None = None,
    wordfreq_words: Mapping[str, float] | None = None,
    subtlex_wf_path: Path | None = None,
    subtlex_chr_path: Path | None = None,
    unihan_path: Path | None = None,
    cedict_path: Path | None = None,
    cedict_headwords: Collection[str] | None = None,
) -> list[tuple[int, str, float]]:
    """Return the top ``n`` ranked words as ``(rank, word, score)`` tuples.

    Candidates are the union of Han-only words from ``wordfreq`` and ``SUBTLEX-CH-WF``,
    kept only when the word is a single character in the character deck or a
    multi-character word with a CC-CEDICT simplified headword. Score is the sum of
    each word's normalised frequency share in ``wordfreq`` and ``SUBTLEX-CH-WF``
    (0.0 when absent).
    """
    if n < 0:
        raise ValueError(f"n must be non-negative, got {n}")

    raw_wf_words = load_wordfreq_words() if wordfreq_words is None else wordfreq_words
    wf_han_words = {
        word: float(freq)
        for word, freq in raw_wf_words.items()
        if is_han_only(word) and freq > 0
    }
    wf_word_shares = normalise(wf_han_words)

    if deck_chars is None:
        deck_set = {
            ch
            for _, ch, _ in characters(
                config.N_CHARS,
                wordfreq_words=wf_han_words,
                subtlex_chr_path=subtlex_chr_path,
                unihan_path=unihan_path,
            )
        }
    else:
        deck_set = set(deck_chars)

    sub_path = sources.fetch("subtlex_wf") if subtlex_wf_path is None else subtlex_wf_path
    sub_word_shares = normalise(load_subtlex(sub_path, member=SUBTLEX_WF_MEMBER))
    cedict_set = (
        load_cedict_headwords(cedict_path)
        if cedict_headwords is None
        else set(cedict_headwords)
    )

    candidates = {
        word
        for word in (set(wf_word_shares) | set(sub_word_shares))
        if (len(word) == 1 and word in deck_set)
        or (len(word) > 1 and word in cedict_set)
    }
    scores = blend(wf_word_shares, sub_word_shares, candidates=candidates)
    return rank_items(scores, n=n)


@dataclass(frozen=True)
class RankCheckReport:
    """Summary and validation results for a character and word ranking freeze."""

    expected_chars: int
    expected_words: int
    gloss_word_rank_max: int
    char_count: int
    distinct_char_count: int
    word_count: int
    distinct_word_count: int
    single_char_word_count: int
    word_card_count: int
    word_cards_within_gloss_rank: int
    words_outside_deck: tuple[str, ...]
    single_char_words_not_in_deck: tuple[str, ...]
    traditional_present: tuple[str, ...]
    non_official_chars: tuple[str, ...]
    non_cedict_multi_words: tuple[str, ...]
    failures: tuple[str, ...]

    @property
    def ok(self) -> bool:
        return not self.failures


def check_rankings(
    ranked_chars: Sequence[tuple[int, str, float]],
    ranked_words: Sequence[tuple[int, str, float]],
    *,
    expected_chars: int = config.N_CHARS,
    expected_words: int = config.N_WORDS,
    gloss_word_rank_max: int = config.GLOSS_WORD_RANK_MAX,
    official_chars: Collection[str] | None = None,
    cedict_headwords: Collection[str] | None = None,
) -> RankCheckReport:
    """Validate character and word rankings against the rank-freeze acceptance checks."""
    char_items = [ch for _, ch, _ in ranked_chars]
    char_set = set(char_items)
    word_items = [word for _, word, _ in ranked_words]
    word_set = set(word_items)

    single_char_words = [word for word in word_items if len(word) == 1]
    word_cards = [(rank, word) for rank, word, _ in ranked_words if len(word) > 1]
    word_cards_in_scope = [word for rank, word in word_cards if rank <= gloss_word_rank_max]

    single_not_in_deck = tuple(word for word in single_char_words if word not in char_set)
    words_outside = tuple(
        word for word in word_items if any(ch not in char_set for ch in word)
    )
    traditional_present = tuple(ch for ch in TRADITIONAL_FORBIDDEN if ch in char_set)

    official_set = set(official_chars) if official_chars is not None else None
    non_official = (
        tuple(ch for ch in char_items if ch not in official_set)
        if official_set is not None
        else ()
    )

    cedict_set = set(cedict_headwords) if cedict_headwords is not None else None
    non_cedict = (
        tuple(word for _, word in word_cards if word not in cedict_set)
        if cedict_set is not None
        else ()
    )

    failures: list[str] = []
    if len(ranked_chars) != expected_chars or len(char_set) != expected_chars:
        failures.append(
            f"expected {expected_chars} distinct characters, got {len(char_set)} (rows: {len(ranked_chars)})"
        )
    if len(ranked_words) != expected_words or len(word_set) != expected_words:
        failures.append(
            f"expected {expected_words} distinct words, got {len(word_set)} (rows: {len(ranked_words)})"
        )
    if non_official:
        failures.append(
            f"{len(non_official)} characters outside Unihan kTGHZ2013: {' '.join(non_official[:10])}"
        )
    if single_not_in_deck:
        failures.append(
            f"{len(single_not_in_deck)} single-character words not in character deck: {' '.join(single_not_in_deck[:10])}"
        )
    if non_cedict:
        failures.append(
            f"{len(non_cedict)} multi-character words missing from CC-CEDICT: {' '.join(non_cedict[:10])}"
        )
    if words_outside:
        failures.append(
            f"{len(words_outside)} words contain a character outside the character deck: {' '.join(words_outside[:10])}"
        )
    if traditional_present:
        failures.append(
            f"traditional-only characters present in deck: {' '.join(traditional_present)}"
        )

    return RankCheckReport(
        expected_chars=expected_chars,
        expected_words=expected_words,
        gloss_word_rank_max=gloss_word_rank_max,
        char_count=len(ranked_chars),
        distinct_char_count=len(char_set),
        word_count=len(ranked_words),
        distinct_word_count=len(word_set),
        single_char_word_count=len(single_char_words),
        word_card_count=len(word_cards),
        word_cards_within_gloss_rank=len(word_cards_in_scope),
        words_outside_deck=words_outside,
        single_char_words_not_in_deck=single_not_in_deck,
        traditional_present=traditional_present,
        non_official_chars=non_official,
        non_cedict_multi_words=non_cedict,
        failures=tuple(failures),
    )


def format_report(
    ranked_chars: Sequence[tuple[int, str, float]],
    ranked_words: Sequence[tuple[int, str, float]],
    report: RankCheckReport,
) -> str:
    """Format the top-20 preview, counts, and rank-freeze check results for stdout."""
    lines: list[str] = []

    lines.append("Top 20 characters:")
    for rank, ch, score in ranked_chars[:20]:
        lines.append(f"  {rank:>4d}. {ch}  {score:.8f}")

    lines.append("")
    lines.append("Top 20 words:")
    for rank, word, score in ranked_words[:20]:
        lines.append(f"  {rank:>4d}. {word}  {score:.8f}")

    word_cards = [(rank, word, score) for rank, word, score in ranked_words if len(word) > 1]
    lines.append("")
    lines.append("Top 20 word cards (multi-character):")
    for rank, word, score in word_cards[:20]:
        lines.append(f"  {rank:>4d}. {word}  {score:.8f}")

    lines.append("")
    lines.append("Counts:")
    lines.append(f"  characters: {report.distinct_char_count} distinct ({report.char_count} rows)")
    lines.append(f"  words: {report.distinct_word_count} distinct ({report.word_count} rows)")
    lines.append(f"  single-character words: {report.single_char_word_count}")
    lines.append(f"  word cards (multi-character): {report.word_card_count}")
    lines.append(
        f"  word cards with word rank <= {report.gloss_word_rank_max}: {report.word_cards_within_gloss_rank}"
    )
    lines.append(f"  words with a character outside the deck: {len(report.words_outside_deck)}")
    if report.words_outside_deck:
        lines.append(f"    outside-deck words: {' '.join(report.words_outside_deck)}")

    lines.append("")
    lines.append("Checks:")
    check_rows = [
        (
            f"distinct characters == {report.expected_chars}",
            report.char_count == report.expected_chars
            and report.distinct_char_count == report.expected_chars,
        ),
        (
            f"distinct words == {report.expected_words}",
            report.word_count == report.expected_words
            and report.distinct_word_count == report.expected_words,
        ),
        ("all characters in Unihan kTGHZ2013", not report.non_official_chars),
        ("every single-character word is a deck character", not report.single_char_words_not_in_deck),
        ("every multi-character word is in CC-CEDICT", not report.non_cedict_multi_words),
        ("0 words with a character outside the deck", not report.words_outside_deck),
        (
            f"no traditional-only character ({' '.join(TRADITIONAL_FORBIDDEN)} absent)",
            not report.traditional_present,
        ),
    ]
    for label, passed in check_rows:
        status = "PASS" if passed else "FAIL"
        lines.append(f"  [{status}] {label}")

    if report.failures:
        lines.append("")
        lines.append("Failures:")
        for failure in report.failures:
            lines.append(f"  - {failure}")

    return "\n".join(lines)


def main(argv: Sequence[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        prog="python -m hanzi_tools.rank",
        description="Compute blended character and word rankings and run rank-freeze checks.",
    )
    parser.parse_args(argv)

    wf_words = load_wordfreq_words()
    official_chars = load_unihan_tghz2013()
    cedict_headwords = load_cedict_headwords()

    ranked_chars = characters(
        config.N_CHARS,
        wordfreq_words=wf_words,
        official_chars=official_chars,
    )
    deck_chars = {ch for _, ch, _ in ranked_chars}
    ranked_words = words(
        config.N_WORDS,
        deck_chars=deck_chars,
        wordfreq_words=wf_words,
        cedict_headwords=cedict_headwords,
    )

    report = check_rankings(
        ranked_chars,
        ranked_words,
        expected_chars=config.N_CHARS,
        expected_words=config.N_WORDS,
        official_chars=official_chars,
        cedict_headwords=cedict_headwords,
    )
    print(format_report(ranked_chars, ranked_words, report))
    return 0 if report.ok else 1


if __name__ == "__main__":
    sys.exit(main())
