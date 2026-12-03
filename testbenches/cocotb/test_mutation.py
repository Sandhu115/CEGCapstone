"""Mutation test: does the golden-model comparison actually catch a bug?

THE QUESTION THIS ANSWERS
-------------------------
Every other test in this repo reports PASS. That is only worth something if a
FAIL is possible -- a comparison that can never fail proves nothing, however
many inputs it sweeps.

amtd_benes_stub.vhd carries an INJECT_BUG generic for exactly this purpose:

    INJECT_BUG = 0   correct network
    INJECT_BUG = 1   stage 3 stuck straight (one column of switches ignores
                     its key bits, so 8 of the 56 key bits do nothing)
    INJECT_BUG = 2   output bit 0 stuck at 0 (the permutation is no longer a
                     bijection -- two inputs collide on one output)

The same comparison is run against all three builds. It must agree with the
correct one and disagree with both broken ones. The test therefore INVERTS its
assertion when a bug is injected: finding a mismatch is the pass condition.

Bug 1 is the subtle case and the one worth caring about. A whole stage going
dead is invisible from the outside -- the network still permutes, still looks
random, still round trips. It is the same class of fault as a stage being
mis-wired, which is what this comparison exists to catch.

KEY FORMAT
----------
golden_model.stage_keys() expects a key in the RTL's numbering and translates
it internally. The stub uses the model's own numbering, so a key meant for the
stub has to be pushed through model_key_to_rtl_key() first, otherwise the
translation inside the model would corrupt it.

  MU-01  the model's verdict on this build, with the assertion inverted when a
         bug is injected
"""

import os
import random

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import RisingEdge

import golden_model
from key_remap import model_key_to_rtl_key

INJECT = int(os.getenv("AMTD_INJECT", "0"))
TRIALS = int(os.getenv("AMTD_TRIALS", "2000"))


async def start(dut):
    cocotb.start_soon(Clock(dut.clk, 10, unit="ns").start())
    dut.rst_n.value = 0
    dut.in_valid.value = 1
    dut.addr_in.value = 0
    dut.key.value = 0
    for _ in range(3):
        await RisingEdge(dut.clk)
    dut.rst_n.value = 1
    await RisingEdge(dut.clk)


async def stub_permute(dut, block: int, key: int) -> int:
    """One block index through the stub. Its output is registered: 1 cycle."""
    dut.addr_in.value = block
    dut.key.value = key
    await RisingEdge(dut.clk)
    await RisingEdge(dut.clk)
    return dut.addr_out.value.to_unsigned()


def model_permute(block: int, stub_key: int) -> int:
    """The golden model's answer for a key written in the stub's numbering."""
    return golden_model.permute(block, model_key_to_rtl_key(stub_key))


@cocotb.test()
async def test_model_catches_injected_bug(dut):
    """MU-01: compare the stub against the model and judge by what was injected."""
    await start(dut)
    rng = random.Random(1234 + INJECT)

    mismatches = 0
    first = None
    for _ in range(TRIALS):
        block = rng.getrandbits(16)
        key = rng.getrandbits(56)
        got = await stub_permute(dut, block, key)
        want = model_permute(block, key)
        if got != want:
            mismatches += 1
            if first is None:
                first = (block, key, got, want)

    pct = 100.0 * mismatches / TRIALS
    dut._log.info(f"MU-01 INJECT_BUG={INJECT}: {mismatches}/{TRIALS} "
                  f"({pct:.0f}%) disagree with the golden model")
    if first:
        b, k, got, want = first
        dut._log.info(f"         first: block 0x{b:04X} key 0x{k:014X} "
                      f"-> DUT 0x{got:04X}, model 0x{want:04X}")

    if INJECT == 0:
        assert mismatches == 0, (
            f"the unmodified network disagreed with the model on "
            f"{mismatches}/{TRIALS} inputs -- that is a real failure")
        dut._log.info("         verdict: correct build agrees. As expected.")
    else:
        assert mismatches > 0, (
            f"INJECT_BUG={INJECT} was built in, but the model agreed on every "
            f"one of {TRIALS} inputs. The comparison cannot detect this fault, "
            f"so every other PASS in this repo is worth less than it looks.")
        dut._log.info("         verdict: planted bug DETECTED. The test has teeth.")
