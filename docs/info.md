<!---

This file is used to generate your project datasheet. Please fill in the information below and delete any unused
sections.

You can also include images in this folder and reference them in the markdown. Each image must be less than
512 kb in size, and the combined size of all images must be less than 1 MB.
-->

## How it works

This project puts seven ring oscillators on silicon. They are built only from GF180MCU standard cells (`gf180mcu_fd_sc_mcu7t5v0`). A shared counter turns their frequencies into numbers that can be read on the demo board. Each ring type reacts to temperature, supply voltage and process differently. Reading several rings on the same die gives a small set of observables that can be used to estimate temperature and supply, and to track transistor aging over the chip's life. It is the fully digital, silicon counterpart of the author's open notebook *Separating temperature from supply with two ring oscillators in GF180MCU* (IEEE SSCS Code-a-Chip, ISSCC 2027).

### Oscillators

Every ring starts with a NAND2 whose second input closes the loop, so it oscillates only while it is enabled. The rings are explicit standard-cell instances marked `keep`, and the resizer is told not to touch them (`RSZ_DONT_TOUCH_RX` in `src/config.json`).

| SRC | Ring | Cells | Why it is there |
|---|---|---|---|
| 0 | A1 | NAND2 + 34 `inv_1` | aging pair 1: reference copy, oscillates only while it is measured |
| 1 | A1' | NAND2 + 34 `inv_1` | aging pair 1: copy that runs continuously while pair 1 is stressed |
| 2 | N | NAND2 + 26 `nand2_1` (inputs tied) | two stacked nMOS per stage |
| 3 | R | NAND2 + 14 `nor3_1` (inputs tied) | three stacked pMOS per stage |
| 4 | D | NAND2 + 6 `dlyb_1` | delay cells: inverter chains with stacked minimum-size devices |
| 5 | external | `ui_in[7]` | tests and calibrates the counter |
| 6 | A2 | NAND2 + 34 `inv_1` | aging pair 2: reference copy |
| 7 | A2' | NAND2 + 34 `inv_1` | aging pair 2: copy that runs continuously while pair 2 is stressed |

The stage counts were chosen in ngspice with the cells' own CDL netlists, the GF180MCU device models (`gf180mcu_fd_pr`, `nfet_05v0` / `pfet_05v0`) and 4 fF of wiring per node. All rings run near 100 MHz at typical, 25 C and 3.3 V. Across the extremes they stay between 49 MHz (ss, 125 C, 3.0 V) and 182 MHz (ff, -40 C, 3.6 V), well inside what the first counter flip-flop can toggle. The real layout adds wiring capacitance, so silicon will run somewhat slower.

| Ring | f, typical (MHz) | TC (%/C) | Supply sensitivity (%/V) | Power while on, typical (uW) |
|---|---|---|---|---|
| A1, A1', A2, A2' (inv_1) | 105.6 | -0.216 | 31.8 | 361 |
| N (nand2_1) | 100.2 | -0.243 | 32.6 | 370 |
| R (nor3_1) | 98.7 | -0.242 | 38.1 | 232 |
| D (dlyb_1) | 107.1 | -0.243 | 33.8 | 136 |

TC and supply sensitivity are relative to f at 25 C and 3.3 V, typical corner. They were obtained on short rings of the same cells and move by only a few percent across the five corners.

### Measurement

1. A rising edge on `START` latches `SRC` and `WIN`, clears the counter for two clock cycles, and then raises `WINDOW` for exactly 2^(8+2*WIN) clock cycles: 256, 1024, 4096 or 16384.
2. During the window only the selected oscillator is enabled (the stressed copies A1' and A2' may also be running). Its rising edges are counted by a 16-bit ripple counter: bit 0 toggles on the oscillator and every other bit on the falling edge of the previous one.
3. After the window the ring stops, the controller waits 16 cycles for the ripple to settle, and `DONE` goes high. The count stays valid until the next `START`. `OVERFLOW` is set if the counter wrapped.

The oscillator frequency is

    f_osc = N * f_clk / 2^(8 + 2*WIN)

where N is the count. At f_clk = 50 MHz the windows are 5.12 us, 20.5 us, 81.9 us and 328 us. The largest window still fits 182 MHz without overflow. One count is 1/N of the reading, so WIN = 3 (about 32,000 counts at 100 MHz) resolves 0.003 %, roughly 0.014 C for a single ring. The gating of the window can add or drop one edge.

### Outputs

- `uo_out` (7-segment display): the hexadecimal digit of the count nibble selected by `uio[1:0]` (0 = least significant). The decimal point is `DONE`.
- Raw mode (`uio[2]` = 1): `uo_out` is the count's low byte (`uio[0]` = 0) or high byte (`uio[0]` = 1), for reading with the RP2040.
- `uio[3]` DONE, `uio[4]` BUSY, `uio[5]` OVERFLOW, `uio[6]` pair 1 stressed, `uio[7]` pair 2 stressed.

### What the rings can and cannot separate

In the analog notebook, a resistor-biased ring has a sensitivity vector nearly orthogonal to a plain ring's (condition number 2.1). Standard cells cannot do that. Every cell type here slows down with temperature and speeds up with supply in almost the same proportion.

- **Best pair:** R and D. Their scaled sensitivity matrix has a condition number of 37 at typical and at most 52 across the corners. After the per-chip supply trim of the notebook, z = ln(f_R) - (S_V,R / S_V,D) ln(f_D) keeps a temperature coefficient of about +0.03 %/C (+0.023 to +0.035 across corners). That is 13 % of a single ring's TC, with essentially no first-order supply term.
- **Cost:** counter resolution, mismatch between the two rings and supply noise are amplified about 7 times. A 0.1 C step needs about 30,000 counts (WIN = 3).
- **Other pairs:** some, such as inv + nor3, reach condition numbers above 1000 in the sf corner. Rings A1 and N are therefore extra inputs for a learned calibration, not the primary pair.

### Aging

There are two independent aging pairs, (A1, A1') and (A2, A2'). The four rings are identical inverter rings. Within each pair the copies sit side by side, so temperature, supply and process affect them alike.

**Stress control.** Set `WIN` to the mask of the pairs to stress (01: pair 1, 10: pair 2, 11: both), then raise `STRESS`. On that rising edge the mask is latched, and the stressed copies (A1' and/or A2') oscillate continuously while `STRESS` stays high. `WIN` can then be changed freely for measurements. `uio[6]` and `uio[7]` show which pair is being stressed. One pair can be aged while the other is kept for a later experiment or as a spare if one ring turns out defective.

**What the pair measures.** The reference copy is not unstressed. A stopped ring holds its nodes at 1, 0, 1, 0..., so half of its pMOS sit at V_GS = -3.3 V (DC NBTI stress) for as long as the chip is powered, and the cell library offers no power gating. The quantity measured, r(t) = ln(f_A1' / f_A1) minus its initial value, is therefore the *difference* between switching (AC) stress on every stage of the running copy and static (DC) stress on half the stages of the stopped copy, plus hot-carrier degradation in the running copy. It is a stressed versus reference comparison in the spirit of the *silicon odometer* [Kim 2007], with that caveat. A pair that is never stressed keeps both copies under the same static stress, so its ratio should stay flat. That makes it a control for the measurement itself.

**Recovery.** BTI partly recovers within microseconds to milliseconds once the stress is removed. Measure the stressed copy while `STRESS` is still high, since it is running anyway, and the reference immediately after.

## How to test

You need the Tiny Tapeout demo board and TT Commander. Values below assume a 50 MHz project clock. Any known clock works: replace f_clk in the formula.

1. Select this project in TT Commander, set the clock to 50 MHz and pulse reset. The display shows `0`, with the decimal point off.
2. **Check the counter with the external clock.** Feed a known clock into `ui_in[7]`, for example from the RP2040 or a signal generator. Set `SRC` = 5 (`ui[3:1]` = 101) and `WIN` = 0. Toggle `START` (`ui[0]`) from 0 to 1. The decimal point lights when the measurement is done. Read the count nibble by nibble with `uio[1:0]` and check that N = f_ext * 5.12 us.
3. **Read a ring.** Set `SRC` to 0, 2, 3, 4 or 6, `WIN` = 3, and toggle `START`. Read the four nibbles (`uio[1:0]` = 3, 2, 1, 0, most significant first). The decimal point stays on when done. Compute f_osc = N * 50 MHz / 16384. Expect roughly 80 to 110 MHz at room temperature, about 26,000 to 36,000 counts.
4. **Raw reading.** Set `uio[2]` = 1. `uo_out` then shows the low byte (`uio[0]` = 0) or high byte (`uio[0]` = 1) as eight bits, which an RP2040 script can read directly.
5. **Temperature and supply (optional).** Record N for rings R and D, and for the others, at several known temperatures (a hot plate or a heat gun with a thermocouple near the chip) and, if your setup allows it, at the supply extremes. Calibrate each chip at one temperature, with the supply trim described above, and compare the readout against the thermocouple. The other rings add features for a learned correction.
6. **Aging (long term).** Measure all four aging rings (SRC 0, 1, 6, 7) once to record the initial ratios. To stress pair 1, set `WIN` = 01, raise `STRESS` and leave the board powered: `uio[6]` goes high. Every few hours or days, measure SRC 1 (with `STRESS` still high) and then SRC 0, with `WIN` = 3, and log N1/N0. Its slow drift is the aging of A1' relative to A1. Pair 2 can be stressed later, or together with pair 1 (`WIN` = 11) to repeat the experiment on the same die. Turning `STRESS` off for a while shows the recovery.

## External hardware

None required. The demo board and TT Commander are enough. A known external clock on `ui_in[7]` and a thermocouple with a heat source are optional, for calibration and temperature experiments.
