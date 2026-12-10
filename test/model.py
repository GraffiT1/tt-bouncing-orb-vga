# SPDX-FileCopyrightText: © 2026 GraffiT1
# SPDX-License-Identifier: Apache-2.0
"""Bit-accurate Python reference model of the Bouncing Orb design.

Used by test.py to check every pixel coming out of the Verilog, and usable on
its own to render preview images:  python model.py  (writes preview_*.png)
"""

import struct
import zlib

H_ACTIVE, V_ACTIVE = 640, 480
H_TOTAL, V_TOTAL = 800, 525
RADIUS = 24
# The orb covers the 50 pixels from (centre - 25) to (centre + 24) on each axis.
X_MIN, X_MAX, FLOOR = RADIUS + 1, H_ACTIVE - RADIUS - 1, V_ACTIVE - RADIUS - 1
KICK, BEEP_LEN = 14, 6


class OrbModel:
    """Game state; mirrors the registers in src/project.v."""

    def __init__(self):
        self.ball_x, self.ball_y = 320, 448
        self.going_left = False
        self.vel_y = 4
        self.hue = 1
        self.frame = 0
        self.beep = 0
        self.beep_high = False

    def tick(self, pause=False, turbo=False):
        """Advance one video frame."""
        if pause:
            return
        step = 4 if turbo else 2
        next_x = self.ball_x - step if self.going_left else self.ball_x + step
        hit_left = self.going_left and next_x <= X_MIN
        hit_right = (not self.going_left) and next_x >= X_MAX
        next_y = self.ball_y + self.vel_y
        hit_floor = self.vel_y >= 0 and next_y >= FLOOR
        odd = self.frame & 1
        self.frame = (self.frame + 1) & 0x3FF

        self.ball_x = X_MIN if hit_left else X_MAX if hit_right else next_x
        if hit_left or hit_right:
            self.going_left = not self.going_left

        if hit_floor:
            self.ball_y, self.vel_y = FLOOR, -KICK
        else:
            self.ball_y = next_y
            if odd and self.vel_y != 31:
                self.vel_y += 1

        if hit_left or hit_right or hit_floor:
            self.hue = 1 if self.hue == 7 else self.hue + 1
            self.beep, self.beep_high = BEEP_LEN, not hit_floor
        elif self.beep:
            self.beep -= 1

    def pixel(self, x, y, bg_mode=0):
        """Colour of visible pixel (x, y) as a 6-bit RRGGBB value."""
        dx, dy = x - self.ball_x, y - self.ball_y
        ax = dx if dx >= 0 else -dx - 1
        ay = dy if dy >= 0 else -dy - 1
        if ax < 32 and ay < 32:
            sum_a, sum_b = ax + (ay >> 1), ay + (ax >> 1)
            if ax <= 21 and ay <= 21 and sum_a < 23 and sum_b < 23:
                diag = dx + dy
                on = 2 if diag > 12 else 3
                off = 2 if diag < -12 else 0
                h = self.hue
                return (
                    ((on if h & 4 else off) << 4)
                    | ((on if h & 2 else off) << 2)
                    | (on if h & 1 else off)
                )
            if ax <= 24 and ay <= 24 and sum_a < 26 and sum_b < 26:
                return 0
        sx = (x + (self.frame & 0x1FF)) & 0x3FF
        sy = (y + (self.frame >> 1)) & 0x3FF
        cx, cy = (sx >> 3) & 63, (sy >> 3) & 63
        if bg_mode == 0:
            return ((cy >> 4) << 4) | 0b1011 if (cx & cy) == 0 else 0b000001
        if bg_mode == 1:
            v = cx ^ cy
            b = lambda n: (v >> n) & 1
            return b(5) << 5 | b(2) << 4 | b(4) << 3 | b(1) << 2 | b(3) << 1 | b(0)
        if bg_mode == 2:
            return 0b010101 if ((sx >> 5) ^ (sy >> 5)) & 1 else 0b000001
        return (y >> 7) & 3

    def audio(self, y, mute=False):
        """Audio pin level while the beam is on line y."""
        if not self.beep or mute:
            return 0
        return (y >> 3) & 1 if self.beep_high else (y >> 5) & 1

    def render(self, bg_mode=0):
        return [[self.pixel(x, y, bg_mode) for x in range(H_ACTIVE)] for y in range(V_ACTIVE)]


def write_png(path, rows):
    """Write rows of 6-bit RRGGBB pixels as an 8-bit RGB PNG (no dependencies)."""
    height, width = len(rows), len(rows[0])
    raw = bytearray()
    for row in rows:
        raw.append(0)
        for p in row:
            raw += bytes((((p >> 4) & 3) * 85, ((p >> 2) & 3) * 85, (p & 3) * 85))

    def chunk(tag, data):
        body = tag + data
        return struct.pack(">I", len(data)) + body + struct.pack(">I", zlib.crc32(body))

    with open(path, "wb") as f:
        f.write(b"\x89PNG\r\n\x1a\n")
        f.write(chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0)))
        f.write(chunk(b"IDAT", zlib.compress(bytes(raw), 6)))
        f.write(chunk(b"IEND", b""))


if __name__ == "__main__":
    model = OrbModel()
    for mode in range(4):
        for _ in range(37):
            model.tick()
        write_png(f"preview_{mode}.png", model.render(mode))
        print(f"preview_{mode}.png: orb at ({model.ball_x}, {model.ball_y}), hue {model.hue}")
