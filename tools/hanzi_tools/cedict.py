"""CC-CEDICT v1 entries and pronunciation annotations."""

from __future__ import annotations

import gzip
import re
from collections import defaultdict
from dataclasses import dataclass
from pathlib import Path

from pypinyin.contrib.tone_convert import to_tone

from . import sources
from .rank import CEDICT_LINE_RE

Pinyin = tuple[str, ...]
SYLLABLE_RE = re.compile(r"[a-zê]+[1-5]")
ANNOTATION_RE = re.compile(
    r"(?P<tag>Taiwan pr\.|also pr\.)\s*(?P<readings>\[[^\]]+\]"
    r"(?:\s*(?:,|or|and)\s*\[[^\]]+\])*)",
    re.IGNORECASE,
)
REFERENCE_TARGET_RE = r"(?P<target>[^\s\[\]]+)\s*\[(?P<pinyin>[^\]]+)\]"
UNNUMBERED_TARGET_RE = r"(?P<unnumbered>[\u3400-\u9fff\U00020000-\U000323af|]+)"
REFERENCE_RE = rf"(?:{REFERENCE_TARGET_RE}|{UNNUMBERED_TARGET_RE})"
VARIANT_RE = re.compile(r"\bvariant of\s+" + REFERENCE_RE)
ERHUA_RE = re.compile(r"\berhua variant of\s+" + REFERENCE_TARGET_RE)
SURNAME_RE = re.compile(r"^(?:two-character )?surname\b", re.IGNORECASE)
PRONUNCIATION_GLOSS_RE = re.compile(r"^(?:Taiwan|also) pr\.", re.IGNORECASE)


def numbered_pinyin(text: str) -> Pinyin:
    """Split CC-CEDICT pinyin, including digit-delimited runs such as zhi1dao5."""
    syllables: list[str] = []
    for token in text.lower().replace("u:", "v").replace("ü", "v").split():
        parts = SYLLABLE_RE.findall(token)
        if "".join(parts) != token:
            return ()
        syllables.extend(parts)
    return tuple(syllables)


def marks(pinyin: str) -> str:
    """Convert numbered pinyin to marked pinyin, preserving syllable spaces."""
    return " ".join(to_tone(syllable) for syllable in numbered_pinyin(pinyin))


@dataclass(frozen=True)
class Reference:
    item: str
    pinyin: Pinyin


@dataclass(frozen=True)
class TaiwanPronunciation:
    pinyin: Pinyin
    sense: str | None  # None when the annotation is a standalone gloss.


def reference(match: re.Match[str]) -> Reference:
    # CC-CEDICT writes the traditional form first in paired references.
    fields = match.groupdict()
    target = fields["target"] or fields["unnumbered"]
    return Reference(target.split("|")[-1], numbered_pinyin(fields.get("pinyin") or ""))


@dataclass(frozen=True)
class Entry:
    traditional: str
    simplified: str
    raw_pinyin: str
    pinyin: Pinyin
    glosses: tuple[str, ...]
    taiwan_pronunciations: tuple[TaiwanPronunciation, ...]
    also_pr: tuple[Pinyin, ...]
    erhua_of: tuple[Reference, ...]
    variant_of: tuple[Reference, ...]
    surname: bool

    @property
    def taiwan(self) -> tuple[Pinyin, ...]:
        return tuple(dict.fromkeys(annotation.pinyin for annotation in self.taiwan_pronunciations))

    @property
    def surname_only(self) -> bool:
        return self.surname and all(
            SURNAME_RE.match(gloss) or PRONUNCIATION_GLOSS_RE.match(gloss) or gloss.startswith("CL:")
            for gloss in self.glosses
        )


def parse_line(line: str) -> Entry | None:
    """Parse one data row, skipping empty lines and comments."""
    line = line.strip()
    if not line or line.startswith("#"):
        return None
    match = CEDICT_LINE_RE.fullmatch(line)
    if match is None:
        raise ValueError(f"Malformed CC-CEDICT entry: {line}")

    traditional, simplified, pinyin, definitions = match.groups()
    glosses = tuple(definitions.split("/"))
    taiwan: list[TaiwanPronunciation] = []
    also_pr: list[Pinyin] = []
    erhua_of: list[Reference] = []
    variant_of: list[Reference] = []
    for gloss in glosses:
        for annotation in ANNOTATION_RE.finditer(gloss):
            for reading in re.findall(r"\[([^\]]+)\]", annotation["readings"]):
                if syllables := numbered_pinyin(reading):
                    if annotation["tag"].lower() == "taiwan pr.":
                        sense = None if annotation[0] == gloss else gloss
                        taiwan.append(TaiwanPronunciation(syllables, sense))
                    else:
                        also_pr.append(syllables)
        if matches := tuple(ERHUA_RE.finditer(gloss)):
            erhua_of.extend(reference(match) for match in matches)
        else:
            variant_of.extend(reference(match) for match in VARIANT_RE.finditer(gloss))

    return Entry(
        traditional,
        simplified,
        pinyin,
        numbered_pinyin(pinyin),
        glosses,
        tuple(dict.fromkeys(taiwan)),
        tuple(dict.fromkeys(also_pr)),
        tuple(dict.fromkeys(erhua_of)),
        tuple(dict.fromkeys(variant_of)),
        any(SURNAME_RE.match(gloss) for gloss in glosses),
    )


def load(path: Path | None = None) -> dict[str, list[Entry]]:
    """Load a pinned CC-CEDICT archive or a plain text extract in source order."""
    path = sources.fetch("cedict") if path is None else path
    entries: dict[str, list[Entry]] = defaultdict(list)
    open_text = gzip.open if path.suffix == ".gz" else open
    with open_text(path, "rt", encoding="utf-8-sig") as file:
        for line in file:
            if entry := parse_line(line):
                entries[entry.simplified].append(entry)
    return dict(entries)
