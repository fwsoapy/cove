#!/usr/bin/env python3
"""Contact sheets of the audit pictures: 20 to a page, each with its name. Needs Pillow (CI only)."""
import sys
from pathlib import Path
from PIL import Image, ImageDraw

src = Path(sys.argv[1])
files = sorted(f for f in src.glob("*.png") if not f.name.startswith(("contact", "_")))
W, H, COLS, PER = 480, 300, 4, 20
for page in range(0, len(files), PER):
    group = files[page:page + PER]
    rows = (len(group) + COLS - 1) // COLS
    sheet = Image.new("RGB", (COLS * W, rows * (H + 28)), (24, 28, 36))
    d = ImageDraw.Draw(sheet)
    for i, f in enumerate(group):
        im = Image.open(f).convert("RGB")
        im.thumbnail((W - 8, H - 8))
        x, y = i % COLS * W, i // COLS * (H + 28)
        sheet.paste(im, (x + 4, y + 4))
        d.text((x + 6, y + H + 6), f.stem, fill=(230, 237, 247))
    sheet.save(src / f"contact-{page // PER + 1:02d}.png")
print(len(files), "pictures")
