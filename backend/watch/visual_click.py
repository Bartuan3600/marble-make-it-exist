"""Local visual click targets. A recorded point selects a patch, never a replay coordinate."""
from __future__ import annotations

import hashlib
import math
import re
from dataclasses import dataclass
from pathlib import Path


@dataclass(frozen=True)
class Frame:
    width: int
    height: int
    pixels: bytes  # one luminance byte per pixel, top row first
    bounds: tuple  # window in Quartz desktop points

    def __post_init__(self):
        if (min(self.width, self.height) < 12 or max(self.width, self.height) > 1024
                or len(self.pixels) != self.width * self.height or min(self.bounds[2:]) <= 0):
            raise ValueError("Unsupported window image.")

    def point(self, x, y):
        left, top, w, h = self.bounds
        return math.floor(left + (x + .5) * w / self.width), math.floor(top + (y + .5) * h / self.height)

    def pixel(self, point):
        left, top, w, h = self.bounds
        x, y = point
        if not (left <= x < left + w and top <= y < top + h):
            raise ValueError("Click outside the recorded window.")
        return int((x-left) * self.width / w), int((y-top) * self.height / h)


def decode(jpeg, bounds):
    import Quartz as q
    from Foundation import NSData
    data = NSData.dataWithBytes_length_(jpeg, len(jpeg))
    source = q.CGImageSourceCreateWithData(data, None)
    image = q.CGImageSourceCreateImageAtIndex(source, 0, None) if source else None
    if not image:
        raise ValueError("Window image unavailable. Record this step again.")
    w, h = q.CGImageGetWidth(image), q.CGImageGetHeight(image)
    if max(w, h) > 1024:
        raise ValueError("Window image too large.")
    buf = bytearray(w * h)
    ctx = q.CGBitmapContextCreate(buf, w, h, 8, w, q.CGColorSpaceCreateDeviceGray(), q.kCGImageAlphaNone)
    if not ctx:
        raise ValueError("Could not read the window image.")
    q.CGContextDrawImage(ctx, ((0, 0), (w, h)), image)
    return Frame(w, h, bytes(buf), bounds)


def reference(data, bounds, point):
    left, top, w, h = bounds
    x, y = point
    if not data or not (left <= x < left+w and top <= y < top+h):
        return None
    return dict(x=x-left, y=y-top, width=w, height=h, sha256=hashlib.sha256(data).hexdigest())


def load_reference(folder: Path, step):
    ref = step["anchor"]["image"]
    filename = step["frames"]["before"]
    if not re.fullmatch(r"[0-9]{1,3}-before\.jpg", filename):
        raise ValueError("Missing visual reference.")
    path = folder / filename
    if path.is_symlink() or not path.is_file() or path.stat().st_size > 2_000_000:
        raise ValueError("Missing visual reference.")
    data = path.read_bytes()
    if hashlib.sha256(data).hexdigest() != ref["sha256"]:
        raise ValueError("The recorded image changed. Record this step again.")
    w, h, x, y = (ref[k] for k in ("width", "height", "x", "y"))
    if not all(isinstance(n, (float, int)) and math.isfinite(n) and 0 <= n <= 32768 for n in (w, h, x, y)):
        raise ValueError("Invalid visual reference.")
    frame = decode(data, (0, 0, w, h))
    return frame, frame.pixel((x, y))


class MissingTarget(ValueError):
    """The next page may still be loading."""


def locate(original: Frame, pixel, live: Frame):
    """Match distinctive local structure across the window. Reject repeated or weak matches."""
    x, y = pixel
    ow, oh = original.width, original.height
    w, h = live.width, live.height
    # Compare the same physical patch when the window was resized or moved to another display.
    sx = w / live.bounds[2] * original.bounds[2] / ow
    sy = h / live.bounds[3] * original.bounds[3] / oh
    if not (.45 <= sx <= 2.2 and .45 <= sy <= 2.2):
        raise ValueError("Restore the recorded window size.")
    rx, ry = min(24, max(10, ow // 20)), min(16, max(8, oh // 18))
    samples = [(round(i*sx), round(j*sy), original.pixels[(y+j)*ow+x+i])
               for j in range(max(-y, -ry), min(oh-y, ry+1), 2)
               for i in range(max(-x, -rx), min(ow-x, rx+1), 2)]
    mean = sum(v for _, _, v in samples) / len(samples)
    deviation = sum(abs(v-mean) for _, _, v in samples) / len(samples)
    if deviation < 12:
        raise ValueError("Too little visual detail. Record a distinct icon or label.")
    # Search for a rare tone first. bytes.find skips flat areas in native code.
    hist = [0] * 16
    for v in live.pixels:
        hist[v >> 4] += 1
    dx, dy, tone = min(samples, key=lambda s: sum(hist[max(0, (s[2] >> 4)-2):(s[2] >> 4)+3]))
    mask = live.pixels.translate(bytes(int(abs(v-tone) <= 35) for v in range(256)))
    left, right = -min(i for i, _, _ in samples), w-max(i for i, _, _ in samples)
    top, bottom = -min(j for _, j, _ in samples), h-max(j for _, j, _ in samples)
    probes = sorted(((j*w+i, v) for i, j, v in samples), key=lambda s: -abs(s[1]-mean))
    probes = probes[::3] + probes[1::3] + probes[2::3]
    # A handful of dispersed samples eliminate most candidates on busy screens.
    quick = probes[::max(1, len(probes)//12)][:12]
    candidates = []
    limit = min(23, deviation * .52) * len(probes)
    pos = mask.find(b"\x01")
    while pos >= 0:
        a, b = pos % w - dx, pos // w - dy
        pos = mask.find(b"\x01", pos+1)
        if not (left <= a < right and top <= b < bottom):
            continue
        center = b*w+a
        mismatch = 0
        for offset, value in quick:
            mismatch += abs(live.pixels[center+offset] - value)
            if mismatch > 480:
                break
        if mismatch > 480:
            continue
        cost = 0
        for offset, value in probes:
            cost += abs(live.pixels[center+offset] - value)
            if cost > limit:
                break
        else:
            candidates.append((cost / len(probes), a, b))
            if len(candidates) > 256:
                raise ValueError("Too many similar targets.")
    if not candidates:
        raise MissingTarget("Recorded icon missing. Restore the screen or record again.")
    best, a, b = min(candidates)
    if any(cost < best+6 and max(abs(i-a), abs(j-b)) > 4 for cost, i, j in candidates):
        raise ValueError("Several targets look alike. Choose a more distinctive control.")
    return a, b


def changed(before, after, pixel):
    """Ignore tiny compression noise, cursors and unrelated activity elsewhere in the window."""
    if (before.width, before.height, before.bounds) != (after.width, after.height, after.bounds):
        return False
    x, y = pixel
    w = before.width
    count = sum(abs(before.pixels[j*w+i] - after.pixels[j*w+i]) >= 28
                for j in range(max(0, y-24), min(before.height, y+25))
                for i in range(max(0, x-32), min(w, x+33)))
    return count >= 32


def window_bounds(q, wid):
    info = q.CGWindowListCopyWindowInfo(q.kCGWindowListOptionIncludingWindow, wid)
    if not info:
        return None
    b = info[0][q.kCGWindowBounds]
    return tuple(b[k] for k in ("X", "Y", "Width", "Height"))


def uncovered(q, identity, point):
    """The first visible window at this point must be the exact window we captured."""
    x, y = point
    windows = q.CGWindowListCopyWindowInfo(q.kCGWindowListOptionOnScreenOnly, q.kCGNullWindowID)
    for info in windows or ():
        b = info[q.kCGWindowBounds]
        if (b["X"] <= x < b["X"] + b["Width"] and b["Y"] <= y < b["Y"] + b["Height"]
                and info.get(q.kCGWindowAlpha, 1) > 0):
            return (info[q.kCGWindowOwnerPID], info[q.kCGWindowNumber]) == identity[:2]
    return False
