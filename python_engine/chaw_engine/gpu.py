"""Optional Torch renderer; explicit selection and observable fallback."""
import numpy as np
from .rendering import CpuRenderer


class TorchRenderer:
    def __init__(self, device):
        import torch
        self.torch, self.device = torch, device
        if device not in ("cpu", "mps", "cuda"):
            raise ValueError("Unknown Torch device")
        if device == "mps" and not torch.backends.mps.is_available():
            raise RuntimeError("MPS unavailable")
        if device == "cuda" and not torch.cuda.is_available():
            raise RuntimeError("CUDA unavailable")

    def composite(self, background, foreground, alpha):
        if (background.shape != foreground.shape or background.ndim != 3
                or background.shape[2] != 3 or background.dtype != np.uint8
                or foreground.dtype != np.uint8 or alpha.shape != background.shape[:2]
                or not np.issubdtype(alpha.dtype, np.floating)
                or not np.isfinite(alpha).all() or np.any(alpha < 0) or np.any(alpha > 1)):
            raise ValueError("Invalid BGR images or alpha")
        torch = self.torch
        with torch.inference_mode():
            b, f, a = (torch.from_numpy(np.ascontiguousarray(x)).to(self.device)
                       for x in (background, foreground, alpha.astype(np.float32)))
            a = a.unsqueeze(-1)
            return (b.float() * (1 - a) + f.float() * a).round().to(torch.uint8).cpu().numpy()


class RenderBackend:
    """One GPU failure in auto mode switches permanently to CPU for this stream."""
    def __init__(self, requested="auto"):
        if requested not in ("auto", "cpu", "mps", "cuda", "torch-cpu"):
            raise ValueError("Unknown render backend")
        self.requested = requested
        self.active = "cpu"
        self.fallback_reason = None
        self.impl = CpuRenderer()
        if requested == "cpu":
            return
        candidates = ("mps", "cuda") if requested == "auto" else (
            "cpu" if requested == "torch-cpu" else requested,)
        reasons = []
        for device in candidates:
            try:
                renderer = TorchRenderer(device)
                sample = np.zeros((2, 2, 3), np.uint8)
                result = renderer.composite(sample, sample + 100, np.full((2, 2), .5, np.float32))
                if not np.all(result == 50):
                    raise RuntimeError("Backend parity probe failed")
                self.impl, self.active = renderer, "torch-" + device
                return
            except (ImportError, RuntimeError, NotImplementedError, OSError) as exc:
                reasons.append(f"{device}: {exc}")
        if requested != "auto":
            raise RuntimeError("; ".join(reasons))
        self.fallback_reason = "; ".join(reasons)

    def composite(self, background, foreground, alpha):
        try:
            return self.impl.composite(background, foreground, alpha)
        except (RuntimeError, NotImplementedError) as exc:
            if self.requested != "auto" or self.active == "cpu":
                raise
            self.fallback_reason = f"{self.active}: {exc}"
            self.impl, self.active = CpuRenderer(), "cpu"
            return self.impl.composite(background, foreground, alpha)

    def report(self):
        return {"requested": self.requested, "active": self.active,
                "fallback_reason": self.fallback_reason}
