from pathlib import Path
import cv2
import numpy as np


class AssetStore:
    """Read assets locally without duplicating the existing Swift artwork."""

    def __init__(self, root: Path):
        self.root = root.resolve()

    def load_rgba(self, relative_path: str) -> np.ndarray:
        path = (self.root / relative_path).resolve()
        if not path.is_relative_to(self.root):
            raise ValueError("Asset path escapes root")
        if not path.is_file():
            raise FileNotFoundError(path)
        image = cv2.imread(str(path), cv2.IMREAD_UNCHANGED)
        if image is None or image.ndim != 3 or image.shape[2] != 4:
            raise ValueError(f"Expected a four-channel image: {path}")
        return cv2.cvtColor(image, cv2.COLOR_BGRA2RGBA)
