# Phase 1 — Camera capture and GPU benchmark

Run from `python_engine/` after the Phase 0 virtual environment is activated
and `python -m pip install -e .` has completed.

## Camera

```sh
python -m chaw_engine.camera --effect particles-demo
python -m chaw_engine.camera --camera 0 --width 1280 --height 720 --fps 30 --frames 300 --headless
```

Allow camera access for Terminal in macOS System Settings > Privacy & Security >
Camera if prompted. Close other camera applications if capture fails. Try camera
index 1 if index 0 is unavailable. Press Q or Escape to close the preview.
The camera may negotiate a different resolution or frame rate; the report uses
actual image dimensions and observed throughput, not a promised 30 FPS.
Headless mode requires a finite frame count. Long runs keep only recent timing
samples. Camera frames remain local; no recording or transmission is enabled.

## GPU comparison

PyTorch is optional. Install into the active environment:

```sh
python -m pip install torch
python -m chaw_engine.benchmark --width 1280 --height 720 --frames 60
python -m chaw_engine.benchmark --width 1920 --height 1080 --fps 60 --frames 60
```

NumPy CPU is always measured. PyTorch CPU, Apple MPS and NVIDIA CUDA are checked
individually; unavailable devices are reported, never silently substituted.
Each backend blends identical BGR frames with identical alpha; GPU output must
match the CPU reference within one intensity level. Warmup is excluded and
device synchronization is included in timings. Device-only excludes host
transfers; end-to-end includes upload, compute and download. The reported frame
budget is 1000 / requested FPS; meeting it for compositing does not demonstrate
real-time capture, inference, effects, display or virtual-camera performance.
The benchmark does not change the live pipeline's CPU renderer.

## Verification

```sh
python -m unittest discover -s tests -v
```

Automated tests use a fake camera and synthetic images. On a physical Mac,
confirm camera permissions, preview, keyboard exit, actual resolution and
observed FPS; run the benchmark with MPS enabled. Record the device, OS,
Python/PyTorch versions and JSON output before selecting a production GPU
backend. Phase 2 will implement real tracking and segmentation.
