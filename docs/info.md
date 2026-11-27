<!---

This file is used to generate your project datasheet. Please fill in the information below and delete any unused
sections.

You can also include images in this folder and reference them in the markdown. Each image must be less than
512 kb in size, and the combined size of all images must be less than 1 MB.
-->

## How it works

This project is an on-chip aging and PVT test structure built only from GF180MCU standard cells (`gf180mcu_fd_sc_mcu7t5v0`). It holds 51 ring oscillators:

- **24 independent aging pairs.** Each pair is two identical inverter rings: a reference copy and a stressable copy. Each pair has its own stress switch, so it can be aged in its own round of experiments and set aside afterwards.
- **Three rings of other cell types** (NAND2, NOR3, delay cells). They react differently to process and serve as observables for process and temperature studies.

A shared counter turns the selected ring's frequency into a number that can be read on the demo board. This is the fully digital, silicon counterpart of the author's open notebook *Separating temperature from supply with two ring oscillators in GF180MCU* (IEEE SSCS Code-a-Chip, ISSCC 2027).

### Address map

Every ring starts with a NAND2 whose second input closes the loop, so it oscillates only while it is enabled. Each ring drives the rest of the logic through its own `inv_1` tap. The rings are explicit standard-cell instances marked `keep`, and the resizer is told not to touch them (`RSZ_DONT_TOUCH_RX` in `src/config.json`).

A six-bit address A = {`uio[2:0]`, `ui[3:1]`} is sampled on the rising edge of `START` (measurement) or `STRESS` (stress command):

| A | Source | Cells |
|---|---|---|
| 0 to 47 | aging pair P = A[5:1]. A[0] = 0 selects the reference ring, A[0] = 1 the stressable ring | NAND2 + 34 `inv_1` each |
| 48 | ring N | NAND2 + 26 `nand2_1` (inputs tied): two stacked nMOS per stage |
| 49 | ring R | NAND2 + 14 `nor3_1` (inputs tied): three stacked pMOS per stage |
| 50 | ring D | NAND2 + 6 `dlyb_1`: delay cells, chains with stacked minimum-size devices |
| 51 | external clock on `ui[7]` | tests and calibrates the counter |
| 52 to 63 | nothing | the count must stay 0 (self-test) |

For example, pair 5 has its reference at A = 10 (`uio[2:0]` = 001, `ui[3:1]` = 010) and its stressable ring at A = 11 (`uio[2:0]` = 001, `ui[3:1]` = 011).

The rings were simulated in ngspice with the cells' own CDL netlists, the GF180MCU device models (`gf180mcu_fd_pr`, `nfet_05v0` / `pfet_05v0`) and the mean wiring capacitance per ring node extracted from the final layout (nominal SPEF: 0.45 to 0.86 fF). Expected frequencies:

| Ring | typical, 25 C, 3.3 V (MHz) | ss, 125 C, 3.0 V (MHz) | ff, -40 C, 3.6 V (MHz) | TC (%/C) | Supply sensitivity (%/V) |
|---|---|---|---|---|---|
| aging rings (inv_1) | 178 | 94 | 290 | -0.223 | 30.7 |
| N (nand2_1) | 142 | 73 | 237 | -0.251 | 31.6 |
| R (nor3_1) | 129 | 64 | 227 | -0.257 | 37.5 |
| D (dlyb_1) | 118 | 61 | 201 | -0.248 | 33.6 |

TC and supply sensitivity are relative to f at 25 C and 3.3 V, typical corner. At 290 MHz the first counter flip-flop sees 1.7 ns half periods, about twice its 0.8 ns minimum pulse width at typical. The path from the rings to the counter is not covered by static timing analysis.

### Measurement

1. Set the address and `WIN` (`ui[5:4]`), then raise `START` (`ui[0]`). The address and `WIN` are latched, the counter is cleared for two clock cycles, and the selected ring is enabled for exactly 2^(8+2*WIN) clock cycles: 256, 1024, 4096 or 16384.
2. During the window only the selected ring is enabled (stressed rings may also be running). Its rising edges are counted by a 16-bit ripple counter: bit 0 toggles on the oscillator and every other bit on the falling edge of the previous one.
3. After the window the ring stops, the controller waits 16 cycles for the ripple to settle, and `DONE` goes high. The count stays valid until the next `START`. `OVERFLOW` is set if the counter wrapped.

The oscillator frequency is

    f_osc = N * f_clk / 2^(8 + 2*WIN)

where N is the count. The design is timed for f_clk = 40 MHz in every corner (setup closes at ss, 125 C, 3.0 V), and any lower clock also works. At 40 MHz the windows are 6.4 us, 25.6 us, 102 us and 410 us.

- **WIN = 2 (102 us) is the default:** about 18,000 counts for an aging ring at room temperature and at most about 30,000 in the fast corner, so it never overflows. One count is 0.0055 % of the reading.
- **WIN = 3 (410 us) overflows at room temperature** (about 73,000 counts). The counter wraps at most once below 320 MHz, and the fastest ring stays under 290 MHz, so the true count is N = count + 65,536 * OVERFLOW without ambiguity. One count is then about 0.0014 %.

The gating of the window can add or drop one edge.

### Stress commands

Each aging pair has its own stress bit. A command runs on the rising edge of `STRESS` (`ui[6]`). It uses the address pins to choose the pair: either ring of the pair can be addressed. `WIN` is the opcode:

| WIN | Command |
|---|---|
| 01 | start stressing pair P: its stressable ring oscillates continuously |
| 10 | stop stressing pair P |
| 11 | stop stressing every pair |
| 00 | no operation |

Stressing a pair never touches the others, and stressed pairs stay stressed until a stop command or a reset. Commands are accepted while no measurement is running (`BUSY` low). `uio[6]` is high while any pair is stressed. `uio[7]` shows the stress state of the pair addressed by the last `START` or `STRESS` edge. A `WIN` = 00 command (no operation) just selects a pair, so the state of every pair can be read back by stepping through the addresses. Each stressed ring adds about 0.36 mW. With all 24 stressed, the block draws about 9 mW.

### Outputs

- `uo_out` (7-segment display): the hexadecimal digit of the count nibble selected by `uio[1:0]` (0 = least significant). The decimal point is `DONE`.
- Raw mode (`uio[2]` = 1): `uo_out` is the count's low byte (`uio[0]` = 0) or high byte (`uio[0]` = 1), for reading with the RP2040.
- `uio[3]` DONE, `uio[4]` BUSY, `uio[5]` OVERFLOW, `uio[6]` any pair stressed, `uio[7]` addressed pair stressed.

`uio[2:0]` are the high address bits when `START` or `STRESS` rises, and the display controls afterwards. The display controls are registered, so the display follows them one clock cycle later.

### What the pairs measure

Within a pair the two copies are identical and sit side by side, so temperature, supply and process affect them alike. The quantity of interest is

    r(t) = ln(N_stressable / N_reference) - r(0)

where r(0) is measured before the pair is first stressed and removes the static mismatch between the copies. Environmental changes cancel to first order. The remaining environmental sensitivity is the small TC difference caused by mismatch.

Simulated sensitivity of a 34-stage aging ring (typical, layout capacitance): -0.27 % per 10 mV when every pMOS shifts (switching NBTI), -0.53 % when nMOS and pMOS shift together, and -0.14 % when only the pMOS of the stopped-ring pattern shift (half the stages). With WIN = 2 one reading resolves about 0.2 mV of shift; with WIN = 3, about 0.05 mV.

The reference copy is not unstressed. A stopped ring holds its nodes at 1, 0, 1, 0..., so half of its pMOS sit at V_GS = -3.3 V (DC NBTI stress) for as long as the chip is powered, and the cell library offers no power gating. r(t) therefore measures the *difference* between switching (AC) stress on every stage of the running copy and static (DC) stress on half the stages of the stopped copy, plus hot-carrier degradation in the running copy. It is a stressed versus reference comparison in the spirit of the *silicon odometer* [Kim 2007], with that caveat.

Pairs that are never stressed keep both copies under the same static stress, so their ratios should stay flat. They are the control of each experiment. With 24 pairs, one die supports many rounds, for example different stress durations or temperatures, a few pairs at a time. Repeated pairs under the same conditions give the spread of the aging itself.

BTI partly recovers within microseconds to milliseconds once the stress is removed. Measure the stressable ring while its pair is still stressed, since it is running anyway, and the reference immediately after.

### Process and temperature

The rings N, R and D load nMOS and pMOS differently. In simulation, ln f_R - ln f_N moves by -5.9 % in the fs corner and +7.4 % in sf, while the mean of ln f moves by about +/-30 % between ff and ss. Every cell type slows down with temperature and speeds up with supply in almost the same proportion, so separating temperature from supply is ill-conditioned with standard cells alone:

- **Best pair:** with the layout capacitances, N and R give the best-conditioned pair at typical (condition number 33, against 64 for R and D and 2.1 for the resistor-biased ring of the analog notebook). After a per-chip supply trim, z = ln(f_N) - (S_V,N / S_V,R) ln(f_R) keeps a temperature coefficient of about -0.034 %/C, 13 % of a single ring's.
- **Cost:** errors are amplified about 7 times, and a 0.1 C step needs about 30,000 counts (WIN = 3 with the overflow correction).

## How to test

You need the Tiny Tapeout demo board and TT Commander. Values below assume a 40 MHz project clock. Any known clock works: replace f_clk in the formula.

1. Select this project in TT Commander, set the clock to 40 MHz and pulse reset. The display shows `0`, with the decimal point off.
2. **Check the counter with the external clock.** Feed a known clock into `ui[7]`, for example from the RP2040 or a signal generator. Set A = 51 (`uio[2:0]` = 110, `ui[3:1]` = 011) and `WIN` = 0, then toggle `START` (`ui[0]`) from 0 to 1. The decimal point lights when the measurement is done. Read the count nibble by nibble with `uio[1:0]` and check that N = f_ext * 6.4 us. A = 60 must read 0.
3. **Read a ring.** Set an address (for example A = 0, reference of pair 0), `WIN` = 2, and toggle `START`. Read the four nibbles (`uio[1:0]` = 3, 2, 1, 0, most significant first). The decimal point stays on when done. Compute f_osc = N * 40 MHz / 4096. Expect roughly 120 to 180 MHz at room temperature, about 12,000 to 18,500 counts. For finer readings use `WIN` = 3 and add 65,536 when `OVERFLOW` is set.
4. **Raw reading.** Set `uio[2]` = 1. `uo_out` then shows the low byte (`uio[0]` = 0) or high byte (`uio[0]` = 1) as eight bits, which an RP2040 script can read directly.
5. **Baseline.** Before any stress, measure all 48 aging rings (A = 0 to 47) with `WIN` = 2 (or 3 with the overflow correction) and record r(0) for every pair. The spread of the 48 frequencies is the local mismatch of an inverter ring.
6. **Age a pair.** Address the pair (for example A = 6 for pair 3), set `WIN` = 01 and toggle `STRESS` (`ui[6]`) from 0 to 1. `uio[7]` goes high. Leave the board powered. Every few hours or days, measure the stressable ring (A = 7) and then the reference (A = 6) with the same `WIN` as the baseline, and log r(t). Stop with `WIN` = 10 on the same address, or stop all with `WIN` = 11. After the stress ends, keep measuring to see the recovery.
7. **Temperature and process (optional).** With no pair stressed, record N for rings N, R and D, and for a reference ring, at several known temperatures (a hot plate or a heat gun with a thermocouple near the chip). Compare chips or boards for the process fingerprint.

## External hardware

None required. The demo board and TT Commander are enough. A known external clock on `ui[7]` and a thermocouple with a heat source are optional, for calibration and temperature experiments.
