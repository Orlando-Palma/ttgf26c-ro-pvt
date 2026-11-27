/*
This file provides the mapping from the Wokwi modules to Verilog HDL.

It's only needed for Wokwi designs.

Ring-oscillator monitor (Orlando Arturo Palma Leon): the four parts used by the oscillator rings are
mapped to fixed gf180mcu_fd_sc_mcu7t5v0 cells for synthesis, with the same logic function as the
Wokwi part, so that every ring is built from known cells:
  NOT    -> inv_1
  NAND   -> nand2_1          (A -> A1, top nMOS; B -> A2, bottom nMOS)
  BUFFER -> dlyb_1           (a delay cell is logically a buffer)
  XOR    -> nor3_1, inputs tied to A. In this design every XOR has B tied to VCC, so
            XOR(A, 1) = NOT A = NOR3(A, A, A). Do not use XOR for anything else.
The other parts keep the generic models below and are mapped by synthesis.
In simulation the parts are ideal; define OPL_SIM_DELAYS to give the four ring parts a delay so
that the rings oscillate in Icarus (test/Makefile does this for the RTL tests).
*/

`define default_netname none

`ifdef __librelane__
  `define OPL_GF180_CELLS
`endif

`ifdef OPL_SIM_DELAYS
`timescale 1ns/1ps
`endif

(* keep_hierarchy *)
module buffer_cell (
    input wire in,
    output wire out
    );
`ifdef OPL_GF180_CELLS
    (* keep *) gf180mcu_fd_sc_mcu7t5v0__dlyb_1 u_cell (.I(in), .Z(out));
`elsif OPL_SIM_DELAYS
    assign #0.8 out = in;
`else
    assign out = in;
`endif
endmodule

(* keep_hierarchy *)
module and_cell (
    input wire a,
    input wire b,
    output wire out
    );

    assign out = a & b;
endmodule

(* keep_hierarchy *)
module or_cell (
    input wire a,
    input wire b,
    output wire out
    );

    assign out = a | b;
endmodule

(* keep_hierarchy *)
module xor_cell (
    input wire a,
    input wire b,
    output wire out
    );

`ifdef OPL_GF180_CELLS
    /* verilator lint_off UNUSEDSIGNAL */
    wire _unused_b = b;             // tied to VCC in this design: XOR(a, 1) = NOT a
    /* verilator lint_on UNUSEDSIGNAL */
    (* keep *) gf180mcu_fd_sc_mcu7t5v0__nor3_1 u_cell (.A1(a), .A2(a), .A3(a), .ZN(out));
`elsif OPL_SIM_DELAYS
    assign #0.2 out = a ^ b;
`else
    assign out = a ^ b;
`endif
endmodule

(* keep_hierarchy *)
module nand_cell (
    input wire a,
    input wire b,
    output wire out
    );

`ifdef OPL_GF180_CELLS
    (* keep *) gf180mcu_fd_sc_mcu7t5v0__nand2_1 u_cell (.A1(a), .A2(b), .ZN(out));
`elsif OPL_SIM_DELAYS
    assign #0.1 out = !(a&b);
`else
    assign out = !(a&b);
`endif
endmodule

(* keep_hierarchy *)
module nor_cell (
    input wire a,
    input wire b,
    output wire out
    );

    assign out = !(a | b);
endmodule

(* keep_hierarchy *)
module xnor_cell (
    input wire a,
    input wire b,
    output wire out
    );

    assign out = !(a ^ b);
endmodule

(* keep_hierarchy *)
module not_cell (
    input wire in,
    output wire out
    );

`ifdef OPL_GF180_CELLS
    (* keep *) gf180mcu_fd_sc_mcu7t5v0__inv_1 u_cell (.I(in), .ZN(out));
`elsif OPL_SIM_DELAYS
    assign #0.08 out = !in;
`else
    assign out = !in;
`endif
endmodule

(* keep_hierarchy *)
module mux_cell (
    input wire a,
    input wire b,
    input wire sel,
    output wire out
    );

    assign out = sel ? b : a;
endmodule

(* keep_hierarchy *)
module dff_cell (
    input wire clk,
    input wire d,
    output reg q,
    output wire notq
    );

    assign notq = !q;
    always @(posedge clk)
        q <= d;

endmodule

(* keep_hierarchy *)
module dffr_cell (
    input wire clk,
    input wire d,
    input wire r,
    output reg q,
    output wire notq
    );

    assign notq = !q;

    always @(posedge clk or posedge r) begin
        if (r)
            q <= 0;
        else
            q <= d;
    end
endmodule

(* keep_hierarchy *)
module dffsr_cell (
    input wire clk,
    input wire d,
    input wire s,
    input wire r,
    output reg q,
    output wire notq
    );

    assign notq = !q;

    always @(posedge clk or posedge s or posedge r) begin
        if (r)
            q <= 0;
        else if (s)
            q <= 1;
        else
            q <= d;
    end
endmodule
