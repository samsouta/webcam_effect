"""MediaPipe Tasks VIDEO adapters for one presenter; optional dependency."""
from contextlib import ExitStack
from pathlib import Path
import cv2
import numpy as np
from .tracking import TrackingResult


def points(landmarks):
    return tuple((float(p.x), float(p.y)) for p in landmarks)


def mask_for_frame(masks, shape):
    if not masks:
        return None
    mask = np.asarray(masks[0].numpy_view(), dtype=np.float32)
    if mask.ndim != 2 or not np.isfinite(mask).all():
        raise ValueError("Invalid pose segmentation mask")
    if mask.shape != shape:
        mask = cv2.resize(mask, (shape[1], shape[0]), interpolation=cv2.INTER_LINEAR)
    return np.clip(mask, 0, 1).astype(np.float32, copy=True)


class VisionSession:
    """One session per stream. Synchronous, no stale mask or background queue."""

    def __init__(self, face, pose, hands, image_factory, stack=None):
        self.face, self.pose, self.hands = face, pose, hands
        self.image_factory = image_factory
        self.stack = stack if stack is not None else ExitStack()
        self.last_ms = -1
        self.last_frame = None
        self.last_mask = None
        self.last_tracking = None
        self.closed = False

    @classmethod
    def open(cls, models: Path, *, enable_hands=True):
        names = ["face_landmarker.task", "pose_landmarker_lite.task"]
        if enable_hands:
            names.append("hand_landmarker.task")
        for name in names:
            if not (models / name).is_file():
                raise FileNotFoundError(f"Missing model: {models / name}; see PHASE2.md")
        try:
            import mediapipe as mp
            from mediapipe.tasks.python import vision
            from mediapipe.tasks.python import BaseOptions
        except ImportError as exc:
            raise RuntimeError("Install requirements-vision.txt first") from exc
        stack = ExitStack()
        try:
            def opts(name):
                return BaseOptions(model_asset_path=str(models / name))
            mode = vision.RunningMode.VIDEO
            face = stack.enter_context(vision.FaceLandmarker.create_from_options(
                vision.FaceLandmarkerOptions(base_options=opts(names[0]),
                    running_mode=mode, num_faces=1, output_face_blendshapes=True)))
            pose = stack.enter_context(vision.PoseLandmarker.create_from_options(
                vision.PoseLandmarkerOptions(base_options=opts(names[1]),
                    running_mode=mode, num_poses=1, output_segmentation_masks=True)))
            hands = None
            if enable_hands:
                hands = stack.enter_context(vision.HandLandmarker.create_from_options(
                    vision.HandLandmarkerOptions(base_options=opts(names[2]),
                        running_mode=mode, num_hands=2)))
            return cls(face, pose, hands, lambda rgb: mp.Image(
                image_format=mp.ImageFormat.SRGB, data=rgb), stack)
        except BaseException:
            stack.close()
            raise

    def track(self, frame):
        if self.closed:
            raise RuntimeError("Vision session closed")
        # Clear previous observations even if inference fails.
        self.last_frame = self.last_mask = self.last_tracking = None
        ms = max(self.last_ms + 1, int(frame.timestamp * 1000))
        self.last_ms = ms
        image = self.image_factory(cv2.cvtColor(frame.image, cv2.COLOR_BGR2RGB))
        face = self.face.detect_for_video(image, ms)
        pose = self.pose.detect_for_video(image, ms)
        hand = self.hands.detect_for_video(image, ms) if self.hands is not None else None
        mesh = points(face.face_landmarks[0]) if face.face_landmarks else ()
        # Anatomical right then left iris centers; not gaze direction.
        eyes = (mesh[468], mesh[473]) if len(mesh) >= 478 else ()
        scores = ({c.category_name: float(c.score) for c in face.face_blendshapes[0]}
                  if face.face_blendshapes else {})
        blink = ((scores["eyeBlinkRight"], scores["eyeBlinkLeft"])
                 if mesh and {"eyeBlinkRight", "eyeBlinkLeft"} <= scores.keys() else None)
        body = pose.pose_landmarks[0] if pose.pose_landmarks else ()
        groups = tuple(points(group) for group in hand.hand_landmarks) if hand else ()
        tracking = TrackingResult(face=mesh, eyes=eyes, body=points(body),
            hands=tuple(p for group in groups for p in group), hand_groups=groups,
            eye_blink=blink, body_visibility=tuple(float(p.visibility or 0) for p in body))
        mask = mask_for_frame(pose.segmentation_masks, frame.image.shape[:2]) if body else None
        self.last_frame, self.last_tracking, self.last_mask = frame, tracking, mask
        return tracking

    def segment(self, frame, tracking):
        if self.closed:
            raise RuntimeError("Vision session closed")
        if frame is not self.last_frame or tracking is not self.last_tracking:
            raise ValueError("Segmentation must follow tracking for the same frame")
        return self.last_mask

    def close(self):
        if not self.closed:
            self.closed = True
            self.last_frame = self.last_tracking = self.last_mask = None
            self.stack.close()

    def __enter__(self):
        return self

    def __exit__(self, *_):
        self.close()
