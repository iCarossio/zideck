"""Jekyll-free checks for the Markdown pages that GitHub Pages publishes for Zideck."""

from __future__ import annotations

import re
from pathlib import Path
from urllib.parse import urljoin, urlsplit

import pytest

SITE = Path(__file__).resolve().parents[2] / "docs"
SITE_URL = "https://icarossio.github.io/zideck"
SITE_HOST = urlsplit(SITE_URL).netloc
PERMALINKS = {"index.md": "/", "privacy.md": "/privacy/", "support.md": "/support/"}
PUBLISHED_PAGES = {SITE_URL + permalink: name for name, permalink in PERMALINKS.items()}
LINK = re.compile(r"\]\(([^)\s]+)\)")
HEADING = re.compile(r"^#{1,6}\s+(.+?)\s*$", re.MULTILINE)
EMAIL = re.compile(r"[\w.+-]+@[\w-]+(?:\.[\w-]+)+")


def split_page(name: str) -> tuple[dict[str, str], str]:
    text = (SITE / name).read_text(encoding="utf-8")
    front_matter, closing, body = text.partition("\n---\n")
    assert front_matter.startswith("---\n") and closing and body.strip(), f"{name}: invalid front matter"
    fields: dict[str, str] = {}
    for line in front_matter.splitlines()[1:]:
        key, sep, value = line.partition(":")
        assert sep, f"{name}: malformed front matter line {line!r}"
        fields[key.strip()] = value.strip()
    return fields, body


def heading_slugs(name: str) -> set[str]:
    _, body = split_page(name)
    slugs: set[str] = set()
    for heading in HEADING.findall(body):
        slug = re.sub(r"[^\w\s-]", "", heading.lower()).strip()
        slugs.add(re.sub(r"\s+", "-", slug))
    return slugs


def resolve_site_links(name: str) -> list[tuple[str, str, str]]:
    """Return (raw_href, resolved_url, fragment) for every relative or same-host link on the page."""
    _, body = split_page(name)
    base = SITE_URL + PERMALINKS[name]
    resolved: list[tuple[str, str, str]] = []
    for href in LINK.findall(body):
        parts = urlsplit(href)
        if parts.scheme == "mailto":
            assert parts.path == "support@escape.tech", f"{name}: unexpected mailto target {href!r}"
            continue
        if parts.scheme in {"http", "https"} and parts.netloc != SITE_HOST:
            continue
        target_parts = urlsplit(urljoin(base, href))
        resolved.append((href, target_parts._replace(fragment="").geturl(), target_parts.fragment))
    return resolved


@pytest.mark.parametrize("name", PERMALINKS)
def test_site_page_front_matter_links_and_privacy(name: str) -> None:
    fields, body = split_page(name)
    assert fields.get("title"), f"{name}: missing title"
    assert fields.get("permalink") == PERMALINKS[name]
    assert set(EMAIL.findall(body)) <= {"support@escape.tech"}
    for forbidden in ("/Users/", "hanzi-ios"):
        assert forbidden not in body

    links = resolve_site_links(name)
    assert any(not urlsplit(href).scheme for href, _, _ in links), f"{name}: expected at least one relative link"
    for href, url, fragment in links:
        assert url in PUBLISHED_PAGES, f"{name}: link {href!r} resolves to {url!r}, not a published page"
        if fragment:
            target_page = PUBLISHED_PAGES[url]
            assert fragment in heading_slugs(target_page), (
                f"{name}: link {href!r} anchor #{fragment} not found in {target_page}"
            )


def test_index_links_to_privacy_and_support() -> None:
    urls = {url for _, url, _ in resolve_site_links("index.md")}
    assert urls >= {SITE_URL + PERMALINKS["privacy.md"], SITE_URL + PERMALINKS["support.md"]}
