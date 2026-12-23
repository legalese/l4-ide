# /// script
# dependencies = ["fonttools"]
# ///
"""Builds static/l4-icons.woff, the L4 logo as the `$(l4-logo)` icon.

VS Code only takes icons for the status bar from a font. This one draws the
logo of static/l4-ai-sessions-icon.svg in the color of the text next to it,
and keeps the three grays of that file (its fill-opacity values).

Run it again after changing the logo:  uv run scripts/build-icon-font.py
"""

import xml.etree.ElementTree as ET
from pathlib import Path

from fontTools.colorLib.builder import buildCOLR, buildCPAL
from fontTools.fontBuilder import FontBuilder
from fontTools.pens.boundsPen import BoundsPen
from fontTools.pens.transformPen import TransformPen
from fontTools.pens.ttGlyphPen import TTGlyphPen
from fontTools.svgLib.path import parse_path
from fontTools.ttLib.tables import otTables as ot

STATIC = Path(__file__).resolve().parent.parent / "static"
CODEPOINT = 0xE001  # package.json: contributes.icons.l4-logo
EM = 1000
SIZE = 875  # the logo's longer side: 14 of 16 pixels, like VS Code's own icons
TEXT_COLOR = 0xFFFF

paths = ET.parse(STATIC / "l4-ai-sessions-icon.svg").getroot().findall("{*}path")

bounds = BoundsPen(None)
for path in paths:
    parse_path(path.get("d"), bounds)
x0, y0, x1, y1 = bounds.bounds
scale = SIZE / max(x1 - x0, y1 - y0)
# Centered in the em square, and turned over: y points down in SVG, up in a font.
center = (
    scale,
    0,
    0,
    -scale,
    EM / 2 - scale * (x0 + x1) / 2,
    EM / 2 + scale * (y0 + y1) / 2,
)


def glyph(shapes):
    pen = TTGlyphPen(None)
    for shape in shapes:
        parse_path(shape.get("d"), TransformPen(pen, center))
    return pen.glyph()


parts = {f"part{i}": path for i, path in enumerate(paths)}
glyphs = {".notdef": glyph([]), "l4-logo": glyph(paths)}
glyphs |= {name: glyph([path]) for name, path in parts.items()}

font = FontBuilder(EM, isTTF=True)
font.updateHead(created=0, modified=0)
font.font.recalcTimestamp = False
font.setupGlyphOrder(list(glyphs))
font.setupCharacterMap({CODEPOINT: "l4-logo"})
font.setupGlyf(glyphs)
glyf = font.font["glyf"]
font.setupHorizontalMetrics({name: (EM, glyf[name].xMin if glyf[name].numberOfContours else 0) for name in glyphs})
font.setupHorizontalHeader(ascent=EM, descent=0)
font.setupOS2(sTypoAscender=EM, sTypoDescender=0, usWinAscent=EM, usWinDescent=0)
font.setupNameTable({"familyName": "l4-icons", "styleName": "Regular"})
font.setupPost()
font.font["COLR"] = buildCOLR(
    {
        "l4-logo": {
            "Format": ot.PaintFormat.PaintColrLayers,
            "Layers": [
                {
                    "Format": ot.PaintFormat.PaintGlyph,
                    "Glyph": name,
                    "Paint": {
                        "Format": ot.PaintFormat.PaintSolid,
                        "PaletteIndex": TEXT_COLOR,
                        "Alpha": float(path.get("fill-opacity", 1)),
                    },
                }
                for name, path in parts.items()
            ],
        }
    }
)
font.font["CPAL"] = buildCPAL([[(0, 0, 0, 1)]])  # unused, but browsers want one
font.font.flavor = "woff"
font.save(STATIC / "l4-icons.woff")
