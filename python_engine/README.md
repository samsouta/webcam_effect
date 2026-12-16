# Chaw Camera Python engine — Phase 0

Independent local engine foundation. Existing Swift app, ChawEffects, virtual camera,
Zoom and iPhone integrations are not modified. Python owns the processing pipeline;
SwiftUI remains a candidate host UI. The initial target is 1280×720 at 30 FPS
(33.3 ms/frame), not a verified live performance guarantee.

## Run locally (Python 3.10+)

From the repository root:

```sh
cd python_engine
python3 -m venv .venv
source .venv/bin/activate
python -m pip install -e .
python -m chaw_engine --effect particles-demo --output output/preview.png
python -m unittest discover -s tests -v
```

The entrypoint uses synthetic BGR frames, requires no camera permission, and runs
without a network after dependencies are installed. The optional PNG is the last
processed frame. JSON statistics report mean/p95 processing latency and offline
throughput; they exclude camera capture, inference, display, and IPC. No real-time
pacing is attempted in Phase 0.

## Architecture

`FrameManager → Tracker → Segmenter → EffectManager → Renderer → ProcessedFrame`

- `frame.py`: frame format and stream-relative timing; frame arrays are treated as
  read-only by stages, and effects return separate output buffers.
- `tracking.py` / `segmentation.py`: injectable interfaces; default implementations
  deliberately return no detections and no masks.
- `effects.py`: effect registry and processing context; passthrough and debug
  particle demo are runnable. The demo is not the Itachi effect.
- `rendering.py` / `particles.py`: CPU reference compositing and deterministic debug
  particle rendering. GPU rendering is intentionally deferred.
- `assets.py`: safe local RGBA sprite loader; future effects can point it at
  `Sources/ChawEffects/Art` without copying existing PNGs.
- `pipeline.py`: validates stage contracts, executes stages and measures latency.
- `main.py`: offline smoke test and timing CLI.

Future work: Phase 1 camera capture and GPU benchmarks; Phase 2 MediaPipe tracking
and segmentation; Phase 3 production GPU rendering/particles; Phase 4 Sharingan,
blood and crow vanish; Phase 5 Swift–Python IPC; Phase 6 virtual camera;
Phase 7 optimization; Phase 8 iPhone compatibility. No model weights or duplicate
assets are bundled. PyTorch/MPS, ModernGL or Metal, and optional ONNX Runtime are
future backend candidates, not dependencies of this foundation.
