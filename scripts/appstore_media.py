"""scripts/appstore.py `shots` and `attach`: store screenshots and the build.

`shots DIR` verifies DIR/manifest.sha256 against the PNGs, uploads them to the 6.9-inch
screenshot set of the en-US version localization, waits for every asset to be COMPLETE, sets
the order, and only then deletes stale screenshots. A failure leaves the old set in place.
`attach` attaches the build named by the release record to the version and reads it back.

Output carries operation names, resource IDs, file names and counts only. Signed upload
URLs, headers, tokens and request bodies are never printed.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import struct
import time
from pathlib import Path

import appstore
from appstore import APP_ID, SCREENSHOT_TYPE, ROOT, AscError

SCREENSHOT_SIZE = (1320, 2868)
SET_CAPACITY = 10
POLL_SECONDS = 2.0
POLL_ATTEMPTS = 90
PNG_MAGIC = b"\x89PNG\r\n\x1a\n"
# PNG color types that carry an alpha channel (grayscale+alpha, RGBA).
ALPHA_COLOR_TYPES = (4, 6)


# --- shots ---


def png_info(data: bytes) -> tuple[int, int, int]:
    """(width, height, color type) from the IHDR chunk."""
    if data[:8] != PNG_MAGIC or data[12:16] != b"IHDR":
        raise AscError("screenshot is not a PNG")
    width, height = struct.unpack(">II", data[16:24])
    return width, height, data[25]


def load_approved_set(directory: Path) -> list[tuple[str, bytes]]:
    """Read manifest.sha256, verify every file against it. Returns [(file name, bytes)] in order."""
    try:
        lines = (directory / "manifest.sha256").read_text(encoding="utf-8").splitlines()
    except OSError:
        raise AscError("screenshots: manifest.sha256 not found") from None
    entries = []
    for line in lines:
        if line.strip():
            digest, _, name = line.strip().partition(" ")
            entries.append((digest.lower(), name.strip().lstrip("*")))
    if len(entries) != 6 or len({name for _, name in entries}) != 6:
        raise AscError(f"screenshots: manifest lists {len(entries)} entries, want six distinct files")
    shots = []
    for digest, name in entries:
        if "/" in name or name.startswith("."):
            raise AscError(f"screenshots: {name}: file name must sit beside the manifest")
        try:
            data = (directory / name).read_bytes()
        except OSError:
            raise AscError(f"screenshots: {name}: file missing") from None
        if hashlib.sha256(data).hexdigest() != digest:
            raise AscError(f"screenshots: {name}: SHA-256 differs from manifest.sha256")
        width, height, color = png_info(data)
        if (width, height) != SCREENSHOT_SIZE or color in ALPHA_COLOR_TYPES:
            raise AscError(f"screenshots: {name}: want {SCREENSHOT_SIZE[0]}x{SCREENSHOT_SIZE[1]} PNG without alpha")
        shots.append((name, data))
    return shots


def version_localization(client: appstore.Client, version: dict) -> dict:
    rows, _ = client.get_all(
        f"/v1/appStoreVersions/{version['id']}/appStoreVersionLocalizations", "version-localizations"
    )
    row = next((r for r in rows if r["attributes"].get("locale") == "en-US"), None)
    if row is None:
        raise AscError("screenshots: version has no en-US localization")
    return row


def screenshot_set(client: appstore.Client, localization: dict) -> dict:
    """The 6.9-inch set of the localization, created when it does not exist."""
    sets, _ = client.get_all(
        f"/v1/appStoreVersionLocalizations/{localization['id']}/appScreenshotSets",
        "screenshot-sets",
        **{"filter[screenshotDisplayType]": SCREENSHOT_TYPE},
    )
    if sets:
        return sets[0]
    body = {
        "data": {
            "type": "appScreenshotSets",
            "attributes": {"screenshotDisplayType": SCREENSHOT_TYPE},
            "relationships": {
                "appStoreVersionLocalization": {
                    "data": {"type": "appStoreVersionLocalizations", "id": localization["id"]}
                }
            },
        }
    }
    created = client.post("/v1/appScreenshotSets", "create-screenshot-set", body)["data"]
    client.scope.add(created["id"])
    return created


def delivery_state(row: dict) -> str | None:
    return ((row.get("attributes") or {}).get("assetDeliveryState") or {}).get("state")


def reserve_and_upload(client: appstore.Client, set_id: str, name: str, data: bytes) -> str:
    """Reserve one screenshot, perform its upload operations, commit it. Returns its ID."""
    body = {
        "data": {
            "type": "appScreenshots",
            "attributes": {"fileName": name, "fileSize": len(data)},
            "relationships": {"appScreenshotSet": {"data": {"type": "appScreenshotSets", "id": set_id}}},
        }
    }
    row = client.post("/v1/appScreenshots", "reserve-screenshot", body)["data"]
    shot_id = row["id"]
    client.scope.add(shot_id)
    operations = (row.get("attributes") or {}).get("uploadOperations") or []
    if not operations:
        raise AscError(f"screenshot {shot_id}: no upload operations returned")
    for operation in operations:
        offset, length = int(operation.get("offset") or 0), int(operation.get("length") or 0)
        if offset < 0 or length <= 0 or offset + length > len(data):
            raise AscError(f"screenshot {shot_id}: upload operation outside the file")
        client.upload(operation, data[offset : offset + length])
    commit = {
        "data": {
            "type": "appScreenshots",
            "id": shot_id,
            "attributes": {"uploaded": True, "sourceFileChecksum": hashlib.md5(data).hexdigest()},
        }
    }
    client.patch(f"/v1/appScreenshots/{shot_id}", "commit-screenshot", commit)
    return shot_id


def wait_complete(client: appstore.Client, shot_id: str, sleep=time.sleep) -> None:
    for _ in range(POLL_ATTEMPTS):
        row = client.get(f"/v1/appScreenshots/{shot_id}", "poll-screenshot")["data"]
        state = delivery_state(row)
        if state == "COMPLETE":
            return
        if state == "FAILED":
            errors = ((row["attributes"].get("assetDeliveryState") or {}).get("errors")) or []
            codes = ", ".join(sorted({str(e.get("code")) for e in errors if e.get("code")}))
            raise AscError(f"screenshot {shot_id}: asset delivery FAILED" + (f": {codes}" if codes else ""))
        sleep(POLL_SECONDS)
    raise AscError(f"screenshot {shot_id}: not COMPLETE after {int(POLL_SECONDS * POLL_ATTEMPTS)} s")


def current_shots(client: appstore.Client, set_id: str) -> list[dict]:
    rows, _ = client.get_all(f"/v1/appScreenshotSets/{set_id}/appScreenshots", "screenshots")
    return rows


def upload_set(client: appstore.Client, directory: Path, sleep=time.sleep) -> int:
    shots = load_approved_set(directory)
    version = client.find_version()
    if version is None:
        raise AscError(f"appStoreVersion {appstore.VERSION_STRING} {appstore.PLATFORM}: missing")
    localization = version_localization(client, version)
    target = screenshot_set(client, localization)
    old = current_shots(client, target["id"])
    # Broken leftovers carry no value: clear them first so they do not use set capacity.
    for row in [r for r in old if delivery_state(r) != "COMPLETE"]:
        client.request("DELETE", f"/v1/appScreenshots/{row['id']}", "delete-incomplete-screenshot")
    complete = [r for r in old if delivery_state(r) == "COMPLETE"]
    remaining = complete.copy()
    selected = []
    for name, data in shots:
        checksum = hashlib.md5(data).hexdigest()
        match = next((r for r in remaining if (r.get("attributes") or {}).get("fileName") == name
                      and (r.get("attributes") or {}).get("sourceFileChecksum") == checksum), None)
        selected.append(match)
        if match is not None:
            remaining.remove(match)
    stale = remaining
    missing = sum(row is None for row in selected)
    if len(complete) + missing > SET_CAPACITY:
        raise AscError(
            f"screenshots: set holds {len(complete)}, adding {missing} exceeds {SET_CAPACITY}; "
            "the old set is left unchanged"
        )
    new_ids = []
    for (name, data), existing in zip(shots, selected):
        if existing is not None:
            new_ids.append(existing["id"])
            continue
        shot_id = reserve_and_upload(client, target["id"], name, data)
        new_ids.append(shot_id)
        print(f"screenshot {name}: uploaded as {shot_id}")
    for shot_id in new_ids:
        wait_complete(client, shot_id, sleep)
    # Apple replaces the whole relationship, so the list names every screenshot of the set: the
    # new ones in approved order first. Stale ones are deleted only after this, so a failure
    # above never empties a good set.
    order = {"data": [{"type": "appScreenshots", "id": r} for r in new_ids + [row["id"] for row in stale]]}
    client.patch(f"/v1/appScreenshotSets/{target['id']}/relationships/appScreenshots", "order-screenshots", order)
    for row in stale:
        client.request("DELETE", f"/v1/appScreenshots/{row['id']}", "delete-stale-screenshot")
    final = current_shots(client, target["id"])
    got = [(r["attributes"].get("fileName"), r["attributes"].get("sourceFileChecksum"), delivery_state(r)) for r in final]
    want = [(name, hashlib.md5(data).hexdigest(), "COMPLETE") for name, data in shots]
    if got != want:
        raise AscError("screenshots: set differs from the approved set after upload")
    print(f"screenshots: {len(final)} COMPLETE in order, set {target['id']}")
    return 0


def cmd_shots(client: appstore.Client, args: argparse.Namespace) -> int:
    return upload_set(client, Path(args.directory))


# --- attach ---


def release_record() -> tuple[str, str]:
    """(version, buildNumber) from the release record."""
    for candidate in (
        os.environ.get("HANZI_RELEASE_JSON"),
        str(ROOT / ".maxxfactory" / "artifacts" / "release.json"),
        str(ROOT / "build" / "release.json"),
    ):
        if candidate and Path(candidate).is_file():
            try:
                data = json.loads(Path(candidate).read_text(encoding="utf-8"))
                return str(data["version"]), str(data["buildNumber"])
            except (OSError, ValueError, KeyError):
                raise AscError("attach: release.json is unreadable") from None
    raise AscError("attach: release.json not found")


def matching_builds(client: appstore.Client, version: str, build_number: str) -> list[dict]:
    rows, included = client.get_all(
        "/v1/builds",
        "find-build",
        **{
            "filter[app]": APP_ID,
            "filter[version]": build_number,
            "filter[preReleaseVersion.version]": version,
            "include": "preReleaseVersion",
        },
    )
    marketing = {r["id"]: (r.get("attributes") or {}).get("version") for r in included if r.get("type") == "preReleaseVersions"}
    matched = []
    for row in rows:
        relation = ((row.get("relationships") or {}).get("preReleaseVersion") or {}).get("data") or {}
        if (row.get("attributes") or {}).get("version") == build_number and marketing.get(relation.get("id")) == version:
            matched.append(row)
    return matched


def wait_valid(client: appstore.Client, version: str, build_number: str, sleep=time.sleep) -> dict:
    state = None
    for _ in range(POLL_ATTEMPTS):
        matched = matching_builds(client, version, build_number)
        if len(matched) > 1:
            raise AscError(f"attach: {len(matched)} builds match {version} ({build_number})")
        if matched:
            state = matched[0]["attributes"].get("processingState")
            if state == "VALID":
                return matched[0]
            if state in ("FAILED", "INVALID"):
                raise AscError(f"attach: build {matched[0]['id']} processingState {state}")
        sleep(POLL_SECONDS * 5)
    raise AscError(f"attach: build {version} ({build_number}) not VALID ({state or 'not found'})")


def attach_build(client: appstore.Client, sleep=time.sleep) -> int:
    version_string, build_number = release_record()
    version = client.find_version()
    if version is None:
        raise AscError(f"appStoreVersion {appstore.VERSION_STRING} {appstore.PLATFORM}: missing")
    build = wait_valid(client, version_string, build_number, sleep)
    # The build was listed with filter[app], so it belongs to the app: allow the one write.
    client.scope.add(build["id"])
    body = {"data": {"type": "builds", "id": build["id"]}}
    client.patch(f"/v1/appStoreVersions/{version['id']}/relationships/build", "attach-build", body)
    attached = (client.get_optional(f"/v1/appStoreVersions/{version['id']}/build", "version-build") or {}).get("data")
    if not attached or attached["id"] != build["id"] or str(attached["attributes"].get("version")) != build_number:
        raise AscError("attach: read-back build differs from the release record")
    print(f"build {build['id']}: {version_string} ({build_number}) VALID, attached to version {version['id']}")
    return 0


def cmd_attach(client: appstore.Client, args: argparse.Namespace) -> int:
    return attach_build(client)


def register(subparsers: argparse._SubParsersAction, client: appstore.Client) -> None:
    shots = subparsers.add_parser("shots", help="upload the approved 6.9-inch screenshots (writes)")
    shots.add_argument("directory", metavar="DIR", help="folder with the six PNGs and manifest.sha256")
    shots.set_defaults(run=cmd_shots)
    subparsers.add_parser("attach", help="attach the build named by the release record (writes)").set_defaults(
        run=cmd_attach
    )
