#!/usr/bin/env python3
"""Generate the Body screen's zone masks (flutter/assets/body/zones/).

The original masks were rounded rectangles laid over the figure art, so a
quad highlight read as a block across the hips. These are ellipses clipped
to the base art's own silhouette and feathered, so a lit zone follows the
body and fades at its edges. The screen composites them unchanged
(ColorFilter srcIn over the base), so only the art changes.

Boxes are in base-art pixels (560x1120) and are shared by the male and
female figures: clipping to each figure's own silhouette absorbs the
difference in proportions.

Usage: python3 tools/build_body_zone_masks.py [--check]
"""
import sys
from pathlib import Path

from PIL import Image, ImageChops, ImageDraw, ImageFilter

ART = Path(__file__).resolve().parent.parent / "flutter" / "assets" / "body"

FRONT = {
    "head": (232, 22, 330, 162),
    "chest": (194, 200, 368, 308),
    "core": (198, 292, 364, 486),
    "shoulder_l": (118, 212, 218, 302),
    "shoulder_r": (344, 212, 444, 302),
    "bicep_l": (104, 268, 202, 404),
    "bicep_r": (360, 268, 458, 404),
    "forearm_l": (88, 378, 178, 574),
    "forearm_r": (384, 378, 474, 574),
    "quad_l": (162, 486, 284, 806),
    "quad_r": (278, 486, 398, 806),
    "shin_l": (168, 824, 266, 1014),
    "shin_r": (296, 824, 394, 1014),
}
BACK = {
    "head": (232, 22, 330, 162),
    "traps": (198, 166, 362, 254),
    "back": (188, 246, 374, 486),
    "glutes": (174, 474, 390, 606),
    "shoulder_l": (118, 212, 218, 302),
    "shoulder_r": (344, 212, 444, 302),
    "tricep_l": (104, 268, 202, 404),
    "tricep_r": (360, 268, 458, 404),
    "forearm_l": (88, 378, 178, 574),
    "forearm_r": (384, 378, 474, 574),
    "hamstring_l": (162, 586, 284, 806),
    "hamstring_r": (278, 586, 398, 806),
    "calf_l": (168, 824, 266, 1014),
    "calf_r": (296, 824, 394, 1014),
}
FEATHER = 13
GAIN = 1.45


def silhouette(variant, view):
    base = Image.open(ART / f"{variant}_{view}_base.png").convert("RGBA")
    return base.size, base.split()[3].point(lambda v: 255 if v > 24 else 0)


def mask(size, box, sil):
    m = Image.new("L", size, 0)
    ImageDraw.Draw(m).ellipse(box, fill=255)
    m = ImageChops.multiply(m, sil)
    m = m.filter(ImageFilter.GaussianBlur(FEATHER))
    m = m.point(lambda v: min(255, int(v * GAIN)))
    return ImageChops.multiply(m, sil)


def main(check=False):
    out = ART / "zones"
    written = 0
    for variant in ("male", "female"):
        for view, table in (("front", FRONT), ("back", BACK)):
            size, sil = silhouette(variant, view)
            for zone, box in table.items():
                img = Image.new("RGBA", size, (255, 255, 255, 0))
                img.putalpha(mask(size, box, sil))
                path = out / f"{variant}_{view}_{zone}.png"
                if check and not path.exists():
                    print(f"missing {path}")
                    return 1
                img.save(path)
                written += 1
    print(f"wrote {written} zone masks to {out}")
    return 0


if __name__ == "__main__":
    sys.exit(main(check="--check" in sys.argv))
