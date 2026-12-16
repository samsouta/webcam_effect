"""Preview local AI landmarks and foreground alpha using the existing camera."""
import argparse
import json
from pathlib import Path
import cv2
import numpy as np
from .camera import run_camera
from .effects import EffectManager
from .pipeline import Pipeline
from .vision import VisionSession


class VisionDebug:
    def __init__(self, show_mask=True):
        self.show_mask = show_mask

    def render(self, context):
        image = context.frame.image.copy()
        if self.show_mask and context.mask is not None:
            tint = np.zeros_like(image)
            tint[:, :, 1] = 210
            image = context.renderer.composite(image, tint, context.mask * np.float32(0.3))
        height, width = image.shape[:2]
        t = context.tracking
        for points, color, radius in ((t.face, (255, 180, 0), 1),
                                      (t.eyes, (0, 0, 255), 4),
                                      (t.body, (0, 255, 0), 3),
                                      (t.hands, (0, 180, 255), 2)):
            for x, y in points:
                if np.isfinite(x) and np.isfinite(y) and 0 <= x < 1 and 0 <= y < 1:
                    cv2.circle(image, (int(x * width), int(y * height)), radius,
                               color, -1, cv2.LINE_AA)
        return image


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--models", type=Path, default=Path("models"))
    parser.add_argument("--camera", type=int, default=0)
    parser.add_argument("--width", type=int, default=1280)
    parser.add_argument("--height", type=int, default=720)
    parser.add_argument("--fps", type=int, default=30)
    parser.add_argument("--frames", type=int, default=0)
    parser.add_argument("--headless", action="store_true")
    parser.add_argument("--no-hands", action="store_true")
    parser.add_argument("--no-mask-overlay", action="store_true")
    args = parser.parse_args(argv)
    try:
        with VisionSession.open(args.models, enable_hands=not args.no_hands) as session:
            effects = EffectManager()
            effects.register("vision-debug", VisionDebug(not args.no_mask_overlay))
            pipeline = Pipeline("vision-debug", tracker=session, segmenter=session, effects=effects)
            report = run_camera(args.camera, args.width, args.height, args.fps,
                                args.frames, not args.headless, pipeline=pipeline)
    except (OSError, RuntimeError, ValueError, cv2.error) as exc:
        parser.exit(1, f"Vision error: {exc}\n")
    print(json.dumps(report, indent=2))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
