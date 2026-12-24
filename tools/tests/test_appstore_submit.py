"""scripts/appstore_submit.py: precondition stops, draft reuse, no duplicate submission."""

import argparse
import importlib.util
import sys
from pathlib import Path

import pytest

SCRIPTS = Path(__file__).resolve().parents[2] / "scripts"
sys.path.insert(0, str(SCRIPTS))
for name in ("appstore", "appstore_submit"):
    spec = importlib.util.spec_from_file_location(name, SCRIPTS / f"{name}.py")
    module = importlib.util.module_from_spec(spec)
    sys.modules[name] = module
    spec.loader.exec_module(module)
appstore, submit = sys.modules["appstore"], sys.modules["appstore_submit"]

VERSION = {"id": "v1", "attributes": {"versionString": "1.0.0", "platform": "IOS", "releaseType": "AFTER_APPROVAL"}}


class Fake:
    """Stateful review submissions of one app. Items map a submission to version IDs."""

    def __init__(self, submissions=(), bundle="tech.escape.hanzi", release="AFTER_APPROVAL", build="7"):
        self.subs = {sid: {"state": state, "items": list(items)} for sid, state, items in submissions}
        self.bundle, self.build = bundle, build
        self.version = {"id": "v1", "attributes": {**VERSION["attributes"], "releaseType": release}}
        self.scope = {appstore.APP_ID}
        self.writes = []

    def find_version(self):
        return self.version

    def get(self, path, op, **params):
        if path.endswith(appstore.APP_ID):
            return {"data": {"id": appstore.APP_ID, "attributes": {"bundleId": self.bundle}}}
        sid = path.rsplit("/", 1)[1]
        return {"data": {"id": sid, "attributes": {"state": self.subs[sid]["state"]}}}

    def get_optional(self, path, op, **params):
        return {"data": {"attributes": {"version": self.build}}}

    def get_all(self, path, op, **params):
        if path.endswith("/reviewSubmissions"):
            return [{"id": s, "attributes": {"state": v["state"], "platform": "IOS"}} for s, v in self.subs.items()], []
        sid = path.split("/")[3]
        return [{"relationships": {"appStoreVersion": {"data": {"id": i} if i else None}}} for i in self.subs[sid]["items"]], []

    def post(self, path, op, body):
        self.writes.append(op)
        if op == "create-review-submission":
            self.subs["new"] = {"state": "READY_FOR_REVIEW", "items": []}
            return {"data": {"id": "new"}}
        sid = body["data"]["relationships"]["reviewSubmission"]["data"]["id"]
        self.subs[sid]["items"].append(body["data"]["relationships"]["appStoreVersion"]["data"]["id"])
        return {}

    def patch(self, path, op, body):
        self.writes.append(op)
        self.subs[body["data"]["id"]]["state"] = "WAITING_FOR_REVIEW"
        return {}


@pytest.fixture
def go(monkeypatch):
    def run(fake, check=0, release="7"):
        monkeypatch.setattr(appstore, "release_build", lambda: release)
        monkeypatch.setattr(appstore, "cmd_check", lambda c, a: check)
        return submit.cmd_submit(fake, argparse.Namespace(docs="x"))

    return run


@pytest.mark.parametrize(
    "fake, check, release, message",
    [
        (Fake(bundle="other.app"), 0, "7", "bundle id"),
        (Fake(release="MANUAL"), 0, "7", "releaseType MANUAL"),
        (Fake(build="6"), 0, "7", "release record build 7"),
        (Fake(), 0, None, "release record missing"),
        (Fake(), 1, "7", "check does not exit 0"),
    ],
)
def test_failed_precondition_stops_before_any_write(go, fake, check, release, message):
    with pytest.raises(appstore.AscError, match=message):
        go(fake, check, release)
    assert fake.writes == []


def test_creates_one_submission_then_a_rerun_writes_nothing(go):
    fake = Fake()
    assert go(fake) == 0
    assert fake.writes == ["create-review-submission", "add-review-submission-item", "submit-review-submission"]
    assert go(fake) == 0 and len(fake.subs) == 1 and len(fake.writes) == 3


@pytest.mark.parametrize("items", [[], ["v1"]])
def test_open_draft_is_reused(go, items):
    fake = Fake(submissions=[("d1", "READY_FOR_REVIEW", items)])
    go(fake)
    assert set(fake.subs) == {"d1"} and fake.subs["d1"]["state"] == "WAITING_FOR_REVIEW"
    assert fake.writes.count("add-review-submission-item") == (0 if items else 1)


def test_draft_of_another_item_is_not_touched(go):
    fake = Fake(submissions=[("d1", "READY_FOR_REVIEW", ["v0"])])
    with pytest.raises(appstore.AscError, match="not touched"):
        go(fake)
    assert fake.writes == []


def test_screenshot_manifest_checks_file_digest(tmp_path, monkeypatch):
    import hashlib

    monkeypatch.setenv("HANZI_SCREENSHOT_DIR", str(tmp_path))
    data = b"approved image"
    (tmp_path / "1.png").write_bytes(data)
    (tmp_path / "manifest.sha256").write_text(f"{hashlib.sha256(data).hexdigest()}  1.png\n")
    assert appstore.screenshot_manifest() == [("1.png", len(data), hashlib.md5(data).hexdigest())]
    (tmp_path / "1.png").write_bytes(b"changed image!")
    assert appstore.screenshot_manifest() is None


def test_remote_screenshot_checksum_must_match(monkeypatch):
    monkeypatch.setattr(appstore, "screenshot_manifest", lambda: [("1.png", 4, "approved")])

    class Screenshots:
        def get_all(self, path, op, **kwargs):
            if op == "screenshot-sets":
                return [{"id": "set"}], []
            return [{"attributes": {"fileName": "1.png", "fileSize": 4,
                                    "sourceFileChecksum": "different",
                                    "assetDeliveryState": {"state": "COMPLETE"}}}], []

    lines = []
    appstore.check_screenshots(Screenshots(), {"id": "locale"}, lines)
    assert len(lines) == 1 and "checksum" in lines[0]
