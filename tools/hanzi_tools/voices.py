"""Build, validate and audit an optional local voice pack of toned syllables.

The pack holds human recordings that the app must never ship. The owner builds it
on the Mac from local files they are allowed to study with, copies it to the phone
through Files, and the app imports it into Application Support (see
`docs/notes/ANT-2831.md`).

Input: a directory of recordings named `<syllable><tone>_<SPEAKER>_MP3.mp3` (the
naming published for the MSU Tone Perfect collection; see the notes for which parts
of that mapping are verified) plus an `approval.json` written by the owner.

Output: a directory with `voices.json` and one `<SPEAKER>/<syllable><tone>_<SPEAKER>.<ext>`
file per recording. Each recording is indexed by normalized pinyin with an exact
tone 1-4 and by speaker. The file name repeats the speaker so a recording copied
away from its manifest is still recognized by the distribution audit.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import re
import subprocess
import sys
import tempfile
import unicodedata
import wave
from dataclasses import dataclass
from datetime import date
from pathlib import Path

from . import config

PACK_FORMAT = "hanzi-voice-pack"
PACK_VERSION = 1
MANIFEST_NAME = "voices.json"
APPROVAL_NAME = "approval.json"
DEFAULT_OUTPUT = Path.home() / "Library/Caches/hanzi-voices/pack"
# `scripts/link_audio.sh` copies the bundled audio cache into every app build.
BUNDLED_AUDIO_CACHE = Path.home() / "Library/Caches/hanzi-audio"

MIN_BYTES = 64
MAX_BYTES = 2 * 1024 * 1024
MAX_TOTAL_BYTES = 512 * 1024 * 1024
MAX_RECORDINGS = 20_000
MAX_MANIFEST_BYTES = 16 * 1024 * 1024
MAX_SECONDS = 30
EXTENSIONS = ("mp3", "m4a")
# macOS Core Audio converter: the same decoders AVFoundation uses in the app.
AFCONVERT = "/usr/bin/afconvert"
DECODE_TIMEOUT_SECONDS = 60
# A gapless (LAME or Xing) header frame and the encoder delay and padding it asks the
# decoder to trim make decoded MP3 audio shorter than the frame walk, by under 3 frames.
DECODE_SLACK_FRAMES = 3

# MPEG Layer III bit rates (kbit/s) by bit-rate index, for MPEG-1 and for MPEG-2/2.5.
MPEG1_KBPS = (0, 32, 40, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320)
MPEG2_KBPS = (0, 8, 16, 24, 32, 40, 48, 56, 64, 80, 96, 112, 128, 144, 160)
# Sample rates by the header's version bits: 3 = MPEG-1, 2 = MPEG-2, 0 = MPEG-2.5.
SAMPLE_RATES = {3: (44100, 48000, 32000), 2: (22050, 24000, 16000), 0: (11025, 12000, 8000)}

SPEAKER_RE = re.compile(r"[A-Za-z0-9]{1,16}")
PINYIN_RE = re.compile(r"[a-z]{1,6}[1-4]")
SHA256_RE = re.compile(r"[0-9a-f]{64}")
DATE_RE = re.compile(r"[0-9]{4}-[0-9]{2}-[0-9]{2}")
# Pack recording file name, e.g. `ma3_FV1.mp3`, also when copied away from its pack.
PACK_NAME_RE = re.compile(r"(?P<pinyin>[a-z]{1,6}[1-4])_(?P<speaker>[A-Za-z0-9]{1,16})\.(?:mp3|m4a)")
# MSU Tone Perfect file name, e.g. `ma3_FV1_MP3.mp3`.
SOURCE_NAME_RE = re.compile(r"(?P<syllable>[^_/]+?)(?P<tone>[0-9])_(?P<speaker>[A-Za-z0-9]+)_MP3\.mp3")

PACK_KEYS = {"format", "version", "source", "attribution", "approved_by", "approved_on",
             "speakers", "recordings"}
SPEAKER_KEYS = {"id", "label"}
RECORDING_KEYS = {"pinyin", "speaker", "path", "bytes", "sha256"}
APPROVAL_KEYS = {"source", "attribution", "approved_by", "approved_on", "speakers"}


class VoicePackError(ValueError):
    """The input or pack fails validation; nothing was installed."""


@dataclass(frozen=True)
class Recording:
    pinyin: str
    speaker: str
    path: str
    bytes: int
    sha256: str


def normalize_pinyin(syllable: str, tone: int) -> str:
    """Return the deck's numbered form of one syllable, e.g. `lü`, 3 -> `lv3`.

    Matches `Content/content.sqlite`: `v` stands for `ü` after `n` and `l`, and `u`
    after `j`, `q`, `x` and `y`. Only tones 1-4 are exact recordings; a neutral or
    unknown tone is rejected so it falls back to the bundled audio.
    """
    if tone not in (1, 2, 3, 4):
        raise VoicePackError(f"{syllable}{tone}: tone must be 1-4")
    text = unicodedata.normalize("NFC", syllable.strip().lower())
    text = text.replace("u:", "v").replace("ü", "v")
    if text[:1] in ("j", "q", "x", "y"):
        text = text[0] + text[1:].replace("v", "u")
    key = f"{text}{tone}"
    if not PINYIN_RE.fullmatch(key):
        raise VoicePackError(f"{syllable}{tone}: not a toned pinyin syllable")
    return key


def _id3_length(data: bytes) -> int:
    """Length of a leading ID3v2 tag, including its optional footer, or 0."""
    if data[:3] != b"ID3" or len(data) < 10:
        return 0
    _require(all(byte < 0x80 for byte in data[6:10]), "ID3 tag size is not syncsafe")
    size = 0
    for byte in data[6:10]:
        size = size << 7 | byte
    return 10 + size + (10 if data[5] & 0x10 else 0)


def mp3_seconds(data: bytes) -> float:
    """Walk every MPEG Layer III frame and return the duration in seconds.

    The bytes after an optional ID3v2 tag must be whole frames up to the end or an
    ID3v1 tag. A tag without frames, a truncated last frame or stray bytes fail.
    """
    return _mp3_walk(data)[1]


def _mp3_walk(data: bytes) -> tuple[int, float]:
    """Return the number of MPEG Layer III frames and their duration in seconds.

    The bytes after an optional ID3v2 tag must be whole frames up to the end or an
    ID3v1 tag. A tag without frames, a truncated last frame or stray bytes fail.
    """
    offset = _id3_length(data)
    end = len(data) - 128 if len(data) >= 128 and data[-128:-125] == b"TAG" else len(data)
    frames, seconds = 0, 0.0
    while offset < end:
        header = data[offset:offset + 4]
        _require(len(header) == 4 and header[0] == 0xFF and header[1] & 0xE0 == 0xE0,
                 f"no MPEG frame at byte {offset}")
        version, layer = header[1] >> 3 & 3, header[1] >> 1 & 3
        index, rate_index, padding = header[2] >> 4, header[2] >> 2 & 3, header[2] >> 1 & 1
        _require(version != 1 and layer == 1 and 0 < index < 15 and rate_index < 3,
                 f"invalid MPEG Layer III frame at byte {offset}")
        rate = SAMPLE_RATES[version][rate_index]
        samples = 1152 if version == 3 else 576
        kbps = (MPEG1_KBPS if version == 3 else MPEG2_KBPS)[index]
        length = samples // 8 * kbps * 1000 // rate + padding
        _require(offset + length <= end, f"truncated MPEG frame at byte {offset}")
        offset += length
        frames += 1
        seconds += samples / rate
    _require(frames > 0, "no audio frames")
    _require(seconds <= MAX_SECONDS, f"longer than {MAX_SECONDS} s")
    return frames, seconds


def check_m4a(data: bytes) -> None:
    """Walk the top-level MP4 boxes: `ftyp` first, `moov` and `mdat` present, no truncation."""
    offset, kinds = 0, []
    while offset < len(data):
        _require(len(data) - offset >= 8, f"truncated MP4 box at byte {offset}")
        size, header = int.from_bytes(data[offset:offset + 4], "big"), 8
        if size == 1:
            _require(len(data) - offset >= 16, f"truncated MP4 box at byte {offset}")
            size, header = int.from_bytes(data[offset + 8:offset + 16], "big"), 16
        elif size == 0:
            size = len(data) - offset
        _require(header <= size <= len(data) - offset, f"truncated MP4 box at byte {offset}")
        kinds.append(data[offset + 4:offset + 8])
        offset += size
    _require(kinds[:1] == [b"ftyp"] and b"moov" in kinds and b"mdat" in kinds,
             "MP4 audio needs ftyp, moov and mdat boxes")


def check_audio(data: bytes, extension: str, name: str) -> float | None:
    """Check that the content is complete audio of the extension's container.

    Return the shortest duration in seconds a full decode may produce for MP3, or
    None for M4A, whose duration only the decoder knows.
    """
    try:
        if extension == "mp3":
            frames, seconds = _mp3_walk(data)
            return seconds - DECODE_SLACK_FRAMES * seconds / frames
        check_m4a(data)
        return None
    except VoicePackError as error:
        raise VoicePackError(f"{name}: content is not playable {extension} audio ({error})") from error


def check_decodes(path: Path, minimum: float | None, name: str) -> float:
    """Decode the whole file to PCM and return its duration in seconds.

    The file fails if the decoder reports an error, yields no samples, more than
    `MAX_SECONDS`, or fewer seconds than `minimum`.
    """
    _require(Path(AFCONVERT).is_file(), f"{name}: decoding needs {AFCONVERT} (macOS)")
    with tempfile.TemporaryDirectory(prefix="voices-decode-") as temp:
        target = Path(temp) / "decoded.wav"
        try:
            result = subprocess.run(
                [AFCONVERT, "-f", "WAVE", "-d", "LEI16", str(path), str(target)],
                capture_output=True, text=True, timeout=DECODE_TIMEOUT_SECONDS, check=False)
        except subprocess.TimeoutExpired as error:
            raise VoicePackError(f"{name}: decoding took longer than {DECODE_TIMEOUT_SECONDS} s") from error
        detail = (result.stderr or result.stdout).strip().splitlines()
        _require(result.returncode == 0 and target.is_file(),
                 f"{name}: audio does not decode ({detail[-1] if detail else result.returncode})")
        try:
            with wave.open(str(target), "rb") as decoded:
                seconds = decoded.getnframes() / decoded.getframerate()
        except (wave.Error, EOFError, ZeroDivisionError) as error:
            raise VoicePackError(f"{name}: audio does not decode ({error})") from error
    _require(0 < seconds <= MAX_SECONDS, f"{name}: decoded audio is empty or longer than {MAX_SECONDS} s")
    if minimum is not None:
        _require(seconds >= minimum,
                 f"{name}: decoded audio is incomplete ({seconds:.3f} s, expected at least {minimum:.3f} s)")
    return seconds


def _require(condition: bool, message: str) -> None:
    if not condition:
        raise VoicePackError(message)


def _string(value: object, name: str) -> str:
    _require(isinstance(value, str) and value.strip() != "", f"{name} must be a non-empty string")
    return value  # type: ignore[return-value]


def _speakers(value: object, name: str) -> dict[str, str]:
    """Validate `[{"id", "label"}]` and return id -> label in order."""
    _require(isinstance(value, list) and value, f"{name} must be a non-empty list")
    speakers: dict[str, str] = {}
    for index, entry in enumerate(value):  # type: ignore[arg-type]
        where = f"{name}[{index}]"
        _require(isinstance(entry, dict) and set(entry) == SPEAKER_KEYS,
                 f"{where} must have exactly {sorted(SPEAKER_KEYS)}")
        speaker = _string(entry["id"], f"{where}.id")
        _require(bool(SPEAKER_RE.fullmatch(speaker)), f"{where}.id: invalid speaker id {speaker!r}")
        _require(speaker not in speakers, f"{where}.id: duplicate speaker {speaker}")
        speakers[speaker] = _string(entry["label"], f"{where}.label")
    return speakers


def _metadata(data: object, keys: set[str], name: str) -> dict:
    _require(isinstance(data, dict), f"{name} must be a JSON object")
    missing = keys - set(data)  # type: ignore[arg-type]
    extra = set(data) - keys  # type: ignore[arg-type]
    _require(not missing and not extra,
             f"{name}: missing {sorted(missing)}, unexpected {sorted(extra)}")
    for key in ("source", "attribution", "approved_by"):
        _string(data[key], f"{name}.{key}")  # type: ignore[index]
    approved_on = _string(data["approved_on"], f"{name}.approved_on")  # type: ignore[index]
    try:
        valid = bool(DATE_RE.fullmatch(approved_on)) and date.fromisoformat(approved_on) is not None
    except ValueError:
        valid = False
    _require(valid, f"{name}.approved_on must be a YYYY-MM-DD date")
    return data  # type: ignore[return-value]


def _regular_file(path: Path, root: Path) -> int:
    """Return the size of a regular file inside `root`; links and other types fail."""
    _require(not path.is_symlink() and path.is_file(), f"{path.name}: not a regular file")
    _require(path.resolve().is_relative_to(root.resolve()), f"{path}: outside the pack")
    return path.lstat().st_size


def _read(path: Path, size: int) -> bytes:
    """Read a file whose size was checked, never more than one byte past `size`."""
    with path.open("rb") as handle:
        content = handle.read(size + 1)
    _require(len(content) == size, f"{path.name}: changed while reading")
    return content


def _read_json(path: Path, root: Path) -> object:
    size = _regular_file(path, root)
    _require(size <= MAX_MANIFEST_BYTES, f"{path.name}: larger than {MAX_MANIFEST_BYTES} bytes")
    try:
        return json.loads(_read(path, size).decode("utf-8"))
    except (UnicodeDecodeError, json.JSONDecodeError) as error:
        raise VoicePackError(f"{path.name}: {error}") from error


def validate_pack(root: Path) -> list[Recording]:
    """Check schema, paths, file types, sizes, duplicates and checksums of a pack.

    The manifest is checked in full, including the total size, before any recording
    is read, and each file's actual size is checked before its content is read.
    """
    _require(root.is_dir() and not root.is_symlink(), f"{root}: pack is not a directory")
    data = _read_json(root / MANIFEST_NAME, root)
    _metadata(data, PACK_KEYS, MANIFEST_NAME)
    _require(data["format"] == PACK_FORMAT and type(data["version"]) is int
             and data["version"] == PACK_VERSION,
             f"{MANIFEST_NAME}: expected {PACK_FORMAT} version {PACK_VERSION}")
    speakers = _speakers(data["speakers"], "speakers")
    entries = data["recordings"]
    _require(isinstance(entries, list) and 0 < len(entries) <= MAX_RECORDINGS,
             f"recordings must hold 1-{MAX_RECORDINGS} entries")

    recordings: list[Recording] = []
    keys: set[tuple[str, str]] = set()
    digests: dict[str, str] = {}
    total = 0
    for index, entry in enumerate(entries):
        where = f"recordings[{index}]"
        _require(isinstance(entry, dict) and set(entry) == RECORDING_KEYS,
                 f"{where} must have exactly {sorted(RECORDING_KEYS)}")
        pinyin, speaker, path = entry["pinyin"], entry["speaker"], entry["path"]
        size, digest = entry["bytes"], entry["sha256"]
        _require(isinstance(pinyin, str) and bool(PINYIN_RE.fullmatch(pinyin))
                 and normalize_pinyin(pinyin[:-1], int(pinyin[-1])) == pinyin,
                 f"{where}.pinyin: {pinyin!r} is not normalized pinyin with tone 1-4")
        _require(isinstance(speaker, str) and speaker in speakers,
                 f"{where}.speaker: unknown speaker {speaker!r}")
        _require(path in {f"{speaker}/{pinyin}_{speaker}.{ext}" for ext in EXTENSIONS},
                 f"{where}.path: expected {speaker}/{pinyin}_{speaker}.mp3 or .m4a, got {path!r}")
        _require(type(size) is int and MIN_BYTES <= size <= MAX_BYTES,
                 f"{where}.bytes must be {MIN_BYTES}-{MAX_BYTES}")
        _require(isinstance(digest, str) and bool(SHA256_RE.fullmatch(digest)),
                 f"{where}.sha256 must be 64 lowercase hex digits")
        _require((pinyin, speaker) not in keys, f"{where}: duplicate {pinyin} for {speaker}")
        _require(digest not in digests,
                 f"{where}: same audio as {digests.get(digest)}; recordings must be distinct")
        keys.add((pinyin, speaker))
        digests[digest] = f"{speaker}/{pinyin}"
        total += size
        _require(total <= MAX_TOTAL_BYTES, f"pack exceeds {MAX_TOTAL_BYTES} bytes")
        recordings.append(Recording(pinyin, speaker, path, size, digest))

    for recording in recordings:
        file = root / recording.path
        _require(not file.parent.is_symlink(), f"{recording.path}: speaker folder is a link")
        actual = _regular_file(file, root)
        _require(actual == recording.bytes,
                 f"{recording.path}: {actual} bytes, manifest says {recording.bytes}")
        content = _read(file, actual)
        _require(hashlib.sha256(content).hexdigest() == recording.sha256,
                 f"{recording.path}: checksum mismatch")
        minimum = check_audio(content, recording.path.rsplit(".", 1)[1], recording.path)
        check_decodes(file, minimum, recording.path)

    # Only folders of speakers that have recordings may exist, and only as real folders.
    folders = {recording.speaker for recording in recordings}
    listed = {MANIFEST_NAME, *folders, *(r.path for r in recordings)}
    for path in root.rglob("*"):
        relative = path.relative_to(root).as_posix()
        _require(relative in listed, f"{relative}: file not listed in {MANIFEST_NAME}")
        if relative in folders:
            _require(path.is_dir() and not path.is_symlink(), f"{relative}: not a speaker folder")
    return recordings


def read_approval(input_dir: Path) -> dict:
    path = input_dir / APPROVAL_NAME
    _require(path.is_file() and not path.is_symlink(),
             f"{input_dir}: {APPROVAL_NAME} is required; only approved input is imported")
    data = _read_json(path, input_dir)
    _metadata(data, APPROVAL_KEYS, APPROVAL_NAME)
    _speakers(data["speakers"], f"{APPROVAL_NAME}.speakers")  # type: ignore[index]
    return data  # type: ignore[return-value]


def scan_input(input_dir: Path, approved: dict[str, str]) -> dict[tuple[str, str], tuple[Path, int]]:
    """Map (pinyin, speaker) to a source file and its size; any unexpected file fails.

    Count, per-file size and total size are checked here, before anything is read or copied.
    """
    found: dict[tuple[str, str], tuple[Path, int]] = {}
    total = 0
    for path in sorted(input_dir.rglob("*")):
        if path.is_dir() and not path.is_symlink():
            continue
        if path.name == APPROVAL_NAME and path.parent == input_dir:
            continue
        relative = path.relative_to(input_dir).as_posix()
        match = SOURCE_NAME_RE.fullmatch(path.name)
        _require(match is not None, f"{relative}: not named <syllable><tone>_<SPEAKER>_MP3.mp3")
        size = _regular_file(path, input_dir)
        speaker = match["speaker"]
        _require(speaker in approved, f"{relative}: speaker {speaker} is not approved")
        key = (normalize_pinyin(match["syllable"], int(match["tone"])), speaker)
        _require(key not in found, f"{relative}: duplicate of {found.get(key, (None,))[0]}")
        _require(MIN_BYTES <= size <= MAX_BYTES, f"{relative}: bytes must be {MIN_BYTES}-{MAX_BYTES}")
        total += size
        _require(total <= MAX_TOTAL_BYTES, f"input exceeds {MAX_TOTAL_BYTES} bytes")
        found[key] = (path, size)
        _require(len(found) <= MAX_RECORDINGS, f"input holds more than {MAX_RECORDINGS} recordings")
    _require(bool(found), f"{input_dir}: no recordings found")
    return found


def _inside(path: Path, parent: Path) -> bool:
    return path.resolve().is_relative_to(parent.resolve())


def _is_pack(path: Path) -> bool:
    """Whether `path` is a folder this tool wrote, so replacing it loses no other data."""
    if not path.is_dir() or path.is_symlink():
        return False
    try:
        data = _read_json(path / MANIFEST_NAME, path)
    except (OSError, VoicePackError):
        return False
    return isinstance(data, dict) and data.get("format") == PACK_FORMAT


def check_destination(output: Path, input_dir: Path) -> None:
    """Keep packs out of anything a build copies, and never replace data that is not a pack."""
    _require(not _inside(output, config.ROOT), f"{output}: packs must stay outside the repository")
    _require(not _inside(output, BUNDLED_AUDIO_CACHE),
             f"{output}: packs must stay outside the bundled audio cache {BUNDLED_AUDIO_CACHE}")
    _require(not any(part.endswith((".app", ".xcarchive", ".ipa")) for part in output.resolve().parts),
             f"{output}: packs must stay outside app bundles and archives")
    _require(not _inside(output, input_dir) and not _inside(input_dir, output),
             f"{output}: the pack and the input folder {input_dir} must not overlap")
    _require(not (output.exists() or output.is_symlink()) or _is_pack(output),
             f"{output}: exists and is not a voice pack; refusing to replace it")


def _write_pack(staging: Path, approval: dict, sources: dict[tuple[str, str], tuple[Path, int]]) -> None:
    speakers = [entry for entry in approval["speakers"]
                if any(speaker == entry["id"] for _, speaker in sources)]
    recordings = []
    for (pinyin, speaker), (source, size) in sorted(sources.items(), key=lambda item: (item[0][1], item[0][0])):
        content = _read(source, size)
        check_audio(content, "mp3", source.name)
        path = f"{speaker}/{pinyin}_{speaker}.mp3"
        (staging / speaker).mkdir(exist_ok=True)
        (staging / path).write_bytes(content)
        recordings.append({"pinyin": pinyin, "speaker": speaker, "path": path,
                           "bytes": len(content), "sha256": hashlib.sha256(content).hexdigest()})
    manifest = {
        "format": PACK_FORMAT,
        "version": PACK_VERSION,
        "source": approval["source"],
        "attribution": approval["attribution"],
        "approved_by": approval["approved_by"],
        "approved_on": approval["approved_on"],
        "speakers": speakers,
        "recordings": recordings,
    }
    (staging / MANIFEST_NAME).write_text(
        json.dumps(manifest, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")


def build_pack(input_dir: Path, output: Path) -> list[Recording]:
    """Build and validate a pack beside `output`, then swap it in.

    Any failure leaves an existing pack at `output` unchanged. Only a previous voice
    pack is ever replaced.
    """
    check_destination(output, input_dir)
    approval = read_approval(input_dir)
    approved = {entry["id"]: entry["label"] for entry in approval["speakers"]}
    sources = scan_input(input_dir, approved)
    output.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix=".voices-", dir=output.parent) as temp:
        staging = Path(temp) / "pack"
        staging.mkdir()
        _write_pack(staging, approval, sources)
        # Every staged recording is decoded here, before the old pack is touched.
        recordings = validate_pack(staging)
        previous = Path(temp) / "previous"
        if output.exists() or output.is_symlink():
            output.rename(previous)
        try:
            staging.rename(output)
        except OSError:
            if previous.exists():
                previous.rename(output)
            raise
    return recordings


def audit_distribution(root: Path) -> list[str]:
    """List voice-pack files found in a built app, archive or other distribution tree.

    Pack and source recordings are found by name, so a clip copied without its
    `voices.json` is still listed.
    """
    paths = sorted(root.rglob("*"))
    packs = [path.parent for path in paths if path.name == MANIFEST_NAME]
    return [
        path.relative_to(root).as_posix() for path in paths
        if not path.is_dir() and (
            path.name == APPROVAL_NAME or SOURCE_NAME_RE.fullmatch(path.name)
            or PACK_NAME_RE.fullmatch(path.name)
            or any(path.is_relative_to(pack) for pack in packs))
    ]


def coverage(recordings: list[Recording]) -> dict[str, int]:
    counts: dict[str, int] = {}
    for recording in recordings:
        counts[recording.speaker] = counts.get(recording.speaker, 0) + 1
    return counts


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    commands = parser.add_subparsers(dest="command", required=True)
    build = commands.add_parser("build", help="build a pack from approved local input")
    build.add_argument("input", type=Path)
    build.add_argument("--output", type=Path, default=DEFAULT_OUTPUT)
    check = commands.add_parser("validate", help="validate an existing pack")
    check.add_argument("pack", type=Path)
    audit = commands.add_parser("audit", help="fail if a distribution contains pack files")
    audit.add_argument("root", type=Path)
    args = parser.parse_args(argv)

    try:
        if args.command == "audit":
            found = audit_distribution(args.root)
            for path in found:
                print(f"voice pack file in distribution: {path}", file=sys.stderr)
            print(f"voices audit: {len(found)} pack files")
            return 1 if found else 0
        if args.command == "build":
            recordings = build_pack(args.input, args.output)
            where = args.output
        else:
            recordings = validate_pack(args.pack)
            where = args.pack
    except VoicePackError as error:
        print(f"voices: {error}", file=sys.stderr)
        return 1
    counts = ", ".join(f"{speaker} {count}" for speaker, count in coverage(recordings).items())
    print(f"voices: {len(recordings)} recordings ({counts}) in {where}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
