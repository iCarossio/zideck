"""scripts/appstore_distribution.py: territory set from a paginated catalog, price, idempotence."""

import importlib.util
import io
import json
import sys
import urllib.error
from pathlib import Path

import pytest

SCRIPTS = Path(__file__).resolve().parents[2] / "scripts"
sys.path.insert(0, str(SCRIPTS))
for name in ("appstore", "appstore_distribution"):
    spec = importlib.util.spec_from_file_location(name, SCRIPTS / f"{name}.py")
    module = importlib.util.module_from_spec(spec)
    sys.modules[name] = module
    spec.loader.exec_module(module)
appstore, dist = sys.modules["appstore"], sys.modules["appstore_distribution"]

TOKEN = "eyJPLANTED.TOKEN.SIGNATURE"
CATALOG = ["USA", "CHN", "FRA", "DEU", "JPN", "BRA"]
EU = {"FRA", "DEU"}


class Response(io.BytesIO):
    status = 200

    def __enter__(self):
        return self

    def __exit__(self, *exc):
        return False


class Fake:
    """Stateful App Store Connect: territories on two pages, price schedule, availability."""

    def __init__(self, available=(), free=False, app_attributes=None):
        self.requests = []
        self.available = set(available)
        self.availability = bool(available)
        self.free = free
        self.app_attributes = app_attributes or {}

    def writes(self):
        return [(r.get_method(), r.full_url.split("apple.com")[1]) for r in self.requests if r.get_method() != "GET"]

    def __call__(self, req, timeout=None):
        path = req.full_url.split("apple.com", 1)[1]
        route = path.split("?")[0]
        body = json.loads(req.data) if req.data else None
        self.requests.append(req)
        method = req.get_method()
        if method == "POST" and route == "/v1/appPriceSchedules":
            self.free = body["included"][0]["relationships"]["appPricePoint"]["data"]["id"] == "pp-free"
            return self.ok({"data": {"type": "appPriceSchedules", "id": "sched"}})
        if method == "POST" and route == "/v2/appAvailabilities":
            assert body["data"]["attributes"] == {"availableInNewTerritories": True}
            assert {i["relationships"]["territory"]["data"]["id"] for i in body["included"]} == set(CATALOG)
            self.available = {
                i["relationships"]["territory"]["data"]["id"] for i in body["included"] if i["attributes"]["available"]
            }
            self.availability = True
            return self.ok({"data": {"type": "appAvailabilities", "id": "avail"}})
        if method == "PATCH":
            self.app_attributes.update(body["data"]["attributes"])
            return self.ok({"data": {"type": "apps", "id": appstore.APP_ID}})
        if route == "/v1/territories":
            if "cursor=2" in path:
                return self.ok({"data": [{"type": "territories", "id": t} for t in CATALOG[3:]]})
            nxt = f"{appstore.API}/v1/territories?limit=200&cursor=2"
            return self.ok({"data": [{"type": "territories", "id": t} for t in CATALOG[:3]], "links": {"next": nxt}})
        if route.endswith("/appPricePoints"):
            rows = [("pp-paid", "0.99"), ("pp-free", "0.0")]
            return self.ok({"data": [{"type": "appPricePoints", "id": i, "attributes": {"customerPrice": p}} for i, p in rows]})
        if route.endswith("/appPriceSchedule"):
            return self.ok({"data": {"type": "appPriceSchedules", "id": "sched"}}) if self.free else self.missing()
        if route.endswith("/manualPrices"):
            point = {"type": "appPricePoints", "id": "pp", "attributes": {"customerPrice": "0.0"}}
            return self.ok({"data": [{"type": "appPrices", "id": "p", "relationships": {"appPricePoint": {"data": {"id": "pp"}}}}], "included": [point]})
        if route.endswith("/appAvailabilityV2"):
            if not self.availability:
                return self.missing()
            return self.ok({"data": {"type": "appAvailabilities", "id": "avail", "attributes": {"availableInNewTerritories": True}}})
        if route.endswith("/territoryAvailabilities"):
            rows = [
                {"type": "territoryAvailabilities", "id": f"ta-{t}", "attributes": {"available": t in self.available},
                 "relationships": {"territory": {"data": {"type": "territories", "id": t}}}}
                for t in CATALOG
            ]
            return self.ok({"data": rows})
        if route == f"/v1/apps/{appstore.APP_ID}":
            return self.ok({"data": {"type": "apps", "id": appstore.APP_ID, "attributes": self.app_attributes}})
        raise AssertionError(f"unexpected request {method} {path}")

    def ok(self, payload):
        return Response(json.dumps(payload).encode())

    def missing(self):
        raise urllib.error.HTTPError("u", 404, "err", {}, io.BytesIO(b"{}"))


@pytest.fixture
def run(tmp_path, monkeypatch):
    def go(fake, app_json):
        monkeypatch.setattr(appstore.urllib.request, "urlopen", fake)
        client = appstore.Client(env={"ASC_KEY_ID": "KEY1234567", "ASC_ISSUER_ID": "aaaa-bbbb"}, mutation_log=tmp_path / "m.log")
        client._token = (TOKEN, 9e12)
        return client, dist.push_distribution(client, app_json)

    return go


@pytest.mark.parametrize(
    "app_json, expected",
    [
        ({"excluded_territories": ["CHN"], "eu_trader_verified": True}, {"USA", "FRA", "DEU", "JPN", "BRA"}),
        ({"excluded_territories": ["CHN"], "eu_trader_verified": False}, {"USA", "JPN", "BRA"}),
    ],
)
def test_push_sets_exact_territories_from_paginated_catalog(run, monkeypatch, app_json, expected):
    monkeypatch.setattr(appstore, "EU_TERRITORIES", frozenset(EU))
    fake = Fake(available=["CHN", "JPN"], free=False)
    _, written = run(fake, app_json)
    assert written == ["price", "availability"]
    assert fake.available == expected and fake.free


def test_second_push_writes_nothing(run, monkeypatch):
    monkeypatch.setattr(appstore, "EU_TERRITORIES", frozenset(EU))
    app_json = {"excluded_territories": ["CHN"], "eu_trader_verified": True}
    fake = Fake()
    run(fake, app_json)
    first = len(fake.writes())
    _, written = run(fake, app_json)
    assert first == 2 and written == [] and len(fake.writes()) == first


def test_device_availability_switches_off_or_reports_not_exposed(run):
    fake = Fake(app_attributes={"availableOnVisionPro": True, "name": "x"})
    client, _ = run(fake, {"excluded_territories": ["CHN"], "eu_trader_verified": True})
    assert dist.device_availability(client) == (["availableOnVisionPro"], ["availableOnVisionPro"])
    assert fake.app_attributes["availableOnVisionPro"] is False
    assert dist.device_availability(client) == ([], ["availableOnVisionPro"])
    fake.app_attributes.clear()
    assert dist.device_availability(client) == ([], [])
