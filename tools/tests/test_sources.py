"""Offline tests for shared config, pinned source fetching, source records, and check script."""

from __future__ import annotations

import hashlib
import json
import os
import re
import shutil
import stat
import subprocess
from pathlib import Path

import pytest

from hanzi_tools import config, sources

SHA256_RE = re.compile(r"^[0-9a-f]{64}$")

# Byte-for-byte excerpts from the pinned sources (cedict date=2026-11-09T04:23:50Z,
# Unihan 18.0.0 Unihan_Readings.txt, and Jun Da junda_mo.html in GB18030).
CEDICT_NIHAO_ROW = "你好 你好 [ni3 hao3] /hello; hi/\r\n".encode("utf-8")
CEDICT_WOMEN_ROW = "我們 我们 [wo3 men5] /we; us; ourselves/\r\n".encode("utf-8")
UNIHAN_YI_ROW = b"U+4E00\tkMandarin\ty\xc4\xab\n"
UNIHAN_NI_ROW = b"U+4F60\tkMandarin\tn\xc7\x90\n"
JUNDA_EXCERPT = (
    b"<pre>1\t\xb5\xc4\t7922684\t4.094325317834\tde/di2/di4\t"
    b"(possessive particle)/of, really and truly, aim/clear<br>"
    b"2\t\xd2\xbb\t3050722\t5.670893097424\tyi1\tone/1/single/a(n)<br>"
)


def test_config_constants_and_paths() -> None:
    assert config.N_CHARS == 3800
    assert config.N_WORDS == 9500
    assert config.GLOSS_WORD_RANK_MAX == 3000
    assert config.BATCH_SIZE == 20

    assert config.CACHE == config.ROOT / "tools" / ".cache"
    assert config.CONTENT == config.ROOT / "Content"
    assert config.CONTENT_DB == config.ROOT / "Content" / "content.sqlite"
    assert config.CONTENT_SOURCES == config.ROOT / "Content" / "sources"


def test_config_pinned_sources_have_immutable_urls_and_valid_sha256() -> None:
    expected_names = {"cedict", "junda", "subtlex_chr", "subtlex_wf", "unihan"}
    assert set(config.SOURCES.keys()) == expected_names
    for name, spec in config.SOURCES.items():
        assert spec.name == name
        assert spec.url.startswith("https://")
        assert spec.filename
        assert SHA256_RE.match(spec.sha256), f"{name} has invalid sha256: {spec.sha256!r}"

    # Pinned snapshot URLs must not point at rolling/mutable endpoints.
    assert "web.archive.org/web/" in config.SOURCES["cedict"].url
    assert config.SOURCES["cedict"].filename != "cedict_1_0_ts_utf-8_mdbg.txt.gz"
    assert "20261110065512" in config.SOURCES["cedict"].filename
    assert config.SOURCES["cedict"].filename.endswith(".txt.gz")
    assert "/latest/" not in config.SOURCES["unihan"].url


def test_fetch_file_url_caches_and_skips_second_download(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    origin = tmp_path / "origin" / "cedict_excerpt.txt"
    origin.parent.mkdir(parents=True)
    payload = CEDICT_NIHAO_ROW + CEDICT_WOMEN_ROW
    origin.write_bytes(payload)
    digest = hashlib.sha256(payload).hexdigest()

    cache_dir = tmp_path / "cache"
    spec = config.SourceSpec(
        name="cedict",
        url=origin.as_uri(),
        filename="cedict_excerpt.txt",
        sha256=digest,
        encoding="utf-8",
    )
    source_map = {"cedict": spec}

    first_path = sources.fetch("cedict", cache_dir=cache_dir, sources=source_map)
    assert first_path == cache_dir / "cedict" / "cedict_excerpt.txt"
    assert first_path.read_bytes() == payload

    # Remove the origin file and forbid any download call to prove the second run downloads nothing.
    origin.unlink()

    def _fail_download(*args: object, **kwargs: object) -> None:
        raise AssertionError("second fetch must not download again")

    monkeypatch.setattr(sources, "_download_and_hash", _fail_download)

    second_path = sources.fetch("cedict", cache_dir=cache_dir, sources=source_map)
    assert second_path == first_path
    assert second_path.read_bytes() == payload


def test_fetch_respects_hanzi_cache_env(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    origin = tmp_path / "origin" / "cedict_excerpt.txt"
    origin.parent.mkdir(parents=True)
    origin.write_bytes(CEDICT_WOMEN_ROW)
    digest = hashlib.sha256(CEDICT_WOMEN_ROW).hexdigest()

    env_cache = tmp_path / "shared_cache"
    monkeypatch.setenv("HANZI_CACHE", str(env_cache))

    spec = config.SourceSpec(
        name="cedict",
        url=origin.as_uri(),
        filename="cedict_excerpt.txt",
        sha256=digest,
        encoding="utf-8",
    )
    fetched = sources.fetch("cedict", sources={"cedict": spec})
    assert fetched == env_cache / "cedict" / "cedict_excerpt.txt"
    assert fetched.read_bytes() == CEDICT_WOMEN_ROW


def test_fetch_wrong_checksum_raises_naming_source_and_leaves_no_cached_file(tmp_path: Path) -> None:
    origin = tmp_path / "origin" / "Unihan_Readings_excerpt.txt"
    origin.parent.mkdir(parents=True)
    origin.write_bytes(UNIHAN_YI_ROW)

    cache_dir = tmp_path / "cache"
    spec = config.SourceSpec(
        name="unihan",
        url=origin.as_uri(),
        filename="Unihan_Readings_excerpt.txt",
        sha256="0" * 64,
        encoding="utf-8",
    )

    with pytest.raises(sources.ChecksumMismatchError, match="unihan"):
        sources.fetch("unihan", cache_dir=cache_dir, sources={"unihan": spec})

    dest_dir = cache_dir / "unihan"
    assert not (dest_dir / "Unihan_Readings_excerpt.txt").exists()
    if dest_dir.exists():
        assert list(dest_dir.iterdir()) == []


def test_fetch_detects_tampered_cached_file(tmp_path: Path) -> None:
    origin = tmp_path / "origin" / "junda_mo_excerpt.html"
    origin.parent.mkdir(parents=True)
    origin.write_bytes(JUNDA_EXCERPT)
    digest = hashlib.sha256(JUNDA_EXCERPT).hexdigest()

    cache_dir = tmp_path / "cache"
    spec = config.SourceSpec(
        name="junda",
        url=origin.as_uri(),
        filename="junda_mo_excerpt.html",
        sha256=digest,
        encoding="gb18030",
    )
    source_map = {"junda": spec}

    cached = sources.fetch("junda", cache_dir=cache_dir, sources=source_map)
    cached.write_bytes(JUNDA_EXCERPT + b"\n")

    with pytest.raises(sources.ChecksumMismatchError, match="junda"):
        sources.fetch("junda", cache_dir=cache_dir, sources=source_map)


def test_fetch_versioned_cedict_ignores_stale_unversioned_cache_file(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    origin = tmp_path / "origin" / config.SOURCES["cedict"].filename
    origin.parent.mkdir(parents=True)
    payload = CEDICT_NIHAO_ROW + CEDICT_WOMEN_ROW
    origin.write_bytes(payload)
    digest = hashlib.sha256(payload).hexdigest()

    cache_dir = tmp_path / "cache"
    stale_unversioned = cache_dir / "cedict" / "cedict_1_0_ts_utf-8_mdbg.txt.gz"
    stale_unversioned.parent.mkdir(parents=True)
    stale_unversioned.write_bytes(CEDICT_NIHAO_ROW)

    spec = config.SourceSpec(
        name="cedict",
        url=origin.as_uri(),
        filename=config.SOURCES["cedict"].filename,
        sha256=digest,
        encoding="utf-8",
    )
    source_map = {"cedict": spec}

    fetched = sources.fetch("cedict", cache_dir=cache_dir, sources=source_map)
    assert fetched == cache_dir / "cedict" / config.SOURCES["cedict"].filename
    assert fetched != stale_unversioned
    assert fetched.read_bytes() == payload

    def _fail_download(*args: object, **kwargs: object) -> None:
        raise AssertionError("second fetch must not download again")

    monkeypatch.setattr(sources, "_download_and_hash", _fail_download)
    assert sources.fetch("cedict", cache_dir=cache_dir, sources=source_map) == fetched

    fetched.write_bytes(CEDICT_NIHAO_ROW)
    with pytest.raises(sources.ChecksumMismatchError, match="cedict"):
        sources.fetch("cedict", cache_dir=cache_dir, sources=source_map)


def test_fetch_unknown_or_unpinned_source_raises(tmp_path: Path) -> None:
    with pytest.raises(KeyError, match="does_not_exist"):
        sources.fetch("does_not_exist", cache_dir=tmp_path, sources={})

    unpinned = config.SourceSpec(
        name="unpinned_src",
        url=(tmp_path / "unused.txt").as_uri(),
        filename="unused.txt",
        sha256="",
    )
    with pytest.raises(ValueError, match="unpinned_src"):
        sources.fetch("unpinned_src", cache_dir=tmp_path, sources={"unpinned_src": unpinned})


def test_cli_all_downloads_once_then_uses_cache(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, capsys: pytest.CaptureFixture[str]
) -> None:
    origin_dir = tmp_path / "origin"
    origin_dir.mkdir()
    sample_sources: dict[str, config.SourceSpec] = {}
    for name, body in (
        ("cedict", CEDICT_NIHAO_ROW),
        ("unihan", UNIHAN_NI_ROW),
    ):
        src_file = origin_dir / f"{name}.dat"
        src_file.write_bytes(body)
        sample_sources[name] = config.SourceSpec(
            name=name,
            url=src_file.as_uri(),
            filename=f"{name}.dat",
            sha256=hashlib.sha256(body).hexdigest(),
        )

    monkeypatch.delenv("HANZI_CACHE", raising=False)
    monkeypatch.setattr(config, "CACHE", tmp_path / "cache")
    monkeypatch.setattr(config, "SOURCES", sample_sources)

    assert sources.main(["all"]) == 0
    first_out = capsys.readouterr().out
    assert "cedict: downloaded" in first_out
    assert "unihan: downloaded" in first_out

    assert sources.main(["all"]) == 0
    second_out = capsys.readouterr().out
    assert "cedict: cached" in second_out
    assert "unihan: cached" in second_out


def test_content_source_records_are_valid_and_match_config() -> None:
    records = sources.load_source_records()
    files = {p.name for p in config.CONTENT_SOURCES.glob("*.json")}
    assert {"wordfreq.json", "subtlex-ch.json", "cc-cedict.json", "unihan.json", "junda.json"}.issubset(files)

    by_filename = {
        p.name: json.loads(p.read_text(encoding="utf-8"))
        for p in sorted(config.CONTENT_SOURCES.glob("*.json"))
    }

    assert by_filename["cc-cedict.json"]["url"] == config.SOURCES["cedict"].url
    assert by_filename["cc-cedict.json"]["sha256"] == config.SOURCES["cedict"].sha256
    assert by_filename["unihan.json"]["url"] == config.SOURCES["unihan"].url
    assert by_filename["unihan.json"]["sha256"] == config.SOURCES["unihan"].sha256
    assert by_filename["junda.json"]["url"] == config.SOURCES["junda"].url
    assert by_filename["junda.json"]["sha256"] == config.SOURCES["junda"].sha256
    assert by_filename["subtlex-ch.json"]["files"]["subtlex_chr"] == config.SOURCES["subtlex_chr"].url
    assert by_filename["subtlex-ch.json"]["files"]["subtlex_wf"] == config.SOURCES["subtlex_wf"].url
    assert by_filename["subtlex-ch.json"]["sha256"]["subtlex_chr"] == config.SOURCES["subtlex_chr"].sha256
    assert by_filename["subtlex-ch.json"]["sha256"]["subtlex_wf"] == config.SOURCES["subtlex_wf"].sha256

    assert by_filename["junda.json"]["shipped"] is False
    assert by_filename["junda.json"]["non_commercial"] is True

    for record in records:
        if record["shipped"]:
            assert record["non_commercial"] is False


def test_shipped_non_commercial_source_is_rejected(tmp_path: Path) -> None:
    junda_record = json.loads((config.CONTENT_SOURCES / "junda.json").read_text(encoding="utf-8"))
    junda_record["shipped"] = True
    (tmp_path / "junda.json").write_text(json.dumps(junda_record), encoding="utf-8")

    with pytest.raises(ValueError, match="non_commercial"):
        sources.load_source_records(tmp_path)


def test_check_script_modes_before_downstream_targets_exist() -> None:
    check_script = config.ROOT / "scripts" / "check.sh"
    assert check_script.is_file()

    if not (config.ROOT / "HanziKit" / "Package.swift").exists():
        kit_result = subprocess.run(
            [str(check_script), "kit"],
            cwd=config.ROOT,
            capture_output=True,
            text=True,
            check=False,
        )
        assert kit_result.returncode == 0
        assert "skipped" in kit_result.stdout.lower()

        for mode, kpi_name in (
            ("kpi-fsrs", "fsrs"),
            ("kpi-matching", "matching"),
            ("kpi-variants", "variants"),
        ):
            res = subprocess.run(
                [str(check_script), mode],
                cwd=config.ROOT,
                capture_output=True,
                text=True,
                check=False,
            )
            assert res.returncode == 1
            assert f"KPI {kpi_name}: FAIL" in res.stdout

    for mode, kpi_name, module_file in (
        ("kpi-content", "content", "verify_content.py"),
        ("kpi-coverage", "coverage", "coverage.py"),
        ("kpi-gloss", "gloss", "verify_gloss.py"),
        ("kpi-audio", "audio", "verify_audio.py"),
        ("kpi-categories", "categories", "verify_categories.py"),
    ):
        if not (config.TOOLS / "hanzi_tools" / module_file).exists():
            res = subprocess.run(
                [str(check_script), mode],
                cwd=config.ROOT,
                capture_output=True,
                text=True,
                check=False,
            )
            assert res.returncode == 1
            assert f"KPI {kpi_name}: FAIL" in res.stdout


def test_check_script_swift_kpis_enforce_nonzero_tests_and_sample_counts(tmp_path: Path) -> None:
    fake_repo = tmp_path / "repo"
    (fake_repo / "scripts").mkdir(parents=True)
    (fake_repo / "HanziKit").mkdir(parents=True)
    (fake_repo / "HanziKit" / "Package.swift").write_text("// stub\n", encoding="utf-8")

    check_copy = fake_repo / "scripts" / "check.sh"
    shutil.copy2(config.ROOT / "scripts" / "check.sh", check_copy)

    fake_bin = tmp_path / "bin"
    fake_bin.mkdir()
    fake_swift = fake_bin / "swift"

    env = dict(os.environ)
    env["PATH"] = f"{fake_bin}:{env.get('PATH', '')}"

    def _run_kpi(mode: str, script_body: str) -> subprocess.CompletedProcess[str]:
        fake_swift.write_text(f"#!/usr/bin/env bash\n{script_body}\n", encoding="utf-8")
        fake_swift.chmod(fake_swift.stat().st_mode | stat.S_IXUSR)
        return subprocess.run(
            [str(check_copy), mode],
            cwd=fake_repo,
            env=env,
            capture_output=True,
            text=True,
            check=False,
        )

    # Zero tests must fail even if a count marker is printed.
    zero_xctest = _run_kpi(
        "kpi-fsrs",
        "echo 'KPI_COUNT fsrs sequences=50'\necho 'Executed 0 tests, with 0 failures (0 unexpected) in 0.000 seconds'",
    )
    assert zero_xctest.returncode == 1
    assert "KPI fsrs: FAIL" in zero_xctest.stdout

    zero_swift_testing = _run_kpi(
        "kpi-variants",
        "echo 'Test run with 0 tests passed after 0.001 seconds.'",
    )
    assert zero_swift_testing.returncode == 1
    assert "KPI variants: FAIL" in zero_swift_testing.stdout

    # kpi-fsrs: single passing test without count marker or with < 50 sequences must fail; >= 50 passes.
    fsrs_missing_count = _run_kpi(
        "kpi-fsrs",
        "echo 'Executed 1 test, with 0 failures (0 unexpected) in 0.010 seconds'",
    )
    assert fsrs_missing_count.returncode == 1
    assert "KPI fsrs: FAIL" in fsrs_missing_count.stdout

    fsrs_too_few = _run_kpi(
        "kpi-fsrs",
        "echo 'KPI_COUNT fsrs sequences=49'\necho 'Executed 1 test, with 0 failures (0 unexpected) in 0.010 seconds'",
    )
    assert fsrs_too_few.returncode == 1
    assert "KPI fsrs: FAIL" in fsrs_too_few.stdout

    fsrs_exact = _run_kpi(
        "kpi-fsrs",
        "echo 'KPI_COUNT fsrs sequences=50'\necho 'Executed 1 test, with 0 failures (0 unexpected) in 0.123 seconds'",
    )
    assert fsrs_exact.returncode == 0
    assert "KPI fsrs: PASS" in fsrs_exact.stdout

    fsrs_above_swift_testing = _run_kpi(
        "kpi-fsrs",
        "echo 'Executed 0 tests, with 0 failures'\n"
        "echo 'KPI_COUNT fsrs sequences=64'\n"
        "echo 'Test run with 1 test in 1 suite passed after 0.050 seconds.'",
    )
    assert fsrs_above_swift_testing.returncode == 0
    assert "KPI fsrs: PASS" in fsrs_above_swift_testing.stdout

    fsrs_fail_exit = _run_kpi(
        "kpi-fsrs",
        "echo 'KPI_COUNT fsrs sequences=50'\necho 'Executed 1 test, with 1 failure'; exit 1",
    )
    assert fsrs_fail_exit.returncode == 1
    assert "KPI fsrs: FAIL" in fsrs_fail_exit.stdout

    # kpi-matching: requires exactly 200 pairs.
    matching_missing = _run_kpi(
        "kpi-matching",
        "echo 'Executed 1 test, with 0 failures (0 unexpected) in 0.010 seconds'",
    )
    assert matching_missing.returncode == 1
    assert "KPI matching: FAIL" in matching_missing.stdout

    matching_too_few = _run_kpi(
        "kpi-matching",
        "echo 'KPI_COUNT matching pairs=199'\necho 'Executed 1 test, with 0 failures (0 unexpected) in 0.010 seconds'",
    )
    assert matching_too_few.returncode == 1
    assert "KPI matching: FAIL" in matching_too_few.stdout

    matching_too_many = _run_kpi(
        "kpi-matching",
        "echo 'KPI_COUNT matching pairs=201'\necho 'Executed 1 test, with 0 failures (0 unexpected) in 0.010 seconds'",
    )
    assert matching_too_many.returncode == 1
    assert "KPI matching: FAIL" in matching_too_many.stdout

    matching_duplicate = _run_kpi(
        "kpi-matching",
        "echo 'KPI_COUNT matching pairs=200'\n"
        "echo 'KPI_COUNT matching pairs=200'\n"
        "echo 'Executed 2 tests, with 0 failures (0 unexpected) in 0.010 seconds'",
    )
    assert matching_duplicate.returncode == 1
    assert "KPI matching: FAIL" in matching_duplicate.stdout

    matching_exact = _run_kpi(
        "kpi-matching",
        "echo 'KPI_COUNT matching pairs=200'\necho 'Executed 1 test, with 0 failures (0 unexpected) in 0.050 seconds'",
    )
    assert matching_exact.returncode == 0
    assert "KPI matching: PASS" in matching_exact.stdout

    # kpi-variants: requires >= 1 executed test with 0 failures.
    variants_pass = _run_kpi(
        "kpi-variants",
        "echo 'Executed 4 tests, with 0 failures (0 unexpected) in 0.020 seconds'",
    )
    assert variants_pass.returncode == 0
    assert "KPI variants: PASS" in variants_pass.stdout
