"""cocotb tests for components/key_generation/key_gen.vhd ("KeyGen").

A Python copy of the LFSR is the golden model: if the RTL steps it the same
way, a key taken d cycles after another must equal step^d(first key).

KG-01  After Greset: NewKey = 0 and Key = 0 (no key until the churn asks)
KG-02  Gen -> NewKey is high for exactly one cycle, and Key changes that cycle
KG-03  Key is never all zeros (200 keys taken at random times)
KG-04  All 200 keys are different
KG-05  Two keys d cycles apart match the Python LFSR model (the RTL is the LFSR we think it is)
KG-06  Key holds between Gens
KG-07  EntropyIn changes the key stream (the TRNG hook is really wired in)
KG-08  Each key bit is set in 30-70 % of 200 keys (rough randomness sanity check)
KG-09  Gen held high for 5 cycles -> ONE new key and ONE NewKey pulse (old key not lost)
"""

import random

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import ReadOnly, RisingEdge, Timer

MASK = (1 << 56) - 1
SEED = 0xA53CF0690FC35A


def step(s, e=0):
    fb = ((s >> 55) ^ (s >> 54) ^ (s >> 34) ^ (s >> 33) ^ e) & 1
    n = ((s << 1) & MASK) | fb
    return SEED if n == 0 else n


async def start(dut, entropy=0, clock=True):
    if clock:                                           # one clock per test (KG-07 resets twice)
        cocotb.start_soon(Clock(dut.clk, 10, unit="ns").start())
    dut.Greset.value = 1
    dut.Gen.value = 0
    dut.EntropyIn.value = entropy
    await RisingEdge(dut.clk)
    await RisingEdge(dut.clk)
    dut.Greset.value = 0


async def take_key(dut):
    """Pulse Gen for one edge; return (key, cycles NewKey was high)."""
    dut.Gen.value = 1
    await RisingEdge(dut.clk)
    dut.Gen.value = 0
    await ReadOnly()
    key = dut.Key.value.to_unsigned()
    high = int(dut.NewKey.value)
    await RisingEdge(dut.clk)
    await ReadOnly()
    high += int(dut.NewKey.value)
    await Timer(1, unit="ns")
    return key, high


async def take_keys(dut, count, rng):
    keys = []
    for _ in range(count):
        for _ in range(rng.randrange(0, 40)):          # random gap between churns
            await RisingEdge(dut.clk)
        keys.append((await take_key(dut))[0])
    return keys


@cocotb.test()
async def test_reset(dut):
    """KG-01"""
    await start(dut)
    await ReadOnly()
    assert int(dut.NewKey.value) == 0 and dut.Key.value.to_unsigned() == 0


@cocotb.test()
async def test_newkey_one_pulse(dut):
    """KG-02"""
    await start(dut)
    await RisingEdge(dut.clk)
    key, high_cycles = await take_key(dut)
    assert high_cycles == 1, f"NewKey was high for {high_cycles} cycles, expected 1"
    assert key != 0


@cocotb.test()
async def test_never_zero_and_unique(dut):
    """KG-03, KG-04"""
    await start(dut)
    keys = await take_keys(dut, 200, random.Random(7))
    assert 0 not in keys, "KeyGen produced an all-zero key"
    assert len(set(keys)) == len(keys), "KeyGen repeated a key"


@cocotb.test()
async def test_matches_lfsr_model(dut):
    """KG-05: Gen at two edges d cycles apart -> key2 == step^d(key1)."""
    await start(dut)
    rng = random.Random(5)
    for _ in range(20):
        k1, _ = await take_key(dut)                     # Gen at edge t
        gap = rng.randrange(1, 60)                      # take_key used 1 more edge
        for _ in range(gap):
            await RisingEdge(dut.clk)
        k2, _ = await take_key(dut)                     # Gen at edge t + 2 + gap
        expect = k1
        for _ in range(2 + gap):
            expect = step(expect)
        assert k2 == expect, f"gap {gap}: RTL key does not match the LFSR model"


@cocotb.test()
async def test_key_holds(dut):
    """KG-06"""
    await start(dut)
    k, _ = await take_key(dut)
    for _ in range(20):
        await RisingEdge(dut.clk)
        await ReadOnly()
        assert dut.Key.value.to_unsigned() == k and int(dut.NewKey.value) == 0
        await Timer(1, unit="ns")


@cocotb.test()
async def test_entropy_changes_stream(dut):
    """KG-07: same Gen timing, EntropyIn = 1 instead of 0 -> different key."""
    await start(dut, entropy=0)
    for _ in range(10):
        await RisingEdge(dut.clk)
    k0, _ = await take_key(dut)
    await start(dut, entropy=1, clock=False)            # same clock, just reset again
    for _ in range(10):
        await RisingEdge(dut.clk)
    k1, _ = await take_key(dut)
    assert k0 != k1, "EntropyIn had no effect on the key"


@cocotb.test()
async def test_bit_balance(dut):
    """KG-08"""
    await start(dut)
    keys = await take_keys(dut, 200, random.Random(8))
    for b in range(56):
        ones = sum((k >> b) & 1 for k in keys)
        assert 60 <= ones <= 140, f"key bit {b} set in {ones}/200 keys"


@cocotb.test()
async def test_gen_held_high(dut):
    """KG-09"""
    await start(dut)
    await RisingEdge(dut.clk)
    dut.Gen.value = 1
    pulses, keys = 0, set()
    for _ in range(5):
        await RisingEdge(dut.clk)
        await ReadOnly()
        pulses += int(dut.NewKey.value)
        keys.add(dut.Key.value.to_unsigned())
        await Timer(1, unit="ns")
    dut.Gen.value = 0
    assert pulses == 1, f"Gen held 5 cycles gave {pulses} NewKey pulses, expected 1"
    assert len(keys) == 1, "Key changed more than once while Gen was held"
