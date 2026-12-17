"""Pinned source downloader, checksum verification, and source-record checks."""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import sys
import tempfile
import urllib.request
from collections.abc import Mapping, Sequence
from pathlib import Path
from typing import Any

from . import config

USER_AGENT = "hanzi-tools/0.1 (+https://github.com/local/hanzi)"
CHUNK_SIZE = 65536


class ChecksumMismatchError(ValueError):
    """Raised when a downloaded or cached source does not match its pinned SHA-256."""


def sha256_file(path: Path) -> str:
    """Return the lowercase SHA-256 hex digest of a file."""
    digest = hashlib.sha256()
    with path.open("rb") as handle:
        while True:
            chunk = handle.read(CHUNK_SIZE)
            if not chunk:
                break
            digest.update(chunk)
    return digest.hexdigest()


def _download_and_hash(url: str, dest_dir: Path, filename: str) -> tuple[Path, str]:
    """Download ``url`` into a temporary file inside ``dest_dir`` and return ``(tmp_path, sha256)``."""
    dest_dir.mkdir(parents=True, exist_ok=True)
    request = urllib.request.Request(url, headers={"User-Agent": USER_AGENT})
    tmp_path: Path | None = None
    try:
        with tempfile.NamedTemporaryFile(
            dir=dest_dir,
            prefix=f".{filename}.",
            suffix=".tmp",
            delete=False,
        ) as tmp_file:
            tmp_path = Path(tmp_file.name)
            digest = hashlib.sha256()
            with urllib.request.urlopen(request, timeout=120) as response:
                while True:
                    chunk = response.read(CHUNK_SIZE)
                    if not chunk:
                        break
                    tmp_file.write(chunk)
                    digest.update(chunk)
        return tmp_path, digest.hexdigest()
    except Exception:
        if tmp_path is not None and tmp_path.exists():
            tmp_path.unlink()
        raise


def _resolve_cache_dir(cache_dir: Path | None) -> Path:
    """Resolve the cache directory, honouring ``cache_dir`` then ``HANZI_CACHE`` then ``config.CACHE``."""
    if cache_dir is not None:
        return cache_dir
    env_cache = os.environ.get("HANZI_CACHE", "").strip()
    if env_cache:
        return Path(env_cache).expanduser()
    return config.CACHE


def _fetch_with_status(
    name: str,
    *,
    cache_dir: Path | None = None,
    sources: Mapping[str, config.SourceSpec] | None = None,
) -> tuple[Path, bool]:
    """Fetch a source into cache and return ``(path, downloaded)``."""
    source_map = config.SOURCES if sources is None else sources
    if name not in source_map:
        raise KeyError(f"Unknown source: {name!r}")

    spec = source_map[name]
    expected = spec.sha256.strip().lower()
    if not expected:
        raise ValueError(f"Source {name!r} has no pinned SHA-256 checksum")

    cache_root = _resolve_cache_dir(cache_dir)
    dest_dir = cache_root / name
    dest = dest_dir / spec.filename

    if dest.is_file():
        actual = sha256_file(dest)
        if actual != expected:
            raise ChecksumMismatchError(
                f"Checksum mismatch for source '{name}' (cached at {dest}): "
                f"expected {expected}, got {actual}"
            )
        return dest, False

    tmp_path, actual = _download_and_hash(spec.url, dest_dir, spec.filename)
    if actual != expected:
        tmp_path.unlink(missing_ok=True)
        raise ChecksumMismatchError(
            f"Checksum mismatch for source '{name}' ({spec.url}): "
            f"expected {expected}, got {actual}"
        )

    os.replace(tmp_path, dest)
    return dest, True


def fetch(
    name: str,
    *,
    cache_dir: Path | None = None,
    sources: Mapping[str, config.SourceSpec] | None = None,
) -> Path:
    """Download a pinned source once into ``tools/.cache/<name>/`` and verify its SHA-256."""
    path, _ = _fetch_with_status(name, cache_dir=cache_dir, sources=sources)
    return path


def validate_source_record(record: Mapping[str, Any], *, origin: str = "<record>") -> None:
    """Validate a single ``Content/sources/<name>.json`` record."""
    for field in ("name", "url", "licence", "credit"):
        value = record.get(field)
        if not isinstance(value, str) or not value.strip():
            raise ValueError(f"{origin}: missing or empty string field '{field}'")

    has_revision = isinstance(record.get("revision"), str) and bool(record["revision"].strip())
    sha_value = record.get("sha256")
    has_sha256 = (
        (isinstance(sha_value, str) and bool(sha_value.strip()))
        or (
            isinstance(sha_value, dict)
            and bool(sha_value)
            and all(isinstance(k, str) and isinstance(v, str) and v.strip() for k, v in sha_value.items())
        )
    )
    if not (has_revision or has_sha256):
        raise ValueError(f"{origin}: must include a non-empty 'revision' or 'sha256'")

    evidence = record.get("licence_evidence")
    if not isinstance(evidence, Mapping):
        raise ValueError(f"{origin}: 'licence_evidence' must be an object with 'quote' and 'where'")
    for subfield in ("quote", "where"):
        subvalue = evidence.get(subfield)
        if not isinstance(subvalue, str) or not subvalue.strip():
            raise ValueError(f"{origin}: 'licence_evidence.{subfield}' must be a non-empty string")

    shipped = record.get("shipped")
    non_commercial = record.get("non_commercial")
    if not isinstance(shipped, bool):
        raise ValueError(f"{origin}: 'shipped' must be a boolean")
    if not isinstance(non_commercial, bool):
        raise ValueError(f"{origin}: 'non_commercial' must be a boolean")

    if shipped and non_commercial:
        raise ValueError(
            f"{origin}: shipped source '{record['name']}' is marked non_commercial=true; "
            "every shipped source must allow commercial use"
        )


def load_source_records(sources_dir: Path | None = None) -> list[dict[str, Any]]:
    """Load and validate all JSON source records from ``Content/sources/``."""
    directory = config.CONTENT_SOURCES if sources_dir is None else sources_dir
    if not directory.is_dir():
        raise FileNotFoundError(f"Sources directory not found: {directory}")

    paths = sorted(directory.glob("*.json"))
    if not paths:
        raise ValueError(f"No source JSON files found in {directory}")

    records: list[dict[str, Any]] = []
    for path in paths:
        with path.open("r", encoding="utf-8") as handle:
            data = json.load(handle)
        if not isinstance(data, dict):
            raise ValueError(f"{path.name}: top-level JSON value must be an object")
        validate_source_record(data, origin=path.name)
        records.append(data)
    return records


def main(argv: Sequence[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        prog="python -m hanzi_tools.sources",
        description="Fetch and verify pinned external data sources.",
    )
    parser.add_argument(
        "names",
        nargs="+",
        help="Source names to fetch, or 'all' to fetch every pinned source.",
    )
    args = parser.parse_args(argv)

    if args.names == ["all"]:
        targets = list(config.SOURCES.keys())
    elif "all" in args.names:
        parser.error("'all' cannot be combined with individual source names")
    else:
        targets = list(args.names)

    for name in targets:
        path, downloaded = _fetch_with_status(name)
        status = "downloaded" if downloaded else "cached"
        print(f"{name}: {status} -> {path}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
