import contextlib
import io
import json
from pathlib import Path
import tempfile
import unittest
import cv2
import numpy as np
from chaw_engine.assets import AssetStore
from chaw_engine.effects import EffectManager, Passthrough
from chaw_engine.frame import Frame, FrameManager
from chaw_engine.main import main
from chaw_engine.pipeline import Pipeline
from chaw_engine.rendering import CpuRenderer
from chaw_engine.tracking import TrackingResult


class EngineTests(unittest.TestCase):
    def setUp(self):
        self.image = np.zeros((64, 80, 3), dtype=np.uint8)
        self.frame = Frame(self.image, 30, 1.0)

    def test_frame_sequence(self):
        manager = FrameManager(30)
        self.assertEqual(manager.next(self.image).index, 0)
        self.assertAlmostEqual(manager.next(self.image).timestamp, 1 / 30)

    def test_frame_invalid(self):
        with self.assertRaises(ValueError):
            Frame(np.zeros((2, 2)), 0, 0)
        with self.assertRaises(ValueError):
            FrameManager(float('nan'))

    def test_passthrough_independent_copy(self):
        result = Pipeline().process(self.frame)
        np.testing.assert_array_equal(result.frame.image, self.image)
        self.assertFalse(np.shares_memory(result.frame.image, self.image))
        self.assertEqual((result.frame.index, result.frame.timestamp), (30, 1.0))
        self.assertGreaterEqual(result.processing_ms, 0)

    def test_particles_deterministic_and_switchable(self):
        pipeline = Pipeline('particles-demo')
        out = pipeline.process(self.frame).frame.image
        self.assertTrue(out.any())
        np.testing.assert_array_equal(out, pipeline.process(self.frame).frame.image)
        self.assertFalse(self.image.any())
        pipeline.select_effect('none')
        self.assertFalse(pipeline.process(self.frame).frame.image.any())

    def test_effect_registry(self):
        manager = EffectManager()
        manager.register('custom', Passthrough())
        self.assertIsInstance(manager.get('custom'), Passthrough)
        with self.assertRaises(ValueError):
            manager.register('custom', Passthrough())
        with self.assertRaises(ValueError):
            manager.get('missing')

    def test_composite(self):
        bg = np.zeros((1, 3, 3), dtype=np.uint8)
        fg = np.full_like(bg, 200)
        alpha = np.array([[0, 0.5, 1]], dtype=np.float32)
        output = CpuRenderer().composite(bg, fg, alpha)
        np.testing.assert_array_equal(output[0, :, 0], [0, 100, 200])
        with self.assertRaises(ValueError):
            CpuRenderer().composite(bg, fg, alpha + 1)

    def test_injected_stages(self):
        calls = []
        class Tracker:
            def track(self, frame):
                calls.append('track')
                return TrackingResult(eyes=((0.1, 0.2),))
        class Segmenter:
            def segment(self, frame, tracking):
                calls.append('segment')
                assert tracking.eyes == ((0.1, 0.2),)
                return np.ones(frame.image.shape[:2], dtype=np.float32)
        class Effect:
            def render(self, context):
                calls.append('effect')
                assert context.mask is not None
                return context.renderer.composite(context.frame.image,
                    np.full_like(context.frame.image, 100), context.mask)
        effects = EffectManager()
        effects.register('test', Effect())
        output = Pipeline('test', tracker=Tracker(), segmenter=Segmenter(), effects=effects).process(self.frame)
        self.assertEqual(calls, ['track', 'segment', 'effect'])
        self.assertTrue((output.frame.image == 100).all())

    def test_invalid_mask(self):
        class BadSegmenter:
            def segment(self, frame, tracking):
                return np.zeros((1, 1), dtype=np.float32)
        with self.assertRaises(ValueError):
            Pipeline(segmenter=BadSegmenter()).process(self.frame)

    def test_invalid_effect_output(self):
        class BadEffect:
            def render(self, context):
                return np.zeros((1, 1, 3), dtype=np.uint8)
        effects = EffectManager()
        effects.register('bad', BadEffect())
        with self.assertRaises(ValueError):
            Pipeline('bad', effects=effects).process(self.frame)

    def test_asset_rgba_and_path_guard(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            image = np.array([[[10, 20, 30, 40]]], dtype=np.uint8)
            self.assertTrue(cv2.imwrite(str(root / 'a.png'), image))
            assets = AssetStore(root)
            np.testing.assert_array_equal(assets.load_rgba('a.png'), [[[30, 20, 10, 40]]])
            with self.assertRaises(ValueError):
                assets.load_rgba('../outside.png')
            with self.assertRaises(FileNotFoundError):
                assets.load_rgba('missing.png')

    def test_cli(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / 'preview.png'
            output = io.StringIO()
            with contextlib.redirect_stdout(output):
                self.assertEqual(main(['--frames', '3', '--width', '80', '--height', '64',
                                       '--effect', 'particles-demo', '--output', str(path)]), 0)
            report = json.loads(output.getvalue())
            self.assertEqual(report['frames'], 3)
            self.assertEqual(report['resolution'], [80, 64])
            self.assertEqual(cv2.imread(str(path)).shape, (64, 80, 3))


if __name__ == '__main__':
    unittest.main()
