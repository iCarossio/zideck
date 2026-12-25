#!/usr/bin/env bash
# Build, check, and (for the later upload ticket) ship a TestFlight archive.
# The App Store Connect key is read only from ~/.appstoreconnect/private_keys/.
# Its IDs and the tester addresses come from the environment or a private repository.
# This script never enables shell tracing and never prints the key or a signed token.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

TEAM_ID="RV5QWCVRL2"
ARCHIVE="$ROOT/build/Hanzi.xcarchive"
APP="$ARCHIVE/Products/Applications/Hanzi.app"
EXPORT_PLIST="$ROOT/scripts/ExportOptions.plist"
RELEASE_JSON="$ROOT/build/release.json"
MUTATION_LOG="$ROOT/build/release-mutations.log"
# Builds up to 1.0.1 (204) were numbered by the commit count of an earlier repository.
# This one has fewer commits, so its count starts here to stay above them.
BUILD_NUMBER_BASE=200
# This repository is public. Private variables are in release.env of this private one.
PRIVATE_REPO="${ZIDECK_PRIVATE_REPO:-iCarossio/zideck-private}"

usage() {
  cat >&2 <<'EOF'
Usage: scripts/testflight.sh <command>

Commands:
  archive [--dry-run | --manual]
                        Build an archive. --manual uses the installed App Store profile.
  auth                  Read-only App Store Connect checks. Changes nothing.
  upload                Upload the export recorded in build/release.json.
  distribute [--bootstrap-owner]
                        Assign the build to Owner and Friends & Family and submit for
                        beta review if required. --bootstrap-owner sets up internal testing.
  status [--wait | --bootstrap-owner]
                        Report processing, group assignments, and beta review state.
                        --wait polls processing for up to 60 minutes.
EOF
}

die() {
  echo "$*" >&2
  exit 1
}

log_mutation() {
  mkdir -p "$ROOT/build"
  printf '%s %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$1" >>"$MUTATION_LOG"
}

bundle_id() {
  python3 -c '
import pathlib, re, sys
text = pathlib.Path(sys.argv[1]).read_text()
match = re.search(r"^\s*PRODUCT_BUNDLE_IDENTIFIER:\s*(\S+)\s*$", text, re.M)
if not match:
    raise SystemExit("PRODUCT_BUNDLE_IDENTIFIER is missing from project.yml")
print(match.group(1))
' "$ROOT/project.yml"
}

plist_get() {
  /usr/libexec/PlistBuddy -c "Print $2" "$1"
}

project_version() {
  python3 -c '
import pathlib, re, sys
found = re.findall(r"^\s*VERSION:\s*\"?([^\"\s]+)\"?\s*$", pathlib.Path(sys.argv[1]).read_text(), re.M)
if len(found) != 1:
    raise SystemExit("project.yml must set VERSION exactly once")
print(found[0])
' "$ROOT/project.yml"
}

resolve_version() {
  if [[ -z "${VERSION:-}" ]]; then
    VERSION="$(project_version)"
  fi
  if [[ -z "${BUILD_NUMBER:-}" ]]; then
    local commits
    commits="$(git rev-list --count HEAD)"
    BUILD_NUMBER="$((BUILD_NUMBER_BASE + commits))"
  fi
  if [[ ! "$VERSION" =~ ^[0-9A-Za-z.][0-9A-Za-z.+_-]*$ ]]; then
    die "VERSION is not a marketing version"
  fi
  if [[ ! "$BUILD_NUMBER" =~ ^[0-9]+$ ]]; then
    die "BUILD_NUMBER must be a whole number"
  fi
  export VERSION BUILD_NUMBER
  echo "archive: version ${VERSION} build ${BUILD_NUMBER}"
}

# Rewrites a log in place. The key path, key id, issuer id, and addresses never stay in it.
redact_log() {
  local log="$1"
  [[ -f "$log" ]] || return 0
  python3 - "$log" <<'PY'
import os
import pathlib
import re
import sys

path = pathlib.Path(sys.argv[1])
text = path.read_text(errors="replace")
secrets = []
for name in (
    "ASC_KEY_PATH",
    "ASC_OWNER_EMAIL",
    "ASC_EXTRA_TESTER_EMAILS",
    "ASC_KEY_ID",
    "ASC_ISSUER_ID",
):
    value = os.environ.get(name) or ""
    if value:
        secrets.append(value)
extra = os.environ.get("ASC_EXTRA_TESTER_EMAILS") or ""
for part in extra.split(","):
    part = part.strip()
    if part:
        secrets.append(part)
for secret in sorted(set(secrets), key=len, reverse=True):
    if len(secret) >= 4:
        text = text.replace(secret, "[redacted]")
text = re.sub(r"\S*AuthKey_[A-Za-z0-9]+\.p8", "[redacted]", text)
text = re.sub(
    r"(-authenticationKey(?:ID|IssuerID|Path)(?:=|\s+))\S+",
    r"\1[redacted]",
    text,
)
text = re.sub(r"[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}", "[redacted]", text)
path.write_text(text)
PY
}

run_logged() {
  local name="$1"
  local seconds="$2"
  shift 2
  mkdir -p "$ROOT/build"
  local log="$ROOT/build/${name}.log"
  set +e
  timeout -k 30s "$seconds" "$@" >"$log" 2>&1
  local status=$?
  set -e
  redact_log "$log"
  if [[ "$status" -ne 0 ]]; then
    echo "${name}: failed (exit ${status})" >&2
    tail -n 40 "$log" >&2
    exit "$status"
  fi
}

# The NAME=value lines of release.env in PRIVATE_REPO. Without access to it, for example offline,
# the files in ~/.appstoreconnect/. Only load_private_env reads this: never print it.
private_env_text() {
  local text file
  if text="$(timeout -k 5s 20s gh api "repos/${PRIVATE_REPO}/contents/release.env" \
    -H "Accept: application/vnd.github.raw" 2>/dev/null)"; then
    printf '%s\n' "$text"
    return
  fi
  echo "private variables: no access to ${PRIVATE_REPO}, using ~/.appstoreconnect" >&2
  for file in "${HOME}/.appstoreconnect/hanzi.env" "${HOME}/.appstoreconnect/hanzi-testers.env"; do
    if [[ -f "$file" ]]; then
      cat "$file"
      echo
    fi
  done
}

# A value already set in the environment wins. Prints no value.
load_private_env() {
  local pattern='^[[:space:]]*(export[[:space:]]+)?(ASC_KEY_ID|ASC_ISSUER_ID|ASC_OWNER_EMAIL|ASC_EXTRA_TESTER_EMAILS)=(.*)$'
  local line name value
  while IFS= read -r line; do
    [[ "$line" =~ $pattern ]] || continue
    name="${BASH_REMATCH[2]}"
    value="${BASH_REMATCH[3]}"
    value="${value%"${value##*[![:space:]]}"}"
    case "$value" in
      \"*\" | \'*\') value="${value:1:${#value}-2}" ;;
    esac
    if [[ -z "${!name:-}" ]]; then
      printf -v "$name" '%s' "$value"
    fi
  done < <(private_env_text)
}

# Reads the key path into ASC_KEY_PATH. Does not print the path or the key.
# archive --dry-run returns before this function is called.
asc_require_key() {
  load_private_env
  local id="${ASC_KEY_ID:-}"
  local issuer="${ASC_ISSUER_ID:-}"
  if [[ -z "$id" || -z "$issuer" ]]; then
    die "ASC_KEY_ID and ASC_ISSUER_ID are required: set them in release.env of ${PRIVATE_REPO}"
  fi
  if [[ ! "$id" =~ ^[A-Za-z0-9]+$ ]]; then
    die "ASC_KEY_ID is not a key id"
  fi
  if [[ ! "$issuer" =~ ^[0-9a-fA-F-]+$ ]]; then
    die "ASC_ISSUER_ID is not an issuer id"
  fi
  local path="${HOME}/.appstoreconnect/private_keys/AuthKey_${id}.p8"
  if [[ -L "$path" || ! -f "$path" ]]; then
    die "App Store Connect key file is missing"
  fi
  ASC_KEY_PATH="$path"
  export ASC_KEY_PATH ASC_KEY_ID ASC_ISSUER_ID
}

asc_require_owner() {
  if [[ -z "${ASC_OWNER_EMAIL:-}" ]]; then
    die "ASC_OWNER_EMAIL is required"
  fi
  export ASC_OWNER_EMAIL
}

# Owner plus every address in ASC_EXTRA_TESTER_EMAILS. The values stay in the environment.
asc_require_testers() {
  asc_require_owner
  if [[ -z "${ASC_EXTRA_TESTER_EMAILS:-}" ]]; then
    die "ASC_EXTRA_TESTER_EMAILS is required"
  fi
  export ASC_EXTRA_TESTER_EMAILS
}

prepare_release_env() {
  export HANZI_BUNDLE_ID HANZI_RELEASE_JSON="$RELEASE_JSON" HANZI_MUTATION_LOG="$MUTATION_LOG" HANZI_TEAM_ID="$TEAM_ID"
  HANZI_BUNDLE_ID="$(bundle_id)"
  export HANZI_BUNDLE_ID
}

require_export_plist() {
  local plist="$1"
  local dest="$2"
  local method team signing manage got
  method="$(plist_get "$plist" ":method")"
  team="$(plist_get "$plist" ":teamID")"
  signing="$(plist_get "$plist" ":signingStyle")"
  manage="$(plist_get "$plist" ":manageAppVersionAndBuildNumber")"
  got="$(plist_get "$plist" ":destination")"
  local expect_signing="${3:-}"
  if [[ "$signing" != "automatic" && "$signing" != "manual" ]]; then
    die "export options do not match the release contract"
  fi
  if [[ -n "$expect_signing" && "$signing" != "$expect_signing" ]]; then
    die "export options do not match the release contract"
  fi
  if [[ "$method" != "app-store-connect" || "$team" != "$TEAM_ID" || "$manage" != "false" || "$got" != "$dest" ]]; then
    die "export options do not match the release contract"
  fi
  if [[ "$signing" == "manual" ]]; then
    local cert profile bundle
    cert="$(plist_get "$plist" ":signingCertificate")"
    bundle="$(bundle_id)"
    profile="$(plist_get "$plist" ":provisioningProfiles:${bundle}")"
    if [[ "$cert" != "Apple Distribution" || -z "$profile" ]]; then
      die "export options do not match the release contract"
    fi
  fi
}

generate_project() {
  echo "archive: xcodegen generate"
  timeout -k 10s 120s xcodegen generate
}

build_audio() {
  echo "archive: build audio"
  timeout -k 20s 20m "$ROOT/scripts/build_audio.sh"
}

xcode_version_settings() {
  printf '%s\n' \
    "VERSION=${VERSION}" \
    "BUILD_NUMBER=${BUILD_NUMBER}" \
    "MARKETING_VERSION=${VERSION}" \
    "CURRENT_PROJECT_VERSION=${BUILD_NUMBER}"
}

# Dry-run: Release, generic iOS, signing off. No credential lookup, no Apple call.
measure_app() {
  local target="$1"
  python3 - "$target" "$ROOT" <<'PY'
import hashlib
import json
import shutil
import subprocess
import sys
from pathlib import Path

app = Path(sys.argv[1])
root = Path(sys.argv[2])
repo_sources = root / "Content" / "sources"
manifest_path = root / "Content" / "audio_manifest.json"

JUNDA_PREFIX = bytes.fromhex(
    "3c21444f43545950452048544d4c205055424c494320222d2f2f5733432f2f445444"
    "2048544d4c20342e3031205472616e736974696f6e616c2f2f454e22202268747470"
    "3a2f2f7777772e77332e6f72672f54522f68746d6c342f6c6f6f73652e647464223e"
    "0d0a3c68746d6c3e0d0a3c686561643e0d0a3c7469746c653e4368696e6573652063"
    "6861726163746572206672657175656e6379206c69737420"
)
if b"Chinese character frequency list" not in JUNDA_PREFIX:
    raise SystemExit("Jun Da signature constant is wrong")

SUBTLEX_TEXT = (
    b'"Total character count: 46,841,097"',
    b'"Total word count: 33,546,516"',
)
SUBTLEX_ZIP = (b"SUBTLEX-CH-CHR", b"SUBTLEX-CH-WF")
FORBIDDEN_NAMES = {
    "junda_mo.html",
    "subtlexchchr.zip",
    "subtlexchwf.zip",
    "subtlex-ch-chr",
    "subtlex-ch-chr.xlsx",
    "subtlex-ch-wf",
    "subtlex-ch-wf.xlsx",
    "unihan.zip",
    "unihan_readings.txt",
    "unihan_irgsources.txt",
    "cedict_1_0_ts_utf-8_mdbg-20261110065512.txt.gz",
}
CACHE_SHA = {
    "de1207fcb7a3b8b5512cbdbd0a524aeaa5a4093b20f4ad6fc447bef58da6220d",
    "ac5f26c497bf3975bec52895cef039cdb72b667dc3c95f05e4ee35ca8cb97a1f",
    "72d4b18a53488da97dd63becef429fd626f9be3f1940e5463b9cd692c2ff15f5",
    "2e8921a90b9abdca2ce78b8a6af104368f848681b7afe8020043f500fbe0238a",
    "4c93ea9c1f636451729a840978f1667a53886af37ba854fdcce109721c63d43e",
}
TESTFLIGHT_LIMIT = 4 * 1024**3
OTA_WARNING = 200 * 1024 * 1024


def private_key_markers():
    begin = "BEGIN"
    texts = (
        f"{begin} PRIVATE KEY",
        f"{begin} EC PRIVATE KEY",
        f"{begin} RSA PRIVATE KEY",
        f"{begin} OPENSSH PRIVATE KEY",
    )
    return [text.encode("ascii") for text in texts]


MARKERS = private_key_markers()


def contains_marker(path: Path) -> bool:
    overlap = max(len(marker) for marker in MARKERS) - 1
    previous = b""
    with path.open("rb") as handle:
        while True:
            chunk = handle.read(1024 * 1024)
            if not chunk:
                return False
            blob = previous + chunk
            if any(marker in blob for marker in MARKERS):
                return True
            previous = blob[-overlap:]


def file_map(directory: Path) -> dict[str, Path]:
    found = {}
    for path in directory.rglob("*"):
        if path.is_symlink() or not path.is_file():
            continue
        found[path.relative_to(directory).as_posix()] = path
    return found


def commercial_hit(path: Path):
    try:
        data = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, UnicodeError, json.JSONDecodeError):
        return False
    return (
        isinstance(data, dict)
        and data.get("shipped") is True
        and data.get("non_commercial") is True
    )


def collect(bundle: Path):
    hits = []
    repo_map = file_map(repo_sources)
    if not repo_map:
        hits.append(("sources-missing", "Content/sources"))
    matched = False
    for candidate in bundle.rglob("sources"):
        if not candidate.is_dir() or candidate.is_symlink():
            continue
        bundle_map = file_map(candidate)
        same_names = set(bundle_map) == set(repo_map)
        same_bytes = same_names and all(
            bundle_map[name].read_bytes() == repo_map[name].read_bytes() for name in repo_map
        )
        if same_bytes:
            matched = True
        else:
            hits.append(("sources-mismatch", candidate.relative_to(bundle).as_posix()))
        for name, path in bundle_map.items():
            if name.endswith(".json") and commercial_hit(path):
                hits.append(("commercial-use", f"{candidate.relative_to(bundle).as_posix()}/{name}"))
    if repo_map and not matched:
        hits.append(("sources-missing", "Content/sources"))
    for path in repo_sources.glob("*.json"):
        if commercial_hit(path):
            hits.append(("commercial-use", f"Content/sources/{path.name}"))

    audio = bundle / "Audio"
    audio_files = []
    if audio.is_symlink() or not audio.is_dir():
        hits.append(("audio-missing", "Audio"))
    else:
        for path in audio.rglob("*"):
            if path.is_symlink():
                hits.append(("symlink", path.relative_to(bundle).as_posix()))
                continue
            if path.is_file() and path.stat().st_size > 0:
                audio_files.append(path)
        if not audio_files:
            hits.append(("audio-empty", "Audio"))

    for path in bundle.rglob("*"):
        if path.is_symlink():
            rel = path.relative_to(bundle).as_posix()
            if not any(kind == "symlink" and item == rel for kind, item in hits):
                hits.append(("symlink", rel))
            continue
        if not path.is_file():
            continue
        rel = path.relative_to(bundle).as_posix()
        name = path.name.casefold()
        if name in FORBIDDEN_NAMES:
            if "junda" in name:
                hits.append(("junda-name", rel))
            elif "subtlex" in name:
                hits.append(("subtlex-name", rel))
            else:
                hits.append(("cache-name", rel))
        if name.endswith(".p8"):
            hits.append(("p8", rel))
        if ".cache" in path.relative_to(bundle).parts:
            hits.append(("cache-path", rel))
        head = path.read_bytes()[:256]
        if head.startswith(JUNDA_PREFIX):
            hits.append(("junda-bytes", rel))
        if any(token in head[:128] for token in SUBTLEX_ZIP) or any(
            head.startswith(token) for token in SUBTLEX_TEXT
        ):
            hits.append(("subtlex-bytes", rel))
        if contains_marker(path):
            hits.append(("private-key", rel))
        digest = hashlib.sha256(path.read_bytes()).hexdigest()
        if digest in CACHE_SHA:
            hits.append(("cache-hash", rel))
    return hits, audio_files


def report(bundle: Path, audio_files):
    total = 0
    file_count = 0
    database = 0
    parts = {
        "syllables": 0,
        "recorded-words": 0,
        "generated-words": 0,
        "sentences": 0,
        "variants": 0,
        "other-audio": 0,
    }
    part_files = {key: 0 for key in parts}
    manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
    entries = manifest.get("entries") or {}
    generated = manifest.get("generated") or {}
    audio_bytes = 0
    for path in bundle.rglob("*"):
        if not path.is_file() or path.is_symlink():
            continue
        file_count += 1
        size = path.stat().st_size
        total += size
        rel = path.relative_to(bundle).as_posix()
        suffix = path.suffix.lower()
        if path.suffix == ".sqlite":
            database += size
        if rel.startswith("Audio/") and suffix in {".m4a", ".mp3"}:
            audio_bytes += size
            key = rel[len("Audio/") : -len(suffix)]
            source = entries.get(key)
            if key.startswith("syl/"):
                bucket = "syllables"
            elif key.startswith("word/") and (key in generated or source not in (None, "audio-cmn")):
                bucket = "generated-words"
            elif key.startswith("word/"):
                bucket = "recorded-words"
            elif key.startswith("sent/"):
                bucket = "sentences"
            elif key.startswith("var/"):
                bucket = "variants"
            else:
                bucket = "other-audio"
            parts[bucket] += size
            part_files[bucket] += 1
    present = 0
    generated_present = 0
    audio_root = bundle / "Audio"
    for key in entries:
        if any((audio_root / f"{key}{suffix}").is_file() for suffix in (".m4a", ".mp3")):
            present += 1
    for key in generated:
        if any((audio_root / f"{key}{suffix}").is_file() for suffix in (".m4a", ".mp3")):
            generated_present += 1
    print(f"archive: app bytes {total}")
    print(f"archive: file count {file_count}")
    print(f"archive: audio bytes {audio_bytes}")
    print(f"archive: audio files {len(audio_files)}")
    print(f"archive: database bytes {database}")
    for name in (
        "syllables",
        "recorded-words",
        "generated-words",
        "sentences",
        "variants",
        "other-audio",
    ):
        print(f"archive: {name} bytes {parts[name]} files {part_files[name]}")
    print(f"archive: manifest coverage {present}/{len(entries)}")
    print(f"archive: generated coverage {generated_present}/{len(generated)}")
    print(f"archive: omitted asr_failed {len(manifest.get('asr_failed') or {})}")
    print(
        "archive: TestFlight bundle limit "
        f"{TESTFLIGHT_LIMIT} bytes: {'under' if total < TESTFLIGHT_LIMIT else 'over'}"
    )
    print(
        "archive: 200 MiB over-the-air warning line: "
        f"{'under' if total < OTA_WARNING else 'over'}"
    )
    if parts["generated-words"] == 0 and parts["sentences"] == 0 and parts["variants"] == 0:
        print(
            "archive: provisional: generated words, sentences and variants are missing; "
            "ANT-2545 measures the final bundle"
        )
    if total > OTA_WARNING and audio_bytes and audio_files:
        bitrate = sample_bitrate(audio_files[0])
        if bitrate:
            at_32 = audio_bytes * 32000 // bitrate
            at_24 = audio_bytes * 24000 // bitrate
            print(
                f"archive: bitrate note: sample {bitrate} bps, audio {audio_bytes} bytes; "
                f"32 kbps would be about {at_32} bytes (save about {audio_bytes - at_32}); "
                f"24 kbps would be about {at_24} bytes (save about {audio_bytes - at_24}). "
                "Nothing was removed."
            )
    return total


def sample_bitrate(path: Path):
    proc = subprocess.run(
        ["afinfo", str(path)],
        check=False,
        capture_output=True,
        text=True,
    )
    for line in proc.stdout.splitlines():
        if "bit rate" in line and "bits per second" in line:
            digits = "".join(ch for ch in line if ch.isdigit())
            if digits:
                return int(digits)
    return None


def expect(hits, kind):
    paths = [item for got, item in hits if got == kind]
    if not paths:
        raise SystemExit(f"probe did not reject {kind}")
    return paths[0]


def write_probe(bundle: Path, relative: str, payload: bytes) -> None:
    path = bundle / relative
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(payload)


def probe(bundle: Path):
    work = root / "build" / "bundle-probes"
    if work.exists():
        shutil.rmtree(work)
    work.mkdir(parents=True)
    marker = MARKERS[0]
    cases = (
        (
            "junda",
            "junda_mo.html",
            JUNDA_PREFIX + b"\n",
            ("junda-name", "junda-bytes"),
            "analysis-only Jun Da (name and content signature)",
        ),
        (
            "subtlex",
            "SUBTLEX-CH-WF",
            SUBTLEX_TEXT[1] + b"\n",
            ("subtlex-name", "subtlex-bytes"),
            "analysis-only SUBTLEX-CH (name and content signature)",
        ),
    )
    try:
        for name, filename, payload, kinds, label in cases:
            dest = work / name
            subprocess.run(["cp", "-cR", str(bundle), str(dest)], check=True)
            write_probe(dest, filename, payload)
            hits, _ = collect(dest)
            shown = []
            for kind in kinds:
                shown.append(expect(hits, kind))
            print(f"archive: reject {label}: {', '.join(shown)}")
            shutil.rmtree(dest)
        dest = work / "key"
        subprocess.run(["cp", "-cR", str(bundle), str(dest)], check=True)
        write_probe(dest, "license.txt", b"-----" + marker + b"-----\n")
        write_probe(dest, "not-a-key.p8", b"not a key\n")
        hits, _ = collect(dest)
        key_path = expect(hits, "private-key")
        p8_path = expect(hits, "p8")
        print(f"archive: reject private key (content marker, extension .p8): {key_path}, {p8_path}")
        shutil.rmtree(dest)
        dest = work / "commercial"
        subprocess.run(["cp", "-cR", str(bundle), str(dest)], check=True)
        hits, _ = collect(dest)
        source_dirs = [
            path for path in dest.rglob("sources") if path.is_dir() and not path.is_symlink()
        ]
        if not source_dirs:
            raise SystemExit("probe could not find bundled sources")
        commercial = source_dirs[0] / "probe-commercial.json"
        commercial.write_text(
            '{"shipped": true, "non_commercial": true}\n',
            encoding="utf-8",
        )
        hits, _ = collect(dest)
        print(f"archive: reject commercial-use: {expect(hits, 'commercial-use')}")
        shutil.rmtree(dest)
    finally:
        shutil.rmtree(work, ignore_errors=True)


hits, audio_files = collect(app)
blocking = [
    f"{kind}: {item}"
    for kind, item in hits
]
if blocking:
    print("archive: bundle rejected")
    for line in blocking:
        print(f"archive: {line}")
    raise SystemExit(1)
print(f"archive: audio check: Audio holds {len(audio_files)} real files")
print("archive: sources check: bundled attribution files match Content/sources")
report(app, audio_files)
probe(app)
PY
}

try_logged() {
  local name="$1"
  local seconds="$2"
  shift 2
  mkdir -p "$ROOT/build"
  local log="$ROOT/build/${name}.log"
  set +e
  timeout -k 30s "$seconds" "$@" >"$log" 2>&1
  local status=$?
  set -e
  redact_log "$log"
  TRY_STATUS="$status"
  TRY_LOG="$log"
  [[ "$status" -eq 0 ]]
}

signing_refused() {
  python3 - "$1" <<'PY'
import sys
from pathlib import Path

text = Path(sys.argv[1]).read_text(errors="replace")
needles = (
    "conflicting provisioning settings",
    "conflicting code signing identity",
    "Cloud signing permission error",
    "cloud-managed distribution",
    "No profiles for",
    "No provisioning profiles",
    "requires a provisioning profile",
    "No signing certificate",
    "no devices from which to generate",
    "doesn't include signing certificate",
    "No matching provisioning profiles found",
)
raise SystemExit(0 if any(needle in text for needle in needles) else 1)
PY
}

# Optional voice packs are user-supplied study audio and never ship (ANT-2831).
audit_voice_pack() {
  local target="$1"
  (cd "$ROOT/tools" && timeout -k 10s 300s uv run python -m hanzi_tools.voices audit "$target") \
    || die "voice pack files found in ${target}"
}

# A new archive makes the previous release metadata stale. Remove it first, so a
# rejected build can never be uploaded under the previous build's release.json.
invalidate_release() {
  rm -f "$RELEASE_JSON" "$ROOT/build/release-signing.plist"
}

check_archived_app() {
  local expected="$1"
  [[ -d "$APP" ]] || die "archive: app bundle is missing"
  local bundled_id bundled_version bundled_build
  bundled_id="$(plist_get "$APP/Info.plist" CFBundleIdentifier)"
  bundled_version="$(plist_get "$APP/Info.plist" CFBundleShortVersionString)"
  bundled_build="$(plist_get "$APP/Info.plist" CFBundleVersion)"
  if [[ "$bundled_id" != "$expected" || "$bundled_version" != "$VERSION" || "$bundled_build" != "$BUILD_NUMBER" ]]; then
    die "archive: signed bundle does not match ${expected} ${VERSION} ${BUILD_NUMBER}"
  fi
  audit_voice_pack "$APP"
  ARCHIVED_ID="$bundled_id"
  ARCHIVED_VERSION="$bundled_version"
  ARCHIVED_BUILD="$bundled_build"
}

write_export_plist() {
  local dest="$1"
  local style="$2"
  local profile_name="$3"
  local out="$4"
  local bundle
  bundle="$(bundle_id)"
  python3 - "$out" "$dest" "$style" "$profile_name" "$TEAM_ID" "$bundle" <<'PY'
import plistlib
import sys

out, dest, style, profile, team, bundle = sys.argv[1:]
data = {
    "destination": dest,
    "manageAppVersionAndBuildNumber": False,
    "method": "app-store-connect",
    "signingStyle": style,
    "teamID": team,
}
if style == "manual":
    if not profile:
        raise SystemExit("export options do not match the release contract")
    data["signingCertificate"] = "Apple Distribution"
    data["provisioningProfiles"] = {bundle: profile}
elif style != "automatic":
    raise SystemExit("export options do not match the release contract")
with open(out, "wb") as handle:
    plistlib.dump(data, handle, fmt=plistlib.FMT_XML)
PY
  require_export_plist "$out" "$dest" "$style"
}

install_embedded_profile() {
  python3 - "$1" <<'PY'
import plistlib
import subprocess
import sys
from pathlib import Path

app = Path(sys.argv[1])
profile = app / "embedded.mobileprovision"
decoded = subprocess.run(
    ["security", "cms", "-D", "-i", str(profile)],
    capture_output=True,
    check=False,
)
if decoded.returncode != 0 or not decoded.stdout:
    raise SystemExit("archive: provisioning profile is missing")
plist = plistlib.loads(decoded.stdout)
uuid = str(plist.get("UUID") or "")
if not uuid or "/" in uuid or uuid.startswith("."):
    raise SystemExit("archive: profile uuid is missing")
raw = profile.read_bytes()
for folder in (
    Path.home() / "Library/MobileDevice/Provisioning Profiles",
    Path.home() / "Library/Developer/Xcode/UserData/Provisioning Profiles",
):
    folder.mkdir(parents=True, exist_ok=True)
    (folder / f"{uuid}.mobileprovision").write_bytes(raw)
PY
}

finish_export() {
  local plist="$1"
  local ipa
  ipa="$(find "$ROOT/build/export" -name '*.ipa' -type f)"
  [[ -n "$ipa" && "$(printf '%s\n' "$ipa" | wc -l | tr -d ' ')" -eq 1 ]] || die "archive: expected one ipa"
  verify_ipa "$ipa" "$ARCHIVED_ID" "$ARCHIVED_VERSION" "$ARCHIVED_BUILD"
  cp "$plist" "$ROOT/build/release-signing.plist"
  python3 -c 'import json, pathlib, sys; pathlib.Path(sys.argv[1]).write_text(json.dumps({"bundleId": sys.argv[2], "version": sys.argv[3], "buildNumber": sys.argv[4]}, indent=2) + "\n")' \
    "$RELEASE_JSON" "$ARCHIVED_ID" "$ARCHIVED_VERSION" "$ARCHIVED_BUILD"
  echo "archive: wrote build/release.json"
}

export_signed_archive_manual() {
  local signature profile_name export_plist
  signature="$(describe_signature "$APP")" || die "archive: signed app is not an App Store signature"
  printf '%s\n' "$signature"
  profile_name="$(printf '%s\n' "$signature" | sed -n 's/^archive: profile //p')"
  [[ -n "$profile_name" && "$(printf '%s\n' "$profile_name" | wc -l | tr -d ' ')" -eq 1 ]] || die "archive: profile name is missing"
  if [[ "${1:-}" != "--manual" ]]; then
    install_embedded_profile "$APP"
  fi
  rm -rf "$ROOT/build/export"
  export_plist="$(mktemp "$ROOT/build/export-options.XXXXXX")"
  write_export_plist export manual "$profile_name" "$export_plist"
  log_mutation "signing-resources bundle=${ARCHIVED_ID} team=${TEAM_ID} action=xcodebuild-export-local"
  echo "archive: export local ipa (manual)"
  # The profile and the Apple Distribution identity are already local.
  # Export does not ask Apple to create or download signing assets.
  run_logged archive-export-manual 30m \
    xcodebuild -exportArchive \
    -archivePath "$ARCHIVE" \
    -exportPath "$ROOT/build/export" \
    -exportOptionsPlist "$export_plist"
  finish_export "$export_plist"
  rm -f "$export_plist"
}

archive_dry_run() {
  resolve_version
  build_audio
  generate_project
  mkdir -p "$ROOT/build"
  invalidate_release
  rm -rf "$ARCHIVE"
  echo "archive: xcodebuild archive (unsigned)"
  # Word-splitting is intentional: each NAME=value is one xcodebuild argument.
  # shellcheck disable=SC2046
  run_logged archive-xcodebuild 45m \
    xcodebuild archive \
    -scheme Hanzi \
    -configuration Release \
    -destination generic/platform=iOS \
    -archivePath "$ARCHIVE" \
    -derivedDataPath "$ROOT/build/DerivedData-archive" \
    CODE_SIGNING_ALLOWED=NO \
    CODE_SIGNING_REQUIRED=NO \
    $(xcode_version_settings)
  [[ -d "$APP" ]] || die "archive: app bundle is missing"
  local bundled_id bundled_version bundled_build expected
  bundled_id="$(plist_get "$APP/Info.plist" CFBundleIdentifier)"
  bundled_version="$(plist_get "$APP/Info.plist" CFBundleShortVersionString)"
  bundled_build="$(plist_get "$APP/Info.plist" CFBundleVersion)"
  expected="$(bundle_id)"
  if [[ "$bundled_id" != "$expected" || "$bundled_version" != "$VERSION" || "$bundled_build" != "$BUILD_NUMBER" ]]; then
    die "archive: bundled id ${bundled_id} version ${bundled_version} build ${bundled_build} does not match ${expected} ${VERSION} ${BUILD_NUMBER}"
  fi
  echo "archive: bundled version ${bundled_version} build ${bundled_build}"
  measure_app "$APP"
  audit_voice_pack "$APP"
}

archive_automatic() {
  local expected="$1"
  log_mutation "signing-resources bundle=${expected} team=${TEAM_ID} action=xcodebuild-archive"
  echo "archive: xcodebuild archive (automatic)"
  # Do not set CODE_SIGN_IDENTITY here. Xcode 26 treats that override as a
  # conflict with automatic signing. The archive action selects the local
  # Apple Distribution identity. The API key flags let Xcode fetch or create
  # the App Store profile. This path does not request a cloud-managed certificate.
  # shellcheck disable=SC2046
  if ! try_logged archive-xcodebuild-automatic 45m \
    xcodebuild archive \
    -scheme Hanzi \
    -configuration Release \
    -destination generic/platform=iOS \
    -archivePath "$ARCHIVE" \
    -derivedDataPath "$ROOT/build/DerivedData-archive" \
    -allowProvisioningUpdates \
    -authenticationKeyPath "$ASC_KEY_PATH" \
    -authenticationKeyID "$ASC_KEY_ID" \
    -authenticationKeyIssuerID "$ASC_ISSUER_ID" \
    "DEVELOPMENT_TEAM=${TEAM_ID}" \
    CODE_SIGN_STYLE=Automatic \
    $(xcode_version_settings)
  then
    echo "archive: automatic archive failed (exit ${TRY_STATUS})" >&2
    tail -n 40 "$TRY_LOG" >&2
    if signing_refused "$TRY_LOG"; then
      return 1
    fi
    exit "$TRY_STATUS"
  fi
  check_archived_app "$expected"
  if ! describe_signature "$APP"; then
    echo "archive: automatic archive is not signed by Apple Distribution" >&2
    return 1
  fi
  local export_plist
  export_plist="$(mktemp "$ROOT/build/export-options.XXXXXX")"
  cp "$EXPORT_PLIST" "$export_plist"
  /usr/libexec/PlistBuddy -c "Set :destination export" "$export_plist"
  require_export_plist "$export_plist" export automatic
  log_mutation "signing-resources bundle=${expected} team=${TEAM_ID} action=xcodebuild-export-local"
  echo "archive: export local ipa (automatic)"
  if ! try_logged archive-export-automatic 30m \
    xcodebuild -exportArchive \
    -archivePath "$ARCHIVE" \
    -exportPath "$ROOT/build/export" \
    -exportOptionsPlist "$export_plist" \
    -allowProvisioningUpdates \
    -authenticationKeyPath "$ASC_KEY_PATH" \
    -authenticationKeyID "$ASC_KEY_ID" \
    -authenticationKeyIssuerID "$ASC_ISSUER_ID"
  then
    echo "archive: automatic export failed (exit ${TRY_STATUS})" >&2
    tail -n 40 "$TRY_LOG" >&2
    rm -f "$export_plist"
    if signing_refused "$TRY_LOG"; then
      export_signed_archive_manual
      return 0
    fi
    exit "$TRY_STATUS"
  fi
  finish_export "$export_plist"
  rm -f "$export_plist"
}

archive_manual() {
  local expected="$1"
  local profile_name
  rm -rf "$ARCHIVE" "$ROOT/build/export"
  if [[ "${2:-}" != "--manual" ]]; then
    profile_name="$(asc_python profile | sed -n 's/^profile: name //p')"
    [[ "$profile_name" == "tech.escape.hanzi App Store" ]] || die "archive: App Store profile name does not match the Hanzi target"
  fi
  log_mutation "signing-resources bundle=${expected} team=${TEAM_ID} action=xcodebuild-archive-manual"
  echo "archive: xcodebuild archive (manual)"
  # Signing settings stay on the Hanzi target. A command-line profile
  # specifier is applied to every target, and package resource bundles reject it.
  # shellcheck disable=SC2046
  run_logged archive-xcodebuild-manual 45m \
    xcodebuild archive \
    -scheme Hanzi \
    -configuration Release \
    -destination generic/platform=iOS \
    -archivePath "$ARCHIVE" \
    -derivedDataPath "$ROOT/build/DerivedData-archive" \
    $(xcode_version_settings)
  check_archived_app "$expected"
  export_signed_archive_manual "${2:-}"
}

archive_signed() {
  if [[ "${1:-}" != "--manual" ]]; then
    asc_require_key
  fi
  resolve_version
  build_audio
  generate_project
  prepare_release_env
  require_export_plist "$EXPORT_PLIST" upload automatic
  local expected
  expected="$(bundle_id)"
  mkdir -p "$ROOT/build"
  invalidate_release
  rm -rf "$ARCHIVE" "$ROOT/build/export" "$ROOT/build/DerivedData-archive"
  if [[ "${1:-}" == "--manual" ]]; then
    archive_manual "$expected" --manual
    return
  fi
  if archive_automatic "$expected"; then
    return 0
  fi
  echo "archive: automatic signing refused; using the local Apple Distribution identity"
  archive_manual "$expected"
}

# Prints the distribution identity and profile name. Fails closed on a development signature.
describe_signature() {
  local app="$1"
  python3 - "$app" "$TEAM_ID" <<'PY'
import plistlib
import subprocess
import sys
from pathlib import Path

app = Path(sys.argv[1])
team_id = sys.argv[2]
proc = subprocess.run(
    ["codesign", "-dv", "--verbose=4", str(app)],
    capture_output=True,
    text=True,
)
authority = ""
team = ""
for line in (proc.stderr + proc.stdout).splitlines():
    if line.startswith("Authority=") and not authority:
        authority = line.split("=", 1)[1].strip()
    elif line.startswith("TeamIdentifier="):
        team = line.split("=", 1)[1].strip()
profile = app / "embedded.mobileprovision"
decoded = subprocess.run(
    ["security", "cms", "-D", "-i", str(profile)],
    capture_output=True,
)
if decoded.returncode != 0 or not decoded.stdout:
    raise SystemExit("archive: provisioning profile is missing")
plist = plistlib.loads(decoded.stdout)
name = plist.get("Name") or ""
provisioned = plist.get("ProvisionedDevices")
entitlements = plist.get("Entitlements") or {}
profile_team = (plist.get("TeamIdentifier") or [""])[0]
info = plistlib.loads((app / "Info.plist").read_bytes())
bundle = info.get("CFBundleIdentifier") or ""
app_id = entitlements.get("application-identifier") or ""
if not authority.startswith("Apple Distribution"):
    raise SystemExit("archive: signing identity is not Apple Distribution")
if team != team_id or profile_team != team_id:
    raise SystemExit(f"archive: signing team is not {team_id}")
if app_id != f"{team_id}.{bundle}":
    raise SystemExit("archive: profile bundle id does not match")
if provisioned:
    raise SystemExit("archive: profile lists devices")
if entitlements.get("get-task-allow") is True:
    raise SystemExit("archive: profile allows debugging")
if not name:
    raise SystemExit("archive: profile has no name")
print(f"archive: signing identity {authority}")
print(f"archive: profile {name}")
PY
}

verify_ipa() {
  local ipa="$1" expect_bundle="$2" expect_version="$3" expect_build="$4"
  local tmp decoded team app_id name bundle version build
  tmp="$(mktemp -d "$ROOT/build/ipa-check.XXXXXX")"
  ditto -x -k "$ipa" "$tmp"
  bundle="$(plist_get "$tmp/Payload/Hanzi.app/Info.plist" CFBundleIdentifier)"
  version="$(plist_get "$tmp/Payload/Hanzi.app/Info.plist" CFBundleShortVersionString)"
  build="$(plist_get "$tmp/Payload/Hanzi.app/Info.plist" CFBundleVersion)"
  decoded="$tmp/profile.plist"
  security cms -D -i "$tmp/Payload/Hanzi.app/embedded.mobileprovision" >"$decoded"
  team="$(plist_get "$decoded" "TeamIdentifier:0")"
  app_id="$(plist_get "$decoded" "Entitlements:application-identifier")"
  name="$(plist_get "$decoded" "Name")"
  describe_signature "$tmp/Payload/Hanzi.app"
  measure_app "$tmp/Payload/Hanzi.app"
  if ! (audit_voice_pack "$tmp/Payload/Hanzi.app"); then
    rm -rf "$tmp"
    die "ipa contains voice pack files"
  fi
  rm -rf "$tmp"
  if [[ "$bundle" != "$expect_bundle" || "$version" != "$expect_version" || "$build" != "$expect_build" ]]; then
    die "ipa Info.plist does not match the archived app"
  fi
  if [[ "$team" != "$TEAM_ID" ]]; then
    die "ipa team is not ${TEAM_ID}"
  fi
  if [[ "$app_id" != "${TEAM_ID}.${expect_bundle}" ]]; then
    die "ipa profile bundle id does not match"
  fi
  if [[ -z "$name" ]]; then
    die "ipa profile has no name"
  fi
  echo "archive: ipa team ${team} bundle ${bundle} profile present"
}

cmd_archive() {
  if [[ $# -gt 1 ]]; then
    usage
    exit 2
  fi
  case "${1:-}" in
    --dry-run) archive_dry_run ;;
    --manual|"") archive_signed "${1:-}" ;;
    *) echo "Unknown argument: $1" >&2; usage; exit 2 ;;
  esac
}

cmd_upload() {
  if [[ $# -ne 0 ]]; then
    usage
    exit 2
  fi
  asc_require_key
  prepare_release_env
  [[ -f "$RELEASE_JSON" ]] || die "upload: build/release.json is missing; run archive first"
  [[ -d "$APP" ]] || die "upload: archive is missing; run archive first"
  local bundle version build archived_bundle archived_version archived_build
  bundle="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["bundleId"])' "$RELEASE_JSON")"
  version="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["version"])' "$RELEASE_JSON")"
  build="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["buildNumber"])' "$RELEASE_JSON")"
  archived_bundle="$(plist_get "$APP/Info.plist" CFBundleIdentifier)"
  archived_version="$(plist_get "$APP/Info.plist" CFBundleShortVersionString)"
  archived_build="$(plist_get "$APP/Info.plist" CFBundleVersion)"
  if [[ "$bundle" != "$HANZI_BUNDLE_ID" || "$bundle" != "$archived_bundle" || "$version" != "$archived_version" || "$build" != "$archived_build" ]]; then
    die "upload: archive does not match build/release.json"
  fi
  local signing_plist="$ROOT/build/release-signing.plist"
  [[ -f "$signing_plist" ]] || die "upload: signing export options are missing; run archive first"
  local ipa export_plist style
  ipa="$(find "$ROOT/build/export" -name '*.ipa' -type f)"
  [[ -n "$ipa" ]] || die "upload: local export is missing; run archive first"
  export_plist="$(mktemp "$ROOT/build/export-options.XXXXXX")"
  cp "$signing_plist" "$export_plist"
  /usr/libexec/PlistBuddy -c "Set :destination upload" "$export_plist"
  style="$(plist_get "$export_plist" ":signingStyle")"
  require_export_plist "$export_plist" upload "$style"
  mkdir -p "$ROOT/build"
  rm -rf "$ROOT/build/upload"
  # The upload re-exports the archive, so audit the archived app it signs.
  audit_voice_pack "$APP"
  log_mutation "upload bundle=${bundle} version=${version} build=${build} destination=upload team=${TEAM_ID}"
  echo "upload: export archive to App Store Connect"
  if [[ "$style" == "automatic" ]]; then
    run_logged upload-export "${HANZI_UPLOAD_TIMEOUT:-120m}" \
      xcodebuild -exportArchive \
      -archivePath "$ARCHIVE" \
      -exportPath "$ROOT/build/upload" \
      -exportOptionsPlist "$export_plist" \
      -allowProvisioningUpdates \
      -authenticationKeyPath "$ASC_KEY_PATH" \
      -authenticationKeyID "$ASC_KEY_ID" \
      -authenticationKeyIssuerID "$ASC_ISSUER_ID"
  else
    run_logged upload-export "${HANZI_UPLOAD_TIMEOUT:-120m}" \
      xcodebuild -exportArchive \
      -archivePath "$ARCHIVE" \
      -exportPath "$ROOT/build/upload" \
      -exportOptionsPlist "$export_plist" \
      -authenticationKeyPath "$ASC_KEY_PATH" \
      -authenticationKeyID "$ASC_KEY_ID" \
      -authenticationKeyIssuerID "$ASC_ISSUER_ID"
  fi
  rm -f "$export_plist"
  echo "upload: sent ${bundle} ${version} ${build}"
}

asc_python() {
  python3 - "$@" <<'PY'
import base64
import json
import os
import plistlib
import subprocess
import sys
import time
import urllib.error
import urllib.parse
import urllib.request

API = "https://api.appstoreconnect.apple.com"
INTERNAL_ROLES = {"ACCOUNT_HOLDER", "ADMIN", "APP_MANAGER", "DEVELOPER", "MARKETING"}


def redact(text):
    secrets = []
    for name in (
        "ASC_KEY_PATH",
        "ASC_OWNER_EMAIL",
        "ASC_EXTRA_TESTER_EMAILS",
        "ASC_KEY_ID",
        "ASC_ISSUER_ID",
    ):
        secret = os.environ.get(name) or ""
        if secret:
            secrets.append(secret)
    extra = os.environ.get("ASC_EXTRA_TESTER_EMAILS") or ""
    for part in extra.split(","):
        part = part.strip()
        if part:
            secrets.append(part)
    for secret in sorted(set(secrets), key=len, reverse=True):
        if len(secret) >= 4:
            text = text.replace(secret, "[redacted]")
    return text


def fail(message):
    raise SystemExit(redact(message))


def b64(data):
    import base64
    return base64.urlsafe_b64encode(data).rstrip(b"=").decode("ascii")


def der_to_raw(sig):
    if not sig or sig[0] != 0x30:
        fail("could not sign the App Store Connect request")
    index = 2
    if sig[1] & 0x80:
        length_bytes = sig[1] & 0x7F
        index = 2 + length_bytes

    def read_int(pos):
        if sig[pos] != 0x02:
            fail("could not sign the App Store Connect request")
        length = sig[pos + 1]
        start = pos + 2
        value = sig[start : start + length]
        if value[:1] == b"\x00":
            value = value[1:]
        return value, start + length

    first, index = read_int(index)
    second, _ = read_int(index)
    return first.rjust(32, b"\x00")[-32:] + second.rjust(32, b"\x00")[-32:]


def signed_token():
    header = b64(
        json.dumps(
            {"alg": "ES256", "kid": os.environ["ASC_KEY_ID"], "typ": "JWT"},
            separators=(",", ":"),
        ).encode("ascii")
    )
    now = int(time.time())
    payload = b64(
        json.dumps(
            {
                "iss": os.environ["ASC_ISSUER_ID"],
                "iat": now,
                "exp": now + 600,
                "aud": "appstoreconnect-v1",
            },
            separators=(",", ":"),
        ).encode("ascii")
    )
    proc = subprocess.run(
        ["openssl", "dgst", "-sha256", "-sign", os.environ["ASC_KEY_PATH"]],
        input=f"{header}.{payload}".encode("ascii"),
        capture_output=True,
        check=False,
    )
    if proc.returncode != 0:
        fail("could not sign the App Store Connect request")
    return header + "." + payload + "." + b64(der_to_raw(proc.stdout))


def log_mutation(action):
    path = os.environ["HANZI_MUTATION_LOG"]
    os.makedirs(os.path.dirname(path), exist_ok=True)
    stamp = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())
    with open(path, "a", encoding="utf-8") as handle:
        handle.write(f"{stamp} {action}\n")


def allow_write(method, path, purpose, body):
    gate = allow_write.gate
    if method != "GET" and "/v1/certificates" in path:
        fail("refused write")
    group_ids = gate.get("existing_group_ids")
    if group_ids is not None:
        if len(group_ids) != 2 or purpose not in {
            "build-assignment", "build-compliance", "beta-review"
        }:
            fail("refused write")
    elif gate.get("group_id"):
        group_ids = {gate["group_id"]}
    else:
        group_ids = set()
    if purpose == "beta-group-owner" and method == "POST" and path == "/v1/betaGroups":
        data = body["data"]
        attributes = data["attributes"]
        app = data["relationships"]["app"]["data"]
        if (
            attributes == {"name": "Owner", "isInternalGroup": True}
            and app == {"type": "apps", "id": gate["app_id"]}
            and data["type"] == "betaGroups"
        ):
            return "beta-group-owner name=Owner"
    if purpose == "tester-membership" and method == "POST":
        # One tester per request. The id must be one of the allowed addresses and nothing else.
        rows = (body or {}).get("data") or []
        allowed = [item for item in (gate.get("tester_ids") or []) if item]
        group_id = gate.get("group_id")
        forward = bool(group_id) and path == f"/v1/betaGroups/{group_id}/relationships/betaTesters"
        if (
            forward
            and len(rows) == 1
            and rows[0].get("type") == "betaTesters"
            and rows[0].get("id") in allowed
            and set(rows[0]) == {"type", "id"}
        ):
            return f"tester-membership group={group_id} count=1"
        prefix = "/v1/betaTesters/"
        suffix = "/relationships/betaGroups"
        if group_id and path.startswith(prefix) and path.endswith(suffix):
            tester_id = path[len(prefix) : -len(suffix)]
            if tester_id in allowed and rows == [{"type": "betaGroups", "id": group_id}]:
                return f"tester-membership group={group_id} count=1"
    if purpose == "beta-tester" and method == "POST" and path == "/v1/betaTesters":
        data = body.get("data") or {}
        attributes = data.get("attributes") or {}
        relationships = data.get("relationships") or {}
        groups = ((relationships.get("betaGroups") or {}).get("data")) or []
        email = attributes.get("email") or ""
        posted = email.casefold()
        allowed_emails = set(gate.get("allowed_emails") or [])
        identity = (gate.get("identities") or {}).get(posted) or {}
        if (
            data.get("type") == "betaTesters"
            and posted in allowed_emails
            and identity.get("first")
            and identity.get("last")
            and attributes.get("firstName") == identity["first"]
            and attributes.get("lastName") == identity["last"]
            and set(attributes) == {"email", "firstName", "lastName"}
            and set(relationships) == {"betaGroups"}
            and groups == [{"type": "betaGroups", "id": gate.get("group_id")}]
            and gate.get("group_id")
        ):
            return f"beta-tester group={gate['group_id']}"
    if purpose == "build-assignment" and method == "POST" and gate.get("build_id"):
        for group_id in group_ids:
            if (
                path == f"/v1/betaGroups/{group_id}/relationships/builds"
                and body == {"data": [{"type": "builds", "id": gate["build_id"]}]}
            ):
                return f"build-assignment group={group_id} build={gate['build_id']}"
    if (
        purpose == "beta-review"
        and method == "POST"
        and path == "/v1/betaAppReviewSubmissions"
        and gate.get("existing_group_ids")
        and gate.get("build_id")
        and body == beta_review_body(gate["build_id"])
    ):
        return f"beta-review build={gate['build_id']}"
    if purpose == "app-store-profile" and method == "POST" and path == "/v1/profiles":
        data = body.get("data") or {}
        attributes = data.get("attributes") or {}
        relationships = data.get("relationships") or {}
        bundle = (relationships.get("bundleId") or {}).get("data") or {}
        certificates = (relationships.get("certificates") or {}).get("data") or []
        team = os.environ.get("HANZI_TEAM_ID") or ""
        if (
            team == "RV5QWCVRL2"
            and data.get("type") == "profiles"
            and attributes == {"name": "tech.escape.hanzi App Store", "profileType": "IOS_APP_STORE"}
            and set(relationships) == {"bundleId", "certificates"}
            and bundle == {"type": "bundleIds", "id": gate.get("bundle_resource_id")}
            and certificates == [{"type": "certificates", "id": gate.get("certificate_id")}]
            and gate.get("bundle_resource_id")
            and gate.get("certificate_id")
        ):
            return "app-store-profile bundle=tech.escape.hanzi team=RV5QWCVRL2"
    if (
        purpose == "build-compliance"
        and method == "PATCH"
        and path == f"/v1/builds/{gate.get('build_id')}"
    ):
        data = (body or {}).get("data") or {}
        if (
            data.get("type") == "builds"
            and data.get("id") == gate.get("build_id")
            and data.get("attributes") == {"usesNonExemptEncryption": False}
            and set(data) == {"type", "id", "attributes"}
            and gate.get("build_id")
        ):
            return f"build-compliance build={gate['build_id']}"
    fail("refused write")


allow_write.gate = {}


def response_errors(exc):
    try:
        raw = exc.read().decode("utf-8", "replace")
    except Exception:
        return []
    try:
        payload = json.loads(raw)
    except json.JSONDecodeError:
        return []
    return payload.get("errors") or []


def error_detail(errors):
    parts = []
    for item in errors:
        piece = " ".join(
            part
            for part in (
                item.get("code") or "",
                item.get("title") or "",
                item.get("detail") or "",
            )
            if part
        )
        if piece:
            parts.append(piece)
    return "; ".join(parts)


def request(method, url, purpose=None, body=None):
    if url.startswith("/"):
        url = API + url
    parsed = urllib.parse.urlparse(url)
    if parsed.scheme != "https" or parsed.netloc != "api.appstoreconnect.apple.com":
        fail("refused request host")
    payload = None
    if body is not None:
        payload = json.dumps(body, separators=(",", ":")).encode("utf-8")
    if method != "GET":
        action = allow_write(method, parsed.path, purpose, body)
        log_mutation(action)
    token = signed_token()
    req = urllib.request.Request(url, data=payload, method=method)
    req.add_header("Authorization", "Bearer " + token)
    req.add_header("Accept", "application/json")
    if payload is not None:
        req.add_header("Content-Type", "application/json")
    try:
        with urllib.request.urlopen(req, timeout=60) as response:
            raw = response.read()
            return json.loads(raw.decode("utf-8")) if raw else {}
    except urllib.error.HTTPError as exc:
        errors = response_errors(exc)
        if (
            exc.code == 422
            and method == "POST"
            and purpose == "beta-review"
            and {item.get("code") for item in errors}
            == {"ENTITY_UNPROCESSABLE.ANOTHER_BUILD_IN_REVIEW"}
        ):
            return {"pending_review": True}
        detail = error_detail(errors)
        if exc.code == 409 and "existing_group_ids" not in allow_write.gate and purpose in {
            "tester-membership",
            "beta-tester",
            "build-assignment",
            "beta-group-owner",
            "app-store-profile",
            "build-compliance",
        }:
            return {"conflict": True, "detail": detail}
        suffix = f": {detail}" if detail else ""
        fail(f"App Store Connect request failed (HTTP {exc.code}){suffix}")


def get_all(url):
    found = []
    while url:
        payload = request("GET", url)
        found.extend(payload.get("data") or [])
        nxt = (payload.get("links") or {}).get("next")
        if not nxt:
            break
        parsed = urllib.parse.urlparse(nxt)
        if parsed.netloc != "api.appstoreconnect.apple.com":
            fail("refused request host")
        url = nxt
    return found


def release_document():
    path = os.environ["HANZI_RELEASE_JSON"]
    try:
        data = json.loads(open(path, encoding="utf-8").read())
    except (OSError, json.JSONDecodeError):
        fail("build/release.json is missing or unreadable")
    bundle = data.get("bundleId")
    version = data.get("version")
    build = data.get("buildNumber")
    if bundle != os.environ["HANZI_BUNDLE_ID"] or not version or not build:
        fail("build/release.json does not match the project bundle id")
    return bundle, str(version), str(build)


def find_app(bundle):
    query = urllib.parse.urlencode({"filter[bundleId]": bundle, "limit": "5"})
    apps = get_all(f"/v1/apps?{query}")
    return apps


def find_build(app_id, version, build_number):
    query = urllib.parse.urlencode(
        {
            "filter[app]": app_id,
            "filter[version]": build_number,
            "include": "preReleaseVersion",
            "limit": "20",
        }
    )
    payload_items = []
    included = []
    url = f"/v1/builds?{query}"
    while url:
        payload = request("GET", url)
        payload_items.extend(payload.get("data") or [])
        included.extend(payload.get("included") or [])
        nxt = (payload.get("links") or {}).get("next")
        url = nxt if nxt else None
        if url and urllib.parse.urlparse(url).netloc != "api.appstoreconnect.apple.com":
            fail("refused request host")
    versions = {
        item["id"]: (item.get("attributes") or {}).get("version")
        for item in included
        if item.get("type") == "preReleaseVersions"
    }
    matched = []
    for item in payload_items:
        relation = ((item.get("relationships") or {}).get("preReleaseVersion") or {}).get("data") or {}
        marketing = versions.get(relation.get("id"))
        if marketing == version:
            matched.append(item)
    return matched


def owner_user():
    email = os.environ.get("ASC_OWNER_EMAIL") or ""
    if not email:
        fail("ASC_OWNER_EMAIL is required")
    query = urllib.parse.urlencode({"filter[username]": email, "limit": "5"})
    return get_all(f"/v1/users?{query}")


def same_email(value, email):
    return bool(value) and bool(email) and value.casefold() == email.casefold()


def beta_testers_by_email(email):
    query = urllib.parse.urlencode({"filter[email]": email, "limit": "5"})
    found = get_all(f"/v1/betaTesters?{query}")
    return [
        row
        for row in found
        if row.get("type") == "betaTesters"
        and row.get("id")
        and same_email((row.get("attributes") or {}).get("email"), email)
    ]


def allowed_tester_emails():
    owner = (os.environ.get("ASC_OWNER_EMAIL") or "").strip()
    if not owner or any(ch.isspace() for ch in owner) or "@" not in owner:
        fail("ASC_OWNER_EMAIL is required")
    raw = os.environ.get("ASC_EXTRA_TESTER_EMAILS")
    if raw is None or not raw.strip():
        fail("ASC_EXTRA_TESTER_EMAILS is required")
    extras = []
    seen = [owner.casefold()]
    for part in raw.split(","):
        email = part.strip()
        if not email or any(ch.isspace() for ch in email) or "@" not in email:
            fail("ASC_EXTRA_TESTER_EMAILS has an invalid address")
        folded = email.casefold()
        if folded in seen:
            fail("ASC_EXTRA_TESTER_EMAILS repeats an address")
        seen.append(folded)
        extras.append(email)
    return owner, extras


def tester_status_lines(owner_present, extra_present, extra_total):
    owner = "yes" if owner_present else "no"
    return [
        f"status: owner tester: {owner}",
        f"status: extra testers: {extra_present}/{extra_total} in group",
    ]


def internal_testing_line(assigned):
    return f"status: internal testing: {'yes' if assigned else 'no'}"


def users_by_username(email):
    query = urllib.parse.urlencode({"filter[username]": email, "limit": "5"})
    return get_all(f"/v1/users?{query}")


def user_can_test_app(user, app_id):
    attributes = user.get("attributes") or {}
    roles = set(attributes.get("roles") or [])
    if not (roles & INTERNAL_ROLES):
        return False
    if attributes.get("allAppsVisible") is True:
        return True
    if not app_id or not user.get("id"):
        return False
    visible = get_all(f"/v1/users/{user['id']}/relationships/visibleApps?limit=200")
    return any(row.get("id") == app_id for row in visible)


def named_groups(groups, name, internal):
    return [
        group
        for group in groups
        if (group.get("attributes") or {}).get("name") == name
        and (group.get("attributes") or {}).get("isInternalGroup") is internal
    ]


def internal_owner_groups(app_id):
    return named_groups(get_all(f"/v1/apps/{app_id}/betaGroups?limit=200"), "Owner", True)


def existing_groups(app_id, command):
    groups = get_all(f"/v1/apps/{app_id}/betaGroups?limit=200")
    group_ids = {}
    for name, internal in (("Owner", True), ("Friends & Family", False)):
        matches = named_groups(groups, name, internal)
        if len(matches) != 1 or not matches[0].get("id"):
            fail(f"{command}: expected one {'internal' if internal else 'external'} group named {name}")
        group_ids[name] = matches[0]["id"]
    if len(set(group_ids.values())) != 2:
        fail(f"{command}: Owner and Friends & Family resolve to the same group")
    return group_ids


def group_has_build(group_id, build_id):
    rows = get_all(f"/v1/betaGroups/{group_id}/relationships/builds?limit=200")
    return any(row.get("id") == build_id for row in rows)


def beta_review_body(build_id):
    return {
        "data": {
            "type": "betaAppReviewSubmissions",
            "relationships": {"build": {"data": {"type": "builds", "id": build_id}}},
        }
    }


def beta_review_state(build_id):
    payload = request("GET", f"/v1/builds/{build_id}?include=betaAppReviewSubmission,buildBetaDetail")
    included = {row["type"]: row.get("attributes") or {} for row in payload.get("included") or []}
    review_state = included.get("betaAppReviewSubmissions", {}).get("betaReviewState")
    if review_state:
        return review_state
    external_state = included.get("buildBetaDetails", {}).get("externalBuildState")
    return {
        "READY_FOR_BETA_TESTING": "NOT_REQUIRED",
        "IN_BETA_TESTING": "NOT_REQUIRED",
        "BETA_APPROVED": "APPROVED",
        "WAITING_FOR_BETA_REVIEW": "WAITING_FOR_REVIEW",
        "IN_BETA_REVIEW": "IN_REVIEW",
        "BETA_REJECTED": "REJECTED",
    }.get(external_state, external_state or "UNKNOWN")


BETA_REVIEW_READY = {"NOT_REQUIRED", "APPROVED", "WAITING_FOR_REVIEW", "IN_REVIEW"}


def remember_identity(email, user):
    attributes = user.get("attributes") or {}
    first = attributes.get("firstName") or ""
    last = attributes.get("lastName") or ""
    if not first or not last:
        fail("distribute: tester name is missing")
    allow_write.gate.setdefault("identities", {})[email.casefold()] = {
        "first": first,
        "last": last,
    }


def ensure_beta_tester(email, user):
    remember_identity(email, user)
    exact = beta_testers_by_email(email)
    if len(exact) > 1:
        fail("distribute: beta tester count is not 1")
    if len(exact) == 1:
        return exact[0], False
    attributes = user.get("attributes") or {}
    created = request(
        "POST",
        "/v1/betaTesters",
        "beta-tester",
        {
            "data": {
                "type": "betaTesters",
                "attributes": {
                    "email": email,
                    "firstName": attributes.get("firstName") or "",
                    "lastName": attributes.get("lastName") or "",
                },
                "relationships": {
                    "betaGroups": {
                        "data": [
                            {
                                "type": "betaGroups",
                                "id": allow_write.gate["group_id"],
                            }
                        ]
                    }
                },
            }
        },
    )
    if created.get("conflict"):
        exact = beta_testers_by_email(email)
        if len(exact) != 1:
            fail("distribute: beta tester was not created")
        return exact[0], False
    data = created.get("data") or {}
    got = (data.get("attributes") or {}).get("email")
    if (
        data.get("type") != "betaTesters"
        or not data.get("id")
        or (got and not same_email(got, email))
    ):
        fail("distribute: beta tester was not created")
    return data, True


def group_tester_rows(group_id):
    return [
        row
        for row in get_all(f"/v1/betaGroups/{group_id}/betaTesters?limit=200")
        if row.get("type") == "betaTesters" and row.get("id")
    ]


def group_has_email(group_id, email):
    for row in group_tester_rows(group_id):
        got = (row.get("attributes") or {}).get("email") or ""
        if same_email(got, email):
            return True
    return False


def ensure_membership(group_id, tester_id, email):
    ids = allow_write.gate.setdefault("tester_ids", [])
    if tester_id not in ids:
        ids.append(tester_id)
    if group_has_email(group_id, email):
        return False
    added = request(
        "POST",
        f"/v1/betaGroups/{group_id}/relationships/betaTesters",
        "tester-membership",
        {"data": [{"type": "betaTesters", "id": tester_id}]},
    )
    if added.get("conflict"):
        reverse = request(
            "POST",
            f"/v1/betaTesters/{tester_id}/relationships/betaGroups",
            "tester-membership",
            {"data": [{"type": "betaGroups", "id": group_id}]},
        )
        if reverse.get("conflict"):
            parts = [part for part in (added.get("detail"), reverse.get("detail")) if part]
            added = {"conflict": True, "detail": " | ".join(parts)}
        else:
            added = reverse
    for _ in range(3):
        if group_has_email(group_id, email):
            return not added.get("conflict")
        time.sleep(2)
    detail = added.get("detail") or ""
    suffix = f": {detail}" if detail else ""
    rows = group_tester_rows(group_id)
    with_email = sum(1 for row in rows if (row.get("attributes") or {}).get("email"))
    fail(
        "distribute: tester membership was not added "
        f"(members {len(rows)}, emails {with_email}){suffix}"
    )


def add_internal_tester(group_id, email, label, app_id):
    rows = users_by_username(email)
    if len(rows) != 1:
        fail(f"distribute: {label} user count is not 1")
    user = rows[0]
    if label == "owner":
        attributes = user.get("attributes") or {}
        if not (set(attributes.get("roles") or []) & INTERNAL_ROLES):
            fail("distribute: owner cannot be an internal tester")
    elif not user_can_test_app(user, app_id):
        fail("distribute: extra tester cannot be an internal tester")
    tester, created = ensure_beta_tester(email, user)
    tester_id = tester.get("id")
    if tester.get("type") != "betaTesters" or not tester_id:
        fail(f"distribute: {label} beta tester count is not 1")
    if created:
        print(f"distribute: {label} beta tester created")
    else:
        print(f"distribute: {label} beta tester found")
    tester_attributes = tester.get("attributes") or {}
    for key in ("inviteType", "state"):
        if tester_attributes.get(key):
            print(f"distribute: {label} tester {key} {tester_attributes[key]}")
    app_links = get_all(f"/v1/betaTesters/{tester_id}/relationships/apps?limit=200")
    on_app = any(row.get("type") == "apps" and row.get("id") == app_id for row in app_links)
    print(f"distribute: {label} tester apps {len(app_links)} on this app {'yes' if on_app else 'no'}")
    added = ensure_membership(group_id, tester_id, email)
    if added:
        print(f"distribute: {label} membership added")
    else:
        print(f"distribute: {label} membership present")
    return tester_id


def group_member_emails(group_id):
    found = set()
    for row in group_tester_rows(group_id):
        email = (row.get("attributes") or {}).get("email") or ""
        if email:
            found.add(email.casefold())
    return found


def cmd_auth():
    bundle = os.environ["HANZI_BUNDLE_ID"]
    apps = get_all("/v1/apps?limit=200")
    print(f"auth: team apps: {len(apps)}")
    for app in apps:
        attributes = app.get("attributes") or {}
        name = attributes.get("name") or ""
        app_bundle = attributes.get("bundleId") or ""
        print(f"auth: app {name} {app_bundle}".rstrip())
    registered = get_all(
        "/v1/bundleIds?" + urllib.parse.urlencode({"filter[identifier]": bundle, "limit": "5"})
    )
    hanzi = [app for app in apps if (app.get("attributes") or {}).get("bundleId") == bundle]
    users = owner_user()
    internal = False
    access = False
    if len(users) == 1:
        attributes = users[0].get("attributes") or {}
        roles = set(attributes.get("roles") or [])
        internal = bool(roles & INTERNAL_ROLES)
        if hanzi and attributes.get("allAppsVisible") is True:
            access = True
        elif hanzi and internal:
            visible = get_all(f"/v1/users/{users[0]['id']}/relationships/visibleApps?limit=200")
            access = any(row.get("id") == hanzi[0]["id"] for row in visible)
    print(f"auth: bundle id registered: {'yes' if registered else 'no'}")
    print(f"auth: app record: {'yes' if hanzi else 'no'}")
    print(f"auth: owner users: {len(users)}")
    print(f"auth: internal tester: {'yes' if internal else 'no'}")
    print(f"auth: app access: {'yes' if access else 'no'}")
    if not (registered and hanzi and len(users) == 1 and internal and access):
        fail("auth: a read-only check failed")


def cmd_status(print_state, bootstrap_owner=False):
    bundle, version, build_number = release_document()
    apps = find_app(bundle)
    if len(apps) != 1:
        fail("status: the bundle id does not match one app record")
    builds = find_build(apps[0]["id"], version, build_number)
    if len(builds) == 0 and print_state:
        print("MISSING")
        return
    if len(builds) != 1:
        fail("status: release.json does not match exactly one build")
    state = (builds[0].get("attributes") or {}).get("processingState") or ""
    if not state:
        fail("status: build has no processing state")
    if print_state:
        print(state)
        return
    print(
        f"status: bundle {bundle} version {version} build {build_number} processingState {state}"
    )
    build_id = builds[0]["id"]
    if not bootstrap_owner:
        groups = existing_groups(apps[0]["id"], "status")
        assignments = [group_has_build(group_id, build_id) for group_id in groups.values()]
        for name, assigned in zip(groups, assignments):
            print(f"status: {name} assigned: {'yes' if assigned else 'no'}")
        review_state = beta_review_state(build_id)
        print(f"status: beta review state: {review_state}")
        pending_submission = review_state == "READY_FOR_BETA_SUBMISSION"
        if (
            state != "VALID"
            or not all(assignments)
            or not (pending_submission or review_state in BETA_REVIEW_READY)
        ):
            fail("status: build is not ready for the requested TestFlight distribution")
        if pending_submission:
            print("status: TestFlight beta review submission pending")
        return
    owner_email, extras = allowed_tester_emails()
    groups = internal_owner_groups(apps[0]["id"])
    if len(groups) != 1:
        fail("status: internal Owner group count is not 1")
    group_id = groups[0]["id"]
    member_emails = group_member_emails(group_id)
    owner_present = owner_email.casefold() in member_emails
    extra_present = sum(1 for email in extras if email.casefold() in member_emails)
    assigned = group_has_build(group_id, build_id)
    for line in tester_status_lines(owner_present, extra_present, len(extras)):
        print(line)
    print(internal_testing_line(assigned))
    if not (state == "VALID" and owner_present and extra_present == len(extras) and assigned):
        fail("status: build is not processed and assigned to the internal Owner group")


def ensure_owner_group(app_id):
    groups = internal_owner_groups(app_id)
    if len(groups) > 1:
        fail("distribute: more than one internal group is named Owner")
    if groups:
        print("distribute: group Owner found")
        return groups[0]["id"]
    created = request(
        "POST",
        "/v1/betaGroups",
        "beta-group-owner",
        {
            "data": {
                "type": "betaGroups",
                "attributes": {"name": "Owner", "isInternalGroup": True},
                "relationships": {"app": {"data": {"type": "apps", "id": app_id}}},
            }
        },
    )
    group_id = (created.get("data") or {}).get("id")
    if created.get("conflict") or not group_id:
        groups = internal_owner_groups(app_id)
        if len(groups) != 1:
            fail("distribute: Owner group was not created")
        print("distribute: group Owner found")
        return groups[0]["id"]
    print("distribute: group Owner created")
    return group_id


def set_build_compliance(build):
    build_id = build["id"]
    attributes = build.get("attributes") or {}
    for key in ("processingState", "usesNonExemptEncryption", "buildAudienceType", "expired"):
        if key in attributes:
            print(f"distribute: build {key} {attributes[key]}")
    if attributes.get("usesNonExemptEncryption") is not False:
        request(
            "PATCH",
            f"/v1/builds/{build_id}",
            "build-compliance",
            {
                "data": {
                    "type": "builds",
                    "id": build_id,
                    "attributes": {"usesNonExemptEncryption": False},
                }
            },
        )
        print("distribute: build export compliance set")


def assign_build(group_id, build_id, name):
    if group_has_build(group_id, build_id):
        print(f"distribute: build present in {name}")
        return
    request(
        "POST",
        f"/v1/betaGroups/{group_id}/relationships/builds",
        "build-assignment",
        {"data": [{"type": "builds", "id": build_id}]},
    )
    print(f"distribute: build assigned to {name}")


def distribute_existing(app_id, build):
    allow_write.gate = {"existing_group_ids": set()}
    groups = existing_groups(app_id, "distribute")
    build_id = build["id"]
    allow_write.gate = {"existing_group_ids": set(groups.values()), "build_id": build_id}
    set_build_compliance(build)
    for name, group_id in groups.items():
        assign_build(group_id, build_id, name)
    review_state = beta_review_state(build_id)
    if review_state == "READY_FOR_BETA_SUBMISSION":
        submission = request(
            "POST", "/v1/betaAppReviewSubmissions", "beta-review", beta_review_body(build_id)
        )
        if submission.get("pending_review"):
            print("distribute: TestFlight beta review submission pending another build's review")
            return
        print("distribute: submitted for TestFlight beta review")
    elif review_state in BETA_REVIEW_READY:
        print(f"distribute: beta review state: {review_state}")
    else:
        fail(f"distribute: beta review state: {review_state}")


def cmd_distribute(bootstrap_owner=False):
    bundle, version, build_number = release_document()
    apps = find_app(bundle)
    if len(apps) != 1:
        fail("distribute: the bundle id does not match one app record")
    app_id = apps[0]["id"]
    builds = find_build(app_id, version, build_number)
    if len(builds) != 1:
        fail("distribute: release.json does not match exactly one build")
    state = (builds[0].get("attributes") or {}).get("processingState")
    if state != "VALID":
        fail(f"distribute: build processingState is {state or 'missing'}")
    if not bootstrap_owner:
        distribute_existing(app_id, builds[0])
        return
    owner_email, extras = allowed_tester_emails()
    allow_write.gate = {
        "app_id": app_id,
        "build_id": builds[0]["id"],
        "allowed_emails": [owner_email.casefold(), *[item.casefold() for item in extras]],
        "identities": {},
        "tester_ids": [],
    }
    set_build_compliance(builds[0])
    group_id = ensure_owner_group(app_id)
    allow_write.gate["group_id"] = group_id
    assign_build(group_id, builds[0]["id"], "Owner")
    add_internal_tester(group_id, owner_email, "owner", app_id)
    for email in extras:
        add_internal_tester(group_id, email, "extra", app_id)
    member_emails = group_member_emails(group_id)
    wanted = [owner_email, *extras]
    if any(email.casefold() not in member_emails for email in wanted):
        fail("distribute: tester membership was not added")
    print("distribute: owner tester: yes")
    print(f"distribute: extra testers: {len(extras)}/{len(extras)} in group")


PROFILE_NAME = "tech.escape.hanzi App Store"


def normalize_serial(value):
    text = (value or "").strip().lower()
    if text.startswith("serial="):
        text = text.split("=", 1)[1].strip()
    text = "".join(ch for ch in text if ch in "0123456789abcdef")
    return text.lstrip("0") or "0"


def local_distribution_serial():
    name = "Apple Distribution: Escape Technologies (RV5QWCVRL2)"
    proc = subprocess.run(
        ["security", "find-certificate", "-c", name, "-p", "-a"],
        capture_output=True,
        check=False,
    )
    if proc.returncode != 0 or not proc.stdout:
        fail("archive: local Apple Distribution identity is missing")
    serials = []
    for chunk in proc.stdout.split(b"-----END CERTIFICATE-----"):
        if b"BEGIN CERTIFICATE" not in chunk:
            continue
        pem = chunk + b"-----END CERTIFICATE-----\n"
        parsed = subprocess.run(
            ["openssl", "x509", "-noout", "-serial"],
            input=pem,
            capture_output=True,
            check=False,
        )
        if parsed.returncode != 0:
            continue
        serial = normalize_serial(parsed.stdout.decode("ascii", "replace"))
        if serial:
            serials.append(serial)
    serials = sorted(set(serials))
    if len(serials) != 1:
        fail("archive: local Apple Distribution identity count is not 1")
    return serials[0]


def certificate_serials(row):
    attributes = row.get("attributes") or {}
    found = set()
    number = attributes.get("serialNumber")
    if number:
        found.add(normalize_serial(str(number)))
    content = attributes.get("certificateContent") or ""
    if content:
        parsed = subprocess.run(
            ["openssl", "x509", "-inform", "DER", "-noout", "-serial"],
            input=base64.b64decode(content),
            capture_output=True,
            check=False,
        )
        if parsed.returncode == 0:
            found.add(normalize_serial(parsed.stdout.decode("ascii", "replace")))
    return found


def find_distribution_certificate(serial):
    found = []
    for certificate_type in ("DISTRIBUTION", "IOS_DISTRIBUTION"):
        query = urllib.parse.urlencode(
            {"filter[certificateType]": certificate_type, "limit": "200"}
        )
        for row in get_all(f"/v1/certificates?{query}"):
            if row.get("type") == "certificates" and row.get("id") and serial in certificate_serials(row):
                found.append(row["id"])
    found = sorted(set(found))
    if len(found) != 1:
        fail("archive: distribution certificate count is not 1")
    return found[0]


def find_bundle_resource(bundle):
    query = urllib.parse.urlencode({"filter[identifier]": bundle, "limit": "5"})
    rows = get_all(f"/v1/bundleIds?{query}")
    exact = [
        row
        for row in rows
        if (row.get("attributes") or {}).get("identifier") == bundle and row.get("id")
    ]
    if len(exact) != 1:
        fail("archive: bundle id count is not 1")
    return exact[0]["id"]


def bundle_identifier(bundle_resource_id, included):
    for item in included:
        if item.get("type") == "bundleIds" and item.get("id") == bundle_resource_id:
            ident = (item.get("attributes") or {}).get("identifier") or ""
            if ident:
                return ident
    payload = request("GET", f"/v1/bundleIds/{bundle_resource_id}")
    return ((payload.get("data") or {}).get("attributes") or {}).get("identifier") or ""


def matching_profiles(bundle, certificate_id):
    query = urllib.parse.urlencode(
        {
            "filter[profileType]": "IOS_APP_STORE",
            "include": "bundleId,certificates",
            "limit": "200",
        }
    )
    found = []
    included = []
    url = f"/v1/profiles?{query}"
    while url:
        payload = request("GET", url)
        found.extend(payload.get("data") or [])
        included.extend(payload.get("included") or [])
        nxt = (payload.get("links") or {}).get("next")
        url = nxt if nxt else None
        if url and urllib.parse.urlparse(url).netloc != "api.appstoreconnect.apple.com":
            fail("refused request host")
    matched = []
    for row in found:
        if (row.get("attributes") or {}).get("profileType") not in (None, "IOS_APP_STORE"):
            continue
        rel = row.get("relationships") or {}
        bundle_ref = ((rel.get("bundleId") or {}).get("data") or {}).get("id")
        if not bundle_ref:
            continue
        if bundle_identifier(bundle_ref, included) != bundle:
            continue
        certs = ((rel.get("certificates") or {}).get("data") or [])
        if not any(item.get("id") == certificate_id for item in certs):
            continue
        matched.append(row)
    return matched


def choose_profile(rows):
    if not rows:
        return None
    named = [row for row in rows if (row.get("attributes") or {}).get("name") == PROFILE_NAME]
    if len(named) == 1:
        return named[0]
    if len(named) > 1:
        fail("archive: App Store profile count is not 1")
    if len(rows) == 1:
        return rows[0]
    fail("archive: App Store profile count is not 1")


def verified_profile(raw):
    build = os.path.dirname(os.environ["HANZI_MUTATION_LOG"])
    os.makedirs(build, exist_ok=True)
    temp = os.path.join(build, "profile-check.mobileprovision")
    try:
        with open(temp, "wb") as handle:
            handle.write(raw)
        decoded = subprocess.run(
            ["security", "cms", "-D", "-i", temp],
            capture_output=True,
            check=False,
        )
        if decoded.returncode != 0 or not decoded.stdout:
            fail("archive: provisioning profile is missing")
        plist = plistlib.loads(decoded.stdout)
    finally:
        if os.path.exists(temp):
            os.remove(temp)
    team = os.environ.get("HANZI_TEAM_ID") or ""
    bundle = os.environ["HANZI_BUNDLE_ID"]
    entitlements = plist.get("Entitlements") or {}
    profile_team = (plist.get("TeamIdentifier") or [""])[0]
    app_id = entitlements.get("application-identifier") or ""
    name = plist.get("Name") or ""
    uuid = str(plist.get("UUID") or "")
    if profile_team != team or team != "RV5QWCVRL2":
        fail("archive: signing team is not RV5QWCVRL2")
    if app_id != f"{team}.{bundle}":
        fail("archive: profile bundle id does not match")
    if plist.get("ProvisionedDevices") or plist.get("ProvisionsAllDevices") is True:
        fail("archive: profile is not an App Store profile")
    if entitlements.get("get-task-allow") is True:
        fail("archive: profile allows debugging")
    if not name or "\n" in name or "\r" in name or "/" in uuid or not uuid or uuid.startswith("."):
        fail("archive: profile name is missing")
    return plist, name, uuid


def install_profile(profile_id):
    payload = request("GET", f"/v1/profiles/{profile_id}")
    data = payload.get("data") or {}
    attributes = data.get("attributes") or {}
    content = attributes.get("profileContent") or ""
    if not content:
        fail("archive: App Store profile content is missing")
    raw = base64.b64decode(content)
    plist, name, uuid = verified_profile(raw)
    for folder in (
        os.path.join(os.path.expanduser("~"), "Library", "MobileDevice", "Provisioning Profiles"),
        os.path.join(
            os.path.expanduser("~"),
            "Library",
            "Developer",
            "Xcode",
            "UserData",
            "Provisioning Profiles",
        ),
    ):
        os.makedirs(folder, exist_ok=True)
        target = os.path.join(folder, uuid + ".mobileprovision")
        with open(target, "wb") as handle:
            handle.write(raw)
    if plist.get("Name") != name:
        fail("archive: profile name is missing")
    print(f"profile: name {name}")


def cmd_profile():
    if (os.environ.get("HANZI_TEAM_ID") or "") != "RV5QWCVRL2":
        fail("archive: signing team is not RV5QWCVRL2")
    bundle = os.environ["HANZI_BUNDLE_ID"]
    serial = local_distribution_serial()
    certificate_id = find_distribution_certificate(serial)
    bundle_resource = find_bundle_resource(bundle)
    chosen = choose_profile(matching_profiles(bundle, certificate_id))
    if chosen is None:
        allow_write.gate["bundle_resource_id"] = bundle_resource
        allow_write.gate["certificate_id"] = certificate_id
        created = request(
            "POST",
            "/v1/profiles",
            "app-store-profile",
            {
                "data": {
                    "type": "profiles",
                    "attributes": {"name": PROFILE_NAME, "profileType": "IOS_APP_STORE"},
                    "relationships": {
                        "bundleId": {"data": {"type": "bundleIds", "id": bundle_resource}},
                        "certificates": {
                            "data": [{"type": "certificates", "id": certificate_id}]
                        },
                    },
                }
            },
        )
        if created.get("conflict"):
            chosen = choose_profile(matching_profiles(bundle, certificate_id))
        else:
            chosen = created.get("data") or {}
        if not chosen or not chosen.get("id"):
            fail("archive: App Store profile was not created")
    install_profile(chosen["id"])


def main():
    command = sys.argv[1]
    if command == "auth":
        cmd_auth()
    elif command == "status":
        cmd_status("--print-state" in sys.argv[2:], "--bootstrap-owner" in sys.argv[2:])
    elif command == "distribute":
        cmd_distribute("--bootstrap-owner" in sys.argv[2:])
    elif command == "profile":
        cmd_profile()
    else:
        fail("unknown App Store Connect command")


if __name__ == "__main__":
    try:
        main()
    except SystemExit:
        raise
    except Exception as exc:
        fail("App Store Connect command failed: " + type(exc).__name__)
PY
}

cmd_auth() {
  if [[ $# -ne 0 ]]; then
    usage
    exit 2
  fi
  asc_require_key
  asc_require_owner
  prepare_release_env
  asc_python auth
}

cmd_status() {
  local wait=0
  if [[ "${1:-}" == "--wait" ]]; then
    wait=1
    shift
  fi
  if [[ "${1:-}" == "--bootstrap-owner" && "$#" -eq 1 && "$wait" -eq 0 ]]; then
    asc_require_key
    asc_require_testers
    prepare_release_env
    asc_python status --bootstrap-owner
    return
  fi
  if [[ $# -ne 0 ]]; then
    usage
    exit 2
  fi
  asc_require_key
  prepare_release_env
  if [[ "$wait" -eq 0 ]]; then
    asc_python status
    return
  fi
  local deadline=$((SECONDS + 3600))
  local state status
  mkdir -p "$ROOT/build"
  while true; do
    set +e
    state="$(asc_python status --print-state 2>"$ROOT/build/status-wait.err")"
    status=$?
    set -e
    redact_log "$ROOT/build/status-wait.err"
    if [[ "$status" -ne 0 ]]; then
      echo "status: poll failed (exit ${status})" >&2
      tail -n 20 "$ROOT/build/status-wait.err" >&2
      exit "$status"
    else
      echo "status: processingState ${state}"
      case "$state" in
        VALID) return 0 ;;
        FAILED|INVALID) exit 1 ;;
      esac
    fi
    if (( SECONDS >= deadline )); then
      die "status: timed out after 60 minutes"
    fi
    sleep 30
  done
}

cmd_distribute() {
  if [[ "${1:-}" == "--bootstrap-owner" && "$#" -eq 1 ]]; then
    asc_require_key
    asc_require_testers
    prepare_release_env
    asc_python distribute --bootstrap-owner
    return
  fi
  if [[ $# -ne 0 ]]; then
    usage
    exit 2
  fi
  asc_require_key
  prepare_release_env
  asc_python distribute
}

main() {
  local cmd="${1:-}"
  if [[ $# -gt 0 ]]; then
    shift
  fi
  case "$cmd" in
    archive) cmd_archive "$@" ;;
    auth) cmd_auth "$@" ;;
    upload) cmd_upload "$@" ;;
    distribute) cmd_distribute "$@" ;;
    status) cmd_status "$@" ;;
    -h|--help) usage; exit 0 ;;
    "") usage; exit 2 ;;
    *) echo "Unknown command: $cmd" >&2; usage; exit 2 ;;
  esac
}

main "$@"
