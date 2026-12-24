"""scripts/appstore.py `push-distribution`: free price and territory availability.

Sets the app price schedule to Free (base territory USA, the free price point) and the
availability to exactly the territory set the docs/appstore/app.json policy expects
(every territory except the excluded ones, and except the EU storefronts unless
eu_trader_verified), with availableInNewTerritories true. Each part is written only when
the remote value differs, so a second run writes nothing. After the writes the remote
territory set is read back and compared with the expected set; a difference fails the run.

It also reports whether App Store Connect exposes iPhone-app availability on Apple silicon
Mac and Vision Pro. Output carries operation names, resource IDs and counts only.
"""

from __future__ import annotations

import argparse
import re
from pathlib import Path

import appstore
from appstore import APP_ID, AscError

BASE_TERRITORY = "USA"
# Attribute names of the app resource that would control Mac or Vision Pro availability.
DEVICE_ATTRIBUTE = re.compile(r"mac|vision", re.IGNORECASE)


# --- price ---


def free_price_point(client: appstore.Client) -> str:
    """ID of the zero-price point of the base territory."""
    rows, _ = client.get_all(
        f"/v1/apps/{APP_ID}/appPricePoints", "price-points", **{"filter[territory]": BASE_TERRITORY}
    )
    for row in rows:
        price = (row.get("attributes") or {}).get("customerPrice")
        if price is not None and float(price) == 0:
            return row["id"]
    raise AscError(f"no free price point in {BASE_TERRITORY}")


def set_free_price(client: appstore.Client) -> bool:
    """Make the app Free. Returns True when a write was needed."""
    differences: list[str] = []
    appstore.check_price(client, differences)
    if not differences:
        return False
    point = free_price_point(client)
    body = {
        "data": {
            "type": "appPriceSchedules",
            "relationships": {
                "app": {"data": {"type": "apps", "id": APP_ID}},
                "baseTerritory": {"data": {"type": "territories", "id": BASE_TERRITORY}},
                "manualPrices": {"data": [{"type": "appPrices", "id": "${price1}"}]},
            },
        },
        "included": [
            {
                "type": "appPrices",
                "id": "${price1}",
                "attributes": {"startDate": None},
                "relationships": {"appPricePoint": {"data": {"type": "appPricePoints", "id": point}}},
            }
        ],
    }
    client.scope.add(BASE_TERRITORY)
    client.post("/v1/appPriceSchedules", "set-free-price", body)
    return True


# --- availability ---


def active_territories(client: appstore.Client) -> set[str]:
    rows, _ = client.get_all("/v1/territories", "territories")
    return {row["id"] for row in rows}


def remote_availability(client: appstore.Client) -> tuple[bool | None, set[str]]:
    """(availableInNewTerritories, territories marked available). (None, empty) before any write."""
    availability = client.get_optional(f"/v1/apps/{APP_ID}/appAvailabilityV2", "app-availability")
    if not availability:
        return None, set()
    data = availability["data"]
    rows, _ = client.get_all(
        f"/v2/appAvailabilities/{data['id']}/territoryAvailabilities", "territory-availabilities", include="territory"
    )
    available = set()
    for row in rows:
        territory = ((row.get("relationships") or {}).get("territory") or {}).get("data") or {}
        if territory.get("id") and (row.get("attributes") or {}).get("available"):
            available.add(territory["id"])
    return (data.get("attributes") or {}).get("availableInNewTerritories"), available


def set_availability(client: appstore.Client, expected: set[str], catalog: set[str]) -> bool:
    """Make the available territories exactly `expected`. Returns True when a write was needed.

    Apple requires every territory of the catalog in the request, so the ones outside
    `expected` go in as not available.
    """
    in_new, available = remote_availability(client)
    if in_new is True and available == expected:
        return False
    ordered = sorted(catalog | expected)
    body = {
        "data": {
            "type": "appAvailabilities",
            "attributes": {"availableInNewTerritories": True},
            "relationships": {
                "app": {"data": {"type": "apps", "id": APP_ID}},
                "territoryAvailabilities": {
                    "data": [{"type": "territoryAvailabilities", "id": f"${{t{i}}}"} for i in range(len(ordered))]
                },
            },
        },
        "included": [
            {
                "type": "territoryAvailabilities",
                "id": f"${{t{i}}}",
                "attributes": {"available": territory in expected},
                "relationships": {"territory": {"data": {"type": "territories", "id": territory}}},
            }
            for i, territory in enumerate(ordered)
        ],
    }
    client.post("/v2/appAvailabilities", "set-availability", body)
    return True


# --- Apple silicon Mac and Vision Pro ---


def device_availability(client: appstore.Client) -> tuple[list[str], list[str]]:
    """Switch off every Mac or Vision Pro availability attribute the app resource exposes.

    Returns (attributes written, attributes found). Nothing found means the API does not
    expose the setting.
    """
    attributes = client.get(f"/v1/apps/{APP_ID}", "app")["data"].get("attributes") or {}
    found = sorted(name for name in attributes if DEVICE_ATTRIBUTE.search(name))
    on = [name for name in found if attributes[name] is True]
    if on:
        body = {"data": {"type": "apps", "id": APP_ID, "attributes": {name: False for name in on}}}
        client.patch(f"/v1/apps/{APP_ID}", "set-device-availability", body)
    return on, found


# --- push ---


def push_distribution(client: appstore.Client, app_json: dict) -> list[str]:
    """Write price and availability, read back, compare. Returns the operations written."""
    written = []
    if set_free_price(client):
        written.append("price")
    catalog = active_territories(client)
    expected = appstore.expected_territories(app_json, catalog)
    if not expected:
        raise AscError("distribution: the policy leaves no territory")
    if set_availability(client, expected, catalog):
        written.append("availability")
    problems: list[str] = []
    appstore.check_price(client, problems)
    in_new, available = remote_availability(client)
    if in_new is not True:
        problems.append("availableInNewTerritories is not true")
    for label, ids in (("missing", expected - available), ("unexpected", available - expected)):
        if ids:
            problems.append(f"territories {label}: {' '.join(sorted(ids))}")
    if problems:
        raise AscError("distribution: read-back differs: " + "; ".join(problems))
    return written


def cmd_push_distribution(client: appstore.Client, args: argparse.Namespace) -> int:
    app_json = appstore.load_app_json(Path(args.docs))
    if not app_json:
        raise AscError("distribution: docs/appstore/app.json missing or unreadable")
    written = push_distribution(client, app_json)
    _, available = remote_availability(client)
    print(f"push-distribution: {len(written)} item(s) written, price Free, {len(available)} territories, read-back matches")
    switched, found = device_availability(client)
    if switched:
        print(f"Apple silicon Mac and Vision Pro: switched off {' '.join(switched)}")
    elif found:
        print(f"Apple silicon Mac and Vision Pro: already off ({' '.join(found)})")
    else:
        print(
            "Apple silicon Mac and Vision Pro: the API does not expose it; "
            "the coordinator must verify it is off in the App Store Connect web UI"
        )
    return 0


def register(subparsers: argparse._SubParsersAction, client: appstore.Client) -> None:
    # Named push-distribution: `push` belongs to the listing module and argparse refuses a second one.
    subparsers.add_parser(
        "push-distribution", help="set the Free price and the territory availability (writes)"
    ).set_defaults(run=cmd_push_distribution)
