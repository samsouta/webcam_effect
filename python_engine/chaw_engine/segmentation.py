from typing import Protocol
import numpy as np
from .frame import Frame
from .tracking import TrackingResult


class Segmenter(Protocol):
    def segment(self, frame: Frame, tracking: TrackingResult) -> np.ndarray | None:
        """Return HxW float32 foreground alpha in [0, 1], or None if unavailable."""
        ...


class NullSegmenter:
    def segment(self, frame: Frame, tracking: TrackingResult) -> None:
        return None
