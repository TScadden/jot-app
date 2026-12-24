#!/usr/bin/env python3
"""Generate/verify Tabs' 100326 matte adaptive launcher resources.

Generation accepts only the approved 1254 px source with the pinned SHA-256.
It extracts the original symbol pixels; it never redraws the symbol. The
background is an opaque radial remapping of the source's surrounding matte
purple texture, not a pre-rounded tile. The OS alone masks the adaptive icon.
"""
import argparse
import hashlib
from io import BytesIO
from pathlib import Path
import xml.etree.ElementTree as ET

import numpy as np
from PIL import Image, ImageDraw

SOURCE_SHA256 = "a0151f73b88c8e9c3c4cedcde73ac69f0134663f75964b1a2ddb05e455ac5e04"
DENSITIES = {"mdpi": 1.0, "hdpi": 1.5, "xhdpi": 2.0, "xxhdpi": 3.0, "xxxhdpi": 4.0}
LAYER_DP, VIEW_DP, SAFE_DP = 108, 72, 66
MASTER_SCALE = 4
MASTER = LAYER_DP * MASTER_SCALE
VIEW = VIEW_DP * MASTER_SCALE
INSET = (MASTER - VIEW) // 2
# Optical center and the four half-pixel edge estimates from the approved PNG.
# Pixel RGB within this polygon is copied, including both violet fold facets.
SOURCE_CENTER = (626.0, 629.0)
SOURCE_LOGO_POLYGON = [(372.3, 461.9), (790.6, 377.9),
                       (879.5, 797.6), (467.8, 878.2)]
# Existing approved tile is about 1118 source pixels across. A slight 4%
# optical increase (34dp symbol on the 72dp viewport) matches the folder mock.
LOGO_WIDTH_DP = 34.0
BG_NAME = "ic_tabs_matte_background"
FG_NAME = "ic_tabs_matte_foreground"
ANDROID_NS = "{http://schemas.android.com/apk/res/android}"
LANCZOS = Image.Resampling.LANCZOS


def sample(array, x, y):
    """Bilinear sample a source array using (x,y) coordinates."""
    height, width = array.shape[:2]
    x = np.clip(x, 0, width - 1)
    y = np.clip(y, 0, height - 1)
    x0, y0 = np.floor(x).astype(int), np.floor(y).astype(int)
    x1, y1 = np.minimum(x0 + 1, width - 1), np.minimum(y0 + 1, height - 1)
    dx, dy = x - x0, y - y0
    if array.ndim == 3:
        dx, dy = dx[..., None], dy[..., None]
    return ((1 - dx) * (1 - dy) * array[y0, x0] +
            dx * (1 - dy) * array[y0, x1] +
            (1 - dx) * dy * array[y1, x0] +
            dx * dy * array[y1, x1])


def matte_background(source):
    """Spread the approved matte field out through the full 108dp layer."""
    array = np.asarray(source.convert("RGBA"), dtype=np.float64)
    cx, cy = SOURCE_CENTER
    angles = np.linspace(-np.pi, np.pi, 1440, endpoint=False)
    radii = np.arange(800, dtype=np.float64)[:, None]
    # Locate the last solid source-tile pixel along each ray. Sample
    # only the inner matte field (51..94%); never use the antialiased
    # silhouette, outer transparency, or a glossy/bright rim.
    alpha = sample(array[..., 3],
                   cx + radii * np.cos(angles),
                   cy + radii * np.sin(angles))
    edges = np.max(np.where(alpha >= 240, radii, 0), axis=0)
    assert np.min(edges) > 500
    extended_angles = np.r_[angles, np.pi]
    extended_edges = np.r_[edges, edges[0]]
    yy, xx = np.indices((MASTER, MASTER), dtype=np.float64)
    half = VIEW / 2
    dx = (xx + 0.5 - MASTER / 2) / half
    dy = (yy + 0.5 - MASTER / 2) / half
    theta = np.arctan2(dy, dx)
    # Smooth intermediate norm keeps the purple shoulder visible on
    # circles as well as squircles without baking either mask into it.
    radius = (np.abs(dx) ** 3 + np.abs(dy) ** 3) ** (1 / 3)
    edge = np.interp(theta, extended_angles, extended_edges)
    t = np.clip(radius, 0.51, 0.94)
    field = sample(array,
                   cx + t * edge * np.cos(theta),
                   cy + t * edge * np.sin(theta))
    assert np.min(field[..., 3]) >= 240
    # The source center is occupied by the actual symbol. Fill the
    # hidden/adjacent center gently from its nearest matte sample ring,
    # rather than allowing any duplicate symbol pixels in the background.
    ring = sample(array[..., :3],
                  cx + 0.51 * edges * np.cos(angles),
                  cy + 0.51 * edges * np.sin(angles))
    core = ring.mean(axis=0)
    blend = np.clip(radius / 0.51, 0, 1)
    blend = (blend ** 2 * (3 - 2 * blend))[..., None]
    rgb = field[..., :3] * blend + core * (1 - blend)
    # No pale/white/magenta silhouette is allowed in the matte field.
    assert np.max(rgb[..., 0]) < 130 and np.max(rgb[..., 1]) < 100
    return Image.fromarray(np.rint(rgb).astype(np.uint8), "RGB")


def symbol_foreground(source):
    """Extract the original note square + fold, scaled as one unit."""
    rgba = source.convert("RGBA")
    # Supersample the traced outer boundary before target-density
    # downscaling. All interior symbol pixels retain original RGB.
    n = 2
    mask = Image.new("L", (rgba.width * n, rgba.height * n))
    ImageDraw.Draw(mask).polygon(
        [(round(x * n), round(y * n)) for x, y in SOURCE_LOGO_POLYGON],
        fill=255,
    )
    rgba.putalpha(mask.resize(rgba.size, LANCZOS))
    # Zero unused RGB where fully transparent; no source tile or stray
    # colored pixels can appear outside the symbol when layers move.
    pixels = np.array(rgba)
    pixels[pixels[..., 3] == 0, :3] = 0
    rgba = Image.fromarray(pixels, "RGBA")
    logo_width = max(x for x, _ in SOURCE_LOGO_POLYGON) - min(
        x for x, _ in SOURCE_LOGO_POLYGON)
    scale = LOGO_WIDTH_DP * MASTER_SCALE / logo_width
    size = round(rgba.width * scale)
    resized = rgba.resize((size, size), LANCZOS)
    layer = Image.new("RGBA", (MASTER, MASTER))
    cx, cy = SOURCE_CENTER
    layer.paste(resized, (round(MASTER / 2 - cx * size / rgba.width),
                          round(MASTER / 2 - cy * size / rgba.height)))
    return layer


def masked_view(background, foreground, shape):
    """Preview the 72dp central viewport with a standard OEM-style mask."""
    crop = (INSET, INSET, INSET + VIEW, INSET + VIEW)
    composite = Image.alpha_composite(background.convert("RGBA"), foreground).crop(crop)
    n = 4
    side = VIEW * n
    yy, xx = np.indices((side, side), dtype=np.float64)
    x = np.abs((xx + 0.5 - side / 2) / (side / 2))
    y = np.abs((yy + 0.5 - side / 2) / (side / 2))
    if shape == "circle":
        inside = x * x + y * y <= 1
    elif shape == "squircle":
        inside = x ** 4 + y ** 4 <= 1
    elif shape == "rounded-square":
        r = 0.42
        inside = np.maximum(x - (1 - r), 0) ** 2 + np.maximum(
            y - (1 - r), 0) ** 2 <= r * r
    else:
        raise ValueError(shape)
    alpha = Image.fromarray(inside.astype(np.uint8) * 255, "L").resize(
        (VIEW, VIEW), LANCZOS)
    composite.putalpha(alpha)
    return composite


def generate_layers(source_path):
    bits = Path(source_path).read_bytes()
    assert hashlib.sha256(bits).hexdigest() == SOURCE_SHA256, "unapproved source"
    source = Image.open(BytesIO(bits))
    assert source.size == (1254, 1254) and source.mode == "RGBA"
    return matte_background(source), symbol_foreground(source)


def all_icons(background, foreground):
    square = masked_view(background, foreground, "squircle")
    round_icon = masked_view(background, foreground, "circle")
    files = {}
    for density, scale in DENSITIES.items():
        prefix = f"mipmap-{density}/"
        layer_px, legacy_px = int(LAYER_DP * scale), int(48 * scale)
        for name, img, px in (
            (BG_NAME, background, layer_px),
            (FG_NAME, foreground, layer_px),
            ("ic_launcher", square, legacy_px),
            ("ic_launcher_round", round_icon, legacy_px),
        ):
            files[f"{prefix}{name}.png"] = img.resize((px, px), LANCZOS)
    return files


def write_icons(res, images):
    for rel, image in images.items():
        path = res / rel
        path.parent.mkdir(parents=True, exist_ok=True)
        image.save(path, format="PNG", optimize=True)


def verify_icons(res):
    background = Image.open(res / f"mipmap-xxxhdpi/{BG_NAME}.png")
    foreground = Image.open(res / f"mipmap-xxxhdpi/{FG_NAME}.png")
    assert background.size == foreground.size == (MASTER, MASTER)
    assert background.mode == "RGB" and foreground.mode == "RGBA"
    assert background.convert("RGBA").getchannel("A").getextrema() == (255, 255)
    alpha = np.asarray(foreground.getchannel("A"))
    y, x = np.nonzero(alpha > 0)
    assert len(x) > 0
    # The entire note silhouette, including antialiased pixels, fits
    # well inside the official 66dp always-visible safe zone.
    radius = np.hypot(x + .5 - MASTER / 2, y + .5 - MASTER / 2)
    assert radius.max() < SAFE_DP * MASTER_SCALE / 2
    strong_y, strong_x = np.nonzero(alpha >= 128)
    w = (strong_x.max() - strong_x.min() + 1) / MASTER_SCALE
    assert 33 <= w <= 35
    assert abs((strong_x.min() + strong_x.max() + 1) / 2 - MASTER / 2) < 3
    assert abs((strong_y.min() + strong_y.max() + 1) / 2 - MASTER / 2) < 3
    # Original white and both violet facets, and a sparse transparent
    # outside, are present; the background cannot carry a duplicate logo.
    rgb = np.asarray(foreground.convert("RGB"))
    core = alpha >= 250
    assert np.count_nonzero(core & np.all(rgb >= 235, axis=-1)) > 5000
    assert np.count_nonzero(core & (rgb[..., 2] > 170) & (rgb[..., 0] < 150)) > 500
    bg = np.asarray(background)
    assert bg[..., 0].max() < 130 and bg[..., 1].max() < 100
    assert bg[MASTER // 2 + 125, MASTER // 2, 2] > bg[MASTER // 2 - 125, MASTER // 2, 2]
    assert bg[..., 2].min() >= 40, "black padding in adaptive background"
    # Preview every standard mask and ±8dp layer motion. Essential
    # symbol pixels must remain inside the fully opaque mask viewport.
    for shape in ("circle", "squircle", "rounded-square"):
        icon = masked_view(background, foreground, shape)
        ma = np.asarray(icon.getchannel("A"))
        assert ma[0, 0] == 0 and ma[VIEW // 2, VIEW // 2] == 255
        for shift_x in (-8, 0, 8):
            for shift_y in (-8, 0, 8):
                cx = strong_x - INSET + shift_x * MASTER_SCALE
                cy = strong_y - INSET + shift_y * MASTER_SCALE
                assert (cx >= 0).all() and (cx < VIEW).all()
                assert (cy >= 0).all() and (cy < VIEW).all()
                assert (ma[cy, cx] >= 250).all(), (shape, shift_x, shift_y)
    expected = all_icons(background, foreground)
    for rel, image in expected.items():
        actual = Image.open(res / rel)
        assert actual.mode == image.mode and actual.size == image.size, rel
        assert np.array_equal(np.asarray(actual), np.asarray(image)), rel
        if rel.endswith(("ic_launcher.png", "ic_launcher_round.png")):
            assert actual.getpixel((0, 0))[3] == 0, rel
            assert actual.getpixel((actual.width // 2, actual.height // 2))[3] == 255, rel
    # Both manifest references resolve to explicit adaptive resources.
    for name in ("ic_launcher", "ic_launcher_round"):
        root = ET.parse(res / f"mipmap-anydpi-v26/{name}.xml").getroot()
        assert root.tag == "adaptive-icon"
        assert root.find("background").get(ANDROID_NS + "drawable") == f"@mipmap/{BG_NAME}"
        assert root.find("foreground").get(ANDROID_NS + "drawable") == f"@mipmap/{FG_NAME}"
    print(f"20 density resources + 2 adaptive XML: OK; logo width {w:.1f}dp, "
          f"max radius {radius.max()/MASTER_SCALE:.1f}dp; background opaque")


def contact_sheet(background, foreground):
    sheet = Image.new("RGB", (714, 294), (29, 30, 36))
    draw = ImageDraw.Draw(sheet)
    for i, shape in enumerate(("circle", "squircle", "rounded-square")):
        x = 4 + 238 * i
        icon = masked_view(background, foreground, shape)
        draw.text((x + 8, 6), shape, fill=(230, 225, 238))
        large = icon.resize((144, 144), LANCZOS)
        sheet.paste(large, (x + 43, 24), large)
        # True 48/72/96px launcher previews (no enlargement).
        for off, px in ((4, 48), (60, 72), (138, 96)):
            thumb = icon.resize((px, px), LANCZOS)
            draw.text((x + off, 176), f"{px}px", fill=(195, 186, 214))
            sheet.paste(thumb, (x + off, 194), thumb)
    return sheet


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--source", type=Path, help="approved source PNG to regenerate")
    parser.add_argument("--res", type=Path, default=Path(__file__).resolve().parents[1] / "android/app/src/main/res")
    parser.add_argument("--preview", type=Path, help="optional contact-sheet PNG")
    args = parser.parse_args()
    if args.source:
        bg, fg = generate_layers(args.source)
        write_icons(args.res, all_icons(bg, fg))
    verify_icons(args.res)
    if args.preview:
        bg = Image.open(args.res / f"mipmap-xxxhdpi/{BG_NAME}.png")
        fg = Image.open(args.res / f"mipmap-xxxhdpi/{FG_NAME}.png")
        args.preview.parent.mkdir(parents=True, exist_ok=True)
        contact_sheet(bg, fg).save(args.preview, format="PNG", optimize=True)


if __name__ == "__main__":
    main()
