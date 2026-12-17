"""Tests for blended character and word rankings, filters, and rank-freeze checks."""

from __future__ import annotations

import gzip
import urllib.error
import zipfile
from pathlib import Path

import pytest

from hanzi_tools import config, rank, sources

FIXTURES = Path(__file__).parent / "fixtures" / "rank"
SUBTLEX_CHR_FIXTURE = FIXTURES / "SUBTLEX-CH-CHR"
SUBTLEX_WF_FIXTURE = FIXTURES / "SUBTLEX-CH-WF"
UNIHAN_HEAD_FIXTURE = FIXTURES / "Unihan_Readings.txt"
UNIHAN_MATCHED_FIXTURE = FIXTURES / "Unihan_Readings_matched.txt"
CEDICT_HEAD_FIXTURE = FIXTURES / "cedict.txt"
CEDICT_MATCHED_FIXTURE = FIXTURES / "cedict_matched.txt"


@pytest.fixture(scope="module")
def wordfreq_words() -> dict[str, float]:
    """Load real Han-only Chinese wordfreq data once per test module."""
    return rank.load_wordfreq_words()


def test_parse_verbatim_first_300_lines_fixtures(tmp_path: Path) -> None:
    # SUBTLEX-CH-CHR: GB18030, 2 summary lines + 1 header line + 297 characters.
    sub_chr = rank.load_subtlex(SUBTLEX_CHR_FIXTURE, single_char=True)
    assert len(sub_chr) == 297
    assert sub_chr["我"] == 2058980
    assert sub_chr["的"] == 1762079
    assert sub_chr["你"] == 1444831
    assert all(rank.is_han_only(ch) and len(ch) == 1 for ch in sub_chr)
    assert not rank.is_han_only("我\n")

    # Also verify reading SUBTLEX-CH-CHR from a zip archive containing an .xlsx sibling.
    chr_zip = tmp_path / "subtlexchchr.zip"
    with zipfile.ZipFile(chr_zip, "w") as archive:
        archive.writestr("SUBTLEX-CH-CHR.xlsx", b"placeholder")
        archive.writestr("SUBTLEX-CH-CHR", SUBTLEX_CHR_FIXTURE.read_bytes())
    assert rank.load_subtlex(chr_zip, member=rank.SUBTLEX_CHR_MEMBER, single_char=True) == sub_chr
    assert rank.load_subtlex(chr_zip, single_char=True) == sub_chr

    # SUBTLEX-CH-WF: GB18030, 2 summary lines + 1 header line + 297 words.
    sub_wf = rank.load_subtlex(SUBTLEX_WF_FIXTURE)
    assert len(sub_wf) == 297
    assert sub_wf["的"] == 1682530
    assert sub_wf["我"] == 1682285
    assert sub_wf["很多"] == 14874
    assert sub_wf["早"] == 12185
    assert sub_wf["美国"] == 12185
    assert all(rank.is_han_only(word) for word in sub_wf)

    # Unihan_Readings.txt first 300 lines: 2 kTGHZ2013 entries (U+3447, U+344A).
    unihan_head = rank.load_unihan_tghz2013(UNIHAN_HEAD_FIXTURE)
    assert unihan_head == {chr(0x3447), chr(0x344A)}

    unihan_zip = tmp_path / "Unihan.zip"
    with zipfile.ZipFile(unihan_zip, "w") as archive:
        archive.writestr("Unihan_Readings.txt", UNIHAN_HEAD_FIXTURE.read_bytes())
    assert rank.load_unihan_tghz2013(unihan_zip) == unihan_head

    # CC-CEDICT first 300 lines: parses simplified headwords and skips # comments.
    cedict_head = rank.load_cedict_headwords(CEDICT_HEAD_FIXTURE)
    assert "110" in cedict_head
    assert "3D打印" in cedict_head
    assert "俊" in cedict_head
    assert "以" in cedict_head
    assert all(not hw.startswith("#") for hw in cedict_head)

    cedict_gz = tmp_path / "cedict.txt.gz"
    with gzip.open(cedict_gz, "wb") as handle:
        handle.write(CEDICT_HEAD_FIXTURE.read_bytes())
    assert rank.load_cedict_headwords(cedict_gz) == cedict_head


def test_subtlex_parser_filters_non_han_entries_and_supports_two_header_lines(tmp_path: Path) -> None:
    # Verbatim lines from SUBTLEX-CH-WF (lines 0-1 summary, line 2 header, line 3 '的', line 6211 '杰克·鲍尔').
    excerpt_lines = SUBTLEX_WF_FIXTURE.read_bytes().decode("gb18030").splitlines()[:4]
    non_han_real_line = "杰克·鲍尔\t268\t7.99\t2.4281\t64\t1.03\t1.8062"
    sample = tmp_path / "subtlex_non_han.txt"
    sample.write_bytes("\r\n".join([*excerpt_lines, non_han_real_line]).encode("gb18030"))

    counts = rank.load_subtlex(sample)
    assert counts == {"的": 1682530}

    # Also verify a file with exactly two summary header lines and data starting on line index 2.
    two_header = tmp_path / "subtlex_two_headers.txt"
    two_header.write_bytes("\r\n".join([excerpt_lines[0], excerpt_lines[1], excerpt_lines[3]]).encode("gb18030"))
    assert rank.load_subtlex(two_header) == {"的": 1682530}


def test_normalisation_and_wordfreq_char_accumulation(wordfreq_words: dict[str, float]) -> None:
    # wordfreq Han-only filter removes non-Han entries such as numbers and ASCII tokens.
    assert len(wordfreq_words) > 200_000
    assert all(rank.is_han_only(w) and f > 0 for w, f in wordfreq_words.items())
    assert "the" not in wordfreq_words
    assert "00" not in wordfreq_words

    # Normalising each list produces shares summing to 1.0.
    wf_word_shares = rank.normalise(wordfreq_words)
    assert sum(wf_word_shares.values()) == pytest.approx(1.0, rel=1e-12)

    wf_char_raw = rank.wordfreq_char_frequencies(wordfreq_words)
    wf_char_shares = rank.normalise(wf_char_raw)
    assert sum(wf_char_shares.values()) == pytest.approx(1.0, rel=1e-12)

    sub_chr_shares = rank.normalise(rank.load_subtlex(SUBTLEX_CHR_FIXTURE, single_char=True))
    assert sum(sub_chr_shares.values()) == pytest.approx(1.0, rel=1e-12)

    sub_wf_shares = rank.normalise(rank.load_subtlex(SUBTLEX_WF_FIXTURE))
    assert sum(sub_wf_shares.values()) == pytest.approx(1.0, rel=1e-12)

    # Repeated character in a single word is counted once per occurrence (real wordfreq entry '爸爸').
    baba_freq = wordfreq_words["爸爸"]
    assert baba_freq > 0
    assert rank.wordfreq_char_frequencies({"爸爸": baba_freq}) == {"爸": pytest.approx(2.0 * baba_freq)}

    with pytest.raises(ValueError, match="Negative frequency"):
        rank.normalise({"的": -1.0})


def test_blend_and_official_list_filter_on_real_fixtures(wordfreq_words: dict[str, float]) -> None:
    official = rank.load_unihan_tghz2013(UNIHAN_MATCHED_FIXTURE)
    # Matched fixture has all 297 top SUBTLEX-CH characters as kTGHZ2013, and non-kTGHZ2013
    # real Unihan entries (妳, 牠, 祂, 國, 們, 這) without kTGHZ2013.
    assert len(official) == 297
    for excluded in ("妳", "牠", "祂", "國", "們", "這"):
        assert excluded not in official

    # Confirm 妳, 牠, 祂 actually exist in wordfreq so the official-list filter is actively tested.
    wf_chars = rank.wordfreq_char_frequencies(wordfreq_words)
    assert "妳" in wf_chars
    assert "牠" in wf_chars

    ranked_chars = rank.characters(
        n=500,
        wordfreq_words=wordfreq_words,
        subtlex_chr_path=SUBTLEX_CHR_FIXTURE,
        unihan_path=UNIHAN_MATCHED_FIXTURE,
    )
    assert len(ranked_chars) == 297
    char_map = {ch: score for _, ch, score in ranked_chars}
    assert set(char_map) == official
    for excluded in ("妳", "牠", "祂", "國", "們", "這"):
        assert excluded not in char_map

    # Verify exact sum-of-shares blend formula on real entries.
    wf_shares = rank.normalise(wf_chars)
    sub_shares = rank.normalise(rank.load_subtlex(SUBTLEX_CHR_FIXTURE, single_char=True))
    for ch in ("的", "我", "是", "你"):
        expected = wf_shares[ch] + sub_shares[ch]
        assert char_map[ch] == pytest.approx(expected, rel=1e-12)

    # Verify absent-from-one-list behaviour (0.0 for missing side) using real entries:
    # restrict wordfreq to a single real entry ('的'), so '我' is present only in SUBTLEX-CH-CHR.
    single_wf = {"的": wordfreq_words["的"]}
    partial_chars = rank.characters(
        n=500,
        wordfreq_words=single_wf,
        subtlex_chr_path=SUBTLEX_CHR_FIXTURE,
        unihan_path=UNIHAN_MATCHED_FIXTURE,
    )
    partial_map = {ch: score for _, ch, score in partial_chars}
    assert partial_map["的"] == pytest.approx(1.0 + sub_shares["的"], rel=1e-12)
    assert partial_map["我"] == pytest.approx(0.0 + sub_shares["我"], rel=1e-12)


def test_word_filters_and_blend_on_real_fixtures(wordfreq_words: dict[str, float]) -> None:
    ranked_chars = rank.characters(
        n=297,
        wordfreq_words=wordfreq_words,
        subtlex_chr_path=SUBTLEX_CHR_FIXTURE,
        unihan_path=UNIHAN_MATCHED_FIXTURE,
    )
    deck_chars = {ch for _, ch, _ in ranked_chars}

    # Remove one real single-character word ('吗') from the deck to verify single-char filtering.
    assert "吗" in deck_chars
    reduced_deck = deck_chars - {"吗"}

    ranked_words = rank.words(
        n=1000,
        deck_chars=reduced_deck,
        wordfreq_words=wordfreq_words,
        subtlex_wf_path=SUBTLEX_WF_FIXTURE,
        cedict_path=CEDICT_MATCHED_FIXTURE,
    )
    word_map = {w: score for _, w, score in ranked_words}
    cedict_headwords = rank.load_cedict_headwords(CEDICT_MATCHED_FIXTURE)

    # Single-char word outside reduced_deck is excluded even though it is in SUBTLEX-CH-WF and CC-CEDICT.
    assert "吗" in cedict_headwords
    assert "吗" not in word_map

    # Multi-char word in SUBTLEX-CH-WF and wordfreq that lacks a CC-CEDICT entry ('很多') is excluded.
    assert "很多" in wordfreq_words
    assert "很多" not in cedict_headwords
    assert "很多" not in word_map

    # Multi-char words in CC-CEDICT are kept, and every returned word satisfies the filter contract.
    assert "我们" in word_map
    assert "什么" in word_map
    assert "知道" in word_map
    for _, word, _ in ranked_words:
        if len(word) == 1:
            assert word in reduced_deck
        else:
            assert word in cedict_headwords

    # Verify exact sum-of-shares blend score on real words.
    wf_shares = rank.normalise(wordfreq_words)
    sub_shares = rank.normalise(rank.load_subtlex(SUBTLEX_WF_FIXTURE))
    for word in ("的", "我们", "什么"):
        expected = wf_shares[word] + sub_shares[word]
        assert word_map[word] == pytest.approx(expected, rel=1e-12)


def test_determinism_across_two_runs(wordfreq_words: dict[str, float]) -> None:
    first_chars = rank.characters(
        n=297,
        wordfreq_words=wordfreq_words,
        subtlex_chr_path=SUBTLEX_CHR_FIXTURE,
        unihan_path=UNIHAN_MATCHED_FIXTURE,
    )
    second_chars = rank.characters(
        n=297,
        wordfreq_words=wordfreq_words,
        subtlex_chr_path=SUBTLEX_CHR_FIXTURE,
        unihan_path=UNIHAN_MATCHED_FIXTURE,
    )
    assert first_chars == second_chars

    deck = {ch for _, ch, _ in first_chars}
    first_words = rank.words(
        n=500,
        deck_chars=deck,
        wordfreq_words=wordfreq_words,
        subtlex_wf_path=SUBTLEX_WF_FIXTURE,
        cedict_path=CEDICT_MATCHED_FIXTURE,
    )
    second_words = rank.words(
        n=500,
        deck_chars=deck,
        wordfreq_words=wordfreq_words,
        subtlex_wf_path=SUBTLEX_WF_FIXTURE,
        cedict_path=CEDICT_MATCHED_FIXTURE,
    )
    assert first_words == second_words


def test_tie_breaking_uses_item_ascending_on_real_tied_entries(
    wordfreq_words: dict[str, float],
) -> None:
    # Real exact tie in wordfreq: '也' and '你' have identical frequency in wordfreq 3.1.1.
    assert wordfreq_words["也"] == wordfreq_words["你"]
    tied_wf_a = {"你": wordfreq_words["你"], "也": wordfreq_words["也"]}
    tied_wf_b = {"也": wordfreq_words["也"], "你": wordfreq_words["你"]}

    ranked_a = rank.rank_items(rank.normalise(tied_wf_a))
    ranked_b = rank.rank_items(rank.normalise(tied_wf_b))
    assert ranked_a == ranked_b
    expected_char_order = sorted(["你", "也"])
    assert [item for _, item, _ in ranked_a] == expected_char_order
    assert ranked_a[0][2] == ranked_a[1][2]

    # Real exact tie in SUBTLEX-CH-WF first 300 lines: '早' and '美国' both have count 12185.
    sub_wf = rank.load_subtlex(SUBTLEX_WF_FIXTURE)
    assert sub_wf["早"] == sub_wf["美国"] == 12185
    sub_only = rank.words(
        n=500,
        deck_chars={"早"},
        wordfreq_words={},
        subtlex_wf_path=SUBTLEX_WF_FIXTURE,
        cedict_headwords={"美国"},
    )
    assert [w for _, w, _ in sub_only] == sorted(["早", "美国"])
    assert sub_only[0][2] == sub_only[1][2]


def test_check_rankings_and_cli_exit_codes(
    wordfreq_words: dict[str, float],
    monkeypatch: pytest.MonkeyPatch,
    capsys: pytest.CaptureFixture[str],
) -> None:
    official = rank.load_unihan_tghz2013(UNIHAN_MATCHED_FIXTURE)
    cedict_hw = rank.load_cedict_headwords(CEDICT_MATCHED_FIXTURE)
    chars_full = rank.characters(
        n=297,
        wordfreq_words=wordfreq_words,
        subtlex_chr_path=SUBTLEX_CHR_FIXTURE,
        unihan_path=UNIHAN_MATCHED_FIXTURE,
    )
    deck = {ch for _, ch, _ in chars_full}
    words_full = rank.words(
        n=300,
        deck_chars=deck,
        wordfreq_words=wordfreq_words,
        subtlex_wf_path=SUBTLEX_WF_FIXTURE,
        cedict_path=CEDICT_MATCHED_FIXTURE,
    )
    # Keep only words whose characters are all in the 297-char fixture deck for the positive check.
    in_deck_words = [
        (idx, w, score)
        for idx, (_, w, score) in enumerate(
            (row for row in words_full if all(ch in deck for ch in row[1])),
            start=1,
        )
    ]

    ok_report = rank.check_rankings(
        chars_full,
        in_deck_words,
        expected_chars=len(chars_full),
        expected_words=len(in_deck_words),
        official_chars=official,
        cedict_headwords=cedict_hw,
    )
    assert ok_report.ok
    assert ok_report.words_outside_deck == ()
    formatted = rank.format_report(chars_full, in_deck_words, ok_report)
    assert "Top 20 characters:" in formatted
    assert "Top 20 words:" in formatted
    assert "words with a character outside the deck: 0" in formatted

    # Negative check: word containing a character outside the deck fails and is listed.
    outside_words = [row for row in words_full if any(ch not in deck for ch in row[1])]
    assert outside_words, "fixture should contain at least one multi-char word with a char outside top 297"
    sample_outside = outside_words[0]
    bad_words = [*in_deck_words[:-1], (len(in_deck_words), sample_outside[1], sample_outside[2])]
    outside_report = rank.check_rankings(
        chars_full,
        bad_words,
        expected_chars=len(chars_full),
        expected_words=len(bad_words),
        official_chars=official,
        cedict_headwords=cedict_hw,
    )
    assert not outside_report.ok
    assert sample_outside[1] in outside_report.words_outside_deck
    assert sample_outside[1] in rank.format_report(chars_full, bad_words, outside_report)

    # Negative check: traditional-only character in deck fails.
    trad_chars = [*chars_full[:-1], (len(chars_full), "國", 0.0001)]
    trad_report = rank.check_rankings(
        trad_chars,
        in_deck_words,
        expected_chars=len(trad_chars),
        expected_words=len(in_deck_words),
    )
    assert not trad_report.ok
    assert trad_report.traditional_present == ("國",)

    # Negative check: CLI exits 1 when checks fail (e.g., expected counts not met).
    monkeypatch.setattr(rank, "load_wordfreq_words", lambda: wordfreq_words)
    monkeypatch.setattr(rank, "load_unihan_tghz2013", lambda path=None: official)
    monkeypatch.setattr(rank, "load_cedict_headwords", lambda path=None: cedict_hw)
    monkeypatch.setattr(
        rank,
        "characters",
        lambda n=config.N_CHARS, **kw: chars_full,
    )
    monkeypatch.setattr(
        rank,
        "words",
        lambda n=config.N_WORDS, **kw: in_deck_words,
    )
    assert rank.main([]) == 1
    out_fail = capsys.readouterr().out
    assert "[FAIL]" in out_fail

    # Positive CLI run with matching expected sizes exits 0.
    monkeypatch.setattr(config, "N_CHARS", len(chars_full))
    monkeypatch.setattr(config, "N_WORDS", len(in_deck_words))
    assert rank.main([]) == 0
    out_ok = capsys.readouterr().out
    assert "[FAIL]" not in out_ok
    assert "words with a character outside the deck: 0" in out_ok


@pytest.mark.network
def test_full_data_rankings_and_freeze_expectations(capsys: pytest.CaptureFixture[str]) -> None:
    try:
        for name in ("subtlex_chr", "subtlex_wf", "unihan", "cedict"):
            sources.fetch(name)
    except (urllib.error.URLError, OSError) as exc:
        pytest.skip(f"offline or source unavailable: {exc}")

    official = rank.load_unihan_tghz2013()
    assert len(official) == 8105
    cedict_hw = rank.load_cedict_headwords()

    chars_1 = rank.characters()
    chars_2 = rank.characters()
    assert chars_1 == chars_2
    assert len(chars_1) == config.N_CHARS == 3800
    assert [r for r, _, _ in chars_1] == list(range(1, 3801))

    char_list = [ch for _, ch, _ in chars_1]
    assert len(set(char_list)) == 3800
    assert set(char_list).issubset(official)
    assert char_list[:10] == ["的", "我", "是", "你", "了", "不", "一", "在", "这", "有"]
    wf_words_full = rank.load_wordfreq_words()
    wf_char_shares_full = rank.normalise(rank.wordfreq_char_frequencies(wf_words_full))
    sub_char_shares_full = rank.normalise(
        rank.load_subtlex(
            sources.fetch("subtlex_chr"),
            member=rank.SUBTLEX_CHR_MEMBER,
            single_char=True,
        )
    )
    for _, char, score in chars_1:
        expected = wf_char_shares_full.get(char, 0.0) + sub_char_shares_full.get(char, 0.0)
        assert score == pytest.approx(expected, rel=1e-12), char
    for trad in ("國", "們", "這"):
        assert trad not in char_list

    words_1 = rank.words()
    words_2 = rank.words()
    assert words_1 == words_2
    assert len(words_1) == config.N_WORDS == 9500
    assert [r for r, _, _ in words_1] == list(range(1, 9501))

    wf_word_shares_full = rank.normalise(wf_words_full)
    sub_word_shares_full = rank.normalise(
        rank.load_subtlex(sources.fetch("subtlex_wf"), member=rank.SUBTLEX_WF_MEMBER)
    )
    for _, word, score in words_1:
        expected = wf_word_shares_full.get(word, 0.0) + sub_word_shares_full.get(word, 0.0)
        assert score == pytest.approx(expected, rel=1e-12), word

    word_list = [w for _, w, _ in words_1]
    assert len(set(word_list)) == 9500

    deck_set = set(char_list)
    word_cards = [(r, w) for r, w, _ in words_1 if len(w) > 1]
    for w in word_list:
        if len(w) == 1:
            assert w in deck_set
        else:
            assert w in cedict_hw

    assert [w for _, w in word_cards[:10]] == [
        "我们",
        "什么",
        "一个",
        "知道",
        "他们",
        "没有",
        "这个",
        "可以",
        "你们",
        "现在",
    ]
    assert len(word_cards) == pytest.approx(7639, rel=0.01)
    word_cards_3000 = [w for r, w in word_cards if r <= config.GLOSS_WORD_RANK_MAX]
    assert len(word_cards_3000) == pytest.approx(2135, rel=0.01)

    outside = [w for w in word_list if any(ch not in deck_set for ch in w)]
    assert outside == []

    assert rank.main([]) == 0
    cli_out = capsys.readouterr().out
    assert "words with a character outside the deck: 0" in cli_out
