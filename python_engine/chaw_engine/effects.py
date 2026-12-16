from dataclasses import dataclass
from typing import Protocol
import numpy as np
from .frame import Frame
from .tracking import TrackingResult
from .rendering import Renderer
from .particles import DemoParticles


@dataclass(frozen=True)
class EffectContext:
    frame: Frame
    tracking: TrackingResult
    mask: np.ndarray | None
    renderer: Renderer


class Effect(Protocol):
    def render(self, context: EffectContext) -> np.ndarray: ...


class Passthrough:
    def render(self, context: EffectContext) -> np.ndarray:
        return context.frame.image.copy()


class ParticleDemo:
    def __init__(self):
        self.particles = DemoParticles()

    def render(self, context: EffectContext) -> np.ndarray:
        return self.particles.draw(context.frame.image, context.frame.timestamp)


class EffectManager:
    def __init__(self):
        self._effects: dict[str, Effect] = {
            "none": Passthrough(), "particles-demo": ParticleDemo(),
        }

    def register(self, name: str, effect: Effect) -> None:
        if not name or name in self._effects:
            raise ValueError(f"Invalid or duplicate effect: {name}")
        self._effects[name] = effect

    def get(self, name: str) -> Effect:
        if name not in self._effects:
            raise ValueError(f"Unknown effect: {name}")
        return self._effects[name]
