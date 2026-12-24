"""Validation tests for App Store listing metadata under docs/appstore/."""

from __future__ import annotations

import importlib.util
import json
import re
import shutil
import sqlite3
import sys
from collections.abc import Callable
from contextlib import closing
from pathlib import Path

import pytest

from hanzi_tools import config, store_shots

APPSTORE_DIR = config.ROOT / "docs" / "appstore"
APPSTORE_CLIENT = config.ROOT / "scripts" / "appstore.py"
LOCALE = "en-US"

EXPECTED_NAME = "Zideck - Chinese Flashcards"
EXPECTED_COPYRIGHT = "2026 Antoine Carossio @ Escape"
EXPECTED_URLS = {
    "support_url.txt": "https://icarossio.github.io/zideck/support/",
    "privacy_url.txt": "https://icarossio.github.io/zideck/privacy/",
    "marketing_url.txt": "https://github.com/iCarossio/zideck",
}

CHAR_LIMITS = {
    "name.txt": 30,
    "subtitle.txt": 30,
    "description.txt": 4000,
    "promotional_text.txt": 170,
    "release_notes.txt": 4000,
    "review_notes.txt": 4000,
}
KEYWORDS_MAX_BYTES = 100

FIVE_CLAIMS = (
    "free forever",
    "no ads",
    "no tracking",
    "no account",
    "no in-app purchases",
)

FORBIDDEN_PRICE_WORD_RE = re.compile(r"\b(free|ads|price|sale|discount)\b", re.IGNORECASE)
WORD_TOKEN_RE = re.compile(r"[a-z0-9]+", re.IGNORECASE)

EXPECTED_APP_JSON_KEYS = {
    "app_id",
    "bundle_id",
    "primary_locale",
    "release_type",
    "primary_category",
    "secondary_category",
    "uses_third_party_content",
    "price",
    "territory_policy",
    "excluded_territories",
    "eu_trader_verified",
    "exclude_eu_when_unverified",
    "age_rating",
}

FREQUENCY_ENUM = {"NONE", "INFREQUENT_OR_MILD", "FREQUENT_OR_INTENSE"}
AGE_RATING_FREQUENCY_FIELDS = {
    "alcoholTobaccoOrDrugUseOrReferences",
    "contests",
    "gamblingSimulated",
    "gunsOrOtherWeapons",
    "horrorOrFearThemes",
    "matureOrSuggestiveThemes",
    "medicalOrTreatmentInformation",
    "profanityOrCrudeHumor",
    "sexualContentGraphicAndNudity",
    "sexualContentOrNudity",
    "violenceCartoonOrFantasy",
    "violenceRealistic",
    "violenceRealisticProlongedGraphicOrSadistic",
}
AGE_RATING_BOOL_FIELDS = {
    "advertising",
    "ageAssurance",
    "datingAndRelationships",
    "gambling",
    "healthOrWellnessTopics",
    "lootBox",
    "messagingAndChat",
    "parentalControls",
    "sharedLocation",
    "socialMedia",
    "socialMediaAgeRestricted",
    "unrestrictedWebAccess",
    "userGeneratedContent",
}
AGE_RATING_NON_NONE_FIELDS = {
    "alcoholTobaccoOrDrugUseOrReferences",
    "gunsOrOtherWeapons",
    "horrorOrFearThemes",
    "matureOrSuggestiveThemes",
    "profanityOrCrudeHumor",
    "sexualContentOrNudity",
    "violenceRealistic",
}
AGE_RATING_TRUE_BOOL_FIELDS = {
    "healthOrWellnessTopics",
}
AGE_RATING_OVERRIDES_V2 = {"NONE", "NINE_PLUS", "THIRTEEN_PLUS", "SIXTEEN_PLUS", "EIGHTEEN_PLUS", "UNRATED"}
KOREA_OVERRIDES = {"NONE", "ALL", "TWELVE_PLUS", "FIFTEEN_PLUS", "NINETEEN_PLUS"}
KIDS_AGE_BANDS = {"FIVE_AND_UNDER", "SIX_TO_EIGHT", "NINE_TO_ELEVEN"}
REQUIRED_AGE_RATING_FIELDS = (
    AGE_RATING_FREQUENCY_FIELDS
    | AGE_RATING_BOOL_FIELDS
    | {"ageRatingOverrideV2", "koreaAgeRatingOverride"}
)
OPTIONAL_AGE_RATING_FIELDS = {"kidsAgeBand"}


def _content_counts(content_db: Path) -> tuple[int, int, int, int]:
    with closing(sqlite3.connect(f"{content_db.as_uri()}?mode=ro", uri=True)) as conn:
        chars = conn.execute("SELECT COUNT(*) FROM character").fetchone()[0]
        words = conn.execute("SELECT COUNT(*) FROM word").fetchone()[0]
        word_cards = conn.execute("SELECT COUNT(*) FROM word WHERE is_card = 1").fetchone()[0]
        translated = conn.execute(
            "SELECT COUNT(*) FROM word WHERE is_card = 1 AND has_translations = 1"
        ).fetchone()[0]
    return chars, words, word_cards, translated


def _read_utf8(path: Path, errors: list[str]) -> str | None:
    if not path.is_file():
        errors.append(f"missing file: {path.name}")
        return None
    try:
        return path.read_text(encoding="utf-8")
    except UnicodeDecodeError as exc:
        errors.append(f"invalid UTF-8 in {path.name}: {exc}")
        return None


def validate_appstore_metadata(appstore_dir: Path, content_db: Path = config.CONTENT_DB) -> list[str]:
    """Validate all App Store metadata files under appstore_dir and return violation messages."""
    errors: list[str] = []
    locale_dir = appstore_dir / LOCALE

    texts: dict[str, str] = {}
    required_files = [
        *CHAR_LIMITS.keys(),
        "keywords.txt",
        *EXPECTED_URLS.keys(),
        "copyright.txt",
    ]
    for filename in required_files:
        raw = _read_utf8(locale_dir / filename, errors)
        if raw is not None:
            # Match scripts/appstore.py:read_text() exactly (strip trailing newlines only).
            value = raw.rstrip("\n")
            texts[filename] = value
            if value != value.strip():
                errors.append(f"{filename} has leading or trailing whitespace")

    # Character limits and non-empty requirements (release_notes.txt may be empty on 1.0.0).
    for filename, limit in CHAR_LIMITS.items():
        if filename not in texts:
            continue
        value = texts[filename]
        if filename != "release_notes.txt" and not value:
            errors.append(f"{filename} must not be empty")
        if len(value) > limit:
            errors.append(f"{filename} exceeds {limit} characters ({len(value)})")

    if "name.txt" in texts and texts["name.txt"] != EXPECTED_NAME:
        errors.append(f"name.txt must equal {EXPECTED_NAME!r}, got {texts['name.txt']!r}")

    # Keywords: byte limit, comma formatting, no overlap with name words.
    if "keywords.txt" in texts:
        kw = texts["keywords.txt"]
        kw_bytes = len(kw.encode("utf-8"))
        if not kw:
            errors.append("keywords.txt must not be empty")
        if kw_bytes > KEYWORDS_MAX_BYTES:
            errors.append(f"keywords.txt exceeds {KEYWORDS_MAX_BYTES} bytes ({kw_bytes})")
        if ", " in kw or " ," in kw:
            errors.append("keywords.txt must not have spaces around commas")
        tokens = kw.split(",") if kw else []
        if any(not token.strip() for token in tokens):
            errors.append("keywords.txt contains an empty keyword")
        name_words = {w.lower() for w in WORD_TOKEN_RE.findall(texts.get("name.txt", ""))}
        kw_words = {w.lower() for w in WORD_TOKEN_RE.findall(kw)}
        overlap = sorted(name_words & kw_words)
        if overlap:
            errors.append(f"keywords.txt repeats words from name.txt: {', '.join(overlap)}")

    # Five claims in both description.txt and promotional_text.txt.
    for filename in ("description.txt", "promotional_text.txt"):
        if filename not in texts:
            continue
        lower = texts[filename].lower()
        for claim in FIVE_CLAIMS:
            if claim not in lower:
                errors.append(f"{filename} missing required claim: {claim!r}")

    # Description accuracy: live content.sqlite counts, no FSRS due-date credit, MIT + GitHub link.
    if "description.txt" in texts:
        desc = texts["description.txt"]
        chars, words, word_cards, translated = _content_counts(content_db)
        for label, count in (
            ("characters", chars),
            ("ranked words", words),
            ("word cards", word_cards),
            ("translated word cards", translated),
        ):
            formatted = f"{count:,}"
            if formatted not in desc:
                errors.append(f"description.txt missing live {label} count {formatted}")
        if re.search(r"\bFSRS\b", desc, re.IGNORECASE):
            errors.append("description.txt must not credit FSRS with scheduling due dates")
        if "MIT" not in desc or EXPECTED_URLS["marketing_url.txt"] not in desc:
            errors.append("description.txt must state MIT open source with GitHub link")

    # Guideline 2.3.7: no price/ad words in name, subtitle, keywords, or screenshots/captions.txt.
    price_checked: list[tuple[str, str]] = [
        (name, texts[name]) for name in ("name.txt", "subtitle.txt", "keywords.txt") if name in texts
    ]
    captions_path = appstore_dir / "screenshots" / "captions.txt"
    if captions_path.is_file():
        captions_raw = _read_utf8(captions_path, errors)
        if captions_raw is not None:
            try:
                captions = store_shots.load_captions(captions_path)
            except ValueError as exc:
                errors.append(f"screenshots/captions.txt invalid format: {exc}")
            else:
                for caption_text in captions.values():
                    price_checked.append(("screenshots/captions.txt", caption_text))
    for label, content in price_checked:
        match = FORBIDDEN_PRICE_WORD_RE.search(content)
        if match:
            errors.append(f"{label} contains forbidden price/ad word: {match.group(0)!r}")

    # Fixed URLs.
    for filename, expected_url in EXPECTED_URLS.items():
        if filename in texts and texts[filename] != expected_url:
            errors.append(f"{filename} must equal {expected_url!r}, got {texts[filename]!r}")

    # Copyright without symbol.
    if "copyright.txt" in texts:
        cpr = texts["copyright.txt"]
        if "©" in cpr:
            errors.append("copyright.txt must not contain the © symbol")
        if cpr != EXPECTED_COPYRIGHT:
            errors.append(f"copyright.txt must equal {EXPECTED_COPYRIGHT!r}, got {cpr!r}")

    # Review notes essentials.
    if "review_notes.txt" in texts:
        notes_lower = texts["review_notes.txt"].lower()
        for required_phrase in (
            "offline",
            "no account",
            "import voice pack",
            "folder",
            "again",
            "hard",
            "good",
            "easy",
        ):
            if required_phrase not in notes_lower:
                errors.append(f"review_notes.txt missing required detail: {required_phrase!r}")

    # Age rating evidence document.
    age_rating_md = _read_utf8(appstore_dir / "age-rating.md", errors)
    if age_rating_md is not None and not age_rating_md.strip():
        errors.append("age-rating.md must not be empty")

    # app.json schema (top-level keys matching scripts/appstore.py).
    app_json_raw = _read_utf8(appstore_dir / "app.json", errors)
    if app_json_raw is not None:
        try:
            app_cfg = json.loads(app_json_raw)
        except json.JSONDecodeError as exc:
            errors.append(f"app.json is not valid JSON: {exc}")
        else:
            _validate_app_json(app_cfg, errors)

    return errors


def _validate_app_json(app_cfg: object, errors: list[str]) -> None:
    if not isinstance(app_cfg, dict):
        errors.append("app.json root must be an object")
        return

    missing_top = sorted(EXPECTED_APP_JSON_KEYS - set(app_cfg.keys()))
    extra_top = sorted(set(app_cfg.keys()) - EXPECTED_APP_JSON_KEYS)
    if missing_top:
        errors.append(f"app.json missing keys: {', '.join(missing_top)}")
    if extra_top:
        errors.append(f"app.json unexpected keys (use rules only): {', '.join(extra_top)}")

    if app_cfg.get("app_id") != "6848185216":
        errors.append("app.json app_id must be '6848185216'")
    if app_cfg.get("bundle_id") != "tech.escape.hanzi":
        errors.append("app.json bundle_id must be 'tech.escape.hanzi'")
    if app_cfg.get("primary_locale") != LOCALE:
        errors.append(f"app.json primary_locale must be {LOCALE!r}")
    if app_cfg.get("release_type") != "AFTER_APPROVAL":
        errors.append("app.json release_type must be 'AFTER_APPROVAL'")
    if app_cfg.get("primary_category") != "EDUCATION":
        errors.append("app.json primary_category must be 'EDUCATION'")
    if app_cfg.get("secondary_category") != "REFERENCE":
        errors.append("app.json secondary_category must be 'REFERENCE'")
    if app_cfg.get("uses_third_party_content") is not True:
        errors.append("app.json uses_third_party_content must be true")
    if app_cfg.get("price") != "FREE":
        errors.append("app.json price must be 'FREE'")
    if app_cfg.get("territory_policy") != "ALL_APPLE_ACTIVE":
        errors.append("app.json territory_policy must be 'ALL_APPLE_ACTIVE'")
    if app_cfg.get("excluded_territories") != ["CHN"]:
        errors.append("app.json excluded_territories must be ['CHN'] as sole unconditional exclusion")
    if not isinstance(app_cfg.get("eu_trader_verified"), bool):
        errors.append("app.json eu_trader_verified must be a boolean")
    if app_cfg.get("exclude_eu_when_unverified") is not True:
        errors.append("app.json exclude_eu_when_unverified must be true")

    age_rating = app_cfg.get("age_rating")
    if not isinstance(age_rating, dict):
        errors.append("app.json age_rating must be an object")
        return

    allowed_age = REQUIRED_AGE_RATING_FIELDS | OPTIONAL_AGE_RATING_FIELDS
    missing_age = sorted(REQUIRED_AGE_RATING_FIELDS - set(age_rating.keys()))
    extra_age = sorted(set(age_rating.keys()) - allowed_age)
    if missing_age:
        errors.append(f"app.json age_rating missing fields: {', '.join(missing_age)}")
    if extra_age:
        errors.append(f"app.json age_rating unexpected fields: {', '.join(extra_age)}")

    for field in sorted(AGE_RATING_FREQUENCY_FIELDS):
        if field in age_rating and age_rating[field] not in FREQUENCY_ENUM:
            errors.append(f"app.json age_rating.{field} invalid value: {age_rating[field]!r}")
    for field in sorted(AGE_RATING_NON_NONE_FIELDS):
        if age_rating.get(field) == "NONE":
            errors.append(f"app.json age_rating.{field} cannot be NONE given shipped dictionary content")
    for field in sorted(AGE_RATING_BOOL_FIELDS):
        if field in age_rating and not isinstance(age_rating[field], bool):
            errors.append(f"app.json age_rating.{field} must be a boolean")
    for field in sorted(AGE_RATING_TRUE_BOOL_FIELDS):
        if age_rating.get(field) is False:
            errors.append(f"app.json age_rating.{field} cannot be false given shipped content")
    if age_rating.get("ageRatingOverrideV2") not in AGE_RATING_OVERRIDES_V2:
        errors.append("app.json age_rating.ageRatingOverrideV2 invalid")
    if age_rating.get("koreaAgeRatingOverride") not in KOREA_OVERRIDES:
        errors.append("app.json age_rating.koreaAgeRatingOverride invalid")
    if "kidsAgeBand" in age_rating and age_rating["kidsAgeBand"] not in KIDS_AGE_BANDS:
        errors.append("app.json age_rating.kidsAgeBand must be omitted when inapplicable or a valid age band")


def _write_locale(root: Path, filename: str, content: str) -> None:
    (root / LOCALE / filename).write_text(content, encoding="utf-8")


def _write_captions(root: Path, content: str) -> None:
    screenshots_dir = root / "screenshots"
    screenshots_dir.mkdir(exist_ok=True)
    (screenshots_dir / "captions.txt").write_text(content, encoding="utf-8")


def _mutate_app_json(root: Path, updater: Callable[[dict], None]) -> None:
    path = root / "app.json"
    data = json.loads(path.read_text(encoding="utf-8"))
    updater(data)
    path.write_text(json.dumps(data, indent=2) + "\n", encoding="utf-8")


def _load_appstore_client():
    spec = importlib.util.spec_from_file_location("appstore_check", APPSTORE_CLIENT)
    assert spec is not None and spec.loader is not None
    module = importlib.util.module_from_spec(spec)
    sys.modules["appstore_check"] = module
    spec.loader.exec_module(module)
    return module


def test_repo_appstore_metadata_is_valid() -> None:
    assert validate_appstore_metadata(APPSTORE_DIR) == []
    app_cfg = json.loads((APPSTORE_DIR / "app.json").read_text(encoding="utf-8"))
    # D-105: EU trader status is verified (DSA Active), so EU storefronts are included.
    assert app_cfg["eu_trader_verified"] is True
    assert "kidsAgeBand" not in app_cfg["age_rating"]

    # Confirm scripts/appstore.py reads the top-level keys and includes EU territories.
    client_mod = _load_appstore_client()
    loaded = client_mod.load_app_json(APPSTORE_DIR)
    assert loaded["primary_category"] == "EDUCATION"
    assert loaded["secondary_category"] == "REFERENCE"
    assert loaded["uses_third_party_content"] is True
    assert client_mod.expected_territories(loaded, {"CHN", "FRA", "DEU", "USA"}) == {"FRA", "DEU", "USA"}


PLANTED_VIOLATIONS: list[tuple[str, Callable[[Path], None], str]] = [
    (
        "name_too_long",
        lambda d: _write_locale(d, "name.txt", "Zideck - Chinese Flashcards Extra"),
        "name.txt exceeds 30 characters",
    ),
    (
        "subtitle_too_long",
        lambda d: _write_locale(d, "subtitle.txt", "Offline Mandarin Chinese Pinyin Study"),
        "subtitle.txt exceeds 30 characters",
    ),
    (
        "description_too_long",
        lambda d: _write_locale(d, "description.txt", (d / LOCALE / "description.txt").read_text() + "x" * 4001),
        "description.txt exceeds 4000 characters",
    ),
    (
        "promotional_text_too_long",
        lambda d: _write_locale(
            d, "promotional_text.txt", (d / LOCALE / "promotional_text.txt").read_text().strip() + " " + "x" * 20
        ),
        "promotional_text.txt exceeds 170 characters",
    ),
    (
        "release_notes_too_long",
        lambda d: _write_locale(d, "release_notes.txt", "x" * 4001),
        "release_notes.txt exceeds 4000 characters",
    ),
    (
        "leading_space_in_url",
        lambda d: _write_locale(d, "support_url.txt", " https://icarossio.github.io/zideck/support/\n"),
        "support_url.txt has leading or trailing whitespace",
    ),
    (
        "leading_spaces_exceed_subtitle_limit",
        lambda d: _write_locale(d, "subtitle.txt", "      Offline Mandarin & Pinyin\n"),
        "subtitle.txt exceeds 30 characters",
    ),
    (
        "keywords_too_many_bytes",
        lambda d: _write_locale(d, "keywords.txt", ",".join(["汉字"] * 15)),
        "keywords.txt exceeds 100 bytes",
    ),
    (
        "keywords_space_after_comma",
        lambda d: _write_locale(d, "keywords.txt", "mandarin, hanzi,pinyin"),
        "spaces around commas",
    ),
    (
        "keywords_repeats_name_word",
        lambda d: _write_locale(d, "keywords.txt", "mandarin,chinese,pinyin"),
        "repeats words from name.txt",
    ),
    (
        "description_missing_claim",
        lambda d: _write_locale(
            d,
            "description.txt",
            (d / LOCALE / "description.txt").read_text().replace("no tracking", "private"),
        ),
        "description.txt missing required claim: 'no tracking'",
    ),
    (
        "promotional_text_missing_claim",
        lambda d: _write_locale(
            d,
            "promotional_text.txt",
            (d / LOCALE / "promotional_text.txt").read_text().replace("no in-app purchases", "no subscriptions"),
        ),
        "promotional_text.txt missing required claim: 'no in-app purchases'",
    ),
    (
        "description_credits_fsrs",
        lambda d: _write_locale(
            d,
            "description.txt",
            (d / LOCALE / "description.txt").read_text() + "\nFSRS-6 schedules due dates.\n",
        ),
        "must not credit FSRS",
    ),
    (
        "price_word_in_name",
        lambda d: _write_locale(d, "name.txt", "Zideck Free Flashcards"),
        "name.txt contains forbidden price/ad word",
    ),
    (
        "price_word_in_subtitle",
        lambda d: _write_locale(d, "subtitle.txt", "Mandarin With No Ads"),
        "subtitle.txt contains forbidden price/ad word",
    ),
    (
        "price_word_in_keywords",
        lambda d: _write_locale(d, "keywords.txt", "mandarin,hanzi,discount"),
        "keywords.txt contains forbidden price/ad word",
    ),
    (
        "price_word_in_captions",
        lambda d: _write_captions(d, "# comment\ntoday: Best price on Mandarin study\n"),
        "screenshots/captions.txt contains forbidden price/ad word",
    ),
    (
        "sale_word_in_captions",
        lambda d: _write_captions(d, "# comment\ntoday: Holiday sale on Chinese flashcards\n"),
        "screenshots/captions.txt contains forbidden price/ad word",
    ),
    (
        "wrong_support_url",
        lambda d: _write_locale(d, "support_url.txt", "https://example.com/support/"),
        "support_url.txt must equal",
    ),
    (
        "wrong_privacy_url",
        lambda d: _write_locale(d, "privacy_url.txt", "https://example.com/privacy/"),
        "privacy_url.txt must equal",
    ),
    (
        "wrong_marketing_url",
        lambda d: _write_locale(d, "marketing_url.txt", "https://example.com/zideck"),
        "marketing_url.txt must equal",
    ),
    (
        "copyright_has_symbol",
        lambda d: _write_locale(d, "copyright.txt", "© 2026 Antoine Carossio @ Escape"),
        "must not contain the © symbol",
    ),
    (
        "review_notes_missing_voice_pack",
        lambda d: _write_locale(
            d,
            "review_notes.txt",
            "Fully offline, no account required. Grade Again, Hard, Good, Easy.",
        ),
        "review_notes.txt missing required detail: 'import voice pack'",
    ),
    (
        "app_json_wrong_category",
        lambda d: _mutate_app_json(d, lambda cfg: cfg.__setitem__("primary_category", "GAMES")),
        "app.json primary_category",
    ),
    (
        "app_json_content_rights_false",
        lambda d: _mutate_app_json(d, lambda cfg: cfg.__setitem__("uses_third_party_content", False)),
        "app.json uses_third_party_content",
    ),
    (
        "app_json_not_free",
        lambda d: _mutate_app_json(d, lambda cfg: cfg.__setitem__("price", "PAID")),
        "app.json price",
    ),
    (
        "app_json_enumerated_territories",
        lambda d: _mutate_app_json(d, lambda cfg: cfg.__setitem__("included_territories", ["USA", "GBR"])),
        "unexpected keys (use rules only)",
    ),
    (
        "app_json_missing_chn_exclusion",
        lambda d: _mutate_app_json(d, lambda cfg: cfg.__setitem__("excluded_territories", [])),
        "excluded_territories must be ['CHN']",
    ),
    (
        "app_json_extra_territory_exclusion",
        lambda d: _mutate_app_json(d, lambda cfg: cfg.__setitem__("excluded_territories", ["CHN", "USA"])),
        "excluded_territories must be ['CHN']",
    ),
    (
        "app_json_eu_trader_not_bool",
        lambda d: _mutate_app_json(d, lambda cfg: cfg.__setitem__("eu_trader_verified", "true")),
        "eu_trader_verified must be a boolean",
    ),
    (
        "app_json_deprecated_age_rating_enum",
        lambda d: _mutate_app_json(
            d, lambda cfg: cfg["age_rating"].__setitem__("profanityOrCrudeHumor", "INFREQUENT")
        ),
        "age_rating.profanityOrCrudeHumor invalid value",
    ),
    (
        "app_json_age_rating_bool_wrong_type",
        lambda d: _mutate_app_json(d, lambda cfg: cfg["age_rating"].__setitem__("advertising", "NONE")),
        "age_rating.advertising must be a boolean",
    ),
    (
        "app_json_missing_nov2026_age_rating_field",
        lambda d: _mutate_app_json(d, lambda cfg: cfg["age_rating"].pop("sharedLocation")),
        "age_rating missing fields: sharedLocation",
    ),
    (
        "app_json_null_kids_age_band",
        lambda d: _mutate_app_json(d, lambda cfg: cfg["age_rating"].__setitem__("kidsAgeBand", None)),
        "age_rating.kidsAgeBand must be omitted when inapplicable",
    ),
    (
        "app_json_untruthful_none_age_rating",
        lambda d: _mutate_app_json(
            d, lambda cfg: cfg["age_rating"].__setitem__("horrorOrFearThemes", "NONE")
        ),
        "cannot be NONE given shipped dictionary content",
    ),
    (
        "app_json_untruthful_false_health_wellness",
        lambda d: _mutate_app_json(
            d, lambda cfg: cfg["age_rating"].__setitem__("healthOrWellnessTopics", False)
        ),
        "age_rating.healthOrWellnessTopics cannot be false given shipped content",
    ),
    (
        "missing_age_rating_evidence",
        lambda d: (d / "age-rating.md").unlink(),
        "missing file: age-rating.md",
    ),
]


@pytest.mark.parametrize(
    ("case_id", "mutate", "expected_fragment"),
    PLANTED_VIOLATIONS,
    ids=[case[0] for case in PLANTED_VIOLATIONS],
)
def test_planted_violation_fails(
    tmp_path: Path,
    case_id: str,
    mutate: Callable[[Path], None],
    expected_fragment: str,
) -> None:
    copy_dir = tmp_path / "appstore"
    shutil.copytree(APPSTORE_DIR, copy_dir)
    mutate(copy_dir)
    errors = validate_appstore_metadata(copy_dir)
    assert any(expected_fragment in err for err in errors), (
        f"case {case_id!r} expected error containing {expected_fragment!r}, got {errors!r}"
    )
