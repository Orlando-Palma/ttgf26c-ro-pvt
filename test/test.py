# SPDX-FileCopyrightText: 2026 Orlando Arturo Palma Leon
# SPDX-License-Identifier: Apache-2.0
#
# Tests for tt_um_orlando_palma_ro_pvt. Only the top-level ports are used, so the same file runs
# on the RTL (make) and on the post-layout netlist (make GATES=yes, the gl_test job).
# The ring oscillators are exercised only in RTL simulation, where they are ideal models; in the
# gate-level netlist they are real standard-cell loops with zero delay, so they are never enabled
# there and the counter is tested through the external clock input instead.

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import ClockCycles, Timer

CLK_NS = 20                      # 50 MHz, as in src/config.json
SEG = [0x3F, 0x06, 0x5B, 0x4F, 0x66, 0x6D, 0x7D, 0x07,
       0x7F, 0x6F, 0x77, 0x7C, 0x39, 0x5E, 0x79, 0x71]

SRC_A1, SRC_A1S, SRC_N, SRC_R, SRC_D, SRC_EXT, SRC_A2, SRC_A2S = 0, 1, 2, 3, 4, 5, 6, 7

# counts of the ideal RTL ring models over 256 cycles of 20 ns (5.12 us):
# half periods 5.000, 5.263, 5.500, 6.000, 6.500, 5.800 and 4.800 ns
RING_COUNTS = {SRC_A1: 512, SRC_A1S: 486, SRC_N: 465, SRC_R: 426, SRC_D: 393, SRC_A2: 441, SRC_A2S: 533}


def is_gate_level(dut):
    # tb.v declares VPWR only when GL_TEST is defined
    try:
        dut.VPWR
        return True
    except AttributeError:
        return False


class Inputs:
    """Shadow copy of ui_in so that single bits can be changed without touching the rest."""

    def __init__(self, dut):
        self.dut = dut
        self.value = 0

    def write(self):
        self.dut.ui_in.value = self.value

    def set_field(self, lsb, width, val):
        mask = ((1 << width) - 1) << lsb
        self.value = (self.value & ~mask) | ((val << lsb) & mask)
        self.write()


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


async def ext_clock(ui, half_ns, stop):
    """Toggle ui_in[7] with the given half period until stop[0] becomes True."""
    level = 0
    while not stop[0]:
        await Timer(half_ns, unit="ns")
        level ^= 1
        ui.set_field(7, 1, level)
    ui.set_field(7, 1, 0)


def uio(dut):
    return dut.uio_out.value.to_unsigned()


async def measure(dut, ui, src, win, timeout_cycles=20000):
    ui.set_field(1, 3, src)
    ui.set_field(4, 2, win)
    ui.set_field(0, 1, 1)
    await ClockCycles(dut.clk, 4)
    ui.set_field(0, 1, 0)
    await ClockCycles(dut.clk, 2)
    assert (uio(dut) >> 4) & 1 == 1, "busy should be set after start"
    for _ in range(timeout_cycles):
        await ClockCycles(dut.clk, 1)
        if (uio(dut) >> 3) & 1:
            break
    else:
        raise AssertionError("measurement did not finish")
    assert (uio(dut) >> 4) & 1 == 0, "busy should be clear when done"
    return await read_count(dut)


async def read_count(dut):
    dut.uio_in.value = 0b100             # raw mode, low byte
    await ClockCycles(dut.clk, 1)
    lo = dut.uo_out.value.to_unsigned()
    dut.uio_in.value = 0b101             # raw mode, high byte
    await ClockCycles(dut.clk, 1)
    hi = dut.uo_out.value.to_unsigned()
    dut.uio_in.value = 0b000
    await ClockCycles(dut.clk, 1)
    return (hi << 8) | lo, (uio(dut) >> 5) & 1


@cocotb.test()
async def test_reset_state(dut):
    """After reset: digit 0 on the display, no decimal point, uio[2:0] inputs and uio[7:3] outputs."""
    await reset(dut)
    assert dut.uio_oe.value.to_unsigned() == 0xF8
    assert dut.uo_out.value.to_unsigned() == SEG[0]
    assert uio(dut) == 0x00
    count, ovf = await read_count(dut)
    assert count == 0 and ovf == 0


@cocotb.test()
async def test_external_clock_count(dut):
    """External clock of 4 clock periods, windows of 256 and 1024 cycles: 64 and 256 counts."""
    ui = await reset(dut)
    stop = [False]
    cocotb.start_soon(ext_clock(ui, 2 * CLK_NS, stop))
    for win, expected in ((0, 64), (1, 256)):
        count, ovf = await measure(dut, ui, SRC_EXT, win)
        dut._log.info(f"window {win}: count {count} (expected {expected} +/- 1)")
        assert abs(count - expected) <= 1
        assert ovf == 0
        # done is shown on the decimal point; the display shows the selected nibble
        for k in range(4):
            dut.uio_in.value = k
            await ClockCycles(dut.clk, 1)
            assert dut.uo_out.value.to_unsigned() == 0x80 | SEG[(count >> (4 * k)) & 0xF]
        dut.uio_in.value = 0
    stop[0] = True
    await ClockCycles(dut.clk, 4)


@cocotb.test()
async def test_external_idle_stays_zero(dut):
    """External source with no clock: the count stays 0 (no stray edges from the gating)."""
    ui = await reset(dut)
    for win in (0, 1):
        count, ovf = await measure(dut, ui, SRC_EXT, win)
        assert count == 0 and ovf == 0


@cocotb.test()
async def test_overflow_flag(dut):
    """External clock at 250 MHz over 16384 cycles: 81920 edges wrap to 16384 and set the flag."""
    ui = await reset(dut)
    stop = [False]
    cocotb.start_soon(ext_clock(ui, 2, stop))
    count, ovf = await measure(dut, ui, SRC_EXT, 3, timeout_cycles=20000)
    stop[0] = True
    dut._log.info(f"count {count}, overflow {ovf}")
    assert ovf == 1
    assert abs(count - (81920 - 65536)) <= 1
    # a new measurement (external source, now idle) clears the counter and the flag
    await ClockCycles(dut.clk, 4)
    count, ovf = await measure(dut, ui, SRC_EXT, 0)
    assert count == 0 and ovf == 0


@cocotb.test()
async def test_ring_multiplexer(dut):
    """RTL only: each ring model gives its own count (window 256 cycles = 5.12 us)."""
    if is_gate_level(dut):
        dut._log.info("gate-level netlist: rings are not enabled in simulation, test skipped")
        return
    ui = await reset(dut)
    for src, exp in RING_COUNTS.items():
        count, ovf = await measure(dut, ui, src, 0)
        dut._log.info(f"source {src}: count {count} (model {exp})")
        assert abs(count - exp) <= 2 and ovf == 0
    # longer window scales the count by 4
    count, _ = await measure(dut, ui, SRC_A1, 1)
    assert abs(count - 2048) <= 2


@cocotb.test()
async def test_independent_stress(dut):
    """RTL only: the WIN pins latched on the STRESS edge pick which aging pair is stressed."""
    if is_gate_level(dut):
        dut._log.info("gate-level netlist: rings are not enabled in simulation, test skipped")
        return
    ui = await reset(dut)

    def flags():
        return (uio(dut) >> 6) & 0b11      # {pair 2, pair 1}

    for mask in (0b01, 0b10, 0b11, 0b00):
        ui.set_field(4, 2, mask)            # choose the pairs with WIN ...
        ui.set_field(6, 1, 1)               # ... and raise STRESS
        await ClockCycles(dut.clk, 4)
        assert flags() == mask, f"mask {mask:02b}: flags {flags():02b}"
        # WIN can now change for a measurement without touching the stress selection
        for src in (SRC_A1, SRC_A1S, SRC_A2, SRC_A2S):
            count, _ = await measure(dut, ui, src, 0)
            assert abs(count - RING_COUNTS[src]) <= 2
            assert flags() == mask
        ui.set_field(6, 1, 0)               # STRESS low stops every stressed copy
        await ClockCycles(dut.clk, 4)
        assert flags() == 0
