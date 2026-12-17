"""Build the offline meaning-matching lexicon from pinned WN-LMF releases."""

from __future__ import annotations

import gzip
import json
import re
import sqlite3
import tarfile
import tempfile
import unicodedata
from collections import Counter, defaultdict
from contextlib import closing
from datetime import UTC, datetime
from importlib.metadata import version
from itertools import combinations, product
from pathlib import Path
from typing import BinaryIO
from urllib.parse import urlsplit
from xml.etree import ElementTree as ET

from wordfreq import top_n_list

from . import config, sources

DATABASE = config.CONTENT / "lexicon.sqlite"
ANSWER_PAIRS = config.ROOT / "HanziKit/Tests/HanziKitTests/Fixtures/answer_pairs.json"
SOURCE_NAMES = ("oewn", "omw-en", "omw-fr", "omw-es")
LANGUAGES = ("en", "fr", "es")
VOCABULARY_LIMITS = (50_000, 40_000, 30_000)
MAX_BYTES = 15_000_000
KIND_SYNONYM = 1
KIND_RELATED = 2
KIND_NAMES = {KIND_SYNONYM: "synonym", KIND_RELATED: "related"}
ARTICLES = {
    "en": re.compile(r"^(?:the|a|an)(?: |$)"),
    "fr": re.compile(r"^(?:(?:le|la|les|un|une)(?: |$)|l' *)"),
    "es": re.compile(r"^(?:el|la|los|las|un|una)(?: |$)"),
}
RELATED_TYPES = {
    "hypernym", "hyponym", "instance_hypernym", "instance_hyponym", "similar", "also",
    "attribute", "entails", "is_entailed_by", "causes", "is_caused_by",
    "meronym", "mero_part", "mero_member", "mero_substance", "mero_portion", "mero_location",
    "holonym", "holo_part", "holo_member", "holo_substance", "holo_portion", "holo_location",
}

SynsetLemmas = dict[str, set[str]]
Edges = set[tuple[str, str]]


def clean_unicode(text: str) -> str:
    """Lowercase, strip diacritics and punctuation, and collapse whitespace."""
    chars = unicodedata.normalize("NFD", text.lower())
    cleaned = "".join(
        char for char in chars
        if unicodedata.category(char)[0] not in {"M", "P"}
    )
    return " ".join(cleaned.split())


def normalize(text: str, lang: str) -> str:
    """Return a lemma in the form used by the meaning matcher."""
    chars = unicodedata.normalize("NFD", text.lower()).replace("’", "'")
    text = "".join(
        char for char in chars
        if char == "'" or unicodedata.category(char)[0] not in {"M", "P"}
    )
    text = " ".join(text.split()).lstrip("' ")
    if lang == "en":
        text = text.removeprefix("to ")
    text = ARTICLES[lang].sub("", text)
    if lang == "fr":
        text = re.sub(r"^(?:se(?: |$)|s' *)", "", text)
    return " ".join(text.replace("'", "").split())


def read_wordnet(
    xml: BinaryIO, name: str, lang: str | None, *, by_ili: bool = False
) -> tuple[SynsetLemmas, Edges]:
    """Read lemma membership and direct synset edges, keyed by synset ID or ILI."""
    prefix = f"{name}-"
    raw_lemmas: SynsetLemmas = defaultdict(set)
    raw_edges: Edges = set()
    synset_keys: dict[str, str] = {}
    for event, elem in ET.iterparse(xml, events=("start", "end")):
        if event == "start" and elem.tag == "Lexicon":
            lexicon = elem
        elif event == "end" and elem.tag == "LexicalEntry":
            if lang is not None:
                lemma = normalize(elem.find("Lemma").attrib["writtenForm"], lang)
                if lemma:
                    for sense in elem.findall("Sense"):
                        raw_lemmas[sense.attrib["synset"].removeprefix(prefix)].add(lemma)
            lexicon.remove(elem)
        elif event == "end" and elem.tag == "Synset":
            synset = elem.attrib["id"].removeprefix(prefix)
            ili = elem.attrib.get("ili", "")
            synset_keys[synset] = ili if (by_ili and ili and ili != "in") else synset
            for relation in elem.findall("SynsetRelation"):
                if relation.attrib["relType"] in RELATED_TYPES:
                    target = relation.attrib["target"].removeprefix(prefix)
                    if synset != target:
                        raw_edges.add((synset, target))
            lexicon.remove(elem)
    if by_ili:
        lemmas: SynsetLemmas = defaultdict(set)
        for synset, members in raw_lemmas.items():
            lemmas[synset_keys.get(synset, synset)].update(members)
        edges: Edges = set()
        for left, right in raw_edges:
            key_left = synset_keys.get(left, left)
            key_right = synset_keys.get(right, right)
            if key_left != key_right:
                edges.add((min(key_left, key_right), max(key_left, key_right)))
        return lemmas, edges
    edges = {(min(left, right), max(left, right)) for left, right in raw_edges}
    return raw_lemmas, edges


def load_sources(sources_dir: Path) -> tuple[dict[str, config.SourceSpec], dict[str, str]]:
    specs = {}
    meta = {}
    for name in SOURCE_NAMES:
        path = sources_dir / f"{name}.json"
        record = json.loads(path.read_text(encoding="utf-8"))
        sources.validate_source_record(record, origin=path.name)
        if record["non_commercial"] or not record["shipped"]:
            raise ValueError(f"{path.name}: lexicon sources must have shipped=true and non_commercial=false")
        filename = Path(urlsplit(record["url"]).path).name
        specs[name] = config.SourceSpec(name, record["url"], filename, record["sha256"])
        for field in ("revision", "url", "licence", "credit"):
            meta[f"source.{name}.{field}"] = record[field]
    return specs, meta


def collect_wordnets(
    specs: dict[str, config.SourceSpec], meta: dict[str, str], cache_dir: Path | None
) -> dict[str, tuple[SynsetLemmas, Edges]]:
    paths = {name: sources.fetch(name, sources=specs, cache_dir=cache_dir) for name in specs}
    with gzip.open(paths["oewn"], "rb") as xml:
        wordnets = {"en": read_wordnet(xml, "oewn", "en", by_ili=False)}

    for name, lang in (("omw-en", None), ("omw-fr", "fr"), ("omw-es", "es")):
        with tarfile.open(paths[name], "r:xz") as archive:
            with archive.extractfile(f"{name}/{name}.xml") as xml:
                lemmas, edges = read_wordnet(xml, name, lang, by_ili=True)
            with archive.extractfile(f"{name}/LICENSE") as notice:
                encoding = "iso-8859-1" if lang == "fr" else "utf-8"
                meta[f"source.{name}.notice"] = notice.read().decode(encoding)
        if lang is None:
            princeton_edges = edges
        else:
            wordnets[lang] = lemmas, princeton_edges | edges
    return wordnets


def filtered_lemmas(synsets: SynsetLemmas, lang: str, limit: int) -> SynsetLemmas:
    vocabulary = {cleaned for word in top_n_list(lang, limit) if (cleaned := clean_unicode(word))}
    return {
        synset: {lemma for lemma in members if all(word in vocabulary for word in lemma.split())}
        for synset, members in synsets.items()
    }


def relation_pairs(synsets: SynsetLemmas, edges: Edges) -> dict[tuple[str, str], int]:
    pairs = {
        pair: KIND_SYNONYM
        for members in synsets.values()
        for pair in combinations(sorted(members), 2)
    }
    for left, right in edges:
        for a, b in product(synsets.get(left, ()), synsets.get(right, ())):
            if a != b:
                pairs.setdefault((min(a, b), max(a, b)), KIND_RELATED)
    return pairs


def write_database(
    path: Path, wordnets: dict[str, tuple[SynsetLemmas, Edges]], meta: dict[str, str], limit: int
) -> dict[str, tuple[int, int, int]]:
    meta = {**meta, "vocabulary_limit": str(limit)}
    stats = {}
    next_id = 1
    with closing(sqlite3.connect(path)) as db:
        db.executescript("""
            CREATE TABLE lemma (
                id INTEGER PRIMARY KEY,
                lang TEXT NOT NULL,
                text TEXT NOT NULL,
                UNIQUE(lang, text)
            );
            CREATE TABLE relation (
                a INTEGER NOT NULL,
                b INTEGER NOT NULL,
                kind INTEGER NOT NULL,
                PRIMARY KEY (a, b),
                CHECK (a < b),
                CHECK (kind IN (1, 2))
            ) WITHOUT ROWID;
            CREATE TABLE meta (key TEXT PRIMARY KEY, value TEXT NOT NULL) WITHOUT ROWID;
        """)
        with db:
            for lang in LANGUAGES:
                synsets, edges = wordnets[lang]
                kept = filtered_lemmas(synsets, lang, limit)
                pairs = relation_pairs(kept, edges)
                lemmas = sorted({lemma for members in kept.values() for lemma in members})
                lemma_ids = {text: idx for idx, text in enumerate(lemmas, start=next_id)}
                next_id += len(lemmas)
                db.executemany(
                    "INSERT INTO lemma VALUES (?, ?, ?)",
                    [(idx, lang, text) for text, idx in lemma_ids.items()],
                )
                rows = sorted(
                    (min(lemma_ids[a], lemma_ids[b]), max(lemma_ids[a], lemma_ids[b]), kind)
                    for (a, b), kind in pairs.items()
                )
                db.executemany("INSERT INTO relation VALUES (?, ?, ?)", rows)
                counts = Counter(pairs.values())
                stats[lang] = len(lemmas), counts[KIND_SYNONYM], counts[KIND_RELATED]
                for key, count in zip(("lemmas", "synonym", "related"), stats[lang]):
                    meta[f"counts.{lang}.{key}"] = str(count)
            db.executemany("INSERT INTO meta VALUES (?, ?)", sorted(meta.items()))
        db.execute("VACUUM")
    return stats


def build_lexicon(
    output: Path = DATABASE, *, sources_dir: Path = config.CONTENT_SOURCES, cache_dir: Path | None = None
) -> None:
    specs, meta = load_sources(sources_dir)
    meta["build_date"] = datetime.now(UTC).date().isoformat()
    meta["wordfreq_version"] = version("wordfreq")
    wordnets = collect_wordnets(specs, meta, cache_dir)
    with tempfile.TemporaryDirectory(prefix=".lexicon-", dir=output.parent) as temp_dir:
        candidate = Path(temp_dir) / output.name
        for limit in VOCABULARY_LIMITS:
            stats = write_database(candidate, wordnets, meta, limit)
            size = candidate.stat().st_size
            if size <= MAX_BYTES:
                candidate.replace(output)
                for lang, (lemmas, synonyms, related) in stats.items():
                    print(f"{lang}: {lemmas} lemmas kept, {synonyms} synonym pairs, {related} related pairs")
                print(f"lexicon top {limit:,}: {size} bytes")
                return
            print(f"lexicon top {limit:,}: {size} bytes")
            candidate.unlink()
    raise ValueError(f"lexicon exceeds {MAX_BYTES} bytes at the {VOCABULARY_LIMITS[-1]:,}-word limit")


def lookup_relation(db: sqlite3.Connection, lang: str, a: str, b: str) -> str | None:
    """Return 'synonym', 'related', or None for two normalized lemmas."""
    if not a or not b or a == b:
        return None
    row_a = db.execute("SELECT id FROM lemma WHERE lang = ? AND text = ?", (lang, a)).fetchone()
    if row_a is None:
        return None
    row_b = db.execute("SELECT id FROM lemma WHERE lang = ? AND text = ?", (lang, b)).fetchone()
    if row_b is None:
        return None
    id_a, id_b = row_a[0], row_b[0]
    row = db.execute(
        "SELECT kind FROM relation WHERE a = ? AND b = ?",
        (min(id_a, id_b), max(id_a, id_b)),
    ).fetchone()
    return None if row is None else KIND_NAMES[row[0]]


def report_coverage(db: sqlite3.Connection, fixture: Path) -> None:
    pairs = json.loads(fixture.read_text(encoding="utf-8"))
    counts = Counter()
    for pair in pairs:
        lang = pair["lang"]
        answer = normalize(pair["answer"], lang)
        kind = "neither"
        for gloss in pair["accepted"][lang]:
            found = lookup_relation(db, lang, answer, normalize(gloss, lang))
            if found is not None:
                kind = found
                if kind == "synonym":
                    break
        counts[pair["label"], kind] += 1
    summaries = [
        f"{label} " + " / ".join(
            f"{counts[label, kind]} {kind}" for kind in ("synonym", "related", "neither")
        )
        for label in ("correct", "partial", "wrong")
    ]
    print("Fixture coverage: " + "; ".join(summaries))
    print(f"KPI_COUNT lexicon pairs={len(pairs)}")


def main() -> None:
    build_lexicon()
    with closing(sqlite3.connect(DATABASE)) as db:
        report_coverage(db, ANSWER_PAIRS)


if __name__ == "__main__":
    main()
