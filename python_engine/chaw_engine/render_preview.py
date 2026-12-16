"""Exercise the selected renderer and animated sprites on a local camera."""
import argparse
import json
from pathlib import Path
from .assets import AssetStore
from .camera import run_camera
from .effects import EffectManager
from .gpu import RenderBackend
from .pipeline import Pipeline
from .sprites import Animation, TextureCache
from .sprite_particles import SpriteParticles


class SpriteDemo:
    def __init__(self, particles):
        self.particles = particles
        self.next_burst = 0.0

    def render(self, context):
        now = context.frame.timestamp
        if now >= self.next_burst:
            self.particles.emit(now, .5, .5)
            self.next_burst = now+3
        return self.particles.render(context.frame.image, context.renderer, now)


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--backend", choices=("auto", "cpu", "mps", "cuda", "torch-cpu"), default="auto")
    parser.add_argument("--assets", type=Path, default=Path("../Sources/ChawEffects/Art"))
    parser.add_argument("--sequence", default="itachi_crow_vanish_60_frames/frames")
    parser.add_argument("--camera", type=int, default=0)
    parser.add_argument("--width", type=int, default=1280)
    parser.add_argument("--height", type=int, default=720)
    parser.add_argument("--fps", type=int, default=30)
    parser.add_argument("--frames", type=int, default=0)
    parser.add_argument("--headless", action="store_true")
    args = parser.parse_args(argv)
    try:
        root = args.assets.resolve()
        folder = (root / args.sequence).resolve()
        if not folder.is_relative_to(root):
            raise ValueError("Sequence escapes asset root")
        paths = tuple(str(p.relative_to(root)) for p in sorted(folder.glob("frame_*.png")))
        animation = Animation(paths, fps=24, loop=True)
        backend = RenderBackend(args.backend)
        cache = TextureCache(AssetStore(root))
        cache.get(paths[0])
        effects = EffectManager()
        effects.register("sprite-demo", SpriteDemo(SpriteParticles(animation, cache)))
        pipeline = Pipeline("sprite-demo", renderer=backend, effects=effects)
        report = run_camera(args.camera, args.width, args.height, args.fps,
                            args.frames, not args.headless, pipeline=pipeline)
        report["renderer"] = backend.report()
        report["texture_cache_bytes"] = cache.bytes
        print(json.dumps(report, indent=2))
    except (OSError, RuntimeError, ValueError, ImportError) as exc:
        parser.exit(1, f"Render error: {exc}\n")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
