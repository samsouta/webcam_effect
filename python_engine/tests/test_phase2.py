import unittest
from contextlib import ExitStack
from pathlib import Path
from types import SimpleNamespace as NS
import tempfile
import numpy as np
from chaw_engine.frame import Frame
from chaw_engine.pipeline import Pipeline
from chaw_engine.vision import VisionSession, mask_for_frame
from chaw_engine.vision_preview import VisionDebug
from chaw_engine.effects import EffectManager


class Detector:
    def __init__(self, result):
        self.result, self.calls = result, []

    def detect_for_video(self, image, ms):
        self.calls.append((image.copy(), ms))
        return self.result


def fake_session():
    pt = NS(x=.4, y=.5, visibility=.8)
    face = Detector(NS(face_landmarks=[[pt] * 478], face_blendshapes=[[
        NS(category_name="eyeBlinkRight", score=.7),
        NS(category_name="eyeBlinkLeft", score=.8)]]))
    pose = Detector(NS(pose_landmarks=[[pt] * 33], segmentation_masks=[
        NS(numpy_view=lambda: np.full((2, 2), .7, np.float32))]))
    hand = Detector(NS(hand_landmarks=[[pt] * 21, [pt] * 21]))
    return VisionSession(face, pose, hand, lambda image: image)


class VisionTests(unittest.TestCase):
    def setUp(self):
        self.image = np.zeros((8, 10, 3), np.uint8)
        self.image[:, :, 0] = 12
        self.frame = Frame(self.image, 0, 0)

    def test_landmarks_and_mask(self):
        with fake_session() as session:
            t = session.track(self.frame)
            self.assertEqual((len(t.face), len(t.eyes), len(t.body), len(t.hands)),
                             (478, 2, 33, 42))
            self.assertEqual(len(t.hand_groups), 2)
            self.assertEqual(t.eye_blink, (.7, .8))
            self.assertEqual(t.body_visibility[0], .8)
            mask = session.segment(self.frame, t)
            self.assertEqual(mask.shape, (8, 10))
            self.assertEqual(mask.dtype, np.float32)
            np.testing.assert_allclose(mask, .7)
            self.assertEqual(session.face.calls[0][0][0, 0].tolist(), [0, 0, 12])

    def test_strict_timestamps(self):
        with fake_session() as session:
            session.track(self.frame)
            session.track(Frame(self.image, 1, .0001))
            self.assertEqual([c[1] for c in session.face.calls], [0, 1])
            self.assertEqual([c[1] for c in session.pose.calls], [0, 1])

    def test_no_stale_observations(self):
        with fake_session() as session:
            old = session.track(self.frame)
            session.face.result = NS(face_landmarks=[], face_blendshapes=[])
            session.pose.result = NS(pose_landmarks=[], segmentation_masks=[])
            session.hands.result = NS(hand_landmarks=[])
            new = Frame(self.image, 1, .1)
            t = session.track(new)
            self.assertEqual((t.face, t.eyes, t.body, t.hands), ((), (), (), ()))
            self.assertIsNone(t.eye_blink)
            self.assertIsNone(session.segment(new, t))
            with self.assertRaises(ValueError):
                session.segment(self.frame, old)

    def test_failure_invalidates_cache(self):
        with fake_session() as session:
            old = session.track(self.frame)
            session.pose.detect_for_video = lambda *_: (_ for _ in ()).throw(RuntimeError("fail"))
            with self.assertRaises(RuntimeError):
                session.track(Frame(self.image, 1, .1))
            with self.assertRaises(ValueError):
                session.segment(self.frame, old)

    def test_mask_validation(self):
        with self.assertRaises(ValueError):
            mask_for_frame([NS(numpy_view=lambda: np.array([[np.nan]]))], (8, 10))
        self.assertIsNone(mask_for_frame([], (8, 10)))

    def test_pipeline_preview(self):
        with fake_session() as session:
            effects = EffectManager()
            effects.register("debug", VisionDebug())
            out = Pipeline("debug", tracker=session, segmenter=session, effects=effects).process(self.frame)
            self.assertEqual(out.frame.image.shape, self.image.shape)
            self.assertFalse(np.array_equal(out.frame.image, self.image))
            self.assertTrue((self.image[:, :, 0] == 12).all())

    def test_close_and_missing_models(self):
        stack = ExitStack()
        calls = []
        stack.callback(lambda: calls.append("closed"))
        session = VisionSession(None, None, None, None, stack)
        session.close()
        session.close()
        self.assertEqual(calls, ["closed"])
        with self.assertRaises(RuntimeError):
            session.track(self.frame)
        with tempfile.TemporaryDirectory() as directory:
            with self.assertRaises(FileNotFoundError):
                VisionSession.open(Path(directory))

    def test_hands_disabled(self):
        with fake_session() as session:
            session.hands = None
            t = session.track(self.frame)
            self.assertEqual(t.hand_groups, ())
            self.assertEqual(len(t.body), 33)
