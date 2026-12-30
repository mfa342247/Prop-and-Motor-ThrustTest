"""Generates a crisp 1024x1024 RGBA PNG app icon for Thrust Bench using Python stdlib."""

from __future__ import annotations

import math
import struct
import zlib
from pathlib import Path

SIZE = 1024
OUT_PATH = Path(__file__).resolve().parent.parent / "build" / "icon.png"


def _png_chunk(tag: bytes, data: bytes) -> bytes:
    return (
        struct.pack(">I", len(data))
        + tag
        + data
        + struct.pack(">I", zlib.crc32(tag + data) & 0xFFFFFFFF)
    )


def _rounded_rect_alpha(x: float, y: float, w: float, h: float, r: float) -> float:
    dx = max(abs(x - w * 0.5) - (w * 0.5 - r), 0.0)
    dy = max(abs(y - h * 0.5) - (h * 0.5 - r), 0.0)
    dist = math.hypot(dx, dy) - r
    return max(0.0, min(1.0, 0.5 - dist))


def _curve_y(nx: float) -> float:
    # Smooth S-curve thrust profile (normalized 0..1, 0 = bottom, 1 = top)
    t = max(0.0, min(1.0, (nx - 0.14) / 0.72))
    base = 0.08 + 0.78 / (1.0 + math.exp(-10.0 * (t - 0.45)))
    ripple = 0.025 * math.sin(t * 18.0) * math.sin(t * math.pi)
    return base + ripple


def main() -> None:
    OUT_PATH.parent.mkdir(parents=True, exist_ok=True)
    bg = (24, 24, 27)       # Graphite #18181b
    grid = (46, 46, 52)     # Subtle hairline grid
    accent = (242, 107, 58) # Signal Vermilion #f26b3a

    # Precompute curve y in pixel space for fast distance check
    curve_ys = [(1.0 - _curve_y(x / SIZE)) * SIZE for x in range(SIZE)]

    rows = bytearray()
    margin = 48.0
    radius = 216.0
    inner_w = SIZE - 2 * margin
    inner_h = SIZE - 2 * margin

    for y in range(SIZE):
        rows.append(0)  # filter type 0
        for x in range(SIZE):
            alpha = _rounded_rect_alpha(x - margin, y - margin, inner_w, inner_h, radius)
            if alpha <= 0.0:
                rows.extend((0, 0, 0, 0))
                continue

            r, g, b = bg

            # Subtle instrument grid inside the tile
            if 150 <= x <= 874 and 190 <= y <= 834:
                if (x - 150) % 181 == 0 or (y - 190) % 161 == 0:
                    r, g, b = grid

            # Anti-aliased thrust curve stroke
            if 140 <= x <= 884:
                min_dist = 999.0
                for dx in range(-12, 13):
                    sx = x + dx
                    if 140 <= sx <= 884:
                        d = math.hypot(dx, y - curve_ys[sx])
                        if d < min_dist:
                            min_dist = d
                stroke_cov = max(0.0, min(1.0, 1.0 - (min_dist - 14.0) / 3.0))
                if stroke_cov > 0.0:
                    r = int(r * (1.0 - stroke_cov) + accent[0] * stroke_cov)
                    g = int(g * (1.0 - stroke_cov) + accent[1] * stroke_cov)
                    b = int(b * (1.0 - stroke_cov) + accent[2] * stroke_cov)

            rows.extend((r, g, b, int(round(alpha * 255))))

    ihdr = struct.pack(">IIBBBBB", SIZE, SIZE, 8, 6, 0, 0, 0)
    idat = zlib.compress(bytes(rows), level=9)
    png = b"\x89PNG\r\n\x1a\n" + _png_chunk(b"IHDR", ihdr) + _png_chunk(b"IDAT", idat) + _png_chunk(b"IEND", b"")
    OUT_PATH.write_bytes(png)
    print(f"Wrote {OUT_PATH} ({len(png)} bytes)")


if __name__ == "__main__":
    main()
