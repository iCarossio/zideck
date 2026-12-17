import json
import shutil
import sqlite3

import pytest

from hanzi_tools import audio_build, audio_fetch, config, tts, verify_audio


@pytest.fixture
def deck(tmp_path, monkeypatch):
    monkeypatch.setattr(config, "CACHE", tmp_path)
    database = tmp_path / "content.sqlite"
    with sqlite3.connect(database.as_uri(), uri=True) as db:
        db.executescript((config.TOOLS / "hanzi_tools/schema.sql").read_text())
        db.execute("ATTACH ? AS source", (f"{config.CONTENT_DB.as_uri()}?mode=ro",))
        db.executescript("""
            INSERT INTO character SELECT * FROM source.character WHERE char IN ('行', '事', '的');
            INSERT INTO word SELECT * FROM source.word WHERE word IN
                ('一', '一点', '一点儿', '中国', '朋友', '垃圾',
                 '有限', '尴尬', '股东', '云南', '艰难', '澳大利亚', '自信', '透过', '想念',
                 '物品', '好奇', '利润', '吸血鬼', '此次', '男友', '被告', '许可', '房屋');
            INSERT INTO pronunciation
                SELECT p.* FROM source.pronunciation p JOIN character c ON c.id=p.item_id
                WHERE p.item_kind='character';
            INSERT INTO pronunciation
                SELECT p.* FROM source.pronunciation p JOIN word w ON w.id=p.item_id
                WHERE p.item_kind='word';
            INSERT INTO sentence
                SELECT s.* FROM source.sentence s JOIN word w ON w.id=s.word_id;
        """)
        tracks, aliases, exceptions = audio_build.inventory(db)
    root = tmp_path / "audio"
    recorded = {"word/一点儿", "word/朋友", "word/中国", "syl/hang2", "syl/shi4", "syl/si4"}
    assert recorded <= tracks.keys()
    entries = dict.fromkeys(recorded, audio_fetch.AUDIO_SOURCE)
    manifest_path = tmp_path / "manifest.json"
    required = audio_fetch.required_audio(database)
    manifest_path.write_text(json.dumps({
        "pins": audio_fetch.read_pins(audio_fetch.AUDIO_MANIFEST),
        "entries": entries,
        "missing": {kind: sorted(keys.keys() - entries.keys()) for kind, keys in required.items()},
    }))
    for key in entries:
        path = audio_build.human_path(root, key)
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(key)
    return database, manifest_path, root, entries, tracks, aliases, exceptions


def test_plan_uses_database_and_human_manifest(deck):
    _, _, _, entries, tracks, aliases, exceptions = deck
    generated = {track.key for track in audio_build.generation_plan(tracks, entries)}
    assert generated == tracks.keys() - entries.keys()
    assert {"word/一点", "syl/de5", "syl/xing2", "syl/xing4", "syl/shi4-r5",
            "sent/一点", "var/erhua/一点", "var/full_tone/朋友", "var/taiwan/垃圾"} <= generated
    assert "word/一" not in tracks
    assert "sent/一" not in tracks
    assert aliases == {"var/erhua/事": "syl/shi4-r5"}
    assert "var/southern/中国" not in tracks
    assert exceptions == {"var/southern/中国": audio_build.SOUTHERN_EXCEPTION}
    assert tracks["sent/一点"].text == "我会说一点。"


@pytest.fixture
def fake_synth(monkeypatch):
    calls = []

    def synthesize(text, path, voice, force, *, lexical_pinyin, seed, speed):
        calls.append((text, voice, force, lexical_pinyin, seed, speed))
        path.write_text(text)

    monkeypatch.setattr(tts, "synthesize", synthesize)
    return calls


def fixture_recognition(track, _):
    transcripts = {
        "syl/di4": "地", "syl/di5": "地", "syl/di1": "低", "syl/di2": "敌",
        "syl/heng2": "横", "var/taiwan/垃圾": "乐色",
    }
    return True, transcripts.get(track.key, track.text)


@pytest.mark.parametrize(("heard", "expected", "matches"), [
    ("疑点", "yi1 dian3", True),
    ("一点儿", "yi4 dian3 r5", True),
    ("一点", "yi1 dian3 r5", False),
    ("一天", "yi1 dian3", False),
    ("不是", "bu2 shi4", True),
    ("行", "hang2", False),
    ("4月", "si4 yue4", True),
    ("4月", "si4", False),
    ("hello", "he2", False),
])
def test_toneless_transcript_comparison(heard, expected, matches):
    assert audio_build.toneless_matches(heard, expected) is matches


def test_resumes_and_repairs_changed_files(deck, fake_synth):
    database, manifest, root, entries, tracks, aliases, _ = deck

    def build():
        return audio_build.build(database, manifest, root, fixture_recognition)

    assert build() == len(tracks) - len(entries)
    first = manifest.read_bytes()
    assert build() == 0
    assert len(fake_synth) == len(tracks) - len(entries)
    assert manifest.read_bytes() == first

    tts.audio_path(root, "syl/de5").write_bytes(b"corrupt")
    tts.audio_path(root, "word/一点").unlink()
    assert build() == 2

    alias, = aliases
    alias_path = tts.audio_path(root, alias)
    alias_path.unlink()
    assert build() == 0
    assert alias_path.read_bytes() == tts.audio_path(root, aliases[alias]).read_bytes()


def test_retry_limit_and_failed_transcript(deck, fake_synth):
    database, manifest_path, root, _, _, _, _ = deck

    def check(track, path):
        return (False, "来") if track.key == "syl/de5" else fixture_recognition(track, path)

    audio_build.build(database, manifest_path, root, check)
    manifest = json.loads(manifest_path.read_text())
    outcome = manifest["asr_failed"]["syl/de5"]
    assert outcome["status"] == "failed"
    assert outcome["reason"] == "asr-failed"
    assert outcome["transcript"] == "来"
    assert [(attempt["voice"], attempt["seed"]) for attempt in outcome["attempts"]] == [
        ("zf_003", 2537), ("zf_003", 2541), ("zf_003", 2542), ("zf_003", 2543),
        ("zf_002", 2541), ("zf_002", 2542), ("zf_002", 2543),
        ("zm_011", 2541), ("zm_011", 2542), ("zm_011", 2543),
    ]
    assert outcome["take_count"] == 10
    assert outcome["retry_takes"] == 3
    assert outcome["attempts"][-1]["surface"] is True
    assert "syl/de5" not in manifest["generated"]
    assert not tts.audio_path(root, "syl/de5").exists()
    assert audio_build.build(database, manifest_path, root, check) == 0


def test_regrades_existing_clips_and_keeps_first_passing_retry(deck, fake_synth):
    database, manifest, root, *_ = deck
    audio_build.build(database, manifest, root, fixture_recognition)
    legacy = json.loads(manifest.read_text())
    legacy["render"] = audio_build.LEGACY_RENDER
    for result in legacy["generated"].values():
        result.pop("take_count")
        result.pop("retry_takes")
        result.pop("tone_status")
        for attempt in result["attempts"]:
            attempt.pop("speed")
            attempt.pop("tone_status")
    word = legacy["generated"]["word/一点"]
    word.update(status="failed", transcript="一天")
    word["attempts"][0].update(status="failed", transcript="一天")
    variant = legacy["generated"]["var/taiwan/垃圾"]
    variant.update(status="failed", transcript="乐色")
    variant["attempts"][0].update(status="failed", transcript="乐色")
    manifest.write_text(json.dumps(legacy))
    seed_offset = len(fake_synth)

    def synthesize(text, path, voice, force, *, lexical_pinyin, seed, speed):
        tts.synthesize(text, path, voice, force, lexical_pinyin=lexical_pinyin, seed=seed, speed=speed)
        path.write_text(str(seed))

    def check(track, path):
        assert track.key == "word/一点"
        return (False, "疑点") if path.read_text() == "2542" else (False, "一天")

    assert audio_build.build(database, manifest, root, check, synthesize=synthesize) == 1
    result = json.loads(manifest.read_text())["generated"]
    assert [call[4] for call in fake_synth[seed_offset:]] == [2541, 2542]
    assert result["word/一点"]["status"] == "passed"
    assert result["word/一点"]["tone_status"] == "failed"
    assert result["word/一点"]["take_count"] == 3
    assert result["word/一点"]["retry_takes"] == 2
    assert tts.audio_path(root, "word/一点").read_text() == "2542"
    assert result["var/taiwan/垃圾"]["status"] == "passed"
    assert result["var/taiwan/垃圾"]["tone_status"] == "failed"
    assert result["var/taiwan/垃圾"]["retry_takes"] == 0
    assert audio_build.build(database, manifest, root, check) == 0


def test_migrates_v2_with_alternate_voices_and_removes_rejected_alias(deck, fake_synth):
    database, manifest_path, root, _, _, aliases, _ = deck
    audio_build.build(database, manifest_path, root, fixture_recognition)
    manifest = json.loads(manifest_path.read_text())
    manifest["render"] = audio_build.TONELESS_RENDER
    alias, = aliases
    rejected = aliases[alias]
    rescued = "word/一点"
    for key in (rescued, rejected):
        clip = manifest["generated"][key]
        clip.update(status="failed", tone_status="failed", transcript="来", retry_takes=3)
        for attempt in clip["attempts"]:
            attempt.update(status="failed", tone_status="failed", transcript="来")
    manifest_path.write_text(json.dumps(manifest))

    def synthesize(text, path, voice, force, *, lexical_pinyin, seed, speed):
        tts.synthesize(text, path, voice, force, lexical_pinyin=lexical_pinyin, seed=seed, speed=speed)
        path.write_text(voice)

    def check(track, path):
        if track.key == rescued and path.read_text() == "zf_002":
            return fixture_recognition(track, path)
        return False, "来"

    assert audio_build.build(database, manifest_path, root, check, synthesize=synthesize) == 2
    manifest = json.loads(manifest_path.read_text())
    assert manifest["generated"][rescued]["voice"] == "zf_002"
    assert tts.audio_path(root, rescued).read_text() == "zf_002"
    assert manifest["asr_failed"][rejected]["voice"] == "zm_011"
    assert manifest["missing"]["syl"] == [alias]
    assert alias in manifest["human_missing"]["syl"]
    assert not tts.audio_path(root, rejected).exists()
    assert not tts.audio_path(root, alias).exists()
    assert audio_build.build(database, manifest_path, root, check) == 0


@pytest.fixture
def built_deck(deck, fake_synth, monkeypatch, damage):
    database, manifest, root, *_ = deck
    failed_keys = {"syl/de5", "word/一点"}
    if damage == "word_limit":
        failed_keys.add("word/垃圾")

    def check(track, path):
        if track.key in failed_keys:
            return False, "来"
        return fixture_recognition(track, path)

    audio_build.build(database, manifest, root, check)
    # Exercise coverage and path policy independently of the macOS codec.
    monkeypatch.setattr(verify_audio, "decodes", lambda path, _: path.read_bytes() != b"corrupt")
    app = root.parent / "Hanzi.app"
    shutil.copytree(root, app / "Audio")
    return database, manifest, root, app


@pytest.mark.parametrize("damage", [
    "none", "symlink", "missing", "cache_missing", "corrupt", "shipped_failure", "unlisted_failure",
    "tone_only", "exception", "word_limit", "discarded_legacy_pass", "discarded_current_pass",
])
def test_verify_cache_and_bundle(built_deck, damage, capsys):
    database, manifest, root, app = built_deck
    bundle = app / "Audio"
    path = tts.audio_path(bundle, "sent/一点")
    if damage == "symlink":
        (bundle / "unexpected").symlink_to(root)
    elif damage == "missing":
        tts.audio_path(bundle, "syl/heng2").unlink()
    elif damage == "cache_missing":
        tts.audio_path(root, "var/taiwan/垃圾").unlink()
    elif damage == "corrupt":
        path.write_bytes(b"corrupt")
    elif damage == "shipped_failure":
        tts.audio_path(bundle, "word/一点").with_suffix(".mp3").write_bytes(b"stale")
    elif damage in {"discarded_legacy_pass", "discarded_current_pass"}:
        data = json.loads(manifest.read_text())
        attempt = data["asr_failed"]["word/一点"]["attempts"][0]
        attempt.update(status="passed", tone_status="failed", transcript="疑点")
        if damage == "discarded_legacy_pass":
            del attempt["speed"]
        manifest.write_text(json.dumps(data))
    elif damage in {"unlisted_failure", "tone_only", "exception"}:
        data = json.loads(manifest.read_text())
        if damage == "unlisted_failure":
            del data["asr_failed"]["word/一点"]
        elif damage == "tone_only":
            result = data["generated"]["word/垃圾"]
            result["tone_status"] = result["attempts"][-1]["tone_status"] = "failed"
        else:
            data["exceptions"]["sent/一点"] = "Unrelated exception"
        manifest.write_text(json.dumps(data))
    assert verify_audio.verify(database, manifest, root, app=app) is (
        damage in {"none", "tone_only", "discarded_legacy_pass"}
    )
    output = capsys.readouterr()
    if damage == "none":
        assert "ASR toneless failed word/一点 after 10 takes: '来'" in output.out
        assert "ASR word omissions: 1/20 generated word clips (limit 1, 5%)" in output.out
        assert "ASR neutral syllables (excluded)" in output.out
        assert "unresolved syllable keys: 0" in output.out
    elif damage == "shipped_failure":
        assert "App bundle Audio: documented exception has audio word/一点" in output.err
    elif damage == "word_limit":
        assert "ASR word omissions: 2/20 generated word clips (limit 1, 5%)" in output.out
        assert "ASR failed 2 word clips (limit 1)" in output.err
    elif damage == "tone_only":
        assert "ASR word: 19 clips, toneless 19/19 (100.00%), tone-level 18/19 (94.74%)" in output.out
    elif damage == "missing":
        assert "unresolved syllable keys: 1" in output.out
    elif damage == "corrupt":
        assert "App bundle Audio: undecodable sent/一点" in output.err
    elif damage == "cache_missing":
        assert "Audio cache: missing var/taiwan/垃圾.m4a" in output.err
