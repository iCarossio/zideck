"""Fetch pinned human recordings and map them to the deck's audio keys."""

from __future__ import annotations

import argparse
import filecmp
import hashlib
import json
import re
import shutil
import sqlite3
import subprocess
import tempfile
import unicodedata
from contextlib import closing
from pathlib import Path

from . import config

AUDIO_SOURCE = "audio-cmn"
AUDIO_REPOSITORY = "https://github.com/hugolpz/audio-cmn.git"
AUDIO_MANIFEST = config.CONTENT / "audio_manifest.json"
AUDIO_SOURCE_CACHE = config.CACHE / AUDIO_SOURCE


def read_pins(manifest_path: Path) -> dict[str, str]:
    pins = json.loads(manifest_path.read_text(encoding="utf-8"))["pins"]
    if not re.fullmatch(r"[0-9a-f]{40}", pins[AUDIO_SOURCE]):
        raise ValueError(f"{manifest_path}: {AUDIO_SOURCE} pin must be a full Git commit SHA")
    return pins


def audio_root(pins: dict[str, str]) -> Path:
    encoded = json.dumps(pins, sort_keys=True, separators=(",", ":")).encode("utf-8")
    return Path.home() / "Library/Caches/hanzi-audio" / hashlib.sha256(encoded).hexdigest()


def fetch_recordings(commit: str, cache: Path) -> Path:
    checkout = cache / commit
    if checkout.is_dir():
        return checkout

    cache.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix=".fetch-", dir=cache) as temp:
        staged = Path(temp) / "checkout"
        subprocess.run(["git", "init", "--quiet", str(staged)], check=True)
        git = ["git", "-C", str(staged)]
        subprocess.run(
            [*git, "fetch", "--quiet", "--depth=1", AUDIO_REPOSITORY, commit], check=True
        )
        subprocess.run([*git, "checkout", "--quiet", "--detach", commit], check=True)
        try:
            staged.rename(checkout)
        except OSError:
            if not checkout.is_dir():
                raise
    return checkout


def required_audio(db_path: Path) -> dict[str, dict[str, str]]:
    with closing(sqlite3.connect(f"{db_path.resolve().as_uri()}?mode=ro", uri=True)) as db:
        syllables = db.execute(
            "SELECT DISTINCT COALESCE(audio_key, 'syl/' || pinyin) AS playback_key, pinyin "
            "FROM pronunciation WHERE item_kind = 'character' ORDER BY playback_key"
        )
        words = db.execute("SELECT word FROM word WHERE is_card = 1 ORDER BY word")
        return {
            "syl": dict(syllables),
            "word": {f"word/{word}": word for (word,) in words},
        }


def syllable_filenames(pinyin: str) -> list[str]:
    spelling = unicodedata.normalize("NFC", pinyin).replace("ü", "v")
    if not re.fullmatch(r"[a-z]+[0-5]?", spelling):
        return []
    stem = spelling.rstrip("012345")
    tone = spelling[len(stem):]
    tones = ("5", "0", "") if tone in ("5", "0", "") else (tone,)
    stems = [stem]
    # Pinyin normally omits the umlaut after j, q, x and y. Upstream spells jù as jv4.
    if re.match(r"[jqxy][uv]", stem):
        stems.extend(f"{stem[0]}{vowel}{stem[2:]}" for vowel in "uvü")
    elif "v" in stem:
        stems.append(stem.replace("v", "ü"))
    # Upstream prefixes non-standard syllables such as m1 with an underscore.
    return [
        f"cmn-{prefix}{base}{digit}.mp3"
        for prefix in ("", "_")
        for digit in tones
        for base in dict.fromkeys(stems)
    ]


def copy_recording(source: Path, destination: Path, staged: Path) -> None:
    if (
        destination.is_file()
        and not destination.is_symlink()
        and filecmp.cmp(source, destination, shallow=False)
    ):
        return
    destination.parent.mkdir(parents=True, exist_ok=True)
    shutil.copy2(source, staged)
    staged.replace(destination)


def map_recordings(
    db_path: Path, checkout: Path, manifest_path: Path, output: Path, pins: dict[str, str]
) -> None:
    syllables = {
        unicodedata.normalize("NFC", path.name): path
        for path in (checkout / "64k/syllabs").iterdir()
        if path.name.startswith("cmn-") and path.suffix == ".mp3" and path.is_file()
    }
    words = {
        path.name: path
        for path in (checkout / "64k/hsk").iterdir()
        if path.name.startswith("cmn-") and path.suffix == ".mp3" and path.is_file()
    }
    entries: dict[str, str] = {}
    required = required_audio(db_path)
    missing: dict[str, list[str]] = {kind: [] for kind in required}
    output.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix=".copy-", dir=output.parent) as temp:
        staged = Path(temp) / "recording.mp3"
        for kind, keys in required.items():
            for key, text in keys.items():
                if kind == "syl":
                    source = next(
                        (syllables[name] for name in syllable_filenames(text) if name in syllables),
                        None,
                    )
                else:
                    source = words.get(f"cmn-{text}.mp3")
                if source is None:
                    missing[kind].append(key)
                    continue
                copy_recording(source, output / f"{key}.mp3", staged)
                entries[key] = AUDIO_SOURCE

    manifest = json.dumps(
        {"pins": pins, "entries": entries, "missing": missing},
        ensure_ascii=False,
        indent=2,
        sort_keys=True,
    ) + "\n"
    if not manifest_path.exists() or manifest_path.read_text(encoding="utf-8") != manifest:
        with tempfile.TemporaryDirectory(prefix=".manifest-", dir=manifest_path.parent) as temp:
            staged = Path(temp) / manifest_path.name
            staged.write_text(manifest, encoding="utf-8")
            staged.replace(manifest_path)

    for kind, keys in missing.items():
        found = len(required[kind]) - len(keys)
        print(f"{kind}: {found} found, {len(keys)} missing")


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--print-audio-root", action="store_true")
    args = parser.parse_args()
    pins = read_pins(AUDIO_MANIFEST)
    output = audio_root(pins)
    if args.print_audio_root:
        print(output)
        return

    checkout = fetch_recordings(pins[AUDIO_SOURCE], AUDIO_SOURCE_CACHE)
    map_recordings(config.CONTENT_DB, checkout, AUDIO_MANIFEST, output, pins)
    print(f"Audio cache: {output}")


if __name__ == "__main__":
    main()
