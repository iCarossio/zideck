"""scripts/appstore.py `push`: listing text, declarations and review details.

Reconciles App Store Connect with docs/appstore for app 6848185216, appStoreVersion 1.0.0 IOS:
the version (created when missing, releaseType AFTER_APPROVAL, copyright), the en-US version
and app info localizations, categories, age rating declaration, content rights and the App
Review details. Only values that differ are written, so a second push writes nothing. After
the writes every value is read back and compared; a difference fails the push.

Output carries item names, resource IDs and counts only. Request bodies, tokens and the
ASC_REVIEW_* values are never printed.
"""

from __future__ import annotations

import argparse
from pathlib import Path

import appstore
from appstore import APP_ID, PLATFORM, TEXT_FIELDS, VERSION_STRING, AscError

LOCALE = "en-US"
RELEASE_TYPE = "AFTER_APPROVAL"
REVIEW_CONTACT = {
    "contactFirstName": "ASC_REVIEW_FIRST_NAME",
    "contactLastName": "ASC_REVIEW_LAST_NAME",
    "contactPhone": "ASC_REVIEW_PHONE",
    "contactEmail": "ASC_REVIEW_EMAIL",
}


class Plan:
    """Every desired value, loaded and validated before the first request."""

    def __init__(self, client: appstore.Client, docs: Path):
        en = docs / LOCALE
        app_json = appstore.load_app_json(docs)
        if not app_json:
            raise AscError("docs/appstore/app.json missing or unreadable")
        text: dict[str, dict[str, str]] = {"appInfoLocalization": {}, "versionLocalization": {}}
        for field, (kind, attribute) in TEXT_FIELDS.items():
            value = appstore.read_text(en, field)
            if not value:
                raise AscError(f"docs/appstore/{LOCALE}/{field}.txt missing or empty")
            text[kind][attribute] = value
        copyright_ = appstore.read_text(en, "copyright")
        notes = appstore.read_text(en, "review_notes")
        if not copyright_ or not notes:
            raise AscError(f"docs/appstore/{LOCALE}/copyright.txt and review_notes.txt are required")
        missing = [name for name in REVIEW_CONTACT.values() if not client.env.get(name)]
        if missing:
            raise AscError("review contact env missing: " + ", ".join(missing))
        categories = appstore.declared_categories(app_json)
        rights = appstore.declared_rights(app_json)
        age = app_json.get("age_rating")
        if not (all(categories.values()) and rights and age):
            raise AscError(
                "docs/appstore/app.json needs primary_category, secondary_category, uses_third_party_content and age_rating"
            )
        if app_json.get("release_type", RELEASE_TYPE) != RELEASE_TYPE:
            raise AscError(f"docs/appstore/app.json release_type must be {RELEASE_TYPE}")
        self.info_loc = text["appInfoLocalization"]
        self.version_loc = text["versionLocalization"]
        self.version = {"releaseType": RELEASE_TYPE, "copyright": copyright_}
        self.categories = categories
        self.rights = rights
        self.age_rating = age
        self.review = {key: client.env[name] for key, name in REVIEW_CONTACT.items()}
        self.review.update({"demoAccountRequired": False, "notes": notes})


def same(key: str, have: dict, want: object) -> bool:
    if key == "copyright":
        return appstore.strip_symbol(str(have.get(key) or "")) == appstore.strip_symbol(str(want))
    return have.get(key) == want


def differing(have: dict, want: dict) -> dict:
    return {key: value for key, value in want.items() if not same(key, have, value)}


class Sync:
    """One reconcile pass. With write=False it only reports what differs (the read-back)."""

    def __init__(self, client: appstore.Client, plan: Plan, write: bool):
        self.client, self.plan, self.write = client, plan, write
        self.changed: list[str] = []

    def upsert(self, name: str, kind: str, existing: dict | None, want: dict, parent: tuple[str, str, str]) -> dict:
        """PATCH the attributes that differ, or POST the resource under `parent` (relationship, type, id)."""
        if existing is None:
            self.changed.append(name)
            if not self.write:
                return {"id": "", "attributes": {}}
            relation, parent_type, parent_id = parent
            body = {
                "data": {
                    "type": kind,
                    "attributes": want,
                    "relationships": {relation: {"data": {"type": parent_type, "id": parent_id}}},
                }
            }
            row = self.client.post(f"/v1/{kind}", f"create-{name}", body)["data"]
            # A POST path carries no scope ID, so the new resource is adopted by hand.
            self.client.scope.add(str(row["id"]))
            return row
        diff = differing(existing["attributes"], want)
        if diff:
            self.changed.append(name)
            if self.write:
                body = {"data": {"type": kind, "id": existing["id"], "attributes": diff}}
                self.client.patch(f"/v1/{kind}/{existing['id']}", f"update-{name}", body)
        return existing

    def en_us(self, rows: list[dict]) -> dict | None:
        return next((r for r in rows if r["attributes"].get("locale") == LOCALE), None)

    def run(self) -> list[str]:
        client, plan = self.client, self.plan
        version = client.find_version()
        if version is None:
            rows, _ = client.get_all(
                f"/v1/apps/{APP_ID}/appStoreVersions", "editable-versions", **{"filter[platform]": PLATFORM}
            )
            editable = [r for r in rows if (r.get("attributes") or {}).get("platform") == PLATFORM
                        and r["attributes"].get("appVersionState") == "PREPARE_FOR_SUBMISSION"]
            if len(editable) > 1:
                raise AscError("multiple editable iOS versions; cannot choose one")
            version = editable[0] if editable else None
        if version is None:
            version = self.create_version()
        else:
            version = self.upsert(
                "appStoreVersion", "appStoreVersions", version, {"versionString": VERSION_STRING, **plan.version}, ("app", "apps", APP_ID)
            )
        if not version["id"]:
            return self.changed
        self.listing(version)
        self.review_detail(version)
        return self.changed

    def create_version(self) -> dict:
        self.changed.append("appStoreVersion")
        if not self.write:
            return {"id": "", "attributes": {}}
        attrs = {"versionString": VERSION_STRING, "platform": PLATFORM, **self.plan.version}
        body = {"data": {"type": "appStoreVersions", "attributes": attrs, "relationships": {
            "app": {"data": {"type": "apps", "id": APP_ID}}}}}
        row = self.client.post("/v1/appStoreVersions", "create-appStoreVersion", body)["data"]
        self.client.scope.add(str(row["id"]))
        return row

    def listing(self, version: dict) -> None:
        client, plan = self.client, self.plan
        rows, _ = client.get_all(
            f"/v1/appStoreVersions/{version['id']}/appStoreVersionLocalizations", "version-localizations"
        )
        self.upsert(
            "versionLocalization",
            "appStoreVersionLocalizations",
            self.en_us(rows),
            {"locale": LOCALE, **plan.version_loc},
            ("appStoreVersion", "appStoreVersions", version["id"]),
        )
        infos, _ = client.get_all(f"/v1/apps/{APP_ID}/appInfos", "app-infos")
        if not infos:
            raise AscError("appInfo missing for the app")
        info = appstore.pick_app_info(infos)
        rows, _ = client.get_all(f"/v1/appInfos/{info['id']}/appInfoLocalizations", "app-info-localizations")
        self.upsert(
            "appInfoLocalization",
            "appInfoLocalizations",
            self.en_us(rows),
            {"locale": LOCALE, **plan.info_loc},
            ("appInfo", "appInfos", info["id"]),
        )
        self.categories(info)
        self.age_rating(info)
        self.content_rights()

    def categories(self, info: dict) -> None:
        detail = self.client.get(
            f"/v1/appInfos/{info['id']}", "app-info-categories", include="primaryCategory,secondaryCategory"
        )["data"]["relationships"]
        have = {name: ((detail.get(name) or {}).get("data") or {}).get("id") for name in self.plan.categories}
        diff = {name: cid for name, cid in self.plan.categories.items() if have[name] != cid}
        if not diff:
            return
        self.changed.append("categories")
        if self.write:
            relationships = {name: {"data": {"type": "appCategories", "id": cid}} for name, cid in diff.items()}
            body = {"data": {"type": "appInfos", "id": info["id"], "relationships": relationships}}
            self.client.patch(f"/v1/appInfos/{info['id']}", "update-categories", body)

    def age_rating(self, info: dict) -> None:
        row = self.client.get(f"/v1/appInfos/{info['id']}/ageRatingDeclaration", "age-rating")["data"]
        diff = differing(row["attributes"], self.plan.age_rating)
        if diff:
            self.changed.append("ageRatingDeclaration")
            if self.write:
                body = {"data": {"type": "ageRatingDeclarations", "id": row["id"], "attributes": diff}}
                self.client.patch(f"/v1/ageRatingDeclarations/{row['id']}", "update-age-rating", body)

    def content_rights(self) -> None:
        attrs = self.client.get(f"/v1/apps/{APP_ID}", "app")["data"]["attributes"]
        want = {"contentRightsDeclaration": self.plan.rights}
        if differing(attrs, want):
            self.changed.append("contentRights")
            if self.write:
                body = {"data": {"type": "apps", "id": APP_ID, "attributes": want}}
                self.client.patch(f"/v1/apps/{APP_ID}", "update-content-rights", body)

    def review_detail(self, version: dict) -> None:
        response = self.client.get_optional(
            f"/v1/appStoreVersions/{version['id']}/appStoreReviewDetail", "review-detail"
        )
        self.upsert(
            "reviewDetail",
            "appStoreReviewDetails",
            (response or {}).get("data"),
            self.plan.review,
            ("appStoreVersion", "appStoreVersions", version["id"]),
        )


def cmd_push(client: appstore.Client, args: argparse.Namespace) -> int:
    plan = Plan(client, Path(args.docs))
    written = Sync(client, plan, write=True).run()
    for name in written:
        print(f"wrote {name}")
    leftover = Sync(client, plan, write=False).run()
    if leftover:
        raise AscError("read-back differs: " + ", ".join(leftover))
    print(f"push: {len(written)} item(s) written, read-back matches")
    return 0


def register(subparsers: argparse._SubParsersAction, client: appstore.Client) -> None:
    subparsers.add_parser(
        "push", help="write the listing text, declarations and review details (writes)"
    ).set_defaults(run=cmd_push)
