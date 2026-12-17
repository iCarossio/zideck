#!/usr/bin/env python3
"""Sample the content database for the HanziKit ContentStore tests."""

from __future__ import annotations

import argparse
import sqlite3
from contextlib import closing
from pathlib import Path
from tempfile import TemporaryDirectory

ROOT = Path(__file__).resolve().parents[1]
SOURCE = ROOT / "Content/content.sqlite"
OUTPUT = ROOT / "HanziKit/Tests/HanziKitTests/Fixtures/content_fixture.sqlite"
VARIANT_WORDS = ("垃圾", "朋友", "一点")


def make_fixture(source: Path, output: Path) -> None:
    source = source.resolve(strict=True)
    if source == output.resolve() or (output.exists() and source.samefile(output)):
        raise ValueError("Source and output must be different files")

    output.parent.mkdir(parents=True, exist_ok=True)
    with TemporaryDirectory(dir=output.parent) as directory:
        staged = Path(directory) / output.name
        with closing(sqlite3.connect(staged, uri=True)) as db:
            db.execute("ATTACH DATABASE ? AS source", (source.as_uri() + "?mode=ro",))
            db.execute("PRAGMA foreign_keys = ON")
            with db:
                # Read the schema and the sample in the same source snapshot.
                db.execute("BEGIN")
                version = db.execute("PRAGMA source.user_version").fetchone()[0]
                db.execute(f"PRAGMA main.user_version = {version}")
                for sql, in db.execute("""
                    SELECT sql FROM source.sqlite_schema
                    WHERE type = 'table' AND name NOT LIKE 'sqlite_%'
                    ORDER BY rowid
                """).fetchall():
                    db.execute(sql)

                examples = """
                    SELECT e.* FROM source.example_word AS e
                    JOIN source.character AS c ON c.id = e.character_id
                    WHERE c.rank <= 60
                """
                db.execute(f"""
                    CREATE TEMP TABLE selected_words AS
                    SELECT id FROM source.word WHERE rank <= 80 OR word IN (?, ?, ?)
                    UNION SELECT word_id FROM ({examples}) WHERE word_id IS NOT NULL
                """, VARIANT_WORDS)
                db.execute("""
                    INSERT INTO character
                    SELECT * FROM source.character
                    WHERE rank <= 60 OR id IN (
                        SELECT character_id FROM source.word_char
                        WHERE word_id IN (SELECT id FROM selected_words)
                    )
                    ORDER BY id
                """)
                db.execute("""
                    INSERT INTO category SELECT * FROM source.category WHERE id IN (
                        SELECT category FROM source.word WHERE id IN (SELECT id FROM selected_words)
                    ) ORDER BY id
                """)
                db.execute("""
                    INSERT INTO word SELECT * FROM source.word
                    WHERE id IN (SELECT id FROM selected_words) ORDER BY id
                """)
                for table in ("word_char", "sentence"):
                    db.execute(f"""
                        INSERT INTO {table} SELECT * FROM source.{table}
                        WHERE word_id IN (SELECT id FROM selected_words) ORDER BY rowid
                    """)
                for table in ("pronunciation", "gloss"):
                    db.execute(f"""
                        INSERT INTO {table} SELECT * FROM source.{table}
                        WHERE (item_kind = 'character' AND item_id IN (SELECT id FROM main.character))
                           OR (item_kind = 'word' AND item_id IN (SELECT id FROM main.word))
                        ORDER BY rowid
                    """)
                db.execute(f"INSERT INTO example_word {examples} ORDER BY e.character_id, e.position")
                db.execute("INSERT INTO meta SELECT * FROM source.meta ORDER BY key")
                for key, query in (
                    ("character_count", "SELECT count(*) FROM character"),
                    ("word_count", "SELECT count(*) FROM word"),
                    ("word_card_count", "SELECT count(*) FROM word WHERE is_card = 1"),
                ):
                    db.execute(f"UPDATE meta SET value = ({query}) WHERE key = ?", (key,))

                if db.execute("PRAGMA main.foreign_key_check").fetchone() is not None:
                    raise ValueError("Fixture has a broken foreign key")

            db.execute("DETACH DATABASE source")
            db.execute("VACUUM")
        staged.replace(output)


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--source", type=Path, default=SOURCE)
    parser.add_argument("--output", type=Path, default=OUTPUT)
    args = parser.parse_args()
    make_fixture(args.source, args.output)


if __name__ == "__main__":
    main()
