/*
 * Bouncing Orb - a tiny VGA demo with gravity, sound and four backgrounds.
 *
 * Copyright (c) 2026 GraffiT1
 * SPDX-License-Identifier: Apache-2.0
 *
 * 640x480 @ 60 Hz, 25.175 MHz pixel clock, 2 bits per colour (Tiny VGA PMOD).
 * Everything runs in the single `clk` domain: the game state advances on a
 * one-cycle "frame tick" strobe, the pixel path is a two-stage pipeline, and
 * all outputs are registered.
 */

`default_nettype none

module tt_um_graffit1_bouncing_orb (
    input  wire [7:0] ui_in,    // Dedicated inputs
    output wire [7:0] uo_out,   // Dedicated outputs
    input  wire [7:0] uio_in,   // IOs: Input path
    output wire [7:0] uio_out,  // IOs: Output path
    output wire [7:0] uio_oe,   // IOs: Enable path (active high: 0=input, 1=output)
    input  wire       ena,      // always 1 when the design is powered, so you can ignore it
    input  wire       clk,      // clock
    input  wire       rst_n     // reset_n - low to reset
);

  // ------------------------------------------------------------------
  // Parameters
  // ------------------------------------------------------------------
  // The orb covers the 50 pixels from (centre - 25) to (centre + 24) on each axis.
  localparam [9:0] RADIUS  = 10'd24;                     // orb "radius" in pixels
  localparam [9:0] X_MIN   = RADIUS + 10'd1;             // leftmost centre position
  localparam [9:0] X_MAX   = 10'd640 - RADIUS - 10'd1;   // rightmost centre position
  localparam [9:0] FLOOR   = 10'd480 - RADIUS - 10'd1;   // lowest centre position
  localparam [5:0] KICK    = 6'd14;              // upward speed after a floor bounce
  localparam [3:0] BEEP_LEN = 4'd6;              // beep length in frames

  // ------------------------------------------------------------------
  // VGA timing
  // ------------------------------------------------------------------
  wire       hsync;
  wire       vsync;
  wire       video_active;
  wire [9:0] pix_x;
  wire [9:0] pix_y;

  // The external reset goes through a two-flop synchroniser and is then used as
  // an ordinary synchronous reset. This keeps the reset tree a register-to-register
  // path that the tools can time and buffer like any other.
  reg [1:0] rst_sync;
  always @(posedge clk) rst_sync <= {rst_sync[0], rst_n};
  wire rst = !rst_sync[1];

  hvsync_generator hvsync_gen (
      .clk       (clk),
      .reset     (rst),
      .hsync     (hsync),
      .vsync     (vsync),
      .display_on(video_active),
      .hpos      (pix_x),
      .vpos      (pix_y)
  );

  // One clock cycle per frame, just after the last visible line.
  wire frame_tick = (pix_x == 10'd0) && (pix_y == 10'd480);

  // ------------------------------------------------------------------
  // Inputs
  // ------------------------------------------------------------------
  // The two inputs that affect the game state go through a 2-flop synchroniser.
  reg [1:0] pause_sync;
  reg [1:0] turbo_sync;
  always @(posedge clk) begin
    pause_sync <= {pause_sync[0], ui_in[0]};
    turbo_sync <= {turbo_sync[0], ui_in[3]};
  end
  wire       pause   = pause_sync[1];
  wire       turbo   = turbo_sync[1];
  wire [1:0] bg_mode = ui_in[2:1];   // purely cosmetic, used combinationally
  wire       mute    = ui_in[4];

  // ------------------------------------------------------------------
  // Game state: orb position / velocity, colour, frame counter, beeper
  // ------------------------------------------------------------------
  reg [9:0] ball_x;      // centre x
  reg [8:0] ball_y;      // centre y
  reg       going_left;
  reg [5:0] vel_y;       // signed, positive = falling
  reg [2:0] hue;         // 1..7, changes on every bounce
  reg [9:0] frame;       // free-running frame counter (drives the scrolling)
  reg [3:0] beep;        // frames of beep left
  reg       beep_high;   // 1 = high pitch (wall), 0 = low pitch (floor)

  wire [9:0] step   = turbo ? 10'd4 : 10'd2;
  wire [9:0] next_x = going_left ? ball_x - step : ball_x + step;
  wire       hit_left  = going_left && (next_x <= X_MIN);
  wire       hit_right = !going_left && (next_x >= X_MAX);
  wire       hit_wall  = hit_left || hit_right;

  wire [9:0] next_y    = {1'b0, ball_y} + {{4{vel_y[5]}}, vel_y};
  wire       hit_floor = !vel_y[5] && (next_y >= FLOOR);

  wire [2:0] next_hue = (hue == 3'd7) ? 3'd1 : hue + 3'd1;

  always @(posedge clk) begin
    if (rst) begin
      ball_x     <= 10'd320;
      ball_y     <= 9'd448;
      going_left <= 1'b0;
      vel_y      <= 6'd4;
      hue        <= 3'd1;
      frame      <= 10'd0;
      beep       <= 4'd0;
      beep_high  <= 1'b0;
    end else if (frame_tick && !pause) begin
      frame <= frame + 10'd1;

      // Horizontal: constant speed, reflect off the side walls.
      if (hit_left) ball_x <= X_MIN;
      else if (hit_right) ball_x <= X_MAX;
      else ball_x <= next_x;
      if (hit_wall) going_left <= !going_left;

      // Vertical: gravity (0.5 px/frame^2), fixed kick on every floor bounce.
      if (hit_floor) begin
        ball_y <= FLOOR[8:0];
        vel_y  <= -KICK;
      end else begin
        ball_y <= next_y[8:0];
        if (frame[0] && vel_y != 6'd31) vel_y <= vel_y + 6'd1;
      end

      // Bounce side effects: new colour and a short beep.
      if (hit_wall || hit_floor) begin
        hue       <= next_hue;
        beep      <= BEEP_LEN;
        beep_high <= !hit_floor;
      end else if (beep != 4'd0) begin
        beep <= beep - 4'd1;
      end
    end
  end

  // ------------------------------------------------------------------
  // Pixel pipeline, stage 1: distance to the orb and scrolled coordinates
  // ------------------------------------------------------------------
  // The pixel path is split into two register stages so that it also meets
  // timing at the slowest process corner. The sync signals are delayed by the
  // same amount, so colour and sync leave the chip aligned.
  wire [10:0] dx = {1'b0, pix_x} - {1'b0, ball_x};
  wire [10:0] dy = {1'b0, pix_y} - {2'b0, ball_y};
  // One's-complement magnitude (d >= 0 ? d : -d - 1): it avoids a second carry
  // chain and makes the orb symmetric about the half-pixel left of / above its centre.
  wire [10:0] abs_dx = dx ^ {11{dx[10]}};
  wire [10:0] abs_dy = dy ^ {11{dy[10]}};

  // All backgrounds scroll with the frame counter. The patterns repeat every
  // 512 pixels, so the 10-bit counter wraps without a visible jump.
  wire [9:0] scroll_x = pix_x + {1'b0, frame[8:0]};
  wire [9:0] scroll_y = pix_y + {1'b0, frame[9:1]};

  reg [4:0] ax;        // horizontal distance from the centre, valid when near
  reg [4:0] ay;        // vertical distance from the centre, valid when near
  reg       near;      // pixel is within 32 pixels of the orb centre on both axes
  reg [6:0] dx_lo;     // low bits of the signed distances, for the shading
  reg [6:0] dy_lo;
  reg [5:0] cell_x;    // 8x8 pixel cell coordinates of the scrolled background
  reg [5:0] cell_y;
  reg [1:0] sky;       // vertical position in 128-line bands, for the calm background
  reg       active_d;
  reg       hsync_d;
  reg       vsync_d;

  always @(posedge clk) begin
    ax       <= abs_dx[4:0];
    ay       <= abs_dy[4:0];
    near     <= (abs_dx[10:5] == 6'd0) && (abs_dy[10:5] == 6'd0);
    dx_lo    <= dx[6:0];
    dy_lo    <= dy[6:0];
    cell_x   <= scroll_x[8:3];
    cell_y   <= scroll_y[8:3];
    sky      <= pix_y[8:7];
    active_d <= video_active;
    hsync_d  <= hsync;
    vsync_d  <= vsync;
  end

  // ------------------------------------------------------------------
  // Pixel pipeline, stage 2: orb shape, shading and background colour
  // ------------------------------------------------------------------
  // The orb is a 16-sided "circle": the two distances are compared with four
  // linear limits. A second, smaller set separates the outline from the fill.
  wire [5:0] sum_a = {1'b0, ax} + {2'b0, ay[4:1]};   // ax + ay/2
  wire [5:0] sum_b = {1'b0, ay} + {2'b0, ax[4:1]};   // ay + ax/2

  wire in_outline = near && (ax <= 5'd24) && (ay <= 5'd24) && (sum_a < 6'd26) && (sum_b < 6'd26);
  wire in_fill    = near && (ax <= 5'd21) && (ay <= 5'd21) && (sum_a < 6'd23) && (sum_b < 6'd23);

  // Light comes from the top-left: shade by the signed diagonal distance.
  wire [6:0] diag   = dx_lo + dy_lo;
  wire       bright = diag[6] && (diag < 7'd116);   // diag < -12
  wire       dark   = !diag[6] && (diag > 7'd12);   // diag >  12

  wire [1:0] lvl_on  = dark ? 2'd2 : 2'd3;
  wire [1:0] lvl_off = bright ? 2'd2 : 2'd0;
  wire [5:0] ball_rgb = {
    hue[2] ? lvl_on : lvl_off, hue[1] ? lvl_on : lvl_off, hue[0] ? lvl_on : lvl_off
  };

  wire [5:0] cell_xor = cell_x ^ cell_y;

  reg [5:0] bg_rgb;   // {R, G, B}
  always @(*) begin
    case (bg_mode)
      2'd0:  // Sierpinski triangles
        bg_rgb = ((cell_x & cell_y) == 6'd0) ? {cell_y[5:4], 2'd2, 2'd3} : 6'b00_00_01;
      2'd1:  // XOR quilt
        bg_rgb = {cell_xor[5], cell_xor[2], cell_xor[4], cell_xor[1], cell_xor[3], cell_xor[0]};
      2'd2:  // Checkerboard (32x32 pixel squares)
        bg_rgb = cell_xor[2] ? 6'b01_01_01 : 6'b00_00_01;
      default:  // Calm: static night-sky gradient
        bg_rgb = {2'd0, 2'd0, sky};
    endcase
  end

  reg [5:0] rgb;
  reg       audio;

  // Output registers. Like the pipeline registers above they need no reset:
  // they are reloaded on every clock from state that is reset.
  always @(posedge clk) begin
    if (!active_d) rgb <= 6'd0;
    else if (in_fill) rgb <= ball_rgb;
    else if (in_outline) rgb <= 6'd0;
    else rgb <= bg_rgb;

    // Square wave derived from the line counter: ~1.97 kHz or ~492 Hz.
    audio <= (beep != 4'd0) && !mute && (beep_high ? pix_y[3] : pix_y[5]);
  end

  wire [1:0] R = rgb[5:4];
  wire [1:0] G = rgb[3:2];
  wire [1:0] B = rgb[1:0];

  // Tiny VGA PMOD pinout
  assign uo_out = {hsync_d, B[0], G[0], R[0], vsync_d, B[1], G[1], R[1]};

  // Audio on uio[7] (Tiny Tapeout Audio PMOD); all other bidirectional pins are inputs.
  assign uio_out = {audio, 7'b0};
  assign uio_oe  = 8'b1000_0000;

  // List all unused inputs to prevent warnings
  wire _unused = &{ena, ui_in[7:5], uio_in, dx[9:7], dy[9:7], scroll_x[9], scroll_x[2:0],
                   scroll_y[9], scroll_y[2:0], next_y[9], 1'b0};

endmodule
