#!/usr/bin/env python3
"""guoguo icon: LinaBell avatar only (no LC frame) + version label at top-right.

Usage: guoguo-icon.py <label>   e.g. guoguo-icon.py Guo-3
Regenerates AppIcon (all appearances) from tools/guoguo-icon-base.png
(avatar on soft-pink gradient, no LC elements).
Label: cream pill, rose-pink text, soft-pink border (harmonizes with avatar).
Bump the label every build (Guo-3, Guo-4, ...) alongside LCGuoguoVersion.
"""
import sys
from pathlib import Path
from PIL import Image, ImageDraw, ImageFont, ImageFilter

label = sys.argv[1] if len(sys.argv) > 1 else "Guo-3"
root = Path(__file__).resolve().parent.parent
base = Image.open(root / "tools/guoguo-icon-base.png").convert("RGB").resize((1024, 1024))

# soft shadow for the pill
shadow = Image.new("RGBA", (1024, 1024), (0, 0, 0, 0))
sd = ImageDraw.Draw(shadow)
font = ImageFont.truetype("/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf", 84)
tw = sd.textlength(label, font=font)
pad_x, pill_h, margin = 44, 122, 28
x1, y0 = 1024 - margin, margin
x0, y1 = x1 - tw - pad_x * 2, y0 + pill_h
sd.rounded_rectangle([x0, y0 + 8, x1, y1 + 8], radius=pill_h // 2, fill=(214, 110, 150, 110))
shadow = shadow.filter(ImageFilter.GaussianBlur(10))
base = Image.alpha_composite(base.convert("RGBA"), shadow).convert("RGB")

d = ImageDraw.Draw(base)
d.rounded_rectangle([x0, y0, x1, y1], radius=pill_h // 2,
                    fill=(255, 249, 242), outline=(247, 184, 207), width=6)
d.text((x0 + pad_x, y0 + (pill_h - 84) / 2 - 5), label, font=font, fill=(217, 79, 126))

icon_dir = root / "Resources/Assets.xcassets/AppIcon.appiconset"
for name in ("AppIcon1024.png", "AppIconDark1024.png", "AppIconDark1024 1.png"):
    base.save(icon_dir / name, optimize=True)
out = Path.home() / "workspace/your_files" / f"LC-icon-{label}.png"
base.save(out, optimize=True)
print(out)
