#!/usr/bin/env python3
"""生成 Android 桌面图标包素材（音符 + 波形条字形）。

只用 Pillow + numpy。字形取社区投稿图标（minimal_red_note）的纯白音符剪影，
再补上旧版图标（legacy）的波形条构图；整体裁到画布 60% 居中，落在自适应
图标 66% 可见区以内，小尺寸下也能认出来。

输出（相对仓库根目录）：

    android/app/src/main/res/drawable/ic_launcher_<mode>_background.xml
        渐变底（矢量 shape，左上→右下两段色标）
    android/app/src/main/res/drawable-nodpi/ic_launcher_<mode>_foreground.png
        前景字形（512，透明底）
    android/app/src/main/res/drawable-nodpi/ic_launcher_<mode>_monochrome.png
        主题图标单色层（纯黑剪影，alpha 与前景层逐像素一致）
    android/app/src/main/res/drawable-nodpi/ic_launcher_<mode>.webp
        API 24/25 位图回退（已烘焙圆角与渐变）
    assets/images/app_icon_<mode>.webp
        设置页预览（与回退位图同一张图）

用法：

    python scripts/tools/gen_launcher_icons.py            # 写回仓库
    python scripts/tools/gen_launcher_icons.py --out /tmp # 写到别处再对比

新增一个图标：在 VARIANTS 里加一项，然后按 MainActivity.ICON_ALIASES 的注释
同步清单 alias 与 Dart 侧 AppIconService.variants。
"""

from __future__ import annotations

import argparse
import os

import numpy as np
from PIL import Image, ImageDraw, ImageFilter

# 超采样画布：先按 2048 画，最后一步缩到 512，圆角/抗锯齿都更干净。
SUPERSAMPLE = 2048
CANVAS = 512

# mode -> (渐变起点色, 渐变终点色, 字形色)
VARIANTS = {
    "ink_note": ((0x22, 0x27, 0x33), (0x0B, 0x0E, 0x14), (0xEC, 0xEF, 0xF5)),
    "sunset_note": ((0xFF, 0xA8, 0x6B), (0xF0, 0x54, 0x5B), (0xFF, 0xFF, 0xFF)),
    "aurora_note": ((0x7B, 0xE3, 0xC4), (0x41, 0x8F, 0xE8), (0xFF, 0xFF, 0xFF)),
}

NOTE_SOURCE = (
    "android/app/src/main/res/drawable-nodpi/"
    "ic_launcher_minimal_red_note_foreground.png"
)


def output_path(root: str, *parts: str) -> str:
    path = os.path.join(root, *parts)
    os.makedirs(os.path.dirname(path), exist_ok=True)
    return path


def build_glyph(root: str) -> Image.Image:
    """音符 + 波形条字形（L 模式，512×512，居中）。"""
    note_src = Image.open(os.path.join(root, NOTE_SOURCE)).convert("RGBA")
    alpha = np.asarray(note_src)[..., 3]
    ys, xs = np.nonzero(alpha > 8)
    note = note_src.crop(
        (int(xs.min()), int(ys.min()), int(xs.max()) + 1, int(ys.max()) + 1)
    )
    note_h = int(SUPERSAMPLE * 0.46)
    note_w = max(1, round(note.width * note_h / note.height))
    note_alpha = np.asarray(
        note.resize((note_w, note_h), Image.LANCZOS)
    )[..., 3]

    canvas_size = SUPERSAMPLE
    img = Image.new("L", (canvas_size, canvas_size), 0)
    draw = ImageDraw.Draw(img)
    cy = canvas_size // 2
    note_x0 = canvas_size // 2 - note_w // 2
    note_y0 = (canvas_size - note_h) // 2
    bar_w = int(canvas_size * 0.031)
    gap = int(canvas_size * 0.022)
    dot_r = int(canvas_size * 0.016)

    # 左侧：圆点 + 4 根由外向内增高的竖条
    x = note_x0 - gap
    for h in (0.075, 0.125, 0.165, 0.200):
        x -= bar_w
        hh = int(canvas_size * h)
        draw.rounded_rectangle(
            (x, cy - hh // 2, x + bar_w, cy + hh // 2),
            radius=bar_w // 2,
            fill=255,
        )
        x -= gap
    draw.ellipse((x - 2 * dot_r, cy - dot_r, x, cy + dot_r), fill=255)

    # 右侧：4 根由内向外递减的竖条 + 圆点
    x = note_x0 + note_w + gap
    for h in (0.200, 0.165, 0.125, 0.075):
        hh = int(canvas_size * h)
        draw.rounded_rectangle(
            (x, cy - hh // 2, x + bar_w, cy + hh // 2),
            radius=bar_w // 2,
            fill=255,
        )
        x += bar_w + gap
    draw.ellipse((x, cy - dot_r, x + 2 * dot_r, cy + dot_r), fill=255)

    layer = Image.new("L", (canvas_size, canvas_size), 0)
    layer.paste(Image.fromarray(note_alpha), (note_x0, note_y0))
    merged = Image.fromarray(
        np.maximum(np.asarray(img), np.asarray(layer))
    )

    # 整体裁到字形本身 → 缩放到画布 60% → 居中。
    arr = np.asarray(merged)
    ys, xs = np.nonzero(arr > 4)
    glyph = merged.crop(
        (int(xs.min()), int(ys.min()), int(xs.max()) + 1, int(ys.max()) + 1)
    )
    target_w = int(CANVAS * 0.60)
    target_h = max(1, round(glyph.height * target_w / glyph.width))
    glyph = glyph.resize((target_w, target_h), Image.LANCZOS)

    out = Image.new("L", (CANVAS, CANVAS), 0)
    out.paste(glyph, ((CANVAS - target_w) // 2, (CANVAS - target_h) // 2))
    return out.filter(ImageFilter.GaussianBlur(0.35))


def gradient(size: int, top: tuple[int, int, int],
             bottom: tuple[int, int, int]) -> Image.Image:
    """与 shape 的 315° 线性渐变等价：左上 top → 右下 bottom。"""
    t = np.linspace(0, 1, size, dtype=np.float32)
    mix = np.clip(t[None, :] * 0.45 + t[:, None] * 0.55, 0, 1)
    top_c = np.array(top, np.float32)
    bottom_c = np.array(bottom, np.float32)
    img = (
        top_c[None, None, :] * (1 - mix[..., None])
        + bottom_c[None, None, :] * mix[..., None]
    )
    return Image.fromarray(np.clip(img, 0, 255).astype(np.uint8))


def background_xml(top: tuple[int, int, int], bottom: tuple[int, int, int]) -> str:
    hex_top = "#%02X%02X%02X" % top
    hex_bottom = "#%02X%02X%02X" % bottom
    return (
        '<?xml version="1.0" encoding="utf-8"?>\n'
        "<!-- 桌面图标背景层：左上→右下两段线性渐变。色标与\n"
        "     assets/images/app_icon_*.webp、drawable-nodpi/ic_launcher_*.webp\n"
        "     的预览图同源，改色请三处同步（或直接重跑脚本）。 -->\n"
        '<shape xmlns:android="http://schemas.android.com/apk/res/android"\n'
        '    android:shape="rectangle">\n'
        "    <gradient\n"
        f'        android:startColor="{hex_top}"\n'
        f'        android:endColor="{hex_bottom}"\n'
        '        android:angle="315" />\n'
        "</shape>\n"
    )


def build(root: str) -> None:
    glyph = build_glyph(root)
    for mode, (top, bottom, glyph_rgb) in VARIANTS.items():
        xml = background_xml(top, bottom)
        with open(
            output_path(
                root,
                "android/app/src/main/res/drawable",
                f"ic_launcher_{mode}_background.xml",
            ),
            "w",
            encoding="utf-8",
            newline="\n",
        ) as handle:
            handle.write(xml)

        foreground = Image.new("RGBA", (CANVAS, CANVAS), glyph_rgb + (0,))
        foreground.putalpha(glyph)
        foreground.save(
            output_path(
                root,
                "android/app/src/main/res/drawable-nodpi",
                f"ic_launcher_{mode}_foreground.png",
            )
        )

        monochrome = Image.new("RGBA", (CANVAS, CANVAS), (0, 0, 0, 0))
        monochrome.putalpha(glyph)
        monochrome.save(
            output_path(
                root,
                "android/app/src/main/res/drawable-nodpi",
                f"ic_launcher_{mode}_monochrome.png",
            )
        )

        flat = gradient(CANVAS, top, bottom).convert("RGBA")
        flat.alpha_composite(foreground)
        mask = Image.new("L", (CANVAS, CANVAS), 0)
        ImageDraw.Draw(mask).rounded_rectangle(
            (0, 0, CANVAS - 1, CANVAS - 1), radius=int(CANVAS * 0.222), fill=255
        )
        flat.putalpha(mask)
        flat.save(
            output_path(
                root,
                "android/app/src/main/res/drawable-nodpi",
                f"ic_launcher_{mode}.webp",
            ),
            quality=92,
            method=6,
        )
        flat.save(
            output_path(root, "assets/images", f"app_icon_{mode}.webp"),
            quality=92,
            method=6,
        )
        print(f"built {mode}")


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--out",
        default=".",
        help="仓库根目录（默认当前目录）",
    )
    build(parser.parse_args().out)


if __name__ == "__main__":
    main()
