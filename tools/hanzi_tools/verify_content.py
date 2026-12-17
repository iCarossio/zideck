"""Verify the bundled database and list every example-word exception."""

from __future__ import annotations

import argparse
import re
import sqlite3
import sys
from collections import defaultdict
from collections.abc import Iterable, Sequence
from contextlib import closing
from dataclasses import dataclass
from pathlib import Path

from . import cedict, config, rank, readings

DEFAULT_REPORT = config.ROOT / "docs" / "notes" / "ANT-2505" / "example-exceptions.md"
CONTEXTUAL_GLOSS_RE = re.compile(r"^used in \S+ \(.+\)$")


@dataclass(frozen=True)
class ExampleException:
    rank: int
    char: str
    expected: int
    examples: tuple[str, ...]


@dataclass
class Verification:
    failures: list[str]
    example_exceptions: list[ExampleException]
    checked: bool = True
    gloss_references: int = 0


def _has_gloss_reference(text: str) -> bool:
    return any(pattern.search(text) for pattern in (
        readings.PAIRED_HEADWORD_RE,
        readings.BRACKETED_PINYIN_RE,
        readings.UNNUMBERED_PINYIN_RE,
        readings.LABELED_ABBREVIATION_RE,
        readings.INLINE_REFERENCE_RE,
        readings.PARENTHETICAL_REFERENCE_RE,
    ))


def _usable_english(text: str, *, allow_contextual: bool = False) -> bool:
    text = text.strip()
    if not text or text.startswith("CL:") or cedict.PRONUNCIATION_GLOSS_RE.match(text):
        return False
    if allow_contextual and CONTEXTUAL_GLOSS_RE.fullmatch(text):
        return True
    if match := readings.REFERENCE_GLOSS_RE.match(text):
        tail = text[match.end():].strip()
        return tail.startswith(",") and bool(tail[1:].strip())
    return True


def _example_english(
    word: str,
    dictionary: readings.Dictionary,
    cache: dict[str, str | None],
) -> str | None:
    """Return the first English gloss if the word qualifies as an example."""
    if word not in cache:
        english = None
        if len(word) > 1 and rank.is_han_only(word) and word in dictionary:
            reading = readings.word_reading(word, dictionary)
            if reading.glosses and len(reading.pinyin) == len(word):
                english = reading.glosses[0]
        cache[word] = english
    return cache[word]


def _expected_example_counts(
    characters: Iterable[str],
    dictionary: readings.Dictionary,
    cache: dict[str, str | None],
) -> dict[str, int]:
    """Return min(EXAMPLE_LIMIT, N) for each character, where N is usable CC-CEDICT words."""
    counts = {char: 0 for char in characters}
    remaining = set(counts)
    if not remaining:
        return counts
    for item in dictionary:
        if len(item) <= 1 or not rank.is_han_only(item):
            continue
        matched = remaining.intersection(item)
        if not matched:
            continue
        if _example_english(item, dictionary, cache) is not None:
            for char in matched:
                counts[char] += 1
                if counts[char] == readings.EXAMPLE_LIMIT:
                    remaining.remove(char)
        if not remaining:
            break
    return counts


def format_exception_report(exceptions: Sequence[ExampleException]) -> str:
    """Render the full Markdown report of characters with fewer than three example words."""
    lines = [
        "# Example-word exceptions",
        "",
        f"Characters with fewer than three example words in the database: {len(exceptions)}.",
        "Each row compares the stored examples against the available usable CC-CEDICT words (`min(3, N)`).",
        "",
    ]
    if not exceptions:
        lines.append("None.")
        return "\n".join(lines) + "\n"
    lines.extend([
        "| Character rank | Character | Examples found | Usable in CC-CEDICT | Available examples |",
        "| --- | --- | --- | --- | --- |",
    ])
    for item in exceptions:
        listed = ", ".join(item.examples) or "none"
        lines.append(
            f"| {item.rank} | {item.char} | {len(item.examples)}/{readings.EXAMPLE_LIMIT} "
            f"| {item.expected} | {listed} |"
        )
    return "\n".join(lines) + "\n"


def write_exception_report(path: Path, exceptions: Sequence[ExampleException]) -> None:
    content = format_exception_report(exceptions)
    path.parent.mkdir(parents=True, exist_ok=True)
    if path.exists() and path.read_text(encoding="utf-8") == content:
        return
    path.write_text(content, encoding="utf-8")


def _verify(
    db: sqlite3.Connection,
    expected_chars: int,
    expected_words: int,
    dictionary: readings.Dictionary,
) -> Verification:
    failures: list[str] = []
    example_exceptions: list[ExampleException] = []
    result = Verification(failures, example_exceptions)

    for (message,) in db.execute("PRAGMA integrity_check"):
        if message != "ok":
            failures.append(f"SQLite integrity check: {message}")
    if failures:
        result.checked = False
        return result

    for table, rowid, parent, _ in db.execute("PRAGMA foreign_key_check"):
        failures.append(f"Orphan row in {table} (rowid {rowid}, parent {parent})")

    characters = db.execute("SELECT id, char, rank FROM character ORDER BY rank").fetchall()
    words = db.execute("SELECT id, word, rank, is_card FROM word ORDER BY rank").fetchall()
    for kind, rows, expected in (
        ("character", characters, expected_chars),
        ("word", words, expected_words),
    ):
        if len(rows) != expected:
            failures.append(f"Expected {expected} {kind} rows, found {len(rows)}")
        if any(row[2] != rank_num for rank_num, row in enumerate(rows, start=1)):
            failures.append(f"{kind} ranks must be consecutive from 1 through {expected}")

    character_ids = {char: item_id for item_id, char, _ in characters}
    word_ids = {word: item_id for item_id, word, _, _ in words}
    cards = {
        ("character", item_id): char for item_id, char, _ in characters
    } | {
        ("word", item_id): word for item_id, word, _, is_card in words if is_card
    }

    standard = defaultdict(set)
    alternatives = []
    for kind, item_id, variety, position, pinyin, pinyin_marks in db.execute(
        "SELECT item_kind, item_id, variety, position, pinyin, pinyin_marks FROM pronunciation "
        "ORDER BY item_kind, item_id, variety, position"
    ):
        key = (kind, item_id)
        item = cards.get(key)
        if item is None:
            failures.append(f"Orphan pronunciation for {kind} id {item_id} ({variety} {position})")
            continue
        syllables = cedict.numbered_pinyin(pinyin)
        if syllables and pinyin_marks != cedict.marks(pinyin):
            failures.append(f"{kind} {item} has inconsistent marked pinyin ({variety} {position})")
        if variety == "standard":
            if len(syllables) != len(item):
                failures.append(
                    f"{kind} {item} standard pronunciation {position} must have "
                    f"{len(item)} numbered syllable(s)"
                )
            else:
                standard[key].add(syllables)
        else:
            alternatives.append((key, variety, pinyin, syllables))

    for key, variety, pinyin, syllables in alternatives:
        if not syllables:
            failures.append(f"{key[0]} {cards[key]} has invalid {variety} pinyin ({pinyin})")
        elif syllables in standard[key]:
            failures.append(f"{key[0]} {cards[key]} {variety} duplicates a standard reading ({pinyin})")

    english = set()
    seen_glosses: defaultdict[tuple[str, int, str], set[str]] = defaultdict(set)
    for kind, item_id, lang, position, text in db.execute(
        "SELECT item_kind, item_id, lang, position, text FROM gloss "
        "ORDER BY item_kind, item_id, lang, position"
    ):
        key = (kind, item_id)
        has_reference = _has_gloss_reference(text)
        result.gloss_references += has_reference
        if key not in cards:
            failures.append(f"Orphan gloss for {kind} id {item_id} ({lang} {position})")
        else:
            lang_key = (kind, item_id, lang)
            if text in seen_glosses[lang_key]:
                failures.append(
                    f"{kind} {cards[key]} has duplicate {lang} gloss {position} ({text})"
                )
            seen_glosses[lang_key].add(text)
            if lang == "en":
                if not has_reference and _usable_english(text, allow_contextual=kind == "character"):
                    english.add(key)
                else:
                    failures.append(
                        f"{kind} {cards[key]} English gloss {position} is unusable ({text})"
                    )
            elif has_reference:
                failures.append(
                    f"{kind} {cards[key]} {lang} gloss {position} contains a CC-CEDICT reference ({text})"
                )

    for (word_id,) in db.execute("SELECT word_id FROM sentence ORDER BY word_id"):
        if ("word", word_id) not in cards:
            failures.append(f"Orphan sentence for word id {word_id}")

    for key, item in cards.items():
        kind, _ = key
        if not standard[key]:
            failures.append(f"{kind} {item} has no valid standard pronunciation")
        if key not in english:
            qualifier = "usable " if kind == "word" else ""
            failures.append(f"{kind} {item} has no {qualifier}English gloss")

    links = defaultdict(list)
    for word_id, position, character_id in db.execute(
        "SELECT word_id, position, character_id FROM word_char ORDER BY word_id, position"
    ):
        links[word_id].append((position, character_id))
    for item_id, word, _, is_card in words:
        if not is_card and word not in character_ids:
            failures.append(f"Single-character word {word} is missing from the character deck")
        if links[item_id] != [(position, character_ids.get(char)) for position, char in enumerate(word)]:
            failures.append(f"word {word} has incorrect word_char rows")

    example_glosses: dict[str, str | None] = {}
    examples: defaultdict[int, list[str]] = defaultdict(list)
    seen_positions: defaultdict[int, int] = defaultdict(int)
    for character_id, position, word, pinyin, word_id, en in db.execute(
        "SELECT character_id, position, word, pinyin_marks, word_id, en FROM example_word "
        "ORDER BY character_id, position"
    ):
        char = cards.get(("character", character_id))
        if en is not None and _has_gloss_reference(en):
            result.gloss_references += 1
            failures.append(
                f"character {char} example {position} ({word}) contains a CC-CEDICT reference ({en})"
            )
        if char is None:
            continue
        if position != seen_positions[character_id]:
            failures.append(f"character {char} has an unexpected example position {position}")
        seen_positions[character_id] += 1
        expected_en = _example_english(word, dictionary, example_glosses)
        if (
            char not in word
            or len(pinyin.split()) != len(word)
            or word_id != word_ids.get(word)
            or expected_en is None
        ):
            failures.append(f"character {char} has invalid example {position} ({word})")
            continue
        if word_id is None and en != expected_en:
            failures.append(f"character {char} example {position} ({word}) has an incorrect English gloss")
        examples[character_id].append(word)

    expected_examples = _expected_example_counts(
        (char for _, char, _ in characters), dictionary, example_glosses
    )
    for character_id, char, rank_num in characters:
        items = examples[character_id]
        expected = expected_examples[char]
        if len(items) != expected:
            failures.append(
                f"character {char} has {len(items)} example word(s), expected {expected}"
            )
        if len(items) < readings.EXAMPLE_LIMIT:
            example_exceptions.append(
                ExampleException(rank_num, char, expected, tuple(items))
            )
    return result


def verify(
    db_path: Path,
    *,
    expected_chars: int | None = None,
    expected_words: int | None = None,
    dictionary: readings.Dictionary | None = None,
) -> Verification:
    """Check a read-only snapshot of a production or fixture database."""
    chars_target = config.N_CHARS if expected_chars is None else expected_chars
    words_target = config.N_WORDS if expected_words is None else expected_words
    try:
        with closing(sqlite3.connect(f"{db_path.resolve().as_uri()}?mode=ro", uri=True)) as db:
            db.execute("BEGIN")
            loaded = cedict.load() if dictionary is None else dictionary
            return _verify(db, chars_target, words_target, loaded)
    except sqlite3.Error as exc:
        return Verification([f"{db_path}: {exc}"], [], checked=False)


def main(argv: Sequence[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--database", type=Path, default=config.CONTENT_DB)
    parser.add_argument("--cedict", type=Path, default=None)
    parser.add_argument("--report", type=Path, default=DEFAULT_REPORT)
    args = parser.parse_args(argv)
    dictionary = cedict.load(args.cedict) if args.cedict is not None else None
    result = verify(args.database, dictionary=dictionary)
    if result.checked:
        if args.report is not None:
            write_exception_report(args.report, result.example_exceptions)
        print(f"KPI_COUNT examples short={len(result.example_exceptions)}")
        print(f"KPI_COUNT gloss_references={result.gloss_references}")
    for failure in result.failures:
        print(f"FAIL: {failure}", file=sys.stderr)
    return 1 if result.failures else 0


if __name__ == "__main__":
    raise SystemExit(main())
