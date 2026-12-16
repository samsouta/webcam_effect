"""Deterministic bounded particle emitter with animated RGBA sprites."""
from dataclasses import dataclass
import math
import numpy as np
from .sprites import Animation, SpriteLayer


@dataclass(frozen=True)
class Particle:
    born: float
    lifetime: float
    x: float
    y: float
    vx: float
    vy: float
    size: float


class SpriteParticles:
    def __init__(self, animation: Animation, cache, limit=128, seed=42):
        if not 1 <= limit <= 4096:
            raise ValueError("Invalid particle limit")
        self.animation, self.cache, self.limit = animation, cache, limit
        self.rng = np.random.default_rng(seed)
        self.particles = []
        self.time = 0.0

    def advance(self, now):
        if not math.isfinite(now) or now < self.time:
            raise ValueError("Particle clock must be monotonic")
        self.time = now
        self.particles = [p for p in self.particles if now-p.born < p.lifetime]

    def emit(self, now, x, y, count=32, lifetime=2.5, size=.08, speed=.35):
        if (count < 0 or not all(math.isfinite(v) for v in (x, y, lifetime, size, speed))
                or lifetime <= 0 or not 0 < size <= 1 or speed < 0):
            raise ValueError("Invalid emission")
        self.advance(now)
        count = min(count, self.limit-len(self.particles))
        for _ in range(count):
            angle = self.rng.uniform(0, 2*math.pi)
            velocity = self.rng.uniform(.3, 1)*speed
            self.particles.append(Particle(now, lifetime, x, y,
                math.cos(angle)*velocity, math.sin(angle)*velocity, size))

    def render(self, background, renderer, now):
        self.advance(now)
        if not self.particles:
            return background.copy()
        h, w = background.shape[:2]
        layer = SpriteLayer(w, h)
        for p in self.particles:
            age = now-p.born
            path = self.animation.path_at(age)
            if path is None:
                continue
            sprite = self.cache.get(path)
            width = max(1, round(w*p.size))
            height = min(4*h, max(1, round(width*sprite.shape[0]/sprite.shape[1])))
            x = round((p.x+p.vx*age)*w-width/2)
            y = round((p.y+p.vy*age)*h-height/2)
            layer.draw(sprite, x, y, width, height, 1-age/p.lifetime)
        return layer.composite(background, renderer)
