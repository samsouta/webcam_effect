"""Bounded decoded texture cache, time-based animation, and source-over layers."""
from collections import OrderedDict
from dataclasses import dataclass
import math
import cv2
import numpy as np


class TextureCache:
    def __init__(self, store, budget_bytes=64 * 1024 * 1024):
        if budget_bytes <= 0:
            raise ValueError("Cache budget must be positive")
        self.store, self.budget = store, budget_bytes
        self.entries = OrderedDict()
        self.bytes = 0

    def get(self, path):
        if path in self.entries:
            self.entries.move_to_end(path)
            return self.entries[path]
        image = self.store.load_rgba(path)
        image.setflags(write=False)
        if image.nbytes <= self.budget:
            while self.bytes + image.nbytes > self.budget:
                _, old = self.entries.popitem(last=False)
                self.bytes -= old.nbytes
            self.entries[path] = image
            self.bytes += image.nbytes
        return image


@dataclass(frozen=True)
class Animation:
    frames: tuple[str, ...]
    fps: float = 24
    loop: bool = False

    def __post_init__(self):
        if not self.frames or not math.isfinite(self.fps) or self.fps <= 0:
            raise ValueError("Invalid animation")

    def path_at(self, elapsed):
        if not math.isfinite(elapsed) or elapsed < 0:
            raise ValueError("Invalid animation time")
        index = int(elapsed * self.fps)
        return self.frames[index % len(self.frames)] if self.loop else (
            self.frames[index] if index < len(self.frames) else None)


class SpriteLayer:
    """Premultiplied BGR layer. Resize in premultiplied space to avoid dark halos."""
    def __init__(self, width, height):
        if min(width, height) <= 0:
            raise ValueError("Invalid layer size")
        self.color = np.zeros((height, width, 3), np.float32)
        self.alpha = np.zeros((height, width), np.float32)

    def draw(self, rgba, x, y, width, height, opacity=1.0):
        if (rgba.ndim != 3 or rgba.shape[2] != 4 or rgba.dtype != np.uint8
                or min(rgba.shape[:2]) <= 0 or min(width, height) <= 0
                or not 0 <= opacity <= 1):
            raise ValueError("Invalid sprite")
        h, w = self.alpha.shape
        if width > 4 * w or height > 4 * h:
            raise ValueError("Sprite exceeds size limit")
        x0, y0, x1, y1 = max(0, x), max(0, y), min(w, x+width), min(h, y+height)
        if x0 >= x1 or y0 >= y1 or opacity == 0:
            return
        a = rgba[:, :, 3].astype(np.float32) / 255
        bgr = rgba[:, :, :3][:, :, ::-1].astype(np.float32) * a[..., None]
        a = cv2.resize(a, (width, height)) * opacity
        bgr = cv2.resize(bgr, (width, height)) * opacity
        sy, sx = slice(y0-y, y1-y), slice(x0-x, x1-x)
        dst = np.s_[y0:y1, x0:x1]
        a, bgr = a[sy, sx], bgr[sy, sx]
        self.color[dst] = bgr + self.color[dst] * (1-a[..., None])
        self.alpha[dst] = a + self.alpha[dst] * (1-a)

    def composite(self, background, renderer):
        straight = np.divide(self.color, self.alpha[..., None],
                             out=np.zeros_like(self.color), where=self.alpha[..., None] > 0)
        foreground = np.rint(straight).clip(0, 255).astype(np.uint8)
        return renderer.composite(background, foreground, self.alpha.clip(0, 1))
