![](../../workflows/gds/badge.svg) ![](../../workflows/docs/badge.svg) ![](../../workflows/test/badge.svg) ![](../../workflows/fpga/badge.svg)

# Standard-cell ring-oscillator aging and PVT monitor (Tiny Tapeout GF180, TTGF26c)

A 1x1 Tiny Tapeout design in GF180MCU built only from `gf180mcu_fd_sc_mcu7t5v0` standard cells. It contains:

- 12 independently stressable aging pairs in 4 experiment sets, which separate BTI from HCI;
- three process and temperature rings (N, R and D);
- a shared 16-bit counter;
- a trimmed 40 to 50 MHz clock oscillator on `uio[6]` for an external project.

- [Datasheet: how it works, how to test it, simulation results](docs/info.md)
- Author: Orlando Arturo Palma Leon. IEEE Digital Design Bootcamp, Tiny Tapeout TTGF26c.

![Final layout with the cells of every ring highlighted](docs/layout.png)

## Repository

| Path | Contents |
|---|---|
| `src/project.v` | The design: top module `tt_um_orlando_palma_ro_pvt`, the rings as explicit standard-cell instances, behavioural ring models for RTL simulation, counter, control and clock oscillator |
| `src/config.json` | LibreLane configuration (changes explained below) |
| `info.yaml` | Project metadata and pinout |
| `test/` | cocotb testbench (`tb.v`, `test.py`): 8 tests in RTL. Five of them also run on the gate-level netlist (reset state, counter with the external clock, empty addresses, overflow, oscillator stopped after reset); the three that need a running ring end early there, because the loops have no delay in the netlist |
| `docs/info.md`, `docs/layout.png` | Datasheet and layout render |

This repository started from [`TinyTapeout/ttgf-verilog-template`](https://github.com/TinyTapeout/ttgf-verilog-template). Only `src/`, `test/tb.v`, `test/test.py`, `info.yaml`, `docs/` and this README differ from it. The workflows in `.github/workflows/`, the dev container, the test Makefile and the license are unchanged.

## Changes to the flow configuration (`src/config.json`)

There are three changes, all in the part of the file that the template marks as editable. Everything below "DO NOT CHANGE ANYTHING BELOW THIS POINT" is untouched. The remaining settings (placement density 60 %, hold slack margins, linter) are the template defaults.

### 1. `CLOCK_PERIOD`: 20 ns → 25 ns (40 MHz)

At 50 MHz, the address decoder, selection and counter-clear paths missed setup in the slow corner (ss, 125 C, 3.0 V) by 2 to 2.6 ns. The clock was moved to 40 MHz, and `uo_out` and `uio[7]` were registered.

With the 25 ns period, the final run closes with:

- setup slack of +4.09 ns at ss, 125 C, 3.0 V;
- hold slack of +0.40 ns, worst case at ff.

`clock_hz` in `info.yaml` is set to 40 MHz to match. The measurement itself does not depend on the clock frequency, because f = N · f_clk / window. Any slower clock also works.

### 2. `RSZ_DONT_TOUCH_RX: "u_ro_"`: keep the resizer away from the rings

**What it protects.** Every ring is a combinational loop whose frequency, temperature and supply sensitivities, and aging behaviour depend on its exact cells and stage count. This covers the 24 aging rings, N, R and D, and the clock oscillator. All of them are instantiated with names starting with `u_ro_`.

**Why it is needed.** Without this setting, the resizer treats the loop nets like any other net. It can insert buffers, resize cells or swap them. That would change the rings that were simulated, and it would break the matching between the two copies of each aging pair.

**Consequence for the RTL.** A net that enters or leaves a protected instance must have exactly one load inside it; otherwise the flow stops with error RSZ-3006. That is why:

- every ring takes its enable through a single gate or buffer;
- every ring drives the rest of the logic through a single `inv_1` tap, whose output net is outside the protected region and can be repaired normally.

The final netlist keeps all 27 rings and the 38 oscillator cells as written. Static timing still analyses the protected nets. Its slew warnings on ring R (three stacked pMOS) are discussed in the datasheet.

### 3. `EXTRA_EXCLUDED_CELLS: ["gf180mcu_fd_sc_mcu7t5v0__dly*"]`: no delay cells as buffers

The optimizer was picking `dly*` delay cells as input, fanout and reset buffers. Each one adds about 3.6 ns at ss, 125 C, and that broke timing. Excluding the family forbids synthesis and the resizer from choosing these cells.

Delay cells written explicitly in `src/project.v` are kept:

- the six `dlyb_1` of ring D;
- the `dlyc_1` that delays the second enable phase of each gated ring.

## Hardware needed to use the chip

**Required:**

- **The Tiny Tapeout demo board with the TTGF26c chip.** It has an RP2040 controller, a USB-C port, input DIP switches, a 7-segment display and PMOD headers.
  - The display shows the count, one hexadecimal nibble at a time. The decimal point is DONE.
  - The DIP switches, or the RP2040, drive `ui[7:0]`.
- **A computer with TT Commander** (runs in the browser, connects over USB-C). Use it to:
  - select the project;
  - set the 40 MHz project clock and reset;
  - drive the inputs, including `uio[2:0]`, which carry the high address bits on START/STRESS and select the display nibble afterwards;
  - read `uio[3]` (DONE), `uio[4]` (BUSY), `uio[5]` (OVERFLOW) and `uio[7]` (STATUS).

**Optional:**

| Item | Use |
|---|---|
| Known clock on `ui[7]` (RP2040 PWM output or a signal generator) | Check the counter (address 51) |
| Jumper from `uio[6]` to `ui[7]`, or a frequency counter or oscilloscope on `uio[6]` | Calibrate the clock oscillator's trim code |
| The external project's clock input on `uio[6]` and ground | Use the 40 to 50 MHz clock. Keep the wire short (about 20 pF), for example a PMOD, not a long cable |
| Hot plate or heat gun, plus a thermocouple and reader next to the chip | Temperature calibration of rings N, R and D, and accelerated aging |
| A way to change the chip supply, only if your setup allows it | Supply calibration (the method works without it) |
| A MicroPython script on the RP2040 (raw byte mode, `uio[2]` = 1) | Read and average many measurements quickly |

The datasheet gives the step-by-step test procedure and the expected counts.

## Resources

- [Tiny Tapeout](https://tinytapeout.com) · [FAQ](https://tinytapeout.com/faq/) · [Demo board guide](https://tinytapeout.com/guides/get-started-demoboard)
- [LibreLane configuration reference](https://librelane.readthedocs.io/en/latest/reference/configuration.html)
