import argparse
import json
from pathlib import Path
from time import perf_counter
import cv2
import numpy as np
from .frame import FrameManager
from .pipeline import Pipeline


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Standalone offline Chaw Camera engine")
    parser.add_argument("--width", type=int, default=1280)
    parser.add_argument("--height", type=int, default=720)
    parser.add_argument("--fps", type=float, default=30)
    parser.add_argument("--frames", type=int, default=120)
    parser.add_argument("--effect", choices=["none", "particles-demo"], default="none")
    parser.add_argument("--output", type=Path, help="Optional PNG of the last processed frame")
    args = parser.parse_args(argv)
    if min(args.width, args.height, args.frames) <= 0 or not np.isfinite(args.fps) or args.fps <= 0:
        parser.error("dimensions, frame count and fps must be positive and finite")
    manager = FrameManager(args.fps)
    pipeline = Pipeline(args.effect)
    image = np.zeros((args.height, args.width, 3), dtype=np.uint8)
    image[:, :, 0] = 70
    image[:, :, 1] = 45
    timings = []
    start = perf_counter()
    for _ in range(args.frames):
        processed = pipeline.process(manager.next(image))
        timings.append(processed.processing_ms)
    elapsed = perf_counter() - start
    if args.output:
        if args.output.suffix.lower() != ".png":
            parser.error("output must be a PNG path")
        args.output.parent.mkdir(parents=True, exist_ok=True)
        if not cv2.imwrite(str(args.output), processed.frame.image):
            raise OSError(f"Could not write {args.output}")
    print(json.dumps({"backend": "cpu", "input": "synthetic", "effect": args.effect,
                      "frames": args.frames, "resolution": [args.width, args.height],
                      "target_fps": args.fps, "budget_ms": 1000 / args.fps,
                      "mean_processing_ms": float(np.mean(timings)),
                      "p95_processing_ms": float(np.percentile(timings, 95)),
                      "offline_throughput_fps": args.frames / elapsed}, indent=2))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
