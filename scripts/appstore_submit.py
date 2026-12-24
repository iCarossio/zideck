"""scripts/appstore.py `submit`: submit appStoreVersion 1.0.0 IOS for App Review.

Release is automatic after approval (releaseType AFTER_APPROVAL); there is no manual path.
Every precondition is read back from App Store Connect right before the first write, and
any failure stops the run before anything is written:

  app 6848185216 with bundle tech.escape.hanzi, version 1.0.0 IOS with releaseType
  AFTER_APPROVAL, the attached build equals the release record, and `check` exits 0
  (which includes the screenshots against the owner-approved manifest).

Existing reviewSubmissions are reconciled first: a submission that already carries this
version is only verified, an open draft for this version (or an empty one) is reused, and
a second submission is never created. A draft that carries another version is never
touched; the run stops. A retry after an ambiguous response reads the state before it
writes again. Output carries operation names, resource IDs and states only.
"""

from __future__ import annotations

import argparse

import appstore
from appstore import APP_ID, PLATFORM, VERSION_STRING, AscError

BUNDLE_ID = "tech.escape.hanzi"
RELEASE_TYPE = "AFTER_APPROVAL"
DRAFT_STATE = "READY_FOR_REVIEW"
SUBMITTED_STATES = ("WAITING_FOR_REVIEW", "IN_REVIEW", "COMPLETING", "COMPLETE")


def submission_versions(client: appstore.Client, submission_id: str) -> set[str]:
    """IDs of the appStoreVersions carried by one review submission."""
    items, _ = client.get_all(f"/v1/reviewSubmissions/{submission_id}/items", "review-submission-items")
    versions = set()
    for item in items:
        data = ((item.get("relationships") or {}).get("appStoreVersion") or {}).get("data") or {}
        versions.add(data.get("id") or "other")
    return versions


def reconcile(client: appstore.Client, version_id: str) -> tuple[dict | None, dict | None]:
    """Return (submitted submission carrying this version, reusable draft). Stops on anything else."""
    rows, _ = client.get_all(f"/v1/apps/{APP_ID}/reviewSubmissions", "review-submissions")
    submitted = draft = None
    for row in rows:
        state = row["attributes"].get("state")
        if row["attributes"].get("platform") not in (None, PLATFORM):
            continue
        versions = submission_versions(client, row["id"])
        mine = version_id in versions
        if state == DRAFT_STATE:
            if versions - {version_id}:
                raise AscError(f"review submission {row['id']}: open draft carries another item, not touched")
            if draft is not None:
                raise AscError(f"review submission {row['id']}: more than one open draft")
            draft = row
        elif mine and state in SUBMITTED_STATES:
            submitted = row
        elif mine:
            raise AscError(f"review submission {row['id']}: state {state}, resolve it first (status shows it)")
    return submitted, draft


def preconditions(client: appstore.Client, args: argparse.Namespace) -> dict:
    """Read every gate back from App Store Connect. Returns the version resource."""
    problems: list[str] = []
    app_data = client.get(f"/v1/apps/{APP_ID}", "app")["data"]
    app = app_data.get("attributes") or {}
    if app_data.get("id") != APP_ID:
        problems.append("app: id differs")
    if app.get("bundleId") != BUNDLE_ID:
        problems.append("app: bundle id differs")
    version = client.find_version()
    if version is None:
        raise AscError(f"precondition: appStoreVersion {VERSION_STRING} {PLATFORM} missing")
    attrs = version["attributes"]
    if attrs.get("versionString") != VERSION_STRING:
        problems.append("version: version string differs")
    if attrs.get("platform") != PLATFORM:
        problems.append("version: platform differs")
    if attrs.get("releaseType") != RELEASE_TYPE:
        problems.append(f"version: releaseType {attrs.get('releaseType')}, want {RELEASE_TYPE}")
    want = appstore.release_build()
    if want is None:
        problems.append("build: release record missing")
    else:
        build = (client.get_optional(f"/v1/appStoreVersions/{version['id']}/build", "version-build") or {}).get("data")
        if not build or str((build.get("attributes") or {}).get("version")) != want:
            problems.append(f"build: attached build is not release record build {want}")
    if problems:
        raise AscError("precondition failed: " + "; ".join(problems))
    if appstore.cmd_check(client, args) != 0:
        raise AscError("precondition failed: check does not exit 0")
    return version


def create_draft(client: appstore.Client) -> dict:
    body = {
        "data": {
            "type": "reviewSubmissions",
            "attributes": {"platform": PLATFORM},
            "relationships": {"app": {"data": {"type": "apps", "id": APP_ID}}},
        }
    }
    row = client.post("/v1/reviewSubmissions", "create-review-submission", body)["data"]
    client.scope.add(row["id"])
    return row


def add_item(client: appstore.Client, submission_id: str, version_id: str) -> None:
    body = {
        "data": {
            "type": "reviewSubmissionItems",
            "relationships": {
                "reviewSubmission": {"data": {"type": "reviewSubmissions", "id": submission_id}},
                "appStoreVersion": {"data": {"type": "appStoreVersions", "id": version_id}},
            },
        }
    }
    client.post("/v1/reviewSubmissionItems", "add-review-submission-item", body)


def submission_state(client: appstore.Client, submission_id: str) -> str | None:
    data = client.get(f"/v1/reviewSubmissions/{submission_id}", "review-submission")["data"]
    return (data.get("attributes") or {}).get("state")


def submit_draft(client: appstore.Client, submission_id: str) -> None:
    body = {
        "data": {
            "type": "reviewSubmissions",
            "id": submission_id,
            "attributes": {"submitted": True},
        }
    }
    try:
        client.patch(f"/v1/reviewSubmissions/{submission_id}", "submit-review-submission", body)
    except AscError as exc:
        # Ambiguous outcome (no HTTP answer, or a server error): read the state before giving up.
        if exc.status is not None and exc.status < 500:
            raise
        if submission_state(client, submission_id) not in SUBMITTED_STATES:
            raise


def cmd_submit(client: appstore.Client, args: argparse.Namespace) -> int:
    version = client.find_version()
    if version is None:
        raise AscError(f"submit: appStoreVersion {VERSION_STRING} {PLATFORM} missing")
    submitted, draft = reconcile(client, version["id"])
    if submitted is None:
        version = preconditions(client, args)
        # Read the submissions again: the checks above took time and a retry may have raced.
        submitted, draft = reconcile(client, version["id"])
    if submitted is None:
        if draft is None:
            draft = create_draft(client)
            print(f"submit: created review submission {draft['id']}")
        else:
            client.scope.add(draft["id"])
            print(f"submit: reusing review submission {draft['id']}")
        if version["id"] not in submission_versions(client, draft["id"]):
            add_item(client, draft["id"], version["id"])
        submit_draft(client, draft["id"])
        submitted = draft
    state = submission_state(client, submitted["id"])
    if state not in SUBMITTED_STATES:
        raise AscError(f"submit: review submission {submitted['id']} is {state}, want WAITING_FOR_REVIEW or later")
    print(f"submit: review submission {submitted['id']}: {state}")
    return 0


def register(subparsers: argparse._SubParsersAction, client: appstore.Client) -> None:
    subparsers.add_parser(
        "submit", help="submit version 1.0.0 for App Review, automatic release (writes, irreversible)"
    ).set_defaults(run=cmd_submit)
