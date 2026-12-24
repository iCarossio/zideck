"""scripts/appstore.py: request shapes, pagination, write scope, redaction, check and status."""

import importlib.util
import io
import json
import sys
import urllib.error
from pathlib import Path

import pytest

SCRIPT = Path(__file__).resolve().parents[2] / "scripts" / "appstore.py"
spec = importlib.util.spec_from_file_location("appstore", SCRIPT)
appstore = importlib.util.module_from_spec(spec)
sys.modules["appstore"] = appstore
spec.loader.exec_module(appstore)

TOKEN = "eyJPLANTED.TOKEN.SIGNATURE"
PHONE = "+33 6 12 34 56 78"
VERSION = {"id": "v1", "type": "appStoreVersions", "attributes": {"versionString": "1.0.0", "platform": "IOS", "appVersionState": "READY_FOR_DISTRIBUTION"}}


class Response(io.BytesIO):
    status = 200

    def __enter__(self):
        return self

    def __exit__(self, *exc):
        return False


class Api:
    """Stands in for urllib.request.urlopen: answers by URL path, records every request."""

    def __init__(self, routes):
        self.routes = routes
        self.requests = []

    def __call__(self, req, timeout=None):
        url = req.full_url
        self.requests.append(req)
        path = url.split("api.appstoreconnect.apple.com", 1)[-1]
        key = path.split("?")[0] if path not in self.routes else path
        answer = self.routes.get(key)
        if isinstance(answer, int):
            body = json.dumps({"errors": [{"code": "NOT_FOUND", "detail": PHONE}]}).encode()
            raise urllib.error.HTTPError(url, answer, "err", {}, io.BytesIO(body))
        return Response(json.dumps(answer).encode())


@pytest.fixture
def make_client(tmp_path, monkeypatch):
    def build(routes):
        api = Api(routes)
        monkeypatch.setattr(appstore.urllib.request, "urlopen", api)
        env = {"ASC_KEY_ID": "KEY1234567", "ASC_ISSUER_ID": "aaaa-bbbb", "ASC_REVIEW_PHONE": PHONE}
        client = appstore.Client(env=env, mutation_log=tmp_path / "mutations.log")
        client._token = (TOKEN, 9e12)
        return client, api

    return build


def test_private_variables_come_from_the_private_repository_then_the_local_file(tmp_path, monkeypatch, capsys):
    calls = []

    def answer(code, out):
        def run(command, **_):
            calls.append(command)
            return appstore.subprocess.CompletedProcess(command, code, stdout=out, stderr="")

        return run

    for name in ("ASC_KEY_ID", "ASC_ISSUER_ID", "ASC_REVIEW_PHONE"):
        monkeypatch.delenv(name, raising=False)
    local = tmp_path / "hanzi.env"
    local.write_text("ASC_KEY_ID=LOCALKEY\nASC_ISSUER_ID='local'\n")
    monkeypatch.setattr(appstore, "ENV_FILE", local)

    monkeypatch.setattr(appstore.subprocess, "run", answer(0, f'# comment\nASC_KEY_ID=REPOKEY\nASC_REVIEW_PHONE="{PHONE}"\n'))
    env = appstore.Client().env
    assert (env["ASC_KEY_ID"], env["ASC_REVIEW_PHONE"], env.get("ASC_ISSUER_ID")) == ("REPOKEY", PHONE, None)
    assert calls[0][:3] == ["gh", "api", "repos/iCarossio/zideck-private/contents/release.env"]
    assert capsys.readouterr() == ("", "")
    monkeypatch.setenv("ASC_KEY_ID", "SHELLKEY")
    assert appstore.Client().env["ASC_KEY_ID"] == "SHELLKEY"
    monkeypatch.delenv("ASC_KEY_ID")

    def missing(*_, **__):
        raise FileNotFoundError("gh")

    for unavailable in (answer(1, '{"message": "Not Found"}'), missing):
        monkeypatch.setattr(appstore.subprocess, "run", unavailable)
        env = appstore.Client().env
        assert (env["ASC_KEY_ID"], env["ASC_ISSUER_ID"]) == ("LOCALKEY", "local")
        out, err = capsys.readouterr()
        assert out == "" and "no access to iCarossio/zideck-private" in err and "LOCALKEY" not in err


def test_get_all_follows_next_links_with_bearer_only_to_apple(make_client):
    page2 = "https://api.appstoreconnect.apple.com/v1/territories?cursor=2"
    client, api = make_client(
        {
            "/v1/territories": {"data": [{"id": "AAA"}], "links": {"next": page2}},
            "/v1/territories?cursor=2": {"data": [{"id": "BBB"}]},
        }
    )
    rows, _ = client.get_all("/v1/territories", "territories")
    assert [r["id"] for r in rows] == ["AAA", "BBB"]
    assert api.requests[0].get_header("Authorization") == "Bearer " + TOKEN
    assert "limit=200" in api.requests[0].full_url
    evil = {"data": [], "links": {"next": "https://evil.example/x"}}
    client, _ = make_client({"/v1/territories": evil})
    with pytest.raises(appstore.AscError, match="refused request host"):
        client.get_all("/v1/territories", "territories")


def test_upload_never_sends_the_token(make_client):
    client, api = make_client({})
    api.routes = {"/put": {}}
    client.upload({"url": "https://store.example/put", "method": "PUT", "requestHeaders": [{"name": "X-Part", "value": "1"}]}, b"x")
    req = api.requests[0]
    assert req.get_header("Authorization") is None and req.get_header("X-part") == "1"


@pytest.mark.parametrize(
    "method, path, body, allowed",
    [
        ("PATCH", "/v1/appStoreVersions/v1", {"data": {"type": "appStoreVersions", "id": "v1"}}, True),
        ("PATCH", "/v1/appStoreVersions/other", {"data": {"type": "appStoreVersions", "id": "other"}}, False),
        ("POST", "/v1/appStoreVersions", {"data": {"type": "appStoreVersions", "attributes": {"versionString": "1.0.0", "platform": "IOS"}, "relationships": {"app": {"data": {"id": appstore.APP_ID}}}}}, True),
        ("POST", "/v1/appStoreVersions", {"data": {"type": "appStoreVersions", "attributes": {"versionString": "2.0", "platform": "IOS"}, "relationships": {"app": {"data": {"id": appstore.APP_ID}}}}}, False),
        ("POST", "/v1/appStoreVersions", {"data": {"type": "appStoreVersions", "attributes": {"versionString": "1.0.0", "platform": "IOS"}, "relationships": {"app": {"data": {"id": "999"}}}}}, False),
    ],
)
def test_writes_limited_to_the_app_scope(make_client, method, path, body, allowed):
    client, api = make_client({path: {"data": {"id": "v1"}}})
    client.scope.add("v1")
    if allowed:
        client.request(method, path, "write-test", body)
        assert "write-test" in client.mutation_log.read_text() and "HTTP 200" in client.mutation_log.read_text()
    else:
        with pytest.raises(appstore.AscError, match="write refused"):
            client.request(method, path, "write-test", body)
        assert not api.requests


def test_errors_carry_status_and_code_but_no_secrets(make_client):
    client, _ = make_client({"/v1/apps/x": 404})
    with pytest.raises(appstore.AscError) as err:
        client.get("/v1/apps/x", "probe")
    assert str(err.value) == "probe failed (HTTP 404): NOT_FOUND"
    assert PHONE not in client.redact(f"{PHONE} {TOKEN}") and TOKEN not in client.redact(TOKEN)
    assert client.get_optional("/v1/apps/x", "probe") is None


def listing_routes(**overrides):
    base = f"/v1/apps/{appstore.APP_ID}"
    routes = {
        f"{base}/appStoreVersions": {"data": [VERSION]},
        f"{base}/appInfos": {"data": [{"id": "i1", "attributes": {}}]},
        "/v1/appInfos/i1/appInfoLocalizations": {"data": [{"id": "l1", "attributes": {"locale": "en-US", "name": "Zideck", "subtitle": "old", "privacyPolicyUrl": "https://p"}}]},
        "/v1/appStoreVersions/v1/appStoreVersionLocalizations": {"data": [{"id": "vl1", "attributes": {"locale": "en-US", "description": "d", "keywords": "k", "promotionalText": "t", "supportUrl": "https://s", "marketingUrl": "https://m"}}]},
        base: {"data": {"attributes": {"contentRightsDeclaration": "USES_THIRD_PARTY_CONTENT"}}},
        "/v1/appInfos/i1": {"data": {"relationships": {"primaryCategory": {"data": {"id": "EDUCATION"}}, "secondaryCategory": {"data": {"id": "REFERENCE"}}}}},
        "/v1/appInfos/i1/ageRatingDeclaration": {"data": {"attributes": {"gambling": False}}},
        f"{base}/appPriceSchedule": {"data": {"id": "s1"}},
        "/v1/appPriceSchedules/s1/manualPrices": {"data": [{"relationships": {"appPricePoint": {"data": {"id": "p0"}}}}], "included": [{"type": "appPricePoints", "id": "p0", "attributes": {"customerPrice": "0.0"}}]},
        "/v1/appStoreVersions/v1/appStoreReviewDetail": {"data": {"attributes": {"contactFirstName": "A", "contactLastName": "B", "contactPhone": PHONE, "contactEmail": "a@b.c", "notes": "n"}}},
        "/v1/appStoreVersions/v1/build": {"data": {"attributes": {"version": "180"}}},
        "/v1/territories": {"data": [{"id": "GBR"}, {"id": "JPN"}, {"id": "USA"}, {"id": "CHN"}]},
        f"{base}/appAvailabilityV2": {"data": {"id": "a1"}},
        "/v2/appAvailabilities/a1/territoryAvailabilities": {"data": [
            {"attributes": {"available": True, "contentStatuses": ["CANNOT_SELL", "AVAILABLE_FOR_SALE_UNRELEASED_APP"]}, "relationships": {"territory": {"data": {"id": "USA"}}}},
            {"attributes": {"available": True, "contentStatuses": ["CANNOT_SELL_RESTRICTED_RATING"]}, "relationships": {"territory": {"data": {"id": "JPN"}}}},
            {"attributes": {"available": True, "contentStatuses": ["AVAILABLE"]}, "relationships": {"territory": {"data": {"id": "CHN"}}}},
        ]},
        "/v1/appStoreVersionLocalizations/vl1/appScreenshotSets": {"data": []},
        f"{base}/reviewSubmissions": {"data": [{"id": "r1", "attributes": {"state": "COMPLETE"}}]},
    }
    routes.update(overrides)
    return routes


@pytest.fixture
def docs(tmp_path, monkeypatch):
    en = tmp_path / "en-US"
    en.mkdir()
    texts = {"name": "Zideck", "subtitle": "new", "privacy_url": "https://p", "description": "d", "keywords": "k", "promotional_text": "t", "support_url": "https://s", "marketing_url": "https://m", "copyright": "2026 X", "review_notes": "n"}
    for name, text in texts.items():
        (en / f"{name}.txt").write_text(text + "\n", encoding="utf-8")
    (tmp_path / "app.json").write_text(json.dumps({"primary_category": "EDUCATION", "secondary_category": "REFERENCE", "uses_third_party_content": True, "age_rating": {"gambling": False}, "eu_trader_verified": False}))
    monkeypatch.setattr(appstore, "screenshot_manifest", lambda: [("1.png", 10)])
    monkeypatch.setattr(appstore, "release_build", lambda: "181")
    return tmp_path


def test_check_reports_one_line_per_difference_and_hides_contact(make_client, docs, capsys):
    client, _ = make_client(listing_routes())
    args = appstore.argparse.Namespace(docs=str(docs))
    assert appstore.cmd_check(client, args) == 1
    out = capsys.readouterr().out.splitlines()
    assert out[:-1] == [
        "subtitle: different",
        "copyright: missing",
        "releaseType: different (have None, want AFTER_APPROVAL)",
        "screenshots: missing (APP_IPHONE_67 set)",
        "territories missing: GBR",
        "territories unexpected: CHN",
        "territories restricted: JPN",
        "build: different (attached 180, want 181)",
    ]
    assert "App Privacy: not API-verifiable, see H15 evidence" in out
    assert PHONE not in "\n".join(out) and TOKEN not in "\n".join(out)


def test_status_lists_missing_unexpected_and_restricted_territories(make_client, docs, capsys):
    client, _ = make_client(listing_routes())
    assert appstore.cmd_status(client, appstore.argparse.Namespace(docs=str(docs))) == 1
    out = capsys.readouterr().out
    assert "appVersionState READY_FOR_DISTRIBUTION" in out
    assert "review submission r1: COMPLETE" in out
    assert out.splitlines()[-4:] == ["territories missing: GBR", "territories unexpected: CHN", "territories restricted: JPN", "App Store URL: HTTP 200"]


def test_missing_version(make_client, docs, capsys):
    client, _ = make_client({f"/v1/apps/{appstore.APP_ID}/appStoreVersions": {"data": []}})
    assert appstore.cmd_check(client, appstore.argparse.Namespace(docs=str(docs))) == 1
    assert capsys.readouterr().out == "appStoreVersion 1.0.0 IOS: missing\n"
