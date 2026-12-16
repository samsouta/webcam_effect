"""Compare NumPy CPU and optional PyTorch CPU/MPS/CUDA alpha compositing."""
import argparse
import json
from time import perf_counter
import numpy as np
from .rendering import CpuRenderer


def measure(operation, sync, iterations, warmup):
    for _ in range(warmup):
        operation()
        sync()
    timings = []
    for _ in range(iterations):
        sync()
        start = perf_counter()
        operation()
        sync()
        timings.append((perf_counter() - start) * 1000)
    return {"mean_ms": float(np.mean(timings)),
            "p95_ms": float(np.percentile(timings, 95))}


def benchmark(width=1280, height=720, iterations=60, warmup=10, fps=30,
              devices=("cpu", "mps", "cuda")):
    if min(width, height, iterations, fps) <= 0 or warmup < 0:
        raise ValueError("Invalid benchmark settings")
    rng = np.random.default_rng(42)
    bg = rng.integers(0, 256, (height, width, 3), dtype=np.uint8)
    fg = rng.integers(0, 256, bg.shape, dtype=np.uint8)
    alpha = rng.random((height, width), dtype=np.float32)
    cpu = CpuRenderer()
    reference = cpu.composite(bg, fg, alpha)
    noop = lambda: None
    rows = [{"backend": "numpy-cpu", "status": "ok",
             "end_to_end": measure(lambda: cpu.composite(bg, fg, alpha),
                                   noop, iterations, warmup)}]
    try:
        import torch
    except ImportError:
        rows.extend({"backend": "torch-" + d, "status": "unavailable",
                     "reason": "PyTorch not installed"} for d in devices)
    else:
        for d in devices:
            name = "torch-" + d
            available = (d == "cpu" or
                         (d == "mps" and torch.backends.mps.is_available()) or
                         (d == "cuda" and torch.cuda.is_available()))
            if not available:
                rows.append({"backend": name, "status": "unavailable",
                             "reason": "Device not available"})
                continue
            try:
                sync = (torch.mps.synchronize if d == "mps" else
                        torch.cuda.synchronize if d == "cuda" else noop)

                def upload():
                    return tuple(torch.from_numpy(x).to(d) for x in (bg, fg, alpha))

                def composite(b, f, a):
                    a = a.unsqueeze(-1)
                    return (b.float() * (1 - a) + f.float() * a).round().to(torch.uint8)

                with torch.inference_mode():
                    resident = upload()

                    def end_to_end():
                        return composite(*upload()).cpu().numpy()

                    actual = end_to_end()
                    error = int(np.max(np.abs(actual.astype(np.int16) -
                                              reference.astype(np.int16))))
                    if error > 1:
                        rows.append({"backend": name, "status": "incorrect",
                                     "max_pixel_error": error})
                        continue
                    rows.append({"backend": name, "status": "ok",
                                 "max_pixel_error": error,
                                 "device_only": measure(lambda: composite(*resident),
                                                        sync, iterations, warmup),
                                 "end_to_end": measure(end_to_end, sync, iterations, warmup)})
            except (RuntimeError, NotImplementedError, AttributeError) as exc:
                rows.append({"backend": name, "status": "error", "reason": str(exc)})
    budget = 1000 / fps
    for row in rows:
        if row["status"] == "ok":
            row["within_budget"] = row["end_to_end"]["p95_ms"] <= budget
    return {"resolution": [width, height], "iterations": iterations,
            "warmup": warmup, "target_fps": fps, "budget_ms": budget,
            "backends": rows}


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--width", type=int, default=1280)
    parser.add_argument("--height", type=int, default=720)
    parser.add_argument("--frames", type=int, default=60)
    parser.add_argument("--warmup", type=int, default=10)
    parser.add_argument("--fps", type=int, default=30)
    parser.add_argument("--devices", nargs="*", choices=("cpu", "mps", "cuda"),
                        default=["cpu", "mps", "cuda"])
    args = parser.parse_args(argv)
    try:
        report = benchmark(args.width, args.height, args.frames, args.warmup,
                           args.fps, args.devices)
    except ValueError as exc:
        parser.error(str(exc))
    print(json.dumps(report, indent=2))
    return 1 if any(r["status"] in ("error", "incorrect") for r in report["backends"]) else 0


if __name__ == "__main__":
    raise SystemExit(main())
