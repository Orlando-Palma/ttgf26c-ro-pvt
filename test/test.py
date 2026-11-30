# SPDX-FileCopyrightText: 2026 Orlando Arturo Palma Leon
# SPDX-License-Identifier: Apache-2.0
#
# Tests for tt_um_orlando_palma_ro_pvt. Only the top-level ports are used, so the same file runs
# on the RTL (make) and on the post-layout netlist (make GATES=yes, the gl_test job).
# The ring oscillators are exercised only in RTL simulation, where they are ideal models; in the
# gate-level netlist they are real standard-cell loops with zero delay, so they are never enabled
# there and the counter is tested through the external clock input instead. The same holds for
# the clock oscillator on uio_out[6]: it is started only in RTL simulation.

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import ClockCycles, Timer, RisingEdge, FallingEdge, First
from cocotb.utils import get_sim_time

CLK_NS = 25                      # 40 MHz, as in src/config.json
WINDOW_NS = 256 * CLK_NS         # WIN = 0
SEG = [0x3F, 0x06, 0x5B, 0x4F, 0x66, 0x6D, 0x7D, 0x07,
       0x7F, 0x6F, 0x77, 0x7C, 0x39, 0x5E, 0x79, 0x71]

NPAIRS = 12                      # pairs 0-3 inverter, 4-7 gated 35-stage, 8-11 gated 71-stage
ADDR_N, ADDR_R, ADDR_D, ADDR_EXT = 48, 49, 50, 51
OP_SET, OP_CLEAR, OP_CLEAR_ALL = 0b01, 0b10, 0b11
OSC_BASE = 32                    # oscillator commands: A = 32 + code (01 load and start, 10 stop)
OSC_HALF0_PS, OSC_HALFU_PS = 2030, 260   # RTL model of the oscillator (opl_dco in src/project.v)


def osc_period_ns(code):
    """Output period of the oscillator model: ring half period x 4 (the output divides by 2)."""
    return 4 * (OSC_HALF0_PS + (31 - code) * OSC_HALFU_PS) / 1000


def ring_half_ns(addr):
    """Half period of the ideal RTL model behind each address (see HALF_PS in src/project.v)."""
    if addr < 2 * NPAIRS:
        return (3000 + 100 * addr) / 1000
    return {ADDR_N: 2.6, ADDR_R: 2.7, ADDR_D: 2.8}[addr]


def expected_count(addr):
    return WINDOW_NS / (2 * ring_half_ns(addr))


def is_gate_level(dut):
    # tb.v declares VPWR only when GL_TEST is defined
    try:
        dut.VPWR
        return True
    except AttributeError:
        return False


class Inputs:
    """Shadow copies of ui_in and uio_in so that fields can be changed independently."""

    def __init__(self, dut):
        self.dut = dut
        self.ui = 0
        self.uio = 0

    def set_ui(self, lsb, width, val):
        mask = ((1 << width) - 1) << lsb
        self.ui = (self.ui & ~mask) | ((val << lsb) & mask)
        self.dut.ui_in.value = self.ui

    def set_uio(self, val):
        self.uio = val & 0x07
        self.dut.uio_in.value = self.uio

    def set_addr(self, addr):
        self.set_ui(1, 3, addr & 0x7)       # A[2:0] on ui_in[3:1]
        self.set_uio(addr >> 3)             # A[5:3] on uio_in[2:0]


async def reset(dut):
    clock = Clock(dut.clk, CLK_NS, unit="ns")
    cocotb.start_soon(clock.start())
    dut.ena.value = 1
    dut.ui_in.value = 0
    dut.uio_in.value = 0
    dut.rst_n.value = 0
    await ClockCycles(dut.clk, 5)
    dut.rst_n.value = 1
    await ClockCycles(dut.clk, 2)
    return Inputs(dut)


async def ext_clock(inp, half_ns, stop):
    """Toggle ui_in[7] with the given half period until stop[0] becomes True."""
    level = 0
    while not stop[0]:
        await Timer(half_ns, unit="ns")
        level ^= 1
        inp.set_ui(7, 1, level)
    inp.set_ui(7, 1, 0)


def uio(dut):
    return dut.uio_out.value.to_unsigned()


async def measure(dut, inp, addr, win, timeout_cycles=20000):
    inp.set_addr(addr)
    inp.set_ui(4, 2, win)
    inp.set_ui(0, 1, 1)
    await ClockCycles(dut.clk, 4)
    inp.set_ui(0, 1, 0)
    await ClockCycles(dut.clk, 2)
    assert (uio(dut) >> 4) & 1 == 1, "busy should be set after start"
    for _ in range(timeout_cycles):
        await ClockCycles(dut.clk, 1)
        if (uio(dut) >> 3) & 1:
            break
    else:
        raise AssertionError("measurement did not finish")
    assert (uio(dut) >> 4) & 1 == 0, "busy should be clear when done"
    return await read_count(dut, inp)


async def read_count(dut, inp):
    # the display controls are registered: allow two clock cycles after each change
    inp.set_uio(0b100)                      # raw mode, low byte
    await ClockCycles(dut.clk, 2)
    lo = dut.uo_out.value.to_unsigned()
    inp.set_uio(0b101)                      # raw mode, high byte
    await ClockCycles(dut.clk, 2)
    hi = dut.uo_out.value.to_unsigned()
    inp.set_uio(0b000)
    await ClockCycles(dut.clk, 2)
    return (hi << 8) | lo, (uio(dut) >> 5) & 1


async def stress_cmd(dut, inp, addr, op):
    inp.set_addr(addr)
    inp.set_ui(4, 2, op)
    inp.set_ui(6, 1, 1)
    await ClockCycles(dut.clk, 4)
    inp.set_ui(6, 1, 0)
    await ClockCycles(dut.clk, 4)


async def stress_state(dut, inp, pair):
    """Stress state of a pair from uio_out[7]. A no-op stress command (WIN = 00) selects the
    pair whose state uio_out[7] shows."""
    await stress_cmd(dut, inp, 2 * pair, 0b00)
    return (uio(dut) >> 7) & 1


async def osc_state(dut, inp):
    """Oscillator running flag: uio_out[7] after a no-op command to an oscillator address."""
    await stress_cmd(dut, inp, OSC_BASE, 0b00)
    return (uio(dut) >> 7) & 1


async def osc_measure(dut, periods=8, timeout_ns=2000):
    """Mean period (ns) and duty cycle of uio_out[6], or None if it does not toggle."""
    rises, falls = [], []
    for _ in range(periods + 1):
        tmo = Timer(timeout_ns, unit="ns")
        if await First(RisingEdge(dut.osc_out), tmo) is tmo:
            return None
        rises.append(get_sim_time(unit="ns"))
        if len(rises) == 1:
            tmo = Timer(timeout_ns, unit="ns")
            if await First(FallingEdge(dut.osc_out), tmo) is tmo:
                return None
            falls.append(get_sim_time(unit="ns"))
    period = (rises[-1] - rises[0]) / periods
    return period, (falls[0] - rises[0]) / (rises[1] - rises[0])


@cocotb.test()
async def test_reset_state(dut):
    """After reset: digit 0 on the display, no flags, uio[2:0] inputs and uio[7:3] outputs."""
    inp = await reset(dut)
    assert dut.uio_oe.value.to_unsigned() == 0xF8
    assert dut.uo_out.value.to_unsigned() == SEG[0]
    assert uio(dut) == 0x00
    count, ovf = await read_count(dut, inp)
    assert count == 0 and ovf == 0


@cocotb.test()
async def test_external_clock_count(dut):
    """External clock of 4 clock periods, windows of 256 and 1024 cycles: 64 and 256 counts."""
    inp = await reset(dut)
    stop = [False]
    cocotb.start_soon(ext_clock(inp, 2 * CLK_NS, stop))
    for win, expected in ((0, 64), (1, 256)):
        count, ovf = await measure(dut, inp, ADDR_EXT, win)
        dut._log.info(f"window {win}: count {count} (expected {expected} +/- 1)")
        assert abs(count - expected) <= 1
        assert ovf == 0
        # done is shown on the decimal point; the display shows the selected nibble
        for k in range(4):
            inp.set_uio(k)
            await ClockCycles(dut.clk, 2)
            assert dut.uo_out.value.to_unsigned() == 0x80 | SEG[(count >> (4 * k)) & 0xF]
        inp.set_uio(0)
    stop[0] = True
    await ClockCycles(dut.clk, 4)


@cocotb.test()
async def test_empty_addresses_stay_zero(dut):
    """Addresses 24 to 47 and 52 to 63 select nothing: the count stays 0 even with the external clock running."""
    inp = await reset(dut)
    stop = [False]
    cocotb.start_soon(ext_clock(inp, 7, stop))
    for addr in (24, 37, 47, 52, 57, 63):
        count, ovf = await measure(dut, inp, addr, 0)
        assert count == 0 and ovf == 0
    stop[0] = True
    await ClockCycles(dut.clk, 4)


@cocotb.test()
async def test_overflow_flag(dut):
    """External clock at 250 MHz over 16384 cycles of 25 ns: 102400 edges wrap to 36864 and set the flag."""
    inp = await reset(dut)
    stop = [False]
    cocotb.start_soon(ext_clock(inp, 2, stop))
    count, ovf = await measure(dut, inp, ADDR_EXT, 3, timeout_cycles=20000)
    stop[0] = True
    dut._log.info(f"count {count}, overflow {ovf}")
    assert ovf == 1
    assert abs(count - (102400 - 65536)) <= 1
    # a new measurement clears the counter and the flag
    count, ovf = await measure(dut, inp, 60, 0)
    assert count == 0 and ovf == 0


@cocotb.test()
async def test_ring_multiplexer(dut):
    """RTL only: every ring model (24 aging rings, N, R and D) gives its own count."""
    if is_gate_level(dut):
        dut._log.info("gate-level netlist: rings are not enabled in simulation, test skipped")
        return
    inp = await reset(dut)
    for addr in list(range(2 * NPAIRS)) + [ADDR_N, ADDR_R, ADDR_D]:
        count, ovf = await measure(dut, inp, addr, 0)
        exp = expected_count(addr)
        dut._log.info(f"address {addr}: count {count} (model {exp:.1f})")
        assert abs(count - exp) <= 2 and ovf == 0
    # longer window scales the count by 4
    count, _ = await measure(dut, inp, 0, 1)
    assert abs(count - 4 * expected_count(0)) <= 2


@cocotb.test()
async def test_independent_stress(dut):
    """RTL only: stress commands set and clear one pair at a time without touching the others."""
    if is_gate_level(dut):
        dut._log.info("gate-level netlist: rings are not enabled in simulation, test skipped")
        return
    inp = await reset(dut)

    async def stressed_pairs():
        out = set()
        for p in range(NPAIRS):
            if await stress_state(dut, inp, p):
                out.add(p)
        return out

    assert await stressed_pairs() == set()
    await stress_cmd(dut, inp, 2 * 3, OP_SET)          # pair 3 (reference address)
    await stress_cmd(dut, inp, 2 * 10 + 1, OP_SET)     # pair 10 (stressable address)
    await stress_cmd(dut, inp, 2 * 11, 0b00)           # no-op
    await stress_cmd(dut, inp, ADDR_N, OP_SET)         # not a pair (oscillator address): refused, pairs stressed
    await stress_cmd(dut, inp, 2 * 15, OP_SET)         # empty address (pair 15 does not exist): ignored
    assert await stressed_pairs() == {3, 10}

    # measurements keep working while pairs are stressed, including the stressed ring itself
    for addr in (2 * 3, 2 * 3 + 1, 2 * 10 + 1, 2 * 4 + 1, ADDR_R):
        count, _ = await measure(dut, inp, addr, 0)
        assert abs(count - expected_count(addr)) <= 2
    assert await stressed_pairs() == {3, 10}

    await stress_cmd(dut, inp, 2 * 3, OP_CLEAR)
    assert await stressed_pairs() == {10}
    await stress_cmd(dut, inp, 2 * 0, OP_SET)
    await stress_cmd(dut, inp, 2 * 11 + 1, OP_SET)
    assert await stressed_pairs() == {0, 10, 11}
    await stress_cmd(dut, inp, 0, OP_CLEAR_ALL)
    assert await stressed_pairs() == set()


@cocotb.test()
async def test_oscillator_stopped_after_reset(dut):
    """RTL and gate level: the clock oscillator is stopped after reset and a stop command is harmless."""
    inp = await reset(dut)
    assert await osc_measure(dut, 2, 1000) is None
    assert (uio(dut) >> 6) & 1 == 0
    assert await osc_state(dut, inp) == 0
    await stress_cmd(dut, inp, OSC_BASE, OP_CLEAR)
    assert await osc_measure(dut, 2, 500) is None
    assert await osc_state(dut, inp) == 0


@cocotb.test()
async def test_oscillator(dut):
    """RTL only: trim code, start and stop, 50 % duty cycle, and the interlock with the monitor."""
    if is_gate_level(dut):
        dut._log.info("gate-level netlist: the oscillator is not started in simulation, test skipped")
        return
    inp = await reset(dut)

    async def check_running(code):
        m = await osc_measure(dut)
        assert m is not None, f"oscillator should run with code {code}"
        period, duty = m
        dut._log.info(f"code {code}: period {period:.3f} ns (model {osc_period_ns(code):.3f}), duty {duty:.3f}")
        assert abs(period - osc_period_ns(code)) < 0.01
        assert abs(duty - 0.5) < 0.01

    # load a code and start
    await stress_cmd(dut, inp, OSC_BASE + 17, OP_SET)
    await check_running(17)
    assert await osc_state(dut, inp) == 1
    # a new code is not accepted while running
    await stress_cmd(dut, inp, OSC_BASE + 3, OP_SET)
    await check_running(17)

    # interlock: while it runs, a ring measurement and a stress command are ignored
    inp.set_addr(0)
    inp.set_ui(4, 2, 0)
    inp.set_ui(0, 1, 1)
    await ClockCycles(dut.clk, 4)
    inp.set_ui(0, 1, 0)
    await ClockCycles(dut.clk, 20)
    assert (uio(dut) >> 4) & 1 == 0 and (uio(dut) >> 3) & 1 == 0, "START of a ring must be ignored"
    await stress_cmd(dut, inp, 2 * 2, OP_SET)
    assert await stress_state(dut, inp, 2) == 0, "stress must be refused while the oscillator runs"
    # ... but the external clock can be measured (output looped back to ui_in[7] for calibration)
    stop = [False]
    cocotb.start_soon(ext_clock(inp, 2 * CLK_NS, stop))
    count, ovf = await measure(dut, inp, ADDR_EXT, 0)
    stop[0] = True
    assert abs(count - 64) <= 1 and ovf == 0
    await check_running(17)

    # stop: the output stays at 0
    await stress_cmd(dut, inp, OSC_BASE, OP_CLEAR)
    assert await osc_measure(dut, 2, 1000) is None
    assert (uio(dut) >> 6) & 1 == 0
    assert await osc_state(dut, inp) == 0

    # with a pair under stress the oscillator does not start
    await stress_cmd(dut, inp, 2 * 5, OP_SET)
    await stress_cmd(dut, inp, OSC_BASE + 31, OP_SET)
    assert await osc_measure(dut, 2, 1000) is None
    assert await osc_state(dut, inp) == 0
    await stress_cmd(dut, inp, 0, OP_CLEAR_ALL)

    # fastest and slowest codes
    for code in (31, 0):
        await stress_cmd(dut, inp, OSC_BASE + code, OP_SET)
        await check_running(code)
        await stress_cmd(dut, inp, OSC_BASE, OP_CLEAR)
    assert await osc_measure(dut, 2, 1000) is None
