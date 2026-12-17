"""Check Mandarin audio against a numbered pinyin reading using local Whisper."""

from __future__ import annotations

import os
import re
import subprocess
import tempfile
import unicodedata
from functools import cache
from pathlib import Path

from cn2an import transform
from opencc import OpenCC
from pypinyin import Style, lazy_pinyin, pinyin
from pypinyin.contrib.tone_convert import to_tone3

from . import config

RECOGNISER_VERSION = "0.4.3"
MODEL = "mlx-community/whisper-large-v3-turbo"
MODEL_REVISION = "a4aaeec0636e6fef84abdcbe3544cb2bf7e9f6fb"


@cache
def _simplifier() -> OpenCC:
    return OpenCC("t2s.json")


def numbered_pinyin(reading: str) -> tuple[str, ...]:
    """Accept spaced numbered or marked syllables as used by the content DB."""
    syllables = unicodedata.normalize("NFC", reading.lower()).replace("u:", "ü").split()
    return tuple(to_tone3(re.sub(r"0$", "5", syllable), neutral_tone_with_five=True)
                 for syllable in syllables)


def _transcript_phrases(text: str) -> list[str]:
    text = _simplifier().convert(unicodedata.normalize("NFKC", text))
    text = transform(text, "an2cn")
    return "".join(
        " " if unicodedata.category(char).startswith("P") else char
        for char in text
    ).split()


def _disyllabic_sandhi(reading: tuple[str, ...]) -> tuple[str, ...]:
    if len(reading) == 2 and all(syllable.endswith("3") for syllable in reading):
        return reading[0][:-1] + "2", reading[1]
    return reading


def transcript_matches(
    transcript: str, intended_pinyin: str, *, intended_text: str | None = None,
) -> bool:
    """Check syllables and lexical tones where the written transcript supplies them."""
    expected = numbered_pinyin(intended_pinyin)
    if not expected or not all(re.fullmatch(r"[a-z]+[1-5]", syllable) for syllable in expected):
        return False
    phrases = _transcript_phrases(transcript)
    heard = tuple(
        syllable
        for phrase in phrases
        for syllable in lazy_pinyin(phrase, style=Style.TONE3, neutral_tone_with_five=True,
                                    errors=lambda _: [""])
    )
    characters = "".join(phrases)
    if len(heard) != len(expected) or len(heard) != len(characters):
        return False
    if not all(re.fullmatch(r"[a-z]+[1-5]", syllable) for syllable in heard):
        return False
    if len(expected) == 1:
        return heard[0][:-1] == expected[0][:-1]
    if len(phrases) == 1 and _disyllabic_sandhi(heard) == _disyllabic_sandhi(expected):
        return True
    same_text = intended_text is not None and characters == "".join(_transcript_phrases(intended_text))
    # pypinyin phrase entries can give 一 and 不 their surface tones.
    sandhi = {"一": ("yi1", "yi2", "yi4"), "不": ("bu4", "bu2")}
    for i, (char, actual, target) in enumerate(zip(characters, heard, expected)):
        tones = sandhi.get(char, ())
        if actual == target or (actual in tones and target in tones):
            continue
        # A character transcript cannot establish neutral stress.
        if target[-1] == "5" and actual[:-1] == target[:-1]:
            continue
        # The DB writes a rhotic suffix as r5. Whisper spells it as 儿/兒.
        if i > 0 and char == "儿" and target == "r5" and actual in {"er1", "er2", "er5"}:
            continue
        # On an exact spelling, the reference supplies the context for polyphones.
        # Require a dictionary reading of this character before accepting it.
        if same_text:
            readings, = pinyin(char, style=Style.TONE3, heteronym=True, neutral_tone_with_five=True)
            if target in readings or (target[-1] == "5" and any(
                reading[:-1] == target[:-1] for reading in readings
            )):
                continue
        return False
    return True


@cache
def model_file(repo: str, revision: str, filename: str) -> Path:
    """Use a pinned Hugging Face file from the worktree cache, fetching only if absent."""
    os.environ["HF_HUB_DISABLE_TELEMETRY"] = "1"
    from huggingface_hub import hf_hub_download
    from huggingface_hub.errors import LocalEntryNotFoundError

    options = dict(repo_id=repo, revision=revision, filename=filename,
                   cache_dir=config.CACHE / "hub", token=False)
    try:
        return Path(hf_hub_download(**options, local_files_only=True))
    except LocalEntryNotFoundError:
        return Path(hf_hub_download(**options))


@cache
def _whisper_model() -> Path:
    path = model_file(MODEL, MODEL_REVISION, "config.json")
    model_file(MODEL, MODEL_REVISION, "weights.safetensors")
    return path.parent


def check(path: Path, intended_pinyin: str, *, intended_text: str | None = None) -> tuple[bool, str]:
    """Return (passed, transcript) from an unprompted Mandarin decode of the file."""
    model = _whisper_model()
    import mlx_whisper
    import soundfile as sf

    with tempfile.TemporaryDirectory(prefix="asr-", dir=config.CACHE) as directory:
        wav = Path(directory) / "input.wav"
        subprocess.run(
            ["afconvert", "-f", "WAVE", "-d", "LEI16@16000", "-c", "1", str(path), str(wav)],
            check=True,
        )
        samples, _ = sf.read(wav, dtype="float32")
    result = mlx_whisper.transcribe(
        samples, path_or_hf_repo=str(model), language="zh", task="transcribe",
        temperature=0.0, condition_on_previous_text=False, without_timestamps=True,
    )
    transcript = result["text"].strip()
    return transcript_matches(transcript, intended_pinyin, intended_text=intended_text), transcript
