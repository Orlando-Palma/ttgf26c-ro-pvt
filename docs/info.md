<!---

This file is used to generate your project datasheet. Please fill in the information below and delete any unused
sections.

You can also include images in this folder and reference them in the markdown. Each image must be less than
512 kb in size, and the combined size of all images must be less than 1 MB.
-->

## How it works

This project is an on-chip aging and PVT test structure built only from GF180MCU standard cells (`gf180mcu_fd_sc_mcu7t5v0`). It holds 27 monitor ring oscillators and a separate clock oscillator:

- **12 independent aging pairs, grouped in 4 experiment sets.** Each pair is a reference copy and a stressable copy of the same ring, with its own stress switch. A set has three pairs that are aged together:
  - an **inverter pair** (34 `inv_1`): the classic stressed-versus-reference comparison, in which the stopped reference itself carries DC stress;
  - a **gated NAND2 pair** (35 stages) whose stopped reference carries no BTI stress on the devices that set its delay;
  - a **gated NAND2 pair with twice the stages** (71 stages, half the frequency): same devices and duty cycle, half the switching rate.
  Comparing the two gated pairs separates bias temperature instability (BTI) from hot-carrier degradation (HCI).
- **Three rings of other cell types** for process and temperature studies: N (NAND3) and R (OAI33) are gated so that they do not age while stopped; D uses delay cells.
- **A trimmed clock oscillator** on `uio[6]` that feeds an external project with 40 to 50 MHz. It is independent of the monitor and never runs together with its rings (see Clock oscillator).

A shared counter turns the selected ring's frequency into a number that can be read on the demo board. This is the fully digital, silicon counterpart of the author's open notebook *Separating temperature from supply with two ring oscillators in GF180MCU* (IEEE SSCS Code-a-Chip, ISSCC 2027).

### Address map

The rings are explicit standard-cell instances marked `keep`, and the resizer is told not to touch them (`RSZ_DONT_TOUCH_RX` in `src/config.json`). Each ring drives the rest of the logic through its own `inv_1` tap, which idles at 0.

A six-bit address A = {`uio[2:0]`, `ui[3:1]`} is sampled on the rising edge of `START` (measurement) or `STRESS` (stress command). Pair P = A[5:1]; A[0] = 0 selects the reference ring, A[0] = 1 the stressable ring.

| A | Source | Cells |
|---|---|---|
| 0 to 7 | pairs 0 to 3: inverter rings | NAND2 enable + 34 `inv_1` each |
| 8 to 15 | pairs 4 to 7: gated NAND2 rings | 35 `nand2_1`, enable on every stage |
| 16 to 23 | pairs 8 to 11: gated NAND2 rings, f/2 | 71 `nand2_1`, enable on every stage |
| 48 | ring N | 27 `nand3_1`, gated (A1 = A2 = signal): two stacked signal nMOS per stage |
| 49 | ring R | 15 `oai33_1`, gated (A1 to A3 = signal): three stacked signal pMOS per stage |
| 50 | ring D | NAND2 + 6 `dlyb_1`: delay cells |
| 51 | external clock on `ui[7]` | tests and calibrates the counter |
| 24 to 47, 52 to 63 | nothing | the count must stay 0 (self-test) |

**Experiment set k (k = 0 to 3) is pairs {k, 4 + k, 8 + k}**, that is addresses {2k, 2k + 1}, {8 + 2k, 9 + 2k} and {16 + 2k, 17 + 2k}. For example, set 1 is pairs 1, 5 and 9: references at A = 2, 10, 18 and stressable rings at A = 3, 11, 19.

### The gated NAND2 ring

Every stage is a `nand2_1` with the ring signal on A1 (top nMOS) and the enable on A2 (bottom nMOS). With the enable low, every stage output is forced to 1:

- the signal pMOS sit at V_GS = 0 and carry no NBTI stress;
- the enable pMOS sit at V_GS = -3.3 V, but they are off and in parallel while the ring runs, so they barely affect its delay;
- the signal nMOS see V_GS of about 0.8 V (their source floats near VDD - V_TH): negligible stress.

Simulated sensitivity of the 35-stage ring (typical, 25 C, 3.3 V), per 10 mV of |V_TH| shift: signal pMOS -0.272 %, enable pMOS +0.0017 % (160 times smaller), signal nMOS -0.233 %, enable nMOS -0.060 %. The signal-pMOS sensitivity equals that of the inverter ring.

Released all at once, a ring whose nodes all idle at 1 starts with every stage switching together and can lock into a harmonic: in simulation, 7 of 20 Monte Carlo samples stayed at about three times the fundamental. The enable is therefore released in two phases: even stages first (a `buf_4`), odd stages about 1 to 3 ns later (through a `dlyc_1`). With an odd number of stages this leaves a single stage ready to switch, so the ring starts with one wavefront. Long rings split each phase over two chained `buf_4` to respect the 0.2 pF max-capacitance limit.

Checked on the final layout (with the clock oscillator and the gated N and R) at transistor level, with the extracted RC of every net of the ring (pairs 4 and 8, both copies; ff, typical, ss, fs, sf corners plus 32 Monte Carlo samples of local mismatch in ff): the odd-stage enable reaches its first stage at least 0.67 ns after the last even-stage enable (0.91 ns in the short rings), and every ring locked to its fundamental mode within 2.4 to 5.7 ns of the enable, well inside the 75 ns that the ring runs before the counting window opens.

### Gated rings N and R

A stopped static ring holds its nodes at 1, 0, 1, 0..., so half of its pMOS sit at V_GS = -3.3 V whenever the chip is powered, including during an aging experiment. In simulation, 10 mV of that DC NBTI slows a tied-NAND2 ring by 0.117 %, a tied-NOR3 ring by 0.177 % and the delay ring by 0.107 %, which shifts the N + R estimate by -1.0 C and -11.5 mV. A second, reference copy would not help: it would age the same way.

N and R are therefore gated like the NAND2 pairs: with the enable low, every stage forces its output to 1.

- **N:** 27 `nand3_1`, signal on A1 and A2 (two stacked signal nMOS, as in a tied NAND2) and enable on A3 (bottom nMOS).
- **R:** 15 `oai33_1`, signal on A1 to A3 (three stacked signal pMOS, as in a tied NOR3, with their nMOS in parallel) and enable on B1 to B3 (three parallel nMOS at the bottom; the B pMOS stack holds the output at 1 while stopped).

Stopped (simulated), every node sits at 1: the signal pMOS at V_GS = 0, the signal nMOS at about 0.8 V (their source floats up to about 2.45 V at typical; 0.7 to 1.0 V from ff to ss), and the enable pMOS at -3.3 V, but these are off while the ring runs.

**Choice of cells.** With `oai31_1` (a single enable nMOS in series), R loses part of its pMOS dominance and separating temperature from supply gets worse: the condition number of N + R in sf rises from 166 to 322. With the three parallel enable nMOS of `oai33_1`, R's supply sensitivity rises more than its temperature coefficient, and conditioning improves in every corner (see Process and temperature): N + R goes from 33 / 166 (typical / worst corner) to 22 / 54, and R + D from 64 / 84 to 32 / 38. The cost is about 590 um2 (utilization 64.2 % to 65.3 %) and lower frequencies, which also means fewer counts per window.

**Start-up.** Two-phase release as in the NAND2 pairs (`buf_4`, `dlyc_1`, `buf_4`). On the final layout, at transistor level with the extracted RC of every ring net (ff, typical, ss, fs and sf, plus 8 Monte Carlo samples of local mismatch in ff per ring), the odd-stage enable reaches its first stage 0.88 to 2.99 ns after the last even-stage enable, and both rings lock to their fundamental mode within 2.4 to 5.5 ns.

**Slow edges in R.** Its three stacked pMOS make R's rising edges slow. Static timing flags its ring nodes at ss, 125 C, 3.0 V (4.5 to 5.3 ns against the flow's 3 ns limit, on a loop that STA has to break). In the transistor-level simulation with the extracted RC (max corner) they swing rail to rail with rise times of 2.1 to 2.7 ns, measured as the liberty defines slew (30 to 70 % of VDD, derated by 0.5; 10 to 90 % of VDD gives the same), at least 9 % below the limit. Falls take at most 0.6 ns, and the path to the counter counts every edge (see Ring-to-counter path).

**Ring D** cannot be gated (`dlyb_1` has a single input) and still ages while stopped: 10 mV of its DC NBTI shifts the R + D estimate by +3.2 C and +20 mV. With N + R free of that drift, the difference between D's count and the value predicted from the N + R temperature and supply estimate tracks D's own aging.

### Frequencies

Simulated in ngspice with the cells' CDL netlists and the GF180MCU device models (`nfet_05v0` / `pfet_05v0`). Every ring is simulated with the full extracted RC of the final layout (pairs 0, 4 and 8, both copies, and N, R, D).

| Ring | typical, 25 C, 3.3 V (MHz) | ss, 125 C, 3.0 V (MHz) | ff, -40 C, 3.6 V (MHz) |
|---|---|---|---|
| inverter pairs (A = 0 to 7) | 162 to 171 | 84 to 89 | 270 to 283 |
| gated pairs, 35 stages (A = 8 to 15) | 124 to 126 | 63 to 64 | 210 to 214 |
| gated pairs, 71 stages (A = 16 to 23) | 63 to 65 | 32 to 33 | 106 to 109 |
| N (A = 48) | 106 | 53 | 182 |
| R (A = 49) | 92 | 44 | 169 |
| D (A = 50) | 116 | 59 | 198 |

In the final layout the two copies of a pair differ because their wiring differs: 5.0 % in pair 0 and 1.9 to 3.4 % in pairs 4 and 8 (0.4 to 1.0 % in the previous layout, 6 % in the one before); r(0) removes it. k = f_short / f_long is 2.02 between the stressable copies, which is the k the method uses (1.90 to 1.93 between the references); measure it on each chip (step 5 of How to test). Temperature and supply sensitivities of the inverter, N, R and D rings are in *Process and temperature*.

**Ring-to-counter path.** Static timing analysis does not cover the asynchronous path from the rings to the first counter flip-flop, so it was simulated at transistor level on the final layout (with the clock oscillator and the gated N and R): for each of the 27 addresses, the cells that the logic routes the selected ring through (4 or 5 levels of the selection multiplexer), the first two counter stages and their loads, with the extracted RC of every net carrying the ring signal (min, nom or max SPEF), in the ff, fs and sf corners at -40 C and 3.6 V, typical, and ss at 125 C and 3.0 V. All 135 cases count every edge. The shortest high or low phase at the flip-flop clock pin is 1.67 ns (ff), against a minimum pulse width of 0.69 to 0.81 ns at typical, and the duty cycle stays between 46 and 54 %. On the same netlist, each of the 63 addresses other than 51 passes only its own ring to the counter (none for the empty ones).

### Measurement

1. Set the address and `WIN` (`ui[5:4]`), then raise `START` (`ui[0]`). The address and `WIN` are latched and the selected ring is started while the counter is cleared, three clock cycles (75 ns at 40 MHz) before the counting window opens, so that it has settled. The window lasts exactly 2^(8+2*WIN) clock cycles: 256, 1024, 4096 or 16384.
2. During the window the rising edges of the selected ring (only that one; stressed rings may also be running) are counted by a 16-bit ripple counter: bit 0 toggles on the oscillator and every other bit on the falling edge of the previous one.
3. The ring stops with the window, the controller waits 16 cycles for the ripple to settle, and `DONE` goes high. The count stays valid until the next `START`. `OVERFLOW` is set if the counter wrapped.

The oscillator frequency is

    f_osc = N * f_clk / 2^(8 + 2*WIN)

where N is the count. The design is timed for f_clk = 40 MHz in every corner (setup slack +3.8 ns at ss, 125 C, 3.0 V), and any lower clock also works. At 40 MHz the windows are 6.4 us, 25.6 us, 102 us and 410 us.

- **WIN = 2 (102 us):** about 17,000 counts for an inverter ring, 13,000 for a short gated ring and 6,600 for a long one at room temperature; never overflows.
- **WIN = 3 (410 us):** about 68,000, 51,000 and 26,000 counts. The inverter rings overflow at room temperature, and N, R and D in the fast corners or in the cold; every ring stays below 320 MHz, so the true count is N = count + 65,536 * OVERFLOW without ambiguity.

The gating of the window can add or drop one edge.

### Stress commands

Each aging pair has its own stress bit. A command runs on the rising edge of `STRESS` (`ui[6]`). It uses the address pins to choose the pair: either ring of the pair can be addressed. `WIN` is the opcode:

| WIN | Command |
|---|---|
| 01 | start stressing pair P: its stressable ring oscillates continuously |
| 10 | stop stressing pair P |
| 11 | stop stressing every pair |
| 00 | no operation |

Stressing a pair never touches the others, and stressed pairs stay stressed until a stop command or a reset. Addresses 24 to 31 are ignored; addresses 32 to 63 control the clock oscillator (see below), and `WIN` = 11 stops every pair whatever the address. Commands are accepted while no measurement is running (`BUSY` low). A pair cannot be put under stress while the clock oscillator runs. `uio[7]` shows the stress state of the pair addressed by the last `START` or `STRESS` edge; a `WIN` = 00 command just selects a pair, so the state of every pair can be read back. Each stressed ring adds roughly 0.3 to 0.4 mW.

### Outputs

- `uo_out` (7-segment display): the hexadecimal digit of the count nibble selected by `uio[1:0]` (0 = least significant). The decimal point is `DONE`.
- Raw mode (`uio[2]` = 1): `uo_out` is the count's low byte (`uio[0]` = 0) or high byte (`uio[0]` = 1), for reading with the RP2040.
- `uio[3]` DONE, `uio[4]` BUSY, `uio[5]` OVERFLOW, `uio[6]` clock oscillator output, `uio[7]` stress state of the addressed pair (or oscillator running, when the last address was 32 or higher).

`uio[2:0]` are the high address bits when `START` or `STRESS` rises, and the display controls afterwards. The display controls are registered, so the display follows them one clock cycle later.

### Clock oscillator

A separate ring delivers a clock on `uio[6]` for an external project. It has its own ring, trim register and output divider, it is never connected to the counter, and it never runs together with the monitor rings.

**Why it has a trim code.** The frequency of a standard-cell ring changes 3.1 times between the fastest corner (ff, -40 C, 3.6 V) and the slowest (ss, 125 C, 3.0 V), and 1.64 times between ff and typical, while the 40 to 50 MHz band allows only 1.25 times. A fixed ring that never exceeds 50 MHz would run at about 30 MHz typical and 16 MHz at ss. The 5-bit trim code covers the spread: code 0, the one after reset, stays below 50 MHz in every corner, and in every corner some code gives 40 to 50 MHz.

**Circuit.** A NAND2 enable followed by five delay sections of 1, 2, 4, 8 and 16 `or2_1` cells with tied inputs (about 0.26 ns each at 25 C, 3.3 V). A `mux2_1` bypasses section i when bit i of the code is 1, so code 0 is the longest (slowest) ring and code 31 the shortest. All sections use the same cell, so their weights track over process, voltage and temperature, and the frequency rises with the code at every corner. A flip-flop divides the ring by 2: the output has a 48 to 50 % duty cycle in the 40 to 50 MHz band (47.7 % at worst; 47.2 % with code 31) and stays at 0 while the oscillator is stopped. The ring cells are protected from the resizer like the other rings (38 cells, `u_ro_osc`).

**Commands** (rising edge of `STRESS`, address A = 32 + code, `WIN` as opcode):

| WIN | Command |
|---|---|
| 01 | load the code A[4:0] and start; accepted only while stopped and with no pair under stress |
| 10 | stop |
| 00 | no operation; `uio[7]` then shows 1 while the oscillator runs |

After reset the oscillator is stopped and its code is 0. To change the code, stop it and start it again with the new code.

**Interlock with the monitor.** The oscillator does not start while a pair is under stress (stop the stress first, for example with `WIN` = 11). While it runs, `START` is ignored for every address except 51, the external clock, and stress commands cannot start a pair. Stop the oscillator to use the monitor again. Address 51 stays available so that the output can be looped back to `ui[7]` and counted.

**Frequencies.** Transistor-level simulation of the extracted layout (CDL cells with the SPEF RC of the gds run; min RC with ff, max RC with ss), output on `uio[6]` in MHz:

| Corner | code 0 (after reset) | code 31 | codes in 40 to 50 MHz | closest to 45 MHz |
|---|---|---|---|---|
| ff, -40 C, 3.6 V (fastest) | 43.5 | 202 | 0 to 5 | 1: 44.6 |
| ff, 25 C, 3.3 V | | | 7 to 12 | 10: 45.3 |
| typical, 25 C, 3.3 V | 25.6 | 119 | 15 to 19 | 17: 45.1 |
| fs, 25 C, 3.3 V | | | 16 to 20 | 18: 44.0 |
| sf, 25 C, 3.3 V | | | 15 to 18 | 17: 45.9 |
| ss, 25 C, 3.3 V | | | 22 to 25 | 24: 46.5 |
| ss, 125 C, 3.0 V (slowest) | 13.1 | 60.7 | 27 to 29 | 28: 45.5 |

Code 0 peaks at 43.5 MHz in the fastest corner (fs and sf at -40 C, 3.6 V give 31.4 and 33.9 MHz; ff at 125 C gives 30.0 MHz). The frequency rises monotonically with the code in every simulated corner. Inside the band one code step changes the frequency by 2.4 to 3.2 % in the fastest corner, 4 to 5 % at typical and 9 to 10 % in the slowest corner. The first rising edge of the output comes about one ring period after the start command (3 to 40 ns, depending on code and corner). These values are from the final layout, with the gated N and R; the previous layout gave 2 to 3 % lower frequencies.

**All codes.** Output frequency on `uio[6]` in MHz, same simulation (min RC with ff, max RC with ss); codes that fall in 40 to 50 MHz are in bold. The ratios between corners hardly change with the code: the fastest corner runs at about 1.70 times the typical frequency and the slowest at about 0.51 times.

| Code | ff, -40 C, 3.6 V (fastest) | typical, 25 C, 3.3 V | ss, 125 C, 3.0 V (slowest) |
|---|---|---|---|
| 0 | **43.5** | 25.6 | 13.1 |
| 1 | **44.6** | 26.2 | 13.4 |
| 2 | **45.7** | 26.9 | 13.8 |
| 3 | **46.9** | 27.6 | 14.1 |
| 4 | **48.4** | 28.5 | 14.6 |
| 5 | **49.8** | 29.3 | 15.0 |
| 6 | 51.2 | 30.1 | 15.4 |
| 7 | 52.6 | 31.0 | 15.8 |
| 8 | 54.7 | 32.2 | 16.4 |
| 9 | 56.4 | 33.2 | 17.0 |
| 10 | 58.2 | 34.2 | 17.5 |
| 11 | 60.1 | 35.4 | 18.1 |
| 12 | 62.6 | 36.8 | 18.8 |
| 13 | 64.8 | 38.2 | 19.5 |
| 14 | 67.2 | 39.6 | 20.2 |
| 15 | 69.8 | **41.1** | 21.0 |
| 16 | 73.5 | **43.2** | 22.1 |
| 17 | 76.6 | **45.1** | 23.0 |
| 18 | 80.0 | **47.0** | 24.0 |
| 19 | 83.7 | **49.2** | 25.2 |
| 20 | 88.6 | 52.1 | 26.7 |
| 21 | 93.2 | 54.8 | 28.0 |
| 22 | 98.2 | 57.8 | 29.5 |
| 23 | 103.8 | 61.1 | 31.2 |
| 24 | 112.0 | 65.9 | 33.6 |
| 25 | 119.4 | 70.2 | 35.9 |
| 26 | 127.8 | 75.1 | 38.4 |
| 27 | 137.4 | 80.8 | **41.3** |
| 28 | 151.3 | 89.0 | **45.5** |
| 29 | 165.0 | 97.1 | **49.7** |
| 30 | 181.6 | 106.8 | 54.6 |
| 31 | 201.7 | 118.7 | 60.7 |

**Calibration.** Do it once per chip, at the temperature and supply where the external project will run:

1. Loop `uio[6]` back to `ui[7]` with a jumper (or watch `uio[6]` with a frequency counter or an oscilloscope).
2. Start with code 16: `STRESS` edge with A = 48 and `WIN` = 01.
3. Measure A = 51 with `WIN` = 0: f = N * 156.25 kHz at a 40 MHz project clock, so 40 to 50 MHz reads N = 256 to 320, and 45 MHz reads 288.
4. Stop (`WIN` = 10, any A from 32 to 63), change the code (higher code, higher frequency) and repeat. The frequency rises monotonically with the code, so a binary search takes five steps.
5. Keep the code closest to 44 to 46 MHz.

**Drift after calibration.** Typical chip calibrated to 45.1 MHz (code 17) at 25 C, 3.3 V:

| Condition | -40 C | 0 C | 25 C | 50 C | 85 C | 125 C |
|---|---|---|---|---|---|---|
| 3.3 V | 53.7 | 48.0 | 45.1 | 42.5 | 39.6 | 36.8 |

| Condition | 3.0 V | 3.15 V | 3.3 V | 3.45 V | 3.6 V |
|---|---|---|---|---|---|
| 25 C | 40.4 | 42.8 | 45.1 | 47.3 | 49.4 |

The frequency falls 0.24 %/C near room temperature (0.23 %/C on average from -40 to 125 C) and rises 3.3 % per 100 mV. A chip calibrated near 45 MHz stays in 40 to 50 MHz from about -14 C to 80 C at 3.3 V, over the whole 3.0 to 3.6 V range at 25 C, and within plus or minus 20 C and plus or minus 100 mV combined.

**Cautions.**
- The 50 MHz limit holds for code 0 in every corner and for the calibrated code near its calibration point. A code above the calibrated one can exceed it (up to 202 MHz with code 31 in the fastest corner): raise the code while measuring and never keep a code that measured above 50 MHz.
- **Output pad.** On TTGF26c every `uo` and `uio` pin uses the `gf180mcu_ocd_io__bi_24t` pad at 24 mA with fast slew (`TT_PAD_INOUT` in `tt_gf_wrapper.v`, tt-multiplexer branch `ttgf26c`). Its liberty tables (A to PAD, fast slew) give these 10-90 % rise / fall times, by external load:

  | Corner | 20 pF | 30 pF | 50 pF |
  |---|---|---|---|
  | ff, -40 C, 3.63 V | 1.04 / 0.90 ns | 1.42 / 1.22 ns | 2.21 / 1.87 ns |
  | typical, 25 C, 3.3 V | 1.70 / 1.40 ns | 2.31 / 1.87 ns | 3.56 / 2.86 ns |
  | ss, 125 C, 2.97 V | 3.08 / 2.51 ns | 4.17 / 3.32 ns | 6.42 / 5.00 ns |

  At 50 MHz each half period lasts 10 ns, so the pad swings fully up to 50 pF even in the slow corner, and its rise and fall delays differ by about 0.3 ns at most (1.5 % of duty cycle at 50 MHz). GlobalFoundries rates the same pad at 100 MHz into 50 pF in fast-slew mode. Tiny Tapeout publishes no output limit for GF180 (its 33 MHz figure is for SKY130). What the tables do not cover is the route from the tile through the Tiny Tapeout multiplexer to the pad, and the board: keep the load near 20 pF (a short wire or PMOD, no long cable) and check the waveform where the external project receives it.
- While it runs, the oscillator draws switching current from the same supply as the monitor. The interlock keeps the two from running at the same time, so it cannot disturb a measurement or a stress.

### What the pairs measure

For every pair the quantity of interest is

    r(t) = ln(N_stressable / N_reference) - r(0)

measured with the same window, one copy right after the other. The clock and the window cancel exactly; temperature, supply and process cancel to first order; r(0), measured before the first stress, removes the static mismatch between the copies (sigma about 0.19 % for an inverter pair) and the difference in their wiring. That wiring difference leaves r a small temperature and supply dependence. On the final layout (typical) it is -11 ppm/C and -0.076 %/V for pair 0, -5 ppm/C and -0.036 %/V for pair 4, and +7 ppm/C and +0.052 %/V for pair 8. Each degree between r(0) and a later reading is then worth at most about 0.04 mV of equivalent aging, and each 10 mV of supply about 0.03 mV. Keep the board within a couple of degrees of the r(0) temperature, or correct r with the temperature read from N + R. Local mismatch alone adds sigma = 1.3e-6 /C, negligible.

**Inverter pair (A = 0 to 7).** A stopped inverter ring holds its nodes at 1, 0, 1, 0..., so half of its pMOS sit at V_GS = -3.3 V for as long as the chip is powered. r_I therefore compares AC stress on every stage of the running copy with DC stress on half the stages of the reference, plus HCI in the running copy:

    r_I = dV_DC * (0.014 - 0.027 * alpha) [% per mV] + H

with alpha = dV_AC / dV_DC. For alpha near 0.5, as usually reported for AC NBTI, the BTI terms nearly cancel and r_I is dominated by HCI. This is the stressed-versus-reference comparison of the *silicon odometer* [Kim 2007], with that caveat.

**Gated pairs (A = 8 to 23).** Their references carry no BTI stress on the timing devices, so each r is an absolute AC degradation of the running copy. With the same devices, the same duty cycle and the same load per stage, BTI under AC stress is nearly independent of frequency while HCI is proportional to the number of transitions. With k = f_short / f_long (about 2, measured directly; it changes by about +13 ppm/C and +0.06 %/V, so measure it at the experiment temperature):

    r_S = B + H          r_L = B + H / k
    H = k / (k - 1) * (r_S - r_L)
    B = (k * r_L - r_S) / (k - 1)

B collects the AC NBTI of the signal pMOS, the AC PBTI of the signal nMOS and the DC PBTI of the enable nMOS (small in SiO2), weighted by the sensitivities above. Convert to an equivalent |V_TH| shift with -0.27 % per 10 mV (pMOS) or -0.23 % per 10 mV (nMOS).

**Precision (estimated).** Counting adds about 0.01 mV equivalent after averaging 100 readings at WIN = 3. The dominant term is the spread of the aging itself between pairs, estimated at 3 to 10 % of the signal. For a total shift of about 5 mV, one set gives H and B with about 0.5 to 0.7 mV (1 sigma); averaging sets improves it.

**Placement.** The placer does not keep the two copies of a pair together: in the final layout their centres are 25 to 288 um apart. Static gradients are removed by r(0). Dynamic gradients come from the self-heating and IR drop of the stressed rings: about 0.04 C and a few tenths of a mV on and next to a running ring, a step of about 0.2 to 0.5 mV equivalent when a stress starts or stops. Keep the set of stressed rings constant during an experiment, and take a fresh r(0+) within a second after any change.

![Final layout with the cells of every ring highlighted](layout.png)

The final GDS (346.64 x 160.72 um) in grey, with the cells of the 27 rings and of the clock oscillator coloured by type. Each label sits at the centroid of its ring: r is the reference copy and s the stressable one.

**Recovery.** BTI partly recovers once the stress is removed; HCI does not. Measure the stressable ring while its pair is still stressed, since it is running anyway, and the reference immediately after. After a gated pair is stopped, its running copy idles without BTI stress, so its recovery is clean.

### Process and temperature

The rings N, R and D load nMOS and pMOS differently. On the final layout, the process skew p = ln f_R - ln f_N moves by -9.8 % in the fs corner and +11.2 % in sf (+4.2 % in ff, -3.8 % in ss), while the mean of ln f_N and ln f_R moves by +29 % in ff and -35 % in ss. Every cell type slows down with temperature and speeds up with supply in almost the same proportion, so separating temperature from supply is ill-conditioned with standard cells alone.

Sensitivities simulated at every corner (25 C, 3.3 V, full extracted RC of the final layout):

| Ring | TC (%/C), all corners | S_V (%/V), all corners |
|---|---|---|
| Aging (inv) | -0.218 to -0.223 | 26.3 to 36.3 |
| Gated NAND2, 35 stages | -0.240 to -0.245 | 27.7 to 37.8 |
| Gated NAND2, 71 stages | -0.242 to -0.246 | 27.7 to 37.7 |
| N (gated `nand3_1`) | -0.256 to -0.263 | 28.9 to 38.1 |
| R (gated `oai33_1`) | -0.255 to -0.262 | 35.1 to 46.5 |
| D | -0.243 to -0.250 | 29.1 to 38.8 |

Condition number of the temperature/supply matrix of each pair (scaled to 165 C and 0.66 V):

| Pair | typical | ff | ss | fs | sf |
|---|---|---|---|---|---|
| N + R | 22 | 24 | 23 | 16 | 54 |
| R + D | 32 | 35 | 32 | 33 | 38 |
| N + D | 77 | 74 | 75 | 30 | 124 |
| inv + N | 52 | 75 | 42 | 31 | 164 |

With the previous, ungated N (tied `nand2_1`) and R (tied `nor3_1`), N + R was 33 / 34 / 37 / 21 / 166 and R + D 64 / 74 / 71 / 68 / 84.

- **Best pair:** N + R in four of the five corners (16 to 24). In sf it rises to 54, while R + D stays between 32 and 38 everywhere. Since p identifies the corner of each chip, use N + R unless p reads clearly toward sf, and R + D in that case. N + R is also the pair that does not drift while the chip sits powered. After a per-chip supply trim, z = ln(f_N) - (S_V,N / S_V,R) ln(f_R) keeps a temperature coefficient of about -0.049 %/C at typical, 19 % of a single ring's.
- **Calibrate each chip:** the sensitivity matrix shifts with the corner. Using the typical matrix on an sf chip, N + R reads a 25 C step as 21.1 C and a 100 mV supply step as -6 C of temperature (fs: +4.7 C). R + D is more robust (temperature gain -15 % to +5 %, cross-talk under 1.9 C per 100 mV), but not enough to skip calibration. Measure each chip at two temperatures and two supplies (three points minimum) and fit its own matrix.
- **Resolution:** one count at `WIN` = 2 is worth at most 0.36 C and 2.6 mV with N + R at typical, 0.88 C and 6.3 mV in sf (R + D: 0.51 C and 3.5 mV at typical, at most 0.78 C and 4.7 mV). `WIN` = 3 with the overflow correction is four times finer.
- **Mismatch:** Monte Carlo of local mismatch at typical gives sigma(ln f) = 0.13 % (aging ring), 0.11 % (N), 0.15 % (R) and 0.23 % (D) (80 samples; 40 for the gated N and R). The process skew then has sigma = 0.18 %, about 1/114 of the fs-to-sf separation, so one copy of N, R and D is enough to classify the corner. Without per-chip calibration, mismatch alone would look like sigma = 3.3 C with N + R, but it is static and the calibration above removes it, together with the larger corner error. Extra copies would only average the smaller of the two errors.
- **Aging pairs:** the two copies of a pair differ by sigma = 0.19 % at time zero, equivalent to about 7 mV of AC NBTI. r(0) removes it.
- **Harmonic mode:** a ring started from an arbitrary state can lock into a mode with three pulses circulating, at about three times its frequency. The inverter and D rings always start from their alternating stopped state (fundamental mode in all simulated Monte Carlo samples); the gated rings, N and R included, use the two-phase release described above. A count about three times the expected one would point to a harmonic; measure again.

## How to test

You need the Tiny Tapeout demo board and TT Commander. Values below assume a 40 MHz project clock. Any known clock works: replace f_clk in the formula.

1. Select this project in TT Commander, set the clock to 40 MHz and pulse reset. The display shows `0`, with the decimal point off.
2. **Check the counter with the external clock.** Feed a known clock into `ui[7]`, for example from the RP2040 or a signal generator. Set A = 51 (`uio[2:0]` = 110, `ui[3:1]` = 011) and `WIN` = 0, then toggle `START` (`ui[0]`) from 0 to 1. The decimal point lights when the measurement is done. Read the count nibble by nibble with `uio[1:0]` and check that N = f_ext * 6.4 us. A = 30 and A = 60 must read 0.
3. **Read a ring.** Set an address (for example A = 0, reference of pair 0), `WIN` = 2, and toggle `START`. Read the four nibbles (`uio[1:0]` = 3, 2, 1, 0, most significant first). Compute f_osc = N * 40 MHz / 4096 and compare with the frequency table. For finer readings use `WIN` = 3 and add 65,536 when `OVERFLOW` is set.
4. **Raw reading.** Set `uio[2]` = 1. `uo_out` then shows the low byte (`uio[0]` = 0) or high byte (`uio[0]` = 1) as eight bits, which an RP2040 script can read directly; average several readings.
5. **Baseline.** Before any stress, measure all 24 aging rings (A = 0 to 23) with the same `WIN` you will use later and record r(0) for every pair. Also measure k = f_short / f_long for each set from the stressable copies of its gated pairs.
6. **Age a set.** Start the stress on the three pairs of the set, one command each (`WIN` = 01, `STRESS` from 0 to 1): for set 1, addresses 2, 10 and 18. `uio[7]` goes high after each. Within a second, measure each pair once more and use this as r(0+) (it removes the self-heating step). Leave the board powered. Every few hours or days, measure each stressable ring and then its reference, log r_I, r_S and r_L, and compute H and B. Keep the other pairs as they are during the experiment. Stop with `WIN` = 10 on each address, or `WIN` = 11 for all, and keep measuring to follow the recovery.
7. **Repeat** with the other sets, for example at another temperature or for another duration. BTI accelerates with temperature, while classic long-channel HCI grows in the cold.
8. **Clock oscillator (optional).** Make sure no pair is stressed, then follow the calibration in Clock oscillator: loop `uio[6]` back to `ui[7]`, start with A = 48 and `WIN` = 01 (code 16), measure A = 51, stop with `WIN` = 10 and adjust the code until N is 256 to 320 at `WIN` = 0. Stop it before using the monitor again.
9. **Temperature and process (optional).** With no pair stressed, record N for rings N, R and D, and for a reference ring, at several known temperatures (a hot plate or a heat gun with a thermocouple near the chip), and at two supply voltages if your setup can change them. Fit the sensitivity matrix of this chip from those points (see Process and temperature). Compare chips or boards for the process fingerprint.

## External hardware

Required: the Tiny Tapeout demo board with the TTGF26c chip and a computer running TT Commander. The demo board provides an RP2040, USB-C, input DIP switches, a 7-segment display and PMOD headers. TT Commander selects the project, sets the 40 MHz clock and reset, drives the inputs (including `uio[2:0]`) and reads the outputs. The on-board 7-segment display shows the count nibble by nibble.

Optional:
- a known clock on `ui[7]` (RP2040 PWM output or a signal generator), to check the counter;
- a jumper from `uio[6]` to `ui[7]`, or a frequency counter or oscilloscope on `uio[6]`, to calibrate the clock oscillator;
- the external project's clock input on `uio[6]` and ground, with a short connection (about 20 pF, for example a PMOD);
- a hot plate or heat gun and a thermocouple next to the chip, for temperature calibration and accelerated aging;
- a way to change the chip supply, only if your setup allows it, for supply calibration;
- a MicroPython script on the RP2040 (raw byte mode, `uio[2]` = 1), to read and average many measurements.
