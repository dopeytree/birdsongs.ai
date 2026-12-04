#!/usr/bin/env python3
"""Generate the Northern Cardinal standalone logo and platform app icons.

Renders the etched Northern Cardinal (assets/app/cardinal.png) onto the
app's warm paper background (#EEE5CE) for:
  - assets/app/logo.png (1024x1024 opaque RGB)
  - ios/Runner/Assets.xcassets/AppIcon.appiconset/
  - macos/Runner/Assets.xcassets/AppIcon.appiconset/
  - android/app/src/main/res/mipmap-*/ic_launcher.png
"""

from pathlib import Path

from PIL import Image, ImageDraw, ImageFilter

ROOT = Path(__file__).resolve().parent.parent
SOURCE = ROOT / "assets/app/cardinal.png"
PAPER = (0xEE, 0xE5, 0xCE)


def _scale_cardinal(cardinal: Image.Image, target_span: int) -> Image.Image:
    """Scale cardinal preserving aspect ratio so its max dimension equals target_span."""
    w, h = cardinal.size
    scale = target_span / max(w, h)
    new_size = (max(1, round(w * scale)), max(1, round(h * scale)))
    return cardinal.resize(new_size, Image.Resampling.LANCZOS)


def render_square_icon(
    cardinal: Image.Image, size: int = 1024, fill_ratio: float = 0.82
) -> Image.Image:
    """Render opaque RGB square icon with cardinal centered on warm paper."""
    canvas = Image.new("RGBA", (size, size), (*PAPER, 255))
    bird = _scale_cardinal(cardinal, max(1, round(size * fill_ratio)))
    x = (size - bird.width) // 2
    y = (size - bird.height) // 2
    canvas.alpha_composite(bird, dest=(x, y))
    return canvas.convert("RGB")


def _rounded_rect_mask(
    canvas_size: int, box: tuple[int, int, int, int], radius: int, scale: int = 4
) -> Image.Image:
    """Create an anti-aliased L-mode rounded-rectangle mask via supersampling."""
    hi_size = canvas_size * scale
    hi_box = tuple(v * scale for v in box)
    mask = Image.new("L", (hi_size, hi_size), 0)
    draw = ImageDraw.Draw(mask)
    draw.rounded_rectangle(hi_box, radius=radius * scale, fill=255)
    return mask.resize((canvas_size, canvas_size), Image.Resampling.LANCZOS)


def render_macos_icon(cardinal: Image.Image, size: int = 1024) -> Image.Image:
    """Render RGBA macOS HIG rounded-square icon with soft shadow and warm paper plate."""
    base = 1024
    margin = 100
    plate_size = base - 2 * margin  # 824x824
    radius = 185
    box = (margin, margin, margin + plate_size, margin + plate_size)

    canvas = Image.new("RGBA", (base, base), (0, 0, 0, 0))

    # Soft drop shadow offset downwards.
    shadow = Image.new("RGBA", (base, base), (0, 0, 0, 0))
    shadow_draw = ImageDraw.Draw(shadow)
    shadow_box = (box[0], box[1] + 12, box[2], box[3] + 12)
    shadow_draw.rounded_rectangle(shadow_box, radius=radius, fill=(40, 32, 20, 64))
    shadow = shadow.filter(ImageFilter.GaussianBlur(18))
    canvas.alpha_composite(shadow)

    # Warm paper plate with subtle 1px inner highlight/edge.
    plate = Image.new("RGBA", (base, base), (*PAPER, 255))
    edge_draw = ImageDraw.Draw(plate)
    edge_draw.rounded_rectangle(
        box, radius=radius, outline=(255, 251, 240, 140), width=2
    )
    mask = _rounded_rect_mask(base, box, radius=radius, scale=4)
    plate_masked = Image.new("RGBA", (base, base), (0, 0, 0, 0))
    plate_masked.paste(plate, (0, 0), mask)

    bird = _scale_cardinal(cardinal, round(plate_size * 0.80))
    bx = (base - bird.width) // 2
    by = (base - bird.height) // 2
    plate_masked.alpha_composite(bird, dest=(bx, by))
    # Re-apply mask cleanly in case anything extends near edges.
    plate_final = Image.new("RGBA", (base, base), (0, 0, 0, 0))
    plate_final.paste(plate_masked, (0, 0), mask)

    canvas.alpha_composite(plate_final)
    if size != base:
        return canvas.resize((size, size), Image.Resampling.LANCZOS)
    return canvas


def main() -> None:
    with Image.open(SOURCE) as raw:
        rgba = raw.convert("RGBA")
        bbox = rgba.getbbox()
        cardinal = rgba.crop(bbox) if bbox else rgba

    # 1. Standalone logo
    logo_path = ROOT / "assets/app/logo.png"
    master_square = render_square_icon(cardinal, size=1024, fill_ratio=0.82)
    master_square.save(logo_path, format="PNG")
    print(f"wrote {logo_path.relative_to(ROOT)}")

    # 2. iOS AppIcon
    ios_dir = ROOT / "ios/Runner/Assets.xcassets/AppIcon.appiconset"
    ios_specs = [
        ("Icon-App-20x20@1x.png", 20),
        ("Icon-App-20x20@2x.png", 40),
        ("Icon-App-20x20@3x.png", 60),
        ("Icon-App-29x29@1x.png", 29),
        ("Icon-App-29x29@2x.png", 58),
        ("Icon-App-29x29@3x.png", 87),
        ("Icon-App-40x40@1x.png", 40),
        ("Icon-App-40x40@2x.png", 80),
        ("Icon-App-40x40@3x.png", 120),
        ("Icon-App-60x60@2x.png", 120),
        ("Icon-App-60x60@3x.png", 180),
        ("Icon-App-76x76@1x.png", 76),
        ("Icon-App-76x76@2x.png", 152),
        ("Icon-App-83.5x83.5@2x.png", 167),
        ("Icon-App-1024x1024@1x.png", 1024),
    ]
    for filename, sz in ios_specs:
        img = (
            master_square
            if sz == 1024
            else master_square.resize((sz, sz), Image.Resampling.LANCZOS)
        )
        out = ios_dir / filename
        img.save(out, format="PNG")
        print(f"wrote {out.relative_to(ROOT)}")

    # 3. macOS AppIcon
    macos_dir = ROOT / "macos/Runner/Assets.xcassets/AppIcon.appiconset"
    master_mac = render_macos_icon(cardinal, size=1024)
    macos_specs = [
        ("app_icon_16.png", 16),
        ("app_icon_32.png", 32),
        ("app_icon_64.png", 64),
        ("app_icon_128.png", 128),
        ("app_icon_256.png", 256),
        ("app_icon_512.png", 512),
        ("app_icon_1024.png", 1024),
    ]
    for filename, sz in macos_specs:
        img = (
            master_mac
            if sz == 1024
            else master_mac.resize((sz, sz), Image.Resampling.LANCZOS)
        )
        out = macos_dir / filename
        img.save(out, format="PNG")
        print(f"wrote {out.relative_to(ROOT)}")

    # 4. Android mipmaps
    android_master = render_square_icon(cardinal, size=1024, fill_ratio=0.76)
    android_specs = [
        ("mipmap-mdpi", 48),
        ("mipmap-hdpi", 72),
        ("mipmap-xhdpi", 96),
        ("mipmap-xxhdpi", 144),
        ("mipmap-xxxhdpi", 192),
    ]
    for folder, sz in android_specs:
        out = ROOT / f"android/app/src/main/res/{folder}/ic_launcher.png"
        out.parent.mkdir(parents=True, exist_ok=True)
        android_master.resize((sz, sz), Image.Resampling.LANCZOS).save(out, format="PNG")
        print(f"wrote {out.relative_to(ROOT)}")


if __name__ == "__main__":
    main()
