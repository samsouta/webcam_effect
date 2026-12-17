# Phase 3 — GPU compositor and sprite particles

From python_engine/ with the existing virtual environment active:

```sh
python -m pip install -e .
python -m pip install torch
python -m chaw_engine.render_preview --backend auto
python -m chaw_engine.render_preview --backend mps --frames 300 --headless
python -m chaw_engine.benchmark --width 1280 --height 720 --frames 60
python -m unittest discover -s tests -v
```

Torch is optional: --backend cpu runs without it. Auto probes MPS then CUDA and
falls back to NumPy CPU with an explicit reason. Forced GPU mode errors instead
of silently falling back. A runtime GPU failure in auto mode switches to CPU
for the rest of that stream; report records the final backend and reason.
The same renderer implements the existing Pipeline renderer contract.

The preview uses the existing crow PNG sequence as a debug sprite, repeating
bursts every three seconds. It is not the finished vanish effect. Use
--assets /path/to/Art and --sequence relative/path to select another sequence.
PNG frames are decoded on demand into a read-only 64 MiB LRU cache; oversized
frames are not retained. No duplicate art or model files are committed.
Animation sampling uses elapsed stream time, not capture frame count.

The bounded particle emitter uses normalized positions, deterministic seeded
velocities, lifetime and fade. Sprites are clipped at frame edges and layered
in premultiplied alpha space before conversion to the BGR compositor contract.
Sprite decoding, resizing, layer construction and camera I/O remain CPU work;
only the final full-frame composite runs on GPU. Texture cache is CPU memory,
not GPU-resident texture storage. Each frame transfers buffers to/from GPU,
so GPU may be slower than CPU for some workloads. No claim of real-time GPU
performance is made. Compare observed FPS and p95 latency on the target Mac.

Phase 3 adds a separate renderer preview; Phase 2 vision preview and Phase 0/1
commands are unchanged. Phase 4 will connect tracking, masks, trigger state
and the actual eye/blood/crow effects to these primitives.

Automated tests cover CPU/Torch CPU parity, fallback, cache eviction,
animation timing, clipping, overlap and particle expiry. Physical camera,
Apple MPS, CUDA, and real artwork performance require target hardware tests.
