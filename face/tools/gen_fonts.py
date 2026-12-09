#!/usr/bin/env python3
"""Generate Connect IQ BMFont (.fnt + .png) digit fonts from Martian Mono variable TTF.

Instantiates wdth=112.5, wght=700 and renders digits 0-9 for:
  - martian_awake: filled digits (~85 px cell -> 4*85 + 30 = 370 px)
  - martian_aod:   hollow 3 px outline digits (~92 px cell -> 4*92 + 34 = 402 px)

Usage:
  python3 face/tools/gen_fonts.py [path/to/MartianMono.ttf]
"""
import os
import sys
import tempfile
import urllib.request
from pathlib import Path

from fontTools.ttLib import TTFont
from fontTools.varLib.instancer import instantiateVariableFont
from PIL import Image, ImageChops, ImageDraw, ImageFont

TTF_URL = "https://raw.githubusercontent.com/google/fonts/main/ofl/martianmono/MartianMono%5Bwdth%2Cwght%5D.ttf"
OFL_URL = "https://raw.githubusercontent.com/google/fonts/main/ofl/martianmono/OFL.txt"
DIGITS = "0123456789"


def find_font_size(ttf_path: str, target_cell_w: float) -> int:
    """Find integer pixel size where digit advance/bbox width is closest to target_cell_w."""
    best_sz = 100
    best_err = 1e9
    for sz in range(60, 200):
        f = ImageFont.truetype(ttf_path, sz)
        # Measure width of "0" (monospace)
        w = f.getlength("0")
        err = abs(w - target_cell_w)
        if err < best_err:
            best_err = err
            best_sz = sz
    return best_sz


def generate_bmfont(
    ttf_path: str,
    out_dir: Path,
    name: str,
    target_cell_w: float,
    outline: bool = False,
    stroke_w: int = 3,
) -> None:
    sz = find_font_size(ttf_path, target_cell_w)
    font = ImageFont.truetype(ttf_path, sz)
    pad = stroke_w + 4 if outline else 2

    # Measure unified vertical bounds across all digits
    bboxes = [font.getbbox(ch, stroke_width=stroke_w if outline else 0) for ch in DIGITS]
    min_y = min(b[1] for b in bboxes)
    max_y = max(b[3] for b in bboxes)
    glyph_h = max_y - min_y + 2 * pad
    xadvance = int(round(font.getlength("0")))

    # Render each digit into its own canvas
    glyphs = []
    for ch in DIGITS:
        bb = font.getbbox(ch, stroke_width=stroke_w if outline else 0)
        gw = (bb[2] - bb[0]) + 2 * pad
        gh = glyph_h
        ox = pad - bb[0]
        oy = pad - min_y

        if outline:
            stroke_img = Image.new("L", (gw, gh), 0)
            ImageDraw.Draw(stroke_img).text(
                (ox, oy), ch, font=font, fill=255, stroke_width=stroke_w, stroke_fill=255
            )
            fill_img = Image.new("L", (gw, gh), 0)
            ImageDraw.Draw(fill_img).text((ox, oy), ch, font=font, fill=255)
            img = ImageChops.subtract(stroke_img, fill_img)
        else:
            img = Image.new("L", (gw, gh), 0)
            ImageDraw.Draw(img).text((ox, oy), ch, font=font, fill=255)

        # Center glyph horizontally within xadvance
        xoffset = (xadvance - gw) // 2
        glyphs.append((ch, img, gw, gh, xoffset))

    # Pack horizontally into one sprite sheet
    spacing = 2
    atlas_w = sum(g[2] + spacing for g in glyphs) + spacing
    atlas_h = glyph_h + 2 * spacing
    atlas = Image.new("L", (atlas_w, atlas_h), 0)

    lines = [
        f'info face="MartianMono" size={sz} bold=1 italic=0 charset="" unicode=1 stretchH=100 smooth=1 aa=1 padding=0,0,0,0 spacing=1,1 outline={stroke_w if outline else 0}',
        f"common lineHeight={glyph_h} base={glyph_h} scaleW={atlas_w} scaleH={atlas_h} pages=1 packed=0",
        f'page id=0 file="{name}.png"',
        f"chars count={len(glyphs)}",
    ]

    cur_x = spacing
    for ch, img, gw, gh, xoffset in glyphs:
        atlas.paste(img, (cur_x, spacing))
        lines.append(
            f"char id={ord(ch)} x={cur_x} y={spacing} width={gw} height={gh} xoffset={xoffset} yoffset=0 xadvance={xadvance} page=0 chnl=15"
        )
        cur_x += gw + spacing

    png_path = out_dir / f"{name}.png"
    fnt_path = out_dir / f"{name}.fnt"
    atlas.save(png_path, optimize=True)
    fnt_path.write_text("\n".join(lines) + "\n", encoding="utf-8")
    print(f"Generated {fnt_path.name}: size={sz}px, cell={xadvance}px, h={glyph_h}px, atlas={atlas_w}x{atlas_h}")


def main() -> None:
    repo_root = Path(__file__).resolve().parents[1]
    out_dir = repo_root / "resources" / "fonts"
    out_dir.mkdir(parents=True, exist_ok=True)

    with tempfile.TemporaryDirectory() as tmp:
        if len(sys.argv) > 1 and os.path.exists(sys.argv[1]):
            var_ttf = sys.argv[1]
        else:
            var_ttf = os.path.join(tmp, "MartianMono.ttf")
            print(f"Downloading Martian Mono TTF from {TTF_URL}...")
            urllib.request.urlretrieve(TTF_URL, var_ttf)

        ofl_path = out_dir / "OFL.txt"
        if not ofl_path.exists():
            try:
                urllib.request.urlretrieve(OFL_URL, ofl_path)
            except Exception as e:
                print(f"Warning: could not download OFL.txt: {e}")

        inst_ttf = os.path.join(tmp, "MartianMono-112.5-700.ttf")
        tt = TTFont(var_ttf)
        instantiateVariableFont(tt, {"wdth": 112.5, "wght": 700}, inplace=True)
        tt.save(inst_ttf)

        # Awake: 4 * 85 + 30 = 370 px
        generate_bmfont(inst_ttf, out_dir, "martian_awake", target_cell_w=85.0, outline=False)
        # AOD: 4 * 91.5 + 34 = 400 px
        generate_bmfont(inst_ttf, out_dir, "martian_aod", target_cell_w=91.5, outline=True, stroke_w=3)


if __name__ == "__main__":
    main()
