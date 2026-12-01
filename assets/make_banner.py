"""Draws assets/banner.png (1200x300): the logo, the name and one line of what the addon
does, for the top of the CurseForge description. Needs Pillow. Run: python3 assets/make_banner.py"""
from pathlib import Path

from PIL import Image, ImageDraw, ImageFont

OUT = Path(__file__).resolve().parent
W, H, S = 1200, 300, 2  # S: supersampling factor for smooth edges
BOLD = "/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf"
REGULAR = "/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf"
GREEN, PARCHMENT, MUTED = (84, 227, 59, 255), (232, 208, 160, 255), (170, 196, 204, 255)
CHIPS = ["Ask an AI", "Routes", "Loot advice", "Reminders", "Group tools", "Slow addons"]


def main():
    img = Image.new("RGBA", (W * S, H * S), (13, 33, 43, 255))
    d = ImageDraw.Draw(img)
    d.rounded_rectangle([8 * S, 8 * S, (W - 8) * S, (H - 8) * S], radius=28 * S, fill=(22, 52, 64, 255))
    # A dotted trail across the banner, like the one on the logo's map.
    for i in range(34):
        x = 330 + i * 26
        y = 262 + (6 if i % 2 else 0)
        d.ellipse([(x - 3) * S, (y - 3) * S, (x + 3) * S, (y + 3) * S], fill=(46, 92, 108, 255))

    logo = Image.open(OUT / "logo.png").convert("RGBA").resize((232 * S, 232 * S), Image.LANCZOS)
    img.alpha_composite(logo, (38 * S, 34 * S))

    d.text((306 * S, 44 * S), "TrailScout", font=ImageFont.truetype(BOLD, 78 * S), fill=PARCHMENT)
    d.text((310 * S, 142 * S), "Your character, ready for an AI to plan your next steps",
           font=ImageFont.truetype(REGULAR, 27 * S), fill=MUTED)

    font = ImageFont.truetype(BOLD, 17 * S)
    x = 310
    for chip in CHIPS:
        width = d.textlength(chip, font=font) / S
        d.rounded_rectangle([x * S, 196 * S, (x + width + 26) * S, 232 * S], radius=18 * S,
                            fill=(13, 33, 43, 255), outline=GREEN, width=2 * S)
        d.text(((x + 13) * S, 203 * S), chip, font=font, fill=GREEN)
        x += width + 38
    assert x <= W - 20, f"chips run past the banner: {x}"

    img.resize((W, H), Image.LANCZOS).convert("RGB").save(OUT / "banner.png", optimize=True)
    print(f"wrote {OUT / 'banner.png'}")


if __name__ == "__main__":
    main()
