from __future__ import annotations

import csv
import json
from contextlib import closing
from dataclasses import replace
from pathlib import Path

import pytest

from hanzi_tools import config, gloss_inputs, sources, verify_gloss

CFDICT_SAMPLE = (
    "喜歡 喜欢 [xi3 huan5] /aimer/apprécier/se plaire (dans)/prendre plaisir à/"
    "avoir du gout pour/être amateur de/kiffer/\n"
    "法郎索瓦\u3000萨维叶 法郎索瓦\u3000萨维叶 [fa3 lang2 suo3 wa3 sa4 wei2 ye4] /François Xavier/\n"
    "朋友 朋友 [peng2 you5] /ami/copain/\n"
)


@pytest.fixture(scope="module")
def content():
    with closing(gloss_inputs.open_content(config.CONTENT_DB)) as db:
        targets = set(gloss_inputs.read_targets(db))
        _, cfdict_words = verify_gloss.load_manifest(gloss_inputs.INPUTS_DIR / "MANIFEST.tsv", targets)
        return targets, verify_gloss.read_vocabulary(db, cfdict_words)


@pytest.fixture
def character():
    # Content database, CC-CEDICT: 吃 [chi1], "to eat; to consume".
    return {
        "kind": "character", "item": "吃", "rank": 367,
        "en": ["to eat"], "fr": ["manger"], "es": ["comer"],
        "syn": {
            "en": ["eat", "consume", "have a meal"],
            "fr": ["se nourrir", "consommer", "prendre un repas"],
            "es": ["alimentarse", "consumir", "ingerir"],
        },
    }


@pytest.fixture
def word():
    # Content database, CC-CEDICT: 喜欢 [xi3 huan5], "to like; to be fond of".
    return {
        "kind": "word", "item": "喜欢", "rank": 121,
        "en": ["to like"], "fr": ["aimer"], "es": ["gustar"],
        "syn": {
            "en": ["enjoy", "be fond of", "take pleasure in"],
            "fr": ["apprécier", "affectionner", "prendre plaisir à"],
            "es": ["agradar", "disfrutar", "tener afición por"],
        },
        "sentence": {
            "hanzi": "我喜欢你。", "pinyin": "wo3 xi3 huan5 ni3",
            "en": "I like you.", "fr": "Je t'aime bien.", "es": "Me gustas.",
        },
        "sentence_review": {"natural": True, "by": "test-reviewer", "note": "Everyday expression."},
    }


def _write(path: Path, *records) -> Path:
    path.write_text("".join(json.dumps(record, ensure_ascii=False) + "\n" for record in records),
                    encoding="utf-8")
    return path


def _verify(tmp_path, content, record, *, target_item=None, allow_unreviewed=False):
    targets, vocabulary = content
    target = next(target for target in targets if target.item == (target_item or record["item"]))
    path = _write(tmp_path / f"{target.shard}.jsonl", record)
    return verify_gloss.verify_files(
        [path], {target.shard: {target.item: target}}, vocabulary,
        allow_unreviewed=allow_unreviewed,
    )[0]


def _read_tsv(path):
    with path.open(encoding="utf-8", newline="") as file:
        return list(csv.DictReader(file, delimiter="\t", quoting=csv.QUOTE_NONE))


def test_pinned_cfdict_sample(tmp_path):
    record = json.loads((config.CONTENT_SOURCES / "cfdict.json").read_text(encoding="utf-8"))
    sources.validate_source_record(record)
    assert record["url"] == gloss_inputs.CFDICT.url
    assert record["sha256"] == gloss_inputs.CFDICT.sha256

    source = tmp_path / "cfdict.u8"
    source.write_text(CFDICT_SAMPLE, encoding="utf-8-sig")
    french = gloss_inputs.load_cfdict(source)
    assert french["喜欢"][:2] == ("aimer", "apprécier")
    assert french["朋友"] == ("ami", "copain")
    assert french["法郎索瓦\u3000萨维叶"] == ("François Xavier",)


def test_input_generator_and_committed_partition(tmp_path, content):
    targets, vocabulary = content
    gloss_inputs.generate(config.CONTENT_DB, tmp_path, {"喜欢": ("aimer",)})
    shards, _ = verify_gloss.load_manifest(tmp_path / "MANIFEST.tsv", targets)
    assert len(shards) == 13
    assert set(tmp_path.glob("*.tsv")) == {
        tmp_path / name for name in ("MANIFEST.tsv", *(f"{shard}.tsv" for shard in shards))
    }
    assert (tmp_path / "MANIFEST.tsv").read_bytes() == (gloss_inputs.INPUTS_DIR / "MANIFEST.tsv").read_bytes()

    for shard, expected in shards.items():
        name = f"{shard}.tsv"
        rows = _read_tsv(tmp_path / name)
        committed = _read_tsv(gloss_inputs.INPUTS_DIR / name)
        assert [row["item"] for row in rows] == list(expected)
        assert len(rows) == len(committed)
        allowed = []
        vocabulary_prefix = list(vocabulary.ranks)
        for row, checked_in in zip(rows, committed, strict=True):
            target = expected[row["item"]]
            assert int(row["rank"]) == target.rank
            assert json.loads(row["pinyin"])
            assert json.loads(row["en"])
            assert json.loads(row["fr"]) == (["aimer"] if target.item == "喜欢" else [])
            assert {k: v for k, v in row.items() if k != "fr"} == {
                k: v for k, v in checked_in.items() if k != "fr"
            }
            if target.kind == "word":
                allowed.extend(json.loads(row["allowed_vocab_added"]))
                end = max(500, target.rank - 1)
                assert int(row["allowed_through_rank"]) == end
                assert allowed == vocabulary_prefix[:end]
            if target.item == "喜欢":
                assert json.loads(row["fr"]) == ["aimer"]
                assert json.loads(checked_in["fr"])[:2] == ["aimer", "apprécier"]


@pytest.mark.parametrize("damage", ["duplicate", "omitted", "wrong shard", "wrong rank"])
def test_manifest_rejects_bad_partition(tmp_path, content, damage):
    targets, _ = content
    lines = (gloss_inputs.INPUTS_DIR / "MANIFEST.tsv").read_text(encoding="utf-8").splitlines()
    if damage == "duplicate":
        lines.append(lines[-1])
    elif damage == "omitted":
        lines.pop()
    elif damage == "wrong shard":
        lines[1] = lines[1].replace("chars-0001", "chars-0501")
    else:
        columns = lines[1].split("\t")
        columns[2] = "2"
        lines[1] = "\t".join(columns)
    path = tmp_path / "MANIFEST.tsv"
    path.write_text("\n".join(lines) + "\n", encoding="utf-8")

    with pytest.raises(ValueError, match="missing|misassigned"):
        verify_gloss.load_manifest(path, targets)


def test_manifest_rejects_an_input_shard_with_wrong_rank(tmp_path, content):
    targets, _ = content
    gloss_inputs.generate(config.CONTENT_DB, tmp_path, {})
    shard = tmp_path / "chars-0001.tsv"
    text = shard.read_text(encoding="utf-8").replace("\n1\t的\t", "\n2\t的\t", 1)
    shard.write_text(text, encoding="utf-8")
    with pytest.raises(ValueError, match="expected '的' at rank 1"):
        verify_gloss.load_manifest(tmp_path / "MANIFEST.tsv", targets)


def test_good_character_and_word(tmp_path, content, character, word):
    for record in (character, word):
        result = _verify(tmp_path, content, record)
        assert result.records == 1
        assert result.failures == []
        assert result.warnings == []


@pytest.mark.parametrize("raw,diagnosis", [
    (b'{"item":\n', "invalid JSON"),
    (b'[]\n', "record must be a JSON object"),
    (b'{"rank": 121, "rank": 122}\n', "duplicate JSON key"),
    (b'{"rank": NaN}\n', "invalid JSON constant"),
    (b'\xff\n', "invalid JSON"),
    (b'\n', "invalid JSON"),
])
def test_bad_json(tmp_path, content, raw, diagnosis):
    targets, vocabulary = content
    target = next(target for target in targets if target.item == "喜欢")
    path = tmp_path / "words-0001.jsonl"
    path.write_bytes(raw)
    result, = verify_gloss.verify_files([path], {target.shard: {target.item: target}}, vocabulary)
    assert any(diagnosis in issue for issue in result.failures)


@pytest.mark.parametrize("mutation,diagnosis", [
    ({"kind": "person"}, "valid kind"),
    ({"kind": None}, "valid kind"),
    ({"item": ""}, "non-empty item"),
    ({"item": "行"}, "unexpected character"),
    ({"rank": True}, "integer rank"),
    ({"rank": 368}, "does not match input rank 367"),
    ({"en": []}, "en must be a non-empty list"),
    ({"fr": [" "]}, "fr[1] must be a non-empty gloss"),
    ({"es": "comer"}, "es must be a non-empty list"),
    ({"en": ["to have something to eat"]}, "exceeds 4 words"),
    ({"en": ["to eat", "consume and take in food during the course of a meal"]}, "exceeds 40 characters"),
    ({"fr": ["consume"]}, "fr copies an English"),
    ({"es": ["EAT!"]}, "es copies an English"),
    ({"fr": ["manger 吃"]}, "contains Han characters"),
    ({"es": ["comer 𠮷"]}, "contains Han characters"),
    ({"fr": ["manger chi1"]}, "contains pinyin"),
    ({"es": ["comer chī"]}, "contains pinyin"),
    ({"fr": ["chi"]}, "fr[1] contains pinyin"),
    ({"es": ["chi"]}, "es[1] contains pinyin"),
    ({"fr": ["manger (chi)"]}, "fr[1] contains pinyin"),
    ({"es": ["comer (chi)"]}, "es[1] contains pinyin"),
    ({"syn": {"fr": ["manger", "chi manger", "avaler"]}}, "syn.fr[2] contains pinyin"),
    ({"fr": ["nihao"]}, "contains pinyin"),
    ({"es": ["xihuan"]}, "contains pinyin"),
    ({"syn": None}, "syn must be an object"),
    ({"syn": {"en": ["eat", "consume"]}}, "3 to 8 synonyms"),
    ({"syn": {"en": ["eat", "consume", "dine", "feed", "chew", "bite", "devour", "ingest", "graze"]}},
     "3 to 8 synonyms"),
    ({"syn": {"en": ["Eat", "to eat!", "consume"]}}, "duplicates a normalised synonym"),
    ({"syn": {"fr": ["manger", "Mánger!", "se nourrir"]}}, "duplicates a normalised synonym"),
    ({"syn": {"es": ["comer", "consumir", "chi1"]}}, "contains pinyin"),
    ({"syn": {"fr": ["manger", "avaler", "吃"]}}, "contains Han characters"),
    ({"syn": {"en": ["eat", None, "consume"]}}, "must be a non-empty gloss"),
    ({"sentence": {}}, "character records cannot have sentence"),
    ({"sentence_review": None}, "character records cannot have sentence"),
])
def test_bad_gloss_record(tmp_path, content, character, mutation, diagnosis):
    character.update(mutation)
    result = _verify(tmp_path, content, character, target_item="吃")
    assert any(diagnosis in issue for issue in result.failures)


def test_cognate_and_accent_are_allowed(tmp_path, content):
    # Content database, CC-CEDICT: 重要 [zhong4 yao4], "important; significant; major".
    result = _verify(tmp_path, content, {
        "kind": "word", "item": "重要", "rank": 235,
        "en": ["important"], "fr": ["important"], "es": ["importante"],
        "syn": {
            "en": ["essential", "significant", "major"],
            "fr": ["essentiel", "majeur", "capital"],
            "es": ["esencial", "significativo", "primordial"],
        },
        "sentence": {
            "hanzi": "这很重要。", "pinyin": "zhe4 hen3 zhong4 yao4",
            "en": "This is important.", "fr": "C'est très important.", "es": "Esto es muy importante.",
        },
        "sentence_review": {"natural": True, "by": "test-reviewer", "note": ""},
    })
    assert result.failures == []
    _, vocabulary = content
    assert not verify_gloss._contains_pinyin("être là", "fr", "重要", vocabulary)
    assert not verify_gloss._contains_pinyin("decir que sí", "es", "重要", vocabulary)


@pytest.mark.parametrize("yam", ["ñame", "n\u0303ame"])
def test_spanish_yam_gloss_preserves_enye(tmp_path, content, yam):
    # Content database, CC-CEDICT: 薯 [shu3], "potato; yam".
    result = _verify(tmp_path, content, {
        "kind": "character", "item": "薯", "rank": 2406,
        "en": ["yam", "potato"], "fr": ["igname"], "es": [yam],
        "syn": {
            "en": ["sweet potato", "tuber", "root vegetable"],
            "fr": ["patate douce", "tubercule", "pomme de terre"],
            "es": ["batata", "tubérculo", "papa"],
        },
    })
    assert result.failures == result.warnings == []


@pytest.mark.parametrize("gloss,valid", [("de", True), ("de5", False), ("di", False)])
def test_possessive_particle_gloss_can_overlap_its_reading(tmp_path, content, gloss, valid):
    # CFDICT [de5] gives "de" for 的. Its [di4] sense is "centre de la cible".
    result = _verify(tmp_path, content, {
        "kind": "character", "item": "的", "rank": 1,
        "en": ["possessive particle"], "fr": [gloss], "es": [gloss],
        "syn": {
            "en": ["of", "possessive", "particle"],
            "fr": ["lien de possession", "marque de possession", "particule"],
            "es": ["marca de posesión", "enlace posesivo", "partícula"],
        },
    })
    assert result.warnings == []
    assert len(result.failures) == (0 if valid else 2)
    if not valid:
        assert [issue.split("failure: ")[1] for issue in result.failures] == [
            f"fr[1] contains pinyin: {gloss!r}", f"es[1] contains pinyin: {gloss!r}",
        ]


@pytest.mark.parametrize("gloss,valid", [("yuan", True), ("yuan2", False), ("yuán", False), ("yuān", False)])
def test_yuan_currency_gloss_is_allowed_in_french_and_spanish(tmp_path, content, gloss, valid):
    # Committed CFDICT input for rank-402 元 [yuan2] lists "yuan" as its currency gloss.
    result = _verify(tmp_path, content, {
        "kind": "character", "item": "元", "rank": 402,
        "en": ["yuan", "currency unit"], "fr": [gloss], "es": [gloss],
        "syn": {
            "en": ["Chinese dollar", "currency", "money unit"],
            "fr": ["monnaie chinoise", "devise chinoise", "unité monétaire"],
            "es": ["moneda china", "divisa china", "unidad monetaria"],
        },
    })
    assert result.warnings == []
    assert len(result.failures) == (0 if valid else 2)
    if not valid:
        assert [issue.split("failure: ")[1] for issue in result.failures] == [
            f"fr[1] contains pinyin: {gloss!r}", f"es[1] contains pinyin: {gloss!r}",
        ]


@pytest.mark.parametrize("gloss", ["particule ma", "question ma interrogative", "ma sert à interroger"])
def test_question_particle_ma_rejects_untranslated_transliteration(tmp_path, content, gloss):
    # Rank-37 吗 [ma5]: "ma" equals the card's own reading in these glosses.
    result = _verify(tmp_path, content, {
        "kind": "character", "item": "吗", "rank": 37,
        "en": ["yes-no question particle"], "fr": [gloss], "es": ["partícula interrogativa"],
        "syn": {
            "en": ["question marker", "question particle", "yes or no"],
            "fr": ["marque de question", "particule de question", "interrogation fermée"],
            "es": ["marca de pregunta", "interrogación cerrada", "pregunta de sí o no"],
        },
    })
    assert result.warnings == []
    assert len(result.failures) == 1
    assert result.failures[0].endswith(f"fr[1] contains pinyin: {gloss!r}")


@pytest.mark.parametrize("gloss", ["má", "ma", "ma2"])
def test_hemp_ma_rejects_toned_and_untoned_own_reading(tmp_path, content, gloss):
    # Rank-843 麻 [ma2]: both toned "má" and untoned "ma" equal the card's own reading.
    result = _verify(tmp_path, content, {
        "kind": "character", "item": "麻", "rank": 843,
        "en": ["hemp"], "fr": [gloss], "es": [gloss],
        "syn": {
            "en": ["flax", "linen", "tingle"],
            "fr": ["chanvre", "lin", "picotement"],
            "es": ["cáñamo", "lino", "hormigueo"],
        },
    })
    assert result.warnings == []
    assert [issue.split("failure: ")[1] for issue in result.failures] == [
        f"fr[1] contains pinyin: {gloss!r}", f"es[1] contains pinyin: {gloss!r}",
    ]


def test_cfdict_words_rebiquer_and_se_faner_pass(tmp_path, content):
    # Rank-2493 翘 [qiao4, qiao2]: CFDICT gives "rebiquer".
    qiao = _verify(tmp_path, content, {
        "kind": "character", "item": "翘", "rank": 2493,
        "en": ["to stick up", "to curl up"], "fr": ["rebiquer"], "es": ["levantarse"],
        "syn": {
            "en": ["raise", "lift up", "turn up"],
            "fr": ["lever", "dresser", "se relever"],
            "es": ["alzar", "elevar", "encorvarse"],
        },
    })
    assert qiao.failures == qiao.warnings == []

    # Rank-3741 凋 [diao1]: CFDICT gives "se faner".
    diao = _verify(tmp_path, content, {
        "kind": "character", "item": "凋", "rank": 3741,
        "en": ["to wither"], "fr": ["se faner"], "es": ["marchitarse"],
        "syn": {
            "en": ["wilt", "fade", "dry up"],
            "fr": ["se flétrir", "se dessécher", "dépérir"],
            "es": ["mustiarse", "ajarse", "secarse"],
        },
    })
    assert diao.failures == diao.warnings == []


@pytest.mark.parametrize("gloss,valid", [("faner", True), ("fan3 er2", False)])
def test_cfdict_wither_gloss_can_spell_pinyin_syllables(tmp_path, content, gloss, valid):
    # Rank-857 败 [bai4]: CFDICT gives "faner" for the withering sense.
    result = _verify(tmp_path, content, {
        "kind": "character", "item": "败", "rank": 857,
        "en": ["to wither"], "fr": [gloss], "es": ["marchitarse"],
        "syn": {
            "en": ["wilt", "fade", "dry up"],
            "fr": ["se flétrir", "se dessécher", "se décolorer"],
            "es": ["mustiarse", "ajarse", "secarse"],
        },
    })
    assert result.warnings == []
    if valid:
        assert result.failures == []
    else:
        assert len(result.failures) == 1
        assert result.failures[0].endswith(f"fr[1] contains pinyin: {gloss!r}")


@pytest.mark.parametrize("item,language,gloss,contains_pinyin", [
    ("地", "fr", "marque de manière", False),
    ("地", "fr", "marque adverbiale (de)", True),
    ("地", "fr", "particule de", True),
    ("地", "es", "marca de modo", False),
    ("地", "es", "partícula adverbial (de)", True),
    ("地", "es", "partícula de", True),
    ("妈", "fr", "ma chère mère", True),
    ("妈", "fr", "mère ma", True),
    ("吗", "fr", "particule ma", True),
    ("吗", "fr", "ma sert à interroger", True),
    ("麻", "fr", "má", True),
    ("麻", "es", "má", True),
    ("翘", "fr", "rebiquer", False),
    ("凋", "fr", "se faner", False),
    ("吃", "fr", "banalite", False),
    ("呀", "es", "partícula ya", True),
])
def test_reading_and_language_word_detection(content, item, language, gloss, contains_pinyin):
    _, vocabulary = content
    assert verify_gloss._contains_pinyin(gloss, language, item, vocabulary) is contains_pinyin


def test_missing_record_and_duplicate_within_file(tmp_path, content, character):
    targets, vocabulary = content
    expected = {target.item: target for target in targets if target.item in {"吃", "朋"}}
    path = _write(tmp_path / "chars-0001.jsonl", character, character)
    result, = verify_gloss.verify_files([path], {"chars-0001": expected}, vocabulary)
    assert result.records == 2
    assert any("duplicate character '吃'" in issue for issue in result.failures)
    assert any("missing character '朋'" in issue for issue in result.failures)


def test_duplicate_across_files_and_wrong_range(tmp_path, content, word):
    targets, vocabulary = content
    expected = {target.shard: {target.item: target} for target in targets
                if target.item in {"喜欢", "音乐"}}
    first = _write(tmp_path / "words-0001.jsonl", word)
    second = _write(tmp_path / "words-0601.jsonl", word)
    good, bad = verify_gloss.verify_files([first, second], expected, vocabulary)
    assert good.failures == []
    assert any("duplicate word '喜欢'" in issue for issue in bad.failures)
    assert any("unexpected word '喜欢' for this input shard" in issue for issue in bad.failures)
    assert any("missing word '音乐'" in issue for issue in bad.failures)


@pytest.mark.parametrize("field,value,diagnosis", [
    ("natural", False, "marks the sentence as unnatural"),
    ("natural", "true", "requires a boolean natural"),
    ("by", "", "a reviewer in by"),
    ("note", None, "a string note"),
])
def test_review_verdict_is_required_even_in_writer_mode(tmp_path, content, word, field, value, diagnosis):
    word["sentence_review"][field] = value
    result = _verify(tmp_path, content, word, allow_unreviewed=True)
    assert any(diagnosis in issue for issue in result.failures)


def test_writer_mode_only_allows_an_absent_review(tmp_path, content, word):
    del word["sentence_review"]
    assert _verify(tmp_path, content, word).failures
    assert _verify(tmp_path, content, word, allow_unreviewed=True).failures == []


def test_word_requires_sentence(tmp_path, content, word):
    del word["sentence"]
    result = _verify(tmp_path, content, word)
    assert any("sentence must be an object" in issue for issue in result.failures)


@pytest.mark.parametrize("mutation,diagnosis", [
    ({"hanzi": ""}, "sentence.hanzi must be a non-empty sentence"),
    ({"hanzi": "我喜欢你A。"}, "other than Han"),
    ({"hanzi": "我们都喜欢你和你的朋友。"}, "1 to 10 Han characters"),
    ({"hanzi": "我爱你。", "pinyin": "wo3 ai4 ni3"}, "missing target '喜欢' as a whole token"),
    ({"pinyin": "wo3 xi3 huan1"}, "one numbered syllable per Han"),
    ({"pinyin": "wo3 xi3 huan1 ni"}, "one numbered syllable per Han"),
    ({"pinyin": "wo3 xi3 huan1 ni1"}, "ni1, pypinyin expects ni3"),
    ({"pinyin": "wo5 xi3 huan1 ni3"}, "wo5, pypinyin expects wo3"),
    ({"pinyin": "wo3 xi3 huan1 qi3"}, "qi3, pypinyin expects ni3"),
    ({"en": ""}, "sentence.en must be a non-empty translation"),
    ({"fr": 12}, "sentence.fr must be a non-empty translation"),
    ({"es": None}, "sentence.es must be a non-empty translation"),
    ({"hanzi": "我喜欢这张券。", "pinyin": "wo3 xi3 huan1 zhe4 zhang1 quan4"},
     "sentence token '券' is outside the top 8,000 words"),
])
def test_bad_sentence(tmp_path, content, word, mutation, diagnosis):
    word["sentence"].update(mutation)
    result = _verify(tmp_path, content, word)
    assert any(diagnosis in issue for issue in result.failures)


@pytest.mark.parametrize("hanzi", ["我喜欢音乐会。", "我喜欢音乐 会。", "我喜欢音\u3000乐\t会。"])
def test_target_substring_in_longer_word_is_not_a_token(tmp_path, content, word, hanzi):
    word.update(item="音乐", rank=611, sentence={
        "hanzi": hanzi, "pinyin": "wo3 xi3 huan1 yin1 yue4 hui4",
        "en": "I like concerts.", "fr": "J'aime les concerts.", "es": "Me gustan los conciertos.",
    })
    result = _verify(tmp_path, content, word)
    assert any("missing target '音乐' as a whole token" in issue for issue in result.failures)
    assert any("'音乐会' (rank 5467) is outside allowed vocabulary" in issue for issue in result.warnings)


def test_later_word_within_vocabulary_is_only_a_warning(tmp_path, content, word):
    word["sentence"].update({
        "hanzi": "我喜欢喝茶。", "pinyin": "wo3 xi3 huan5 he1 cha2",
        "en": "I like drinking tea.", "fr": "J'aime boire du thé.", "es": "Me gusta beber té.",
    })
    result = _verify(tmp_path, content, word)
    assert result.failures == []
    assert len(result.warnings) == 1
    assert "'喝茶' (rank 7881) is outside allowed vocabulary" in result.warnings[0]


@pytest.mark.parametrize("hanzi,reading", [
    ("我喜欢你。", "wo3 xi3 huan5 ni3"),
    ("我喜欢你。", "wo3 xi3 huan1 ni3"),
    ("我喜欢爸爸。", "wo3 xi3 huan5 ba4 ba5"),
    ("我喜欢爸爸。", "wo3 xi3 huan5 ba4 ba4"),
    ("我喜欢看书。", "wo3 xi3 huan5 kan4 shu1"),
    ("我喜欢一个人。", "wo3 xi3 huan5 yi1 ge5 ren2"),
    ("我喜欢一个人。", "wo3 xi3 huan5 yi2 ge5 ren2"),
    ("我们一起看书。", "wo3 men5 yi1 qi3 kan4 shu1"),
    ("我们一起看书。", "wo3 men5 yi4 qi3 kan4 shu1"),
    ("他不是我朋友。", "ta1 bu4 shi4 wo3 peng2 you5"),
    ("他不是我朋友。", "ta1 bu2 shi4 wo3 peng2 you5"),
    ("他不是我朋友。", "ta1 bu2 shi4 wo3 peng2 you3"),
])
def test_contextual_dictionary_readings_and_sandhi_do_not_count_as_mismatches(
    tmp_path, content, word, hanzi, reading,
):
    target_item = next(item for item in ("喜欢", "一起", "不是") if item in hanzi)
    targets, _ = content
    target = next(target for target in targets if target.item == target_item)
    word.update(item=target.item, rank=target.rank)
    word["sentence"].update(hanzi=hanzi, pinyin=reading)
    result = _verify(tmp_path, content, word)
    assert result.failures == result.warnings == []
    assert result.mismatched_sentences == 0


@pytest.mark.parametrize("reading,expect_warning", [
    ("qing3 ba3 dong1 xi5 xiang4 wo3 tui1", False),
    ("qing3 ba3 dong1 xi1 xiang4 wo3 tui1", True),
])
def test_dongxi_before_xiang_accepts_or_warns_without_hard_failing(
    tmp_path, content, reading, expect_warning,
):
    # Both dictionary readings of 东西 (dong1 xi5, dong1 xi1) avoid per-syllable hard failure.
    result = _verify(tmp_path, content, {
        "kind": "word", "item": "东西", "rank": 151,
        "en": ["thing", "east and west"], "fr": ["chose", "est et ouest"],
        "es": ["cosa", "este y oeste"],
        "syn": {
            "en": ["object", "stuff", "item"],
            "fr": ["objet", "truc", "machin"],
            "es": ["objeto", "artículo", "elemento"],
        },
        "sentence": {
            "hanzi": "请把东西向我推。", "pinyin": reading,
            "en": "Please push the thing toward me.",
            "fr": "Pousse la chose vers moi.",
            "es": "Empuja la cosa hacia mí.",
        },
    }, allow_unreviewed=True)
    pinyin_warnings = [issue for issue in result.warnings if "sentence pinyin" in issue]
    pinyin_failures = [issue for issue in result.failures if "sentence pinyin" in issue]
    assert pinyin_failures == []
    if expect_warning:
        assert len(pinyin_warnings) == 1
        assert "(西): xi1, expected xi5" in pinyin_warnings[0]
        assert result.mismatched_sentences == 1
        assert len(result.failures) == 1
        assert "pinyin mismatches in 1/1 records exceed 5%" in result.failures[0]
    else:
        assert pinyin_warnings == []
        assert result.mismatched_sentences == 0
        assert result.failures == []


def test_dongxi_invalid_reading_still_hard_fails(tmp_path, content):
    result = _verify(tmp_path, content, {
        "kind": "word", "item": "东西", "rank": 151,
        "en": ["thing"], "fr": ["chose"], "es": ["cosa"],
        "syn": {
            "en": ["object", "stuff", "item"],
            "fr": ["objet", "truc", "machin"],
            "es": ["objeto", "artículo", "elemento"],
        },
        "sentence": {
            "hanzi": "请把东西向我推。", "pinyin": "qing3 ba3 dong1 xi2 xiang4 wo3 tui1",
            "en": "Please push the thing toward me.",
            "fr": "Pousse la chose vers moi.",
            "es": "Empuja la cosa hacia mí.",
        },
    }, allow_unreviewed=True)
    assert result.mismatched_sentences == 0
    assert len(result.failures) == 1
    assert "(西): xi2, expected xi5" in result.failures[0]


@pytest.mark.parametrize("reading,expect_warning", [
    ("dei3", True),
    ("de5", True),
    ("de2", False),
])
def test_de_in_school_sentence_warns_instead_of_hard_failing(tmp_path, content, reading, expect_warning):
    # Dictionary readings of 得 (dei3, de5, de2) never per-syllable hard-fail in 你得先去学校。
    result = _verify(tmp_path, content, {
        "kind": "word", "item": "学校", "rank": 331,
        "en": ["school"], "fr": ["école"], "es": ["escuela"],
        "syn": {
            "en": ["educational institution", "schoolhouse", "place of learning"],
            "fr": ["établissement scolaire", "lieu d'enseignement", "établissement d'enseignement"],
            "es": ["centro educativo", "colegio", "establecimiento escolar"],
        },
        "sentence": {
            "hanzi": "你得先去学校。",
            "pinyin": f"ni3 {reading} xian1 qu4 xue2 xiao4",
            "en": "You have to go to school first.",
            "fr": "Tu dois d'abord aller à l'école.",
            "es": "Primero tienes que ir a la escuela.",
        },
    }, allow_unreviewed=True)
    pinyin_warnings = [issue for issue in result.warnings if "sentence pinyin" in issue]
    pinyin_failures = [issue for issue in result.failures if "sentence pinyin" in issue]
    assert pinyin_failures == []
    if expect_warning:
        assert len(pinyin_warnings) == 1
        assert f"(得): {reading}, pypinyin expects de2" in pinyin_warnings[0]
        assert result.mismatched_sentences == 1
        assert len(result.failures) == 1
        assert "pinyin mismatches in 1/1 records exceed 5%" in result.failures[0]
    else:
        assert pinyin_warnings == []
        assert result.mismatched_sentences == 0
        assert result.failures == []


def test_de_invalid_reading_still_hard_fails(tmp_path, content):
    result = _verify(tmp_path, content, {
        "kind": "word", "item": "学校", "rank": 331,
        "en": ["school"], "fr": ["école"], "es": ["escuela"],
        "syn": {
            "en": ["educational institution", "schoolhouse", "place of learning"],
            "fr": ["établissement scolaire", "lieu d'enseignement", "établissement d'enseignement"],
            "es": ["centro educativo", "colegio", "establecimiento escolar"],
        },
        "sentence": {
            "hanzi": "你得先去学校。", "pinyin": "ni3 de1 xian1 qu4 xue2 xiao4",
            "en": "You have to go to school first.",
            "fr": "Tu dois d'abord aller à l'école.",
            "es": "Primero tienes que ir a la escuela.",
        },
    }, allow_unreviewed=True)
    assert result.mismatched_sentences == 0
    assert len(result.failures) == 1
    assert "(得): de1, pypinyin expects de2" in result.failures[0]


@pytest.mark.parametrize("item,rank,hanzi,reading,diagnosis", [
    ("我们", 10, "我们背着包。", "wo3 men5 bei1 zhe5 bao1", "(背): bei1, pypinyin expects bei4"),
    ("头发", 1331, "他头发很长。", "ta1 tou2 fa5 hen3 chang2", "(长): chang2, pypinyin expects zhang3"),
    ("回家", 568, "你背我回家。", "ni3 bei1 wo3 hui2 jia1", "(背): bei1, pypinyin expects bei4"),
])
def test_alternate_dictionary_reading_warns_instead_of_hard_failing(
    tmp_path, content, item, rank, hanzi, reading, diagnosis,
):
    # Alternate dictionary readings warn toward the 5% shard limit without per-syllable hard failure.
    result = _verify(tmp_path, content, {
        "kind": "word", "item": item, "rank": rank,
        "en": ["sample meaning"], "fr": ["sens exemple"], "es": ["sentido ejemplo"],
        "syn": {
            "en": ["first sense", "second sense", "third sense"],
            "fr": ["premier sens", "deuxième sens", "troisième sens"],
            "es": ["primer sentido", "segundo sentido", "tercer sentido"],
        },
        "sentence": {
            "hanzi": hanzi, "pinyin": reading,
            "en": "Example.", "fr": "Exemple.", "es": "Ejemplo.",
        },
    }, allow_unreviewed=True)
    pinyin_warnings = [issue for issue in result.warnings if "sentence pinyin" in issue]
    assert len(pinyin_warnings) == 1
    assert diagnosis in pinyin_warnings[0]
    assert result.mismatched_sentences == 1
    assert len(result.failures) == 1
    assert "pinyin mismatches in 1/1 records exceed 5%" in result.failures[0]


def test_invalid_reading_for_polyphone_still_hard_fails(tmp_path, content):
    result = _verify(tmp_path, content, {
        "kind": "word", "item": "头发", "rank": 1331,
        "en": ["hair"], "fr": ["cheveux"], "es": ["pelo"],
        "syn": {
            "en": ["head hair", "locks", "tresses"],
            "fr": ["chevelure", "tignasse", "mèche"],
            "es": ["cabello", "melena", "cabellera"],
        },
        "sentence": {
            "hanzi": "他头发很长。", "pinyin": "ta1 tou2 fa5 hen3 chang1",
            "en": "His hair is very long.", "fr": "Ses cheveux sont très longs.",
            "es": "Su pelo es muy largo.",
        },
    }, allow_unreviewed=True)
    assert result.mismatched_sentences == 0
    assert len(result.failures) == 1
    assert "(长): chang1, pypinyin expects zhang3" in result.failures[0]


@pytest.mark.parametrize("hanzi,reading,diagnosis", [
    ("我喜欢看书。", "wo3 xi3 huan1 kan5 shu1", "kan5, pypinyin expects kan4"),
    ("我喜欢背书。", "wo3 xi3 huan1 bei2 shu1", "bei2, pypinyin expects bei4"),
])
def test_unattested_tone_fails_independently_of_shard_rate(
    tmp_path, content, word, hanzi, reading, diagnosis,
):
    word["sentence"].update(hanzi=hanzi, pinyin=reading)
    result = _verify(tmp_path, content, word)
    assert all("outside allowed vocabulary" in issue for issue in result.warnings)
    assert len(result.failures) == 1
    assert diagnosis in result.failures[0]
    assert result.mismatched_sentences == 0


@pytest.mark.parametrize("hanzi,reading,diagnosis", [
    ("我喜欢那些书。", "wo3 xi3 huan5 nei4 xie1 shu1", "nei4, pypinyin expects na4"),
    ("我喜欢看一看。", "wo3 xi3 huan5 kan4 yi5 kan4", "yi5, pypinyin expects yi1"),
])
def test_contextual_polyphone_and_neutral_tone_warnings_count_toward_limit(
    tmp_path, content, word, hanzi, reading, diagnosis,
):
    word["sentence"].update(hanzi=hanzi, pinyin=reading)
    result = _verify(tmp_path, content, word)
    assert len(result.warnings) == 1
    assert diagnosis in result.warnings[0]
    assert len(result.failures) == 1
    assert "pinyin mismatches in 1/1 records exceed 5%" in result.failures[0]


def test_neutral_repeated_verb_warns_across_ranked_token_boundaries(tmp_path, content):
    # Content database, CC-CEDICT: 味道 [wei4 dao5], "flavor; taste".
    result = _verify(tmp_path, content, {
        "kind": "word", "item": "味道", "rank": 1839,
        "en": ["flavor"], "fr": ["goût"], "es": ["sabor"],
        "syn": {
            "en": ["taste", "flavour", "savor"],
            "fr": ["saveur", "arôme", "parfum"],
            "es": ["gusto", "aroma", "dejo"],
        },
        "sentence": {
            "hanzi": "你试试味道。", "pinyin": "ni3 shi4 shi5 wei4 dao5",
            "en": "Give it a taste.", "fr": "Goûte un peu.", "es": "Pruébalo.",
        },
    }, allow_unreviewed=True)
    assert len(result.warnings) == 1
    assert "shi5, pypinyin expects shi4" in result.warnings[0]
    assert len(result.failures) == 1
    assert "pinyin mismatches in 1/1 records exceed 5%" in result.failures[0]


@pytest.mark.parametrize("records,failures", [(19, 1), (20, 0), (21, 0)])
def test_mismatch_rate_boundary(tmp_path, records, failures):
    result = verify_gloss.Report(tmp_path / "words-0001.jsonl", records=records, mismatched_sentences=1)
    result.check_mismatch_rate()
    assert len(result.failures) == failures


def test_default_cli_fails_incomplete_deck(tmp_path, monkeypatch, capsys):
    monkeypatch.setattr(verify_gloss, "GLOSS_DIR", tmp_path)
    assert verify_gloss.main([]) == 1
    out = capsys.readouterr().out
    assert out.count("records=0 failures=1 warnings=0") == 13


def test_cli_checks_explicit_shard_and_reports_failure(tmp_path, capsys):
    path = _write(tmp_path / "chars-3501.jsonl")
    assert verify_gloss.main([str(path)]) == 1
    out = capsys.readouterr().out
    assert "file has no records" in out
    assert "records=0 failures=301 warnings=0" in out
    assert "chars-0001.jsonl" not in out


def _with_allow_dir(content, allow_dir: Path):
    targets, vocabulary = content
    allowed_cognates, allowed_words = verify_gloss.read_allow_lists(allow_dir)
    return targets, replace(
        vocabulary, allowed_cognates=allowed_cognates, allowed_words=allowed_words,
    )


def test_allow_file_lets_listed_cognate_pass_and_rejects_unlisted(tmp_path, content):
    # Content database, CC-CEDICT: 色 [se4], "color"; 象 [xiang4], "elephant".
    color_record = {
        "kind": "character", "item": "色", "rank": 349,
        "en": ["color"], "fr": ["couleur"], "es": ["color"],
        "syn": {
            "en": ["hue", "shade", "tint"],
            "fr": ["teinte", "nuance", "coloris"],
            "es": ["tono", "matiz", "tonalidad"],
        },
    }
    elephant_record = {
        "kind": "character", "item": "象", "rank": 467,
        "en": ["elephant"], "fr": ["éléphant"], "es": ["elefante"],
        "syn": {
            "en": ["pachyderm", "resemble", "image"],
            "fr": ["pachyderme", "ressembler", "apparence"],
            "es": ["paquidermo", "parecerse", "apariencia"],
        },
    }
    allow_dir = tmp_path / "allow"
    empty_content = _with_allow_dir(content, allow_dir)

    assert any("es copies an English gloss or synonym: 'color'" in issue
               for issue in _verify(tmp_path, empty_content, color_record).failures)
    assert any("fr copies an English gloss or synonym: 'elephant'" in issue
               for issue in _verify(tmp_path, empty_content, elephant_record).failures)

    allow_dir.mkdir()
    (allow_dir / "chars-0001.txt").write_text(
        "# Cognate exemptions\n"
        "\n"
        "es\tcolor\tSpanish cognate for 色\n"
        "fr\téléphant\tFrench cognate for 象\n",
        encoding="utf-8",
    )
    allowed_content = _with_allow_dir(content, allow_dir)

    assert _verify(tmp_path, allowed_content, color_record).failures == []
    assert _verify(tmp_path, allowed_content, elephant_record).failures == []

    # Language-scoped and unlisted cognates still fail.
    wrong_lang = {**color_record, "fr": ["color"]}
    assert any("fr copies an English gloss or synonym: 'color'" in issue
               for issue in _verify(tmp_path, allowed_content, wrong_lang).failures)


def test_allow_file_lets_listed_pinyin_word_pass_and_rejects_unlisted_or_toned(tmp_path, content):
    # Content database, CC-CEDICT: 壮 [zhuang4], "Zhuang ethnic group"; 亨 [heng1], "henry (unit)".
    zhuang_record = {
        "kind": "character", "item": "壮", "rank": 1653,
        "en": ["strong", "Zhuang ethnic group"],
        "fr": ["fort", "ethnie zhuang"],
        "es": ["fuerte", "etnia zhuang"],
        "syn": {
            "en": ["robust", "sturdy", "strengthen"],
            "fr": ["robuste", "vigoureux", "renforcer"],
            "es": ["robusto", "vigoroso", "fortalecer"],
        },
    }
    heng_record = {
        "kind": "character", "item": "亨", "rank": 1891,
        "en": ["prosperous", "henry (inductance unit)"],
        "fr": ["prospère", "henry (unité d’inductance)"],
        "es": ["próspero", "henrio (unidad de inductancia)"],
        "syn": {
            "en": ["thriving", "prospering", "SI unit of inductance"],
            "fr": ["florissant", "en pleine prospérité", "unité d’inductance"],
            "es": ["floreciente", "en plena prosperidad", "unidad de inductancia"],
        },
    }
    allow_dir = tmp_path / "allow"
    empty_content = _with_allow_dir(content, allow_dir)

    zhuang_fail = _verify(tmp_path, empty_content, zhuang_record)
    assert any("fr[2] contains pinyin: 'ethnie zhuang'" in issue for issue in zhuang_fail.failures)
    assert any("es[2] contains pinyin: 'etnia zhuang'" in issue for issue in zhuang_fail.failures)
    heng_fail = _verify(tmp_path, empty_content, heng_record)
    assert any("es[2] contains pinyin: 'henrio (unidad de inductancia)'" in issue
               for issue in heng_fail.failures)

    allow_dir.mkdir()
    (allow_dir / "chars-1501.txt").write_text(
        "# Pinyin-check exemptions\n"
        "fr\tzhuang\tEthnonym for 壮\n"
        "es\thenrio\tSpanish SI unit for 亨\n",
        encoding="utf-8",
    )
    allowed_content = _with_allow_dir(content, allow_dir)

    # Listed language passes while unlisted language (es zhuang) still fails.
    partial = _verify(tmp_path, allowed_content, zhuang_record)
    assert [issue.split("failure: ")[1] for issue in partial.failures] == [
        "es[2] contains pinyin: 'etnia zhuang'",
    ]
    assert _verify(tmp_path, allowed_content, heng_record).failures == []

    # Toned and numbered forms of an allow-listed word still fail.
    for bad_fr in ("ethnie zhuàng", "ethnie zhuang4"):
        bad = {**zhuang_record, "fr": ["fort", bad_fr], "es": ["fuerte"]}
        result = _verify(tmp_path, allowed_content, bad)
        assert [issue.split("failure: ")[1] for issue in result.failures] == [
            f"fr[2] contains pinyin: {bad_fr!r}",
        ]


@pytest.mark.parametrize("bad_line", [
    "fr\téléphant\n",
    "de\tElefant\tunsupported language\n",
    "fr\téléphant\t   \n",
    "fr\t---\tno word tokens\n",
])
def test_malformed_allow_file_raises_value_error(tmp_path, bad_line):
    (tmp_path / "bad.txt").write_text(bad_line, encoding="utf-8")
    with pytest.raises(ValueError, match="expected|invalid allow-list entry"):
        verify_gloss.read_allow_lists(tmp_path)


def test_cli_reads_allow_files_under_gloss_dir(tmp_path, monkeypatch, capsys):
    monkeypatch.setattr(verify_gloss, "GLOSS_DIR", tmp_path)
    path = _write(tmp_path / "chars-0001.jsonl", {
        "kind": "character", "item": "色", "rank": 349,
        "en": ["color"], "fr": ["couleur"], "es": ["color"],
        "syn": {
            "en": ["hue", "shade", "tint"],
            "fr": ["teinte", "nuance", "coloris"],
            "es": ["tono", "matiz", "tonalidad"],
        },
    })
    assert verify_gloss.main([str(path)]) == 1
    assert "es copies an English gloss or synonym: 'color'" in capsys.readouterr().out

    allow_dir = tmp_path / "allow"
    allow_dir.mkdir()
    (allow_dir / "chars-0001.txt").write_text("es\tcolor\tSpanish cognate for 色\n", encoding="utf-8")
    assert verify_gloss.main([str(path)]) == 1
    assert "es copies an English gloss or synonym: 'color'" not in capsys.readouterr().out
