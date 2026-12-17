"""Offline tests for the WordNet lexicon builder."""

from __future__ import annotations

import gzip
import io
import json
import sqlite3
import tarfile
from contextlib import closing
from datetime import date
from pathlib import Path

import pytest

from hanzi_tools import config, lexicon, sources

FIXTURES = Path(__file__).parent / "fixtures" / "lexicon"


@pytest.mark.parametrize(
    ("lang", "text", "expected"),
    [
        ("en", '  “To   the  CAFE\u0301!”  ', "cafe"),
        ("en", "An automobile.", "automobile"),
        ("en", "A motor-car", "motorcar"),
        ("fr", "L’ÉCOLE !", "ecole"),
        ("fr", " l' école ", "ecole"),
        ("fr", "Se   réveiller", "reveiller"),
        ("fr", "S’HABILLER", "habiller"),
        ("fr", "Les  VÉHICULES", "vehicules"),
        ("fr", "L’eau-de-vie", "eaudevie"),
        ("es", "¡El ÁRBOL!", "arbol"),
        ("es", "Las   NIÑAS.", "ninas"),
        ("es", "¿Una canción?", "cancion"),
        ("es", "el", ""),
    ],
)
def test_normalization(lang: str, text: str, expected: str) -> None:
    assert lexicon.normalize(text, lang) == expected


@pytest.mark.parametrize(
    ("text", "expected"),
    [
        ("a", "a"),
        ("the", "the"),
        ("le", "le"),
        ("se", "se"),
        ("el", "el"),
        ("CAFÉ!", "cafe"),
        ("aujourd'hui", "aujourdhui"),
    ],
)
def test_clean_unicode(text: str, expected: str) -> None:
    assert lexicon.clean_unicode(text) == expected


def fixture_sources(tmp_path: Path) -> Path:
    """Package the upstream XML excerpts under local URLs accepted by the source fetcher."""
    records = tmp_path / "sources"
    records.mkdir()
    for name in lexicon.SOURCE_NAMES:
        record_path = config.CONTENT_SOURCES / f"{name}.json"
        record = json.loads(record_path.read_text(encoding="utf-8"))
        xml = FIXTURES / f"{name}.xml"
        if name == "oewn":
            asset = tmp_path / "oewn.xml.gz"
            asset.write_bytes(gzip.compress(xml.read_bytes()))
        else:
            asset = tmp_path / f"{name}.tar.xz"
            with tarfile.open(asset, "w:xz") as archive:
                archive.add(xml, arcname=f"{name}/{name}.xml")
                quote = record["licence_evidence"]["quote"].encode("ascii")
                notice = tarfile.TarInfo(f"{name}/LICENSE")
                notice.size = len(quote)
                archive.addfile(notice, io.BytesIO(quote))
        record.update(url=asset.as_uri(), sha256=sources.sha256_file(asset))
        (records / record_path.name).write_text(json.dumps(record), encoding="utf-8")
    return records


def test_build_relations_frequency_and_meta(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    frequencies = {
        "en": [
            "auto", "car", "motor", "vehicle", "carriage", "rental",
            "in", "a", "flash", "instantaneously", "the", "end", "at", "last",
        ],
        "fr": ["auto", "voiture", "limousine", "véhicule", "à", "moteur", "absolu", "pur", "infini"],
        "es": [
            "automóvil", "coche", "limusina", "vehículo", "de", "motor",
            "absoluto", "puro", "infinito",
        ],
    }

    def top_words(lang: str, limit: int) -> list[str]:
        assert limit == 50_000
        return frequencies[lang]

    monkeypatch.setattr(lexicon, "top_n_list", top_words)
    db_path = tmp_path / "lexicon.sqlite"
    lexicon.build_lexicon(db_path, sources_dir=fixture_sources(tmp_path), cache_dir=tmp_path / "cache")
    with closing(sqlite3.connect(db_path)) as db:
        raw_relations = db.execute("SELECT a, b, kind FROM relation").fetchall()
        assert all(a < b and kind in {1, 2} for a, b, kind in raw_relations)

        rows = set(
            db.execute(
                """
                SELECT la.lang, la.text, lb.text, r.kind
                FROM relation r
                JOIN lemma la ON la.id = r.a
                JOIN lemma lb ON lb.id = r.b
                """
            )
        )
        assert len(rows) == len(raw_relations)
        cross_lang = db.execute(
            """
            SELECT COUNT(*)
            FROM relation r
            JOIN lemma la ON la.id = r.a
            JOIN lemma lb ON lb.id = r.b
            WHERE la.lang != lb.lang
            """
        ).fetchone()[0]
        assert cross_lang == 0

        expected = {
            ("en", "auto", "car", lexicon.KIND_SYNONYM),
            ("en", "auto", "motor vehicle", lexicon.KIND_RELATED),
            ("en", "car", "motor vehicle", lexicon.KIND_RELATED),
            ("en", "in a flash", "instantaneously", lexicon.KIND_SYNONYM),
            ("en", "at last", "in the end", lexicon.KIND_SYNONYM),
            ("fr", "auto", "voiture", lexicon.KIND_SYNONYM),
            ("fr", "auto", "limousine", lexicon.KIND_RELATED),
            ("fr", "auto", "vehicule a moteur", lexicon.KIND_RELATED),
            ("fr", "limousine", "voiture", lexicon.KIND_RELATED),
            ("fr", "vehicule a moteur", "voiture", lexicon.KIND_RELATED),
            ("fr", "absolu", "pur", lexicon.KIND_SYNONYM),
            ("fr", "absolu", "infini", lexicon.KIND_RELATED),
            ("fr", "infini", "pur", lexicon.KIND_RELATED),
            ("es", "automovil", "coche", lexicon.KIND_SYNONYM),
            ("es", "automovil", "limusina", lexicon.KIND_RELATED),
            ("es", "automovil", "vehiculo de motor", lexicon.KIND_RELATED),
            ("es", "coche", "limusina", lexicon.KIND_RELATED),
            ("es", "coche", "vehiculo de motor", lexicon.KIND_RELATED),
            ("es", "absoluto", "puro", lexicon.KIND_SYNONYM),
            ("es", "absoluto", "infinito", lexicon.KIND_RELATED),
            ("es", "infinito", "puro", lexicon.KIND_RELATED),
        }
        assert rows == expected

        # Symmetric lookups through lemma IDs (a = min(id1, id2), b = max(id1, id2))
        assert lexicon.lookup_relation(db, "en", "auto", "car") == "synonym"
        assert lexicon.lookup_relation(db, "en", "car", "auto") == "synonym"
        assert lexicon.lookup_relation(db, "en", "motor vehicle", "car") == "related"
        assert lexicon.lookup_relation(db, "en", "car", "rental") is None
        assert lexicon.lookup_relation(db, "en", "car", "car") is None

        # Multiword lemmas containing articles survive wordfreq filtering
        assert lexicon.lookup_relation(db, "en", "in a flash", "instantaneously") == "synonym"
        assert lexicon.lookup_relation(db, "en", "in the end", "at last") == "synonym"

        # Real adjective satellite edge (-s in omw-en aligned by ILI to -a in omw-fr and omw-es)
        assert lexicon.lookup_relation(db, "fr", "absolu", "infini") == "related"
        assert lexicon.lookup_relation(db, "fr", "infini", "pur") == "related"
        assert lexicon.lookup_relation(db, "es", "absoluto", "infinito") == "related"
        assert lexicon.lookup_relation(db, "es", "infinito", "puro") == "related"

        meta = dict(db.execute("SELECT key, value FROM meta"))
        assert date.fromisoformat(meta["build_date"])
        assert meta["vocabulary_limit"] == "50000"
        assert meta["wordfreq_version"] == "3.1.1"
        assert meta["source.oewn.revision"] == "2024"
        for name in ("omw-en", "omw-fr", "omw-es"):
            assert meta[f"source.{name}.revision"] == "2.0"
            assert meta[f"source.{name}.notice"]
        for lang in frequencies:
            lemma_count = db.execute("SELECT COUNT(*) FROM lemma WHERE lang = ?", (lang,)).fetchone()[0]
            assert int(meta[f"counts.{lang}.lemmas"]) == lemma_count
            for kind_name, kind_code in (("synonym", lexicon.KIND_SYNONYM), ("related", lexicon.KIND_RELATED)):
                assert int(meta[f"counts.{lang}.{kind_name}"]) == sum(
                    row[0] == lang and row[3] == kind_code for row in rows
                )
        assert meta["counts.en.lemmas"] == "8"


@pytest.mark.parametrize("shipped", [True, False])
def test_non_commercial_source_fails_before_download(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, shipped: bool
) -> None:
    records = fixture_sources(tmp_path)
    record_path = records / "omw-fr.json"
    record = json.loads(record_path.read_text(encoding="utf-8"))
    record.update(shipped=shipped, non_commercial=True)
    record_path.write_text(json.dumps(record), encoding="utf-8")

    def fail_fetch(*args: object, **kwargs: object) -> None:
        pytest.fail("A failed licence check must prevent all downloads")

    monkeypatch.setattr(sources, "fetch", fail_fetch)
    db_path = tmp_path / "lexicon.sqlite"
    with pytest.raises(ValueError, match=r"omw-fr.json: .*non_commercial"):
        lexicon.build_lexicon(db_path, sources_dir=records)
    assert not db_path.exists()
