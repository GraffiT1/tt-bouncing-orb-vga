# SPDX-FileCopyrightText: © 2026 GraffiT1
# SPDX-License-Identifier: Apache-2.0
"""cocotb tests for the Bouncing Orb VGA demo.

The design is checked against the bit-accurate Python model in model.py:
  * VGA sync timing (640x480 @ 60 Hz),
  * every pixel of three complete frames, covering all four backgrounds,
  * the bounce (position, colour change) and the beep on the audio pin,
  * the pause, turbo and mute inputs.
Captured frames are written to test/output/*.png.

Gate-level simulation (make GATES=yes, as run by the gds GitHub action) is much
slower, so there only the first test runs; it still checks every pixel of a frame.
"""

import os

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import ClockCycles, FallingEdge, RisingEdge
from cocotb.utils import get_sim_time

from model import H_ACTIVE, H_TOTAL, V_ACTIVE, V_TOTAL, OrbModel, write_png

CLK_PS = 39722  # 25.175 MHz pixel clock
# Clocks from the release of rst_n to the first pixel on the pins:
# two for the reset synchroniser plus one extra pixel-pipeline stage.
RESET_LATENCY = 3
H_SYNC_START, H_SYNC_LEN = 656, 96
V_SYNC_START, V_SYNC_LEN = 490, 2

UI_PAUSE, UI_TURBO, UI_MUTE = 0x01, 0x08, 0x10

GATE_LEVEL = os.environ.get("GATES") == "yes"


async def start(dut, ui_in=0):
    """Start the clock, reset the design and return a fresh reference model."""
    cocotb.start_soon(Clock(dut.clk, CLK_PS, unit="ps").start())
    dut.ena.value = 1
    dut.ui_in.value = ui_in
    dut.uio_in.value = 0
    dut.rst_n.value = 0
    await ClockCycles(dut.clk, 10)
    await FallingEdge(dut.clk)
    dut.rst_n.value = 1
    return OrbModel()


async def next_frame(dut):
    """Wait for the start of the vsync pulse, then move to pixel (0, 0).

    vsync falls at the start of line 490, after the design's frame tick (line 480).
    """
    await FallingEdge(dut.vsync)
    await ClockCycles(dut.clk, (V_TOTAL - V_SYNC_START) * H_TOTAL - 1)
    await FallingEdge(dut.clk)


async def check_frame(dut, model, name, bg_mode_for_line=lambda y: 0, mute=False):
    """Compare all 480 visible lines (plus horizontal blanking) with the model."""
    rows = []
    errors = 0
    for y in range(V_ACTIVE):
        mode = bg_mode_for_line(y)
        dut.ui_in.value = (mode << 1) | (UI_MUTE if mute else 0)
        row = []
        for x in range(H_TOTAL):
            await FallingEdge(dut.clk)
            uo = int(dut.uo_out.value)
            rgb = (
                ((uo & 1) << 5) | ((uo >> 4 & 1) << 4)      # R1 R0
                | ((uo >> 1 & 1) << 3) | ((uo >> 5 & 1) << 2)  # G1 G0
                | ((uo >> 2 & 1) << 1) | (uo >> 6 & 1)      # B1 B0
            )
            hsync, vsync = uo >> 7 & 1, uo >> 3 & 1
            exp_rgb = model.pixel(x, y, mode) if x < H_ACTIVE else 0
            exp_hsync = 0 if H_SYNC_START <= x < H_SYNC_START + H_SYNC_LEN else 1
            # ui_in changes at x == 0, so skip the single pixel where the
            # (unregistered) background select is switching.
            ok_rgb = rgb == exp_rgb or (x == 0 and mode != bg_mode_for_line(y - 1))
            if not ok_rgb or hsync != exp_hsync or vsync != 1:
                errors += 1
                if errors <= 5:
                    dut._log.error(
                        f"{name} ({x},{y}): rgb={rgb:06b} expected {exp_rgb:06b}, "
                        f"hsync={hsync} expected {exp_hsync}, vsync={vsync}"
                    )
            if x < H_ACTIVE:
                row.append(rgb)
            if x == H_ACTIVE // 2:
                audio = int(dut.uio_out.value) >> 7
        assert audio == model.audio(y, mute), f"{name}: audio={audio} on line {y}"
        rows.append(row)

    os.makedirs("output", exist_ok=True)
    write_png(f"output/{name}.png", rows)
    assert errors == 0, f"{name}: {errors} samples differ from the model"


@cocotb.test()
async def test_first_frame(dut):
    """The very first frame after reset: every pixel, hsync, and all four backgrounds."""
    model = await start(dut)
    # Reset leaves the beam at (0, 0), so the first frame can be checked directly.
    for _ in range(RESET_LATENCY):
        await FallingEdge(dut.clk)
    await check_frame(dut, model, "frame0_all_backgrounds", lambda y: (y // 120) % 4)
    assert int(dut.uio_oe.value) == 0x80, "only uio[7] (audio) may be an output"


@cocotb.test(skip=GATE_LEVEL)
async def test_sync_timing(dut):
    """hsync / vsync must follow the 640x480 @ 60 Hz standard."""
    await start(dut)

    await FallingEdge(dut.hsync)
    t0 = get_sim_time("ps")
    await RisingEdge(dut.hsync)
    t1 = get_sim_time("ps")
    await FallingEdge(dut.hsync)
    t2 = get_sim_time("ps")
    assert (t1 - t0) // CLK_PS == H_SYNC_LEN, "hsync pulse must be 96 pixels"
    assert (t2 - t0) // CLK_PS == H_TOTAL, "line must be 800 pixels"

    await FallingEdge(dut.vsync)
    t0 = get_sim_time("ps")
    await RisingEdge(dut.vsync)
    t1 = get_sim_time("ps")
    await FallingEdge(dut.vsync)
    t2 = get_sim_time("ps")
    assert (t1 - t0) // CLK_PS == V_SYNC_LEN * H_TOTAL, "vsync pulse must be 2 lines"
    assert (t2 - t0) // CLK_PS == V_TOTAL * H_TOTAL, "frame must be 525 lines"


@cocotb.test(skip=GATE_LEVEL)
async def test_frames_and_bounce(dut):
    """Pixel-exact frames, the first floor bounce, its beep, and all backgrounds."""
    model = await start(dut)

    # Frame 1: default background, orb still falling, no sound.
    await next_frame(dut)
    model.tick()
    assert model.beep == 0
    await check_frame(dut, model, "frame1_sierpinski")

    # Frames 2-3: the orb hits the floor -> new colour, upward kick, beep.
    for _ in range(2):
        await next_frame(dut)
        model.tick()
    assert model.hue == 2 and model.beep > 0 and model.vel_y < 0, "model should have bounced"

    # Frame 3: a different background every 120 lines, beep audible on uio[7].
    await check_frame(dut, model, "frame3_all_backgrounds", lambda y: (y // 120) % 4)


@cocotb.test(skip=GATE_LEVEL)
async def test_pause_turbo_mute(dut):
    """Pause freezes the picture, turbo doubles the horizontal speed, mute silences."""
    model = await start(dut, ui_in=UI_PAUSE)

    async def sample_line(y, ui_in):
        """Return the visible pixels of line y of the next frame."""
        await FallingEdge(dut.vsync)
        dut.ui_in.value = ui_in
        await ClockCycles(dut.clk, (V_TOTAL - V_SYNC_START + y) * H_TOTAL - 1)
        await FallingEdge(dut.clk)
        row = []
        for _ in range(H_ACTIVE):
            await FallingEdge(dut.clk)
            uo = int(dut.uo_out.value)
            row.append(
                ((uo & 1) << 5) | ((uo >> 4 & 1) << 4) | ((uo >> 1 & 1) << 3)
                | ((uo >> 5 & 1) << 2) | ((uo >> 2 & 1) << 1) | (uo >> 6 & 1)
            )
        return row, int(dut.uio_out.value) >> 7

    # Paused since reset: one frame later the picture must still be the reset state.
    row, _ = await sample_line(448, UI_PAUSE)
    assert row == [model.pixel(x, 448) for x in range(H_ACTIVE)], "pause did not freeze"

    # Release pause with turbo + mute, just after the (still paused) frame tick.
    await FallingEdge(dut.vsync)
    dut.ui_in.value = UI_TURBO | UI_MUTE

    # Every following frame the orb must move 4 px, and the bounce beep stays silent.
    for _ in range(3):
        model.tick(turbo=True)
        row, audio = await sample_line(model.ball_y, UI_TURBO | UI_MUTE)
        assert row == [model.pixel(x, model.ball_y) for x in range(H_ACTIVE)], "turbo mismatch"
        assert audio == 0, "mute must silence the beep"
    assert model.ball_x == 332 and model.beep > 0, "model should be beeping (muted)"
