from dataclasses import dataclass
from typing import Protocol
from .frame import Frame


@dataclass(frozen=True)
class TrackingResult:
    # Normalized (x, y) coordinates; empty when no observation is available.
    face: tuple[tuple[float, float], ...] = ()
    eyes: tuple[tuple[float, float], ...] = ()
    body: tuple[tuple[float, float], ...] = ()
    hands: tuple[tuple[float, float], ...] = ()
    hand_groups: tuple[tuple[tuple[float, float], ...], ...] = ()
    # Scores are model estimates, not calibrated probabilities.
    eye_blink: tuple[float, float] | None = None
    body_visibility: tuple[float, ...] = ()


class Tracker(Protocol):
    def track(self, frame: Frame) -> TrackingResult: ...


class NullTracker:
    def track(self, frame: Frame) -> TrackingResult:
        return TrackingResult()
