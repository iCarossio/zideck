"""Populate the pinned audio cache and record the results of offline recognition."""

from __future__ import annotations

import argparse
import hashlib
import json
import multiprocessing
import random
import re
import shutil
import sqlite3
import subprocess
import tempfile
from collections import Counter
from concurrent.futures import ProcessPoolExecutor, ThreadPoolExecutor
from contextlib import closing
from dataclasses import dataclass
from itertools import batched
from pathlib import Path

from pypinyin import Style, lazy_pinyin

from . import asr_check, audio_fetch, config, tts

SOUTHERN_EXCEPTION = (
    "ANT-2537 did not establish reliable forcing for southern word variants."
)
LEGACY_RENDER = {
    "version": 1,
    "model": tts.MODEL,
    "revision": tts.MODEL_REVISION,
    "voice": tts.VOICE,
    "recogniser": asr_check.MODEL,
    "recogniser_revision": asr_check.MODEL_REVISION,
    "recogniser_version": asr_check.RECOGNISER_VERSION,
}
TONELESS_RENDER = {**LEGACY_RENDER, "version": 2}
FALLBACK_VOICES = ("zf_002", "zm_011")
RENDER = {**TONELESS_RENDER, "version": 3, "fallback_voices": list(FALLBACK_VOICES)}
RETRY_SPEEDS = (0.90, 0.80, 0.95)
ASR_FAILED = "asr-failed"


@dataclass(frozen=True)
class Track:
    key: str
    category: str
    text: str
    pinyin: str

    @property
    def reference(self) -> dict[str, str]:
        return {"category": self.category, "text": self.text, "pinyin": self.pinyin}


def inventory(db: sqlite3.Connection) -> tuple[dict[str, Track], dict[str, str], dict[str, str]]:
    tracks = {}
    aliases = {}
    exceptions = {}
    missing = db.execute(
        "SELECT c.char FROM character c WHERE NOT EXISTS (SELECT 1 FROM pronunciation p "
        "WHERE p.item_kind='character' AND p.item_id=c.id AND p.variety='standard') LIMIT 1"
    ).fetchone()
    if missing:
        raise ValueError(f"{missing[0]}: missing standard pronunciation")
    for char, reading, playback in db.execute(
        "SELECT c.char, p.pinyin, p.audio_key FROM character c "
        "JOIN pronunciation p ON p.item_kind='character' AND p.item_id=c.id ORDER BY c.rank, "
        "p.variety <> 'standard', p.variety, p.position"
    ):
        if not playback:
            raise ValueError(f"{char}: missing playback key for {reading}")
        canonical = "syl/" + "-".join(asr_check.numbered_pinyin(reading))
        text = char + ("儿" if reading.endswith(" r5") else "")
        tracks.setdefault(canonical, Track(canonical, "syllable", text, reading))
        if playback != canonical:
            aliases[playback] = canonical
    for word, reading, playback in db.execute(
        "SELECT w.word, p.pinyin, p.audio_key FROM word w LEFT JOIN pronunciation p "
        "ON p.item_kind='word' AND p.item_id=w.id AND p.variety='standard' AND p.position=0 "
        "WHERE w.is_card=1 ORDER BY w.rank"
    ):
        key = f"word/{word}"
        if not reading or playback != key:
            raise ValueError(f"{word}: missing standard pronunciation or invalid playback key")
        tracks[key] = Track(key, "word", word, reading)
    for word_id, word, text, reading in db.execute(
        "SELECT s.word_id, w.word, s.hanzi, s.pinyin_marks FROM sentence s "
        "LEFT JOIN word w ON w.id=s.word_id AND w.is_card=1 ORDER BY w.rank"
    ):
        if word is None:
            raise ValueError(f"Sentence {word_id}: missing word card")
        key = f"sent/{word}"
        tracks[key] = Track(key, "sentence", text, reading)
    for word, variety, reading, key in db.execute(
        "SELECT w.word, p.variety, p.pinyin, p.audio_key FROM pronunciation p "
        "JOIN word w ON p.item_id=w.id WHERE p.item_kind='word' AND p.variety <> 'standard' "
        "ORDER BY w.rank, p.variety, p.position"
    ):
        if not key:
            raise ValueError(f"{word}: missing playback key for {variety}")
        if variety == "southern":
            exceptions[key] = SOUTHERN_EXCEPTION
        else:
            text = word + ("儿" if variety == "erhua" and not word.endswith("儿") else "")
            tracks[key] = Track(key, variety, text, reading)
    return tracks, aliases, exceptions


def generation_plan(tracks: dict[str, Track], human: dict[str, str]) -> list[Track]:
    return [track for key, track in tracks.items() if human.get(key) != audio_fetch.AUDIO_SOURCE]


def digest(path: Path) -> str:
    with path.open("rb") as file:
        return hashlib.file_digest(file, "sha256").hexdigest()


def human_path(root: Path, key: str) -> Path:
    return tts.audio_path(root, key).with_suffix(".mp3")


def human_inventory(db_path: Path, root: Path, manifest: dict) -> dict:
    entries, pins = manifest["entries"], manifest["pins"]
    missing = manifest.get("human_missing", manifest["missing"])
    required = audio_fetch.required_audio(db_path)
    known = set(entries).union(*(set(keys) for keys in missing.values()))
    if (known == {key for group in required.values() for key in group}
            and all(source == audio_fetch.AUDIO_SOURCE and human_path(root, key).is_file()
                    for key, source in entries.items())):
        return {"entries": entries, "human_missing": missing, "pins": pins}
    checkout = audio_fetch.fetch_recordings(pins[audio_fetch.AUDIO_SOURCE], audio_fetch.AUDIO_SOURCE_CACHE)
    with tempfile.TemporaryDirectory(prefix="human-audio-", dir=config.CACHE) as directory:
        path = Path(directory) / "manifest.json"
        audio_fetch.map_recordings(db_path, checkout, path, root, pins)
        mapped = json.loads(path.read_text(encoding="utf-8"))
        mapped["human_missing"] = mapped.pop("missing")
        return mapped


def write_manifest(path: Path, manifest: dict) -> None:
    content = json.dumps(manifest, ensure_ascii=False, indent=2, sort_keys=True) + "\n"
    if path.read_text(encoding="utf-8") != content:
        with tempfile.TemporaryDirectory(prefix=".manifest-", dir=path.parent) as directory:
            staged = Path(directory) / path.name
            staged.write_text(content, encoding="utf-8")
            staged.replace(path)


def reusable(track: Track, result: dict, path: Path, legacy: bool) -> bool:
    if (result.get("reference") != track.reference or result.get("source") != "kokoro"
            or result.get("voice") not in (tts.VOICE, *FALLBACK_VOICES)
            or not isinstance(result.get("transcript"), str)):
        return False
    valid_file = path.is_file() and not path.is_symlink() and digest(path) == result.get("sha256")
    if legacy or result.get("status") == "passed":
        return valid_file
    return result.get("status") == "failed"


def toneless_matches(transcript: str, reading: str) -> bool:
    expected = asr_check.numbered_pinyin(reading)
    phrases = asr_check._transcript_phrases(transcript)
    characters = "".join(phrases)
    heard = tuple(
        syllable for phrase in phrases
        for syllable in lazy_pinyin(phrase, style=Style.TONE3, neutral_tone_with_five=True,
                                    errors=lambda _: [""])
    )
    if not expected or len(expected) != len(heard) or len(heard) != len(characters):
        return False
    if not all(re.fullmatch(r"[a-z]+[1-5]", syllable) for syllable in expected + heard):
        return False
    # The DB writes a rhotic suffix as r5 and the transcript spells it 儿.
    return all(
        actual[:-1] == target[:-1] or (index > 0 and char == "儿" and
                                     target == "r5" and actual[:-1] == "er")
        for index, (char, actual, target) in enumerate(zip(characters, heard, expected, strict=True))
    )


def scores(track: Track, transcript: str, tone_passed: bool) -> dict[str, str]:
    return {
        "status": "passed" if toneless_matches(transcript, track.pinyin) else "failed",
        "tone_status": "passed" if tone_passed else "failed",
        "transcript": transcript,
    }


def regrade(track: Track, result: dict) -> dict:
    attempts = [
        {**attempt, **scores(track, attempt["transcript"], attempt["status"] == "passed")}
        if "transcript" in attempt else attempt
        for attempt in result["attempts"]
    ]
    return {**result, **scores(track, result["transcript"], result["status"] == "passed"),
            "attempts": attempts, "take_count": len(attempts), "retry_takes": 0}


def recognition(track: Track, path: Path, checker: ProcessPoolExecutor) -> tuple[bool, str]:
    text = track.text if track.category in {"word", "sentence"} else None
    return checker.submit(asr_check.check, path, track.pinyin, intended_text=text).result()


def fallback_takes(result: dict, voice: str) -> int:
    return sum(attempt.get("voice") == voice for attempt in result["attempts"])


def remaining_takes(result: dict) -> bool:
    return (result["retry_takes"] < len(RETRY_SPEEDS)
            or any(fallback_takes(result, voice) < len(RETRY_SPEEDS) for voice in FALLBACK_VOICES))


def generate(track: Track, path: Path, homophones: dict[str, str], synthesize, check,
             previous: dict | None = None) -> dict:
    forced = track.category not in {"word", "sentence", "erhua"}
    try:
        substitute = tts.homophone_text(track.pinyin, homophones)
    except KeyError:
        substitute = track.text
    # Slow the delivery across retries and try homophone phrasing while keeping
    # the reference syllables. Keep explicitly forced variants on surface tones.
    retries = (
        (track.text, forced, 2541, RETRY_SPEEDS[0]),
        (substitute, forced, 2542, RETRY_SPEEDS[1]),
        (substitute, True, 2543, RETRY_SPEEDS[2]),
    )
    if previous is None:
        result = {"source": "kokoro", "voice": tts.VOICE, "reference": track.reference,
                  "status": "failed", "tone_status": "failed", "transcript": "", "attempts": [],
                  "retry_takes": 0}
    else:
        result = {**previous, "attempts": list(previous["attempts"])}
    attempts = [(tts.VOICE, *retry) for retry in retries[result["retry_takes"]:]]
    if previous is None:
        attempts.insert(0, (tts.VOICE, track.text, forced, 2537, 1.0))
    for voice in FALLBACK_VOICES:
        attempts.extend((voice, *retry) for retry in retries[fallback_takes(result, voice):])

    path.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="render-", dir=config.CACHE) as directory:
        staged = Path(directory) / "clip.m4a"
        for voice, text, surface, seed, speed in attempts:
            trial = {"voice": voice, "text": text, "seed": seed, "surface": surface, "speed": speed}
            result["attempts"].append(trial)
            if voice == tts.VOICE and seed != 2537:
                result["retry_takes"] += 1
            try:
                synthesize(
                    text, staged, voice, track.pinyin if surface else None,
                    lexical_pinyin=None if surface else track.pinyin, seed=seed, speed=speed,
                )
                passed, transcript = check(track, staged)
            except (ValueError, subprocess.CalledProcessError) as error:
                trial["error"] = str(error)
                continue
            assessment = scores(track, transcript, passed)
            trial.update(assessment)
            result.update(assessment, voice=voice)
            if trial["status"] == "passed":
                result["sha256"] = digest(staged)
                staged.replace(path)
                break
    if result["status"] == "passed":
        result.pop("reason", None)
    else:
        result.pop("sha256", None)
        result["reason"] = ASR_FAILED
    result["take_count"] = len(result["attempts"])
    return result


def publish_aliases(root: Path, aliases: dict[str, str]) -> None:
    for key, target in aliases.items():
        source = tts.audio_path(root, target)
        path = tts.audio_path(root, key)
        if not source.is_file():
            path.unlink(missing_ok=True)
        elif not path.is_file() or path.is_symlink() or digest(path) != digest(source):
            path.parent.mkdir(parents=True, exist_ok=True)
            with tempfile.TemporaryDirectory(prefix="alias-", dir=config.CACHE) as directory:
                staged = Path(directory) / path.name
                shutil.copyfile(source, staged)
                staged.replace(path)


def excluded_neutral_syllable(key: str) -> bool:
    return key.startswith("syl/") and key.endswith("5")


def omitted_keys(failed: dict, aliases: dict[str, str]) -> set[str]:
    return set(failed) | {key for key, target in aliases.items() if target in failed}


def totals(manifest: dict) -> dict:
    counts = {}
    overall = Counter()
    tone = Counter()
    for key, result in manifest["generated"].items():
        category = result["reference"]["category"]
        count = counts.setdefault(category, Counter())
        count[result["status"]] += 1
        count[f"tone_{result['tone_status']}"] += 1
        if not excluded_neutral_syllable(key):
            overall[result["status"]] += 1
            tone[result["tone_status"]] += 1
    return {
        "human": len(manifest["entries"]),
        "asr": dict(overall),
        "asr_tone": dict(tone),
        "generated": {category: dict(count) for category, count in sorted(counts.items())},
        "aliases": len(manifest["aliases"]),
        "exceptions": len(manifest["exceptions"]),
        "asr_failed": dict(sorted(Counter(
            result["reference"]["category"] for result in manifest["asr_failed"].values()
        ).items())),
    }


def build(db_path: Path, manifest_path: Path, root: Path, check, *, synthesize=None) -> int:
    previous = json.loads(manifest_path.read_text(encoding="utf-8"))
    manifest = human_inventory(db_path, root, previous)
    with closing(sqlite3.connect(f"{db_path.resolve().as_uri()}?mode=ro", uri=True)) as db:
        tracks, aliases, exceptions = inventory(db)
        homophones = tts.ranked_homophones(db)
    homophones["r5"] = "儿"
    planned = generation_plan(tracks, manifest["entries"])
    legacy = previous.get("render") == LEGACY_RENDER
    compatible = legacy or previous.get("render") in (TONELESS_RENDER, RENDER)
    old_results = ({**previous.get("generated", {}), **previous.get("asr_failed", {}),
                    **previous.get("asr_pending", {})}
                   if compatible else {})
    generated = {}
    failed = {}
    pending = []
    for track in planned:
        old = old_results.get(track.key, {})
        if not reusable(track, old, tts.audio_path(root, track.key), legacy):
            pending.append((track, None))
            continue
        old = regrade(track, old) if legacy else old
        if previous.get("render") != RENDER:
            old = {**old, "attempts": [{"voice": tts.VOICE, **attempt} for attempt in old["attempts"]]}
        if old["status"] == "passed":
            generated[track.key] = old
        elif remaining_takes(old):
            pending.append((track, old))
        else:
            failed[track.key] = old
    manifest.update(render=RENDER, generated=generated, asr_failed=failed,
                    aliases=aliases, exceptions=exceptions)
    manifest["human_review"] = {
        "default": "not_checked", "categories": {"word": "word", "syl": "syllable"},
        "samples": previous.get("human_review", {}).get("samples", {}) if compatible else {},
    }
    print(f"Generation plan: {len(pending)} to render, {len(planned) - len(pending)} reusable", flush=True)
    if synthesize is None:
        synthesize = tts.synthesize

    def save() -> None:
        if pending_results:
            manifest["asr_pending"] = pending_results
        else:
            manifest.pop("asr_pending", None)
        unavailable = omitted_keys(failed, aliases)
        manifest["missing"] = {
            kind: sorted(unavailable.intersection(keys))
            for kind, keys in manifest["human_missing"].items()
        }
        manifest["totals"] = totals(manifest)
        write_manifest(manifest_path, manifest)

    def render(item: tuple[Track, dict | None]) -> dict:
        track, old = item
        return generate(track, tts.audio_path(root, track.key), homophones, synthesize, check, old)

    def remove_failed_audio() -> None:
        for key in omitted_keys(failed, aliases):
            tts.audio_path(root, key).unlink(missing_ok=True)
            human_path(root, key).unlink(missing_ok=True)

    pending_results = {track.key: old for track, old in pending if old is not None}
    try:
        # Keep the recogniser busy while the parent prepares the next few clips.
        with ThreadPoolExecutor(max_workers=4) as workers:
            completed = 0
            for batch in batched(pending, 48):
                for (track, _), result in zip(batch, workers.map(render, batch), strict=True):
                    pending_results.pop(track.key, None)
                    if result["status"] == "passed":
                        generated[track.key] = result
                    else:
                        failed[track.key] = result
                save()
                remove_failed_audio()
                completed += len(batch)
                print(f"Generated results: {completed}/{len(pending)}", flush=True)
        remove_failed_audio()
        publish_aliases(root, aliases)
        samples = manifest["human_review"]["samples"]
        for prefix in ("syl/", "word/"):
            human = sorted(key for key in tracks if key.startswith(prefix) and key in manifest["entries"])
            for key in random.Random(2537).sample(human, min(40, len(human))):
                path = human_path(root, key)
                track = tracks[key]
                checksum = digest(path)
                old = samples.get(key, {})
                if old.get("sha256") == checksum and old.get("reference") == track.reference:
                    continue
                passed, transcript = check(track, path)
                samples[key] = {"reference": track.reference, "sha256": checksum,
                                "status": "passed" if passed else "failed", "transcript": transcript}
    finally:
        save()
    print(f"Audio cache: {root}")
    print(f"Generated this run: {len(pending)}")
    return len(pending)


def configure_synthesizer() -> None:
    import torch

    torch.set_num_threads(2)


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--print-audio-root", action="store_true")
    args = parser.parse_args()
    manifest = audio_fetch.AUDIO_MANIFEST
    root = audio_fetch.audio_root(audio_fetch.read_pins(manifest))
    if args.print_audio_root:
        print(root)
        return

    import fcntl

    config.CACHE.mkdir(parents=True, exist_ok=True)
    with (config.CACHE / "audio-build.lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        # Keep Whisper's pypinyin dictionaries isolated from Misaki's G2P overrides.
        context = multiprocessing.get_context("spawn")
        with (
            ProcessPoolExecutor(max_workers=2, mp_context=context, initializer=configure_synthesizer) as renderer,
            ProcessPoolExecutor(max_workers=2, mp_context=context) as checker,
        ):
            def synthesize(*args, **kwargs):
                renderer.submit(tts.synthesize, *args, **kwargs).result()

            build(config.CONTENT_DB, manifest, root, lambda track, path: recognition(track, path, checker),
                  synthesize=synthesize)


if __name__ == "__main__":
    main()
