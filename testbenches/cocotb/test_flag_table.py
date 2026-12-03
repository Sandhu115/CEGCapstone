"""cocotb tests for junk/flag_table.vhd ("Flag Table").

FLAG_LATENCY (from the runner) is 1 for REGISTERED_READ = true, 0 for false.
Addresses are 32-bit logical BYTE addresses in the team's contract (Dec 2):
Base [31:21] | Index [20:5] | Block [4:2] | Byte [1:0]. The table keeps one flag
pair per BLOCK, so its 19-bit index is Index & Block = bits 20..2 (524,288 entries).
FT_BLOCK_BITS / FT_OFFSET_BITS (from the runner) follow the VHDL generics.

FT-01  After reset every block reads Mov = 0, Buff = 0
FT-02  Setting one block's Mov changes only that block, after FLAG_LATENCY cycles
       (including the other blocks of the same line)
FT-03  Buff can be set and cleared on its own
FT-04  Byte bits and base bits are ignored (any byte of the block, any base)
FT-05  500 random writes/reads match a Python scoreboard
FT-06  Epoch: mark EVERY block moved, flip Epoch -> every block reads "not moved"
       with no clearing pass (Michael's trick); mark again -> "moved"
FT-07  Writes during Greset are ignored
FT-08  Read and write of the same block in one cycle (registered: old flags, or new with WRITE_FIRST)
FT-09  WRITE_FIRST (Dec 3, used with churn_flag_bridge): a write is seen by the read
       port in its own cycle (combinational) / right after its edge (registered);
       a write to ANOTHER block is not. Read-first builds show the old flags.
"""

import os
import random

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import FallingEdge, ReadOnly, RisingEdge, Timer

LAT = int(os.environ.get("FLAG_LATENCY", "1"))
BLOCK_BITS = int(os.environ.get("FT_BLOCK_BITS", "19"))   # Index (16) & Block (3)
OFFSET_BITS = int(os.environ.get("FT_OFFSET_BITS", "2"))  # Byte bits, ignored
BLOCKS = 1 << BLOCK_BITS
OFFSETS = 1 << OFFSET_BITS
BASE_SHIFT = OFFSET_BITS + BLOCK_BITS                     # 21: Base = bits 31..21
BASES = 1 << (32 - BASE_SHIFT)
WRITE_FIRST = os.environ.get("FT_WRITE_FIRST", "0") == "1"


def addr(block, offset=0, base=0):
    return (base << BASE_SHIFT) | (block << OFFSET_BITS) | offset


async def start(dut):
    cocotb.start_soon(Clock(dut.clk, 10, unit="ns").start())
    dut.Greset.value = 1
    dut.SetFlags.value = 0
    dut.MovIn.value = 0
    dut.BuffIn.value = 0
    dut.Epoch.value = 0
    dut.Addr.value = 0
    dut.ProgramAddress.value = 0
    await RisingEdge(dut.clk)
    await RisingEdge(dut.clk)
    dut.Greset.value = 0
    await RisingEdge(dut.clk)


async def set_flags(dut, block_addr, mov, buff):
    dut.Addr.value = block_addr
    dut.MovIn.value = mov
    dut.BuffIn.value = buff
    dut.SetFlags.value = 1
    await RisingEdge(dut.clk)
    dut.SetFlags.value = 0


async def read_flags(dut, prog_addr):
    """Present ProgramAddress, wait LAT edges, return (Mov, Buff)."""
    dut.ProgramAddress.value = prog_addr
    if LAT == 0:
        await FallingEdge(dut.clk)    # mid-cycle: never lands on a rising edge
    for _ in range(LAT):
        await RisingEdge(dut.clk)
    await ReadOnly()
    out = int(dut.Mov.value), int(dut.Buff.value)
    await Timer(1, unit="ns")
    return out


@cocotb.test()
async def test_reset_all_clear(dut):
    """FT-01"""
    await start(dut)
    for b in random.Random(1).sample(range(BLOCKS), 200):
        assert await read_flags(dut, addr(b)) == (0, 0), f"block {b} not clear"


@cocotb.test()
async def test_set_one_block(dut):
    """FT-02"""
    await start(dut)
    await set_flags(dut, addr(1234), 1, 0)
    assert await read_flags(dut, addr(1234)) == (1, 0)
    for b in (1233, 1235, 0, BLOCKS - 1):
        assert await read_flags(dut, addr(b)) == (0, 0), f"block {b} changed too"


@cocotb.test()
async def test_buff_set_and_clear(dut):
    """FT-03"""
    await start(dut)
    await set_flags(dut, addr(77), 0, 1)
    assert await read_flags(dut, addr(77)) == (0, 1)
    await set_flags(dut, addr(77), 1, 1)
    assert await read_flags(dut, addr(77)) == (1, 1)
    await set_flags(dut, addr(77), 1, 0)
    assert await read_flags(dut, addr(77)) == (1, 0)


@cocotb.test()
async def test_offset_and_base_ignored(dut):
    """FT-04"""
    await start(dut)
    await set_flags(dut, addr(500, offset=OFFSETS - 1, base=3), 1, 1)
    for off, base in ((0, 0), (OFFSETS - 1, 0), (OFFSETS // 2, BASES - 1), (1 % OFFSETS, 3)):
        assert await read_flags(dut, addr(500, off, base)) == (1, 1), f"offset {off} base {base}"


@cocotb.test()
async def test_random_scoreboard(dut):
    """FT-05"""
    await start(dut)
    rng = random.Random(4912)
    blocks = rng.sample(range(BLOCKS), 64)
    model = {b: (0, 0) for b in blocks}
    for b in blocks:                                    # earlier tests left flags behind
        await set_flags(dut, addr(b), 0, 0)
    for _ in range(500):
        b = rng.choice(blocks)
        if rng.random() < 0.5:
            model[b] = (rng.getrandbits(1), rng.getrandbits(1))
            await set_flags(dut, addr(b, rng.randrange(OFFSETS)), *model[b])
        else:
            assert await read_flags(dut, addr(b, rng.randrange(OFFSETS))) == model[b], f"block {b}"


@cocotb.test()
async def test_epoch_needs_no_clearing(dut):
    """FT-06: a whole churn's worth of writes (one per block: 524,288), then one Epoch flip."""
    await start(dut)
    rng = random.Random(6)
    dut.Epoch.value = 0
    dut.MovIn.value = 1
    dut.BuffIn.value = 0
    dut.SetFlags.value = 1
    for b in range(BLOCKS):                             # churn #1 moves every block
        dut.Addr.value = addr(b)
        await RisingEdge(dut.clk)
    dut.SetFlags.value = 0
    sample = rng.sample(range(BLOCKS), 300)
    for b in sample[:100]:
        assert (await read_flags(dut, addr(b)))[0] == 1, f"block {b} should be moved"

    dut.Epoch.value = 1                                 # churn #2 starts: flip, don't clear
    await RisingEdge(dut.clk)
    for b in sample:
        assert (await read_flags(dut, addr(b)))[0] == 0, f"block {b} should read 'not moved'"

    moved = sample[:50]                                 # churn #2 moves some blocks
    for b in moved:
        await set_flags(dut, addr(b), 1, 0)
    for b in sample:
        want = 1 if b in moved else 0
        assert (await read_flags(dut, addr(b)))[0] == want, f"block {b} in churn #2"
    dut.Epoch.value = 0


@cocotb.test()
async def test_no_write_in_reset(dut):
    """FT-07"""
    await start(dut)
    await set_flags(dut, addr(9), 0, 0)
    dut.Greset.value = 1
    await set_flags(dut, addr(9), 1, 1)
    dut.Greset.value = 0
    await RisingEdge(dut.clk)
    assert await read_flags(dut, addr(9)) == (0, 0)


@cocotb.test()
async def test_read_during_write(dut):
    """FT-08"""
    await start(dut)
    await set_flags(dut, addr(42), 0, 0)
    dut.ProgramAddress.value = addr(42)
    await RisingEdge(dut.clk)
    dut.Addr.value = addr(42)
    dut.MovIn.value = 1
    dut.BuffIn.value = 1
    dut.SetFlags.value = 1
    await RisingEdge(dut.clk)                           # write and read on the same edge
    dut.SetFlags.value = 0
    await ReadOnly()
    got = int(dut.Mov.value), int(dut.Buff.value)
    if LAT == 1 and WRITE_FIRST:
        assert got == (1, 1), "registered WRITE_FIRST read should return the NEW flags"
    elif LAT == 1:
        assert got == (0, 0), "registered read should return the OLD flags (read-first)"
    else:
        assert got == (1, 1), "combinational read should show the new flags after the edge"
    await Timer(1, unit="ns")
    assert await read_flags(dut, addr(42)) == (1, 1)


@cocotb.test()
async def ft09_write_first(dut):
    """FT-09"""
    await start(dut)
    await set_flags(dut, addr(77), 0, 0)    # the table keeps old tests' flags (reset does not clear it)
    await set_flags(dut, addr(78), 0, 0)
    await FallingEdge(dut.clk)
    dut.ProgramAddress.value = addr(77)
    # 1. write to ANOTHER block: never forwarded
    dut.Addr.value = addr(78)
    dut.MovIn.value = 1
    dut.BuffIn.value = 1
    dut.SetFlags.value = 1
    await ReadOnly()
    if LAT == 0:
        assert (int(dut.Mov.value), int(dut.Buff.value)) == (0, 0), "a write to block 78 changed block 77's read"
    await RisingEdge(dut.clk)
    # 2. write Buff = 1 to the block being read, in the same cycle
    dut.Addr.value = addr(77)
    dut.MovIn.value = 0
    dut.BuffIn.value = 1
    await ReadOnly()
    got_before = int(dut.Mov.value), int(dut.Buff.value)
    await RisingEdge(dut.clk)
    dut.SetFlags.value = 0
    await ReadOnly()
    got_after = int(dut.Mov.value), int(dut.Buff.value)
    if LAT == 0:
        want = (0, 1) if WRITE_FIRST else (0, 0)
        assert got_before == want, f"same-cycle read gave {got_before}, expected {want} (WRITE_FIRST={WRITE_FIRST})"
        assert got_after == (0, 1)
    else:
        want = (0, 1) if WRITE_FIRST else (0, 0)
        assert got_after == want, f"registered read after the edge gave {got_after}, expected {want} (WRITE_FIRST={WRITE_FIRST})"
    await Timer(1, unit="ns")
    assert await read_flags(dut, addr(77)) == (0, 1)
    assert await read_flags(dut, addr(78)) == (1, 1)
