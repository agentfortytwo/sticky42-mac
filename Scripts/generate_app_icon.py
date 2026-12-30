#!/usr/bin/env python3
"""Generate the Sticky42 app icon PNGs from scratch.

The icon is a yellow sticky note with a darker header strip and two
text lines, matching the Windows app icon. It deliberately has no
red pin: the pin belongs only to the in-app always-on-top button.

Pure standard library (zlib + struct) so it runs in CI and in a
local Xcode build with no dependencies. The generated PNGs are
git-ignored; this script is the source of truth.

Usage: generate_app_icon.py <output-directory>
"""

import math
import os
import struct
import sys
import zlib

BODY = (249, 231, 132)
HEADER = (235, 202, 84)
LINE = (96, 84, 44)
SIZES = [16, 32, 64, 128, 256, 512, 1024]


def _sdf(px, py, x0, y0, x1, y1, radius):
    """Signed distance to a rounded rectangle (negative inside)."""
    cx = (x0 + x1) / 2.0
    cy = (y0 + y1) / 2.0
    hx = (x1 - x0) / 2.0 - radius
    hy = (y1 - y0) / 2.0 - radius
    qx = abs(px - cx) - hx
    qy = abs(py - cy) - hy
    ax = max(qx, 0.0)
    ay = max(qy, 0.0)
    return math.hypot(ax, ay) + min(max(qx, qy), 0.0) - radius


def coverage(distance):
    return min(1.0, max(0.0, 0.5 - distance))


def blend(dst, src, alpha):
    return tuple(
        round(dst[i] * (1.0 - alpha) + src[i] * alpha) for i in range(3)
    )


def render(size):
    """Return rows of RGBA tuples for one icon size."""
    margin = size * 0.06
    x0 = y0 = margin
    x1 = y1 = size - margin
    radius = size * 0.16
    header_bottom = y0 + (y1 - y0) * 0.24

    line_height = max(2.0, size * 0.055)
    line_radius = line_height / 2.0
    line_x0 = x0 + (x1 - x0) * 0.16
    lines = [
        (line_x0, y0 + (y1 - y0) * 0.46, x0 + (x1 - x0) * 0.84),
        (line_x0, y0 + (y1 - y0) * 0.66, x0 + (x1 - x0) * 0.64),
    ]

    rows = []
    for y in range(size):
        py = y + 0.5
        row = []
        for x in range(size):
            px = x + 0.5
            body_alpha = coverage(
                _sdf(px, py, x0, y0, x1, y1, radius)
            )
            if body_alpha <= 0.0:
                row.append((0, 0, 0, 0))
                continue
            color = HEADER if py < header_bottom else BODY
            for lx0, ly, lx1 in lines:
                line_alpha = coverage(
                    _sdf(
                        px, py,
                        lx0, ly - line_height / 2.0,
                        lx1, ly + line_height / 2.0,
                        line_radius,
                    )
                )
                if line_alpha > 0.0:
                    color = blend(color, LINE, line_alpha * 0.75)
            row.append((color[0], color[1], color[2], round(body_alpha * 255)))
        rows.append(row)
    return rows


def write_png(path, rows):
    size = len(rows)
    raw = b""
    for row in rows:
        raw += b"\x00" + b"".join(struct.pack("4B", *pixel) for pixel in row)

    def chunk(tag, data):
        return (
            struct.pack(">I", len(data))
            + tag
            + data
            + struct.pack(">I", zlib.crc32(tag + data) & 0xFFFFFFFF)
        )

    png = b"\x89PNG\r\n\x1a\n"
    png += chunk(b"IHDR", struct.pack(">IIBBBBB", size, size, 8, 6, 0, 0, 0))
    png += chunk(b"IDAT", zlib.compress(raw, 9))
    png += chunk(b"IEND", b"")
    with open(path, "wb") as handle:
        handle.write(png)


def main():
    if len(sys.argv) != 2:
        print("usage: generate_app_icon.py <output-directory>", file=sys.stderr)
        return 1
    output_dir = sys.argv[1]
    os.makedirs(output_dir, exist_ok=True)
    for size in SIZES:
        path = os.path.join(output_dir, "icon_%d.png" % size)
        write_png(path, render(size))
        print("Generated %s" % path)
    return 0


if __name__ == "__main__":
    sys.exit(main())
