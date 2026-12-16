# Phase 2 — Local AI tracking and segmentation

Phase 2 adds optional MediaPipe Tasks in synchronous VIDEO mode. Existing Phase
0/1 commands remain CPU-only and do not import MediaPipe. The vision preview
processes one face, one body and up to two hands. The pose model provides a
single-person soft foreground mask, not multi-person or object segmentation.
Face and pose detections are not identity-associated in crowds; use one presenter.

## Setup (Apple Silicon Mac, Python 3.10–3.12 recommended)

From `python_engine/`, activate the existing venv:

```sh
python -m pip install -e .
python -m pip install -r requirements-vision.txt
mkdir -p models
curl -fL https://storage.googleapis.com/mediapipe-models/face_landmarker/face_landmarker/float16/1/face_landmarker.task -o models/face_landmarker.task
curl -fL https://storage.googleapis.com/mediapipe-models/pose_landmarker/pose_landmarker_lite/float16/1/pose_landmarker_lite.task -o models/pose_landmarker_lite.task
curl -fL https://storage.googleapis.com/mediapipe-models/hand_landmarker/hand_landmarker/float16/1/hand_landmarker.task -o models/hand_landmarker.task
python -m chaw_engine.vision_preview
```

The model files are ignored by git, downloaded explicitly, and loaded locally.
No frames leave the machine. No automatic downloads during inference.
Press Q or Escape to exit. Use `--no-hands` to disable the hand model and
`--no-mask-overlay` to hide the tint (pose segmentation still runs).
Example finite benchmark:

```sh
python -m chaw_engine.vision_preview --headless --frames 300 --no-hands
python -m unittest discover -s tests -v
```

## Contract

- BGR input converts once to RGB. Each model sees the same image and strictly
  increasing millisecond timestamps. A session is single-threaded and bound to
  one stream; close it before starting another.
- Face mesh, right/left iris center, pose landmarks and hand groups retain
  normalized image coordinates and model order. Coordinates may extend beyond
  the image; consumers should check bounds. Blink scores are optional and are
  not a calibrated eye-closure trigger. Body visibility is retained.
- Missing observations return empty tuples or None; pose masks are copied,
  resized and clipped to float32 HxW [0,1]. No previous mask survives detection
  loss or inference failure. The segmenter reuses the pose inference for the
  same frame, without a second model call.
- The debug overlay is not a production effect. CPU inference and sequential
  execution are intentional baseline choices; actual FPS must be measured on Mac.
  Phase 3 will optimize rendering; Phase 4 will add Sharingan, blood, and vanish.

## Verification

Mock detector tests cover mapping, RGB conversion, timestamp order, mask sizing,
missing observations, cleanup, stale-mask rejection and the debug pipeline.
Real model accuracy, occlusion behavior, live camera and target Mac throughput
must be verified separately. Suggested acceptance: run the preview with one
person, blink, move hands, walk out of view, check that overlays and mask clear,
and capture the 300-frame latency report at 720p with and without hands.

Official API documentation:
- https://ai.google.dev/edge/mediapipe/solutions/vision/face_landmarker/python
- https://ai.google.dev/edge/mediapipe/solutions/vision/pose_landmarker/python
- https://ai.google.dev/edge/mediapipe/solutions/vision/hand_landmarker/python
