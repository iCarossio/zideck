"""Compose App Store 6.9-inch screenshots with a caption band.

The App Store wants six portrait screenshots at exactly 1320x2868 RGB with no
alpha channel. Each raw simulator capture is scaled to fit below a teal caption
band, preserving its aspect ratio and centred on its own page background, then
saved as 01.png..06.png together with manifest.sha256.
"""

from __future__ import annotations

import argparse
import json
import re
import sys
from collections import Counter
from collections.abc import Mapping, Sequence
from hashlib import sha256
from pathlib import Path

from PIL import Image, ImageDraw, ImageFont

from hanzi_tools.config import ROOT

# The six captures from ScreenshotUITests/testCaptureV2, in App Store order.
DEFAULT_SHOTS: tuple[str, ...] = (
    "today",
    "flip-front",
    "flip-back",
    "word-back-closed",
    "characters",
    "words",
)

OUTPUT_SIZE: tuple[int, int] = (1320, 2868)
TEAL: tuple[int, int, int] = (0x0F, 0x76, 0x6E)  # Theme.accent in light mode
ON_TEAL: tuple[int, int, int] = (255, 255, 255)
BACKGROUND: tuple[int, int, int] = (255, 255, 255)

CAPTION_BAND_HEIGHT: int = 320
CAPTION_FONT_SIZE: int = 62
CAPTION_PADDING_X: int = 72
CAPTION_MAX_LINES: int = 2
CAPTION_LINE_GAP: int = 16

DEFAULT_CAPTIONS: Path = ROOT / "docs" / "appstore" / "screenshots" / "captions.txt"
DEFAULT_OUTPUT: Path = ROOT / "build" / "appstore-screenshots"

_SYSTEM_FONTS: tuple[tuple[Path, int, str | None], ...] = (
    (Path("/System/Library/Fonts/SFNS.ttf"), 0, "Semibold"),
    (Path("/System/Library/Fonts/HelveticaNeue.ttc"), 1, None),
)


def load_captions(path: Path) -> dict[str, str]:
    """Read ``name: caption`` lines (plus blank lines and ``#`` comments)."""
    captions: dict[str, str] = {}
    for number, raw in enumerate(path.read_text(encoding="utf-8").splitlines(), 1):
        line = raw.strip()
        if not line or line.startswith("#"):
            continue
        if ":" not in line:
            raise ValueError(f"{path}:{number}: expected 'name: caption'")
        name, caption = (part.strip() for part in line.split(":", 1))
        if not name or not caption:
            raise ValueError(f"{path}:{number}: name and caption must both be non-empty")
        if name in captions:
            raise ValueError(f"{path}:{number}: duplicate shot {name!r}")
        captions[name] = caption
    return captions


def _load_font(size: int) -> ImageFont.FreeTypeFont | ImageFont.ImageFont:
    for font_path, index, variation in _SYSTEM_FONTS:
        if not font_path.is_file():
            continue
        try:
            font = ImageFont.truetype(str(font_path), size=size, index=index)
            if variation is not None:
                try:
                    font.set_variation_by_name(variation)
                except (OSError, ValueError):
                    pass
            return font
        except OSError:
            continue
    return ImageFont.load_default(size=size)


def _to_rgb(image: Image.Image) -> Image.Image:
    if image.mode == "RGB":
        return image
    if image.mode in ("RGBA", "LA") or (image.mode == "P" and "transparency" in image.info):
        rgba = image.convert("RGBA")
        flat = Image.new("RGB", rgba.size, BACKGROUND)
        flat.paste(rgba, mask=rgba.getchannel("A"))
        return flat
    return image.convert("RGB")


def _fit(image: Image.Image, box: tuple[int, int]) -> Image.Image:
    scale = min(box[0] / image.width, box[1] / image.height)
    size = (max(1, round(image.width * scale)), max(1, round(image.height * scale)))
    if size == image.size:
        return image
    return image.resize(size, Image.Resampling.LANCZOS)


def _wrap_caption(
    draw: ImageDraw.ImageDraw,
    text: str,
    font: ImageFont.FreeTypeFont | ImageFont.ImageFont,
    max_width: int,
) -> list[str]:
    words = text.split()
    if not words:
        return []
    joined = " ".join(words)
    if draw.textlength(joined, font=font) <= max_width or len(words) == 1:
        return [joined]

    # Prefer a balanced two-line split over greedy packing that strands one word.
    best_pair: tuple[float, list[str]] | None = None
    for split in range(1, len(words)):
        first = " ".join(words[:split])
        second = " ".join(words[split:])
        w1 = draw.textlength(first, font=font)
        w2 = draw.textlength(second, font=font)
        if w1 <= max_width and w2 <= max_width:
            diff = abs(w1 - w2)
            if best_pair is None or diff < best_pair[0]:
                best_pair = (diff, [first, second])
    if best_pair is not None:
        return best_pair[1]

    lines: list[str] = []
    current = ""
    for word in words:
        trial = word if not current else f"{current} {word}"
        if draw.textlength(trial, font=font) <= max_width or not current:
            current = trial
        else:
            lines.append(current)
            current = word
    if current:
        lines.append(current)
    return lines


def _draw_caption(draw: ImageDraw.ImageDraw, caption: str) -> None:
    font = _load_font(CAPTION_FONT_SIZE)
    max_width = OUTPUT_SIZE[0] - 2 * CAPTION_PADDING_X
    lines = _wrap_caption(draw, caption, font, max_width)
    if len(lines) > CAPTION_MAX_LINES:
        lines = lines[:CAPTION_MAX_LINES]
        last = lines[-1]
        while last and draw.textlength(last + "…", font=font) > max_width:
            last = last[:-1]
        lines[-1] = last + "…"

    boxes = [draw.textbbox((0, 0), line, font=font) for line in lines]
    heights = [box[3] - box[1] for box in boxes]
    total_height = sum(heights) + CAPTION_LINE_GAP * max(0, len(lines) - 1)
    y = (CAPTION_BAND_HEIGHT - total_height) / 2
    for line, box, height in zip(lines, boxes, heights):
        width = box[2] - box[0]
        x = (OUTPUT_SIZE[0] - width) / 2 - box[0]
        draw.text((x, y - box[1]), line, font=font, fill=ON_TEAL)
        y += height + CAPTION_LINE_GAP


def _background_color(shot: Image.Image) -> tuple[int, int, int]:
    """Sample the capture's edge pixels so side margins match its page background."""
    last_x = shot.width - 1
    last_y = shot.height - 1
    mid_y = shot.height // 2
    samples = [
        shot.getpixel(point)
        for point in ((0, 0), (last_x, 0), (0, mid_y), (last_x, mid_y), (0, last_y), (last_x, last_y))
    ]
    color = Counter(samples).most_common(1)[0][0]
    assert isinstance(color, tuple)
    return (int(color[0]), int(color[1]), int(color[2]))


def compose(screenshot: Image.Image, caption: str) -> Image.Image:
    """Return a 1320x2868 RGB image: teal caption band on top, screenshot below."""
    shot = _to_rgb(screenshot)
    canvas = Image.new("RGB", OUTPUT_SIZE, _background_color(shot))
    draw = ImageDraw.Draw(canvas)
    draw.rectangle([(0, 0), (OUTPUT_SIZE[0] - 1, CAPTION_BAND_HEIGHT - 1)], fill=TEAL)
    _draw_caption(draw, caption)
    available = (OUTPUT_SIZE[0], OUTPUT_SIZE[1] - CAPTION_BAND_HEIGHT)
    scaled = _fit(shot, available)
    x = (OUTPUT_SIZE[0] - scaled.width) // 2
    y = CAPTION_BAND_HEIGHT + (available[1] - scaled.height) // 2
    canvas.paste(scaled, (x, y))
    return canvas


def compose_shots(
    shots: Mapping[str, Path],
    captions: Mapping[str, str],
    output_dir: Path,
    order: Sequence[str] = DEFAULT_SHOTS,
) -> list[Path]:
    """Compose the ordered screenshots into numbered PNGs and write manifest.sha256."""
    missing = [name for name in order if name not in shots]
    if missing:
        raise ValueError(f"missing screenshots: {', '.join(missing)}")
    missing_captions = [name for name in order if name not in captions]
    if missing_captions:
        raise ValueError(f"missing captions: {', '.join(missing_captions)}")
    unknown = sorted(set(captions) - set(order))
    if unknown:
        raise ValueError(f"captions for unknown shots: {', '.join(unknown)}")

    output_dir.mkdir(parents=True, exist_ok=True)
    for path in output_dir.glob("[0-9][0-9].png"):
        path.unlink()

    written: list[Path] = []
    manifest: list[tuple[str, str]] = []
    for index, name in enumerate(order, 1):
        with Image.open(shots[name]) as screenshot:
            composed = compose(screenshot, captions[name])
        target = output_dir / f"{index:02d}.png"
        composed.save(target, format="PNG")
        written.append(target)
        manifest.append((target.name, sha256(target.read_bytes()).hexdigest()))

    (output_dir / "manifest.sha256").write_text(
        "".join(f"{digest}  {name}\n" for name, digest in manifest), encoding="utf-8"
    )
    return written


def read_attachments(attachments_dir: Path) -> dict[str, Path]:
    """Map screenshot names to their exported PNGs in an xcresulttool export."""
    manifest_path = attachments_dir / "manifest.json"
    try:
        manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
    except FileNotFoundError as exc:
        raise ValueError(f"no manifest.json in {attachments_dir}; expected an xcresulttool export") from exc

    shots: dict[str, Path] = {}
    for test in manifest:
        for attachment in test.get("attachments", []):
            exported = attachment.get("exportedFileName")
            if not exported or attachment.get("isAssociatedWithFailure"):
                continue
            source = attachments_dir / exported
            if source.suffix.lower() != ".png":
                continue
            name = Path(attachment.get("suggestedHumanReadableName") or exported).stem
            # Xcode appends an occurrence index and may append a UUID.
            name = re.sub(r"_\d+(?:_[0-9a-fA-F-]{36})?$", "", name)
            name = re.sub(r"[^\w-]+", "-", name).strip("-")
            if not name:
                continue
            if name in shots:
                raise ValueError(f"duplicate screenshot name {name!r} in {attachments_dir}")
            shots[name] = source
    return shots


def main(argv: Sequence[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--attachments",
        type=Path,
        required=True,
        help="Directory exported by 'xcrun xcresulttool export attachments'",
    )
    parser.add_argument("--captions", type=Path, default=DEFAULT_CAPTIONS)
    parser.add_argument("--output", type=Path, default=DEFAULT_OUTPUT)
    args = parser.parse_args(argv)
    try:
        captions = load_captions(args.captions)
        shots = read_attachments(args.attachments)
        compose_shots(shots, captions, args.output)
    except (OSError, ValueError) as exc:
        print(f"FAIL: {exc}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
