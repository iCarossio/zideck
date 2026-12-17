import json
import sqlite3
from contextlib import closing
from pathlib import Path

import pytest

from hanzi_tools import asr_check, audio_fetch, config, tts


@pytest.fixture
def deck():
    with closing(sqlite3.connect(f"{config.CONTENT_DB.as_uri()}?mode=ro", uri=True)) as db:
        yield db


def test_homophones_use_exact_reading_and_character_rank(deck):
    homophones = tts.ranked_homophones(deck)
    # 碰 and 又 are the highest-ranked characters for peng4 and you4 in the deck.
    assert tts.homophone_text("pèng yòu", homophones) == "碰又"
    assert tts.homophone_text("peng2 you3", homophones) == "朋有"
    assert tts.homophone_text("de5", homophones) == "的"


@pytest.mark.parametrize(("transcript", "key", "passed"), [
    ("銀行。", "word/银行", True),
    ("銀航", "word/银行", True),
    ("銀形", "word/银行", False),
    ("银巷", "word/银行", False),
    ("遇到銀行", "word/银行", False),
    ("", "word/银行", False),
    ("一個", "word/一个", True),
    ("4月", "word/四月", True),
    ("４月", "word/四月", True),
    ("12月", "word/四月", False),
    ("陽老", "word/养老", True),
    ("一點兒！", "word/一点儿", True),
    ("一點", "word/一点儿", False),
    ("性", "syl/xing2", True),
    ("航", "syl/xing2", False),
    ("覺得", "word/觉得", True),
    ("句得", "word/觉得", False),
])
def test_pinyin_comparison_of_transcripts(deck, transcript, key, passed):
    reading, = deck.execute("SELECT DISTINCT pinyin FROM pronunciation WHERE audio_key=?", (key,)).fetchone()
    assert asr_check.transcript_matches(transcript, reading) is passed


@pytest.mark.parametrize(("text", "transcript", "passed"), [
    ("名为", "名為", True),
    ("最为", "最為", True),
    ("名为", "名位", False),
])
def test_pinyin_uses_reference_context_for_exact_spelling(deck, text, transcript, passed):
    _, _, reading = tts.ranked_words(deck)[text]
    assert asr_check.transcript_matches(transcript, reading, intended_text=text) is passed


def test_pinyin_accepts_neutral_tone_in_sentence():
    text, reading = next(item for item in tts.SENTENCES if item[0] == "他喜欢喝茶。")
    assert asr_check.transcript_matches("他喜歡喝茶", reading, intended_text=text)
    assert not asr_check.transcript_matches("他喜歡喝酒", reading, intended_text=text)


def test_sample_filenames_use_database_keys(deck, tmp_path):
    kind, = deck.execute("SELECT DISTINCT audio_key FROM pronunciation WHERE audio_key='syl/de5'").fetchone()
    variant, = deck.execute("SELECT DISTINCT audio_key FROM pronunciation WHERE audio_key='var/erhua/一点'").fetchone()
    assert tts.audio_path(tmp_path, kind) == tmp_path / "syl/de5.m4a"
    assert tts.audio_path(tmp_path, variant) == tmp_path / "var/erhua/一点.m4a"
    assert tts.audio_path(Path("build/audio-samples"), "word/朋友") == Path("build/audio-samples/word/朋友.m4a")
    with pytest.raises(ValueError, match="Invalid audio key"):
        tts.audio_path(tmp_path, "word/../../朋友")


def test_sample_uses_real_word_and_syllable_gaps(deck):
    manifest = json.loads(audio_fetch.AUDIO_MANIFEST.read_text(encoding="utf-8"))
    items = tts.sample_items(deck, audio_fetch.AUDIO_MANIFEST)
    words = [item for item in items if item.category == "words"]
    assert len(words) == 50
    word_ranks = [item.rank for item in words]
    assert word_ranks == sorted(set(word_ranks))
    assert not {item.key for item in words} & manifest["entries"].keys()
    assert {item.key for item in items if item.category in {"single syllables", "missing erhua"}} == set(
        manifest["missing"]["syl"]
    )
    assert sum(item.category == "wrong-tone controls" for item in items) == 10
    assert sum(item.category == "wrong-reading controls" for item in items) == 10
    for item in items:
        if item.category.endswith("controls"):
            baseline = next(baseline for baseline in items if baseline.key == item.baseline_key)
            assert (baseline.text, baseline.pinyin, baseline.forced) == (item.text, item.pinyin, item.pinyin)
            prompt = asr_check.numbered_pinyin(item.pinyin)
            forced = asr_check.numbered_pinyin(item.forced)
            assert len(prompt) == len(forced)
            assert prompt != forced
            if item.category == "wrong-tone controls":
                assert [syllable[:-1] for syllable in prompt] == [syllable[:-1] for syllable in forced]
            else:
                assert [syllable[-1] for syllable in prompt] == [syllable[-1] for syllable in forced]


@pytest.mark.parametrize(("text", "transcripts", "outcomes"), [
    ("朋友", ("朋友", "朋友", "彭里"), ["missed", "caught"]),
    ("银行", ("言行", "银行", "言行"), ["inconclusive", "inconclusive"]),
])
def test_controls_require_passing_baseline(deck, text, transcripts, outcomes):
    items = tts.sample_items(deck, audio_fetch.AUDIO_MANIFEST)
    controls = [item for item in items if item.text == text and item.baseline_key]
    baseline = next(item for item in items if item.key == controls[0].baseline_key)
    results = [
        tts.Result(item, f"{item.key}.m4a",
                   asr_check.transcript_matches(transcript, item.pinyin, intended_text=item.text),
                   transcript)
        for item, transcript in zip([baseline, *controls], transcripts)
    ]
    assert [result.control_outcome for result in tts.score_controls(results)] == [None, *outcomes]
