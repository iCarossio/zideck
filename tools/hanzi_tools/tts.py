"""Generate and check a local Mandarin audio sample from the Hanzi deck."""

from __future__ import annotations

import argparse
import html
import json
import multiprocessing
import random
import re
import shutil
import sqlite3
import subprocess
import tempfile
from collections import Counter
from concurrent.futures import ProcessPoolExecutor
from contextlib import closing
from dataclasses import asdict, dataclass, replace
from functools import cache
from pathlib import Path, PurePosixPath
from threading import Lock
from time import perf_counter
from urllib.parse import quote

from cn2an import transform
from pypinyin.contrib.tone_convert import to_finals, to_initials

from . import asr_check, audio_fetch, config

MODEL = "hexgrad/Kokoro-82M-v1.1-zh"
MODEL_REVISION = "01e7505bd6a7a2ac4975463114c3a7650a9f7218"
SAMPLE_RATE = 24_000
VOICES = ("zf_001", "zf_002", "zf_003", "zm_009", "zm_010", "zm_011")
VOICE = "zf_003"
OUTPUT = config.ROOT / "build/audio-samples"
_SYNTHESIS_LOCK = Lock()

SENTENCES = (
    ("我今天上班。", "wo3 jin1 tian1 shang4 ban1"),
    ("她在家里看书。", "ta1 zai4 jia1 li3 kan4 shu1"),
    ("我们明天见。", "wo3 men5 ming2 tian1 jian4"),
    ("他喜欢喝茶。", "ta1 xi3 huan5 he1 cha2"),
    ("你想吃什么？", "ni3 xiang3 chi1 shen2 me5"),
    ("外面下雨了。", "wai4 mian4 xia4 yu3 le5"),
    ("我没有时间。", "wo3 mei2 you3 shi2 jian1"),
    ("请坐在这里。", "qing3 zuo4 zai4 zhe4 li3"),
    ("这个多少钱？", "zhe4 ge5 duo1 shao3 qian2"),
    ("我会说中文。", "wo3 hui4 shuo1 zhong1 wen2"),
    ("他正在做饭。", "ta1 zheng4 zai4 zuo4 fan4"),
    ("你去哪儿？", "ni3 qu4 na3 r5"),
    ("今天有点冷。", "jin1 tian1 you3 dian3 leng3"),
    ("我买了两本书。", "wo3 mai3 le5 liang3 ben3 shu1"),
    ("请帮我开门。", "qing3 bang1 wo3 kai1 men2"),
    ("她坐车回家。", "ta1 zuo4 che1 hui2 jia1"),
    ("我想买苹果。", "wo3 xiang3 mai3 ping2 guo3"),
    ("你明白了吗？", "ni3 ming2 bai5 le5 ma5"),
    ("我们一起走吧。", "wo3 men5 yi1 qi3 zou3 ba5"),
    ("他在外面等你。", "ta1 zai4 wai4 mian4 deng3 ni3"),
)
VARIANTS = (
    ("一点儿", "yi1 dian3 r5", "var/erhua/一点", None),
    ("朋友", "peng2 you3", "var/full_tone/朋友", "peng2 you3"),
    ("垃圾", "le4 se4", "var/taiwan/垃圾", "le4 se4"),
    ("是", "si4", "syl/si4", "si4"),
    ("星期", "xing1 qi2", "var/taiwan/星期", "xing1 qi2"),
    ("和", "han4", "syl/han4", "han4"),
)
POLYPHONES = ("银行", "行人", "长大", "很长", "觉得", "睡觉", "音乐", "快乐", "重要", "重新")
# Each pair changes tones only, then changes a base syllable while keeping its tone.
CONTROLS = (
    ("朋友", "peng4 you4", "peng2 li5"),
    ("银行", "yin2 hang4", "yin2 xing2"),
    ("行人", "xing4 ren2", "hang2 ren2"),
    ("长大", "zhang1 da4", "chang3 da4"),
    ("很长", "hen3 chang4", "hen3 qiang2"),
    ("觉得", "jue4 de5", "jiao2 de5"),
    ("睡觉", "shui4 jiao2", "shui4 jue4"),
    ("音乐", "yin1 yue3", "yin1 le4"),
    ("快乐", "kuai4 le3", "kuai4 yue4"),
    ("重要", "zhong1 yao4", "chong4 yao4"),
)


@cache
def _pipeline():
    options = (MODEL, MODEL_REVISION)
    model_config = asr_check.model_file(*options, "config.json")
    weights = asr_check.model_file(*options, "kokoro-v1_1-zh.pth")
    import jieba
    from kokoro import KModel, KPipeline

    jieba.dt.tmp_dir = str(config.CACHE)
    model = KModel(repo_id=MODEL, config=str(model_config), model=str(weights)).eval()
    return KPipeline(lang_code="z", repo_id=MODEL, model=model)


def _phonemes(syllables: tuple[str, ...] | list[str]) -> str:
    from misaki.zh_frontend import ZH_MAP

    if not syllables:
        raise ValueError("Missing pinyin")
    phones = []
    # Syllabic consonants are outside Misaki's Mandarin final table.
    interjections = {"m": "m", "n": "n", "ng": "ŋ", "hm": "ㄏm", "hng": "ㄏŋ"}
    for syllable in syllables:
        if not re.fullmatch(r"[a-z]+[1-5]", syllable):
            raise ValueError(f"Invalid forced pinyin: {syllable!r}")
        base, tone = syllable[:-1], syllable[-1]
        if syllable == "r5":
            if phones:
                previous = phones[-2]
                phones[-2] = previous[:-1] + "ㄦ" if previous.endswith("ㄜ") else previous + "R"
            else:
                phones.extend(("R", tone))
            continue
        initial, final = to_initials(base), to_finals(base)
        if final == "i":
            if initial in {"z", "c", "s"}:
                final = "ii"
            elif initial in {"zh", "ch", "sh", "r"}:
                final = "iii"
        if base in interjections:
            phones.extend((interjections[base], tone))
        elif base == "yo":
            phones.extend(("ㄧㄛ", tone))
        elif final in ZH_MAP and (not initial or initial in ZH_MAP):
            phones.extend((ZH_MAP.get(initial, "") + ZH_MAP[final], tone))
        else:
            raise ValueError(f"Unsupported forced pinyin: {syllable!r}")
    return "".join(phones)


def _standard_phonemes(g2p, text: str, reading: str) -> str:
    """Keep Misaki's phrasing and apply sandhi to the reference syllables."""
    frontend = g2p.frontend
    _, tokens = frontend(g2p.map_punctuation(transform(text, "an2cn")), with_erhua=False)
    syllables = asr_check.numbered_pinyin(reading)
    if len(syllables) != sum(len(token.text) for token in tokens if token.tag not in {"x", "eng"}):
        raise ValueError(f"Pinyin does not align with {text!r}: {reading!r}")

    phones = []
    offset = 0
    sandhi = frontend.tone_modifier
    for token in tokens:
        if token.tag in {"x", "eng"}:
            phones.append(token.phonemes or "")
        else:
            end = offset + len(token.text)
            span = list(syllables[offset:end])
            # The reference specifies lexical neutral tones. Apply the contextual
            # changes for 一, 不 and third tones without Misaki's neutral-tone defaults.
            span = sandhi._bu_sandhi(token.text, span)
            span = sandhi._yi_sandhi(token.text, span)
            span = sandhi._three_sandhi(token.text, span)
            phones.append(_phonemes(span))
            offset = end
        phones.append(token.whitespace)
    return "".join(phones)


def synthesize(
    text: str, out_path: Path, voice: str, forced_pinyin: str | None = None, *,
    lexical_pinyin: str | None = None, seed: int = 2537, speed: float = 1.0,
) -> None:
    """Write mono AAC using text, reference pinyin with sandhi, or forced surface pinyin."""
    import numpy as np
    import pyloudnorm as pyln
    import soundfile as sf
    import torch

    out_path = Path(out_path)
    if out_path.suffix != ".m4a":
        raise ValueError("Synthesis output must use .m4a")
    if not re.fullmatch(r"z[fm]_\d{3}", voice):
        raise ValueError(f"Expected a Mandarin Kokoro voice, received {voice!r}")
    if forced_pinyin is not None and lexical_pinyin is not None:
        raise ValueError("Choose forced surface pinyin or lexical pinyin")
    # Kokoro's vocoder adds noise. Fix the CPU seed without advancing the caller's RNG.
    with _SYNTHESIS_LOCK, torch.random.fork_rng(devices=[]):
        torch.random.default_generator.manual_seed(seed)
        pipeline = _pipeline()
        voice_path = str(asr_check.model_file(MODEL, MODEL_REVISION, f"voices/{voice}.pt"))
        torch.random.default_generator.manual_seed(seed)
        phones = None
        if forced_pinyin is not None:
            phones = _phonemes(asr_check.numbered_pinyin(forced_pinyin))
        elif lexical_pinyin is not None:
            phones = _standard_phonemes(pipeline.g2p, text, lexical_pinyin)
        if phones is None:
            results = pipeline(text, voice=voice_path, speed=speed)
        else:
            if set(phones) - pipeline.model.vocab.keys():
                raise ValueError(f"Unsupported Kokoro phonemes for {text!r}: {phones}")
            results = pipeline.generate_from_tokens(phones, voice=voice_path, speed=speed)
        chunks = [result.audio.numpy() for result in results if result.audio is not None]
    if not chunks:
        raise ValueError(f"Kokoro produced no audio for {text!r}")
    samples = np.concatenate(chunks)
    peak = np.max(np.abs(samples))
    if not np.isfinite(peak) or peak == 0:
        raise ValueError(f"Kokoro produced silent or invalid audio for {text!r}")
    # Keep 20 ms around the signal to preserve quiet consonants and stop releases.
    active = np.flatnonzero(np.abs(samples) >= max(10 ** (-55 / 20), peak * 10 ** (-42 / 20)))
    if not active.size:
        raise ValueError(f"Kokoro produced only silence for {text!r}")
    padding = SAMPLE_RATE // 50
    samples = samples[max(0, active[0] - padding):active[-1] + 1 + padding]
    meter = pyln.Meter(SAMPLE_RATE, block_size=min(0.4, samples.size / SAMPLE_RATE))
    loudness = meter.integrated_loudness(samples)
    if not np.isfinite(loudness):
        raise ValueError(f"Could not measure loudness for {text!r}")
    gain = min(10 ** ((-20 - loudness) / 20), 10 ** (-2 / 20) / np.max(np.abs(samples)))

    out_path.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix=".tts-", dir=out_path.parent) as directory:
        wav = Path(directory) / "input.wav"
        encoded = Path(directory) / "output.m4a"
        sf.write(wav, samples * gain, SAMPLE_RATE)
        subprocess.run(
            ["afconvert", "-f", "m4af", "-d", "aac@24000", "-c", "1", "-b", "32000",
             "-s", "0", "-q", "127", "--no-filler", str(wav), str(encoded)], check=True,
        )
        encoded.replace(out_path)


def audio_path(root: Path, key: str) -> Path:
    """Preserve the content DB's extensionless audio key, including any reading suffix."""
    path = PurePosixPath(key)
    if path.is_absolute() or not path.parts or ".." in path.parts or "\\" in key:
        raise ValueError(f"Invalid audio key: {key!r}")
    return root / path.parent / f"{path.name}.m4a"


def homophone_text(reading: str, homophones: dict[str, str]) -> str:
    """Find display characters for manifest syllables with no given spelling."""
    return "".join(homophones[syllable] for syllable in asr_check.numbered_pinyin(reading))


def ranked_homophones(db: sqlite3.Connection) -> dict[str, str]:
    result = {}
    for pinyin, char in db.execute(
        "SELECT p.pinyin, c.char FROM pronunciation p JOIN character c ON c.id=p.item_id "
        "WHERE p.item_kind='character' AND p.pinyin NOT LIKE '% %' ORDER BY c.rank"
    ):
        result.setdefault(pinyin, char)
    return result


@dataclass(frozen=True)
class Sample:
    category: str
    key: str
    text: str
    pinyin: str
    forced: str | None = None
    human: Path | None = None
    rank: int | None = None
    baseline_key: str | None = None


@dataclass(frozen=True)
class Result:
    sample: Sample
    path: str | None
    passed: bool
    transcript: str
    seconds: float | None = None
    size: int | None = None
    error: str | None = None
    control_outcome: str | None = None


def ranked_words(db: sqlite3.Connection) -> dict[str, tuple[int, str, str]]:
    return {
        word: (rank, key, pinyin)
        for word, rank, key, pinyin in db.execute(
            "SELECT w.word, w.rank, p.audio_key, p.pinyin "
            "FROM word w JOIN pronunciation p ON p.item_kind='word' AND p.item_id=w.id "
            "WHERE w.is_card=1 AND p.variety='standard' AND p.position=0 ORDER BY w.rank"
        )
    }


def sample_items(db: sqlite3.Connection, manifest_path: Path) -> list[Sample]:
    words = ranked_words(db)
    has_manifest = manifest_path.is_file()
    manifest = json.loads(manifest_path.read_text(encoding="utf-8")) if has_manifest else {}
    entries = manifest.get("entries", {})
    if has_manifest:
        pins = audio_fetch.read_pins(manifest_path)
    else:
        # Without a manifest, exclude recordings using the pinned source filenames.
        record = json.loads((config.CONTENT_SOURCES / "audio-cmn.json").read_text(encoding="utf-8"))
        pins = {audio_fetch.AUDIO_SOURCE: record["revision"]}
        checkout = audio_fetch.fetch_recordings(record["revision"], audio_fetch.AUDIO_SOURCE_CACHE)
        entries = {f"word/{path.stem.removeprefix('cmn-')}": audio_fetch.AUDIO_SOURCE
                   for path in (checkout / "64k/hsk").glob("cmn-*.mp3")}
    human_root = audio_fetch.audio_root(pins)

    missing_words = [(text, rank, key, pinyin) for text, (rank, key, pinyin) in words.items()
                     if key not in entries]
    if len(missing_words) < 50:
        raise ValueError(f"Need 50 unrecorded word cards, found {len(missing_words)}")
    selected = (missing_words[i * (len(missing_words) - 1) // 49] for i in range(50))
    items = [Sample("words", key, text, pinyin, rank=rank)
             for text, rank, key, pinyin in selected]
    items.extend(Sample("sentences", f"sent/{i:02d}", text, pinyin)
                 for i, (text, pinyin) in enumerate(SENTENCES, 1))

    syllable_rows = dict(db.execute(
        "SELECT p.audio_key, p.pinyin FROM pronunciation p WHERE p.item_kind='character'"
    ))
    homophones = ranked_homophones(db)
    missing_syllables = (manifest["missing"]["syl"] if has_manifest else
                         [f"syl/{syllable}" for syllable in ("de5", "le5", "ma5", "ne5", "ba5")])
    for key in missing_syllables:
        pinyin = syllable_rows[key]
        if key.startswith("syl/"):
            category, text = "single syllables", homophone_text(pinyin, homophones)
        else:
            category, text = "missing erhua", key.split("/")[2] + "儿"
        items.append(Sample(category, key, text, pinyin, forced=pinyin))

    items.extend(Sample("variants", key, text, pinyin, forced=forced)
                 for text, pinyin, key, forced in VARIANTS)
    for text in POLYPHONES:
        # 很长 is a short phrase and has no card in the deck.
        pinyin = "hen3 chang2" if text == "很长" else words[text][2]
        items.append(Sample("polyphones", f"polyphones/{text}", text, pinyin, forced=pinyin))
    text = "朋友"
    friend_baseline = f"controls/baseline/{text}"
    items.append(Sample("control baseline", friend_baseline, text, words[text][2], words[text][2]))
    for text, wrong_tone, wrong_reading in CONTROLS:
        pinyin = "hen3 chang2" if text == "很长" else words[text][2]
        baseline = friend_baseline if text == "朋友" else f"polyphones/{text}"
        items.append(Sample("wrong-tone controls", f"controls/tone/{text}", text, pinyin,
                            wrong_tone, baseline_key=baseline))
        items.append(Sample("wrong-reading controls", f"controls/reading/{text}", text, pinyin,
                            wrong_reading, baseline_key=baseline))

    if human_root.is_dir():
        available = [(text, rank, key, pinyin, human_root / f"{key}.mp3")
                     for text, (rank, key, pinyin) in words.items() if key in entries]
        available = [recording for recording in available if recording[-1].is_file()]
        picked = random.Random(2537).sample(available, min(40, len(available)))
        items.extend(Sample("human words", key, text, pinyin, human=path, rank=rank)
                     for text, rank, key, pinyin, path in sorted(picked, key=lambda row: row[1]))
    return items


def voice_items(items: list[Sample]) -> list[Sample]:
    """Use the same rank-spread words and sentences for each candidate."""
    words = [item for item in items if item.category == "words"]
    sentences = [item for item in items if item.category == "sentences"]
    return [words[0], words[len(words) // 2], words[-1], sentences[0], sentences[-1]]


def run_item(item: Sample, output: Path, voice: str, checker: ProcessPoolExecutor) -> Result:
    if item.human:
        path = output / "human" / f"{item.key}.mp3"
        path.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(item.human, path)
        elapsed = None
    else:
        path = audio_path(output, item.key)
        start = perf_counter()
        try:
            synthesize(item.text, path, voice, item.forced,
                       lexical_pinyin=item.pinyin if item.forced is None else None)
        except (ValueError, subprocess.CalledProcessError) as error:
            return Result(item, None, False, "", error=str(error))
        elapsed = perf_counter() - start
    intended_text = item.text if item.category != "variants" else None
    passed, transcript = checker.submit(
        asr_check.check, path, item.pinyin, intended_text=intended_text,
    ).result()
    return Result(item, path.relative_to(output).as_posix(), passed, transcript, elapsed, path.stat().st_size)


def score_controls(results: list[Result]) -> list[Result]:
    baselines = {result.sample.key: result for result in results if result.sample.baseline_key is None}
    scored = []
    for result in results:
        key = result.sample.baseline_key
        if key is not None:
            baseline = baselines[key]
            if not baseline.passed or not result.path:
                outcome = "inconclusive"
            else:
                outcome = "missed" if result.passed else "caught"
            result = replace(result, control_outcome=outcome)
        scored.append(result)
    return scored


def _index(output: Path, results: list[Result], summary: list[str]) -> None:
    rows = []
    for result in results:
        item = result.sample
        verdict = (result.control_outcome or ("pass" if result.passed else "fail")).capitalize()
        if result.error:
            verdict += f" ({result.error})"
        fields = (item.category, item.text, item.pinyin, item.forced or "", result.transcript,
                  verdict)
        audio = f'<audio controls preload="none" src="{quote(result.path)}"></audio>' if result.path else ""
        rows.append("<tr>" + "".join(f"<td>{html.escape(field)}</td>" for field in fields)
                    + f"<td>{audio}</td></tr>")
    lines = "".join(f"<li>{html.escape(line)}</li>" for line in summary)
    (output / "index.html").write_text(
        '<!doctype html>\n<html lang="en"><meta charset="utf-8"><title>Hanzi audio samples</title>'
        '<h1>Hanzi audio samples</h1><p>Standard voice ' + VOICE + '</p><ul>' + lines + '</ul>'
        '<table><thead><tr><th>Category</th><th>Text</th><th>Intended pinyin</th><th>Forced pinyin</th>'
        '<th>Whisper transcript</th><th>Check</th><th>Audio</th></tr></thead><tbody>\n'
        + "\n".join(rows) + "\n</tbody></table></html>\n", encoding="utf-8",
    )


def _summary(results: list[Result]) -> list[str]:
    counts = Counter(result.sample.category for result in results)
    passed = Counter(result.sample.category for result in results if result.passed)
    controls = Counter((result.sample.category, result.control_outcome) for result in results
                       if result.control_outcome)
    standard_passed = passed["words"] + passed["sentences"]
    standard_count = counts["words"] + counts["sentences"]
    lines = [f"Standard words and sentences: {standard_passed}/{standard_count} passed "
             f"({standard_passed / standard_count:.1%})"]
    for category, count in counts.items():
        if category.endswith("controls"):
            caught = controls[category, "caught"]
            missed = controls[category, "missed"]
            inconclusive = [r.sample.text for r in results if r.sample.category == category
                            and r.control_outcome == "inconclusive"]
            rate = f"{caught / (caught + missed):.1%}" if caught + missed else "no rate"
            line = f"{category}: {caught}/{caught + missed} caught ({rate}), {len(inconclusive)} inconclusive"
            if inconclusive:
                line += f" ({', '.join(inconclusive)})"
            lines.append(line)
        else:
            lines.append(f"{category}: {passed[category]}/{count} passed")
    all_caught = sum(count for (_, outcome), count in controls.items() if outcome == "caught")
    evaluated = sum(count for (_, outcome), count in controls.items() if outcome != "inconclusive")
    control_count = controls.total()
    if evaluated:
        lines.append(f"Controls with a passing baseline and playable audio: {all_caught}/{evaluated} "
                     f"caught ({all_caught / evaluated:.1%}); {control_count - evaluated} inconclusive")
    lines.append("K7 uses recognition as a syllable-level check. It can miss wrong syllables and cannot "
                 "certify tones. Tone correctness rests on forced pronunciation and the owner's listening sample.")
    if "human words" not in counts:
        lines.append("human words: audio cache unavailable")
    return lines


def sample() -> None:
    with closing(sqlite3.connect(f"{config.CONTENT_DB.as_uri()}?mode=ro", uri=True)) as db:
        items = sample_items(db, audio_fetch.AUDIO_MANIFEST)

    OUTPUT.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix=".audio-samples-", dir=OUTPUT.parent) as staging:
        output = Path(staging) / OUTPUT.name
        output.mkdir()
        # Keep Whisper's pypinyin dictionaries isolated from Misaki's G2P overrides.
        with ProcessPoolExecutor(max_workers=1, mp_context=multiprocessing.get_context("spawn")) as checker:
            candidates = []
            for voice in VOICES:
                start = len(candidates)
                for item in voice_items(items):
                    trial = Sample(f"voice {voice}", f"voices/{voice}/{item.key}", item.text, item.pinyin)
                    candidates.append(run_item(trial, output, voice, checker))
                print(f"voice {voice}: {sum(r.passed for r in candidates[start:])}/5 passed", flush=True)
            results = score_controls([run_item(item, output, VOICE, checker) for item in items])
        summary = _summary(results)
        for line in summary:
            print(line)
        _index(output, results + candidates, summary)
        records = [asdict(result) for result in results + candidates]
        for record in records:
            del record["sample"]["human"]
        (output / "results.json").write_text(
            json.dumps(records, ensure_ascii=False, indent=2) + "\n", encoding="utf-8",
        )
        archive = Path(shutil.make_archive(str(output), "zip", root_dir=staging, base_dir=output.name))
        if OUTPUT.exists():
            shutil.rmtree(OUTPUT)
        output.rename(OUTPUT)
        archive.replace(OUTPUT.with_suffix(".zip"))
    print(f"Samples: {OUTPUT / 'index.html'}\nZip: {OUTPUT.with_suffix('.zip')}")


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("command", choices=("sample",))
    parser.parse_args()
    sample()


if __name__ == "__main__":
    main()
