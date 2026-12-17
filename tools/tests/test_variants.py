"""Variant rules checked on real CC-CEDICT extracts and the full pinned deck."""

from pathlib import Path
from urllib.error import URLError

import pytest

from hanzi_tools import cedict, config, readings, variants

FIXTURES = Path(__file__).parent / "fixtures" / "cedict"


@pytest.fixture(scope="module")
def fixture_deck() -> tuple[readings.DeckReadings, list[variants.Variant]]:
    dictionary = cedict.load(FIXTURES / "cedict.txt")
    mandarin = readings.load_unihan_mandarin(FIXTURES / "Unihan_Readings.txt")
    words = [
        "花", "一点", "一点儿", "哪儿", "一会儿", "馅饼", "垃圾", "日期", "和平",
        "和面", "行长", "朋友", "妈妈", "孩子", "桌子", "知道", "出差", "大部分",
        "长期", "行为", "部署", "应当",
    ]
    deck = readings.build_readings(
        list("花和期是行妈友儿垃圾子长署应"), words, dictionary, mandarin, {}
    )
    return deck, variants.build_variants(deck, dictionary, words)


def test_erhua_links_to_deck_headword(fixture_deck) -> None:
    deck, rows = fixture_deck
    assert {row for row in rows if row.variety == "erhua"} == {
        ("一点", "erhua", ("yi1", "dian3", "r5"), "cedict"),
        ("花", "erhua", ("hua1", "r5"), "cedict"),
        ("馅饼", "erhua", ("xian4", "r5", "bing3"), "cedict"),
    }
    assert deck.words["哪儿"].pinyin == ("na3", "r5")
    assert deck.words["一会儿"].pinyin == ("yi1", "hui4", "r5")


def test_taiwan_direct_and_propagation_match_the_character_reading(fixture_deck) -> None:
    deck, rows = fixture_deck
    assert ("和", "taiwan", ("han4",), "cedict") in rows
    assert ("期", "taiwan", ("qi2",), "cedict") in rows
    assert ("垃圾", "taiwan", ("le4", "se4"), "cedict") in rows
    assert ("大部分", "taiwan", ("da4", "bu4", "fen4"), "cedict") in rows
    assert ("日期", "taiwan", ("ri4", "qi2"), "propagated") in rows
    assert ("和面", "taiwan", ("huo4", "mian4"), "propagated") in rows
    assert all(row.item != "行长" for row in rows if row.variety == "taiwan")
    assert [row for row in rows if row.item == "垃圾" and row.variety == "taiwan"] == [
        ("垃圾", "taiwan", ("le4", "se4"), "cedict")
    ]
    assert deck.words["垃圾"].pinyin == ("la1", "ji1")


def test_scoped_and_surname_taiwan_tags_stay_on_character(fixture_deck) -> None:
    _, rows = fixture_deck
    assert ("和", "taiwan", ("han4",), "cedict") in rows
    assert ("行", "taiwan", ("xing4",), "cedict") in rows
    assert ("长", "taiwan", ("zhang4",), "cedict") in rows
    assert ("署", "taiwan", ("shu4",), "cedict") in rows
    assert ("应", "taiwan", ("ying4",), "cedict") in rows
    assert ("长期", "taiwan", ("chang2", "qi2"), "propagated") in rows
    assert not any(
        row.variety == "taiwan" and row.item in {"和平", "行为", "部署", "应当"}
        for row in rows
    )
    assert not any(
        row.variety == "taiwan" and row.item == "长期" and row.pinyin[0] == "zhang4"
        for row in rows
    )


def test_taiwan_propagation_requires_common_sense_and_traditional_spelling() -> None:
    dictionary = cedict.load(FIXTURES / "cedict.txt")
    words = ["曲线", "扭曲", "酒曲", "方法", "办法", "法律", "想法", "法国"]
    deck = readings.build_readings(["曲", "法"], words, dictionary, {}, {})
    rows = variants.build_variants(deck, dictionary, words)
    assert ("曲", "taiwan", ("qu2",), "cedict") in rows
    assert ("法", "taiwan", ("fa4",), "cedict") in rows
    assert [row for row in rows if row.variety == "taiwan" and row.item in words] == [
        ("酒曲", "taiwan", ("jiu3", "qu2"), "propagated"),
    ]


def test_direct_word_taiwan_tags_require_the_selected_dictionary_entry() -> None:
    dictionary = cedict.load(FIXTURES / "cedict.txt")
    words = ["疏散", "朝鲜"]
    deck = readings.build_readings([], words, dictionary, {}, {})
    rows = variants.build_variants(deck, dictionary, words)
    assert deck.words["疏散"].pinyin == ("shu1", "san4")
    assert deck.words["疏散"].glosses[0] == "to scatter; to disperse; to evacuate"
    assert [row for row in rows if row.variety == "taiwan"] == [
        ("朝鲜", "taiwan", ("chao2", "xian1"), "cedict"),
    ]


def test_taiwan_tag_belongs_to_the_idle_sense_of_shusan() -> None:
    dictionary = cedict.load(FIXTURES / "cedict.txt")
    words = ["疏散"]
    idle = {**dictionary, "疏散": dictionary["疏散"][:1]}
    deck = readings.build_readings([], words, idle, {}, {})
    rows = variants.build_variants(deck, idle, words)
    assert deck.words["疏散"].pinyin == ("shu1", "san3")
    assert deck.words["疏散"].glosses == ("idle; leisurely; laid-back",)
    assert [row for row in rows if row.variety == "taiwan"] == [
        ("疏散", "taiwan", ("shu1", "san4"), "cedict"),
    ]


def test_full_tone_restores_last_syllable_except_particles(fixture_deck) -> None:
    deck, rows = fixture_deck
    assert ("朋友", "full_tone", ("peng2", "you3"), "derived") in rows
    assert ("妈妈", "full_tone", ("ma1", "ma1"), "derived") in rows
    assert all(row.item not in {"孩子", "桌子"} for row in rows if row.variety == "full_tone")
    assert deck.words["朋友"].pinyin == ("peng2", "you5")


def test_full_tone_excludes_the_default_and_other_headword_senses() -> None:
    dictionary = cedict.load(FIXTURES / "cedict.txt")
    words = ["出来", "过来", "知道"]
    deck = readings.build_readings([], words, dictionary, {}, {})
    rows = variants.build_variants(deck, dictionary, words)
    assert deck.words["出来"].pinyin == ("chu1", "lai2")
    assert deck.words["过来"].pinyin == ("guo4", "lai2")
    assert deck.words["知道"].pinyin == ("zhi1", "dao4")
    assert not any(row.variety == "full_tone" for row in rows)

    complement = {**dictionary, "出来": dictionary["出来"][1:]}
    deck = readings.build_readings([], words, complement, {}, {})
    rows = variants.build_variants(deck, complement, words)
    assert deck.words["出来"].pinyin == ("chu5", "lai5")
    assert [row for row in rows if row.variety == "full_tone"] == [
        ("出来", "full_tone", ("chu5", "lai2"), "derived"),
    ]


def test_full_tone_keeps_the_final_syllable_and_sense() -> None:
    dictionary = cedict.load(FIXTURES / "cedict.txt")
    words = ["钥匙", "头发", "大部分", "起来"]
    deck = readings.build_readings(["匙", "发", "分"], words, dictionary, {}, {})
    rows = variants.build_variants(deck, dictionary, words)
    assert deck.words["钥匙"].pinyin == ("yao4", "shi5")
    assert deck.words["钥匙"].glosses == ("key",)
    assert deck.characters["发"].readings[0] == "fa1"
    assert deck.characters["分"].readings[0] == "fen1"
    assert {row for row in rows if row.variety == "full_tone"} == {
        ("头发", "full_tone", ("tou2", "fa4"), "derived"),
        ("大部分", "full_tone", ("da4", "bu4", "fen4"), "derived"),
        ("起来", "full_tone", ("qi3", "lai2"), "derived"),
    }


def test_erhua_suffix_has_no_full_tone_to_restore(fixture_deck) -> None:
    deck, rows = fixture_deck
    full_tone_words = {row.item for row in rows if row.variety == "full_tone"}
    assert full_tone_words.isdisjoint(
        word for word, row in deck.words.items() if row.pinyin[-1] == "r5"
    )


def test_southern_merges_retroflex_initials_without_changing_standard(fixture_deck) -> None:
    deck, rows = fixture_deck
    assert ("是", "southern", ("si4",), "derived") in rows
    assert ("知道", "southern", ("zi1", "dao4"), "derived") in rows
    assert ("出差", "southern", ("cu1", "cai1"), "derived") in rows
    assert deck.characters["是"].readings == ("shi4",)
    assert deck.words["知道"].pinyin == ("zhi1", "dao4")


@pytest.mark.network
def test_full_pinned_readings_and_variant_counts() -> None:
    try:
        chars, words, dictionary, mandarin, frequencies = readings.load_ranked_inputs()
    except (URLError, OSError) as exc:
        pytest.skip(f"offline or source unavailable: {exc}")

    deck = readings.build_readings(chars, words, dictionary, mandarin, frequencies)
    assert len(chars) == len(deck.characters) == config.N_CHARS
    assert len(words) == config.N_WORDS
    assert len(deck.words) == sum(len(word) > 1 for word in words)
    assert all(row.readings and row.glosses for row in deck.characters.values())
    assert all(row.pinyin_source == "cedict" and row.glosses for row in deck.words.values())
    assert all(len(word) == len(row.pinyin) for word, row in deck.words.items())
    assert not deck.word_length_mismatches
    for cards in (deck.characters, deck.words):
        assert all("CL:" not in gloss for row in cards.values() for gloss in row.glosses)

    rows = variants.build_variants(deck, dictionary, words)
    everyday_words = {"多少", "妻子", "说法", "好处"}
    assert {
        row for row in rows if row.variety == "full_tone" and row.item in everyday_words
    } == {
        ("好处", "full_tone", ("hao3", "chu4"), "derived"),
    }
    assert all(
        row.pinyin != deck.words[row.item].pinyin
        for row in rows if row.variety == "taiwan" and row.item in deck.words
    )
    for row in rows:
        if row.variety == "full_tone":
            standard = deck.words[row.item].pinyin
            assert row.pinyin != standard
            assert standard[-1] != "r5"
    counts = {
        "erhua": len({row.item for row in rows if row.variety == "erhua"}),
        "direct Taiwan characters": len({
            row.item for row in rows
            if row.variety == "taiwan" and row.source == "cedict" and len(row.item) == 1
        }),
        "direct Taiwan words": len({
            row.item for row in rows
            if row.variety == "taiwan" and row.source == "cedict" and len(row.item) > 1
        }),
        "full tone": len({row.item for row in rows if row.variety == "full_tone"}),
        "southern characters": len({
            row.item for row in rows if row.variety == "southern" and len(row.item) == 1
        }),
    }
    expected = {
        "erhua": 32,
        "direct Taiwan characters": 185,
        "direct Taiwan words": 17,
        "full tone": 224,
        "southern characters": 571,
    }
    assert any(row.source == "propagated" for row in rows)
    assert len(rows) == len({row[:3] for row in rows})
    outside_tolerance = {
        kind: count for kind, count in counts.items()
        if count != pytest.approx(expected[kind], rel=0.1)
    }
    assert not outside_tolerance and counts["full tone"] >= 200, (counts, expected)
