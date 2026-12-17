"""Standard readings, English glosses, and ranked example words."""

from __future__ import annotations

import argparse
import re
import sys
import zipfile
from collections.abc import Iterable, Mapping, Sequence
from dataclasses import dataclass
from pathlib import Path

from pypinyin import Style, lazy_pinyin, pinyin
from pypinyin.contrib.tone_convert import to_tone3

from . import cedict, config, rank, sources
from .cedict import Entry, Pinyin, Reference, marks

Dictionary = Mapping[str, Sequence[Entry]]
GLOSS_LIMIT = 6
EXAMPLE_LIMIT = 3
# These everyday senses have distinct, less common full-tone dictionary entries.
EVERYDAY_WORD_READINGS: dict[str, Pinyin] = {
    "多少": ("duo1", "shao5"),
    "告诉": ("gao4", "su5"),
    "故事": ("gu4", "shi5"),
    "妻子": ("qi1", "zi5"),
    "说法": ("shuo1", "fa5"),
    "好处": ("hao3", "chu5"),
}
ABBREVIATION_KIND = r"abbr\. (?:for|of|to)"
CROSS_REFERENCE_KIND = (
    r"erhua variant of|variant of|see(?: also)?|used for|erhua form of|dialectal equivalent of|"
    + ABBREVIATION_KIND
)
LEADING_REFERENCE_KIND = r"(?:[\w-]+ )+variant of|" + CROSS_REFERENCE_KIND
REFERENCE_KIND = (
    LEADING_REFERENCE_KIND + r"|used in|short for|same as|equivalent to(?: either)?"
    r"|also written|contracted form of"
)
REFERENCE_GLOSS_RE = re.compile(
    rf"^(?:\([^)]+\)\s*)*(?P<kind>{REFERENCE_KIND})\s+{cedict.REFERENCE_RE}",
    re.IGNORECASE,
)
REFERENCE_JOINER = r"(?:\s*[,;]\s*(?:(?:and|or)\s+)?|\s+(?:and|or)\s+|\s*\+\s*)"
REFERENCE_LIST_ITEM_RE = re.compile(
    rf"{REFERENCE_JOINER}(?:(?P<kind>{LEADING_REFERENCE_KIND})\s+)?{cedict.REFERENCE_RE}",
    re.IGNORECASE,
)
CLASSIFIER_RE = re.compile(r"^CL:.*|\s*\(\s*CL:[^()]*\)")
PARENTHETICAL_PRONUNCIATION_RE = re.compile(
    r"\s*\((?:Taiwan|also) pr\.\s*\[[^\]]+\][^()]*\)",
    re.IGNORECASE,
)
ERRONEOUS_SENSE_RE = re.compile(r"\berroneous variant of\b", re.IGNORECASE)
HAN = r"\u3400-\u9fff\U00020000-\U000323af"
# References can name mixed-script words, quoted phrases, or constructions with an ellipsis.
HEADWORD_JOINERS = "·・，、－…"
HEADWORD = rf"[~∼]?(?=[\w{HEADWORD_JOINERS}]*[{HAN}])\w+(?:[{HEADWORD_JOINERS}]+\w+)*…*"
REFERENCE_HEADWORD = rf"{HEADWORD}(?:\|{HEADWORD})?(?:\s*\[[^\[\]]+\])?"
ENGLISH_LABEL_TEXT = r"[a-z0-9 .&'’\"-]"
ENGLISH_REFERENCE_LABEL = (
    rf"[a-z0-9]{ENGLISH_LABEL_TEXT}*(?:\({ENGLISH_LABEL_TEXT}+\){ENGLISH_LABEL_TEXT}*)*"
)
LABEL_BEFORE_HEADWORD = rf"{ENGLISH_REFERENCE_LABEL},?\s+"
LABELED_TARGET = rf"(?:{LABEL_BEFORE_HEADWORD})?{REFERENCE_HEADWORD}"
LABELED_ABBREVIATION_RE = re.compile(
    rf"\b{ABBREVIATION_KIND}\s+(?P<label>{ENGLISH_REFERENCE_LABEL}),?\s+"
    rf"(?P<headword>{REFERENCE_HEADWORD})(?P<rest>(?:{REFERENCE_JOINER}{LABELED_TARGET})*)",
    re.IGNORECASE,
)
LABELED_TARGET_RE = re.compile(
    rf"(?P<joiner>{REFERENCE_JOINER})"
    rf"(?:(?P<label>{ENGLISH_REFERENCE_LABEL}),?\s+)?{REFERENCE_HEADWORD}",
    re.IGNORECASE,
)
PAIRED_HEADWORD_RE = re.compile(rf"(?:{HEADWORD})?\|(?P<simplified>{HEADWORD})", re.IGNORECASE)
BRACKETED_PINYIN_RE = re.compile(
    rf"(?P<headword>{HEADWORD})?[ \t]*"
    r"\[(?P<pinyin>\s*(?:[^\W\d_]+\s+)*[a-züê]+(?:\s*:\s*[a-züê]*)?"
    r"[1-5][a-züê:1-5\s,·.'’\-]*)\]",
    re.IGNORECASE,
)
UNNUMBERED_PINYIN_RE = re.compile(rf"(?P<headword>{HEADWORD})\[[a-züê]+\]", re.IGNORECASE)
REFERENCE_WITH_KIND = (
    rf"(?:{ABBREVIATION_KIND}\s+{LABEL_BEFORE_HEADWORD}|"
    rf"(?:{LEADING_REFERENCE_KIND})\s+){REFERENCE_HEADWORD}"
)
PARENTHETICAL_REFERENCE_RE = re.compile(
    rf"\(\s*(?:esp\. as )?(?P<reference>{REFERENCE_WITH_KIND}"
    rf"(?:{REFERENCE_JOINER}(?:{REFERENCE_WITH_KIND}|{REFERENCE_HEADWORD}))*)"
    r"(?:(?P<closed>\s*\))|\s*[,;:]?\s*)",
    re.IGNORECASE,
)
INLINE_REFERENCE_RE = re.compile(
    rf"(?:\s*[,;]\s*)?\b(?:{CROSS_REFERENCE_KIND})\s+{REFERENCE_HEADWORD}",
    re.IGNORECASE,
)
CALENDAR_NAME_RE = re.compile(
    r"^(?:(?:Mon|Tues|Wednes|Thurs|Fri|Satur|Sun)day|January|February|March|April|May|June|"
    r"July|August|September|October|November|December)\s*(?=$|[,;(])"
)
HOLIDAY_GLOSS_RE = re.compile(r"\b(?:[Ff]estival|[Hh]oliday|Day)\s*(?=$|[,;(]|(?:of|on|that)\b)")
DIALECT_GLOSS_RE = re.compile(r"^\(dialect\)\s*", re.IGNORECASE)


@dataclass(frozen=True)
class WordReading:
    item: str
    pinyin: Pinyin
    glosses: tuple[str, ...]
    pinyin_source: str


@dataclass(frozen=True)
class CharacterReading:
    readings: Pinyin
    glosses: tuple[str, ...]
    example_words: tuple[WordReading, ...]


@dataclass(frozen=True)
class DeckReadings:
    characters: dict[str, CharacterReading]
    words: dict[str, WordReading]
    word_length_mismatches: dict[str, tuple[str, ...]]
    unihan_fallbacks: tuple[str, ...]


class ReadingsError(ValueError):
    """The incomplete deck remains available for writing the exception report."""

    def __init__(self, deck: DeckReadings, errors: Sequence[str]) -> None:
        super().__init__("\n".join(errors))
        self.deck = deck


def load_unihan_mandarin(path: Path | None = None) -> dict[str, str]:
    """Load mainland kMandarin readings from a Unihan archive or text extract."""
    path = sources.fetch("unihan") if path is None else path
    if zipfile.is_zipfile(path):
        with zipfile.ZipFile(path) as archive:
            text = archive.read(rank.UNIHAN_READINGS_MEMBER).decode("utf-8")
    else:
        text = path.read_text(encoding="utf-8")

    readings: dict[str, str] = {}
    for line in text.splitlines():
        if line.startswith("U+"):
            codepoint, field, value = line.split("\t")
            if field == "kMandarin":
                # When Unihan gives two values, the mainland reading comes first.
                readings[chr(int(codepoint[2:], 16))] = to_tone3(
                    value.split()[0], neutral_tone_with_five=True, v_to_u=False
                )
    return readings


def character_readings(entries: Sequence[Entry], preferred: str = "") -> Pinyin:
    """Order distinct single-syllable CC-CEDICT readings, preferring kMandarin."""
    standard = [entry for entry in entries if len(entry.pinyin) == 1]
    common = [entry for entry in standard if not entry.surname_only]
    readings = tuple(dict.fromkeys(
        pinyin[0] for entry in common or standard
        for pinyin in (entry.pinyin, *entry.also_pr) if len(pinyin) == 1
    ))
    if preferred in readings:
        return (preferred, *(reading for reading in readings if reading != preferred))
    if readings:
        return readings
    return (preferred,) if preferred else ()


def _reference_targets(
    gloss: str, match: re.Match[str]
) -> tuple[int, tuple[tuple[str, Reference], ...]]:
    kind = match["kind"].lower()
    targets = [(kind, cedict.reference(match))]
    end = match.end()
    while match := REFERENCE_LIST_ITEM_RE.match(gloss, end):
        if match["kind"]:
            kind = match["kind"].lower()
        targets.append((kind, cedict.reference(match)))
        end = match.end()
    return end, tuple(targets)


def _abbreviation_english(match: re.Match[str]) -> str:
    english = match["label"].strip()
    # A label ending in a preposition describes how the abbreviation is used.
    if english.lower().endswith((" in", " with")):
        return f"short for {english} {match['headword']}{match['rest']}"
    return english + "".join(
        target["joiner"] + target["label"].strip()
        for target in LABELED_TARGET_RE.finditer(match["rest"]) if target["label"]
    )


def _clean_english(gloss: str) -> str:
    gloss = LABELED_ABBREVIATION_RE.sub(_abbreviation_english, gloss)
    gloss, removed = INLINE_REFERENCE_RE.subn(" ", gloss)
    if removed:
        gloss = gloss.strip(" ,;:")
    # Keep the Chinese examples in usage notes in simplified script.
    gloss = PAIRED_HEADWORD_RE.sub(r"\g<simplified>", gloss)
    gloss = BRACKETED_PINYIN_RE.sub(
        lambda match: match["headword"] or " " + (marks(match["pinyin"]) or match["pinyin"]),
        gloss,
    )
    return " ".join(UNNUMBERED_PINYIN_RE.sub(r"\g<headword>", gloss).split())


def _gloss_parts(gloss: str) -> tuple[str, tuple[tuple[str, Reference], ...]]:
    if ERRONEOUS_SENSE_RE.search(gloss):
        return "", ()
    gloss = PARENTHETICAL_PRONUNCIATION_RE.sub("", CLASSIFIER_RE.sub("", gloss)).strip()
    if cedict.PRONUNCIATION_GLOSS_RE.match(gloss):
        return "", ()

    # Keep an English note that shares parentheses with the reference.
    english, removed = PARENTHETICAL_REFERENCE_RE.subn(
        lambda match: " " if match["closed"] else " (", gloss
    )
    english = english.strip()
    if removed:
        english = re.sub(r"\s+([,;:)])", r"\1", english).strip(" ,;:")
    if match := REFERENCE_GLOSS_RE.match(english):
        end, targets = _reference_targets(english, match)
        # A comma or colon after the last reference can introduce an English definition.
        tail = english[end:].strip()
        return _clean_english(tail[1:]) if tail.startswith((",", ":")) else "", targets

    if cleaned := _clean_english(english):
        return cleaned, ()
    return "", tuple(
        target for group in PARENTHETICAL_REFERENCE_RE.finditer(gloss)
        if (match := REFERENCE_GLOSS_RE.match(group["reference"]))
        for target in _reference_targets(group["reference"], match)[1]
    )


def _calendar_entry(entry: Entry) -> bool:
    if entry.raw_pinyin.islower():
        return False
    return any(
        CALENDAR_NAME_RE.match(gloss) or HOLIDAY_GLOSS_RE.search(gloss.split(",", 1)[0])
        for gloss in entry.glosses if not DIALECT_GLOSS_RE.match(gloss)
    )


def english_glosses(
    item: str,
    entries: Sequence[Entry],
    dictionary: Dictionary,
    visited: frozenset[Reference] = frozenset(),
) -> tuple[str, ...]:
    """Return English definitions from the selected entries and their references."""
    has_calendar_sense = any(_calendar_entry(entry) for entry in entries)
    parts = [
        _gloss_parts(gloss) for entry in entries for gloss in entry.glosses
        if not (has_calendar_sense and DIALECT_GLOSS_RE.match(gloss))
    ]
    glosses = tuple(dict.fromkeys(clean for clean, _ in parts if clean))
    if glosses:
        return glosses[:GLOSS_LIMIT]

    resolved: dict[str, None] = {}
    for kind, target in (reference for _, targets in parts for reference in targets):
        if kind == "see also" or target in visited:
            continue
        target_entries = [
            candidate for candidate in dictionary.get(target.item, ())
            if not target.pinyin or target.pinyin in (candidate.pinyin, *candidate.also_pr)
        ]
        target_glosses = english_glosses(
            target.item, target_entries, dictionary, visited | {target}
        )
        if target_glosses and (kind == "used in" or (
            kind == "see" and len(item) == 1 and len(target.item) > 1
            and item in target.item
        )):
            target_glosses = (f"used in {target.item} ({target_glosses[0]})",)
        resolved.update(dict.fromkeys(target_glosses))
        if len(resolved) >= GLOSS_LIMIT:
            return tuple(resolved)[:GLOSS_LIMIT]
    return tuple(resolved)


def _pypinyin_word(word: str) -> Pinyin:
    syllables = lazy_pinyin(word, style=Style.TONE3, neutral_tone_with_five=True)
    return cedict.numbered_pinyin(" ".join(syllables))


def _default_word_entry(word: str, entries: Sequence[Entry]) -> Entry:
    first = entries[0]
    if len({entry.pinyin for entry in entries}) == 1:
        return first

    preferred = EVERYDAY_WORD_READINGS.get(word)
    if preferred_entry := next((entry for entry in entries if entry.pinyin == preferred), None):
        return preferred_entry

    reference = _pypinyin_word(word)
    standard = next((entry for entry in entries if entry.pinyin == reference), first)

    # A classifier identifies an ordinary noun sense. Prefer it when the only
    # pronunciation difference is its final neutral tone and the rival has no classifier.
    final = standard.pinyin[-1]
    if not final.endswith("5") and not any(
        CLASSIFIER_RE.search(gloss) for entry in entries if entry.pinyin == standard.pinyin
        for gloss in entry.glosses
    ):
        neutral = (*standard.pinyin[:-1], final[:-1] + "5")
        return next((
            entry for entry in entries if entry.pinyin == neutral
            and any(CLASSIFIER_RE.search(gloss) for gloss in entry.glosses)
        ), standard)
    return standard


def _common_word_entries(entries: list[Entry]) -> list[Entry]:
    calendar = [entry for entry in entries if _calendar_entry(entry)]
    common = [entry for entry in entries if entry.raw_pinyin.islower() or entry in calendar]
    if calendar:
        common = [
            entry for entry in common if any(not DIALECT_GLOSS_RE.match(gloss) for gloss in entry.glosses)
        ]
    return common or entries


def matching_word_entries(entries: Sequence[Entry], standard: Pinyin) -> list[Entry]:
    """Return the entries used to define a card with the selected pronunciation."""
    matching = [entry for entry in entries if entry.pinyin == standard]
    return _common_word_entries(matching)


def word_reading(word: str, dictionary: Dictionary) -> WordReading:
    """Select an aligned CC-CEDICT headword reading, or flag a missing entry."""
    entries = dictionary.get(word, ())
    if not entries:
        return WordReading(word, _pypinyin_word(word), (), "pypinyin")

    aligned = [entry for entry in entries if len(entry.pinyin) == len(word)]
    standard = _default_word_entry(word, _common_word_entries(aligned)) if aligned else entries[0]
    matching = matching_word_entries(entries, standard.pinyin)
    glosses = english_glosses(word, matching, dictionary)
    return WordReading(word, standard.pinyin, glosses, "cedict")


def _examples(
    characters: Iterable[str],
    words: Mapping[str, WordReading],
    dictionary: Dictionary,
    wordfreq_words: Mapping[str, float],
) -> dict[str, list[WordReading]]:
    examples: dict[str, list[WordReading]] = {char: [] for char in characters}
    remaining = set(examples)

    for word in words.values():
        for char in remaining.intersection(word.item):
            if word.glosses and len(word.pinyin) == len(word.item):
                examples[char].append(word)
                if len(examples[char]) == EXAMPLE_LIMIT:
                    remaining.remove(char)

    if remaining:
        fallback = sorted(
            (word for word in dictionary if word not in words and len(word) > 1
             and rank.is_han_only(word) and remaining.intersection(word)),
            key=lambda word: (-wordfreq_words.get(word, 0.0), word),
        )
        for item in fallback:
            if not (needed := remaining.intersection(item)):
                continue
            word = word_reading(item, dictionary)
            if word.glosses and len(word.pinyin) == len(item):
                for char in needed:
                    examples[char].append(word)
                    if len(examples[char]) == EXAMPLE_LIMIT:
                        remaining.remove(char)
            if not remaining:
                break
    return examples


def build_readings(
    ranked_characters: Iterable[str],
    ranked_words: Iterable[str],
    dictionary: Dictionary,
    mandarin: Mapping[str, str],
    wordfreq_words: Mapping[str, float],
) -> DeckReadings:
    """Build cards from rank-ordered items. Single-character words use their character cards."""
    words = {word: word_reading(word, dictionary) for word in ranked_words if len(word) > 1}
    mismatches = {
        word: invalid
        for word in words
        if (invalid := tuple(
            entry.raw_pinyin for entry in dictionary.get(word, ()) if len(entry.pinyin) != len(word)
        ))
    }
    examples = _examples(ranked_characters, words, dictionary, wordfreq_words)
    characters: dict[str, CharacterReading] = {}
    unihan_fallbacks = []
    for char, char_examples in examples.items():
        entries = dictionary.get(char, ())
        readings = character_readings(entries, mandarin.get(char, ""))
        if readings and not any(len(entry.pinyin) == 1 for entry in entries):
            unihan_fallbacks.append(char)

        # Show glosses for retained readings in reading order, with common senses first.
        ordered = list(dict.fromkeys(
            entry for syllable in readings for entry in entries
            if (syllable,) in (entry.pinyin, *entry.also_pr)
        ))
        ordered.sort(key=lambda entry: entry.surname_only)
        glosses = english_glosses(char, ordered, dictionary)
        characters[char] = CharacterReading(readings, glosses, tuple(char_examples))
    deck = DeckReadings(characters, words, mismatches, tuple(unihan_fallbacks))
    errors = [
        f"{label}: {', '.join(items)}"
        for label, items in (
            ("Ranked words missing from CC-CEDICT", [
                row.item for row in words.values() if row.pinyin_source != "cedict"
            ]),
            ("Words without per-character pinyin", [
                row.item for row in words.values() if len(row.pinyin) != len(row.item)
            ]),
            ("Characters without readings", [
                char for char, row in characters.items() if not row.readings
            ]),
        )
        if items
    ]
    if errors:
        raise ReadingsError(deck, errors)
    return deck


def load_ranked_inputs() -> tuple[
    list[str], list[str], dict[str, list[Entry]], dict[str, str], dict[str, float]
]:
    """Load and rank the pinned inputs for a full content build."""
    dictionary = cedict.load()
    unihan_path = sources.fetch("unihan")
    frequencies = rank.load_wordfreq_words()
    chars = [
        char for _, char, _ in rank.characters(wordfreq_words=frequencies, unihan_path=unihan_path)
    ]
    words = [
        word for _, word, _ in rank.words(
            deck_chars=chars, wordfreq_words=frequencies, cedict_headwords=dictionary.keys()
        )
    ]
    return chars, words, dictionary, load_unihan_mandarin(unihan_path), frequencies


def format_report(
    deck: DeckReadings, propagated_taiwan: Iterable[tuple[str, Pinyin]] = ()
) -> str:
    """Render the full inventory of reading choices and content exceptions."""
    readings = {
        char: " ".join(row.readings)
        for char, row in deck.characters.items() if len(row.readings) > 1
    }
    short_examples = {
        char: ", ".join(word.item for word in row.example_words) or "None"
        for char, row in deck.characters.items() if len(row.example_words) < EXAMPLE_LIMIT
    }
    pypinyin_checks = pinyin(
        list(deck.characters), style=Style.TONE3, heteronym=True, neutral_tone_with_five=True
    )
    disagreements = {
        char: f"{row.readings[0]} (pypinyin: {', '.join(reference)})"
        for (char, row), reference in zip(deck.characters.items(), pypinyin_checks, strict=True)
        if row.readings and row.readings[0] not in reference
    }
    sections = [
        ("Characters with multiple standard readings", [
            f"{char} — {order}" for char, order in readings.items()
        ]),
        ("Characters with fewer than three example words", [
            f"{char} — {words}" for char, words in short_examples.items()
        ]),
        ("Words with a CC-CEDICT pinyin length mismatch", [
            f"{word} ({len(word)} characters) — {' / '.join(values)}"
            for word, values in deck.word_length_mismatches.items()
        ]),
        ("Characters using Unihan fallback", list(deck.unihan_fallbacks)),
        ("Character defaults absent from pypinyin", [
            f"{char} — {check}" for char, check in disagreements.items()
        ]),
        ("Characters without a reading", [char for char, row in deck.characters.items() if not row.readings]),
        ("Ranked words missing from CC-CEDICT", [
            f'{word} — `pinyin_source = "{row.pinyin_source}"` ({" ".join(row.pinyin)})'
            for word, row in deck.words.items() if row.pinyin_source != "cedict"
        ]),
        ("Cards without an English gloss", [
            item for rows in (deck.characters, deck.words) for item, row in rows.items() if not row.glosses
        ]),
        ("Propagated Taiwan readings", [
            f"{word} — {' '.join(deck.words[word].pinyin)} → {' '.join(variant)}"
            for word, variant in propagated_taiwan
        ]),
    ]
    lines = [
        "# Readings report",
        "",
        f"Generated by `python -m hanzi_tools.readings` from the pinned sources for "
        f"{len(deck.characters):,} character cards and {len(deck.words):,} multi-character word cards.",
        "The first reading is the default. Example words follow deck rank, then wordfreq.",
        "The example-word section lists every character for which the sources yielded fewer than three usable words.",
    ]
    for title, items in sections:
        lines.extend(("", f"## {title} ({len(items):,})", ""))
        if items:
            lines.extend(f"- {item}" for item in items)
        else:
            lines.append("None.")
    return "\n".join(lines) + "\n"


def main(argv: list[str] | None = None) -> int:
    from .variants import build_variants

    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--report", type=Path, default=config.ROOT / "docs" / "readings-report.md")
    args = parser.parse_args(argv)
    chars, words, dictionary, mandarin, frequencies = load_ranked_inputs()
    try:
        deck = build_readings(chars, words, dictionary, mandarin, frequencies)
    except ReadingsError as exc:
        args.report.write_text(format_report(exc.deck), encoding="utf-8")
        print(exc, file=sys.stderr)
        return 1
    propagated = (
        (row.item, row.pinyin) for row in build_variants(deck, dictionary, words)
        if row.source == "propagated"
    )
    args.report.write_text(format_report(deck, propagated), encoding="utf-8")
    return 0


if __name__ == "__main__":
    sys.exit(main())
