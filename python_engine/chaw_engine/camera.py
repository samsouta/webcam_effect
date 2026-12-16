"""Live camera adapter; no UI or GPU dependency in the core pipeline."""
import argparse
import json
from time import perf_counter
import cv2
import numpy as np
from .frame import Frame
from .pipeline import Pipeline


def run_camera(index=0, width=1280, height=720, fps=30, frames=0,
               preview=True, effect="none", *, capture_factory=cv2.VideoCapture,
               clock=perf_counter, pipeline=None):
    if index < 0 or min(width, height, fps) <= 0 or frames < 0:
        raise ValueError("Invalid camera settings")
    if not preview and frames == 0:
        raise ValueError("Headless capture requires a finite frame count")
    pipeline = Pipeline(effect) if pipeline is None else pipeline
    capture = capture_factory(index)
    latencies, capture_times = [], []
    count = 0
    shape = None
    window = False
    try:
        if not capture.isOpened():
            raise RuntimeError("Camera unavailable; check index and OS camera permission")
        for prop, value in ((cv2.CAP_PROP_FRAME_WIDTH, width),
                            (cv2.CAP_PROP_FRAME_HEIGHT, height),
                            (cv2.CAP_PROP_FPS, fps)):
            capture.set(prop, value)
        start = clock()
        while not frames or count < frames:
            before = clock()
            ok, image = capture.read()
            stamp = clock()
            if not ok or image is None:
                raise RuntimeError("Camera frame read failed")
            shape = [image.shape[1], image.shape[0]]
            result = pipeline.process(Frame(image, count, stamp - start))
            latencies.append(result.processing_ms)
            capture_times.append((stamp - before) * 1000)
            # Bounded storage for long-running preview; percentiles use recent samples.
            if len(latencies) > 600:
                del latencies[:300]
                del capture_times[:300]
            count += 1
            if preview:
                window = True
                cv2.imshow("Chaw Camera Python", result.frame.image)
                if cv2.waitKey(1) & 0xff in (27, ord("q")):
                    break
        elapsed = max(clock() - start, 1e-9)
        return {"frames": count, "resolution": shape, "requested_fps": fps,
                "observed_fps": count / elapsed, "sample_count": len(latencies),
                "mean_processing_ms": float(np.mean(latencies)),
                "p95_processing_ms": float(np.percentile(latencies, 95)),
                "mean_capture_ms": float(np.mean(capture_times))}
    finally:
        capture.release()
        if window:
            cv2.destroyAllWindows()


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--camera", type=int, default=0)
    parser.add_argument("--width", type=int, default=1280)
    parser.add_argument("--height", type=int, default=720)
    parser.add_argument("--fps", type=int, default=30)
    parser.add_argument("--frames", type=int, default=0)
    parser.add_argument("--headless", action="store_true")
    parser.add_argument("--effect", choices=("none", "particles-demo"), default="none")
    args = parser.parse_args(argv)
    try:
        report = run_camera(args.camera, args.width, args.height, args.fps,
                            args.frames, not args.headless, args.effect)
    except (ValueError, RuntimeError, cv2.error) as exc:
        parser.exit(1, f"Camera error: {exc}\n")
    print(json.dumps(report, indent=2))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
