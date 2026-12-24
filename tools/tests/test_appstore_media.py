"""scripts/appstore_media.py: screenshot upload replayed from a fixture, build attach."""

import hashlib
import importlib.util
import io
import json
import struct
import sys
import urllib.error
import zlib
from pathlib import Path

import pytest

SCRIPTS = Path(__file__).resolve().parents[2] / "scripts"
sys.path.insert(0, str(SCRIPTS))
for name in ("appstore", "appstore_media"):
    spec = importlib.util.spec_from_file_location(name, SCRIPTS / f"{name}.py")
    module = importlib.util.module_from_spec(spec)
    sys.modules[name] = module
    spec.loader.exec_module(module)
appstore, media = sys.modules["appstore"], sys.modules["appstore_media"]

TOKEN = "eyJPLANTED.TOKEN.SIGNATURE"
UPLOAD_URL = "https://store-upload.example/signed?sig=SECRETSIG"
API_HOST = "api.appstoreconnect.apple.com"


def png(width=1320, height=2868, color=2, fill=0):
    def chunk(kind, body):
        return struct.pack(">I", len(body)) + kind + body + struct.pack(">I", zlib.crc32(kind + body))

    header = struct.pack(">IIBBBBB", width, height, 8, color, 0, 0, 0)
    return media.PNG_MAGIC + chunk(b"IHDR", header) + chunk(b"IDAT", zlib.compress(bytes([fill]))) + chunk(b"IEND", b"")


def approved_dir(tmp_path, **overrides):
    files = {f"{i}.png": png(fill=i) for i in range(1, 7)}
    files.update(overrides)
    lines = []
    for name, data in files.items():
        (tmp_path / name).write_bytes(data)
        lines.append(f"{hashlib.sha256(data).hexdigest()}  {name}")
    (tmp_path / "manifest.sha256").write_text("\n".join(lines) + "\n")
    return tmp_path


class Response(io.BytesIO):
    status = 200

    def __enter__(self):
        return self

    def __exit__(self, *exc):
        return False


class Fake:
    """Replays Apple: the API on api.appstoreconnect.apple.com, uploads on their own host."""

    def __init__(self, stale=(), fail_upload_at=None, complete=True, build_state="VALID"):
        self.requests = []
        self.shots = {f"old{i}": {"name": f"old{i}.png", "state": "COMPLETE"} for i in stale}
        self.order = list(self.shots)
        self.fail_upload_at = fail_upload_at
        self.uploads = 0
        self.complete = complete
        self.build_state = build_state
        self.attached = None

    def answer(self, status, body=None):
        raw = json.dumps(body if body is not None else {}).encode()
        if status >= 400:
            raise urllib.error.HTTPError("u", status, "err", {}, io.BytesIO(raw))
        return Response(raw)

    def shot_row(self, shot_id, with_ops=False):
        shot = self.shots[shot_id]
        attrs = {"fileName": shot["name"], "assetDeliveryState": {"state": shot["state"]}}
        if "checksum" in shot:
            attrs["sourceFileChecksum"] = shot["checksum"]
        if with_ops:
            attrs["uploadOperations"] = [
                {"method": "PUT", "url": UPLOAD_URL, "offset": 0, "length": shot["size"] // 2,
                 "requestHeaders": [{"name": "X-Part", "value": "a"}]},
                {"method": "PUT", "url": UPLOAD_URL, "offset": shot["size"] // 2, "length": shot["size"] - shot["size"] // 2,
                 "requestHeaders": [{"name": "X-Part", "value": "b"}]},
            ]
        return {"id": shot_id, "type": "appScreenshots", "attributes": attrs}

    def __call__(self, req, timeout=None):
        self.requests.append(req)
        url, method = req.full_url, req.get_method()
        if API_HOST not in url:
            self.uploads += 1
            if self.fail_upload_at == self.uploads:
                return self.answer(500)
            return self.answer(200)
        path = url.split(API_HOST, 1)[1].split("?")[0]
        body = json.loads(req.data) if req.data else None
        if path == "/v1/apps/6848185216/appStoreVersions":
            return self.answer(200, {"data": [{"id": "ver1", "attributes": {"versionString": "1.0.0"}}]})
        if path == "/v1/appStoreVersions/ver1/appStoreVersionLocalizations":
            return self.answer(200, {"data": [{"id": "loc1", "attributes": {"locale": "en-US"}}]})
        if path == "/v1/appStoreVersionLocalizations/loc1/appScreenshotSets":
            return self.answer(200, {"data": [{"id": "set1"}]})
        if path == "/v1/appScreenshotSets/set1/appScreenshots":
            return self.answer(200, {"data": [self.shot_row(i) for i in self.order]})
        if path == "/v1/appScreenshotSets/set1/relationships/appScreenshots":
            self.order = [row["id"] for row in body["data"]]
            return self.answer(200)
        if path == "/v1/appScreenshots" and method == "POST":
            attrs = body["data"]["attributes"]
            shot_id = f"new{len(self.shots)}"
            self.shots[shot_id] = {"name": attrs["fileName"], "size": attrs["fileSize"], "state": "AWAITING_UPLOAD"}
            self.order.append(shot_id)
            return self.answer(201, {"data": self.shot_row(shot_id, with_ops=True)})
        if path.startswith("/v1/appScreenshots/"):
            shot_id = path.rsplit("/", 1)[1]
            if method == "PATCH":
                assert "sourceFileChecksum" in body["data"]["attributes"]
                self.shots[shot_id]["checksum"] = body["data"]["attributes"]["sourceFileChecksum"]
                self.shots[shot_id]["state"] = "COMPLETE" if self.complete else "UPLOAD_COMPLETE"
            if method == "DELETE":
                del self.shots[shot_id]
                self.order.remove(shot_id)
                return self.answer(204)
            return self.answer(200, {"data": self.shot_row(shot_id)})
        if path == "/v1/builds":
            return self.answer(200, {
                "data": [{"id": "b1", "attributes": {"version": "7", "processingState": self.build_state},
                          "relationships": {"preReleaseVersion": {"data": {"id": "p1"}}}}],
                "included": [{"id": "p1", "type": "preReleaseVersions", "attributes": {"version": "1.0.0"}}],
            })
        if path == "/v1/appStoreVersions/ver1/relationships/build":
            self.attached = body["data"]["id"]
            return self.answer(204)
        if path == "/v1/appStoreVersions/ver1/build":
            return self.answer(200, {"data": {"id": self.attached, "attributes": {"version": "7"}}} if self.attached else {"data": None})
        raise AssertionError(f"unexpected {method} {path}")


@pytest.fixture
def make_client(tmp_path, monkeypatch):
    def build(fake):
        monkeypatch.setattr(appstore.urllib.request, "urlopen", fake)
        client = appstore.Client(env={"ASC_KEY_ID": "KEY1234567", "ASC_ISSUER_ID": "aaaa"}, mutation_log=tmp_path / "log")
        client._token = (TOKEN, 9e12)
        return client

    return build


def test_upload_replays_operations_without_token_and_orders_before_deleting_stale(tmp_path, make_client, capsys):
    fake = Fake(stale=(1, 2))
    client = make_client(fake)
    folder = tmp_path / "set"
    folder.mkdir()
    approved_dir(folder)
    assert media.upload_set(client, folder, sleep=lambda s: None) == 0
    uploads = [r for r in fake.requests if API_HOST not in r.full_url]
    assert len(uploads) == 12 and all(r.get_header("Authorization") is None for r in uploads)
    assert [r.get_header("X-part") for r in uploads[:2]] == ["a", "b"]
    assert sum(len(r.data) for r in uploads[:2]) == len((folder / "1.png").read_bytes())
    assert [fake.shots[i]["name"] for i in fake.order] == [f"{n}.png" for n in range(1, 7)]
    assert all(fake.shots[i]["state"] == "COMPLETE" for i in fake.order)
    order_at = next(i for i, r in enumerate(fake.requests) if r.full_url.endswith("/relationships/appScreenshots"))
    delete_at = [i for i, r in enumerate(fake.requests) if r.get_method() == "DELETE"]
    assert delete_at and min(delete_at) > order_at
    out = capsys.readouterr()
    assert "SECRETSIG" not in out.out + out.err and TOKEN not in out.out + out.err


@pytest.mark.parametrize("existing_count", [4, 6])
def test_reuses_complete_matching_screenshots(tmp_path, make_client, existing_count):
    folder = tmp_path / "set"
    folder.mkdir()
    approved_dir(folder)
    fake = Fake()
    for i in range(existing_count, 0, -1):
        name = f"{i}.png"
        shot_id = f"existing{i}"
        fake.shots[shot_id] = {"name": name, "state": "COMPLETE", "checksum": hashlib.md5((folder / name).read_bytes()).hexdigest()}
        fake.order.append(shot_id)
    assert media.upload_set(make_client(fake), folder, sleep=lambda s: None) == 0
    assert fake.uploads == 2 * (6 - existing_count)
    assert [fake.shots[i]["name"] for i in fake.order] == [f"{n}.png" for n in range(1, 7)]


@pytest.mark.parametrize("fake", [Fake(stale=(1, 2), fail_upload_at=7), Fake(stale=(1, 2), complete=False)])
def test_failure_leaves_the_old_set(tmp_path, make_client, fake, monkeypatch):
    client = make_client(fake)
    monkeypatch.setattr(media, "POLL_ATTEMPTS", 2)
    folder = tmp_path / "set"
    folder.mkdir()
    approved_dir(folder)
    with pytest.raises(appstore.AscError) as exc:
        media.upload_set(client, folder, sleep=lambda s: None)
    assert "SECRETSIG" not in str(exc.value)
    assert not [r for r in fake.requests if r.get_method() == "DELETE"]
    assert {"old1", "old2"} <= set(fake.shots)


@pytest.mark.parametrize(
    "overrides",
    [{}, {"2.png": png(width=1290)}, {"2.png": png(color=6)}],
    ids=["hash differs", "wrong size", "alpha"],
)
def test_bad_set_is_refused_before_any_request(tmp_path, make_client, overrides):
    fake = Fake()
    folder = tmp_path / "set"
    folder.mkdir()
    approved_dir(folder, **overrides)
    if not overrides:
        (folder / "3.png").write_bytes(png(fill=3) + b"x")
    with pytest.raises(appstore.AscError):
        media.upload_set(make_client(fake), folder, sleep=lambda s: None)
    assert fake.requests == []


def test_attach_matches_release_record_and_reads_back(tmp_path, make_client, monkeypatch):
    record = tmp_path / "release.json"
    record.write_text(json.dumps({"bundleId": "tech.escape.hanzi", "version": "1.0.0", "buildNumber": "7"}))
    monkeypatch.setenv("HANZI_RELEASE_JSON", str(record))
    fake = Fake()
    assert media.attach_build(make_client(fake), sleep=lambda s: None) == 0
    assert fake.attached == "b1"
    query = next(r.full_url for r in fake.requests if "/v1/builds" in r.full_url)
    assert "filter[version]=7" in query and "filter[preReleaseVersion.version]=1.0.0" in query


def test_attach_refuses_a_build_that_is_not_valid(tmp_path, make_client, monkeypatch):
    record = tmp_path / "release.json"
    record.write_text(json.dumps({"version": "1.0.0", "buildNumber": "7"}))
    monkeypatch.setenv("HANZI_RELEASE_JSON", str(record))
    fake = Fake(build_state="FAILED")
    with pytest.raises(appstore.AscError):
        media.attach_build(make_client(fake), sleep=lambda s: None)
    assert fake.attached is None
