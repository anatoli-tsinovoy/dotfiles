#!/usr/bin/env python3
# /// script
# requires-python = ">=3.9"
# dependencies = ["fonttools==4.58.5"]
# ///

"""Build Waybar's standalone Tern glyph font from the checked-in SVG."""

import re
from pathlib import Path

from fontTools.fontBuilder import FontBuilder
from fontTools.pens.cu2quPen import Cu2QuPen
from fontTools.pens.transformPen import TransformPen
from fontTools.pens.ttGlyphPen import TTGlyphPen
from fontTools.svgLib.path import SVGPath

FAMILY = "Dotfiles Tern Glyph"
GLYPH_NAME = "tern"
CODEPOINT = 0xE000
UNITS_PER_EM = 1000
# OpenType timestamps are seconds since 1904-01-01 UTC; fixed for reproducible builds.
BUILD_TIMESTAMP = 3_818_534_400


def main():
    repo_root = Path(__file__).resolve().parents[2]
    svg_path = repo_root / "scripts/macos/sketchybar-app-font/svgs/:tern:.svg"
    font_path = (
        repo_root / "arch-desktop/.local/share/fonts/DotfilesTernGlyph-Regular.ttf"
    )

    svg = SVGPath(str(svg_path))
    view_box = svg.root.get("viewBox")
    if not view_box:
        raise ValueError(f"{svg_path} must have a square viewBox")
    x_min, y_min, width, height = map(float, re.split(r"[\s,]+", view_box.strip()))
    if width != height:
        raise ValueError(f"{svg_path} must have a square viewBox")

    scale = UNITS_PER_EM / width
    glyph_pen = TTGlyphPen(None)
    svg.draw(
        TransformPen(
            Cu2QuPen(glyph_pen, max_err=UNITS_PER_EM / 1000),
            (scale, 0, 0, -scale, -x_min * scale, (y_min + height) * scale),
        )
    )

    font = FontBuilder(UNITS_PER_EM, isTTF=True)
    font.setupGlyphOrder([".notdef", GLYPH_NAME])
    font.setupCharacterMap({CODEPOINT: GLYPH_NAME})
    font.setupGlyf({".notdef": TTGlyphPen(None).glyph(), GLYPH_NAME: glyph_pen.glyph()})
    font.setupHorizontalMetrics(
        {".notdef": (UNITS_PER_EM, 0), GLYPH_NAME: (UNITS_PER_EM, 0)}
    )
    font.setupHorizontalHeader(ascent=820, descent=-200)
    font.setupNameTable(
        {
            "familyName": FAMILY,
            "styleName": "Regular",
            "uniqueFontIdentifier": "Dotfiles Tern Glyph Regular 1.0",
            "fullName": f"{FAMILY} Regular",
            "psName": "DotfilesTernGlyph-Regular",
            "version": "Version 1.0",
        }
    )
    font.setupOS2(
        sTypoAscender=820,
        sTypoDescender=-200,
        usWinAscent=820,
        usWinDescent=200,
    )
    font.setupPost()
    font.setupMaxp()
    font.setupHead()
    font.font["head"].created = BUILD_TIMESTAMP
    font.font["head"].modified = BUILD_TIMESTAMP

    font_path.parent.mkdir(parents=True, exist_ok=True)
    font.save(str(font_path))
    print(font_path)


if __name__ == "__main__":
    main()
