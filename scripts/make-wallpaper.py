#!/usr/bin/env -S uv run --with numpy --with pillow
"""生成演示用壁纸（site/assets/wallpaper.webp）：层叠的沙丘剪影，纯算出来的，没有版权问题。"""
import sys
import numpy as np
from PIL import Image, ImageFilter

W, H = 2400, 1500
rng = np.random.default_rng(7)
y, x = np.mgrid[0:H, 0:W].astype(np.float32)
u, v = x / W, y / H


def rgb(h):
    return np.array([int(h[i:i + 2], 16) for i in (0, 2, 4)], np.float32)


# 天空：上深下浅，右上有一团暖光
img = rgb("1d4e79") * (1 - v[..., None]) + rgb("f3c9a5") * v[..., None]
glow = np.exp(-(((u - .72) / .34) ** 2 + ((v - .46) / .26) ** 2))[..., None]
img = img * (1 - .75 * glow) + rgb("ffd9a0") * .75 * glow

layers = [(.50, .050, "c98f86"), (.60, .060, "96698a"), (.70, .075, "5f5488"), (.82, .085, "2f4272"), (.93, .07, "182a4c")]
for base, amp, color in layers:
    ridge = np.zeros(W, np.float32)
    for k in range(1, 5):
        ridge += amp / k ** 1.5 * np.sin(2 * np.pi * (k * .62 * np.arange(W) / W + rng.random()))
    edge = (base + ridge) * H
    mask = np.clip((y - edge) / 2 + .5, 0, 1)[..., None]
    depth = np.clip((y - edge) / (H * .28), 0, 1)[..., None]
    tone = rgb(color) * (1.12 - .34 * depth)
    img = img * (1 - mask) + tone * mask

img += rng.normal(0, 1.4, img.shape)   # 一点颗粒，免得渐变出现色带
out = Image.fromarray(np.clip(img, 0, 255).astype(np.uint8)).filter(ImageFilter.GaussianBlur(.6))
out.save(sys.argv[1] if len(sys.argv) > 1 else "site/assets/wallpaper.webp", quality=82, method=6)
