from typing import Protocol
import numpy as np


class Renderer(Protocol):
    def composite(self, background: np.ndarray, foreground: np.ndarray,
                  alpha: np.ndarray) -> np.ndarray: ...


class CpuRenderer:
    """Reference implementation; later GPU backends must match its contract."""

    def composite(self, background: np.ndarray, foreground: np.ndarray,
                  alpha: np.ndarray) -> np.ndarray:
        if (background.shape != foreground.shape or background.ndim != 3
                or background.shape[2] != 3 or background.dtype != np.uint8
                or foreground.dtype != np.uint8 or alpha.shape != background.shape[:2]):
            raise ValueError("Invalid BGR images or alpha shape")
        if (not np.issubdtype(alpha.dtype, np.floating) or not np.isfinite(alpha).all()
                or np.any(alpha < 0) or np.any(alpha > 1)):
            raise ValueError("Alpha must be finite floating point in [0, 1]")
        a = alpha.astype(np.float32)[..., None]
        return np.rint(background * (1 - a) + foreground * a).astype(np.uint8)
