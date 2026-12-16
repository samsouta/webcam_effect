import unittest
from unittest.mock import patch
import numpy as np
from chaw_engine.gpu import RenderBackend, TorchRenderer
from chaw_engine.rendering import CpuRenderer
from chaw_engine.sprites import Animation, SpriteLayer, TextureCache
from chaw_engine.sprite_particles import SpriteParticles


class Store:
    def __init__(self):
        self.calls = []

    def load_rgba(self, path):
        self.calls.append(path)
        return np.full((2, 2, 4), 255, np.uint8)


class RenderTests(unittest.TestCase):
    def test_cpu_backend(self):
        self.assertEqual(RenderBackend("cpu").report()["active"], "cpu")

    def test_auto_fallback(self):
        with patch("chaw_engine.gpu.TorchRenderer", side_effect=RuntimeError("unavailable")):
            backend = RenderBackend()
            self.assertEqual(backend.active, "cpu")
            self.assertIn("unavailable", backend.fallback_reason)
            with self.assertRaises(RuntimeError):
                RenderBackend("mps")

    def test_runtime_fallback(self):
        backend = RenderBackend("cpu")
        backend.requested, backend.active = "auto", "torch-mps"
        with patch.object(backend.impl, "composite", side_effect=RuntimeError("lost device")):
            image = np.zeros((2, 2, 3), np.uint8)
            result = backend.composite(image, image+100, np.full((2, 2), .5, np.float32))
        self.assertTrue((result == 50).all())
        self.assertEqual(backend.active, "cpu")

    def test_torch_cpu_parity(self):
        try:
            renderer = TorchRenderer("cpu")
        except ImportError:
            self.skipTest("Optional Torch missing")
        rng = np.random.default_rng(5)
        a = rng.integers(0, 256, (8, 9, 3), dtype=np.uint8)
        b = rng.integers(0, 256, a.shape, dtype=np.uint8)
        alpha = rng.random(a.shape[:2], dtype=np.float32)
        ref = CpuRenderer().composite(a, b, alpha)
        out = renderer.composite(a, b, alpha)
        self.assertLessEqual(np.abs(ref.astype(int)-out.astype(int)).max(), 1)

    def test_cache_lru(self):
        store = Store()
        cache = TextureCache(store, 32)
        first = cache.get("a")
        cache.get("b")
        self.assertIs(cache.get("a"), first)
        cache.get("c")
        self.assertEqual(list(cache.entries), ["a", "c"])
        self.assertEqual(cache.bytes, 32)
        self.assertFalse(first.flags.writeable)

    def test_oversize_not_cached(self):
        cache = TextureCache(Store(), 8)
        cache.get("a")
        self.assertEqual(cache.bytes, 0)

    def test_animation_timing(self):
        anim = Animation(("a", "b"), fps=2)
        self.assertEqual(anim.path_at(.5), "b")
        self.assertIsNone(anim.path_at(1))
        self.assertEqual(Animation(("a", "b"), 2, True).path_at(1), "a")

    def test_layer_clipping_and_channel_order(self):
        layer = SpriteLayer(3, 3)
        sprite = np.array([[[255, 0, 0, 255]]], np.uint8)
        layer.draw(sprite, -1, -1, 2, 2)
        out = layer.composite(np.zeros((3, 3, 3), np.uint8), CpuRenderer())
        self.assertEqual(out[0, 0].tolist(), [0, 0, 255])
        self.assertEqual(np.count_nonzero(out), 1)

    def test_layer_overlap(self):
        layer = SpriteLayer(1, 1)
        sprite = np.array([[[255, 0, 0, 255]]], np.uint8)
        layer.draw(sprite, 0, 0, 1, 1, .5)
        layer.draw(sprite, 0, 0, 1, 1, .5)
        self.assertAlmostEqual(float(layer.alpha[0, 0]), .75)
        out = layer.composite(np.zeros((1, 1, 3), np.uint8), CpuRenderer())
        self.assertEqual(int(out[0, 0, 2]), 191)

    def test_particle_limit_and_expiry(self):
        particles = SpriteParticles(Animation(("a",), loop=True), TextureCache(Store()), limit=2)
        particles.emit(0, .5, .5, count=100, lifetime=1)
        self.assertEqual(len(particles.particles), 2)
        frame = np.zeros((16, 16, 3), np.uint8)
        self.assertTrue(particles.render(frame, CpuRenderer(), 0).any())
        self.assertFalse(frame.any())
        self.assertFalse(particles.render(frame, CpuRenderer(), 1).any())
        with self.assertRaises(ValueError):
            particles.advance(0)
