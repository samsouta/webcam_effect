from dataclasses import dataclass
from time import perf_counter
import numpy as np
from .frame import Frame
from .effects import EffectContext, EffectManager
from .tracking import Tracker, NullTracker
from .segmentation import Segmenter, NullSegmenter
from .rendering import Renderer, CpuRenderer


@dataclass(frozen=True)
class ProcessedFrame:
    frame: Frame
    processing_ms: float


class Pipeline:
    def __init__(self, effect: str = "none", *, tracker: Tracker | None = None,
                 segmenter: Segmenter | None = None, renderer: Renderer | None = None,
                 effects: EffectManager | None = None):
        self.tracker = tracker if tracker is not None else NullTracker()
        self.segmenter = segmenter if segmenter is not None else NullSegmenter()
        self.renderer = renderer if renderer is not None else CpuRenderer()
        self.effects = effects if effects is not None else EffectManager()
        self.select_effect(effect)

    def select_effect(self, name: str) -> None:
        self.effect = self.effects.get(name)

    def process(self, frame: Frame) -> ProcessedFrame:
        start = perf_counter()
        tracking = self.tracker.track(frame)
        mask = self.segmenter.segment(frame, tracking)
        if mask is not None and (mask.shape != frame.image.shape[:2]
                or mask.dtype != np.float32 or not np.isfinite(mask).all()
                or np.any(mask < 0) or np.any(mask > 1)):
            raise ValueError("Invalid segmentation mask")
        output = self.effect.render(EffectContext(frame, tracking, mask, self.renderer))
        if output.shape != frame.image.shape or output.dtype != np.uint8:
            raise ValueError("Effect changed frame format")
        return ProcessedFrame(Frame(output, frame.index, frame.timestamp),
                              (perf_counter() - start) * 1000)
