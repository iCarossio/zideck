from __future__ import annotations

import json
import re
from hashlib import sha256

import pytest
from PIL import Image, ImageDraw

from hanzi_tools import store_shots

RED = (200, 30, 30)
SESSION_BG = (244, 245, 247)
WHITE = (255, 255, 255)
FORBIDDEN_CAPTION_WORDS = re.compile(
    r"\b(?:free|price|pricing|cost|paid|discount|promo|ads?|ad-free|advert\w*)\b|[$€£¥]",
    re.IGNORECASE,
)


def _fixture_png(path, size=(440, 956), mode="RGB", background=WHITE, accent=RED):
    image = Image.new(mode, size, background)
    draw = ImageDraw.Draw(image)
    margin_x = max(1, size[0] // 4)
    margin_y = max(1, size[1] // 4)
    draw.rectangle([(margin_x, margin_y), (size[0] - margin_x, size[1] - margin_y)], fill=accent)
    image.save(path)


@pytest.mark.parametrize(
    ("mode", "size", "background", "accent", "expected_bg"),
    [
        ("RGB", (1320, 2868), SESSION_BG, RED, SESSION_BG),
        ("RGBA", (440, 956), (*WHITE, 255), (*RED, 255), WHITE),
    ],
)
def test_compose_output_is_rgb_1320x2868_with_teal_band_and_scaled_shot(
    tmp_path, mode, size, background, accent, expected_bg
):
    source = tmp_path / "source.png"
    _fixture_png(source, size=size, mode=mode, background=background, accent=accent)
    with Image.open(source) as screenshot:
        composed = store_shots.compose(screenshot, "Learn Chinese characters and words.")

    assert composed.size == (1320, 2868)
    assert composed.mode == "RGB"
    assert "A" not in composed.getbands()
    # The caption band spans the full width in the app teal and contains rendered caption text.
    band_last_y = store_shots.CAPTION_BAND_HEIGHT - 1
    assert composed.getpixel((0, 0)) == store_shots.TEAL
    assert composed.getpixel((1319, band_last_y)) == store_shots.TEAL
    band = composed.crop((0, 0, 1320, store_shots.CAPTION_BAND_HEIGHT))
    assert store_shots.ON_TEAL in set(band.get_flattened_data())
    # The scaled screenshot sits centred below the band on its own page background.
    mid_y = store_shots.CAPTION_BAND_HEIGHT + (2868 - store_shots.CAPTION_BAND_HEIGHT) // 2
    assert composed.getpixel((660, mid_y)) == RED
    assert composed.getpixel((5, mid_y)) == expected_bg
    assert composed.getpixel((1314, mid_y)) == expected_bg


def test_compose_shots_writes_numbered_files_and_manifest(tmp_path):
    shots = {}
    for name in store_shots.DEFAULT_SHOTS:
        path = tmp_path / f"{name}.png"
        _fixture_png(path)
        shots[name] = path
    captions = {name: f"{name.replace('-', ' ').title()}." for name in store_shots.DEFAULT_SHOTS}
    out_dir = tmp_path / "out"
    out_dir.mkdir()
    stale = out_dir / "99.png"
    _fixture_png(stale)

    written = store_shots.compose_shots(shots, captions, out_dir)

    assert not stale.exists()
    assert [path.name for path in written] == [f"{index:02d}.png" for index in range(1, 7)]

    manifest = (out_dir / "manifest.sha256").read_text(encoding="utf-8").splitlines()
    assert len(manifest) == 6
    assert [line.split("  ")[1] for line in manifest] == [path.name for path in written]
    for line in manifest:
        digest, name = line.split("  ")
        assert sha256((out_dir / name).read_bytes()).hexdigest() == digest


@pytest.mark.parametrize(
    ("drop_shot", "drop_caption", "extra_caption", "match"),
    [
        ("today", None, None, "missing screenshots: today"),
        (None, "words", None, "missing captions: words"),
        (None, None, ("extra", "unused"), "captions for unknown shots: extra"),
    ],
)
def test_compose_shots_rejects_mismatched_inputs(tmp_path, drop_shot, drop_caption, extra_caption, match):
    shots = {}
    for name in store_shots.DEFAULT_SHOTS:
        if name == drop_shot:
            continue
        path = tmp_path / f"{name}.png"
        _fixture_png(path)
        shots[name] = path
    captions = {name: "caption" for name in store_shots.DEFAULT_SHOTS if name != drop_caption}
    if extra_caption is not None:
        captions[extra_caption[0]] = extra_caption[1]

    with pytest.raises(ValueError, match=match):
        store_shots.compose_shots(shots, captions, tmp_path / "out")


def test_load_captions_and_repo_captions_file(tmp_path):
    path = tmp_path / "captions.txt"
    path.write_text(
        "# leading comment\n"
        "today: Learn Chinese.\n"
        "\n"
        "flip-front: Recall each character.\n"
        "flip-front: A duplicate.\n",
        encoding="utf-8",
    )
    with pytest.raises(ValueError, match="duplicate shot 'flip-front'"):
        store_shots.load_captions(path)

    repo_captions = store_shots.load_captions(store_shots.DEFAULT_CAPTIONS)
    assert set(repo_captions) == set(store_shots.DEFAULT_SHOTS)
    for name, text in repo_captions.items():
        assert not FORBIDDEN_CAPTION_WORDS.search(text), f"forbidden wording in {name!r}: {text!r}"


def test_read_attachments_extracts_passing_pngs_and_strips_xcode_suffix(tmp_path):
    _fixture_png(tmp_path / "shot1.png")
    _fixture_png(tmp_path / "shot2.png")
    (tmp_path / "tree.txt").write_text("tree", encoding="utf-8")
    manifest = [
        {
            "testIdentifier": "ScreenshotUITests/testCaptureV2()",
            "attachments": [
                {
                    "exportedFileName": "shot1.png",
                    "suggestedHumanReadableName": "today_0_12345678-1234-1234-1234-1234567890AB.png",
                    "isAssociatedWithFailure": False,
                },
                {
                    "exportedFileName": "shot2.png",
                    "suggestedHumanReadableName": "today_1.png",
                    "isAssociatedWithFailure": True,
                },
                {
                    "exportedFileName": "tree.txt",
                    "suggestedHumanReadableName": "today-tree_0.txt",
                    "isAssociatedWithFailure": False,
                },
            ],
        }
    ]
    (tmp_path / "manifest.json").write_text(json.dumps(manifest), encoding="utf-8")
    assert store_shots.read_attachments(tmp_path) == {"today": tmp_path / "shot1.png"}
