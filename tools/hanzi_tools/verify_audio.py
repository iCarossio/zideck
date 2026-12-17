"""Verify deck audio coverage, decode every required clip, and enforce K7."""

from __future__ import annotations

import argparse
import json
import os
import sqlite3
import subprocess
import sys
import tempfile
import wave
from collections import Counter
from concurrent.futures import ThreadPoolExecutor
from contextlib import closing
from pathlib import Path

from . import audio_build, audio_fetch, config, tts

PASS_PERCENT = 97
MAX_FAILED_WORD_PERCENT = 5
CATEGORIES = ("syl", "word", "var", "sent")


def decodes(path: Path, scratch: Path) -> bool:
    with tempfile.TemporaryDirectory(dir=scratch) as directory:
        wav = Path(directory) / "decoded.wav"
        command = ["afconvert", "-f", "WAVE", "-d", "LEI16", "-c", "1", str(path), str(wav)]
        if subprocess.run(command, capture_output=True).returncode:
            return False
        try:
            with wave.open(str(wav), "rb") as audio:
                frames = audio.getnframes()
                return frames > 0 and len(audio.readframes(frames)) == frames * 2
        except (OSError, EOFError, wave.Error):
            return False


def valid_result(track: audio_build.Track, result: dict, *, failed: bool) -> bool:
    transcript = result.get("transcript")
    attempts = result.get("attempts")
    if (result.get("source") != "kokoro" or result.get("voice") not in
            (tts.VOICE, *audio_build.FALLBACK_VOICES)
            or result.get("reference") != track.reference
            or result.get("status") != ("failed" if failed else "passed")
            or result.get("tone_status") not in {"passed", "failed"}
            or not isinstance(transcript, str)
            or not isinstance(attempts, list) or not attempts
            or result.get("take_count") != len(attempts)
            or not all(isinstance(attempt, dict) for attempt in attempts)
            or audio_build.toneless_matches(transcript, track.pinyin) == failed):
        return False
    if failed:
        # Regraded transcripts from the original tone-gated run can pass
        # toneless even though that take's audio was already discarded.
        current_attempts = (
            attempt for attempt in attempts if "speed" in attempt or attempt.get("voice") != tts.VOICE
        )
        return (result.get("reason") == audio_build.ASR_FAILED and "sha256" not in result
                and result.get("retry_takes") == len(audio_build.RETRY_SPEEDS)
                and all(audio_build.fallback_takes(result, voice) == len(audio_build.RETRY_SPEEDS)
                        for voice in audio_build.FALLBACK_VOICES)
                and all(attempt.get("status") != "passed" for attempt in current_attempts))
    return bool(result.get("sha256")) and all(
        result[field] == attempts[-1].get(field)
        for field in ("voice", "transcript", "status", "tone_status")
    )


def verify(db_path: Path, manifest_path: Path, root: Path, *, app: Path | None = None) -> bool:
    with closing(sqlite3.connect(f"{db_path.resolve().as_uri()}?mode=ro", uri=True)) as db:
        tracks, aliases, exceptions = audio_build.inventory(db)
        standard_syllables = {
            key for (key,) in db.execute(
                "SELECT audio_key FROM pronunciation WHERE item_kind='character' AND variety='standard'"
            )
        }
    manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
    errors = []
    unresolved = set()
    human = manifest.get("entries", {})
    results = manifest.get("generated", {})
    failures = manifest.get("asr_failed", {})
    unshipped = audio_build.omitted_keys(failures, aliases)
    fallback = {key for key in unshipped if key in standard_syllables or key.startswith(("word/", "sent/"))}
    planned = audio_build.generation_plan(tracks, human)
    generated = {track.key for track in planned}
    accounted = results.keys() | failures.keys()
    if accounted != generated or results.keys() & failures.keys() or manifest.get("asr_pending"):
        errors.append(f"Generated manifest coverage: {len(generated - accounted)} missing, "
                      f"{len(accounted - generated)} unexpected, "
                      f"{len(results.keys() & failures.keys())} duplicated")
    if manifest.get("render") != audio_build.RENDER:
        errors.append("Manifest generator or recogniser does not match the pinned configuration")
    if manifest.get("exceptions") != exceptions:
        errors.append("Manifest exceptions differ from the documented southern word exceptions")
    if manifest.get("aliases") != aliases:
        errors.append("Manifest aliases differ from the DB playback keys")
    missing = {kind: sorted(unshipped.intersection(keys))
               for kind, keys in audio_fetch.required_audio(db_path).items()}
    if manifest.get("missing") != missing:
        errors.append("Manifest missing keys differ from the omitted word and character clips")

    expected = {}
    counts = {category: Counter() for category in CATEGORIES}
    neutral_syllables = Counter()
    for track in tracks.values():
        key = track.key
        if key not in generated:
            expected[key] = (".mp3", None)
            continue
        category = counts[key.split("/", 1)[0]]
        excluded = audio_build.excluded_neutral_syllable(key)
        if key in failures:
            result = failures[key]
            category["omitted"] += 1
            if excluded:
                neutral_syllables["omitted"] += 1
            if not valid_result(track, result, failed=True):
                errors.append(f"{key}: missing or invalid omitted recognition result")
            print(f"ASR toneless failed {key} after {result.get('take_count')} takes: "
                  f"{result.get('transcript')!r}")
            continue
        if excluded:
            category = neutral_syllables
        category["clips"] += 1
        result = results.get(key, {})
        checksum = result.get("sha256")
        if not valid_result(track, result, failed=False):
            errors.append(f"{key}: missing or invalid recognition result")
        else:
            category["toneless_passed"] += 1
            category["tone_passed"] += result["tone_status"] == "passed"
        if not checksum:
            errors.append(f"{key}: no generated audio digest")
            if track.category == "syllable":
                unresolved.add(key)
        expected[key] = (".m4a", checksum)
    for key, target in aliases.items():
        if key not in unshipped:
            expected[key] = expected[target]

    roots = {"Audio cache": root}
    if app is not None:
        bundle = app / "Audio"
        roots["App bundle Audio"] = bundle

        def walk_error(error: OSError) -> None:
            errors.append(f"App bundle Audio: {error}")

        for directory, dirs, files in os.walk(bundle, onerror=walk_error):
            for name in dirs + files:
                path = Path(directory) / name
                if path.is_symlink():
                    errors.append(f"App bundle Audio symlink: {path.relative_to(bundle)}")
        if bundle.is_symlink():
            errors.append(f"App bundle Audio symlink: {bundle}")

    probes = {}
    cache_digests = {}
    for label, base in roots.items():
        files = size = 0
        if not base.is_dir():
            errors.append(f"{label} is missing: {base}")
        for key in sorted(unshipped | exceptions.keys()):
            aac = tts.audio_path(base, key)
            if any(path.exists() or path.is_symlink() for path in (aac, aac.with_suffix(".mp3"))):
                errors.append(f"{label}: documented exception has audio {key}")
        for key, (extension, checksum) in expected.items():
            aac = tts.audio_path(base, key)
            path = aac if aac.is_file() else aac.with_suffix(".mp3")
            if not path.is_file():
                errors.append(f"{label}: missing {key}{extension}")
                if key.startswith("syl/"):
                    unresolved.add(key)
                continue
            if path.suffix != extension:
                errors.append(f"{label}: {key} resolves to {path.suffix}, expected {extension}")
            actual = audio_build.digest(path)
            if checksum is None:
                checksum = cache_digests.get(aliases.get(key, key))
            if checksum is not None and actual != checksum:
                errors.append(f"{label}: {key} differs from its reference audio digest")
            if label == "Audio cache":
                cache_digests[key] = actual
            files += 1
            size += path.stat().st_size
            probe = probes.setdefault((path.suffix, actual), [])
            probe.append((path, label, key))
        print(f"{label}: {files}/{len(expected)} files, {size:,} bytes")

    config.CACHE.mkdir(parents=True, exist_ok=True)
    with ThreadPoolExecutor(max_workers=4) as workers:
        # Identical bytes get a single full decode, even across cache and bundle.
        def probe_file(matches):
            return decodes(matches[0][0], config.CACHE)

        for matches, valid in zip(probes.values(), workers.map(probe_file, probes.values()), strict=True):
            if not valid:
                for _, label, key in matches:
                    errors.append(f"{label}: undecodable {key}")
                    if key.startswith("syl/"):
                        unresolved.add(key)

    def rates(label: str, clips: int, toneless: int, tone: int, suffix: str = "") -> None:
        toneless_rate = f"{toneless / clips:.2%}" if clips else "n/a"
        tone_rate = f"{tone / clips:.2%}" if clips else "n/a"
        print(f"ASR {label}: {clips} clips, toneless {toneless}/{clips} ({toneless_rate}), "
              f"tone-level {tone}/{clips} ({tone_rate}){suffix}")

    for category, count in counts.items():
        rates(category, count["clips"], count["toneless_passed"], count["tone_passed"],
              f", {count['omitted']} asr-failed")
    rates("neutral syllables (excluded)", neutral_syllables["clips"],
          neutral_syllables["toneless_passed"], neutral_syllables["tone_passed"],
          f", {neutral_syllables['omitted']} asr-failed")
    passed = sum(count["toneless_passed"] for count in counts.values())
    tone_passed = sum(count["tone_passed"] for count in counts.values())
    total = sum(count["clips"] for count in counts.values())
    rates("generated", total, passed, tone_passed, f", required toneless >= {PASS_PERCENT}%")
    samples = manifest.get("human_review", {}).get("samples", {})
    for category in ("syllable", "word"):
        audited = [(key, result) for key, result in samples.items()
                   if result["reference"]["category"] == category]
        for key, result in audited:
            if result["status"] == "failed":
                print(f"ASR failed {key} (human {category}): {result['transcript']!r}")
        accepted = sum(result["status"] == "passed" for _, result in audited)
        print(f"ASR human {category} sample: {accepted}/{len(audited)}")
    print(f"Human recordings: {len(tracks) - len(planned)}; playback aliases: {len(aliases)}; "
          f"documented exceptions: {len(exceptions)}; unresolved syllable keys: {len(unresolved)}")
    print(f"On-device synthesis fallback: {len(fallback)} playback keys; "
          f"ASR-failed variant exceptions: {len(unshipped - fallback)} playback keys")
    if total == 0 or passed * 100 < PASS_PERCENT * total:
        errors.append(f"Generated toneless ASR pass rate is below {PASS_PERCENT}%")
    failed_words = counts["word"]["omitted"]
    generated_words = counts["word"]["clips"] + failed_words
    word_limit = generated_words * MAX_FAILED_WORD_PERCENT // 100
    print(f"ASR word omissions: {failed_words:,}/{generated_words:,} generated word clips "
          f"(limit {word_limit:,}, {MAX_FAILED_WORD_PERCENT}%)")
    if failed_words > word_limit:
        errors.append(f"ASR failed {failed_words:,} word clips (limit {word_limit:,})")
    sys.stdout.flush()
    for error in errors:
        print(error, file=sys.stderr)
    return not errors


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--app", type=Path, help="also verify the Audio folder of this built app")
    args = parser.parse_args()
    manifest = audio_fetch.AUDIO_MANIFEST
    try:
        root = audio_fetch.audio_root(audio_fetch.read_pins(manifest))
        passed = verify(config.CONTENT_DB, manifest, root, app=args.app)
    except (OSError, ValueError, KeyError, sqlite3.Error) as error:
        print(f"verify_audio: {error}", file=sys.stderr)
        passed = False
    sys.exit(0 if passed else 1)


if __name__ == "__main__":
    main()
