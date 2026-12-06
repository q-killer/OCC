"""skifree.py - the steering for SkiFree, from pictures alone (no game internals).

SkiFree keeps the skier near the middle of the window and scrolls the slope up past him. So:
  1. find the skier: the dark shape near the middle that stays put while everything else scrolls
     (the score box in the top corner also stays put; it is ignored because it isn't near the middle)
  2. look at the strip of snow just below him: anything that isn't white is in the way
     (trees, rocks, stumps, dogs, other skiers, lift poles)
  3. head for the nearest clear gap: straight down when clear, angled left or right around obstacles
Keys: Down = point straight down, Left/Right = turn one step (two steps is a steep angle; three would stop).
SkiBrain.step(frame) takes an RGB numpy array of the window's inside and returns the keys to press now.
"""
import numpy as np

WHITE = 235                                       # a pixel counts as snow if all three channels are at least this


def _components(mask):
    """Bounding boxes of connected blobs in a boolean array (4-neighbour flood fill on a coarse grid)."""
    h, w = mask.shape
    seen = np.zeros_like(mask, dtype=bool)
    boxes = []
    ys, xs = np.nonzero(mask)
    for y0, x0 in zip(ys, xs):
        if seen[y0, x0]:
            continue
        stack = [(y0, x0)]
        seen[y0, x0] = True
        y1 = y2 = y0; x1 = x2 = x0; n = 0
        while stack:
            y, x = stack.pop(); n += 1
            y1, y2, x1, x2 = min(y1, y), max(y2, y), min(x1, x), max(x2, x)
            for a, b in ((y + 1, x), (y - 1, x), (y, x + 1), (y, x - 1)):
                if 0 <= a < h and 0 <= b < w and mask[a, b] and not seen[a, b]:
                    seen[a, b] = True
                    stack.append((a, b))
        boxes.append((y1, x1, y2 + 1, x2 + 1, n))
    return boxes


class SkiBrain:
    def __init__(self, look_px=110, margin_px=6):
        self.look = look_px            # how far ahead (down the screen) to look
        self.margin = margin_px        # extra room on each side of the skier
        self.prev = None
        self.skier = None              # (top, left, bottom, right)
        self.heading = 0               # what we last asked for: -2..2 (0 = straight down)
        self.turning = 0               # frames left in the current dodge
        self.dodges = 0
        self.still = 0                 # frames in a row with no scrolling (a crash, or stopped)
        self.crashes = 0

    def find_skier(self, frame):
        """Static dark pixels between this frame and the last, nearest the middle."""
        if self.prev is None or self.prev.shape != frame.shape:
            return None
        dark = (frame < WHITE).any(axis=2)
        same = (np.abs(frame.astype(np.int16) - self.prev.astype(np.int16)).sum(axis=2) < 30)
        static = dark & same
        small = static[::2, ::2]                                   # coarse grid: fast enough at 30 frames a second
        h, w = frame.shape[:2]
        best = None
        for y1, x1, y2, x2, n in _components(small):
            if n < 6:
                continue
            cy, cx = (y1 + y2), (x1 + x2)                           # centre, in full-size pixels (x2 from the coarse grid)
            d = abs(cx - w / 2) + 0.5 * abs(cy - h * 0.45)
            if (y2 - y1) * 2 > h * 0.25 or (x2 - x1) * 2 > w * 0.2:
                continue                                           # too big to be the skier (the score box, a lift)
            if best is None or d < best[0]:
                best = (d, (y1 * 2, x1 * 2, y2 * 2, x2 * 2))
        return best[1] if best and best[0] < w * 0.25 else None

    def step(self, frame):
        keys = []
        h, w = frame.shape[:2]
        if self.prev is not None and self.prev.shape == frame.shape:
            moved = np.abs(frame.astype(np.int16) - self.prev.astype(np.int16)).sum() > 255 * 40
            self.still = 0 if moved else self.still + 1
            if self.still == 12:                                     # ~0.4 s without the slope moving
                self.crashes += 1
                keys.append('down')                                  # get going again
        s = self.find_skier(frame)
        if s:
            self.skier = s
        self.prev = frame.copy()
        if not self.skier:
            return keys or ['down']
        top, left, bottom, right = self.skier
        y1, y2 = min(h, bottom + 2), min(h, bottom + self.look)
        if y2 - y1 < 10:
            return keys
        band = (frame[y1:y2] < WHITE).any(axis=2)                     # True where something is in the way
        cols = band.any(axis=0)
        half = (right - left) // 2 + self.margin
        cx = (left + right) // 2
        blocked = np.convolve(cols.astype(np.int32), np.ones(2 * half + 1, dtype=np.int32), mode='same') > 0
        near = (frame[y1:min(h, y1 + self.look // 2)] < WHITE).any(axis=2).any(axis=0)
        near_block = np.convolve(near.astype(np.int32), np.ones(2 * half + 1, dtype=np.int32), mode='same') > 0
        want = self.heading
        if not blocked[cx] and not near_block[cx]:
            want = 0 if self.turning <= 0 else self.heading
        else:
            free = np.nonzero(~blocked)[0]
            if free.size:
                target = free[np.argmin(np.abs(free - cx))]
                off = target - cx
                want = 0 if off == 0 else (-1 if off < 0 else 1) * (2 if abs(off) > 2 * half or near_block[cx] else 1)
            else:
                want = -2 if cx > w // 2 else 2                        # wall of trees: cut hard toward the middle
            if want != 0 and self.heading == 0:
                self.dodges += 1
            self.turning = 6
        self.turning -= 1
        if want != self.heading:
            cur = self.heading
            if want == 0 or (want > 0) != (cur > 0):
                keys.append('down'); cur = 0                          # straight down first: also re-syncs our count
            delta = want - cur                                        # Right turns one step right, Left one step left
            keys += ['right' if delta > 0 else 'left'] * abs(delta)
            self.heading = want
        return keys
