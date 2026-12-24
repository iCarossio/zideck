# /// script
# requires-python = ">=3.12"
# dependencies = [
#   "pillow==13.0.0",
# ]
# ///
"""Draw the Zideck app icon: the character 字 on the top card of a small deck.

字 (zi, "character") is the "Zi" of Zideck. The ground is the app's teal accent.
A translucent card sits behind a paper card that carries 字 in teal.

Pillow is declared above so `uv run --script tools/make_icon.py` installs it.
The glyph is set in Songti SC Black, resolved from the fonts installed on this
Mac. The script fails if that face is not installed. The icon is 1024 px,
opaque RGB. The layout is defined on a 220 unit grid (the design canvas
"Zideck logo", concept 1) and drawn 4x supersampled for smooth edges.

Output default: App/Assets.xcassets/AppIcon.appiconset/AppIcon.png
"""

from __future__ import annotations

import argparse
import struct
import subprocess
import sys
from pathlib import Path

from PIL import Image, ImageDraw, ImageFilter, ImageFont

SIZE = 1024
SUPERSAMPLE = 4
GRID = 220
# The interface accent (Theme.accent, light mode).
BACKGROUND = (0x0F, 0x76, 0x6E)
PAPER = (0xFA, 0xFA, 0xF7)
INK = BACKGROUND
# White at 32% over the teal ground.
BACK_CARD = tuple(round(c * 0.68 + 255 * 0.32) for c in BACKGROUND)
GLYPH = "字"
FAMILY = "Songti SC"
SUBFAMILY = "Black"
# Cards on the 220 grid: left, top, width, height, corner radius, clockwise degrees.
BACK = (44, 42, 118, 148, 16, -9.0)
FRONT = (62, 34, 118, 148, 16, 4.0)
GLYPH_SIZE = 94
SHADOW_OFFSET = 6
SHADOW_BLUR = 8
SHADOW_ALPHA = 0.18
# Outer band that must stay the flat ground so the iOS mask clips nothing.
MARGIN_FRACTION = 0.05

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
    # string for the same face and must not hide the English family name.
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
            ["fc-list", FAMILY, "file"],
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
            if "songti" not in path.name.lower():
                continue
            found.append(path)
    return found


def choose_face(paths: list[Path]) -> tuple[Path, int] | None:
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
        for index, family, subfamily, _postscript in listed:
            if family == FAMILY and subfamily.lower() == SUBFAMILY.lower():
                return resolved, index
    return None


def locate_font() -> tuple[Path, int]:
    chosen = choose_face(fontconfig_files()) or choose_face(search_files())
    if chosen is None:
        raise SystemExit(f"{FAMILY} {SUBFAMILY} is not installed; the app icon cannot be drawn.")
    return chosen


def card_layer(scale: float, card, fill, font=None) -> tuple[Image.Image, tuple[float, float]]:
    """One card drawn upright, then rotated; returns the layer and its centre."""
    left, top, width, height, radius, degrees = card
    w = round(width * scale)
    h = round(height * scale)
    layer = Image.new("RGBA", (w, h), (0, 0, 0, 0))
    draw = ImageDraw.Draw(layer)
    draw.rounded_rectangle((0, 0, w - 1, h - 1), radius=round(radius * scale), fill=fill + (255,))
    if font is not None:
        bbox = font.getbbox(GLYPH)
        if bbox[2] - bbox[0] <= 0 or bbox[3] - bbox[1] <= 0:
            raise SystemExit(f"{FAMILY} did not draw {GLYPH}.")
        origin_x = (w - (bbox[2] - bbox[0])) / 2 - bbox[0]
        origin_y = (h - (bbox[3] - bbox[1])) / 2 - bbox[1]
        draw.text((origin_x, origin_y), GLYPH, font=font, fill=INK + (255,))
    # Pillow turns counter-clockwise; the design's degrees are clockwise.
    rotated = layer.rotate(-degrees, resample=Image.Resampling.BICUBIC, expand=True)
    centre = ((left + width / 2) * scale, (top + height / 2) * scale)
    return rotated, centre


def paste_centred(base: Image.Image, layer: Image.Image, centre: tuple[float, float]) -> None:
    x = round(centre[0] - layer.width / 2)
    y = round(centre[1] - layer.height / 2)
    base.alpha_composite(layer, (x, y))


def draw_icon(font_path: Path, font_index: int) -> Image.Image:
    big = SIZE * SUPERSAMPLE
    scale = big / GRID
    canvas = Image.new("RGBA", (big, big), BACKGROUND + (255,))
    font = ImageFont.truetype(str(font_path), round(GLYPH_SIZE * scale), index=font_index)

    back, back_centre = card_layer(scale, BACK, BACK_CARD)
    paste_centred(canvas, back, back_centre)

    front, front_centre = card_layer(scale, FRONT, PAPER, font)
    shadow = Image.new("RGBA", (big, big), (0, 0, 0, 0))
    alpha = front.getchannel("A").point(lambda a: round(a * SHADOW_ALPHA))
    tint = Image.new("RGBA", front.size, (0, 0, 0, 255))
    tint.putalpha(alpha)
    paste_centred(shadow, tint, (front_centre[0], front_centre[1] + SHADOW_OFFSET * scale))
    shadow = shadow.filter(ImageFilter.GaussianBlur(SHADOW_BLUR * scale))
    canvas.alpha_composite(shadow)
    paste_centred(canvas, front, front_centre)

    image = canvas.convert("RGB").resize((SIZE, SIZE), Image.Resampling.LANCZOS)
    margin = int(SIZE * MARGIN_FRACTION)
    for box in ((0, 0, SIZE, margin), (0, SIZE - margin, SIZE, SIZE), (0, 0, margin, SIZE), (SIZE - margin, 0, SIZE, SIZE)):
        band = image.crop(box)
        for channel, ground in zip(band.split(), BACKGROUND):
            low, high = channel.getextrema()
            if low < ground - 2 or high > ground + 2:
                raise SystemExit("Icon margin is not a flat field of the background colour.")
    return image


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", type=Path, default=DEFAULT_OUTPUT)
    args = parser.parse_args()
    font_path, font_index = locate_font()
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
