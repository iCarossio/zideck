"""Verify translation shards against the immutable gloss input manifest."""

from __future__ import annotations

import argparse
import csv
import json
import re
import sqlite3
import unicodedata
from collections import defaultdict
from collections.abc import Iterator, Sequence
from contextlib import closing
from dataclasses import dataclass, field
from functools import lru_cache
from itertools import groupby
from pathlib import Path

from pypinyin import Style, pinyin
from pypinyin.contrib.tone_convert import to_tone, to_tone3
from pypinyin.phrases_dict import phrases_dict
from pypinyin.pinyin_dict import pinyin_dict
from pypinyin.seg.simpleseg import seg as segment_pypinyin
from wordfreq import zipf_frequency

from . import cedict, config
from .gloss_inputs import (
    GLOSS_DIR,
    INPUT_COLUMNS,
    INPUTS_DIR,
    MANIFEST_COLUMNS,
    VOCAB_COLUMNS,
    Target,
    open_content,
    read_targets,
    read_word_ranks,
)

LEXICON_DB = config.CONTENT / "lexicon.sqlite"
LANGUAGES = ("en", "fr", "es")
COGNATES = frozenset({
    "animal", "ballet", "bar", "bus", "film", "final", "hotel", "important", "impossible",
    "menu", "metro", "no", "normal", "piano", "possible", "radio", "restaurant", "sport",
    "table", "taxi", "test", "train", "tunnel", "video", "yuan",
})
ALLOW_LANGUAGES = ("fr", "es")
ARTICLES = {
    "en": {"a", "an", "the", "to"},
    "fr": {"l", "le", "la", "les", "un", "une", "des"},
    "es": {"el", "la", "los", "las", "un", "una", "unos", "unas"},
}
TRANSLATED_READINGS = {
    # CFDICT gives « de » for the possessive particle, also rendered « de » in Spanish.
    ("的", "fr"): {"de"},
    ("的", "es"): {"de"},
    # CFDICT gives « yuan » for the Chinese currency unit, also « yuan » in Spanish.
    ("元", "fr"): {"yuan"},
    ("元", "es"): {"yuan"},
}
PREPOSITIONS = {
    "fr": frozenset({"de", "du"}),
    "es": frozenset({"de"}),
}
SAME_SENSE_FULL_TONES = {
    # Taiwan's Concised Mandarin Dictionary attests these tones for the same senses.
    "喜欢": ("xi3", "huan1"),
    "朋友": ("peng2", "you3"),
}
HAN = re.compile(r"[\u3007\u3400-\u4dbf\u4e00-\u9fff\uf900-\ufaff\U00020000-\U0002fa1f\U00030000-\U0003347f]")
WORDS = re.compile(r"[^\W_]+(?:[’'-][^\W_]+)*")
GLOSS_WORDS = re.compile(r"[^\W_\d]+")
PINYIN_WORDS = re.compile(r"[^\W_]+(?::[^\W_]+)*")
TONE_MARKS = frozenset("\N{COMBINING MACRON}\N{COMBINING ACUTE ACCENT}\N{COMBINING CARON}\N{COMBINING GRAVE ACCENT}")
DISTINCT_TONE_MARKS = frozenset("\N{COMBINING MACRON}\N{COMBINING CARON}")
MAX_PINYIN_MISMATCH_PERCENT = 5


@dataclass
class Report:
    path: Path
    records: int = 0
    mismatched_sentences: int = 0
    failures: list[str] = field(default_factory=list)
    warnings: list[str] = field(default_factory=list)

    def fail(self, message: str, line: int | None = None) -> None:
        location = self.path if line is None else f"{self.path}:{line}"
        self.failures.append(f"{location}: failure: {message}")

    def warn(self, message: str, line: int) -> None:
        self.warnings.append(f"{self.path}:{line}: warning: {message}")

    def check_mismatch_rate(self) -> None:
        if self.mismatched_sentences * 100 > self.records * MAX_PINYIN_MISMATCH_PERCENT:
            self.fail(
                f"pinyin mismatches in {self.mismatched_sentences}/{self.records} records "
                f"exceed {MAX_PINYIN_MISMATCH_PERCENT}%"
            )


@dataclass(frozen=True)
class Vocabulary:
    ranks: dict[str, int]
    readings: dict[str, list[cedict.Pinyin]]
    standard_readings: dict[str, cedict.Pinyin]
    cfdict_words: frozenset[str]
    lexicon_words: dict[str, frozenset[str]]
    max_word_length: int
    allowed_cognates: dict[str, frozenset[str]] = field(default_factory=dict)
    allowed_words: dict[str, frozenset[str]] = field(default_factory=dict)


def _untoned(reading: cedict.Pinyin) -> str:
    return "".join(syllable[:-1] for syllable in reading)


def read_allow_lists(
    directory: Path | None = None,
) -> tuple[dict[str, frozenset[str]], dict[str, frozenset[str]]]:
    allow_dir = GLOSS_DIR / "allow" if directory is None else directory
    cognates: dict[str, set[str]] = {lang: set() for lang in ALLOW_LANGUAGES}
    words: dict[str, set[str]] = {lang: set() for lang in ALLOW_LANGUAGES}
    if allow_dir.exists():
        for path in sorted(allow_dir.glob("*.txt")):
            with path.open(encoding="utf-8") as file:
                for line_num, raw_line in enumerate(file, 1):
                    line = raw_line.rstrip("\r\n")
                    if not line.strip() or line.lstrip().startswith("#"):
                        continue
                    parts = line.split("\t")
                    if len(parts) != 3:
                        raise ValueError(f"{path}:{line_num}: expected '<lang>\\t<word>\\t<reason>'")
                    lang, word, reason = (part.strip() for part in parts)
                    if lang not in cognates or not word or not reason or not (key := _normalise(word, lang)):
                        raise ValueError(f"{path}:{line_num}: invalid allow-list entry")
                    cognates[lang].add(key)
                    words[lang].add(unicodedata.normalize("NFC", word.casefold()))
    return (
        {lang: frozenset(entries) for lang, entries in cognates.items()},
        {lang: frozenset(entries) for lang, entries in words.items()},
    )


def read_lexicon_words(path: Path = LEXICON_DB) -> dict[str, frozenset[str]]:
    words: dict[str, set[str]] = {"fr": set(), "es": set()}
    with closing(open_content(path)) as db:
        for lang, text in db.execute("SELECT lang, text FROM lemma WHERE lang IN ('fr', 'es')"):
            words[lang].update(
                unicodedata.normalize("NFC", part.casefold()) for part in text.split()
            )
    return {lang: frozenset(entries) for lang, entries in words.items()}


def read_vocabulary(
    db: sqlite3.Connection, cfdict_words: frozenset[str],
    lexicon_db: Path = LEXICON_DB, allow_dir: Path | None = None,
) -> Vocabulary:
    ranks = read_word_ranks(db)
    readings = defaultdict(list)
    standard_readings = {}
    for item, numbered, variety in db.execute(
        """
        SELECT COALESCE(c.char, w.word), p.pinyin, p.variety FROM pronunciation p
        LEFT JOIN character c ON p.item_kind = 'character' AND p.item_id = c.id
        LEFT JOIN word w ON p.item_kind = 'word' AND p.item_id = w.id
        WHERE p.variety IN ('standard', 'full_tone') AND (c.id IS NOT NULL OR w.rank <= ?)
        ORDER BY p.position
        """,
        (max(ranks.values(), default=0),),
    ):
        if len(syllables := cedict.numbered_pinyin(numbered)) == len(item):
            readings[item].append(syllables)
            if variety == "standard":
                standard_readings.setdefault(item, syllables)
    lexicon_words = read_lexicon_words(lexicon_db)
    allowed_cognates, allowed_words = read_allow_lists(allow_dir)
    return Vocabulary(
        ranks, dict(readings), standard_readings, cfdict_words, lexicon_words,
        max(map(len, ranks), default=1), allowed_cognates, allowed_words,
    )


def load_manifest(
    path: Path, targets: set[Target],
) -> tuple[dict[str, dict[str, Target]], frozenset[str]]:
    shards: dict[str, dict[str, Target]] = defaultdict(dict)
    seen = set()
    with path.open(encoding="utf-8", newline="") as file:
        reader = csv.reader(file, delimiter="\t", quoting=csv.QUOTE_NONE, strict=True)
        if tuple(next(reader, ())) != MANIFEST_COLUMNS:
            raise ValueError(f"{path}: invalid manifest header")
        for line_num, row in enumerate(reader, 2):
            if len(row) != 4 or not row[2].isascii() or not row[2].isdigit():
                raise ValueError(f"{path}:{line_num}: invalid manifest row")
            kind, item, rank, filename = row
            target = Target(kind, item, int(rank))
            if target not in targets or target in seen or filename != f"{target.shard}.tsv":
                raise ValueError(f"{path}:{line_num}: unexpected, duplicated or misassigned target {row!r}")
            seen.add(target)
            shards[target.shard][item] = target
    if missing := targets - seen:
        raise ValueError(f"{path}: manifest is missing {len(missing)} database targets")
    cfdict_words: set[str] = set()
    for shard, expected in shards.items():
        cfdict_words.update(_check_input_shard(path.with_name(f"{shard}.tsv"), expected))
    return dict(shards), frozenset(cfdict_words)


def _check_input_shard(path: Path, expected: dict[str, Target]) -> set[str]:
    columns = INPUT_COLUMNS + VOCAB_COLUMNS if path.stem.startswith("words-") else INPUT_COLUMNS
    french_column = columns.index("fr")
    cfdict_words: set[str] = set()
    with path.open(encoding="utf-8", newline="") as file:
        reader = csv.reader(file, delimiter="\t", quoting=csv.QUOTE_NONE, strict=True)
        if tuple(next(reader, ())) != columns:
            raise ValueError(f"{path}: invalid input shard header")
        for line_num, target in enumerate(expected.values(), 2):
            row = next(reader, ())
            if len(row) != len(columns) or row[:2] != [str(target.rank), target.item]:
                raise ValueError(f"{path}:{line_num}: expected {target.item!r} at rank {target.rank}")
            french = json.loads(row[french_column])
            if not isinstance(french, list) or not all(isinstance(gloss, str) for gloss in french):
                raise ValueError(f"{path}:{line_num}: invalid French reference glosses")
            for gloss in french:
                cfdict_words.update(GLOSS_WORDS.findall(unicodedata.normalize("NFC", gloss.casefold())))
        if next(reader, None) is not None:
            raise ValueError(f"{path}: input shard has rows beyond the manifest")
    return cfdict_words


def _nonempty(value: object) -> bool:
    return isinstance(value, str) and bool(value.strip())


def _fold(text: str) -> str:
    return "".join(char for char in unicodedata.normalize("NFKD", text.casefold())
                   if not unicodedata.combining(char))


def _normalise(text: str, language: str) -> str:
    tokens = re.findall(r"[^\W_]+", _fold(text))
    if len(tokens) > 1 and tokens[0] in ARTICLES[language]:
        tokens = tokens[1:]
    return " ".join(tokens)


@lru_cache(maxsize=1)
def _pinyin_bases() -> frozenset[str]:
    return frozenset(
        numbered[:-1]
        for readings in pinyin_dict.values()
        for reading in readings.split(",")
        if (numbered := to_tone3(reading, neutral_tone_with_five=True))
        and cedict.SYLLABLE_RE.fullmatch(numbered)
    )


def _is_pinyin_run(token: str) -> bool:
    bases = _pinyin_bases()
    ends = {0}
    for start in range(len(token)):
        if start in ends:
            ends.update(end for end in range(start + 1, min(start + 6, len(token)) + 1)
                        if token[start:end] in bases)
    return len(token) in ends


def _is_language_word(token: str, language: str, vocabulary: Vocabulary) -> bool:
    return (
        zipf_frequency(token, language) > 0
        or (language == "fr" and token in vocabulary.cfdict_words)
        or token in vocabulary.lexicon_words.get(language, ())
        or token in vocabulary.allowed_words.get(language, ())
    )


def _is_preposition(
    text: str, matches: list[re.Match[str]], index: int, language: str, vocabulary: Vocabulary,
) -> bool:
    if matches[index][0] not in PREPOSITIONS[language]:
        return False
    if index == 0:
        if text[:matches[0].start()].strip():
            return False
    elif not text[matches[index - 1].end():matches[index].start()].isspace():
        return False
    if index + 1 >= len(matches) or not text[matches[index].end():matches[index + 1].start()].isspace():
        return False
    return _is_language_word(matches[index + 1][0], language, vocabulary)


def _contains_pinyin(text: str, language: str, item: str, vocabulary: Vocabulary) -> bool:
    text = unicodedata.normalize("NFC", text.casefold())
    matches = list(PINYIN_WORDS.finditer(text))
    tokens = [match[0] for match in matches]
    spellings = [token.replace("ü", "v").replace("u:", "v") for token in tokens]
    allowed_words = vocabulary.allowed_words.get(language, ())
    translated_readings = TRANSLATED_READINGS.get((item, language), ())
    readings = vocabulary.readings.get(item, ())
    untoned_targets = {_untoned(reading) for reading in readings} - set(translated_readings)
    toned_targets = {
        "".join(unicodedata.normalize("NFC", to_tone(syllable).casefold()) for syllable in reading)
        for reading in readings
    } - set(translated_readings)
    max_length = max(
        (*(len(target) for target in untoned_targets), *(len(target) for target in toned_targets)),
        default=0,
    )
    for start in range(len(matches)):
        raw_run = ""
        untoned_run = ""
        for end in range(start, len(matches)):
            raw_run += tokens[end]
            untoned_run += spellings[end]
            if len(raw_run) > max_length and len(untoned_run) > max_length:
                break
            if raw_run in toned_targets or untoned_run in untoned_targets:
                if end == start and (
                    tokens[start] in allowed_words
                    or _is_preposition(text, matches, start, language, vocabulary)
                ):
                    continue
                return True

    for token in tokens:
        decomposed = unicodedata.normalize("NFD", token)
        # Strip pinyin tone marks while preserving letters such as Spanish ñ.
        bare = unicodedata.normalize("NFC", "".join(char for char in decomposed if char not in TONE_MARKS))
        bare = bare.replace("ü", "v").replace("u:", "v")
        syllables = cedict.numbered_pinyin(bare.replace("0", "5"))
        if syllables and all(syllable[:-1] in _pinyin_bases() for syllable in syllables):
            return True

        if not _is_pinyin_run(bare):
            continue
        if DISTINCT_TONE_MARKS.intersection(decomposed):
            return True
        if not _is_language_word(token, language, vocabulary):
            return True
    return False


def _check_glosses(record: dict, vocabulary: Vocabulary, report: Report, line: int) -> None:
    synonyms = record.get("syn")
    if not isinstance(synonyms, dict):
        report.fail("syn must be an object with en, fr and es lists", line)
        synonyms = {}

    normalised = {lang: set() for lang in LANGUAGES}
    for lang in LANGUAGES:
        for field_name, values, is_synonym in (
            (lang, record.get(lang), False),
            (f"syn.{lang}", synonyms.get(lang), True),
        ):
            if not isinstance(values, list) or not values:
                report.fail(f"{field_name} must be a non-empty list", line)
                continue
            if is_synonym and not 3 <= len(values) <= 8:
                report.fail(f"{field_name} must contain 3 to 8 synonyms", line)
            if not is_synonym and isinstance(values[0], str) and len(WORDS.findall(values[0])) > 4:
                report.fail(f"{field_name} primary gloss exceeds 4 words", line)

            seen = set()
            for index, value in enumerate(values, 1):
                label = f"{field_name}[{index}]"
                if not _nonempty(value) or not (key := _normalise(value, lang)):
                    report.fail(f"{label} must be a non-empty gloss", line)
                    continue
                if len(value) > 40:
                    report.fail(f"{label} exceeds 40 characters", line)
                if is_synonym and key in seen:
                    report.fail(f"{label} duplicates a normalised synonym: {value!r}", line)
                seen.add(key)
                if lang != "en":
                    if HAN.search(value):
                        report.fail(f"{label} contains Han characters: {value!r}", line)
                    if _contains_pinyin(value, lang, record["item"], vocabulary):
                        report.fail(f"{label} contains pinyin: {value!r}", line)
            normalised[lang].update(seen)

    for lang in ALLOW_LANGUAGES:
        cognates = COGNATES | vocabulary.allowed_cognates.get(lang, frozenset())
        for copied in sorted((normalised[lang] & normalised["en"]) - cognates):
            report.fail(f"{lang} copies an English gloss or synonym: {copied!r}", line)


def _check_review(record: dict, report: Report, line: int, allow_unreviewed: bool) -> None:
    if allow_unreviewed and "sentence_review" not in record:
        return
    review = record.get("sentence_review")
    if (not isinstance(review, dict) or type(review.get("natural")) is not bool
            or not _nonempty(review.get("by")) or not isinstance(review.get("note"), str)):
        report.fail("sentence_review requires a boolean natural, a reviewer in by, and a string note", line)
    elif not review["natural"]:
        report.fail("sentence_review marks the sentence as unnatural", line)


def _sandhi_forms(run: str, index: int, following_tone: str) -> tuple[str, ...]:
    char = run[index]
    if char == "不" and following_tone == "4":
        return ("bu4", "bu2")
    if char == "一" and (index == 0 or run[index - 1] != "第"):
        if following_tone == "4":
            return ("yi1", "yi2")
        if following_tone in ("1", "2", "3"):
            return ("yi1", "yi4")
    return ()


def _check_pinyin_run(
    tokens: list[str], actual: cedict.Pinyin, vocabulary: Vocabulary, report: Report, line: int, offset: int,
) -> bool:
    run = "".join(tokens)
    phrases = segment_pypinyin(run)
    options = pinyin(phrases, style=Style.TONE3, heteronym=True, neutral_tone_with_five=True)
    if len(options) != len(run):
        report.fail("pypinyin could not align the sentence to its Han characters", line)
        return False

    # Keep phrase boundaries so a larger attested phrase can disambiguate a ranked token.
    phrase_spans = []
    end = 0
    for phrase in phrases:
        start, end = end, end + len(phrase)
        span = (start, end) if len(phrase) > 1 and phrase in phrases_dict else None
        phrase_spans.extend([span] * len(phrase))

    pypinyin_references = [syllables[0] for syllables in options]
    references = pypinyin_references.copy()
    full_tones = {}
    end = 0
    for token in tokens:
        start, end = end, end + len(token)
        if any(span and (span[0] < start or span[1] > end) for span in phrase_spans[start:end]):
            continue
        if len(token) > 1 and (standard := vocabulary.standard_readings.get(token)):
            references[start:end] = standard
            full = SAME_SENSE_FULL_TONES.get(token)
            if token[-1] == token[-2] and standard[-1] == standard[-2][:-1] + "5":
                full = (*standard[:-1], standard[-2])
            if full and full in vocabulary.readings.get(token, ()):
                full_tones[start] = full

    sandhi = []
    for index, tone in enumerate([syllable[-1] for syllable in actual[1:]] + [""]):
        if tone == "5":
            tone = references[index + 1][-1]
            if tone == "5":
                tone = pypinyin_references[index + 1][-1]
        sandhi.append(_sandhi_forms(run, index, tone))

    def matches(given: str, reference: str, index: int) -> bool:
        return given == reference or (given in sandhi[index] and reference in sandhi[index])

    mismatched = False
    end = 0
    for token_number, token in enumerate(tokens):
        start, end = end, end + len(token)
        if (full := full_tones.get(start)) and all(
            matches(actual[index], syllable, index) for index, syllable in enumerate(full, start)
        ):
            continue
        for index in range(start, end):
            given, reference = actual[index], references[index]
            if matches(given, reference, index):
                continue
            char = run[index]
            pypinyin_agrees = reference == pypinyin_references[index]
            expected = "pypinyin expects" if pypinyin_agrees else "expected"
            detail = f"sentence pinyin at {offset + index + 1} ({char}): {given}, {expected} {reference}"
            neutral = given == reference[:-1] + "5"
            repeated = (index > 0 and run[index - 1] == char
                        and (index > start or (len(token) == 1 and len(tokens[token_number - 1]) == 1)))
            between_repeats = (0 < index < len(run) - 1 and run[index - 1] == run[index + 1]
                               and char in "一不")
            dictionary_reading = (
                any(reading[index - start] == given for reading in vocabulary.readings.get(token, ()))
                or (given,) in vocabulary.readings.get(char, ())
                or given in options[index]
            )
            if dictionary_reading or (neutral and (repeated or between_repeats)):
                report.warn(detail, line)
                mismatched = True
            else:
                report.fail(detail, line)
    return mismatched


def _check_pinyin(
    sentence: dict, token_runs: list[list[str]], vocabulary: Vocabulary, report: Report, line: int,
) -> None:
    value = sentence.get("pinyin")
    actual = cedict.numbered_pinyin(value) if _nonempty(value) else ()
    lengths = [sum(map(len, tokens)) for tokens in token_runs]
    if len(actual) != sum(lengths) or not actual:
        report.fail("sentence.pinyin must have one numbered syllable per Han character", line)
        return

    mismatched = False
    offset = 0
    for tokens, length in zip(token_runs, lengths, strict=True):
        mismatched |= _check_pinyin_run(tokens, actual[offset:offset + length], vocabulary, report, line, offset)
        offset += length
    report.mismatched_sentences += mismatched


def _segment(run: str, vocabulary: Vocabulary) -> Iterator[str]:
    offset = 0
    while offset < len(run):
        for end in range(min(len(run), offset + vocabulary.max_word_length), offset + 1, -1):
            if run[offset:end] in vocabulary.ranks:
                break
        else:
            end = offset + 1
        yield run[offset:end]
        offset = end


def _check_sentence(
    record: dict, target: Target, vocabulary: Vocabulary, report: Report, line: int, allow_unreviewed: bool,
) -> None:
    _check_review(record, report, line, allow_unreviewed)
    sentence = record.get("sentence")
    if not isinstance(sentence, dict):
        report.fail("sentence must be an object with hanzi, pinyin, en, fr and es", line)
        return
    for lang in LANGUAGES:
        if not _nonempty(sentence.get(lang)):
            report.fail(f"sentence.{lang} must be a non-empty translation", line)

    hanzi = sentence.get("hanzi")
    if not _nonempty(hanzi):
        report.fail("sentence.hanzi must be a non-empty sentence", line)
        return
    if any(not (HAN.fullmatch(char) or char.isspace() or unicodedata.category(char).startswith("P"))
           for char in hanzi):
        report.fail("sentence.hanzi contains text other than Han, punctuation or whitespace", line)
    unspaced = "".join(hanzi.split())
    runs = ["".join(run) for is_han, run in groupby(unspaced, lambda char: bool(HAN.fullmatch(char))) if is_han]
    if not 1 <= sum(map(len, runs)) <= 10:
        report.fail("sentence.hanzi must contain 1 to 10 Han characters", line)

    token_runs = [list(_segment(run, vocabulary)) for run in runs]
    tokens = [token for parts in token_runs for token in parts]
    if target.item not in tokens:
        report.fail(f"sentence is missing target {target.item!r} as a whole token", line)
    for token in dict.fromkeys(tokens):
        rank = vocabulary.ranks.get(token)
        if rank is None:
            report.fail(f"sentence token {token!r} is outside the top 8,000 words", line)
        elif token != target.item and rank > target.allowed_through_rank:
            report.warn(f"sentence token {token!r} (rank {rank}) is outside allowed vocabulary", line)
    _check_pinyin(sentence, token_runs, vocabulary, report, line)


def _json_object(pairs: list[tuple]) -> dict:
    result = {}
    for key, value in pairs:
        if key in result:
            raise ValueError(f"duplicate JSON key {key!r}")
        result[key] = value
    return result


def _invalid_constant(value: str) -> None:
    raise ValueError(f"invalid JSON constant {value}")


def verify_files(
    paths: Sequence[Path], shards: dict[str, dict[str, Target]], vocabulary: Vocabulary,
    *, allow_unreviewed: bool = False,
) -> list[Report]:
    reports = []
    observed: dict[tuple[str, str], tuple[Path, int]] = {}
    for path in paths:
        report = Report(path)
        reports.append(report)
        expected = shards.get(path.stem)
        if expected is None or path.suffix != ".jsonl":
            report.fail("file has no corresponding input shard")
            expected = {}
        present = set()
        try:
            with path.open("rb") as file:
                for line, raw in enumerate(file, 1):
                    try:
                        record = json.loads(raw.decode("utf-8"), object_pairs_hook=_json_object,
                                            parse_constant=_invalid_constant)
                    except (ValueError, RecursionError) as error:
                        report.fail(f"invalid JSON: {error}", line)
                        continue
                    if not isinstance(record, dict):
                        report.fail("record must be a JSON object", line)
                        continue
                    report.records += 1
                    kind, item, rank = (record.get(key) for key in ("kind", "item", "rank"))
                    if kind not in ("character", "word") or not _nonempty(item) or type(rank) is not int:
                        report.fail("record requires a valid kind, a non-empty item and an integer rank", line)
                        continue

                    key = (kind, item)
                    if first := observed.get(key):
                        report.fail(f"duplicate {kind} {item!r}, first seen at {first[0]}:{first[1]}", line)
                    else:
                        observed[key] = (path, line)
                    target = expected.get(item)
                    if target is None or kind != target.kind:
                        report.fail(f"unexpected {kind} {item!r} for this input shard", line)
                    else:
                        present.add(item)
                        if rank != target.rank:
                            report.fail(f"{item!r}: rank {rank} does not match input rank {target.rank}", line)
                    _check_glosses(record, vocabulary, report, line)
                    if kind == "word":
                        _check_sentence(record, target or Target(kind, item, rank), vocabulary,
                                        report, line, allow_unreviewed)
                    elif "sentence" in record or "sentence_review" in record:
                        report.fail("character records cannot have sentence or sentence_review", line)
        except OSError as error:
            report.fail(str(error))
            continue
        for item, target in expected.items():
            if item not in present:
                report.fail(f"missing {target.kind} {item!r} at rank {target.rank}")
        if not report.records:
            report.fail("file has no records")
        report.check_mismatch_rate()
    return reports


def main(argv: Sequence[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("files", nargs="*", type=Path)
    parser.add_argument("--allow-unreviewed", action="store_true", help="Allow a missing sentence review.")
    args = parser.parse_args(argv)
    try:
        with closing(open_content(config.CONTENT_DB)) as db:
            targets = set(read_targets(db))
            if not targets:
                raise ValueError("content database has no translation targets")
            shards, cfdict_words = load_manifest(INPUTS_DIR / "MANIFEST.tsv", targets)
            vocabulary = read_vocabulary(db, cfdict_words)
    except (OSError, sqlite3.Error, ValueError, csv.Error) as error:
        print(f"failure: {error}")
        return 1

    paths = args.files or sorted(set(GLOSS_DIR.rglob("*.jsonl")) | {
        GLOSS_DIR / f"{shard}.jsonl" for shard in shards
    })
    reports = verify_files(paths, shards, vocabulary, allow_unreviewed=args.allow_unreviewed)
    for report in reports:
        for message in (*report.failures, *report.warnings):
            print(message)
        print(f"{report.path}: records={report.records} failures={len(report.failures)} warnings={len(report.warnings)}")
    return int(any(report.failures for report in reports))


if __name__ == "__main__":
    raise SystemExit(main())
