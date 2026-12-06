"""skifree_sim.py - a pretend slope for testing skifree.py's steering (used by test_demo.py; no game needed).
Same rules as SkiFree as far as steering goes: Down = straight, Left/Right turn a step, a third step = stopped."""
import random
import numpy as np
from skifree import SkiBrain

SPEED = {0: (0, 7), 1: (3, 6), 2: (5, 4), 3: (0, 0)}


def run(seed, frames=900, w=480, h=360):
    rng = random.Random(seed)
    obs = [(rng.randrange(-900, 900), rng.randrange(150, 9000), rng.choice([(14, 22), (10, 10), (24, 30)])) for _ in range(260)]
    cam_x, cam_y, heading, hits, b = 0.0, 0.0, 0, 0, SkiBrain()
    sx, sy, sw, sh = w // 2 - 6, int(h * 0.4), 12, 20
    hit_ids = set()
    for _ in range(frames):
        f = np.full((h, w, 3), 255, np.uint8)
        f[8:40, w - 110:w - 8] = (40, 40, 40)                       # the score box (stays put)
        for i, (ox, oy, (ow, oh)) in enumerate(obs):
            x, y = int(ox - cam_x), int(oy - cam_y)
            if -ow < x < w and -oh < y < h:
                f[max(0, y):max(0, y + oh), max(0, x):max(0, x + ow)] = (20, 120, 40)
                if x < sx + sw and x + ow > sx and y < sy + sh and y + oh > sy and i not in hit_ids:
                    hit_ids.add(i); hits += 1
        f[sy:sy + sh, sx:sx + sw] = (30, 30, 160)                   # the skier (stays put)
        for k in b.step(f):
            heading = 0 if k == 'down' else max(-3, min(3, heading + (1 if k == 'right' else -1)))
        vx, vy = SPEED[abs(heading)]
        cam_x += vx * (1 if heading > 0 else -1); cam_y += vy
    return hits, frames
