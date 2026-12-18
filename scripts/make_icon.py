#!/usr/bin/env python3
"""Generates the Fledge (初羽) brand icons from the supplied feather logo
(Resources/LogoSource.jpg): a blue squircle with a white feather.

Outputs:
  Resources/FledgeIcon-1024.png  - app icon master (transparent outside the squircle)
  Resources/Fledge.icns          - app icon bundle (via iconutil)
  Resources/BrandMark.png        - in-app brand mark (512 px, same artwork)
  Resources/StatusIcon.png       - menu-bar template glyph (feather only, 72 px)
"""
import os
import shutil
import subprocess
import sys

from PIL import Image, ImageDraw

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
RES = os.path.join(ROOT, "Resources")
SRC = os.path.join(RES, "LogoSource.jpg")
S = 1024

# Squircle bounds inside the 1536x1440 source artwork (left, top, right, bottom).
BOX = (362, 265, 1293, 1177)
# Inset before masking so no background-coloured fringe survives at the edges.
INSET = 2
# Corner radius as a share of the side, measured from the artwork.
RADIUS_RATIO = 0.215


def squircle_mask(size, radius_ratio=RADIUS_RATIO):
    """Anti-aliased rounded-square (squircle) alpha mask."""
    ss = 4
    big = size * ss
    mask = Image.new("L", (big, big), 0)
    radius = int(round(big * radius_ratio))
    ImageDraw.Draw(mask).rounded_rectangle((0, 0, big - 1, big - 1), radius=radius, fill=255)
    return mask.resize((size, size), Image.LANCZOS)


def extract_mark():
    """Crops the squircle out of the source and returns a 1024 px RGBA mark."""
    src = Image.open(SRC).convert("RGB")
    box = (BOX[0] + INSET, BOX[1] + INSET, BOX[2] - INSET, BOX[3] - INSET)
    mark = src.crop(box).resize((S, S), Image.LANCZOS).convert("RGBA")
    mark.putalpha(squircle_mask(S))
    return mark


def extract_feather():
    """Returns the white feather glyph as a 72 px template image (black + alpha)."""
    src = Image.open(SRC).convert("RGB")
    crop = src.crop((BOX[0], BOX[1], BOX[2], BOX[3]))
    w, h = crop.size
    px = crop.load()
    alpha = Image.new("L", (w, h), 0)
    ap = alpha.load()
    for y in range(h):
        for x in range(w):
            r, g, b = px[x, y]
            # The feather is near-white (tiny blue-red separation); the glass is
            # strongly blue. Map that separation to coverage for soft edges.
            chroma = b - min(r, g)
            t = (74.0 - chroma) / 46.0
            if t < 0.0:
                t = 0.0
            elif t > 1.0:
                t = 1.0
            if r > 236 and g > 236:
                t = max(t, 0.85)
            ap[x, y] = int(round(t * 255))
    bbox = alpha.point(lambda v: 255 if v > 128 else 0).getbbox()
    if bbox:
        alpha = alpha.crop(bbox)
    gw, gh = alpha.size
    # Fit the glyph into a 72x72 box with ~6 px breathing room.
    scale = 60.0 / max(gw, gh)
    nw, nh = max(1, int(round(gw * scale))), max(1, int(round(gh * scale)))
    alpha = alpha.resize((nw, nh), Image.LANCZOS)
    out = Image.new("RGBA", (72, 72), (0, 0, 0, 0))
    glyph = Image.new("RGBA", (nw, nh), (0, 0, 0, 0))
    glyph.putalpha(alpha)
    out.alpha_composite(glyph, ((72 - nw) // 2, (72 - nh) // 2))
    return out


def main():
    if not os.path.exists(SRC):
        print("missing source artwork:", SRC, file=sys.stderr)
        return 1
    os.makedirs(RES, exist_ok=True)

    mark = extract_mark()
    png_path = os.path.join(RES, "FledgeIcon-1024.png")
    mark.save(png_path)

    brand_path = os.path.join(RES, "BrandMark.png")
    mark.resize((512, 512), Image.LANCZOS).save(brand_path)

    status_path = os.path.join(RES, "StatusIcon.png")
    extract_feather().save(status_path)

    iconset = os.path.join(ROOT, "build", "Fledge.iconset")
    if os.path.exists(iconset):
        shutil.rmtree(iconset)
    os.makedirs(iconset)
    specs = [
        (16, "icon_16x16.png"), (32, "icon_16x16@2x.png"),
        (32, "icon_32x32.png"), (64, "icon_32x32@2x.png"),
        (128, "icon_128x128.png"), (256, "icon_128x128@2x.png"),
        (256, "icon_256x256.png"), (512, "icon_256x256@2x.png"),
        (512, "icon_512x512.png"), (1024, "icon_512x512@2x.png"),
    ]
    for size, name in specs:
        mark.resize((size, size), Image.LANCZOS).save(os.path.join(iconset, name))

    icns = os.path.join(RES, "Fledge.icns")
    subprocess.run(["iconutil", "-c", "icns", iconset, "-o", icns], check=True)
    print("icons written:", icns, png_path, brand_path, status_path)
    return 0


if __name__ == "__main__":
    sys.exit(main())
