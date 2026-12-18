from __future__ import annotations

import sqlite3
import unicodedata
from contextlib import closing
from shutil import copyfile

import pytest

from hanzi_tools import config, tokens


def test_shipped_sentence_tokens_round_trip_and_resolve(tmp_path):
    rebuilt = tmp_path / "content.sqlite"
    copyfile(config.CONTENT_DB, rebuilt)

    uri = f"{config.CONTENT_DB.as_uri()}?mode=ro"
    with closing(sqlite3.connect(rebuilt)) as db, closing(sqlite3.connect(uri, uri=True)) as shipped:
        with db:
            db.execute("DELETE FROM sentence_token")
        tokens.build_tokens(rebuilt)
        token_query = "SELECT * FROM sentence_token ORDER BY word_id, position"
        assert db.execute(token_query).fetchall() == shipped.execute(token_query).fetchall()
        sentences = db.execute("""
            SELECT s.word_id, s.hanzi, w.word FROM sentence AS s JOIN word AS w ON w.id = s.word_id
        """).fetchall()
        words = dict(db.execute("SELECT id, word FROM word WHERE is_card = 1"))
        characters = dict(db.execute("SELECT id, char FROM character"))

        assert sentences
        for word_id, hanzi, card_word in sentences:
            rows = db.execute("""
                SELECT position, start, text, item_kind, item_id
                FROM sentence_token WHERE word_id = ? ORDER BY position
            """, (word_id,)).fetchall()
            assert "".join(row[2] for row in rows) == hanzi
            assert any(row[2:] == (card_word, "word", word_id) for row in rows)

            offset = 0
            for index, (position, start, text, kind, item_id) in enumerate(rows):
                assert (position, start) == (index, offset)
                if any(unicodedata.category(char).startswith("P") for char in text):
                    assert (len(text), kind, item_id) == (1, "punctuation", None)
                elif len(text) == 1:
                    assert (kind, characters[item_id]) == ("character", text)
                else:
                    assert (kind, words[item_id]) == ("word", text)
                offset += len(text)


@pytest.mark.parametrize(("card_word", "hanzi", "expected"), [
    ("委员", "他是这个委员会的委员。", "他 是 这个 委员会 的 委员 。"),
    ("一边", "他一边走一边说。", "他 一边 走 一边 说 。"),
    ("要么", "要么走，要么留下。", "要么 走 ， 要么 留下 。"),
    ("指挥", "他负责指挥部队。", "他 负责 指挥 部队 。"),
])
def test_sentence_token_boundaries(card_word, hanzi, expected):
    with closing(sqlite3.connect(f"{config.CONTENT_DB.as_uri()}?mode=ro", uri=True)) as db:
        rows = db.execute("""
            SELECT t.text FROM sentence_token AS t
            JOIN word AS w ON w.id = t.word_id
            JOIN sentence AS s ON s.word_id = t.word_id
            WHERE w.word = ? AND s.hanzi = ? ORDER BY t.position
        """, (card_word, hanzi)).fetchall()
    assert [text for text, in rows] == expected.split()
