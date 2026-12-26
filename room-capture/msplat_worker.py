"""Train one prepared dataset with msplat in its own process. `room_capture.py train` starts it.

msplat prints to stdout from C++, so lines for the parent start with `@`.
"""

from __future__ import annotations

import json
import sys
from pathlib import Path

import msplat
import numpy as np
from PIL import Image


def main() -> None:
    job = json.loads(sys.argv[1])
    iterations = job["iterations"]
    config = msplat.TrainingConfig(
        iterations=iterations,
        sh_degree=3,
        sh_degree_interval=min(1000, max(1, iterations // 4)),
        num_downscales=job["downscales"],
        resolution_schedule=max(1, iterations // 3),
        # The loader centres and rescales the scene. This makes the export undo both.
        keep_crs=True,
        # The default is magenta. Splats stay slightly see-through, so it tints them in a viewer.
        bg_color=[0.0, 0.0, 0.0],
    )
    dataset = msplat.Dataset(
        job["dataset"], eval_mode=True, test_every=job["test_every"]
    )
    trainer = msplat.GaussianTrainer(dataset, config)
    trainer.train(
        lambda s: print(f"@{s.iteration} {s.splat_count}", flush=True),
        callback_every=100,
    )
    trainer.export_ply(job["ply"])
    for i in range(dataset.num_test):
        pixels = np.clip(trainer.render(i, use_test=True), 0, 1)
        name = f"{i * job['test_every']:05d}.png"
        Image.fromarray(np.round(pixels * 255).astype(np.uint8)).save(
            Path(job["renders"]) / name
        )


if __name__ == "__main__":
    main()
