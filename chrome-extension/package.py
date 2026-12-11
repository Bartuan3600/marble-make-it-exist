"""Deterministic PNG toolbar icons and ZIP using only the Python standard library."""
import math
from pathlib import Path
import struct
import sys
import zipfile
import zlib

root = Path(sys.argv[1])


def chunk(name, body):
    return struct.pack(">I", len(body)) + name + body + struct.pack(">I", zlib.crc32(name + body))


def pixel(x, y):
    radius = math.hypot(x - 16, y - 16)
    if radius > 15.8:
        return (0, 0, 0, 0)
    if radius > 14 or math.hypot(abs(x - 16) - 5, y - 16) < 2:
        return (12, 38, 32, 255)
    if math.hypot(x - 11, y - 9) < 5:
        return (168, 242, 224, 255)
    return (61, 214, 181, 255)


def icon(n):
    rows = bytearray()
    for y in range(n):
        rows.append(0)
        for x in range(n):
            pixels = [pixel((x + i / 4) * 32 / n, (y + j / 4) * 32 / n)
                      for i in (0.5, 1.5, 2.5, 3.5) for j in (0.5, 1.5, 2.5, 3.5)]
            rows.extend(sum(channel) // len(channel) for channel in zip(*pixels))
    return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", n, n, 8, 6, 0, 0, 0))
            + chunk(b"IDAT", zlib.compress(bytes(rows), 9)) + chunk(b"IEND", b""))


for size in (16, 32, 48, 128):
    (root / f"pip{size}.png").write_bytes(icon(size))

if sys.argv[2] == "-":
    sys.exit(0)

with zipfile.ZipFile(sys.argv[2], "w") as archive:
    for name in sorted(sys.argv[3:]):
        info = zipfile.ZipInfo(name, date_time=(2026, 1, 1, 0, 0, 0))
        info.create_system = 3
        info.external_attr = 0o100644 << 16
        archive.writestr(info, (root / name).read_bytes())
