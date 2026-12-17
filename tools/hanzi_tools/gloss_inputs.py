"""Generate the immutable translation inputs from the ranked content database."""

from __future__ import annotations

import argparse
import csv
import json
import re
import sqlite3
import sys
from bisect import bisect_right
from collections import defaultdict
from collections.abc import Sequence
from contextlib import closing
from dataclasses import dataclass
from operator import itemgetter
from pathlib import Path
from tempfile import TemporaryDirectory

from . import config, sources

GLOSS_DIR = config.CONTENT / "gloss"
INPUTS_DIR = GLOSS_DIR / "inputs"
MANIFEST_COLUMNS = ("kind", "item", "rank", "file")
INPUT_COLUMNS = ("rank", "item", "pinyin", "en", "fr")
VOCAB_COLUMNS = ("allowed_vocab_added", "allowed_through_rank")
COMMON_WORD_RANK = 500
SENTENCE_WORD_RANK_MAX = 8000
DICTIONARY_META_KEY = "merge_gloss.cc_cedict"
CFDICT = config.SourceSpec(
    name="cfdict",
    url="https://chine.in/assets/cfdict/cfdict.u8",
    filename="cfdict-2024-12-14.u8",
    sha256="124d87f0fc2aed305e42ec3794584fa62bf00df9ed0aac45b950aba518795e75",
    encoding="utf-8-sig",
)
CFDICT_ROW = re.compile(r"([^ \t]+)[ \t]+([^ \t]+)[ \t]+\[[^\]]+\][ \t]+/(.*)/")


@dataclass(frozen=True)
class Target:
    kind: str
    item: str
    rank: int

    @property
    def shard(self) -> str:
        prefix, size = ("chars", 500) if self.kind == "character" else ("words", 600)
        start = ((self.rank - 1) // size) * size + 1
        return f"{prefix}-{start:04d}"

    @property
    def allowed_through_rank(self) -> int:
        return max(COMMON_WORD_RANK, self.rank - 1)


def open_content(path: Path) -> sqlite3.Connection:
    return sqlite3.connect(f"{path.resolve().as_uri()}?mode=ro", uri=True)


def read_targets(db: sqlite3.Connection) -> dict[Target, int]:
    return {
        Target(kind, item, rank): item_id
        for kind, item, rank, item_id in db.execute(
            """
            SELECT 'character', char, rank, id FROM character
            UNION ALL
            SELECT 'word', word, rank, id FROM word WHERE is_card = 1 AND rank <= ?
            ORDER BY 1, 3
            """,
            (config.GLOSS_WORD_RANK_MAX,),
        )
    }


def read_word_ranks(db: sqlite3.Connection) -> dict[str, int]:
    return dict(db.execute(
        "SELECT word, rank FROM word WHERE rank <= ? ORDER BY rank",
        (SENTENCE_WORD_RANK_MAX,),
    ))


def read_dictionary_glosses(db: sqlite3.Connection) -> defaultdict[tuple[str, int], list[str]]:
    """Read the original English glosses in dictionary order, including after a merge."""
    english = defaultdict(list)
    for kind, item_id, gloss in db.execute(
        "SELECT item_kind, item_id, text FROM gloss "
        "WHERE lang = 'en' ORDER BY item_kind, item_id, position"
    ):
        english[kind, item_id].append(gloss)
    stored = db.execute("SELECT value FROM meta WHERE key = ?", (DICTIONARY_META_KEY,)).fetchone()
    if stored is not None:
        english.update(((kind, item_id), texts) for kind, item_id, texts in json.loads(stored[0]))
    return english


def load_cfdict(path: Path | None = None) -> dict[str, tuple[str, ...]]:
    """Load French glosses by simplified headword, preserving source order."""
    if path is None:
        path = sources.fetch(CFDICT.name, sources={CFDICT.name: CFDICT})
    entries = defaultdict(list)
    with path.open(encoding=CFDICT.encoding) as file:
        for line_num, line in enumerate(file, 1):
            line = line.strip()
            if not line or line.startswith("#"):
                continue
            match = CFDICT_ROW.fullmatch(line)
            if match is None:
                raise ValueError(f"{path}:{line_num}: malformed CFDICT record")
            _, simplified, glosses = match.groups()
            entries[simplified].extend(gloss.strip() for gloss in glosses.split("/") if gloss.strip())
    return {item: tuple(dict.fromkeys(glosses)) for item, glosses in entries.items()}


def _write_tsv(path: Path, columns: Sequence[str], rows: Sequence[Sequence[object]]) -> None:
    with path.open("w", encoding="utf-8", newline="") as file:
        writer = csv.writer(file, delimiter="\t", lineterminator="\n", quotechar=None)
        writer.writerow(columns)
        writer.writerows(rows)


def generate(database: Path, output_dir: Path, french: dict[str, tuple[str, ...]]) -> None:
    with closing(open_content(database)) as db:
        targets = read_targets(db)
        vocabulary = list(read_word_ranks(db).items())
        pinyin = defaultdict(list)
        english = read_dictionary_glosses(db)
        for kind, item_id, reading in db.execute(
            "SELECT item_kind, item_id, pinyin FROM pronunciation "
            "WHERE variety = 'standard' ORDER BY item_kind, item_id, position"
        ):
            pinyin[kind, item_id].append(reading)

    if not targets:
        raise ValueError("content database has no translation targets")

    rows = defaultdict(list)
    vocabulary_end = defaultdict(int)
    manifest = []
    for target, item_id in targets.items():
        key = (target.kind, item_id)
        if not pinyin[key] or not english[key]:
            raise ValueError(f"{target.kind} {target.item}: missing pinyin or English glosses")
        fields = [target.rank, target.item, pinyin[key], english[key], french.get(target.item, ())]
        if target.kind == "word":
            end = target.allowed_through_rank
            end_index = bisect_right(vocabulary, end, key=itemgetter(1))
            prior_end = vocabulary_end[target.shard]
            added = [word for word, _ in vocabulary[prior_end:end_index]]
            fields.extend((added, end))
            vocabulary_end[target.shard] = end_index
        rows[target.shard].append(
            [json.dumps(field, ensure_ascii=False) if isinstance(field, (list, tuple)) else field
             for field in fields]
        )
        manifest.append((target.kind, target.item, target.rank, f"{target.shard}.tsv"))

    output_dir.mkdir(parents=True, exist_ok=True)
    with TemporaryDirectory(dir=output_dir) as temporary:
        staging = Path(temporary)
        for shard, shard_rows in rows.items():
            columns = INPUT_COLUMNS + VOCAB_COLUMNS if shard.startswith("words-") else INPUT_COLUMNS
            _write_tsv(staging / f"{shard}.tsv", columns, shard_rows)
        _write_tsv(staging / "MANIFEST.tsv", MANIFEST_COLUMNS, manifest)
        for name in (*[f"{shard}.tsv" for shard in rows], "MANIFEST.tsv"):
            (staging / name).replace(output_dir / name)


def main(argv: Sequence[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--database", type=Path, default=config.CONTENT_DB)
    parser.add_argument("--output-dir", type=Path, default=INPUTS_DIR)
    args = parser.parse_args(argv)
    try:
        generate(args.database, args.output_dir, load_cfdict())
    except (OSError, sqlite3.Error, ValueError, csv.Error) as error:
        print(f"failure: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
