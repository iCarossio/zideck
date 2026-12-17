"""Shared constants, repository paths, and pinned external sources."""

from __future__ import annotations

from dataclasses import dataclass
from pathlib import Path

ROOT: Path = Path(__file__).resolve().parents[2]
TOOLS: Path = ROOT / "tools"
CACHE: Path = TOOLS / ".cache"
CONTENT: Path = ROOT / "Content"
CONTENT_DB: Path = CONTENT / "content.sqlite"
CONTENT_SOURCES: Path = CONTENT / "sources"

N_CHARS: int = 3800
N_WORDS: int = 9500
GLOSS_WORD_RANK_MAX: int = 3000
BATCH_SIZE: int = 20


@dataclass(frozen=True)
class SourceSpec:
    """Metadata for a pinned downloadable data source."""

    name: str
    url: str
    filename: str
    sha256: str
    encoding: str | None = None


SOURCES: dict[str, SourceSpec] = {
    "cedict": SourceSpec(
        name="cedict",
        url="https://web.archive.org/web/20261110065512id_/https://www.mdbg.net/chinese/export/cedict/cedict_1_0_ts_utf-8_mdbg.txt.gz",
        filename="cedict_1_0_ts_utf-8_mdbg-20261110065512.txt.gz",
        sha256="2e8921a90b9abdca2ce78b8a6af104368f848681b7afe8020043f500fbe0238a",
        encoding="utf-8",
    ),
    "junda": SourceSpec(
        name="junda",
        url="https://lingua.mtsu.edu/chinese-computing/statistics/char/list.php?Which=MO",
        filename="junda_mo.html",
        sha256="de1207fcb7a3b8b5512cbdbd0a524aeaa5a4093b20f4ad6fc447bef58da6220d",
        encoding="gb18030",
    ),
    "subtlex_chr": SourceSpec(
        name="subtlex_chr",
        url="https://www.ugent.be/pp/experimentele-psychologie/en/research/documents/subtlexch/subtlexchchr.zip",
        filename="subtlexchchr.zip",
        sha256="ac5f26c497bf3975bec52895cef039cdb72b667dc3c95f05e4ee35ca8cb97a1f",
        encoding="gb18030",
    ),
    "subtlex_wf": SourceSpec(
        name="subtlex_wf",
        url="https://www.ugent.be/pp/experimentele-psychologie/en/research/documents/subtlexch/subtlexchwf.zip",
        filename="subtlexchwf.zip",
        sha256="72d4b18a53488da97dd63becef429fd626f9be3f1940e5463b9cd692c2ff15f5",
        encoding="gb18030",
    ),
    "unihan": SourceSpec(
        name="unihan",
        url="https://www.unicode.org/Public/18.0.0/ucd/Unihan.zip",
        filename="Unihan.zip",
        sha256="4c93ea9c1f636451729a840978f1667a53886af37ba854fdcce109721c63d43e",
        encoding="utf-8",
    ),
}
