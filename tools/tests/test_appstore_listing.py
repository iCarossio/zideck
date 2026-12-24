"""scripts/appstore_listing.py: push request shapes, idempotence and redaction against a stateful fake."""

import importlib.util
import io
import json
import shutil
import sys
import urllib.error
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parents[2]
SCRIPTS = ROOT / "scripts"
sys.path.insert(0, str(SCRIPTS))
for name in ("appstore", "appstore_listing"):
    spec = importlib.util.spec_from_file_location(name, SCRIPTS / f"{name}.py")
    module = importlib.util.module_from_spec(spec)
    sys.modules[name] = module
    spec.loader.exec_module(module)
appstore, listing = sys.modules["appstore"], sys.modules["appstore_listing"]

TOKEN = "eyJPLANTED.TOKEN.SIGNATURE"
PHONE = "+33 600000042"
ENV = {
    "ASC_KEY_ID": "KEY1234567",
    "ASC_ISSUER_ID": "aaaa-bbbb",
    "ASC_REVIEW_FIRST_NAME": "Ada",
    "ASC_REVIEW_LAST_NAME": "Lovelace",
    "ASC_REVIEW_PHONE": PHONE,
    "ASC_REVIEW_EMAIL": "review.contact@example.test",
}


class Response(io.BytesIO):
    status = 200

    def __enter__(self):
        return self

    def __exit__(self, *exc):
        return False


class Fake:
    """A small App Store Connect: resources keyed by (type, id), created and patched like Apple does."""

    def __init__(self, with_version=False, fail_on=None):
        self.requests = []
        self.fail_on = fail_on
        self.rows = {
            ("apps", APP): {"contentRightsDeclaration": None},
            ("appInfos", "info1"): {"state": "PREPARE_FOR_SUBMISSION"},
            ("ageRatingDeclarations", "age1"): {"gambling": True, "kidsAgeBand": None},
        }
        self.categories = {"primaryCategory": None, "secondaryCategory": None}
        self.parent = {}
        if with_version:
            self.rows[("appStoreVersions", "ver0")] = {"versionString": "1.0.0", "platform": "IOS", "releaseType": "MANUAL"}

    def writes(self):
        return [r for r in self.requests if r.get_method() != "GET"]

    def resource(self, kind, rid):
        return {"type": kind, "id": rid, "attributes": self.rows[(kind, rid)]}

    def children(self, kind, parent_id):
        return [self.resource(k, i) for (k, i) in self.rows if k == kind and self.parent.get((k, i)) == parent_id]

    def answer(self, status, body):
        raw = json.dumps(body).encode()
        if status >= 400:
            raise urllib.error.HTTPError("u", status, "err", {}, io.BytesIO(json.dumps(
                {"errors": [{"code": "ENTITY_ERROR", "detail": PHONE}]}).encode()))
        return Response(raw)

    def __call__(self, req, timeout=None):
        self.requests.append(req)
        method = req.get_method()
        path = req.full_url.split("api.appstoreconnect.apple.com", 1)[1].split("?")[0]
        body = json.loads(req.data) if req.data else None
        if self.fail_on and method != "GET" and self.fail_on in path:
            return self.answer(409, {})
        if method == "POST":
            kind = path.rsplit("/", 1)[1]
            data = body["data"]
            rid = f"{kind}-new"
            self.rows[(kind, rid)] = dict(data["attributes"])
            self.parent[(kind, rid)] = next(iter(data["relationships"].values()))["data"]["id"]
            return self.answer(201, {"data": self.resource(kind, rid)})
        if method == "PATCH":
            kind, rid = path.split("/")[2:4]
            data = body["data"]
            if kind == "appInfos":
                for name, rel in data["relationships"].items():
                    self.categories[name] = rel["data"]["id"]
            else:
                self.rows[(kind, rid)].update(data.get("attributes") or {})
            return self.answer(200, {"data": self.resource(kind, rid)})
        if path == f"/v1/apps/{APP}":
            return self.answer(200, {"data": self.resource("apps", APP)})
        if path == f"/v1/apps/{APP}/appStoreVersions":
            return self.answer(200, {"data": self.children_or_version()})
        if path == f"/v1/apps/{APP}/appInfos":
            return self.answer(200, {"data": [self.resource("appInfos", "info1")]})
        if path == "/v1/appInfos/info1":
            rel = {n: {"data": {"id": c} if c else None} for n, c in self.categories.items()}
            return self.answer(200, {"data": {"id": "info1", "relationships": rel}})
        if path == "/v1/appInfos/info1/ageRatingDeclaration":
            return self.answer(200, {"data": self.resource("ageRatingDeclarations", "age1")})
        if path == "/v1/appInfos/info1/appInfoLocalizations":
            return self.answer(200, {"data": self.children("appInfoLocalizations", "info1")})
        if path.endswith("/appStoreVersionLocalizations"):
            return self.answer(200, {"data": self.children("appStoreVersionLocalizations", path.split("/")[3])})
        if path.endswith("/appStoreReviewDetail"):
            found = self.children("appStoreReviewDetails", path.split("/")[3])
            return self.answer(200, {"data": found[0] if found else None})
        raise AssertionError(f"unexpected {method} {path}")

    def children_or_version(self):
        return [self.resource(k, i) for (k, i) in self.rows if k == "appStoreVersions"]


APP = "6848185216"


@pytest.fixture
def docs(tmp_path):
    shutil.copytree(ROOT / "docs" / "appstore", tmp_path / "appstore")
    return tmp_path / "appstore"


@pytest.fixture
def make_client(tmp_path, monkeypatch):
    def build(fake, env=ENV):
        monkeypatch.setattr(appstore.urllib.request, "urlopen", fake)
        monkeypatch.setattr(appstore, "ENV_FILE", tmp_path / "absent.env")
        client = appstore.Client(env=dict(env), mutation_log=tmp_path / "log")
        client._token = (TOKEN, 9e12)
        return client

    return build


def push(client, docs):
    return listing.cmd_push(client, type("Args", (), {"docs": str(docs)})())


def test_push_adopts_editable_ios_version(docs, make_client):
    fake = Fake(with_version=True)
    fake.rows[("appStoreVersions", "ver0")].update(versionString="1.0", appVersionState="PREPARE_FOR_SUBMISSION")
    client = make_client(fake)
    assert push(client, docs) == 0
    assert fake.rows[("appStoreVersions", "ver0")]["versionString"] == "1.0.0"
    assert not any(r.get_method() == "POST" and r.full_url.endswith("/appStoreVersions") for r in fake.requests)


@pytest.mark.parametrize("with_version", [False, True])
def test_push_writes_every_item_with_exact_shapes_then_second_push_writes_nothing(docs, make_client, with_version, capsys):
    fake = Fake(with_version=with_version)
    client = make_client(fake)
    assert push(client, docs) == 0
    posts = {r.full_url.rsplit("/", 1)[1]: json.loads(r.data)["data"] for r in fake.writes() if r.get_method() == "POST"}
    want = {"appStoreVersionLocalizations", "appInfoLocalizations", "appStoreReviewDetails"}
    assert set(posts) == want | (set() if with_version else {"appStoreVersions"})
    if not with_version:
        assert posts["appStoreVersions"]["attributes"] == {
            "versionString": "1.0.0", "platform": "IOS", "releaseType": "AFTER_APPROVAL",
            "copyright": (docs / "en-US" / "copyright.txt").read_text().rstrip("\n"),
        }
    version_loc = posts["appStoreVersionLocalizations"]["attributes"]
    assert set(version_loc) == {"locale", "description", "keywords", "promotionalText", "supportUrl", "marketingUrl"}
    assert "whatsNew" not in version_loc
    assert set(posts["appInfoLocalizations"]["attributes"]) == {"locale", "name", "subtitle", "privacyPolicyUrl"}
    review = posts["appStoreReviewDetails"]["attributes"]
    assert review["demoAccountRequired"] is False and review["contactPhone"] == PHONE
    assert review["notes"] == (docs / "en-US" / "review_notes.txt").read_text().rstrip("\n")
    assert fake.categories == {"primaryCategory": "EDUCATION", "secondaryCategory": "REFERENCE"}
    assert fake.rows[("apps", APP)]["contentRightsDeclaration"] == "USES_THIRD_PARTY_CONTENT"
    assert fake.rows[("ageRatingDeclarations", "age1")]["gambling"] is False
    assert all(r.get_header("Authorization") == "Bearer " + TOKEN for r in fake.requests)
    first = len(fake.writes())
    capsys.readouterr()
    assert push(client, docs) == 0
    assert len(fake.writes()) == first
    assert "0 item(s) written" in capsys.readouterr().out


def test_second_push_patches_only_what_changed(docs, make_client):
    fake = Fake()
    client = make_client(fake)
    push(client, docs)
    (docs / "en-US" / "subtitle.txt").write_text("A new subtitle\n")
    before = len(fake.writes())
    push(client, docs)
    patches = fake.writes()[before:]
    assert [(r.get_method(), r.full_url.rsplit("/", 2)[1]) for r in patches] == [("PATCH", "appInfoLocalizations")]
    assert json.loads(patches[0].data)["data"]["attributes"] == {"subtitle": "A new subtitle"}


def test_failure_and_logs_carry_no_secrets(docs, make_client, tmp_path, capsys):
    fake = Fake(fail_on="appStoreReviewDetails")
    client = make_client(fake)
    with pytest.raises(appstore.AscError) as raised:
        push(client, docs)
    message = client.redact(str(raised.value))
    out = capsys.readouterr().out + message + (tmp_path / "log").read_text()
    assert "HTTP 409" in message and "ENTITY_ERROR" in message
    for secret in (TOKEN, PHONE, ENV["ASC_REVIEW_EMAIL"], ENV["ASC_REVIEW_FIRST_NAME"]):
        assert secret not in out


@pytest.mark.parametrize("break_it", ["missing_env", "missing_text"])
def test_bad_inputs_are_refused_before_any_request(docs, make_client, break_it):
    fake = Fake()
    env = {k: v for k, v in ENV.items() if k != "ASC_REVIEW_PHONE"} if break_it == "missing_env" else ENV
    if break_it == "missing_text":
        (docs / "en-US" / "keywords.txt").unlink()
    with pytest.raises(appstore.AscError):
        push(make_client(fake, env), docs)
    assert fake.requests == []
