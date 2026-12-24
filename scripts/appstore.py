#!/usr/bin/env python3
"""App Store Connect client for the Zideck listing: shared client, `check` and `status`.

Standard library only. Read-only commands live here. Later commands live in
scripts/appstore_<name>.py modules that expose `register(subparsers, client)`;
this file loads them by name, so adding a module never edits this file.

The key is read from ~/.appstoreconnect/private_keys/AuthKey_$ASC_KEY_ID.p8 and
signs an ES256 JWT with openssl, as scripts/testflight.sh does. Nothing secret is
printed, logged or written: not the key, the token, request bodies, signed upload
URLs or the ASC_REVIEW_* values. Output carries operation names, resource IDs,
HTTP status and Apple error codes only.
"""

from __future__ import annotations

import argparse
import base64
import importlib
import hashlib
import json
import os
import re
import subprocess
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path

sys.modules.setdefault("appstore", sys.modules[__name__])

API_HOST = "api.appstoreconnect.apple.com"
API = "https://" + API_HOST
APP_ID = "6848185216"
VERSION_STRING = "1.0.0"
PLATFORM = "IOS"
SCREENSHOT_TYPE = "APP_IPHONE_67"
ROOT = Path(__file__).resolve().parent.parent
# This repository is public. Private variables are in release.env of this private one.
PRIVATE_REPO = os.environ.get("ZIDECK_PRIVATE_REPO") or "iCarossio/zideck-private"
# Used without access to PRIVATE_REPO, for example offline.
ENV_FILE = Path.home() / ".appstoreconnect" / "hanzi.env"
# Commands later tickets add as modules. Until a module exists the command prints "not installed".
PLANNED_COMMANDS = ("push", "shots", "attach", "submit")
SECRET_ENV = ("ASC_KEY_ID", "ASC_ISSUER_ID", "ASC_KEY_PATH", "ASC_OWNER_EMAIL")
# The 27 EU member states, as App Store territory IDs.
EU_TERRITORIES = frozenset(
    "AUT BEL BGR HRV CYP CZE DNK EST FIN FRA DEU GRC HUN IRL ITA LVA LTU LUX MLT NLD "
    "POL PRT ROU SVK SVN ESP SWE".split()
)
TEXT_FIELDS = {
    "name": ("appInfoLocalization", "name"),
    "subtitle": ("appInfoLocalization", "subtitle"),
    "privacy_url": ("appInfoLocalization", "privacyPolicyUrl"),
    "description": ("versionLocalization", "description"),
    "keywords": ("versionLocalization", "keywords"),
    "promotional_text": ("versionLocalization", "promotionalText"),
    "support_url": ("versionLocalization", "supportUrl"),
    "marketing_url": ("versionLocalization", "marketingUrl"),
}


class AscError(Exception):
    """A failure whose message is already safe to print."""

    def __init__(self, message: str, status: int | None = None):
        super().__init__(message)
        self.status = status


def parse_env(text: str) -> dict[str, str]:
    values: dict[str, str] = {}
    for line in text.splitlines():
        line = line.strip()
        if not line or line.startswith("#"):
            continue
        if line.startswith("export "):
            line = line[len("export ") :]
        name, sep, value = line.partition("=")
        if sep:
            values[name.strip()] = value.strip().strip("'\"")
    return values


def private_env() -> dict[str, str]:
    """The variables in release.env of PRIVATE_REPO, or in ENV_FILE without access to it."""
    path = f"repos/{PRIVATE_REPO}/contents/release.env"
    try:
        fetched = subprocess.run(
            ["gh", "api", path, "-H", "Accept: application/vnd.github.raw"],
            capture_output=True,
            text=True,
            timeout=20,
            check=False,
        )
        if fetched.returncode == 0:
            return parse_env(fetched.stdout)
    except (OSError, subprocess.TimeoutExpired):
        pass
    print(f"private variables: no access to {PRIVATE_REPO}, using ~/.appstoreconnect", file=sys.stderr)
    try:
        return parse_env(ENV_FILE.read_text(encoding="utf-8"))
    except OSError:
        return {}


def b64url(data: bytes) -> str:
    return base64.urlsafe_b64encode(data).rstrip(b"=").decode("ascii")


def der_to_raw(sig: bytes) -> bytes:
    """Convert an ASN.1 DER ECDSA signature into the 64-byte r||s JWT form."""
    if not sig or sig[0] != 0x30:
        raise AscError("could not sign the App Store Connect request")
    index = 2 + ((sig[1] & 0x7F) if sig[1] & 0x80 else 0)

    def read_int(pos: int) -> tuple[bytes, int]:
        if sig[pos] != 0x02:
            raise AscError("could not sign the App Store Connect request")
        length = sig[pos + 1]
        value = sig[pos + 2 : pos + 2 + length].lstrip(b"\x00")
        return value.rjust(32, b"\x00")[-32:], pos + 2 + length

    first, index = read_int(index)
    second, _ = read_int(index)
    return first + second


class Client:
    """Authenticated App Store Connect client scoped to one app."""

    def __init__(self, env: dict[str, str] | None = None, mutation_log: Path | None = None):
        # A value set in the shell wins over the private repository.
        self.env = {**private_env(), **os.environ} if env is None else dict(env)
        self.mutation_log = mutation_log or ROOT / "build" / "appstore-mutations.log"
        self.key_path = ""
        self._token = ("", 0.0)
        self._secrets: list[str] = []
        # Resource IDs known to belong to the app subtree. Writes are limited to them.
        self.scope: set[str] = {APP_ID}

    # --- credentials and redaction ---

    def require_key(self) -> None:
        key_id = self.env.get("ASC_KEY_ID", "")
        issuer = self.env.get("ASC_ISSUER_ID", "")
        if not key_id or not issuer:
            raise AscError("ASC_KEY_ID and ASC_ISSUER_ID are required")
        if not re.fullmatch(r"[A-Za-z0-9]+", key_id):
            raise AscError("ASC_KEY_ID is not a key id")
        if not re.fullmatch(r"[0-9a-fA-F-]+", issuer):
            raise AscError("ASC_ISSUER_ID is not an issuer id")
        path = Path.home() / ".appstoreconnect" / "private_keys" / f"AuthKey_{key_id}.p8"
        if path.is_symlink() or not path.is_file():
            raise AscError("App Store Connect key file is missing")
        self.key_path = str(path)
        self.env["ASC_KEY_PATH"] = self.key_path

    def redact(self, text: str) -> str:
        secrets = {self.env.get(name, "") for name in SECRET_ENV}
        secrets |= {v for k, v in self.env.items() if k.startswith("ASC_REVIEW_")}
        secrets.add(self._token[0])
        secrets.update(self._secrets)
        for secret in sorted(secrets, key=len, reverse=True):
            if len(secret) >= 4:
                text = text.replace(secret, "[redacted]")
        return text

    def signed_token(self) -> str:
        token, expires = self._token
        if token and time.time() < expires - 60:
            return token
        self.require_key()
        now = int(time.time())
        header = b64url(
            json.dumps(
                {"alg": "ES256", "kid": self.env["ASC_KEY_ID"], "typ": "JWT"},
                separators=(",", ":"),
            ).encode("ascii")
        )
        payload = b64url(
            json.dumps(
                {
                    "iss": self.env["ASC_ISSUER_ID"],
                    "iat": now,
                    "exp": now + 600,
                    "aud": "appstoreconnect-v1",
                },
                separators=(",", ":"),
            ).encode("ascii")
        )
        proc = subprocess.run(
            ["openssl", "dgst", "-sha256", "-sign", self.key_path],
            input=f"{header}.{payload}".encode("ascii"),
            capture_output=True,
            check=False,
        )
        if proc.returncode != 0:
            raise AscError("could not sign the App Store Connect request")
        token = f"{header}.{payload}.{b64url(der_to_raw(proc.stdout))}"
        self._token = (token, now + 600.0)
        return token

    # --- requests ---

    @staticmethod
    def error_codes(exc: urllib.error.HTTPError) -> str:
        try:
            errors = json.loads(exc.read().decode("utf-8", "replace")).get("errors") or []
        except (OSError, ValueError, AttributeError):
            return ""
        codes = sorted({str(item.get("code")) for item in errors if item.get("code")})
        return ", ".join(codes)

    def request(self, method: str, url: str, op: str, body: dict | None = None) -> dict:
        """One API call. `op` names the operation in the logs; the body is never logged."""
        if url.startswith("/"):
            url = API + url
        parsed = urllib.parse.urlparse(url)
        if parsed.scheme != "https" or parsed.netloc != API_HOST:
            raise AscError("refused request host")
        if method != "GET":
            self.check_write(method, parsed.path, body)
        data = None if body is None else json.dumps(body, separators=(",", ":")).encode("utf-8")
        req = urllib.request.Request(url, data=data, method=method)
        req.add_header("Authorization", "Bearer " + self.signed_token())
        req.add_header("Accept", "application/json")
        if data is not None:
            req.add_header("Content-Type", "application/json")
        try:
            with urllib.request.urlopen(req, timeout=60) as response:
                status = response.status if hasattr(response, "status") else 200
                raw = response.read()
        except urllib.error.HTTPError as exc:
            codes = self.error_codes(exc)
            self.log_write(method, op, parsed.path, exc.code)
            raise AscError(
                self.redact(f"{op} failed (HTTP {exc.code})" + (f": {codes}" if codes else "")), exc.code
            ) from None
        except urllib.error.URLError:
            raise AscError(f"{op} failed (network error)") from None
        self.log_write(method, op, parsed.path, status)
        payload = json.loads(raw.decode("utf-8")) if raw else {}
        self.adopt(parsed.path, payload)
        return payload

    def get(self, path: str, op: str, **params: str) -> dict:
        query = urllib.parse.urlencode(params, safe="[],")
        return self.request("GET", path + ("?" + query if query else ""), op)

    def get_all(self, path: str, op: str, **params: str) -> tuple[list[dict], list[dict]]:
        """Follow links.next across pages. Returns (data, included)."""
        params.setdefault("limit", "200")
        payload = self.get(path, op, **params)
        data, included = list(payload.get("data") or []), list(payload.get("included") or [])
        while (payload.get("links") or {}).get("next"):
            nxt = payload["links"]["next"]
            if urllib.parse.urlparse(nxt).netloc != API_HOST:
                raise AscError("refused request host")
            payload = self.request("GET", nxt, op)
            data += payload.get("data") or []
            included += payload.get("included") or []
        return data, included

    def get_optional(self, path: str, op: str, **params: str) -> dict | None:
        """GET that returns None when the resource does not exist yet (HTTP 404)."""
        try:
            return self.get(path, op, **params)
        except AscError as exc:
            if exc.status == 404:
                return None
            raise

    def post(self, path: str, op: str, body: dict) -> dict:
        return self.request("POST", path, op, body)

    def patch(self, path: str, op: str, body: dict) -> dict:
        return self.request("PATCH", path, op, body)

    def upload(self, operation: dict, data: bytes) -> None:
        """Run one returned asset upload operation. It carries its own headers and never the token."""
        url = operation.get("url") or ""
        parsed = urllib.parse.urlparse(url)
        if parsed.scheme != "https":
            raise AscError("asset upload refused: not https")
        self._secrets.append(url)
        req = urllib.request.Request(url, data=data, method=operation.get("method") or "PUT")
        for header in operation.get("requestHeaders") or []:
            req.add_header(header["name"], header["value"])
        try:
            with urllib.request.urlopen(req, timeout=300):
                pass
        except urllib.error.HTTPError as exc:
            raise AscError(self.redact(f"asset upload failed (HTTP {exc.code})")) from None
        except urllib.error.URLError:
            raise AscError("asset upload failed (network error)") from None

    # --- write scope ---

    def adopt(self, path: str, payload: dict) -> None:
        """Remember IDs returned under the app subtree so later writes can target them."""
        if not any(part in self.scope for part in path.split("/")):
            return
        rows = payload.get("data")
        rows = rows if isinstance(rows, list) else [rows] if isinstance(rows, dict) else []
        for row in rows + list(payload.get("included") or []):
            if isinstance(row, dict) and row.get("id"):
                self.scope.add(str(row["id"]))

    def check_write(self, method: str, path: str, body: dict | None) -> None:
        """Allow writes only to app APP_ID and its appStoreVersion VERSION_STRING IOS."""
        parts = [p for p in path.split("/") if p]
        ids = [p for p in parts[2:] if p in self.scope]
        data = (body or {}).get("data") or {}
        targets = list(ids)
        if method == "PATCH" and isinstance(data, list):
            # relationship updates (for example screenshot order) carry a list of resource identifiers
            targets += [str(item.get("id")) for item in data if isinstance(item, dict)]
            data = {}
        if method == "PATCH" and data.get("id"):
            targets.append(str(data["id"]))
        if method == "POST":
            relationships = data.get("relationships") or {}
            related = [
                str(((rel or {}).get("data") or {}).get("id"))
                for rel in relationships.values()
                if isinstance(rel, dict) and isinstance(rel.get("data"), dict)
            ]
            targets += related
            if data.get("type") == "appStoreVersions":
                attrs = data.get("attributes") or {}
                if attrs.get("versionString") != VERSION_STRING or attrs.get("platform") != PLATFORM:
                    raise AscError("write refused: only appStoreVersion 1.0.0 IOS")
        if not targets or any(t not in self.scope for t in targets):
            raise AscError("write refused: outside app " + APP_ID)

    def log_write(self, method: str, op: str, path: str, status: int) -> None:
        if method == "GET":
            return
        self.mutation_log.parent.mkdir(parents=True, exist_ok=True)
        stamp = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())
        ids = ",".join(p for p in path.split("/") if p in self.scope)
        with self.mutation_log.open("a", encoding="utf-8") as handle:
            handle.write(f"{stamp} {method} {op} ids={ids or '-'} HTTP {status}\n")

    # --- lookups ---

    def find_version(self, version: str = VERSION_STRING, platform: str = PLATFORM) -> dict | None:
        rows, _ = self.get_all(
            f"/v1/apps/{APP_ID}/appStoreVersions",
            "find-version",
            **{"filter[versionString]": version, "filter[platform]": platform},
        )
        rows = [r for r in rows if (r.get("attributes") or {}).get("versionString") == version]
        return rows[0] if rows else None


# --- check ---


def read_text(directory: Path, name: str) -> str | None:
    try:
        return (directory / f"{name}.txt").read_text(encoding="utf-8").rstrip("\n")
    except OSError:
        return None


def load_app_json(docs: Path) -> dict:
    try:
        return json.loads((docs / "app.json").read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return {}


def expected_territories(app_json: dict, catalog: set[str]) -> set[str]:
    excluded = set(app_json.get("excluded_territories") or ["CHN"])
    if not app_json.get("eu_trader_verified"):
        excluded |= EU_TERRITORIES
    return catalog - excluded


def strip_symbol(text: str) -> str:
    return text.lstrip("©").strip()


def release_build() -> str | None:
    for candidate in (
        os.environ.get("HANZI_RELEASE_JSON"),
        str(ROOT / ".maxxfactory" / "artifacts" / "release.json"),
        str(ROOT / "build" / "release.json"),
    ):
        if candidate and Path(candidate).is_file():
            try:
                return str(json.loads(Path(candidate).read_text(encoding="utf-8"))["buildNumber"])
            except (OSError, ValueError, KeyError):
                return None
    return None


def screenshot_manifest() -> list[tuple[str, int, str]] | None:
    """Approved set as [(file name, size)] in order, from manifest.sha256 and the files beside it."""
    directory = os.environ.get("HANZI_SCREENSHOT_DIR")
    if not directory:
        common = subprocess.run(
            ["git", "-C", str(ROOT), "rev-parse", "--git-common-dir"],
            capture_output=True,
            text=True,
            check=False,
        ).stdout.strip()
        base = (ROOT / common).resolve().parent if common else ROOT
        directory = str(base / ".maxxfactory" / "artifacts" / "appstore-screenshots")
    folder = Path(directory)
    try:
        lines = (folder / "manifest.sha256").read_text(encoding="utf-8").splitlines()
        entries = []
        for line in lines:
            if not line.strip():
                continue
            digest, name = line.split(None, 1)
            name = name.strip().lstrip("*")
            if not name or Path(name).name != name or name.startswith("."):
                return None
            data = (folder / name).read_bytes()
            if hashlib.sha256(data).hexdigest() != digest.lower():
                return None
            entries.append((name, len(data), hashlib.md5(data).hexdigest()))
        if not entries or len({entry[0] for entry in entries}) != len(entries):
            return None
        return entries
    except (OSError, ValueError):
        return None


def pick_app_info(infos: list[dict]) -> dict:
    """The appInfo being edited (PREPARE_FOR_SUBMISSION), else the first."""
    editable = [i for i in infos if "PREPARE_FOR_SUBMISSION" in (i["attributes"].get("state"), i["attributes"].get("appStoreState"))]
    return (editable or infos)[0]


def check_text(client: Client, docs: Path, version: dict, lines: list[str]) -> dict:
    """Compare listing text. Returns the resolved localizations for later checks."""
    en = docs / "en-US"
    infos, _ = client.get_all(f"/v1/apps/{APP_ID}/appInfos", "app-infos")
    if not infos:
        lines.append("appInfo: missing")
        return {}
    info = pick_app_info(infos)
    info_locs, _ = client.get_all(f"/v1/appInfos/{info['id']}/appInfoLocalizations", "app-info-localizations")
    ver_locs, _ = client.get_all(
        f"/v1/appStoreVersions/{version['id']}/appStoreVersionLocalizations", "version-localizations"
    )
    pick = lambda rows: next((r for r in rows if r["attributes"].get("locale") == "en-US"), None)
    remote = {"appInfoLocalization": pick(info_locs), "versionLocalization": pick(ver_locs)}
    for field, (kind, attribute) in TEXT_FIELDS.items():
        want = read_text(en, field)
        if want is None:
            lines.append(f"{field}: docs/appstore/en-US/{field}.txt missing")
            continue
        row = remote[kind]
        if row is None:
            lines.append(f"{field}: missing (no en-US {kind})")
            continue
        have = row["attributes"].get(attribute)
        if have in (None, ""):
            lines.append(f"{field}: missing")
        elif have != want:
            lines.append(f"{field}: different")
    return {"info": info, "versionLocalization": remote["versionLocalization"]}


def check_version(client: Client, docs: Path, version: dict, lines: list[str]) -> None:
    attrs = version["attributes"]
    copyright_ = read_text(docs / "en-US", "copyright")
    if copyright_ is None:
        lines.append("copyright: docs/appstore/en-US/copyright.txt missing")
    elif not attrs.get("copyright"):
        lines.append("copyright: missing")
    elif strip_symbol(attrs["copyright"]) != strip_symbol(copyright_):
        lines.append("copyright: different")
    if attrs.get("releaseType") != "AFTER_APPROVAL":
        lines.append(f"releaseType: different (have {attrs.get('releaseType')}, want AFTER_APPROVAL)")


def declared_rights(app_json: dict) -> str | None:
    """contentRightsDeclaration implied by app.json uses_third_party_content."""
    uses = app_json.get("uses_third_party_content")
    if not isinstance(uses, bool):
        return None
    return "USES_THIRD_PARTY_CONTENT" if uses else "DOES_NOT_USE_THIRD_PARTY_CONTENT"


def declared_categories(app_json: dict) -> dict[str, str | None]:
    return {
        "primaryCategory": app_json.get("primary_category"),
        "secondaryCategory": app_json.get("secondary_category"),
    }


def check_app(client: Client, docs: Path, app_json: dict, info: dict, lines: list[str]) -> None:
    app = client.get(f"/v1/apps/{APP_ID}", "app")["data"]["attributes"]
    want_rights = declared_rights(app_json)
    if not want_rights:
        lines.append("content rights: docs/appstore/app.json has no uses_third_party_content")
    elif app.get("contentRightsDeclaration") != want_rights:
        lines.append(f"content rights: different (have {app.get('contentRightsDeclaration')}, want {want_rights})")
    detail = client.get(
        f"/v1/appInfos/{info['id']}", "app-info-categories", include="primaryCategory,secondaryCategory"
    )["data"]["relationships"]
    for name, want in declared_categories(app_json).items():
        have = ((detail.get(name) or {}).get("data") or {}).get("id")
        if not want:
            lines.append(f"{name}: docs/appstore/app.json has no {name}")
        elif have != want:
            lines.append(f"{name}: different (have {have}, want {want})")


def check_age_rating(client: Client, app_json: dict, info: dict, lines: list[str]) -> None:
    remote = client.get(f"/v1/appInfos/{info['id']}/ageRatingDeclaration", "age-rating")["data"]["attributes"]
    wanted = app_json.get("age_rating")
    if not wanted:
        lines.append("age rating: docs/appstore/app.json has no age_rating answers")
        return
    for key, want in sorted(wanted.items()):
        if key not in remote:
            lines.append(f"age rating {key}: missing")
        elif remote[key] != want:
            lines.append(f"age rating {key}: different")


def check_price(client: Client, lines: list[str]) -> None:
    schedule = client.get_optional(f"/v1/apps/{APP_ID}/appPriceSchedule", "price-schedule")
    # An app with no price set answers 200 for the schedule and 404 for its manual prices.
    prices_url = f"/v1/appPriceSchedules/{schedule['data']['id']}/manualPrices" if schedule else None
    try:
        rows, included = client.get_all(prices_url, "manual-prices", include="appPricePoint") if prices_url else ([], [])
    except AscError as exc:
        if exc.status != 404:
            raise
        rows, included = [], []
    points = {r["id"]: r["attributes"] for r in included if r.get("type") == "appPricePoints"}
    prices = set()
    for row in rows:
        point = (((row.get("relationships") or {}).get("appPricePoint") or {}).get("data") or {}).get("id")
        prices.add(points.get(point, {}).get("customerPrice"))
    if not prices:
        lines.append("price: missing")
    elif any(price is None or float(price) != 0 for price in prices):
        lines.append("price: different (not Free)")


def check_territories(client: Client, app_json: dict, lines: list[str]) -> None:
    missing, unexpected, restricted = territory_report(client, app_json)
    for label, ids in (("missing", missing), ("unexpected", unexpected), ("restricted", restricted)):
        if ids:
            lines.append(f"territories {label}: {' '.join(ids)}")


def check_review_detail(client: Client, docs: Path, version: dict, lines: list[str]) -> None:
    response = client.get_optional(f"/v1/appStoreVersions/{version['id']}/appStoreReviewDetail", "review-detail")
    detail = (response or {}).get("data")
    if not detail:
        lines.append("review contact: missing")
        return
    attrs = detail["attributes"]
    for key in ("contactFirstName", "contactLastName", "contactPhone", "contactEmail"):
        if not attrs.get(key):
            lines.append(f"review contact {key}: missing")
    want = read_text(docs / "en-US", "review_notes")
    if want is None:
        lines.append("review notes: docs/appstore/en-US/review_notes.txt missing")
    elif not attrs.get("notes"):
        lines.append("review notes: missing")
    elif attrs["notes"].strip() != want.strip():
        lines.append("review notes: different")


def check_screenshots(client: Client, localization: dict | None, lines: list[str]) -> None:
    manifest = screenshot_manifest()
    if manifest is None:
        lines.append("screenshots: approved manifest not found")
        return
    if localization is None:
        lines.append("screenshots: missing (no en-US version localization)")
        return
    sets, _ = client.get_all(
        f"/v1/appStoreVersionLocalizations/{localization['id']}/appScreenshotSets",
        "screenshot-sets",
        **{"filter[screenshotDisplayType]": SCREENSHOT_TYPE},
    )
    if not sets:
        lines.append(f"screenshots: missing ({SCREENSHOT_TYPE} set)")
        return
    shots, _ = client.get_all(f"/v1/appScreenshotSets/{sets[0]['id']}/appScreenshots", "screenshots")
    have = [
        (s["attributes"].get("fileName"), s["attributes"].get("fileSize"), s["attributes"].get("sourceFileChecksum"), (s["attributes"].get("assetDeliveryState") or {}).get("state"))
        for s in shots
    ]
    if len(have) != len(manifest):
        lines.append(f"screenshots: different (have {len(have)}, want {len(manifest)})")
    for position, (name, size, checksum) in enumerate(manifest):
        if position >= len(have):
            lines.append(f"screenshot {position + 1} {name}: missing")
            continue
        got_name, got_size, got_checksum, state = have[position]
        if state != "COMPLETE":
            lines.append(f"screenshot {position + 1} {name}: {state or 'missing'}, want COMPLETE")
        elif (got_name, got_size, got_checksum) != (name, size, checksum):
            lines.append(f"screenshot {position + 1} {name}: different (order, file name, size or checksum)")


def check_build(client: Client, version: dict, lines: list[str]) -> None:
    want = release_build()
    if want is None:
        lines.append("build: release.json missing")
        return
    build = (client.get_optional(f"/v1/appStoreVersions/{version['id']}/build", "version-build") or {}).get("data")
    if not build:
        lines.append("build: missing (none attached)")
    elif str(build["attributes"].get("version")) != want:
        lines.append(f"build: different (attached {build['attributes'].get('version')}, want {want})")


def cmd_check(client: Client, args: argparse.Namespace) -> int:
    docs = Path(args.docs)
    lines: list[str] = []
    version = client.find_version()
    if version is None:
        print(f"appStoreVersion {VERSION_STRING} {PLATFORM}: missing")
        return 1
    app_json = load_app_json(docs)
    if not app_json:
        lines.append("app.json: docs/appstore/app.json missing or unreadable")
    resolved = check_text(client, docs, version, lines)
    check_version(client, docs, version, lines)
    if resolved:
        check_app(client, docs, app_json, resolved["info"], lines)
        check_age_rating(client, app_json, resolved["info"], lines)
        check_screenshots(client, resolved["versionLocalization"], lines)
    check_price(client, lines)
    check_territories(client, app_json, lines)
    check_review_detail(client, docs, version, lines)
    check_build(client, version, lines)
    for line in lines:
        print(line)
    print("App Privacy: not API-verifiable, see H15 evidence")
    return 1 if lines else 0


# --- status ---


def restrictions(statuses: list[str] | None) -> list[str]:
    """Content statuses that block a sale. An unreleased app reads AVAILABLE_FOR_SALE_UNRELEASED_APP
    next to CANNOT_SELL: that pair is the normal state before release, not a restriction."""
    left = set(statuses or [])
    if "AVAILABLE_FOR_SALE_UNRELEASED_APP" in left:
        left.discard("CANNOT_SELL")
    return sorted(left - {"AVAILABLE", "AVAILABLE_FOR_SALE_UNRELEASED_APP"})


def territory_report(client: Client, app_json: dict) -> tuple[list[str], list[str], list[str]]:
    catalog = {r["id"] for r in client.get_all("/v1/territories", "territories")[0]}
    expected = expected_territories(app_json, catalog)
    # 404: no availability set yet, so every expected territory is missing.
    availability = client.get_optional(f"/v1/apps/{APP_ID}/appAvailabilityV2", "app-availability")
    rows = []
    if availability:
        rows, _ = client.get_all(
            f"/v2/appAvailabilities/{availability['data']['id']}/territoryAvailabilities",
            "territory-availabilities",
            include="territory",
        )
    seen: dict[str, dict] = {}
    for row in rows:
        territory = ((row.get("relationships") or {}).get("territory") or {}).get("data") or {}
        if territory.get("id"):
            seen[territory["id"]] = row["attributes"]
    missing = sorted(expected - set(seen))
    unexpected = sorted(t for t, a in seen.items() if t not in expected and a.get("available"))
    restricted = sorted(
        t for t in expected & set(seen) if not seen[t].get("available") or restrictions(seen[t].get("contentStatuses"))
    )
    return missing, unexpected, restricted


def cmd_status(client: Client, args: argparse.Namespace) -> int:
    ok = True
    version = client.find_version()
    if version is None:
        print(f"version {VERSION_STRING} {PLATFORM}: missing")
        return 1
    state = version["attributes"].get("appVersionState")
    print(f"version {VERSION_STRING} {PLATFORM}: appVersionState {state}")
    ok &= state == "READY_FOR_DISTRIBUTION"
    submissions, _ = client.get_all(f"/v1/apps/{APP_ID}/reviewSubmissions", "review-submissions")
    if not submissions:
        print("review submission: none")
    for row in submissions:
        print(f"review submission {row['id']}: {row['attributes'].get('state')}")
    app_json = load_app_json(Path(args.docs))
    if not app_json:
        print("territories: docs/appstore/app.json missing or unreadable")
        return 1
    missing, unexpected, restricted = territory_report(client, app_json)
    for label, ids in (("missing", missing), ("unexpected", unexpected), ("restricted", restricted)):
        print(f"territories {label}: {' '.join(ids) if ids else 'none'}")
    try:
        with urllib.request.urlopen(urllib.request.Request("https://apps.apple.com/app/id6848185216"), timeout=60) as response:
            http_status = response.status
    except urllib.error.HTTPError as exc:
        http_status = exc.code
    except (urllib.error.URLError, OSError):
        http_status = None
    print(f"App Store URL: HTTP {http_status or 'unavailable'}")
    return 0 if ok and http_status == 200 and not (missing or unexpected or restricted) else 1


# --- entry point ---


def build_parser() -> tuple[argparse.ArgumentParser, argparse._SubParsersAction]:
    parser = argparse.ArgumentParser(prog="appstore.py", description="App Store Connect listing tool for Zideck.")
    parser.add_argument("--docs", default=str(ROOT / "docs" / "appstore"), help=argparse.SUPPRESS)
    sub = parser.add_subparsers(dest="command", required=True)
    sub.add_parser("check", help="compare the remote listing with docs/appstore (read-only)").set_defaults(run=cmd_check)
    sub.add_parser("status", help="version state, review submission and territories (read-only)").set_defaults(
        run=cmd_status
    )
    return parser, sub


def load_modules(sub: argparse._SubParsersAction, client: Client) -> None:
    """Load every scripts/appstore_<name>.py, then stub the commands no module provides."""
    here = Path(__file__).resolve().parent
    sys.path.insert(0, str(here))
    for path in sorted(here.glob("appstore_*.py")):
        importlib.import_module(path.stem).register(sub, client)
    for name in PLANNED_COMMANDS:
        if name not in sub.choices:
            sub.add_parser(name, help=f"{name} (not installed)").set_defaults(
                run=lambda c, a, name=name: print(f"{name}: not installed") or 1
            )


def main(argv: list[str] | None = None) -> int:
    parser, sub = build_parser()
    client = Client()
    load_modules(sub, client)
    args = parser.parse_args(argv)
    try:
        return args.run(client, args) or 0
    except AscError as exc:
        print(client.redact(str(exc)), file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
