#!/usr/bin/env python3
"""
High-precision macOS 26 Liquid Glass App Icon Generator for Bilidown Mac.
Generates three cohesive variants (Default, Dark, Transparent/Clear) using
analytic SDF superellipse geometry, Fresnel glass rim highlights, and
layered optical shadows.
"""
from __future__ import annotations

import math
import shutil
import subprocess
import tempfile
from pathlib import Path

import numpy as np
from PIL import Image, ImageDraw, ImageFilter, ImageFont


ROOT_DIR = Path(__file__).resolve().parents[1]
ASSETS_DIR = ROOT_DIR / "Assets"
SIZE = 1024
WORK_SIZE = 1024  # Analytic SDF antialiasing gives sub-pixel smooth edges at 1024x1024


# ---------------------------------------------------------------------------
# Analytic Signed Distance Field (SDF) Primitives
# ---------------------------------------------------------------------------


def make_grid(size: int) -> tuple[np.ndarray, np.ndarray]:
    coords = np.arange(size, dtype=np.float32) + 0.5
    yy, xx = np.meshgrid(coords, coords, indexing="ij")
    return xx, yy


def smooth_alpha(sdf: np.ndarray, aa_width: float = 1.25) -> np.ndarray:
    """Convert signed distance (< 0 inside) to smooth [0, 1] coverage mask."""
    return np.clip(0.5 - sdf / aa_width, 0.0, 1.0)


def sdf_superellipse(
    xx: np.ndarray,
    yy: np.ndarray,
    cx: float,
    cy: float,
    rx: float,
    ry: float,
    n: float = 4.6,
) -> np.ndarray:
    """True Apple continuous squircle (superellipse) approximate Euclidean SDF."""
    dx = np.abs(xx - cx) / rx
    dy = np.abs(yy - cy) / ry
    # Numerically safe Lp norm
    eps = 1e-7
    p = np.power(np.power(dx + eps, n) + np.power(dy + eps, n), 1.0 / n)
    # Approximate Euclidean gradient scale for clean constant-width AA and rims
    gx = np.power(dx + eps, n - 1.0) / rx
    gy = np.power(dy + eps, n - 1.0) / ry
    grad = np.power(np.power(dx + eps, n) + np.power(dy + eps, n), (1.0 / n) - 1.0) * np.sqrt(gx * gx + gy * gy)
    grad = np.maximum(grad, 1e-5)
    return (p - 1.0) / grad


def sdf_rounded_box(
    xx: np.ndarray,
    yy: np.ndarray,
    cx: float,
    cy: float,
    hx: float,
    hy: float,
    r: float,
) -> np.ndarray:
    qx = np.abs(xx - cx) - (hx - r)
    qy = np.abs(yy - cy) - (hy - r)
    outside = np.sqrt(np.maximum(qx, 0.0) ** 2 + np.maximum(qy, 0.0) ** 2)
    inside = np.minimum(np.maximum(qx, qy), 0.0)
    return outside + inside - r


def sdf_segment(
    xx: np.ndarray,
    yy: np.ndarray,
    ax: float,
    ay: float,
    bx: float,
    by: float,
    radius: float,
) -> np.ndarray:
    pax = xx - ax
    pay = yy - ay
    bax = bx - ax
    bay = by - ay
    h = np.clip((pax * bax + pay * bay) / (bax * bax + bay * bay + 1e-8), 0.0, 1.0)
    dx = pax - bax * h
    dy = pay - bay * h
    return np.sqrt(dx * dx + dy * dy) - radius


def smin(a: np.ndarray, b: np.ndarray, k: float) -> np.ndarray:
    """Polynomial smooth minimum for fluid organic junctions."""
    h = np.clip(0.5 + 0.5 * (b - a) / k, 0.0, 1.0)
    return b * (1.0 - h) + a * h - k * h * (1.0 - h)


# ---------------------------------------------------------------------------
# Layer Compositing & Lighting Helpers
# ---------------------------------------------------------------------------


def rgba_from_arrays(rgb: np.ndarray, alpha: np.ndarray) -> Image.Image:
    out = np.zeros((rgb.shape[0], rgb.shape[1], 4), dtype=np.uint8)
    out[..., :3] = np.clip(rgb, 0.0, 255.0).astype(np.uint8)
    out[..., 3] = np.clip(alpha * 255.0, 0.0, 255.0).astype(np.uint8)
    return Image.fromarray(out, mode="RGBA")


def vertical_gradient_rgb(
    yy: np.ndarray,
    y0: float,
    y1: float,
    c0: tuple[float, float, float],
    c1: tuple[float, float, float],
    c2: tuple[float, float, float] | None = None,
) -> np.ndarray:
    t = np.clip((yy - y0) / max(y1 - y0, 1.0), 0.0, 1.0)
    if c2 is None:
        rgb = np.empty((yy.shape[0], yy.shape[1], 3), dtype=np.float32)
        for ch in range(3):
            rgb[..., ch] = c0[ch] * (1.0 - t) + c1[ch] * t
        return rgb
    rgb = np.empty((yy.shape[0], yy.shape[1], 3), dtype=np.float32)
    t1 = np.clip(t * 2.0, 0.0, 1.0)
    t2 = np.clip((t - 0.5) * 2.0, 0.0, 1.0)
    mask = t < 0.5
    for ch in range(3):
        first = c0[ch] * (1.0 - t1) + c1[ch] * t1
        second = c1[ch] * (1.0 - t2) + c2[ch] * t2
        rgb[..., ch] = np.where(mask, first, second)
    return rgb


def radial_glow(
    xx: np.ndarray,
    yy: np.ndarray,
    cx: float,
    cy: float,
    radius: float,
    color: tuple[float, float, float],
    intensity: float,
    power: float = 2.0,
) -> tuple[np.ndarray, np.ndarray]:
    dist = np.sqrt((xx - cx) ** 2 + (yy - cy) ** 2) / max(radius, 1.0)
    falloff = np.power(np.clip(1.0 - dist, 0.0, 1.0), power) * intensity
    rgb = np.broadcast_to(np.array(color, dtype=np.float32), (xx.shape[0], xx.shape[1], 3)).copy()
    return rgb, falloff


def drop_shadow_from_alpha(
    alpha: np.ndarray,
    color: tuple[int, int, int],
    opacity: float,
    blur_radius: float,
    offset_x: int,
    offset_y: int,
) -> Image.Image:
    mask = Image.fromarray(np.clip(alpha * 255.0, 0.0, 255.0).astype(np.uint8), mode="L")
    blurred = mask.filter(ImageFilter.GaussianBlur(radius=blur_radius))
    blurred_arr = (np.asarray(blurred, dtype=np.float32) / 255.0) * opacity
    shadow = Image.new("RGBA", mask.size, (0, 0, 0, 0))
    rgb = np.broadcast_to(np.array(color, dtype=np.float32), (mask.size[1], mask.size[0], 3)).copy()
    layer = rgba_from_arrays(rgb, blurred_arr)
    shadow.alpha_composite(layer, (offset_x, offset_y))
    return shadow


def fresnel_rim_layer(
    sdf: np.ndarray,
    xx: np.ndarray,
    yy: np.ndarray,
    cx: float,
    cy: float,
    rim_width: float,
    top_color: tuple[float, float, float],
    top_alpha: float,
    bottom_alpha: float,
    diagonal_boost: float = 0.55,
) -> Image.Image:
    """
    Create a macOS 26 Tahoe Liquid Glass directional Fresnel rim highlight:
    strongest along the top-left and bottom-right specular arcs.
    """
    inside = smooth_alpha(sdf, 1.25)
    inner_edge = smooth_alpha(sdf + rim_width, 1.5)
    ring = np.clip(inside - inner_edge, 0.0, 1.0)

    angle = np.arctan2(yy - cy, xx - cx)
    # Peak specular light at top-left (-3*pi/4) and soft counter-refraction at bottom-right (pi/4)
    tl_light = np.power(np.clip(np.cos(angle + 0.72 * math.pi), 0.0, 1.0), 1.6)
    br_light = np.power(np.clip(np.cos(angle - 0.28 * math.pi), 0.0, 1.0), 2.2) * diagonal_boost
    top_bias = np.clip(0.5 - (yy - cy) / 900.0, 0.0, 1.0)

    intensity = bottom_alpha + (top_alpha - bottom_alpha) * np.clip(tl_light * 0.85 + top_bias * 0.45 + br_light, 0.0, 1.0)
    rgb = np.broadcast_to(np.array(top_color, dtype=np.float32), (xx.shape[0], xx.shape[1], 3)).copy()
    return rgba_from_arrays(rgb, ring * intensity)


# ---------------------------------------------------------------------------
# Icon Variant Definitions
# ---------------------------------------------------------------------------


VARIANTS = {
    "AppIcon": {
        "mode": "default",
        # Luminous frosted pearl-sky Liquid Glass tile
        "tile_colors": ((248, 252, 255), (224, 240, 255), (194, 224, 255)),
        "tile_alpha": 1.0,
        "tile_shadow_color": (16, 62, 130),
        "tile_shadow_alpha": 0.24,
        "ambient_glow_color": (64, 168, 255),
        "ambient_glow_alpha": 0.22,
        "rim_top_alpha": 0.96,
        "rim_bottom_alpha": 0.32,
        "outer_stroke_color": (168, 200, 236),
        "outer_stroke_alpha": 0.48,
        # Inner floating frosted video-screen glass plate
        "plate_colors": ((255, 255, 255), (240, 247, 255)),
        "plate_alpha": 0.80,
        "plate_shadow_color": (18, 72, 150),
        "plate_shadow_alpha": 0.16,
        "plate_rim_alpha": 0.96,
        # Vibrant Apple Azure -> Bilibili Sky Cyan sculpted arrow
        "arrow_colors": ((56, 194, 255), (14, 132, 255), (0, 92, 235)),
        "arrow_alpha": 0.98,
        "arrow_shadow_color": (0, 86, 214),
        "arrow_shadow_alpha": 0.32,
        "arrow_sheen_alpha": 0.42,
        # Sleek glass receiver dock bar
        "dock_colors": ((46, 178, 255), (4, 114, 248)),
        "dock_alpha": 0.96,
        "dock_shadow_color": (0, 82, 205),
        "dock_shadow_alpha": 0.26,
        "dock_sheen_alpha": 0.45,
        # Subtle corner video-play dot accent
        "dot_color": (255, 108, 154),
        "dot_alpha": 0.92,
    },
    "AppIconDark": {
        "mode": "dark",
        # Deep midnight obsidian-indigo Liquid Glass tile
        "tile_colors": ((42, 52, 72), (19, 25, 39), (10, 14, 24)),
        "tile_alpha": 1.0,
        "tile_shadow_color": (0, 12, 34),
        "tile_shadow_alpha": 0.44,
        "ambient_glow_color": (48, 158, 255),
        "ambient_glow_alpha": 0.26,
        "rim_top_alpha": 0.48,
        "rim_bottom_alpha": 0.12,
        "outer_stroke_color": (128, 168, 224),
        "outer_stroke_alpha": 0.28,
        # Inner dark smoked glass video-screen plate
        "plate_colors": ((68, 84, 112), (28, 37, 56)),
        "plate_alpha": 0.56,
        "plate_shadow_color": (0, 8, 26),
        "plate_shadow_alpha": 0.42,
        "plate_rim_alpha": 0.36,
        # Electric luminous cyan -> azure sculpted arrow
        "arrow_colors": ((118, 224, 255), (44, 166, 255), (18, 112, 255)),
        "arrow_alpha": 1.0,
        "arrow_shadow_color": (14, 132, 255),
        "arrow_shadow_alpha": 0.42,
        "arrow_sheen_alpha": 0.46,
        # Glowing cyan-blue glass dock bar
        "dock_colors": ((104, 214, 255), (28, 134, 255)),
        "dock_alpha": 0.98,
        "dock_shadow_color": (14, 132, 255),
        "dock_shadow_alpha": 0.36,
        "dock_sheen_alpha": 0.42,
        # Subtle luminous Bilibili-coral indicator dot
        "dot_color": (255, 118, 162),
        "dot_alpha": 0.96,
    },
    "AppIconTransparent": {
        "mode": "transparent",
        # True macOS 26 Tahoe Clear / Liquid Glass translucent crystal tile
        "tile_colors": ((255, 255, 255), (236, 244, 252), (206, 222, 240)),
        "tile_alpha": 0.28,
        "tile_shadow_color": (10, 28, 52),
        "tile_shadow_alpha": 0.20,
        "ambient_glow_color": (255, 255, 255),
        "ambient_glow_alpha": 0.24,
        "rim_top_alpha": 0.94,
        "rim_bottom_alpha": 0.36,
        "outer_stroke_color": (255, 255, 255),
        "outer_stroke_alpha": 0.62,
        # Translucent frosted crystal inner glass plate
        "plate_colors": ((255, 255, 255), (234, 244, 255)),
        "plate_alpha": 0.20,
        "plate_shadow_color": (10, 28, 56),
        "plate_shadow_alpha": 0.14,
        "plate_rim_alpha": 0.78,
        # Pure luminous crystal-white / ice-silver sculpted arrow
        "arrow_colors": ((255, 255, 255), (242, 248, 255), (218, 232, 248)),
        "arrow_alpha": 0.94,
        "arrow_shadow_color": (12, 34, 68),
        "arrow_shadow_alpha": 0.26,
        "arrow_sheen_alpha": 0.55,
        # Crystal-frosted glass dock bar
        "dock_colors": ((255, 255, 255), (228, 240, 252)),
        "dock_alpha": 0.90,
        "dock_shadow_color": (12, 34, 68),
        "dock_shadow_alpha": 0.22,
        "dock_sheen_alpha": 0.50,
        # Subtle frosted crystal indicator dot
        "dot_color": (255, 255, 255),
        "dot_alpha": 0.80,
    },
}


def render_icon(config: dict[str, object]) -> Image.Image:
    xx, yy = make_grid(WORK_SIZE)
    cx, cy = WORK_SIZE / 2.0, WORK_SIZE / 2.0
    canvas = Image.new("RGBA", (WORK_SIZE, WORK_SIZE), (0, 0, 0, 0))

    # 1. Outer Apple macOS 26 Continuous Squircle Tile (824x824 inside 1024x1024)
    tile_sdf = sdf_superellipse(xx, yy, cx, cy, 412.0, 412.0, n=4.6)
    tile_mask = smooth_alpha(tile_sdf, 1.35)

    # Soft macOS ambient drop shadow
    canvas.alpha_composite(
        drop_shadow_from_alpha(
            tile_mask,
            config["tile_shadow_color"],
            config["tile_shadow_alpha"],
            blur_radius=28.0,
            offset_x=0,
            offset_y=20,
        )
    )

    # Base tile gradient
    c0, c1, c2 = config["tile_colors"]
    tile_rgb = vertical_gradient_rgb(yy, 100.0, 924.0, c0, c1, c2)
    tile_layer = rgba_from_arrays(tile_rgb, tile_mask * config["tile_alpha"])
    canvas.alpha_composite(tile_layer)

    # Atmospheric internal refraction glow (top-center & bottom-center caustic)
    glow_rgb, glow_a = radial_glow(
        xx, yy, cx, 230.0, 520.0, config["ambient_glow_color"], config["ambient_glow_alpha"], power=1.8
    )
    canvas.alpha_composite(rgba_from_arrays(glow_rgb, glow_a * tile_mask))

    caustic_rgb, caustic_a = radial_glow(
        xx, yy, cx, 840.0, 380.0, (255, 255, 255), 0.16 if config["mode"] != "dark" else 0.08, power=2.2
    )
    canvas.alpha_composite(rgba_from_arrays(caustic_rgb, caustic_a * tile_mask))

    # Soft continuous top-left atmospheric light wash (no harsh curved gloss band)
    wash_rgb, wash_a = radial_glow(
        xx,
        yy,
        340.0,
        180.0,
        680.0,
        (255, 255, 255),
        0.24 if config["mode"] == "transparent" else (0.12 if config["mode"] == "dark" else 0.34),
        power=2.1,
    )
    canvas.alpha_composite(rgba_from_arrays(wash_rgb, wash_a * tile_mask))

    # Directional Fresnel rim light + crisp outer hairline
    canvas.alpha_composite(
        fresnel_rim_layer(
            tile_sdf,
            xx,
            yy,
            cx,
            cy,
            rim_width=9.5,
            top_color=(255, 255, 255),
            top_alpha=config["rim_top_alpha"],
            bottom_alpha=config["rim_bottom_alpha"],
        )
    )
    outer_ring = np.clip(smooth_alpha(tile_sdf, 1.2) - smooth_alpha(tile_sdf + 2.2, 1.2), 0.0, 1.0)
    stroke_rgb = np.broadcast_to(
        np.array(config["outer_stroke_color"], dtype=np.float32), (WORK_SIZE, WORK_SIZE, 3)
    ).copy()
    canvas.alpha_composite(rgba_from_arrays(stroke_rgb, outer_ring * config["outer_stroke_alpha"]))

    # 2. Inner Floating Frosted Glass Video-Screen Plate (concentric squircle stage)
    plate_cy = 516.0
    plate_sdf = sdf_superellipse(xx, yy, cx, plate_cy, 294.0, 252.0, n=4.4)
    plate_mask = smooth_alpha(plate_sdf, 1.35)

    canvas.alpha_composite(
        drop_shadow_from_alpha(
            plate_mask,
            config["plate_shadow_color"],
            config["plate_shadow_alpha"],
            blur_radius=24.0,
            offset_x=0,
            offset_y=16,
        )
    )

    p0, p1 = config["plate_colors"]
    plate_rgb = vertical_gradient_rgb(yy, plate_cy - 252.0, plate_cy + 252.0, p0, p1)
    canvas.alpha_composite(rgba_from_arrays(plate_rgb, plate_mask * config["plate_alpha"]))
    canvas.alpha_composite(
        fresnel_rim_layer(
            plate_sdf,
            xx,
            yy,
            cx,
            plate_cy,
            rim_width=5.5,
            top_color=(255, 255, 255),
            top_alpha=config["plate_rim_alpha"],
            bottom_alpha=config["plate_rim_alpha"] * 0.25,
        )
    )

    # Tiny signature luminous status/recording dot in upper-right corner of the video plate
    dot_sdf = np.sqrt((xx - 732.0) ** 2 + (yy - 336.0) ** 2) - 18.0
    dot_mask = smooth_alpha(dot_sdf, 1.25)
    dot_glow_rgb, dot_glow_a = radial_glow(xx, yy, 732.0, 336.0, 56.0, config["dot_color"], 0.34, power=2.0)
    canvas.alpha_composite(rgba_from_arrays(dot_glow_rgb, dot_glow_a * plate_mask))
    dot_rgb = np.broadcast_to(np.array(config["dot_color"], dtype=np.float32), (WORK_SIZE, WORK_SIZE, 3)).copy()
    canvas.alpha_composite(rgba_from_arrays(dot_rgb, dot_mask * config["dot_alpha"]))

    # 3. Sculptural Liquid Glass Download Arrow (smooth union of stem + wide chevron)
    stem_sdf = sdf_segment(xx, yy, cx, 326.0, cx, 578.0, radius=42.0)
    left_arm_sdf = sdf_segment(xx, yy, cx - 122.0, 474.0, cx, 594.0, radius=40.0)
    right_arm_sdf = sdf_segment(xx, yy, cx + 122.0, 474.0, cx, 594.0, radius=40.0)
    chevron_sdf = smin(left_arm_sdf, right_arm_sdf, k=16.0)
    arrow_sdf = smin(stem_sdf, chevron_sdf, k=14.0)
    arrow_mask = smooth_alpha(arrow_sdf, 1.35)

    # Colored ambient drop shadow for floating depth
    canvas.alpha_composite(
        drop_shadow_from_alpha(
            arrow_mask,
            config["arrow_shadow_color"],
            config["arrow_shadow_alpha"],
            blur_radius=20.0,
            offset_x=0,
            offset_y=16,
        )
    )

    a0, a1, a2 = config["arrow_colors"]
    arrow_rgb = vertical_gradient_rgb(yy, 284.0, 634.0, a0, a1, a2)
    canvas.alpha_composite(rgba_from_arrays(arrow_rgb, arrow_mask * config["arrow_alpha"]))

    # Sculptural internal top-left specular highlight on the arrow
    arrow_inner = smooth_alpha(arrow_sdf + 12.0, 14.0)
    arrow_spec_grad = np.clip(1.0 - (yy - 290.0) / 300.0, 0.0, 1.0) ** 1.5
    white_rgb = np.full((WORK_SIZE, WORK_SIZE, 3), 255.0, dtype=np.float32)
    canvas.alpha_composite(
        rgba_from_arrays(white_rgb, arrow_inner * arrow_mask * arrow_spec_grad * config["arrow_sheen_alpha"])
    )
    canvas.alpha_composite(
        fresnel_rim_layer(
            arrow_sdf,
            xx,
            yy,
            cx,
            460.0,
            rim_width=4.0,
            top_color=(255, 255, 255),
            top_alpha=0.72,
            bottom_alpha=0.14,
        )
    )

    # 4. Sleek Symmetric Glass Receiver Dock Capsule (below arrow tip)
    dock_cy = 678.0
    dock_sdf = sdf_rounded_box(xx, yy, cx, dock_cy, hx=178.0, hy=27.0, r=27.0)
    dock_mask = smooth_alpha(dock_sdf, 1.35)

    canvas.alpha_composite(
        drop_shadow_from_alpha(
            dock_mask,
            config["dock_shadow_color"],
            config["dock_shadow_alpha"],
            blur_radius=16.0,
            offset_x=0,
            offset_y=12,
        )
    )

    d0, d1 = config["dock_colors"]
    dock_rgb = vertical_gradient_rgb(yy, dock_cy - 27.0, dock_cy + 27.0, d0, d1)
    canvas.alpha_composite(rgba_from_arrays(dock_rgb, dock_mask * config["dock_alpha"]))

    # Top luminous specular edge on receiver bar
    dock_spec = smooth_alpha(dock_sdf + 6.0, 7.0) * np.clip(1.0 - (yy - (dock_cy - 27.0)) / 32.0, 0.0, 1.0)
    canvas.alpha_composite(rgba_from_arrays(white_rgb, dock_spec * dock_mask * config["dock_sheen_alpha"]))
    canvas.alpha_composite(
        fresnel_rim_layer(
            dock_sdf,
            xx,
            yy,
            cx,
            dock_cy,
            rim_width=3.5,
            top_color=(255, 255, 255),
            top_alpha=0.75,
            bottom_alpha=0.15,
        )
    )

    return canvas


def make_icns(png_path: Path, icns_path: Path) -> None:
    with tempfile.TemporaryDirectory(prefix="bilidown-iconset-") as temporary:
        iconset = Path(temporary) / "AppIcon.iconset"
        iconset.mkdir()
        sizes = [
            (16, "icon_16x16.png"),
            (32, "icon_16x16@2x.png"),
            (32, "icon_32x32.png"),
            (64, "icon_32x32@2x.png"),
            (128, "icon_128x128.png"),
            (256, "icon_128x128@2x.png"),
            (256, "icon_256x256.png"),
            (512, "icon_256x256@2x.png"),
            (512, "icon_512x512.png"),
            (1024, "icon_512x512@2x.png"),
        ]
        for size, filename in sizes:
            output = iconset / filename
            subprocess.run(
                ["sips", "-z", str(size), str(size), str(png_path), "--out", str(output)],
                check=True,
                stdout=subprocess.DEVNULL,
            )
        subprocess.run(["iconutil", "-c", "icns", str(iconset), "-o", str(icns_path)], check=True)


def make_preview(icons: list[tuple[str, Image.Image]]) -> None:
    """Preview sheet with subtle soft wallpaper gradient behind Transparent icon so glass refraction is visible."""
    width, height = 1500, 560
    xx, yy = np.meshgrid(np.arange(width, dtype=np.float32), np.arange(height, dtype=np.float32))
    bg = np.zeros((height, width, 4), dtype=np.uint8)
    t = xx / max(width - 1, 1)
    # Soft light gallery backdrop transitioning gently into airy cool-blue on the right to showcase Transparent icon
    bg[..., 0] = np.clip(246 * (1 - t) + 188 * t, 0, 255)
    bg[..., 1] = np.clip(249 * (1 - t) + 216 * t, 0, 255)
    bg[..., 2] = np.clip(253 * (1 - t) + 245 * t, 0, 255)
    bg[..., 3] = 255
    preview = Image.fromarray(bg, mode="RGBA")

    draw = ImageDraw.Draw(preview)
    font_candidates = [
        "/System/Library/Fonts/SFNS.ttf",
        "/System/Library/Fonts/Supplemental/Arial.ttf",
        "/System/Library/Fonts/Helvetica.ttc",
    ]
    label_font = ImageFont.load_default()
    for path in font_candidates:
        try:
            label_font = ImageFont.truetype(path, 30)
            break
        except OSError:
            continue

    labels = ["Default", "Dark", "Transparent"]
    for index, ((_, icon), label) in enumerate(zip(icons, labels)):
        thumb = icon.resize((300, 300), Image.Resampling.LANCZOS)
        x = 150 + index * 420
        preview.alpha_composite(thumb, (x, 92))
        bbox = draw.textbbox((0, 0), label, font=label_font)
        draw.text(
            (x + 150 - (bbox[2] - bbox[0]) / 2, 424),
            label,
            font=label_font,
            fill=(48, 60, 78, 255),
        )
    preview.save(ASSETS_DIR / "AppIconVariants.png")


def main() -> None:
    if not shutil.which("sips") or not shutil.which("iconutil"):
        raise SystemExit("sips and iconutil are required on macOS.")

    ASSETS_DIR.mkdir(exist_ok=True)
    rendered_icons: list[tuple[str, Image.Image]] = []
    for name, config in VARIANTS.items():
        image = render_icon(config)
        png_path = ASSETS_DIR / f"{name}.png"
        icns_path = ASSETS_DIR / f"{name}.icns"
        image.save(png_path)
        make_icns(png_path, icns_path)
        rendered_icons.append((name, image))
        print(f"generated {png_path.relative_to(ROOT_DIR)} and {icns_path.relative_to(ROOT_DIR)}")

    make_preview(rendered_icons)
    print("generated Assets/AppIconVariants.png")


if __name__ == "__main__":
    main()
