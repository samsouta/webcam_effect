import cv2
import numpy as np


class DemoParticles:
    """Deterministic debug particles, not the production crow animation."""

    def __init__(self, count: int = 32, seed: int = 42):
        rng = np.random.default_rng(seed)
        self.angles = rng.uniform(0, 2 * np.pi, count)
        self.speeds = rng.uniform(0.06, 0.24, count)

    def draw(self, image: np.ndarray, seconds: float) -> np.ndarray:
        result = image.copy()
        h, w = result.shape[:2]
        distance = (seconds * self.speeds) % 0.48
        for angle, radius in zip(self.angles, distance):
            x = int(w * (0.5 + np.cos(angle) * radius))
            y = int(h * (0.5 + np.sin(angle) * radius))
            cv2.circle(result, (x, y), 3, (40, 40, 230), -1, cv2.LINE_AA)
        return result
