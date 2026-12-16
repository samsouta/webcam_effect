from dataclasses import dataclass
import numpy as np


@dataclass(frozen=True)
class Frame:
    """BGR uint8 frame with monotonic stream-relative time in seconds."""
    image: np.ndarray
    index: int
    timestamp: float

    def __post_init__(self):
        if (self.image.dtype != np.uint8 or self.image.ndim != 3
                or self.image.shape[2] != 3 or min(self.image.shape[:2]) < 1):
            raise ValueError("Expected nonempty HxWx3 uint8 BGR image")
        if self.index < 0 or not np.isfinite(self.timestamp) or self.timestamp < 0:
            raise ValueError("Invalid frame metadata")


class FrameManager:
    """Owns stream sequence and deterministic timestamps for offline input."""

    def __init__(self, fps: float):
        if not np.isfinite(fps) or fps <= 0:
            raise ValueError("fps must be positive and finite")
        self.fps = fps
        self.index = 0

    def next(self, image: np.ndarray) -> Frame:
        frame = Frame(image, self.index, self.index / self.fps)
        self.index += 1
        return frame
