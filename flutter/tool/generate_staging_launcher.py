"""Recolor the production adaptive matte texture only for the staging launcher."""
import argparse
from pathlib import Path
from PIL import Image
import numpy as np

from generate_tabs_launcher import DENSITIES, LAYER_DP, BG_NAME, FG_NAME, LANCZOS

STAGING_BG = "ic_tabs_staging_matte_background"
STAGING_FG = "ic_tabs_staging_matte_foreground"


def recolor(background):
    # Rotate the original purple hue to crimson. Preserve HSV saturation and
    # value, texture, and the full-bleed adaptive layer.
    hue, saturation, value = background.convert("HSV").split()
    hue = hue.point(lambda x: (x + 64) % 256)
    return Image.merge("HSV", (hue, saturation, value)).convert("RGB")


def recolor_fold(foreground):
    """Keep the white note and all alpha bytes identical; recolor only violet pixels."""
    original = np.asarray(foreground.convert("RGBA"))
    hsv = np.array(foreground.convert("RGB").convert("HSV"))
    colored = ((original[..., 3] > 0) & (hsv[..., 1] > 20) &
               (hsv[..., 0] >= 150) & (hsv[..., 0] <= 210))
    assert colored.any()
    hsv[..., 0][colored] = (hsv[..., 0][colored].astype("uint16") + 72) % 256
    recolored = np.asarray(Image.fromarray(hsv, "HSV").convert("RGB"))
    result = original.copy()
    result[colored, :3] = recolored[colored]
    assert np.array_equal(result[..., 3], original[..., 3])
    assert np.array_equal(result[~colored], original[~colored])
    return Image.fromarray(result, "RGBA")


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--res", type=Path, default=Path(__file__).resolve().parents[1] / "android/app/src")
    parser.add_argument("--write", action="store_true")
    args = parser.parse_args()
    master = args.res / f"main/res/mipmap-xxxhdpi/{BG_NAME}.png"
    red = recolor(Image.open(master).convert("RGB"))
    red_fold = recolor_fold(Image.open(master.with_name(FG_NAME + ".png")))
    # Adaptive background must be opaque and distinct from production at every density.
    for density, scale in DENSITIES.items():
        px = int(LAYER_DP * scale)
        expected = red.resize((px, px), LANCZOS)
        out = args.res / f"staging/res/mipmap-{density}/{STAGING_BG}.png"
        if args.write:
            out.parent.mkdir(parents=True, exist_ok=True)
            expected.save(out, optimize=True)
        actual = Image.open(out)
        assert actual.mode == "RGB" and actual.size == (px, px)
        assert np.array_equal(np.asarray(actual), np.asarray(expected)), str(out)
        expected_fg = red_fold.resize((px, px), LANCZOS)
        out_fg = out.with_name(STAGING_FG + ".png")
        if args.write:
            expected_fg.save(out_fg, optimize=True)
        actual_fg = Image.open(out_fg)
        assert actual_fg.mode == "RGBA" and actual_fg.size == (px, px)
        assert np.array_equal(np.asarray(actual_fg), np.asarray(expected_fg)), str(out_fg)
    stage = args.res / "staging/res"
    xml = (stage / "mipmap-anydpi-v26/ic_staging_launcher.xml").read_text()
    assert f"@mipmap/{STAGING_BG}" in xml and f"@mipmap/{STAGING_FG}" in xml
    assert not list(stage.glob(f"mipmap-*/{FG_NAME}.png")), "Do not shadow production foreground"
    print("10 red matte density resources, red fold and unchanged white note, staging-only adaptive XML: OK")


if __name__ == "__main__":
    main()
