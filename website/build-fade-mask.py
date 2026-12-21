"""Generate a continuous, dithered alpha mask for the full model fallback.
The original GLB render is unmodified. Randomness is fixed and pixel-local.
"""
from pathlib import Path
import numpy as np
from PIL import Image

w, h = 1540, 1470
uv = (np.arange(h, dtype=np.float64) + .5) / h
# The opening's gentle fade over the upper display, extended to the full image.
start = .13 * 740 / 2100
end = .96 * 740 / 2100
t = np.clip((uv - start) / (end - start), 0, 1)
base = (1 - t**3*(t*(t*6-15)+10))[:, None]
# Tiny static dither eliminates near-black quantization bands on fallback.
# It vanishes at both ends, so there is no cutoff line.
amplitude = .13 * 4 * base * (1-base)
rng = np.random.default_rng(20261220)
alpha = np.rint(np.clip(base + (rng.random((h,w))-.5)*amplitude,0,1)*255).astype(np.uint8)
rgba = np.zeros((h,w,4),dtype=np.uint8)
rgba[...,3] = alpha
Image.fromarray(rgba,'RGBA').save(Path(__file__).parent/'assets/fade-mask.png',optimize=True)
