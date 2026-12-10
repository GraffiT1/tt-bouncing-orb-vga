/*
 * Video sync generator for 640x480 @ 60 Hz VGA (25.175 MHz pixel clock).
 *
 * Drop-in replacement for the hvsync_generator used by the VGA Playground
 * (same module name, ports and timing), rewritten with an explicit synchronous
 * reset on every register so that gate-level simulation starts from a fully
 * defined state.
 *
 * Copyright (c) 2026 GraffiT1
 * SPDX-License-Identifier: Apache-2.0
 */

`default_nettype none

module hvsync_generator (
    input  wire       clk,
    input  wire       reset,
    output reg        hsync,       // active low, registered
    output reg        vsync,       // active low, registered
    output wire       display_on,  // high while (hpos, vpos) is a visible pixel
    output reg  [9:0] hpos,        // 0..799, visible: 0..639
    output reg  [9:0] vpos         // 0..524, visible: 0..479
);

  // Horizontal timing (pixels)
  localparam [9:0] H_DISPLAY = 10'd640;
  localparam [9:0] H_FRONT   = 10'd16;
  localparam [9:0] H_SYNC    = 10'd96;
  localparam [9:0] H_BACK    = 10'd48;
  // Vertical timing (lines)
  localparam [9:0] V_DISPLAY = 10'd480;
  localparam [9:0] V_BOTTOM  = 10'd10;
  localparam [9:0] V_SYNC    = 10'd2;
  localparam [9:0] V_TOP     = 10'd33;
  // Derived constants
  localparam [9:0] H_SYNC_START = H_DISPLAY + H_FRONT;
  localparam [9:0] H_SYNC_END   = H_DISPLAY + H_FRONT + H_SYNC - 10'd1;
  localparam [9:0] H_MAX        = H_DISPLAY + H_FRONT + H_SYNC + H_BACK - 10'd1;
  localparam [9:0] V_SYNC_START = V_DISPLAY + V_BOTTOM;
  localparam [9:0] V_SYNC_END   = V_DISPLAY + V_BOTTOM + V_SYNC - 10'd1;
  localparam [9:0] V_MAX        = V_DISPLAY + V_BOTTOM + V_SYNC + V_TOP - 10'd1;

  wire h_last = (hpos == H_MAX);
  wire v_last = (vpos == V_MAX);

  always @(posedge clk) begin
    if (reset) begin
      hpos  <= 10'd0;
      vpos  <= 10'd0;
      hsync <= 1'b1;
      vsync <= 1'b1;
    end else begin
      hsync <= ~((hpos >= H_SYNC_START) && (hpos <= H_SYNC_END));
      vsync <= ~((vpos >= V_SYNC_START) && (vpos <= V_SYNC_END));
      if (h_last) begin
        hpos <= 10'd0;
        vpos <= v_last ? 10'd0 : vpos + 10'd1;
      end else begin
        hpos <= hpos + 10'd1;
      end
    end
  end

  assign display_on = (hpos < H_DISPLAY) && (vpos < V_DISPLAY);

endmodule
