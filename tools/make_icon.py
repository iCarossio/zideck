# /// script
# requires-python = ">=3.12"
# dependencies = [
#   "pillow==13.0.0",
# ]
# ///
"""Draw the Hanzi app icon: 汉 in white on a flat warm red.

Pillow is declared above so `uv run --script tools/make_icon.py` installs it.
PingFang SC is resolved from the fonts installed on this Mac. The script
fails if that face is not installed. The icon is 1024 px, opaque RGB, with
the glyph kept inside a generous margin so the iOS mask does not clip it.

Output default: App/Assets.xcassets/AppIcon.appiconset/AppIcon.png
"""

from __future__ import annotations

import argparse
import struct
import subprocess
import sys
from pathlib import Path

from PIL import Image, ImageDraw, ImageFont

SIZE = 1024
# Flat warm red. The interface accent stays the teal in AccentColor.
BACKGROUND = (0xC4, 0x47, 0x36)
INK = (255, 255, 255)
GLYPH = "汉"
# Longest side of the ink box, as a fraction of the canvas. The rest is margin.
GLYPH_FRACTION = 0.58
MARGIN_FRACTION = 0.12

ROOT = Path(__file__).resolve().parents[1]
DEFAULT_OUTPUT = ROOT / "App" / "Assets.xcassets" / "AppIcon.appiconset" / "AppIcon.png"


def _name_table(data: bytes, offset: int) -> dict[int, str]:
    num_tables = int.from_bytes(data[offset + 4 : offset + 6], "big")
    name_off = None
    name_len = None
    for index in range(num_tables):
        rec = offset + 12 + 16 * index
        tag = data[rec : rec + 4]
        table_off = int.from_bytes(data[rec + 8 : rec + 12], "big")
        table_len = int.from_bytes(data[rec + 12 : rec + 16], "big")
        if tag == b"name":
            name_off = table_off
            name_len = table_len
            break
    if name_off is None or name_len is None:
        return {}
    table = data[name_off : name_off + name_len]
    count = int.from_bytes(table[2:4], "big")
    string_offset = int.from_bytes(table[4:6], "big")
    # English and Unicode names only. Localized Chinese names are a different
    # string for the same face and must not hide "PingFang SC".
    ranked: dict[int, tuple[int, str]] = {}
    for index in range(count):
        rec = 6 + 12 * index
        platform, encoding, language, name_id, length, rel = struct.unpack(
            ">HHHHHH", table[rec : rec + 12]
        )
        raw = table[string_offset + rel : string_offset + rel + length]
        if platform == 3 and language == 0x409:
            text = raw.decode("utf-16-be", "replace")
            rank = 3
        elif platform == 0:
            text = raw.decode("utf-16-be", "replace")
            rank = 2
        elif platform == 1 and encoding == 0:
            text = raw.decode("mac_roman", "replace")
            rank = 1
        else:
            continue
        previous = ranked.get(name_id)
        if previous is None or rank > previous[0]:
            ranked[name_id] = (rank, text)
    return {name_id: text for name_id, (_rank, text) in ranked.items()}


def faces(path: Path) -> list[tuple[int, str, str, str]]:
    data = path.read_bytes()
    if data[:4] == b"ttcf":
        count = int.from_bytes(data[8:12], "big")
        offsets = [
            int.from_bytes(data[12 + 4 * index : 16 + 4 * index], "big")
            for index in range(count)
        ]
    else:
        offsets = [0]
    found: list[tuple[int, str, str, str]] = []
    for index, offset in enumerate(offsets):
        names = _name_table(data, offset)
        family = names.get(16) or names.get(1) or ""
        subfamily = names.get(17) or names.get(2) or ""
        postscript = names.get(6) or ""
        found.append((index, family, subfamily, postscript))
    return found


def fontconfig_files() -> list[Path]:
    try:
        proc = subprocess.run(
            ["fc-list", "PingFang SC", "file"],
            check=False,
            capture_output=True,
            text=True,
        )
    except FileNotFoundError:
        return []
    if proc.returncode != 0:
        return []
    paths: list[Path] = []
    for line in proc.stdout.splitlines():
        file_part = line.split(":", 1)[0].strip()
        if file_part:
            paths.append(Path(file_part))
    return paths


def search_files() -> list[Path]:
    roots = [
        Path("/System/Library/Fonts"),
        Path("/Library/Fonts"),
        Path.home() / "Library/Fonts",
        Path("/System/Library/AssetsV2"),
    ]
    found: list[Path] = []
    for root in roots:
        if not root.is_dir():
            continue
        for path in root.rglob("*"):
            if not path.is_file():
                continue
            if path.suffix.lower() not in {".ttc", ".ttf", ".otf"}:
                continue
            if "pingfang" not in path.name.lower():
                continue
            found.append(path)
    return found


def choose_face(paths: list[Path]) -> tuple[Path, int] | None:
    regular: tuple[Path, int] | None = None
    fallback: tuple[Path, int] | None = None
    seen: set[Path] = set()
    for path in paths:
        try:
            resolved = path.resolve()
        except OSError:
            continue
        if resolved in seen or not resolved.is_file():
            continue
        seen.add(resolved)
        try:
            listed = faces(resolved)
        except (OSError, struct.error, ValueError):
            continue
        for index, family, subfamily, postscript in listed:
            if postscript == "PingFangSC-Regular" or (
                family == "PingFang SC" and subfamily.lower() == "regular"
            ):
                return resolved, index
            if family == "PingFang SC" and fallback is None:
                fallback = (resolved, index)
    return regular or fallback


def locate_pingfang_sc() -> tuple[Path, int]:
    chosen = choose_face(fontconfig_files()) or choose_face(search_files())
    if chosen is None:
        raise SystemExit("PingFang SC is not installed; the app icon cannot be drawn.")
    return chosen


def draw_icon(font_path: Path, font_index: int) -> Image.Image:
    image = Image.new("RGB", (SIZE, SIZE), BACKGROUND)
    draw = ImageDraw.Draw(image)
    target = int(SIZE * GLYPH_FRACTION)
    best: tuple[int, tuple[int, int, int, int]] | None = None
    low = 64
    high = 900
    while low <= high:
        mid = (low + high) // 2
        font = ImageFont.truetype(str(font_path), mid, index=font_index)
        bbox = font.getbbox(GLYPH)
        width = bbox[2] - bbox[0]
        height = bbox[3] - bbox[1]
        if width <= 0 or height <= 0:
            raise SystemExit("PingFang SC did not draw 汉.")
        if max(width, height) <= target:
            best = (mid, bbox)
            low = mid + 1
        else:
            high = mid - 1
    if best is None:
        raise SystemExit("PingFang SC glyph does not fit the icon margin.")
    size, bbox = best
    font = ImageFont.truetype(str(font_path), size, index=font_index)
    width = bbox[2] - bbox[0]
    height = bbox[3] - bbox[1]
    origin_x = (SIZE - width) / 2 - bbox[0]
    origin_y = (SIZE - height) / 2 - bbox[1]
    draw.text((origin_x, origin_y), GLYPH, font=font, fill=INK)
    margin = int(SIZE * MARGIN_FRACTION)
    border = [
        image.crop((0, 0, SIZE, margin)),
        image.crop((0, SIZE - margin, SIZE, SIZE)),
        image.crop((0, 0, margin, SIZE)),
        image.crop((SIZE - margin, 0, SIZE, SIZE)),
    ]
    for band in border:
        colors = band.getcolors(maxcolors=SIZE * margin)
        if colors is None or colors != [(band.size[0] * band.size[1], BACKGROUND)]:
            raise SystemExit("Icon margin is not a flat field of the background colour.")
    return image


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", type=Path, default=DEFAULT_OUTPUT)
    args = parser.parse_args()
    font_path, font_index = locate_pingfang_sc()
    image = draw_icon(font_path, font_index)
    if image.mode != "RGB" or image.size != (SIZE, SIZE):
        raise SystemExit("Icon must be an opaque 1024 px RGB image.")
    args.output.parent.mkdir(parents=True, exist_ok=True)
    image.save(args.output, format="PNG")
    saved = Image.open(args.output)
    if saved.mode != "RGB":
        raise SystemExit(f"Saved icon has mode {saved.mode}; expected RGB with no alpha.")
    print(f"wrote {args.output} using {font_path} face {font_index}")


if __name__ == "__main__":
    try:
        main()
    except SystemExit:
        raise
    except Exception as exc:
        print(str(exc), file=sys.stderr)
        raise SystemExit(1) from None
