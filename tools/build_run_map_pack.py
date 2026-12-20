#!/usr/bin/env python3
"""Convert a local OSM-extracted GeoJSON file to the deliberately small Tabs format."""
import argparse
import hashlib
import json
import math
from pathlib import Path
import re


def classify(tags, polygon):
    if polygon and tags.get("building") not in (None, "no"):
        return "building"
    if tags.get("natural") in ("water", "coastline", "bay") or tags.get("waterway"):
        return "water"
    if polygon and (
        tags.get("leisure") in ("park", "garden", "nature_reserve", "recreation_ground")
        or tags.get("landuse") in ("grass", "forest", "recreation_ground", "village_green")
    ):
        return "park"
    if tags.get("highway"):
        h = tags["highway"]
        if h in ("motorway", "trunk", "primary", "secondary"):
            return "mainRoad"
        if h in ("footway", "path", "cycleway", "steps", "pedestrian", "bridleway", "track"):
            return "path"
        if h in ("tertiary", "unclassified", "residential", "service", "living_street",
                 "road", "motorway_link", "trunk_link", "primary_link", "secondary_link"):
            return "street"
    return None


def metres(value):
    # OSM height is metres unless specified. Ignore unsupported units and all
    # qualitative/estimated body heights; never fabricate an extrusion.
    if value is None:
        return None
    match = re.fullmatch(r"\s*(\d+(?:\.\d+)?)\s*(?:m)?\s*", str(value))
    if match:
        h = float(match.group(1))
        return h if 0 < h <= 1000 else None
    return None


def groups(geometry):
    t, coords = geometry.get("type"), geometry.get("coordinates", [])
    if t == "LineString":
        yield False, [coords]
    elif t == "MultiLineString":
        for line in coords:
            yield False, [line]
    elif t == "Polygon":
        yield True, coords
    elif t == "MultiPolygon":
        for rings in coords:
            yield True, rings


def create_pack(args):
    w, s, e, n = args.bbox
    if not (-180 <= w < e <= 180 and -85 <= s < n <= 85 and
            e - w <= 20 and n - s <= 20):
        raise SystemExit("Pass a small non-wrapping bbox: west south east north")
    features = []
    for row in json.loads(args.input.read_bytes())["features"]:
        tags = row.get("properties") or {}
        for closed, rings in groups(row.get("geometry") or {}):
            kind = classify(tags, closed)
            if kind is None or not rings or len(rings) > 24:
                continue
            rounded = [[[round(x, 6), round(y, 6)] for x, y, *_ in ring] for ring in rings]
            if any(not math.isfinite(p) for ring in rounded for pair in ring for p in pair):
                continue
            if any(not ((3 if closed else 2) <= len(r) <= 2048) for r in rounded):
                continue
            lng = [x for ring in rounded for x, _ in ring]
            lat = [y for ring in rounded for _, y in ring]
            if min(lng) > e or max(lng) < w or min(lat) > n or max(lat) < s:
                continue
            if min(lng) < w - .5 or max(lng) > e + .5 or min(lat) < s - .5 or max(lat) > n + .5:
                continue
            feature = {"kind": kind, "closed": closed, "rings": rounded}
            height = metres(tags.get("height")) if kind == "building" else None
            if height is not None:
                feature["heightMeters"] = height
            features.append(feature)
    # General geographic context first if a dense visible viewport is capped.
    order = {"mainRoad": 0, "water": 1, "park": 2, "street": 3, "building": 4, "path": 5}
    features.sort(key=lambda f: (order[f["kind"]], -len(f["rings"][0])))
    vertices = sum(len(r) for f in features for r in f["rings"])
    if not features or len(features) > 7000 or vertices > 90000:
        raise SystemExit("Choose a smaller covered area; geometry exceeds pack bounds")
    pack = {"format": "tabs-osm-vector-1", "source": "OpenStreetMap",
            "license": "ODbL-1.0", "region": args.region,
            "bbox": args.bbox, "features": features}
    payload = json.dumps(pack, ensure_ascii=False, separators=(",", ":")).encode()
    if len(payload) > 2 * 1024 * 1024:
        raise SystemExit("Choose a smaller area; pack exceeds 2 MiB")
    args.output.write_bytes(payload)
    print(f"{len(features)} features, {vertices} vertices, {len(payload)} bytes")
    print("Layers:", {kind: sum(f["kind"] == kind for f in features) for kind in order})
    print("Tagged building heights:", sum("heightMeters" in f for f in features))
    print("SHA256", hashlib.sha256(payload).hexdigest())


if __name__ == "__main__":
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("input", type=Path, help="local GeoJSON FeatureCollection from osmium export")
    p.add_argument("output", type=Path)
    p.add_argument("--region", required=True)
    p.add_argument("--bbox", type=float, nargs=4, required=True)
    create_pack(p.parse_args())
