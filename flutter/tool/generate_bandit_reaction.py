#!/usr/bin/env python3
"""Generate per-layer Bandit tap-reaction frames (DESIGN-R4).

Warps the shipped still layers in flutter/assets/bandit_store/ by
per-layer vertical-only fields and emits frame-sequence stills for
reaction steps 1..8 (steps 0 and 9 are depth 0 and render the still
itself at runtime), plus reaction_manifest.json.

Fields (frame coordinates, 832x992; evaluated in FULL-FRAME
coordinates before cropping -- Vera review section C):
  v_body(x, y) = D * 11 * Sy(y) * Tx(x)
  v_chair(x, y) = D * 2 * Sc(y)
  v_book(x, y) = v_body(x, y)   (identical function)
  v_shades(x, y) = 0
where D = depth(step) / 0.035.

Usage:
  python3 tool/generate_bandit_reaction.py [--only SLOT:SUFFIX]
                                           [--out DIR] [--check]
                                           [--tx-variant alt]
"""
import argparse
import hashlib
import io
import json
import os
import sys
import tempfile

import numpy as np
from PIL import Image

# Timing table: literal copy of BanditTapReaction.steps in Dart
# (durationMs, eyeState, depth). The generator asserts the sum.
TABLE = [
    (150, 0, 0.000),
    (80, 1, 0.006),
    (80, 2, 0.016),
    (85, 3, 0.027),
    (140, 4, 0.035),
    (110, 4, 0.031),
    (80, 3, 0.019),
    (80, 2, 0.007),
    (95, 1, 0.012),
    (350, 0, 0.000),
]
assert sum(d for d, _, _ in TABLE) == 1250

FRAME_W, FRAME_H = 832, 992

# Storage rects (x, y, w, h) per slot.
RECTS = {
    "bandit": (0, 456, 832, 300),
    "chair": (0, 736, 832, 88),
    "book": (256, 480, 320, 216),
    "shades": (176, 264, 480, 140),
}

# Catalog order (cosmetics.dart).
VARIANTS = {
    "bandit": ["original", "rose", "sky", "mint", "sunset"],
    "chair": ["classic", "ocean", "crimson", "midnight"],
    "book": ["purple", "teal", "scarlet", "gold"],
    "shades": ["black", "rose", "gold"],
}
STILL_NAME = {
    "bandit": "bandit_{}.webp",
    "chair": "chair_{}.webp",
    "book": "book_{}.webp",
    "shades": "shades_{}.webp",
}

# Tx ramps: (rise_start, rise_end, fall_start, fall_end).
TX_DEFAULT = (288, 336, 496, 544)
TX_ALT = (320, 368, 464, 512)  # Vera V-R4-4 pre-authorized move


def smoothstep(edge0, edge1, x):
    t = np.clip((x - edge0) / (edge1 - edge0), 0.0, 1.0)
    return t * t * (3.0 - 2.0 * t)


def sy(y):
    """Body vertical profile over frame rows."""
    out = np.zeros_like(y, dtype=np.float64)
    rise = smoothstep(470.0, 590.0, y)
    fall = 1.0 - smoothstep(660.0, 735.0, y)
    out = rise * fall
    out = np.where(y <= 470, 0.0, out)
    out = np.where((y >= 590) & (y <= 660), 1.0, out)
    out = np.where(y >= 735, 0.0, out)
    return out


def sc(y):
    out = np.zeros_like(y, dtype=np.float64)
    rise = smoothstep(748.0, 770.0, y)
    fall = 1.0 - smoothstep(790.0, 812.0, y)
    out = rise * fall
    out = np.where(y < 748, 0.0, out)
    out = np.where((y >= 770) & (y <= 790), 1.0, out)
    out = np.where(y >= 812, 0.0, out)
    return out


def tx(x, ramp):
    rs, re_, fs, fe = ramp
    rise = smoothstep(float(rs), float(re_), x)
    fall = 1.0 - smoothstep(float(fs), float(fe), x)
    out = rise * fall
    out = np.where(x <= rs, 0.0, out)
    out = np.where((x >= re_) & (x <= fs), 1.0, out)
    out = np.where(x >= fe, 0.0, out)
    return out


def field(slot, depth, ramp):
    """Full-frame vertical displacement v(x, y) in pixels."""
    d = depth / 0.035
    ys = np.arange(FRAME_H, dtype=np.float64)[:, None]
    xs = np.arange(FRAME_W, dtype=np.float64)[None, :]
    if slot in ("bandit", "book"):
        return d * 11.0 * sy(ys) * tx(xs, ramp)
    if slot == "chair":
        return d * 2.0 * sc(ys) * np.ones_like(xs)
    if slot == "shades":
        return np.zeros((FRAME_H, FRAME_W), dtype=np.float64)
    raise ValueError(slot)


def warp(img_rgba, v):
    """out(x, y) = src(x, y - v(x, y)), bilinear in the source row."""
    src = np.asarray(img_rgba, dtype=np.float64)
    h, w, _ = src.shape
    ys = np.arange(h, dtype=np.float64)[:, None]
    src_y = ys - v
    y0 = np.floor(src_y).astype(np.int64)
    frac = (src_y - y0)[..., None]
    y0c = np.clip(y0, 0, h - 1)
    y1c = np.clip(y0 + 1, 0, h - 1)
    xs_idx = np.arange(w)[None, :]
    top = src[y0c, xs_idx]
    bot = src[y1c, xs_idx]
    out = top * (1.0 - frac) + bot * frac
    # Rows sampling fully outside the frame are transparent.
    outside = (src_y < 0) | (src_y > h - 1)
    out[outside] = 0.0
    return Image.fromarray(np.round(out).astype(np.uint8), "RGBA")


def encode_lossless(img):
    buf = io.BytesIO()
    img.save(buf, format="WEBP", lossless=True, method=6)
    return buf.getvalue()


def generate(assets_dir, out_dir, only=None, ramp=TX_DEFAULT):
    entries = []
    for slot, suffixes in VARIANTS.items():
        for suffix in suffixes:
            if only and (slot, suffix) != only:
                continue
            still_path = os.path.join(
                assets_dir, STILL_NAME[slot].format(suffix))
            still = Image.open(still_path).convert("RGBA")
            assert still.size == (FRAME_W, FRAME_H), still_path
            x, y, w, h = RECTS[slot]
            for step in range(1, 9):
                depth = TABLE[step][2]
                warped = warp(still, field(slot, depth, ramp))
                crop = warped.crop((x, y, x + w, y + h))
                data = encode_lossless(crop)
                name = f"reaction_{slot}_{suffix}_s{step}.webp"
                with open(os.path.join(out_dir, name), "wb") as f:
                    f.write(data)
                entries.append({
                    "slot": slot,
                    "suffix": suffix,
                    "step": step,
                    "file": name,
                    "rect": [x, y, w, h],
                    "bytes": len(data),
                    "sha256": hashlib.sha256(data).hexdigest(),
                })
    manifest = {
        "table": [
            {"durationMs": d, "eyeState": e, "depth": dep}
            for d, e, dep in TABLE
        ],
        "txRamp": list(ramp),
        "assets": entries,
    }
    return manifest


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--only", default=None,
                    help="SLOT:SUFFIX, generate one variant only")
    ap.add_argument("--out", default=None)
    ap.add_argument("--check", action="store_true")
    ap.add_argument("--tx-variant", choices=["default", "alt"],
                    default="default")
    args = ap.parse_args()
    ramp = TX_DEFAULT if args.tx_variant == "default" else TX_ALT
    here = os.path.dirname(os.path.abspath(__file__))
    assets_dir = os.path.join(here, "..", "assets", "bandit_store")
    assets_dir = os.path.normpath(assets_dir)
    only = None
    if args.only:
        s, suf = args.only.split(":")
        only = (s, suf)

    if args.check:
        with tempfile.TemporaryDirectory() as td:
            manifest = generate(assets_dir, td, ramp=ramp)
            ok = True
            checked_path = os.path.join(assets_dir, "reaction_manifest.json")
            with open(checked_path) as f:
                checked = json.load(f)
            if checked != manifest:
                print("manifest drift", file=sys.stderr)
                ok = False
            for e in manifest["assets"]:
                p = os.path.join(assets_dir, e["file"])
                if not os.path.exists(p):
                    print("missing", e["file"], file=sys.stderr)
                    ok = False
                    continue
                data = open(p, "rb").read()
                if hashlib.sha256(data).hexdigest() != e["sha256"]:
                    print("hash drift", e["file"], file=sys.stderr)
                    ok = False
            print("check:", "OK" if ok else "FAILED")
            return 0 if ok else 1

    out_dir = args.out or assets_dir
    os.makedirs(out_dir, exist_ok=True)
    manifest = generate(assets_dir, out_dir, only=only, ramp=ramp)
    if only is None and out_dir == assets_dir:
        with open(os.path.join(out_dir, "reaction_manifest.json"), "w") as f:
            json.dump(manifest, f, indent=1, sort_keys=False)
            f.write("\n")
    total = sum(e["bytes"] for e in manifest["assets"])
    print(f"generated {len(manifest['assets'])} assets, {total} bytes "
          f"(txRamp={list(ramp)})")
    for e in manifest["assets"]:
        print(e["file"], e["bytes"])
    return 0


if __name__ == "__main__":
    sys.exit(main())
