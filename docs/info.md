<!---

This file is used to generate your project datasheet. Please fill in the information below and delete any unused
sections.

You can also include images in this folder and reference them in the markdown. Each image must be less than
512 kb in size, and the combined size of all images must be less than 1 MB.
-->

## How it works

Bouncing Orb is a small VGA demo (640x480 @ 60 Hz, 2 bits per colour) that fits in a single tile.
A shaded orb falls under gravity, bounces off the floor and the side walls, changes colour on
every bounce and plays a short beep. Behind it scrolls one of four backgrounds.

![Bouncing Orb over the Sierpinski background](preview.png)

The design is fully synchronous to the 25.175 MHz pixel clock:

- **Video timing** - `hvsync_generator` (same interface as the one in the VGA Playground, rewritten
  with a clean synchronous reset) counts pixels and lines and produces `hsync`, `vsync` and the
  current beam position.
- **Frame tick** - a one-clock strobe at the start of line 480 (just below the visible picture)
  advances the game state exactly once per frame, so nothing changes while the picture is drawn.
- **Physics** - the orb moves horizontally at 2 pixels per frame (4 with *Turbo*) and reflects off
  the walls. Vertically, a signed 6-bit velocity is increased every second frame (gravity of
  0.5 px/frame^2) and is reset to a fixed upward kick whenever the orb reaches the floor, so the
  bounce never dies out.
- **Orb renderer** - for every pixel the horizontal and vertical distances to the orb centre are
  compared with four linear limits, which gives a 16-sided polygon that looks round at this size without any
  multiplier. A second, smaller set of limits separates the black outline from the fill. The fill
  is shaded in three levels according to `dx + dy`, as if lit from the top left.
- **Backgrounds** - all derived from the beam position plus the frame counter with a few gates:
  Sierpinski triangles (`x & y == 0`), an XOR colour quilt (`x ^ y`), a checkerboard and a calm
  static gradient. The patterns repeat every 512 pixels and the frame counter is 10 bits wide, so
  the scrolling never jumps.
- **Sound** - a bounce starts a 6-frame beep. The tone is simply a bit of the line counter
  (about 492 Hz for the floor, about 1.97 kHz for the walls), so no extra divider is needed.
- **Reset** - `rst_n` passes through a two-flop synchroniser and is then used as a synchronous
  reset, so the reset tree is an ordinary register-to-register path.
- **Pipeline and outputs** - the pixel path is split into two register stages (distances and
  scrolled coordinates first, shape and colour second) so that it meets timing with margin at the
  slowest process corner. The sync signals are delayed by the same two clocks, so colour and sync
  leave the chip aligned and glitch-free. The *Pause* and *Turbo* inputs pass through two-flop
  synchronisers because they affect the game state.

![The four backgrounds](backgrounds.png)

## How to test

1. Plug a [Tiny VGA PMOD](https://github.com/mole99/tiny-vga) into the output PMOD connector and
   connect a VGA monitor.
2. Select the design, set the clock to 25.175 MHz (25 MHz also works on most monitors) and pulse
   reset.
3. The orb starts near the bottom centre, bounces off the floor straight away and keeps bouncing
   to the right, changing colour every time it hits the floor or a wall.
4. Use the input switches:

| Input      | Function                                                            |
|------------|---------------------------------------------------------------------|
| `ui[0]`    | Pause - freezes the orb and the background                          |
| `ui[2:1]`  | Background: 0 = Sierpinski, 1 = XOR quilt, 2 = checkerboard, 3 = calm |
| `ui[3]`    | Turbo - doubles the horizontal speed                                |
| `ui[4]`    | Mute                                                                |

5. Optional: connect an audio PMOD (or a small speaker through a low-pass filter) to `uio[7]` to
   hear a low beep on floor bounces and a high beep on wall bounces.

The repository also contains a bit-accurate Python model (`test/model.py`). The cocotb testbench
compares every pixel of three full frames, the sync timing, the audio pin and the
pause / turbo / mute inputs against that model, and saves the captured frames as PNG files.

## External hardware

- [Tiny VGA PMOD](https://github.com/mole99/tiny-vga) on the output port (required)
- [Tiny Tapeout Audio PMOD](https://github.com/MichaelBell/tt-audio-pmod) on the bidirectional
  port, or any speaker / amplifier connected to `uio[7]` (optional)
