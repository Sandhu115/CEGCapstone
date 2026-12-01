"""cocotb tests for a free inverse of permutation_network.vhd.

THE CLAIM
---------
The network is a palindrome: its stage pairing pattern is 0 1 2 3 2 1 0, the
same read forwards or backwards. Running it with the key's seven 8-bit stage
chunks REVERSED should therefore undo it exactly, with no second network and
no extra hardware:

    physical = net(logical, key)
    logical  = net(physical, reverse_stage_chunks(key))      for every key

If that holds, churn does not need a separate inverse network to map physical
addresses back to logical ones. The same instance does both jobs, with the key
chunks fed in the other order.

WHY IT SHOULD BE TRUE
---------------------
A Beneš network applied in reverse is the inverse permutation. Reversing the
network means reversing the order of its stages -- and because the pairing
pattern is symmetric, the reversed network is wired identically to the forward
one. All that is left to undo is which key byte drives which stage, and that is
exactly what reversing the chunks does.

    stage:  0 1 2 3 4 5 6          pairing: 0 1 2 3 2 1 0
    key:    K0 K1 K2 K3 K4 K5 K6   reversed: K6 K5 K4 K3 K2 K1 K0

This was confirmed in a Python model (3,000 of 3,000 keys). These tests confirm
it on the hardware itself.

  IN-01  round trip on a handful of fixed, hand-picked addresses
  IN-02  exhaustive: all 65,536 block indices round trip, one fixed key
  IN-03  randomised: 50 random keys x 200 random addresses round trip
  IN-04  the reversed key reproduces the exact inverse PERMUTATION, not merely
         a round trip -- checked by mapping all 16 one-hot block indices
  IN-05  NEGATIVE CONTROL: an un-reversed key must NOT invert. If this passes
         quietly, the other tests are not proving what they claim.
"""

import os
import random

import cocotb
from cocotb.triggers import Timer

BLOCK_LSB = 6                       # RTL window: logical_address(21 downto 6)
BLOCK_MASK = 0xFFFF << BLOCK_LSB
PASS_MASK = 0xFFFFFFFF & ~BLOCK_MASK

BASE_GUARD = 0x2A5 << 22            # 10-bit base,   bits 31:22
OFFSET_GUARD = 0x2A                 # 6-bit  offset, bits  5:0


def reverse_stage_chunks(key: int) -> int:
    """Swap the order of the seven 8-bit stage chunks of a 56-bit key.

    Stage s of the RTL reads key(8s+7 downto 8s), so stage 0 takes what stage 6
    had, stage 1 takes stage 5's, and so on.
    """
    out = 0
    for s in range(7):
        out |= ((key >> (8 * (6 - s))) & 0xFF) << (8 * s)
    return out


def pack(block: int) -> int:
    return BASE_GUARD | (block << BLOCK_LSB) | OFFSET_GUARD


def block_of(addr: int) -> int:
    return (addr & BLOCK_MASK) >> BLOCK_LSB


async def net(dut, addr: int, key: int) -> int:
    """One pass through the combinational network."""
    dut.logical_address.value = addr
    dut.key.value = key
    await Timer(1, unit="ns")
    return dut.physical_address.value.to_unsigned()


async def round_trip(dut, addr: int, key: int) -> int:
    """Forward with `key`, then back with the chunk-reversed key."""
    forward = await net(dut, addr, key)
    return await net(dut, forward, reverse_stage_chunks(key))


@cocotb.test()
async def test_round_trip_fixed(dut):
    """IN-01: a few hand-picked addresses survive the round trip."""
    key = 0x0123456789ABCD
    for block in (0x0000, 0x0001, 0x1234, 0xABCD, 0xFFFF, 0x8001, 0x5555):
        addr = pack(block)
        back = await round_trip(dut, addr, key)
        assert back == addr, (
            f"block 0x{block:04X}: round trip gave 0x{back:08X}, expected 0x{addr:08X}")
    dut._log.info("IN-01 ok: fixed addresses round trip")


@cocotb.test()
async def test_round_trip_exhaustive(dut):
    """IN-02: every one of the 65,536 block indices round trips, one fixed key.

    Set AMTD_SWEEP to shorten this while iterating, e.g. AMTD_SWEEP=4096.
    """
    key = 0x89ABCDEF012345
    limit = int(os.getenv("AMTD_SWEEP", 1 << 16))
    step = max(1, (1 << 16) // limit)
    checked = 0
    for block in range(0, 1 << 16, step):
        addr = pack(block)
        back = await round_trip(dut, addr, key)
        assert back == addr, (
            f"block 0x{block:04X}: round trip gave 0x{back:08X}, expected 0x{addr:08X}")
        checked += 1
    dut._log.info(f"IN-02 ok: {checked} block indices round trip, key=0x{key:014X}")


@cocotb.test()
async def test_round_trip_random_keys(dut):
    """IN-03: 50 random keys x 200 random addresses."""
    rng = random.Random(1)
    for _ in range(50):
        key = rng.getrandbits(56)
        for _ in range(200):
            addr = rng.getrandbits(32)
            back = await round_trip(dut, addr, key)
            assert back == addr, (
                f"key 0x{key:014X} addr 0x{addr:08X}: round trip gave 0x{back:08X}")
    dut._log.info("IN-03 ok: 50 keys x 200 addresses round trip")


@cocotb.test()
async def test_is_the_true_inverse(dut):
    """IN-04: the reversed key gives the exact inverse PERMUTATION.

    A round trip alone would also pass if the network were doing something odd
    that happened to cancel. This reads the permutation out directly: feed each
    of the 16 one-hot block indices through, which says where every bit lands,
    and check the reversed key maps them back one for one.
    """
    rng = random.Random(2)
    for _ in range(25):
        key = rng.getrandbits(56)
        rev = reverse_stage_chunks(key)

        forward = {}
        for i in range(16):
            out = await net(dut, pack(1 << i), key)
            dest = block_of(out)
            assert dest.bit_count() == 1, (
                f"a one-hot input gave 0x{dest:04X}: this is not a bit permutation")
            forward[i] = dest.bit_length() - 1

        for i, j in forward.items():
            out = await net(dut, pack(1 << j), rev)
            assert block_of(out) == (1 << i), (
                f"key 0x{key:014X}: bit {i} -> {j} forward, but {j} does not "
                f"come back to {i} under the reversed key")
    dut._log.info("IN-04 ok: reversed key is the exact inverse permutation, 25 keys")


@cocotb.test()
async def test_unreversed_key_does_not_invert(dut):
    """IN-05 negative control: running twice with the SAME key must not undo it.

    If applying the key twice happened to return the original address, the
    round trip in IN-01..03 would prove nothing about chunk reversal. A key
    whose chunks are a palindrome inverts itself legitimately, so those are
    skipped rather than counted as failures.
    """
    rng = random.Random(3)
    undone = 0
    trials = 0
    for _ in range(300):
        key = rng.getrandbits(56)
        if reverse_stage_chunks(key) == key:
            continue                        # palindromic key: self-inverse, fair enough
        trials += 1
        addr = pack(rng.getrandbits(16))
        once = await net(dut, addr, key)
        twice = await net(dut, once, key)
        if twice == addr:
            undone += 1
    pct = 100.0 * undone / trials if trials else 0.0
    dut._log.info(f"IN-05: same key applied twice returned the original on "
                  f"{undone}/{trials} ({pct:.0f}%)")
    assert undone < trials // 2, (
        "applying the same key twice undid the permutation too often -- the "
        "round-trip tests are not actually exercising the chunk reversal")
