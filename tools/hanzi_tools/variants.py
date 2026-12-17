"""Extra pronunciations for the ranked character and word decks."""

from __future__ import annotations

from collections import defaultdict
from collections.abc import Iterable, Sequence
from itertools import product
from typing import NamedTuple

from .cedict import Entry, Pinyin
from .readings import (
    DeckReadings,
    Dictionary,
    character_readings,
    english_glosses,
    matching_word_entries,
)

NEUTRAL_ENDINGS = frozenset("的了吗呢吧着们子么啊呀嘛个")
RETROFLEX_INITIALS = ("zh", "ch", "sh")


class Variant(NamedTuple):
    item: str
    variety: str
    pinyin: Pinyin
    source: str


def _southern(pinyin: Pinyin) -> Pinyin:
    return tuple(
        syllable[0] + syllable[2:] if syllable.startswith(RETROFLEX_INITIALS) else syllable
        for syllable in pinyin
    )


def _taiwan_by_reading(
    characters: Iterable[str], dictionary: Dictionary
) -> dict[tuple[str, str, str], Pinyin]:
    grouped: dict[tuple[str, str, str], list[Pinyin]] = defaultdict(list)
    for char in characters:
        for entry in dictionary.get(char, ()):
            if not entry.raw_pinyin.islower() or len(entry.traditional) != 1:
                continue
            for reading in dict.fromkeys((entry.pinyin, *entry.also_pr)):
                if len(reading) != 1:
                    continue
                replacements = tuple(
                    annotation.pinyin[0] for annotation in entry.taiwan_pronunciations
                    if not entry.surname and reading == entry.pinyin
                    and annotation.sense is None and len(annotation.pinyin) == 1
                    and annotation.pinyin != reading
                )
                grouped[char, entry.traditional, reading[0]].append(replacements)

    # A compound's spelling and syllable cannot distinguish homographic
    # common senses. All such entries must support the substitution.
    return {
        key: shared for key, (first, *others) in grouped.items()
        if (shared := tuple(tone for tone in first if all(tone in other for other in others)))
    }


def _entry_taiwan(
    entry: Entry, taiwan_by_reading: dict[tuple[str, str, str], Pinyin]
) -> Iterable[Pinyin]:
    if not entry.raw_pinyin.islower() or len(entry.traditional) != len(entry.pinyin):
        return
    positions = tuple(zip(entry.simplified, entry.traditional, entry.pinyin, strict=True))
    replacements = {
        key: taiwan_by_reading[key] for key in positions if key in taiwan_by_reading
    }
    if replacements:
        # Apply the same substitution each time a reading of a character recurs.
        for combination in product(*replacements.values()):
            mapping = dict(zip(replacements, combination, strict=True))
            yield tuple(mapping.get(key, key[2]) for key in positions)


def _propagate_taiwan(
    entries: Sequence[Entry], taiwan_by_reading: dict[tuple[str, str, str], Pinyin]
) -> Iterable[Pinyin]:
    if entries:
        first, *others = entries
        supported = [set(_entry_taiwan(entry, taiwan_by_reading)) for entry in others]
        for pinyin in _entry_taiwan(first, taiwan_by_reading):
            if all(pinyin in candidates for candidates in supported):
                yield pinyin


def _restores_final_tone(neutral: Pinyin, full: Pinyin) -> bool:
    return (
        len(full) == len(neutral) and full[:-1] == neutral[:-1]
        and full[-1][:-1] == neutral[-1][:-1] and not full[-1].endswith("5")
    )


def _full_tones(
    entry: Entry, dictionary: Dictionary, ordered_readings: Pinyin
) -> Iterable[Pinyin]:
    neutrals = [
        pinyin for pinyin in dict.fromkeys((entry.pinyin, *entry.also_pr))
        if len(pinyin) == len(entry.simplified) and pinyin[-1].endswith("5") and pinyin[-1] != "r5"
    ]
    if not neutrals:
        return
    # The traditional spelling distinguishes senses merged in simplified
    # characters, such as 髮 (hair) and 發 (to send out).
    final = entry.traditional[-1]
    same_glyph = character_readings([
        char for char in dictionary.get(entry.simplified[-1], ()) if char.traditional == final
    ])
    for neutral in neutrals:
        # A word-level pronunciation supplies stronger evidence for the sense
        # than the character's reading order alone.
        explicit = [
            pinyin for pinyin in (entry.pinyin, *entry.also_pr, *entry.taiwan)
            if _restores_final_tone(neutral, pinyin)
        ]
        if explicit:
            yield from explicit
        elif restored := next((
            reading for reading in ordered_readings if reading in same_glyph
            and reading[:-1] == neutral[-1][:-1] and not reading.endswith("5")
        ), None):
            candidate = (*neutral[:-1], restored)
            # A separate headword with this reading can teach a different
            # sense, as with 多少 (amount versus how many).
            if not any(
                other.traditional == entry.traditional and other.pinyin == candidate
                for other in dictionary.get(entry.simplified, ())
            ):
                yield candidate


def build_variants(
    deck: DeckReadings, dictionary: Dictionary, ranked_words: Iterable[str]
) -> list[Variant]:
    """Build variant rows without altering the standard pinyin of any card."""
    variants: dict[tuple[str, str, Pinyin], Variant] = {}

    def add(item: str, variety: str, pinyin: Pinyin, source: str) -> None:
        variants.setdefault((item, variety, pinyin), Variant(item, variety, pinyin, source))

    def add_direct_taiwan(item: str, entries: Sequence[Entry]) -> None:
        for entry in entries:
            for annotation in entry.taiwan_pronunciations:
                taiwan = annotation.pinyin
                if len(entry.pinyin) == len(taiwan) == len(item) and taiwan != entry.pinyin:
                    add(item, "taiwan", taiwan, "cedict")

    taiwan_by_reading = _taiwan_by_reading(set("".join(deck.words)), dictionary)
    for char, row in deck.characters.items():
        add_direct_taiwan(char, dictionary.get(char, ()))
        if row.readings:
            standard = row.readings[:1]
            if (southern := _southern(standard)) != standard:
                add(char, "southern", southern, "derived")

    for word, row in deck.words.items():
        if len(row.pinyin) != len(word):
            continue
        entries = matching_word_entries(dictionary.get(word, ()), row.pinyin)
        add_direct_taiwan(word, [
            entry for entry in entries if entry.taiwan_pronunciations
            and set(row.glosses).intersection(english_glosses(word, (entry,), dictionary))
        ])
        if (southern := _southern(row.pinyin)) != row.pinyin:
            add(word, "southern", southern, "derived")
        for taiwan in _propagate_taiwan(entries, taiwan_by_reading):
            add(word, "taiwan", taiwan, "propagated")

        final = word[-1]
        if final not in NEUTRAL_ENDINGS and row.pinyin[-1] != "r5":
            char = deck.characters.get(final)
            readings = char.readings if char else character_readings(dictionary.get(final, ()))
            for entry in entries:
                for pinyin in _full_tones(entry, dictionary, readings):
                    if pinyin != row.pinyin:
                        add(word, "full_tone", pinyin, "derived")

    eligible = {word for word in ranked_words if not word.endswith("儿")}
    for entries in dictionary.values():
        for entry in entries:
            if len(entry.pinyin) != len(entry.simplified):
                continue
            for base in entry.erhua_of:
                if base.item in eligible:
                    add(base.item, "erhua", entry.pinyin, "cedict")
    return list(variants.values())
