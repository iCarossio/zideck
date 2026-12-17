"""Readings checks against verbatim cuts of the pinned dictionaries."""

import sqlite3
from contextlib import closing
from dataclasses import replace
from datetime import date
from pathlib import Path

import pytest

from hanzi_tools import build_db, cedict, config, rank, readings, verify_content

FIXTURES = Path(__file__).parent / "fixtures" / "cedict"


@pytest.fixture(scope="module")
def dictionary() -> dict[str, list[cedict.Entry]]:
    return cedict.load(FIXTURES / "cedict.txt")


def test_cedict_parses_headwords_glosses_and_annotations(dictionary) -> None:
    ni, traditional_ni = dictionary["你"]
    assert (ni.traditional, ni.simplified, ni.pinyin) == ("你", "你", ("ni3",))
    assert ni.glosses == ("you (informal, as opposed to courteous 您[nin2])",)
    assert traditional_ni.traditional == "妳"
    assert dictionary["女"][0].pinyin == ("nv3",)

    he = dictionary["和"][2]
    assert he.taiwan == (("han4",),)
    assert "(Taiwan pr. [han4])" in he.glosses[0]
    assert he.taiwan_pronunciations == (
        cedict.TaiwanPronunciation(("han4",), he.glosses[0]),
    )
    assert dictionary["期"][1].taiwan_pronunciations == (
        cedict.TaiwanPronunciation(("qi2",), None),
    )
    assert dictionary["仇"][0].surname
    assert dictionary["仇"][0].surname_only
    assert dictionary["竺"][0].surname
    assert not dictionary["竺"][0].surname_only
    assert dictionary["期"][0].variant_of == (cedict.Reference("期", ("qi1",)),)
    assert dictionary["交汇"][1].variant_of == (cedict.Reference("交汇", ()),)
    assert dictionary["一点儿"][0].erhua_of == (
        cedict.Reference("一点", ("yi1", "dian3")),
    )
    assert dictionary["知道"][0].also_pr == (("zhi1", "dao5"),)
    assert dictionary["一会儿"][0].also_pr == (("yi1", "hui3", "r5"),)
    assert dictionary["傍"][0].taiwan == (("pang2",), ("bang1",), ("bang4",))


@pytest.mark.parametrize(
    ("numbered", "marked"),
    [("ni3", "nǐ"), ("lv4", "lǜ"), ("nv3", "nǚ"), ("peng2 you5", "péng you"),
     ("shui3", "shuǐ"), ("na3 r5", "nǎ r")],
)
def test_marks(numbered: str, marked: str) -> None:
    assert readings.marks(numbered) == marked


def test_standard_character_order_surname_and_unihan_fallback(dictionary) -> None:
    mandarin = readings.load_unihan_mandarin(FIXTURES / "Unihan_Readings.txt")
    assert mandarin["乾"] == "qian2"
    assert mandarin["吗"] == "ma5"
    deck = readings.build_readings(
        ["你", "行", "和", "期", "是", "重", "绿", "单", "仇", "冼", "婻", "钥", "谁", "竺"],
        [], dictionary, mandarin, {},
    )
    expected = {
        "你": ("ni3",),
        "行": ("xing2", "hang2", "heng2"),
        "和": ("he2", "he4", "hu2", "huo2", "huo4"),
        "期": ("qi1",),
        "是": ("shi4",),
        "重": ("zhong4", "chong2"),
        "绿": ("lv4", "lu4"),
        "单": ("dan1", "chan2"),
        "仇": ("chou2",),
        "冼": ("xian3",),
        "婻": ("nan4",),
        "钥": ("yao4", "yue4"),
        "谁": ("shei2", "shui2"),
        "竺": ("zhu2", "du3"),
    }
    assert {char: row.readings for char, row in deck.characters.items()} == expected
    assert deck.unihan_fallbacks == ("婻",)
    assert "han4" not in deck.characters["和"].readings
    assert len(deck.characters["和"].glosses) == 6
    assert "Taiwan pr." not in " ".join(deck.characters["和"].glosses)
    assert deck.characters["钥"].glosses == ("key",)
    assert "India (esp. in Tang or Buddhist context)" in deck.characters["竺"].glosses


def test_word_pinyin_and_clean_glosses(dictionary) -> None:
    expected = {
        "垃圾": ("la1", "ji1"),
        "朋友": ("peng2", "you5"),
        "一点": ("yi1", "dian3"),
        "一点儿": ("yi1", "dian3", "r5"),
        "哪儿": ("na3", "r5"),
        "知道": ("zhi1", "dao4"),
        "妈妈": ("ma1", "ma5"),
    }
    for word, pinyin in expected.items():
        row = readings.word_reading(word, dictionary)
        assert row.pinyin == pinyin
        assert len(row.pinyin) == len(word)
        assert row.pinyin_source == "cedict"
        assert 1 <= len(row.glosses) <= 6

    assert readings.word_reading("朋友", dictionary).glosses == ("friend",)
    assert readings.word_reading("妈妈", dictionary).glosses == ("mama", "mommy", "mother")
    assert readings.word_reading("知道", dictionary).glosses == ("to know; to become aware of",)
    assert readings.word_reading("一点儿", dictionary).glosses == readings.word_reading("一点", dictionary).glosses
    assert "Guangzhou" in " ".join(readings.word_reading("广州", dictionary).glosses)
    assert readings.word_reading("哥们儿", dictionary).glosses == ("(coll.) dude; buddy; bro",)
    assert readings.word_reading("师父", dictionary).glosses == ("master", "qualified worker")
    assert readings.word_reading("政协", dictionary).glosses == (
        "CPPCC (Chinese People's Political Consultative Conference)",
    )
    assert readings.word_reading("刚才", dictionary).glosses == ("just now", "a moment ago")
    assert readings.word_reading("香烟", dictionary).glosses == (
        "smoke from incense (burned as an offering to one's ancestors); (fig.) continuation of family line",
        "cigarette",
    )
    assert readings.word_reading("一点", dictionary).glosses[-1] == "one o'clock"
    assert readings.build_readings(["啥"], [], dictionary, {}, {}).characters["啥"].glosses == (
        "what?",
        "something; anything",
    )


@pytest.mark.parametrize(
    ("word", "pinyin", "gloss"),
    [
        ("东西", ("dong1", "xi5"), "thing"),
        ("地方", ("di4", "fang5"), "place; location; area; space; territory"),
        ("老子", ("lao3", "zi5"), "father"),
        ("结果", ("jie2", "guo3"), "outcome; result; consequence"),
        ("不是", ("bu4", "shi4"), "no"),
    ],
)
def test_word_defaults_prefer_common_dictionary_senses(dictionary, word, pinyin, gloss) -> None:
    row = readings.word_reading(word, dictionary)
    assert row.pinyin == pinyin
    assert row.glosses[0] == gloss


def test_gloss_cleanup_preserves_text_around_inline_classifiers(dictionary) -> None:
    assert readings.word_reading("决定", dictionary).glosses == (
        "to decide; to determine; to make up one's mind", "decision"
    )
    assert readings.word_reading("学问", dictionary).glosses[-1] == (
        "a body of specialized knowledge; (fig.) any activity that demands expertise, "
        "skill or experience (e.g. gathering forensic evidence, selecting clothing, managing relationships)"
    )


def test_cross_references_resolve_english_glosses(dictionary) -> None:
    assert readings.word_reading("哥们儿", dictionary).glosses == (
        "(coll.) dude; buddy; bro",
    )
    assert readings.word_reading("啥", dictionary).glosses == ("what?", "something; anything")
    slang = readings.word_reading("吐嘈", dictionary)
    assert slang.pinyin == ("tu4", "cao2")
    assert slang.glosses == readings.word_reading("吐槽", dictionary).glosses


def test_parenthetical_references_preserve_definitions_and_usage_notes(dictionary) -> None:
    deck = readings.build_readings(["链", "闲", "塔", "呐"], ["刚才", "香烟"], dictionary, {}, {})
    assert deck.characters["链"].glosses == (
        "(bound form) chain (In Taiwan, 鍊 is often preferred for physical chains, "
        "e.g. 项链 and 铁链.)",
        "(bound form) chain",
        "cable length (nautical unit equal to 185.2 m)",
    )
    assert deck.characters["闲"].glosses == ("enclosure", "idle", "unoccupied", "leisure")
    assert deck.characters["塔"].glosses == (
        "pagoda (a loanword from Sanskrit stūpa); tower; pylon",
        "(loanword) (pastry) tart",
    )
    assert deck.characters["呐"].glosses == ("battle cry", "sentence-final particle")
    assert deck.words["刚才"].glosses == ("just now", "a moment ago")
    assert deck.words["香烟"].glosses == (
        "smoke from incense (burned as an offering to one's ancestors); (fig.) continuation of family line",
        "cigarette",
    )


def test_reference_only_parenthetical_resolves_to_its_target(dictionary) -> None:
    standard, variant = dictionary["刚才"]
    reference = variant.glosses[0].removeprefix("just now ")
    entry = replace(variant, glosses=(reference,))
    assert readings.english_glosses("刚才", [entry], {"刚才": [standard]}) == standard.glosses


def test_erroneous_senses_are_dropped(dictionary) -> None:
    assert readings.word_reading("登陆", dictionary).glosses == (
        "to land", "to come ashore", "to make landfall (of typhoon etc)",
    )
    assert "to log in" in readings.word_reading("登录", dictionary).glosses
    assert readings._gloss_parts(dictionary["痳"][0].glosses[-1]) == ("", ())


@pytest.mark.parametrize(("word", "glosses"), [
    ("央视", ("China Central Television (CCTV)",)),
    ("福尔摩斯", ("Sherlock Holmes, 歇洛克·福尔摩斯",)),
])
def test_inline_references_preserve_english_and_simplified_names(dictionary, word, glosses) -> None:
    assert readings.word_reading(word, dictionary).glosses == glosses


@pytest.mark.parametrize(("word", "glosses"), [
    ("除了", (
        'apart from; besides; in addition to (used to exclude, as in 除了他，谁也没来 '
        '"apart from him, nobody came", or to include, as in 除了英语，他也会法语 '
        '"in addition to English, he also knows French")',
        '(used to introduce one of two habitual alternatives in the pattern 除了 + A + 就是 + B, '
        '"either A or B")',
    )),
    ("而言", (
        "(typically preceded by 就… or 对… etc) as far as ... is concerned; speaking in terms of ...",
    )),
    ("字母词", (
        "word that contains one or more letters of an alphabet (e.g. HSK, PK, WTO, PO文, PM2.5, γ射线)",
    )),
])
def test_usage_notes_keep_complete_simplified_examples(dictionary, word, glosses) -> None:
    assert readings.word_reading(word, dictionary).glosses == glosses


@pytest.mark.parametrize(("word", "reference", "clean"), [
    ("声符", "青[qing]", "phonetic component of a Chinese character (e.g. the component 青 in 清)"),
    ("韬略", "三略[San1 lu:e4]", (
        "originally refers to military classics Six Secret Teachings 六韬 and Three Strategies 三略"
    )),
])
def test_pinyin_references_with_optional_tones_and_umlaut(dictionary, word, reference, clean) -> None:
    glosses = dictionary[word][0].glosses
    assert any(reference in gloss for gloss in glosses)
    assert verify_content._has_gloss_reference(reference)
    assert clean in readings.english_glosses(word, dictionary[word], dictionary)


def test_abbreviation_references_preserve_english_labels(dictionary) -> None:
    deck = readings.build_readings(["以", "埃", "苏"], [], dictionary, {}, {})
    assert deck.characters["以"].glosses == (
        "Israel", "to use", "by means of", "according to", "in order to", "because of",
    )
    assert deck.characters["埃"].glosses == ("Egypt or Ethiopia",)
    assert deck.characters["苏"].glosses == ("surname Su", "Soviet Union", "Jiangsu", "Suzhou")


def test_abbreviation_usage_notes_keep_the_abbreviation_relationship(dictionary) -> None:
    deck = readings.build_readings(["乌", "园"], [], dictionary, {}, {})
    assert deck.characters["乌"].glosses == (
        "short for country names that begin with 乌: Ukraine 乌克兰, Uzbekistan 乌兹别克斯坦 etc",
        "surname Wu", "crow", "black",
    )
    assert deck.characters["园"].glosses == (
        "land used for growing plants", "site used for public recreation",
        "short for a place ending in 园, such as a botanical garden 植物园, kindergarten 幼儿园 etc",
        "surname Yuan",
    )


def test_capitalized_calendar_sense_wins_over_dialect(dictionary) -> None:
    row = readings.word_reading("周日", dictionary)
    assert row.pinyin == ("zhou1", "ri4")
    assert row.glosses == ("Sunday",)


def test_word_keeps_capitalized_holiday_and_number_senses(dictionary) -> None:
    row = readings.word_reading("十一", dictionary)
    assert row.pinyin == ("shi2", "yi1")
    assert row.glosses == ("PRC National Day (October 1st)", "eleven", "11")


@pytest.mark.parametrize(("word", "entry", "gloss", "without_pinyin"), [
    ("闲", 0, 1, False),
    ("师父", 0, 0, False),
    ("央视", 0, 0, False),
    ("女排", 0, 1, False),
    ("警局", 0, 2, False),
    ("琵", 0, 0, False),
    ("T裇", 0, 0, False),
    ("福尔摩斯", 0, 0, False),
    ("字母词", 0, 0, False),
    ("你", 0, 0, False),
    ("以", 0, 0, True),
])
def test_verifier_counts_residual_gloss_references(
    dictionary, tmp_path, monkeypatch, capsys, word, entry, gloss, without_pinyin
) -> None:
    database = build_db.build_db(
        tmp_path, ["闲"], [], dictionary, {}, {}, build_date=date(2026, 12, 15)
    )
    reference = dictionary[word][entry].glosses[gloss]
    if without_pinyin:
        reference = reference.split("[", 1)[0]
    with closing(sqlite3.connect(database)) as db, db:
        db.execute("UPDATE gloss SET text = ? WHERE text = 'idle'", (reference,))
    monkeypatch.setattr(config, "N_CHARS", 1)
    monkeypatch.setattr(config, "N_WORDS", 0)
    assert verify_content.main([
        "--database", str(database),
        "--cedict", str(FIXTURES / "cedict.txt"),
        "--report", str(tmp_path / "examples.md"),
    ]) == 1
    output = capsys.readouterr()
    assert "KPI_COUNT gloss_references=1" in output.out.splitlines()
    assert "character 闲 English gloss 1 is unusable" in output.err


def test_equivalent_to_reference_leaves_english_definitions(dictionary) -> None:
    assert readings.word_reading("即可", dictionary).glosses == (
        "can then (do sth)",
        "can immediately (do sth)",
        "(do sth) and that will suffice",
    )


def test_reference_lists_resolve_each_target_and_keep_english_expansions(dictionary) -> None:
    mandarin = readings.load_unihan_mandarin(FIXTURES / "Unihan_Readings.txt")
    deck = readings.build_readings(["碌", "媒"], [], dictionary, mandarin, {})
    assert deck.characters["碌"].glosses[:5] == (
        "used in 劳碌 (to work hard)",
        "used in 忙碌 (busy; bustling)",
        "used in 碌碌 (ordinary; commonplace)",
        "used in 庸碌 (mediocre)",
        "used in 骨碌 (to roll rapidly; to spin)",
    )
    assert deck.characters["媒"].glosses[-1] == "media, esp. news media"


def test_variant_reference_recovers_third_example_word(dictionary) -> None:
    deck = readings.build_readings(
        ["嘈"], ["嘈杂"], dictionary, {}, rank.load_wordfreq_words()
    )
    assert [row.item for row in deck.characters["嘈"].example_words] == [
        "嘈杂", "嘈杂声", "吐嘈"
    ]


def test_examples_ranked_then_wordfreq_without_duplicate_words(dictionary) -> None:
    frequencies = rank.load_wordfreq_words()
    ranked_words = ["迷你", "你好", "垃圾"]
    deck = readings.build_readings(
        ["你", "圾", "婻"],
        ranked_words,
        dictionary,
        readings.load_unihan_mandarin(FIXTURES / "Unihan_Readings.txt"),
        frequencies,
    )
    assert [row.item for row in deck.characters["你"].example_words] == ["迷你", "你好", "你们"]
    assert [row.item for row in deck.characters["圾"].example_words] == ["垃圾"]
    assert deck.characters["圾"].glosses == ("used in 垃圾 (trash)",)
    assert deck.characters["婻"].example_words == ()

    fallback_only = readings.build_readings(["你"], [], dictionary, {}, frequencies)
    assert [row.item for row in fallback_only.characters["你"].example_words] == [
        "你们", "你好", "迷你"
    ]
    report = readings.format_report(deck)
    assert "圾 — 垃圾" in report
    assert "婻 — None" in report
    assert "Characters using Unihan fallback (1)" in report


def test_missing_ranked_word_exposes_pypinyin_row_and_fails_build(dictionary) -> None:
    # 我们 is a real ranked word outside this dictionary excerpt.
    fallback = readings.word_reading("我们", dictionary)
    assert fallback.pinyin_source == "pypinyin"
    assert fallback.pinyin == ("wo3", "men5")
    assert fallback.glosses == ()
    with pytest.raises(readings.ReadingsError, match="Ranked words missing from CC-CEDICT: 我们") as exc:
        readings.build_readings(["你"], ["我们"], dictionary, {}, {})
    assert exc.value.deck.words["我们"] == fallback
    assert '我们 — `pinyin_source = "pypinyin"` (wo3 men5)' in readings.format_report(exc.value.deck)


def test_unaligned_word_is_listed_in_the_report(dictionary) -> None:
    # This mixed-script source entry has an untoned letter in its pinyin field.
    with pytest.raises(readings.ReadingsError, match="Words without per-character pinyin: T恤") as exc:
        readings.build_readings([], ["T恤"], dictionary, {}, {})
    assert exc.value.deck.word_length_mismatches == {"T恤": ("T xu4",)}
    assert "T恤 (2 characters) — T xu4" in readings.format_report(exc.value.deck)


def test_contracted_character_entry_does_not_count_as_one_syllable(dictionary) -> None:
    # CC-CEDICT writes the old contracted character 兙 with two syllables.
    assert dictionary["兙"][0].pinyin == ("shi2", "ke4")
    with pytest.raises(readings.ReadingsError, match="Characters without readings: 兙"):
        readings.build_readings(["兙"], [], dictionary, {}, {})
