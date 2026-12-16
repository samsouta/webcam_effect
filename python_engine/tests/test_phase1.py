import unittest
import numpy as np
from chaw_engine.camera import run_camera
from chaw_engine.benchmark import benchmark, measure


class FakeCapture:
    def __init__(self, opened=True, readable=True):
        self.opened, self.readable = opened, readable
        self.released = False
        self.settings = []

    def isOpened(self):
        return self.opened

    def set(self, prop, value):
        self.settings.append((prop, value))

    def read(self):
        return self.readable, np.zeros((24, 32, 3), dtype=np.uint8) if self.readable else None

    def release(self):
        self.released = True


class CameraTests(unittest.TestCase):
    def test_headless_capture(self):
        cap = FakeCapture()
        report = run_camera(frames=3, preview=False, capture_factory=lambda _: cap)
        self.assertEqual(report["frames"], 3)
        self.assertEqual(report["resolution"], [32, 24])
        self.assertEqual(len(cap.settings), 3)
        self.assertTrue(cap.released)
        self.assertGreater(report["observed_fps"], 0)

    def test_release_on_open_failure(self):
        cap = FakeCapture(opened=False)
        with self.assertRaises(RuntimeError):
            run_camera(frames=1, preview=False, capture_factory=lambda _: cap)
        self.assertTrue(cap.released)

    def test_release_on_read_failure(self):
        cap = FakeCapture(readable=False)
        with self.assertRaises(RuntimeError):
            run_camera(frames=1, preview=False, capture_factory=lambda _: cap)
        self.assertTrue(cap.released)

    def test_invalid_settings(self):
        with self.assertRaises(ValueError):
            run_camera(preview=False)
        with self.assertRaises(ValueError):
            run_camera(fps=0)


class BenchmarkTests(unittest.TestCase):
    def test_numpy(self):
        report = benchmark(32, 24, 3, 1, 30, ())
        row = report["backends"][0]
        self.assertEqual(row["backend"], "numpy-cpu")
        self.assertEqual(row["status"], "ok")
        self.assertGreaterEqual(row["end_to_end"]["p95_ms"], 0)

    def test_torch_cpu_or_unavailable(self):
        row = benchmark(32, 24, 2, 1, 30, ("cpu",))["backends"][1]
        self.assertIn(row["status"], ("ok", "unavailable"))
        if row["status"] == "ok":
            self.assertLessEqual(row["max_pixel_error"], 1)

    def test_sync_and_warmup(self):
        calls = []
        measure(lambda: calls.append("op"), lambda: calls.append("sync"), 2, 1)
        self.assertEqual(calls, ["op", "sync", "sync", "op", "sync",
                                 "sync", "op", "sync"])

    def test_invalid_settings(self):
        with self.assertRaises(ValueError):
            benchmark(iterations=0)
