/*
 * Copyright (c) 2026 Orlando Arturo Palma Leon
 * SPDX-License-Identifier: Apache-2.0
 *
 * Standard-cell ring-oscillator aging and PVT monitor (GF180MCU, Tiny Tapeout 1x1).
 *
 * 12 independent aging pairs, grouped in 4 experiment sets, plus three rings of other cell types,
 * all built only from gf180mcu_fd_sc_mcu7t5v0 standard cells, share one 16-bit ripple counter.
 * A measurement enables one ring, lets it settle for 3 clock cycles, then counts its rising edges
 * for 2^(8+2*WIN) cycles.
 *
 * Address A[5:0] = {uio_in[2:0], ui_in[3:1]}, sampled on START (measurement) or STRESS (command).
 * Pair P = A[5:1]; A[0] = 0 is the reference ring, A[0] = 1 the stressable ring.
 *   A = 0..7  : pairs 0-3,  inverter rings      (NAND2 + 34 inv_1): AC stress vs. DC-stressed reference
 *   A = 8..15 : pairs 4-7,  gated NAND2 rings   (35 stages)       : reference free of BTI stress
 *   A = 16..23: pairs 8-11, gated NAND2 rings   (71 stages, f/2)  : same, half the switching rate
 *   A = 48    : ring N  - 27 gated nand3_1 (A1 = A2 = signal: two stacked signal nMOS)
 *   A = 49    : ring R  - 15 gated oai33_1 (A1-A3 = signal: three stacked signal pMOS)
 *   A = 50    : ring D  - NAND2 + 6 dlyb_1   (delay cells)
 *   A = 51    : external clock on ui_in[7]
 *   A = 24..47, 52..63: nothing (the count must stay 0); A >= 32 also addresses the oscillator
 *                        in stress commands (see below)
 * Experiment set k = pairs {k, 4+k, 8+k}. In a gated NAND2 ring every stage is a NAND2 with the
 * enable on its bottom-nMOS input: when stopped, every node idles at 1, so the signal pMOS see
 * Vgs = 0 (no NBTI). The enable is released in two phases (even stages, then odd stages ~2 ns later)
 * so that the ring starts with a single wavefront, in its fundamental mode. Rings N and R are gated
 * the same way, so they do not age while stopped either (ring D cannot be gated: dlyb_1 has a
 * single input, and while stopped half of its nodes sit at 0).
 *
 * Stress commands, on the rising edge of STRESS (ui_in[6]), with WIN (ui_in[5:4]) as opcode:
 *   01: start stressing pair P (its stressable ring runs continuously)
 *   10: stop stressing pair P
 *   11: stop stressing every pair
 *   00: no operation
 * Each pair has its own stress bit, so stressing one pair never touches the others. Commands are
 * accepted while no measurement is running (BUSY low). uio_out[7] shows the stress state of the
 * pair addressed by the last START or STRESS edge (a WIN = 00 command just selects a pair).
 *
 * Clock oscillator (independent of the monitor, output on uio_out[6]): a ring with a 5-bit trim
 * code (binary-weighted or2_1 delay sections bypassed by mux2_1), divided by 2 for a 50 % duty
 * cycle. Code 0 is the slowest (at most ~42 MHz in the fastest corner, ff -40 C 3.6 V); the user
 * raises the code while measuring the output until it lands in 40-50 MHz. Commands use the same
 * STRESS edge with A[5] = 1 (A = 32 + code):
 *   01: load the code A[4:0] and start (only while stopped and with no pair under stress)
 *   10: stop
 * It never runs together with the monitor rings: it cannot start while a pair is stressed, and
 * while it runs a START is ignored (except A = 51, the external clock, so the output can be looped
 * back to ui_in[7] and counted) and a pair cannot be put under stress. It is stopped after reset.
 * uio_out[7] shows the oscillator state instead of a pair state when the last address had A[5] = 1.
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
  localparam integer NPAIRS = 12;     // 4 inverter + 4 gated short + 4 gated long

  wire       start_in  = ui_in[0];                // rising edge starts a measurement
  wire [5:0] addr_in   = {uio_in[2:0], ui_in[3:1]};
  wire [1:0] win_in    = ui_in[5:4];              // window = 2^(8+2*win) cycles / stress opcode
  wire       stress_in = ui_in[6];                // rising edge executes a stress command
  wire       ext_in    = ui_in[7];                // external clock (A = 51)
  wire [1:0] nib_sel   = uio_in[1:0];             // nibble on the display / byte in raw mode
  wire       raw_mode  = uio_in[2];               // 1: uo_out shows a raw count byte

  // ------------------------------------------------------------------ control (clk domain)
  localparam [1:0] S_IDLE = 2'd0, S_CLR = 2'd1, S_RUN = 2'd2, S_STOP = 2'd3;

  reg  [1:0]  state;
  reg  [2:0]  start_sync;               // [1:0] synchronizer, [2] previous value
  reg  [5:0]  sel;                      // address latched at start
  reg  [1:0]  win;                      // window latched at start
  reg         ren;                      // ring enable: from the clear phase to the end of the window
  reg         run;                      // measurement window (gates the counter)
  reg         clr_n;                    // asynchronous clear of the ripple counter
  reg         done;
  reg  [13:0] wcnt;                     // window / sequencing counter
  reg  [13:0] wlast;
  reg  [2:0]  stress_sync;              // [1:0] synchronizer, [2] previous value
  reg         cmd_pend;                 // a stress command was latched into sel / win

  // osc_en is also the asynchronous clear of the oscillator divider: the ring starts with it, and
  // the first rising edge of the ring tap comes a full loop delay later (recovery met by design).
  /* verilator lint_off SYNCASYNCNET */
  reg         osc_en;                   // clock oscillator running (set by the commands below)
  /* verilator lint_on SYNCASYNCNET */

  wire start_rise  = start_sync[1] & ~start_sync[2];
  wire stress_rise = stress_sync[1] & ~stress_sync[2];
  // While the clock oscillator runs, no monitor ring may run: only the external clock is measured.
  wire start_ok    = ~osc_en | (addr_in == 6'd51);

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
      sel        <= 6'd0;
      win        <= 2'd0;
      ren        <= 1'b0;
      run        <= 1'b0;
      clr_n      <= 1'b0;
      done       <= 1'b0;
      wcnt       <= 14'd0;
      stress_sync <= 3'b000;
      cmd_pend   <= 1'b0;
    end else begin
      start_sync  <= {start_sync[1:0], start_in};
      stress_sync <= {stress_sync[1:0], stress_in};
      cmd_pend    <= 1'b0;
      case (state)
        S_IDLE: begin
          if (start_rise && start_ok) begin
            sel   <= addr_in;
            win   <= win_in;
            done  <= 1'b0;
            clr_n <= 1'b0;              // clear the counter
            ren   <= 1'b1;              // start the ring now: it settles before the window opens
            wcnt  <= 14'd0;
            state <= S_CLR;
          end else if (stress_rise) begin
            sel      <= addr_in;        // the command runs on the next cycle from registers
            win      <= win_in;
            cmd_pend <= 1'b1;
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
            ren   <= 1'b0;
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

  // ------------------------------------------------------------------ stress and oscillator commands
  reg  [NPAIRS-1:0] stress;             // one bit per aging pair
  reg  [4:0]        osc_code;           // trim code of the clock oscillator (0 = slowest)
  wire [4:0]        pair_sel = sel[5:1];
  wire              pair_ok  = (pair_sel < 5'd12);   // NPAIRS
  wire              osc_sel  = sel[5];               // A >= 32: oscillator command
  wire              any_stress = |stress;

  always @(posedge clk) begin
    if (!rst_n) begin
      stress   <= {NPAIRS{1'b0}};
      osc_en   <= 1'b0;
      osc_code <= 5'd0;
    end else if (cmd_pend) begin
      case (win)
        2'b01: begin
          if (osc_sel) begin
            if (!osc_en && !any_stress) begin     // the code only changes while stopped
              osc_code <= sel[4:0];
              osc_en   <= 1'b1;
            end
          end else if (pair_ok && !osc_en) begin
            stress[pair_sel[3:0]] <= 1'b1;
          end
        end
        2'b10: begin
          if (osc_sel)      osc_en <= 1'b0;
          else if (pair_ok) stress[pair_sel[3:0]] <= 1'b0;
        end
        2'b11:   stress <= {NPAIRS{1'b0}};
        default: ;
      endcase
    end
  end

  // uio_out[7]: pair addressed by the last START / STRESS, or the oscillator if A >= 32
  wire addr_stress = osc_sel ? osc_en : (pair_ok & stress[pair_sel[3:0]]);

  // ------------------------------------------------------------------ oscillators
  wire sel_n = (sel == 6'd48);
  wire sel_r = (sel == 6'd49);
  wire sel_d = (sel == 6'd50);
  wire sel_e = (sel == 6'd51);

  wire [NPAIRS-1:0] pair_out;

  // (HALF_PS only sets the ideal oscillator used in RTL simulation: half period = 3000 + 100*A ps)
  genvar gp;
  generate
    for (gp = 0; gp < NPAIRS; gp = gp + 1) begin : g_pair
      wire sel_ref = (sel[5:1] == gp) & ~sel[0];
      wire sel_str = (sel[5:1] == gp) &  sel[0];
      wire en_ref  = ren & sel_ref;
      wire en_str  = (ren & sel_str) | stress[gp];
      wire osc_ref, osc_str;
      if (gp < 4) begin : g_inv
        opl_ro_inv   #(.N_STAGES(34), .HALF_PS(3000 + 200 * gp)) u_ro_ref (.en(en_ref), .osc(osc_ref));
        opl_ro_inv   #(.N_STAGES(34), .HALF_PS(3100 + 200 * gp)) u_ro_str (.en(en_str), .osc(osc_str));
      end else if (gp < 8) begin : g_gs
        opl_ro_gnand #(.N_STAGES(35), .HALF_PS(3000 + 200 * gp)) u_ro_ref (.en(en_ref), .osc(osc_ref));
        opl_ro_gnand #(.N_STAGES(35), .HALF_PS(3100 + 200 * gp)) u_ro_str (.en(en_str), .osc(osc_str));
      end else begin : g_gl
        opl_ro_gnand #(.N_STAGES(71), .HALF_PS(3000 + 200 * gp)) u_ro_ref (.en(en_ref), .osc(osc_ref));
        opl_ro_gnand #(.N_STAGES(71), .HALF_PS(3100 + 200 * gp)) u_ro_str (.en(en_str), .osc(osc_str));
      end
      assign pair_out[gp] = (osc_ref & sel_ref) | (osc_str & sel_str);
    end
  endgenerate

  wire osc_n, osc_r, osc_d;
  opl_ro_gnand3 #(.N_STAGES(27), .HALF_PS(2600)) u_ro_n (.en(ren & sel_n), .osc(osc_n));
  opl_ro_goai33 #(.N_STAGES(15), .HALF_PS(2700)) u_ro_r (.en(ren & sel_r), .osc(osc_r));
  opl_ro_dly  #(.N_STAGES(6),  .HALF_PS(2800)) u_ro_d (.en(ren & sel_d), .osc(osc_d));

  // Clock oscillator: separate ring, never multiplexed into the counter. The divider toggles on each
  // rising edge of the ring, so the output has a 50 % duty cycle; it is held at 0 while stopped.
  wire osc_ring;
  reg  osc_q;
  opl_dco #(.HALF0_PS(2030), .HALFU_PS(260)) u_ro_osc (.en(osc_en), .code(osc_code), .osc(osc_ring));

  always @(posedge osc_ring or negedge osc_en) begin
    if (!osc_en) osc_q <= 1'b0;
    else         osc_q <= ~osc_q;
  end

  // Counted signal: only the selected source, only inside the window.
  wire cnt_src = run & ((|pair_out) | (osc_n & sel_n) | (osc_r & sel_r) |
                        (osc_d & sel_d) | (ext_in & sel_e));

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

  // Registered outputs: no combinational path from an input or a register reaches a pad, so the
  // readout logic is timed register to register (the display follows the controls one cycle later).
  reg [7:0] uo_q;
  reg       addr_stress_q;

  always @(posedge clk) begin
    if (!rst_n) begin
      uo_q          <= 8'h00;
      addr_stress_q <= 1'b0;
    end else begin
      uo_q          <= raw_mode ? (nib_sel[0] ? cnt[15:8] : cnt[7:0]) : {done, seg};
      addr_stress_q <= addr_stress;
    end
  end

  assign uo_out  = uo_q;
  assign uio_out = {addr_stress_q, osc_q, ovf, busy, done, 3'b000};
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

// Gated ring N: every stage is a nand3_1 with A1 = A2 = signal (two stacked signal nMOS, as in the
// tied NAND2 it replaces) and A3 = enable (bottom nMOS). Gated ring R: every stage is an oai33_1 with
// A1-A3 = signal (three stacked signal pMOS, as in the tied NOR3 it replaces; their three nMOS in
// parallel) and B1-B3 = enable (three parallel nMOS at the bottom; the B pMOS stack holds the output
// at 1 while stopped). en = 0 forces every node to 1: the signal pMOS idle at Vgs = 0 and the signal
// nMOS at Vgs ~0.8 V (their source floats up to ~2.45 V), so the rings do not age while stopped;
// only the enable pMOS sit at Vgs = -VDD, and they are off while the ring runs. Two-phase release as
// in opl_ro_gnand (even stages on en_a, odd stages on en_b, after a dlyc_1).
module opl_ro_gnand3 #(parameter N_STAGES = 27, parameter HALF_PS = 5500) (   // N_STAGES odd
    input  wire en,
    output wire osc
);
  wire [N_STAGES-1:0] n;                // n[i] = input of stage i; stage i drives n[(i+1) % N_STAGES]
  wire en_a, en_d, en_b;
  (* keep *) gf180mcu_fd_sc_mcu7t5v0__buf_4  u_bufa (.I(en),   .Z(en_a));
  (* keep *) gf180mcu_fd_sc_mcu7t5v0__dlyc_1 u_dly  (.I(en_a), .Z(en_d));     // en keeps a single load
  (* keep *) gf180mcu_fd_sc_mcu7t5v0__buf_4  u_bufb (.I(en_d), .Z(en_b));
  genvar i;
  generate
    for (i = 0; i < N_STAGES; i = i + 1) begin : g_st
      (* keep *) gf180mcu_fd_sc_mcu7t5v0__nand3_1 u_st (
          .A1(n[i]), .A2(n[i]), .A3((i % 2 == 0) ? en_a : en_b), .ZN(n[(i + 1) % N_STAGES]));
    end
  endgenerate
  // buffered tap (idles at 0, like the other rings)
  (* keep *) gf180mcu_fd_sc_mcu7t5v0__inv_1 u_tap (.I(n[2]), .ZN(osc));
  wire _unused_p = &{HALF_PS[0], 1'b0};
endmodule

module opl_ro_goai33 #(parameter N_STAGES = 15, parameter HALF_PS = 6000) (   // N_STAGES odd
    input  wire en,
    output wire osc
);
  wire [N_STAGES-1:0] n;
  wire en_a, en_d, en_b;
  (* keep *) gf180mcu_fd_sc_mcu7t5v0__buf_4  u_bufa (.I(en),   .Z(en_a));
  (* keep *) gf180mcu_fd_sc_mcu7t5v0__dlyc_1 u_dly  (.I(en_a), .Z(en_d));
  (* keep *) gf180mcu_fd_sc_mcu7t5v0__buf_4  u_bufb (.I(en_d), .Z(en_b));
  genvar i;
  generate
    for (i = 0; i < N_STAGES; i = i + 1) begin : g_st
      (* keep *) gf180mcu_fd_sc_mcu7t5v0__oai33_1 u_st (
          .A1(n[i]), .A2(n[i]), .A3(n[i]),
          .B1((i % 2 == 0) ? en_a : en_b), .B2((i % 2 == 0) ? en_a : en_b), .B3((i % 2 == 0) ? en_a : en_b),
          .ZN(n[(i + 1) % N_STAGES]));
    end
  endgenerate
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

// Gated NAND2 ring: every stage is a NAND2 (A1 = signal, top nMOS; A2 = enable, bottom nMOS).
// en = 0 forces every node to 1: the signal pMOS idle at Vgs = 0 and are not BTI-stressed; only the
// enable pMOS sit at Vgs = -VDD, and they are off (in parallel, unused) while the ring runs.
// Release in two phases: even stages on en_a, odd stages on en_b (en_a delayed by a dlyc_1). With an
// odd ring, releasing the even stages first leaves a single stage ready to switch, so the ring
// starts with one wavefront (fundamental mode). Released all at once, it can lock into a harmonic.
module opl_ro_gnand #(parameter N_STAGES = 35, parameter HALF_PS = 5000) (   // N_STAGES odd
    input  wire en,
    output wire osc
);
  // Long rings split each enable phase over two chained buffers (each drives half of the stages,
  // keeping every buffer under the flow's 0.2 pF max-capacitance limit); en keeps a single load.
  localparam integer SPLIT = (N_STAGES > 40) ? 1 : 0;
  localparam integer HALF  = N_STAGES / 2;
  wire [N_STAGES-1:0] n;                // n[i] = input of stage i; stage i drives n[(i+1) % N_STAGES]
  wire en_a0, en_a1, en_d, en_b0, en_b1;
  (* keep *) gf180mcu_fd_sc_mcu7t5v0__buf_4  u_bufa  (.I(en),    .Z(en_a0));
  (* keep *) gf180mcu_fd_sc_mcu7t5v0__dlyc_1 u_dly   (.I(en_a0), .Z(en_d));    // en keeps a single load
  (* keep *) gf180mcu_fd_sc_mcu7t5v0__buf_4  u_bufb  (.I(en_d),  .Z(en_b0));
  generate
    if (SPLIT != 0) begin : g_split
      (* keep *) gf180mcu_fd_sc_mcu7t5v0__buf_4 u_bufa1 (.I(en_a0), .Z(en_a1));
      (* keep *) gf180mcu_fd_sc_mcu7t5v0__buf_4 u_bufb1 (.I(en_b0), .Z(en_b1));
    end else begin : g_single
      assign en_a1 = en_a0;
      assign en_b1 = en_b0;
    end
  endgenerate
  genvar i;
  generate
    for (i = 0; i < N_STAGES; i = i + 1) begin : g_st
      (* keep *) gf180mcu_fd_sc_mcu7t5v0__nand2_1 u_st (
          .A1(n[i]),
          .A2((i % 2 == 0) ? ((i < HALF) ? en_a0 : en_a1) : ((i < HALF) ? en_b0 : en_b1)),
          .ZN(n[(i + 1) % N_STAGES]));
    end
  endgenerate
  // buffered tap (idles at 0, like the other rings)
  (* keep *) gf180mcu_fd_sc_mcu7t5v0__inv_1 u_tap (.I(n[2]), .ZN(osc));
  wire _unused_p = &{HALF_PS[0], 1'b0};
endmodule

// Trimmed clock oscillator: NAND2 enable, then five binary-weighted sections of 1, 2, 4, 8 and 16
// or2_1 (inputs tied, about 0.26 ns each at 25 C, 3.3 V). Section i is in the loop when code[i] = 0
// (mux2_1 input I0) and bypassed when code[i] = 1 (I1), so code 0 is the slowest setting and code 31
// the fastest; every section uses the same cell, so the weights track over PVT. The loop has a single
// inversion (the NAND2): stopped, every node idles at 1, and enabling launches one wavefront. The tap
// is a buffer on the feedback node, so its first rising edge comes a full loop delay after enable.
module opl_dco #(parameter HALF0_PS = 2030, parameter HALFU_PS = 260) (
    input  wire       en,
    input  wire [4:0] code,
    output wire       osc
);
  wire [5:0] x;                         // x[0] = NAND output, x[5] = feedback
  (* keep *) gf180mcu_fd_sc_mcu7t5v0__nand2_1 u_en (.A1(x[5]), .A2(en), .ZN(x[0]));
  genvar i, j;
  generate
    for (i = 0; i < 5; i = i + 1) begin : g_sec
      localparam integer W = 1 << i;
      wire [W:0] c;
      assign c[0] = x[i];
      for (j = 0; j < W; j = j + 1) begin : g_d
        (* keep *) gf180mcu_fd_sc_mcu7t5v0__or2_1 u_d (.A1(c[j]), .A2(c[j]), .Z(c[j+1]));
      end
      (* keep *) gf180mcu_fd_sc_mcu7t5v0__mux2_1 u_mux (.I0(c[W]), .I1(x[i]), .S(code[i]), .Z(x[i+1]));
    end
  endgenerate
  (* keep *) gf180mcu_fd_sc_mcu7t5v0__buf_1 u_tap (.I(x[5]), .Z(osc));
  wire _unused_p = &{HALF0_PS[0], HALFU_PS[0], 1'b0};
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

module opl_ro_gnand3 #(parameter N_STAGES = 27, parameter HALF_PS = 5500) (
    input wire en, output wire osc);
  opl_ro_model #(.HALF_PS(HALF_PS)) m (.en(en), .osc(osc));
endmodule

module opl_ro_goai33 #(parameter N_STAGES = 15, parameter HALF_PS = 6000) (
    input wire en, output wire osc);
  opl_ro_model #(.HALF_PS(HALF_PS)) m (.en(en), .osc(osc));
endmodule

module opl_ro_dly #(parameter N_STAGES = 6, parameter HALF_PS = 6500) (
    input wire en, output wire osc);
  opl_ro_model #(.HALF_PS(HALF_PS)) m (.en(en), .osc(osc));
endmodule

module opl_ro_gnand #(parameter N_STAGES = 35, parameter HALF_PS = 5000) (
    input wire en, output wire osc);
  opl_ro_model #(.HALF_PS(HALF_PS)) m (.en(en), .osc(osc));
endmodule

// Trimmed clock oscillator: half period of the ring = HALF0_PS + (31 - code) * HALFU_PS
// (typical-corner values from the transistor-level simulation). Idles at 1 while stopped.
module opl_dco #(parameter HALF0_PS = 2030, parameter HALFU_PS = 260) (
    input  wire       en,
    input  wire [4:0] code,
    output reg        osc
);
  initial osc = 1'b1;
  always begin
    if (en === 1'b1) begin
      #((HALF0_PS + (31 - code) * HALFU_PS) / 1000.0) osc = ~osc;
    end else begin
      osc = 1'b1;
      @(en);
    end
  end
endmodule

`endif
