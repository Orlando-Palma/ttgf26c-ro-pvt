/*
 * Copyright (c) 2026 Orlando Arturo Palma Leon
 * SPDX-License-Identifier: Apache-2.0
 *
 * Standard-cell ring-oscillator PVT and aging monitor (GF180MCU, Tiny Tapeout 1x1).
 *
 * Seven ring oscillators built only from gf180mcu_fd_sc_mcu7t5v0 standard cells share one
 * 16-bit ripple counter. A measurement enables one ring for a window of 2^(8+2k) clock cycles
 * and counts its rising edges; the result is shown on the 7-segment display or as raw bytes.
 *
 *   src 0: ring A1  - NAND2 + 34 inv_1           aging pair 1, reference (on only while measured)
 *   src 1: ring A1' - NAND2 + 34 inv_1           aging pair 1, stressed copy (runs while stressed)
 *   src 2: ring N   - NAND2 + 26 nand2_1 (tied)  stacked nMOS
 *   src 3: ring R   - NAND2 + 14 nor3_1  (tied)  three stacked pMOS
 *   src 4: ring D   - NAND2 + 6 dlyb_1           delay cells (chains with stacked devices)
 *   src 5: external clock on ui_in[7]           test and calibration of the counter
 *   src 6: ring A2  - NAND2 + 34 inv_1           aging pair 2, reference
 *   src 7: ring A2' - NAND2 + 34 inv_1           aging pair 2, stressed copy
 *
 * Stress: the two aging pairs are independent. On the rising edge of STRESS (ui_in[6]) the WIN
 * pins are latched as a stress mask (bit 0: pair 1, bit 1: pair 2); the selected stressed copies
 * oscillate continuously while STRESS stays high. WIN can then be changed freely for measurements.
 *
 * Under LibreLane (which defines __librelane__ for lint and synthesis) and Yosys the rings are
 * explicit standard-cell instances. In plain RTL simulation they are replaced by ideal behavioural
 * oscillators, so the cocotb test can exercise the multiplexer and the counter.
 */

`default_nettype none

module tt_um_orlando_palma_ro_pvt (
    input  wire [7:0] ui_in,    // Dedicated inputs
    output wire [7:0] uo_out,   // Dedicated outputs
    input  wire [7:0] uio_in,   // IOs: Input path
    output wire [7:0] uio_out,  // IOs: Output path
    output wire [7:0] uio_oe,   // IOs: Enable path (active high: 0=input, 1=output)
    input  wire       ena,      // always 1 when the design is powered, so you can ignore it
    input  wire       clk,      // clock
    input  wire       rst_n     // reset_n - low to reset
);

  // ------------------------------------------------------------------ inputs
  wire       start_in  = ui_in[0];      // rising edge starts a measurement
  wire [2:0] src_in    = ui_in[3:1];    // oscillator to measure
  wire [1:0] win_in    = ui_in[5:4];    // window = 2^(8+2*win) clock cycles
  wire       stress_in = ui_in[6];      // 1: the stressed copies picked by the mask run continuously
  wire       ext_in    = ui_in[7];      // external clock (src 5)
  wire [1:0] nib_sel   = uio_in[1:0];   // nibble on the display / byte in raw mode
  wire       raw_mode  = uio_in[2];     // 1: uo_out shows a raw count byte

  // ------------------------------------------------------------------ control (clk domain)
  localparam [1:0] S_IDLE = 2'd0, S_CLR = 2'd1, S_RUN = 2'd2, S_STOP = 2'd3;

  reg  [1:0]  state;
  reg  [2:0]  start_sync;               // [1:0] synchronizer, [2] previous value
  reg  [2:0]  sel;                      // source latched at start
  reg  [1:0]  win;                      // window latched at start
  reg         run;                      // measurement window (enables the selected ring)
  reg         clr_n;                    // asynchronous clear of the ripple counter
  reg         done;
  reg  [13:0] wcnt;                     // window / sequencing counter
  reg  [13:0] wlast;

  wire start_rise = start_sync[1] & ~start_sync[2];

  // stress control: mask latched from WIN on the rising edge of STRESS
  reg  [2:0]  stress_sync;              // [1:0] synchronizer, [2] previous value
  reg  [1:0]  stress_mask;              // bit 0: pair 1, bit 1: pair 2
  wire        stress_on   = stress_sync[1];
  wire        stress_rise = stress_sync[1] & ~stress_sync[2];
  wire        stress_1    = stress_on & stress_mask[0];
  wire        stress_2    = stress_on & stress_mask[1];

  always @(posedge clk) begin
    if (!rst_n) begin
      stress_sync <= 3'b000;
      stress_mask <= 2'b00;
    end else begin
      stress_sync <= {stress_sync[1:0], stress_in};
      if (stress_rise) stress_mask <= win_in;
    end
  end

  always @(*) begin
    case (win)
      2'd0:    wlast = 14'd255;
      2'd1:    wlast = 14'd1023;
      2'd2:    wlast = 14'd4095;
      default: wlast = 14'd16383;
    endcase
  end

  always @(posedge clk) begin
    if (!rst_n) begin
      state      <= S_IDLE;
      start_sync <= 3'b000;
      sel        <= 3'd0;
      win        <= 2'd0;
      run        <= 1'b0;
      clr_n      <= 1'b0;
      done       <= 1'b0;
      wcnt       <= 14'd0;
    end else begin
      start_sync <= {start_sync[1:0], start_in};
      case (state)
        S_IDLE: begin
          if (start_rise) begin
            sel   <= src_in;
            win   <= win_in;
            done  <= 1'b0;
            clr_n <= 1'b0;              // clear the counter
            wcnt  <= 14'd0;
            state <= S_CLR;
          end
        end
        S_CLR: begin                    // 2 cycles of clear, 1 cycle of recovery
          wcnt <= wcnt + 14'd1;
          if (wcnt == 14'd1) clr_n <= 1'b1;
          if (wcnt == 14'd2) begin
            run   <= 1'b1;
            wcnt  <= 14'd0;
            state <= S_RUN;
          end
        end
        S_RUN: begin                    // run is high for exactly wlast + 1 cycles
          wcnt <= wcnt + 14'd1;
          if (wcnt == wlast) begin
            run   <= 1'b0;
            wcnt  <= 14'd0;
            state <= S_STOP;
          end
        end
        default: begin                  // S_STOP: let the ring stop and the ripple settle
          wcnt <= wcnt + 14'd1;
          if (wcnt == 14'd15) begin
            done  <= 1'b1;
            wcnt  <= 14'd0;
            state <= S_IDLE;
          end
        end
      endcase
    end
  end

  wire busy = (state != S_IDLE);

  // ------------------------------------------------------------------ oscillators
  wire sel_a = (sel == 3'd0);
  wire sel_s = (sel == 3'd1);
  wire sel_n = (sel == 3'd2);
  wire sel_r = (sel == 3'd3);
  wire sel_d = (sel == 3'd4);
  wire sel_e  = (sel == 3'd5);
  wire sel_a2 = (sel == 3'd6);
  wire sel_s2 = (sel == 3'd7);

  wire osc_a, osc_s, osc_n, osc_r, osc_d, osc_a2, osc_s2;

  // (HALF_PS only sets the ideal oscillator used in RTL simulation)
  opl_ro_inv  #(.N_STAGES(34), .HALF_PS(5000)) u_ro_a  (.en(run & sel_a),               .osc(osc_a));
  opl_ro_inv  #(.N_STAGES(34), .HALF_PS(5263)) u_ro_s  (.en((run & sel_s) | stress_1),  .osc(osc_s));
  opl_ro_nand #(.N_STAGES(26), .HALF_PS(5500)) u_ro_n  (.en(run & sel_n),               .osc(osc_n));
  opl_ro_nor  #(.N_STAGES(14), .HALF_PS(6000)) u_ro_r  (.en(run & sel_r),               .osc(osc_r));
  opl_ro_dly  #(.N_STAGES(6),  .HALF_PS(6500)) u_ro_d  (.en(run & sel_d),               .osc(osc_d));
  opl_ro_inv  #(.N_STAGES(34), .HALF_PS(5800)) u_ro_a2 (.en(run & sel_a2),              .osc(osc_a2));
  opl_ro_inv  #(.N_STAGES(34), .HALF_PS(4800)) u_ro_s2 (.en((run & sel_s2) | stress_2), .osc(osc_s2));

  // Counted signal: only the selected source, only inside the window.
  wire cnt_src = run & ((osc_a  & sel_a)  | (osc_s  & sel_s)  | (osc_n & sel_n) |
                        (osc_r  & sel_r)  | (osc_d  & sel_d)  | (ext_in & sel_e) |
                        (osc_a2 & sel_a2) | (osc_s2 & sel_s2));

  // ------------------------------------------------------------------ 16-bit ripple counter
  // Bit 0 toggles on every rising edge of cnt_src, bit i on every falling edge of bit i-1.
  // The selected ring is stopped after the window, so the count is static when it is read.
  wire [15:0] cnt;
  reg         ovf;

  opl_tff_pos u_c0 (.ck(cnt_src), .clr_n(clr_n), .q(cnt[0]));
  genvar gi;
  generate
    for (gi = 1; gi < 16; gi = gi + 1) begin : g_cnt
      opl_tff_neg u_c (.ck(cnt[gi-1]), .clr_n(clr_n), .q(cnt[gi]));
    end
  endgenerate

  always @(negedge cnt[15] or negedge clr_n) begin
    if (!clr_n) ovf <= 1'b0;
    else        ovf <= 1'b1;
  end

  // ------------------------------------------------------------------ outputs
  reg  [3:0] nib;
  reg  [6:0] seg;

  always @(*) begin
    case (nib_sel)
      2'd0:    nib = cnt[3:0];
      2'd1:    nib = cnt[7:4];
      2'd2:    nib = cnt[11:8];
      default: nib = cnt[15:12];
    endcase
  end

  always @(*) begin                     // {g,f,e,d,c,b,a}, active high
    case (nib)
      4'h0:    seg = 7'h3F;
      4'h1:    seg = 7'h06;
      4'h2:    seg = 7'h5B;
      4'h3:    seg = 7'h4F;
      4'h4:    seg = 7'h66;
      4'h5:    seg = 7'h6D;
      4'h6:    seg = 7'h7D;
      4'h7:    seg = 7'h07;
      4'h8:    seg = 7'h7F;
      4'h9:    seg = 7'h6F;
      4'hA:    seg = 7'h77;
      4'hB:    seg = 7'h7C;
      4'hC:    seg = 7'h39;
      4'hD:    seg = 7'h5E;
      4'hE:    seg = 7'h79;
      default: seg = 7'h71;
    endcase
  end

  assign uo_out  = raw_mode ? (nib_sel[0] ? cnt[15:8] : cnt[7:0]) : {done, seg};
  assign uio_out = {stress_2, stress_1, ovf, busy, done, 3'b000};
  assign uio_oe  = 8'b1111_1000;        // uio[2:0] inputs, uio[7:3] outputs

  // List all unused inputs to prevent warnings
  wire _unused = &{ena, uio_in[7:3], 1'b0};

endmodule


// ====================================================================== counter stages
module opl_tff_pos (
    input  wire ck,
    input  wire clr_n,
    output reg  q
);
  always @(posedge ck or negedge clr_n) begin
    if (!clr_n) q <= 1'b0;
    else        q <= ~q;
  end
endmodule

module opl_tff_neg (
    input  wire ck,
    input  wire clr_n,
    output reg  q
);
  always @(negedge ck or negedge clr_n) begin
    if (!clr_n) q <= 1'b0;
    else        q <= ~q;
  end
endmodule


// ====================================================================== ring oscillators
// Every ring starts with a NAND2 whose second input closes the loop: en = 0 stops it.
// osc is taken through an inverter and idles at 0 while the ring is stopped.

// Standard cells under LibreLane (lint and synthesis) and under any Yosys read (YOSYS is predefined
// by Yosys, e.g. the Tiny Tapeout port check); ideal models otherwise (Icarus RTL simulation).
`ifdef __librelane__
  `define OPL_USE_CELLS
`endif
`ifdef YOSYS
  `define OPL_USE_CELLS
`endif

`ifdef OPL_USE_CELLS

module opl_ro_inv #(parameter N_STAGES = 34, parameter HALF_PS = 5000) (   // N_STAGES even
    input  wire en,
    output wire osc
);
  wire [N_STAGES:0] n;
  (* keep *) gf180mcu_fd_sc_mcu7t5v0__nand2_1 u_en (.A1(en), .A2(n[N_STAGES]), .ZN(n[0]));
  genvar i;
  generate
    for (i = 0; i < N_STAGES; i = i + 1) begin : g_st
      (* keep *) gf180mcu_fd_sc_mcu7t5v0__inv_1 u_st (.I(n[i]), .ZN(n[i+1]));
    end
  endgenerate
  // buffered tap: the ring node only sees one inverter input, and the net that leaves the ring
  // (osc) can be repaired by the resizer without touching the ring cells
  (* keep *) gf180mcu_fd_sc_mcu7t5v0__inv_1 u_tap (.I(n[2]), .ZN(osc));
  wire _unused_p = &{HALF_PS[0], 1'b0};
endmodule

module opl_ro_nand #(parameter N_STAGES = 26, parameter HALF_PS = 5500) (  // N_STAGES even
    input  wire en,
    output wire osc
);
  wire [N_STAGES:0] n;
  (* keep *) gf180mcu_fd_sc_mcu7t5v0__nand2_1 u_en (.A1(en), .A2(n[N_STAGES]), .ZN(n[0]));
  genvar i;
  generate
    for (i = 0; i < N_STAGES; i = i + 1) begin : g_st
      (* keep *) gf180mcu_fd_sc_mcu7t5v0__nand2_1 u_st (.A1(n[i]), .A2(n[i]), .ZN(n[i+1]));
    end
  endgenerate
  // buffered tap: the ring node only sees one inverter input, and the net that leaves the ring
  // (osc) can be repaired by the resizer without touching the ring cells
  (* keep *) gf180mcu_fd_sc_mcu7t5v0__inv_1 u_tap (.I(n[2]), .ZN(osc));
  wire _unused_p = &{HALF_PS[0], 1'b0};
endmodule

module opl_ro_nor #(parameter N_STAGES = 14, parameter HALF_PS = 6000) (   // N_STAGES even
    input  wire en,
    output wire osc
);
  wire [N_STAGES:0] n;
  (* keep *) gf180mcu_fd_sc_mcu7t5v0__nand2_1 u_en (.A1(en), .A2(n[N_STAGES]), .ZN(n[0]));
  genvar i;
  generate
    for (i = 0; i < N_STAGES; i = i + 1) begin : g_st
      (* keep *) gf180mcu_fd_sc_mcu7t5v0__nor3_1 u_st (.A1(n[i]), .A2(n[i]), .A3(n[i]), .ZN(n[i+1]));
    end
  endgenerate
  // buffered tap: the ring node only sees one inverter input, and the net that leaves the ring
  // (osc) can be repaired by the resizer without touching the ring cells
  (* keep *) gf180mcu_fd_sc_mcu7t5v0__inv_1 u_tap (.I(n[2]), .ZN(osc));
  wire _unused_p = &{HALF_PS[0], 1'b0};
endmodule

module opl_ro_dly #(parameter N_STAGES = 6, parameter HALF_PS = 6500) (    // non-inverting stages
    input  wire en,
    output wire osc
);
  wire [N_STAGES:0] n;
  (* keep *) gf180mcu_fd_sc_mcu7t5v0__nand2_1 u_en (.A1(en), .A2(n[N_STAGES]), .ZN(n[0]));
  genvar i;
  generate
    for (i = 0; i < N_STAGES; i = i + 1) begin : g_st
      (* keep *) gf180mcu_fd_sc_mcu7t5v0__dlyb_1 u_st (.I(n[i]), .Z(n[i+1]));
    end
  endgenerate
  // the delay cells do not invert: every node idles at 1, so the tap is inverted
  // (buffered tap, as in the other rings)
  (* keep *) gf180mcu_fd_sc_mcu7t5v0__inv_1 u_tap (.I(n[1]), .ZN(osc));
  wire _unused_p = &{HALF_PS[0], 1'b0};
endmodule

`else

// ---------------------------------------------------------------------- simulation models
// Ideal oscillators (period 2 * HALF_PS) for RTL simulation only.
`timescale 1ns / 1ps

module opl_ro_model #(parameter HALF_PS = 5000) (
    input  wire en,
    output reg  osc
);
  initial osc = 1'b0;
  always begin
    if (en === 1'b1) begin
      #(HALF_PS / 1000.0) osc = ~osc;
    end else begin
      osc = 1'b0;
      @(en);
    end
  end
endmodule

module opl_ro_inv #(parameter N_STAGES = 34, parameter HALF_PS = 5000) (
    input wire en, output wire osc);
  opl_ro_model #(.HALF_PS(HALF_PS)) m (.en(en), .osc(osc));
endmodule

module opl_ro_nand #(parameter N_STAGES = 26, parameter HALF_PS = 5500) (
    input wire en, output wire osc);
  opl_ro_model #(.HALF_PS(HALF_PS)) m (.en(en), .osc(osc));
endmodule

module opl_ro_nor #(parameter N_STAGES = 14, parameter HALF_PS = 6000) (
    input wire en, output wire osc);
  opl_ro_model #(.HALF_PS(HALF_PS)) m (.en(en), .osc(osc));
endmodule

module opl_ro_dly #(parameter N_STAGES = 6, parameter HALF_PS = 6500) (
    input wire en, output wire osc);
  opl_ro_model #(.HALF_PS(HALF_PS)) m (.en(en), .osc(osc));
endmodule

`endif
