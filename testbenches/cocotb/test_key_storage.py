"""cocotb tests for components/key_generation/key_storage.vhd ("KeyStorage": Old | New).

KS-01  After Greset both keys are 0 (Old and New map identically)
KS-02  Shift: Old <- New, New <- KeyIn, visible right after the edge
KS-03  No Shift -> both keys hold, whatever KeyIn does
KS-04  Three churns in a row: each key moves New -> Old exactly once
KS-05  Shift is ignored while Greset is high
KS-06  ONE Shift moves the WHOLE 56-bit key in one clock edge: a single 1 walked
       through all 56 bit positions (then all-ones and checkerboards) arrives in
       New, and on the next Shift in Old, in the SAME bit position -- a parallel
       56-bit move, not a 1-bit-per-clock serial shift, and no bit dropped
KS-07  Shift is a level-sensitive enable: held high for 2 edges it shifts twice
       (documents why KeyGen's NewKey must be a 1-cycle pulse -- see KG-02, KG-09)
"""

import random

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import ReadOnly, RisingEdge, Timer


async def start(dut):
    cocotb.start_soon(Clock(dut.clk, 10, unit="ns").start())
    dut.Greset.value = 1
    dut.Shift.value = 0
    dut.KeyIn.value = 0
    await RisingEdge(dut.clk)
    await RisingEdge(dut.clk)
    dut.Greset.value = 0
    await RisingEdge(dut.clk)


async def keys(dut):
    await ReadOnly()
    out = dut.OldKey.value.to_unsigned(), dut.NewKey.value.to_unsigned()
    await Timer(1, unit="ns")
    return out


async def shift_in(dut, key):
    dut.KeyIn.value = key
    dut.Shift.value = 1
    await RisingEdge(dut.clk)
    dut.Shift.value = 0


@cocotb.test()
async def test_reset_zero(dut):
    """KS-01"""
    await start(dut)
    assert await keys(dut) == (0, 0)


@cocotb.test()
async def test_shift(dut):
    """KS-02"""
    await start(dut)
    k1 = random.Random(1).getrandbits(len(dut.KeyIn))
    await shift_in(dut, k1)
    assert await keys(dut) == (0, k1)


@cocotb.test()
async def test_hold_without_shift(dut):
    """KS-03"""
    await start(dut)
    k1 = 0x123456789ABCDE
    await shift_in(dut, k1)
    for junk in (0xFFFFFFFFFFFFFF, 0, 0x55555555555555):
        dut.KeyIn.value = junk
        await RisingEdge(dut.clk)
        assert await keys(dut) == (0, k1), "keys changed without Shift"


@cocotb.test()
async def test_three_churns(dut):
    """KS-04"""
    await start(dut)
    rng = random.Random(3)
    ks = [rng.getrandbits(len(dut.KeyIn)) for _ in range(3)]
    prev = 0
    for k in ks:
        await shift_in(dut, k)
        assert await keys(dut) == (prev, k)
        await RisingEdge(dut.clk)              # a few quiet cycles between churns
        assert await keys(dut) == (prev, k)
        prev = k


@cocotb.test()
async def test_shift_ignored_in_reset(dut):
    """KS-05"""
    await start(dut)
    await shift_in(dut, 0xAAAA)
    dut.Greset.value = 1
    dut.KeyIn.value = 0xBBBB
    dut.Shift.value = 1
    await RisingEdge(dut.clk)
    dut.Shift.value = 0
    dut.Greset.value = 0
    assert await keys(dut) == (0, 0), "reset must clear, not shift"


@cocotb.test()
async def test_shift_moves_all_56_bits(dut):
    """KS-06"""
    await start(dut)
    n = len(dut.KeyIn)
    assert n == 56 and len(dut.OldKey) == 56 and len(dut.NewKey) == 56, \
        f"keys are {n}/{len(dut.OldKey)}/{len(dut.NewKey)} bits, the diagram says 56"
    mask = (1 << n) - 1
    patterns = ([1 << i for i in range(n)]                       # walking one, bit 0 .. bit 55
                + [mask, 0xAAAAAAAAAAAAAA & mask, 0x55555555555555 & mask, 1 << (n - 1), 0])
    prev = 0
    for p in patterns:
        await shift_in(dut, p)                                   # exactly ONE edge with Shift = 1
        old, new = await keys(dut)
        assert new == p, f"New should be {p:014x} after one Shift, got {new:014x}"
        assert old == prev, (f"Old should hold all 56 bits of the previous New ({prev:014x}) "
                             f"after one Shift, got {old:014x}")
        prev = p
    dut._log.info("KS-06: %d single Shift pulses, each moved the full %d-bit key", len(patterns), n)


@cocotb.test()
async def test_shift_held_two_cycles(dut):
    """KS-07"""
    await start(dut)
    k1, k2 = 0x11111111111111, 0x22222222222222
    await shift_in(dut, k1)                                      # Old = 0, New = k1
    dut.KeyIn.value = k2
    dut.Shift.value = 1
    await RisingEdge(dut.clk)                                    # shift 1: Old = k1, New = k2
    await RisingEdge(dut.clk)                                    # shift 2: Old = k2, New = k2
    dut.Shift.value = 0
    assert await keys(dut) == (k2, k2), "Shift held 2 edges should shift twice (k1 is lost)"
