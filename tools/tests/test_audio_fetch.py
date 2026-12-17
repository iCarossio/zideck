import json
import sqlite3
from pathlib import Path

import pytest

from hanzi_tools import audio_fetch


@pytest.fixture
def recordings(tmp_path):
    """Stub recording bytes under 12 names from the pinned 64k tree."""
    checkout = tmp_path / "audio-cmn"
    names = {
        "syllabs": [
            "cmn-_m1.mp3", "cmn-a5.mp3", "cmn-hang2.mp3", "cmn-jv4.mp3", "cmn-lv4.mp3", "cmn-nv3.mp3",
            "cmn-shi4.mp3", "cmn-si4.mp3", "cmn-xing2.mp3",
        ],
        "hsk": [
            "cmn-一点儿.mp3", "cmn-朋友.mp3", "cmn-银行.mp3",
        ],
    }
    for kind, filenames in names.items():
        directory = checkout / "64k" / kind
        directory.mkdir(parents=True)
        for filename in filenames:
            (directory / filename).write_bytes(filename.encode("utf-8"))
    return checkout


@pytest.fixture
def content_db(tmp_path):
    db_path = tmp_path / "content.sqlite"
    schema = audio_fetch.config.TOOLS / "hanzi_tools/schema.sql"
    with sqlite3.connect(db_path) as db:
        db.executescript(schema.read_text(encoding="utf-8"))
        db.executemany(
            "INSERT INTO character VALUES (?, ?, ?, 1)",
            [(rank, char, rank) for rank, char in enumerate("的是事行啊女律四具姆", 1)],
        )
        db.executemany(
            "INSERT INTO pronunciation VALUES ('character', ?, ?, ?, ?, ?, ?, 'CC-CEDICT')",
            [
                (1, "standard", 0, "de5", "de", "syl/de5"),
                (2, "standard", 0, "shi4", "shì", "syl/shi4"),
                (2, "southern", 0, "si4", "sì", "syl/si4"),
                (3, "standard", 0, "shi4", "shì", "syl/shi4"),
                (3, "erhua", 0, "shi4 r5", "shì r", "var/erhua/事"),
                (4, "standard", 0, "xing2", "xíng", "syl/xing2"),
                (4, "standard", 1, "hang2", "háng", "syl/hang2"),
                (5, "standard", 0, "a5", "a", "syl/a5"),
                (6, "standard", 0, "nv3", "nǚ", "syl/nv3"),
                (7, "standard", 0, "lv4", "lǜ", "syl/lv4"),
                (8, "standard", 0, "si4", "sì", "syl/si4"),
                (9, "standard", 0, "ju4", "jù", "syl/ju4"),
                (10, "standard", 0, "m1", "m̄", "syl/m1"),
            ],
        )
        db.executemany(
            "INSERT INTO word (id, word, rank, is_card) VALUES (?, ?, ?, ?)",
            [
                (rank, word, rank, int(len(word) > 1))
                for rank, word in enumerate(("一", "一点", "一点儿", "朋友", "银行"), 1)
            ],
        )
    return db_path


@pytest.fixture
def manifest_path(tmp_path):
    manifest = tmp_path / "audio_manifest.json"
    pins = audio_fetch.read_pins(audio_fetch.AUDIO_MANIFEST)
    manifest.write_text(json.dumps({"pins": pins}), encoding="utf-8")
    return manifest


def test_mapping_manifest_and_idempotence(tmp_path, recordings, content_db, manifest_path):
    output = tmp_path / "Audio"
    pins = audio_fetch.read_pins(manifest_path)
    audio_fetch.map_recordings(content_db, recordings, manifest_path, output, pins)
    expected_keys = [
        "syl/a5", "syl/hang2", "syl/ju4", "syl/lv4", "syl/m1", "syl/nv3", "syl/shi4", "syl/si4",
        "syl/xing2", "word/一点儿", "word/朋友", "word/银行",
    ]
    assert json.loads(manifest_path.read_text(encoding="utf-8")) == {
        "pins": pins,
        "entries": dict.fromkeys(expected_keys, "audio-cmn"),
        "missing": {"syl": ["syl/de5", "var/erhua/事"], "word": ["word/一点"]},
    }
    files = sorted(output.glob("*/*.mp3"))
    assert {str(path.relative_to(output).with_suffix("")) for path in files} == set(expected_keys)
    for path in files:
        assert not path.is_symlink()
        filename = {"ju4.mp3": "jv4.mp3", "m1.mp3": "_m1.mp3"}.get(path.name, path.name)
        assert path.read_bytes() == f"cmn-{filename}".encode("utf-8")

    before = {path: path.stat().st_mtime_ns for path in [*files, manifest_path]}
    audio_fetch.map_recordings(content_db, recordings, manifest_path, output, pins)
    assert {path: path.stat().st_mtime_ns for path in before} == before


@pytest.mark.parametrize("aliases", [
    {"a5": "a0", "nv3": "nü3"},
    {"a5": "a", "lv4": "lu\u03084"},
])
def test_recording_filename_aliases(
    tmp_path, recordings, content_db, manifest_path, aliases
):
    # Derive alternate spellings from real fixture names.
    syllables = recordings / "64k/syllabs"
    for canonical, alternate in aliases.items():
        (syllables / f"cmn-{canonical}.mp3").rename(syllables / f"cmn-{alternate}.mp3")

    output = tmp_path / "Audio"
    pins = audio_fetch.read_pins(manifest_path)
    audio_fetch.map_recordings(content_db, recordings, manifest_path, output, pins)
    for canonical in aliases:
        assert (output / f"syl/{canonical}.mp3").read_bytes() == f"cmn-{canonical}.mp3".encode()


def test_audio_root_depends_on_pins(tmp_path, monkeypatch):
    monkeypatch.setattr(Path, "home", lambda: tmp_path)
    pins = audio_fetch.read_pins(audio_fetch.AUDIO_MANIFEST)
    differently_pinned = {**pins, "audio-cmn": "0" * 40}
    root = audio_fetch.audio_root(pins)
    assert root.parent == tmp_path / "Library/Caches/hanzi-audio"
    assert root != audio_fetch.audio_root(differently_pinned)
    assert len(root.name) == 64
