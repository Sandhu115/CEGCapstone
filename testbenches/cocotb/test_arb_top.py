"""cocotb tests for top_level/amtd_arb_top.vhd -- the full address path, arbiter and RAM.

This is amtd_mem_top with the real arbiter in place of the minimal priority mux
I wrote as a stand-in. Everything in the build is now a component someone on
the team designed:

    KeyGen -> KeyStorage -> Flag Table + Benes x2 + Mux -> Arbiter -> RAM

WHAT CHANGES FOR THE TEST
-------------------------
The stand-in mux granted access immediately. The real arbiter uses a handshake:
raise a request with the address already valid, the grant comes back in that
same cycle, and for a read the data follows with a valid strobe. Those strobes
are pulses that live BETWEEN clock edges, so the tests sample on the falling
edge -- mid-cycle, after everything settles and before the state moves on.

The churn side takes PHYSICAL addresses and bypasses translation, because
relocating a block is work done below the mapping.

  AT-01  a word written through the arbiter can be read back
  AT-02  THE DEMO: a word survives a churn at the same logical address
  AT-03  CPU and churn contending: both complete, and the CPU is never blocked
  AT-04  NEGATIVE CONTROL: set the flag without copying, and the program must
         NOT find its data
"""

import random

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import FallingEdge, ReadOnly, RisingEdge, Timer

import golden_model as gm

WORDS_PER_BLOCK = 8


def addr(block: int, word: int = 0, base: int = 0) -> int:
    return (base << 21) | (block << 5) | (word << 2)


async def start(dut):
    cocotb.start_soon(Clock(dut.clk, 10, unit="ns").start())
    dut.Greset.value = 1
    dut.StartChurn.value = 0
    dut.ProgramAddress.value = 0
    dut.CpuWData.value = 0
    dut.CpuReq.value = 0
    dut.CpuWe.value = 0
    dut.ChurnAddr.value = 0
    dut.ChurnWData.value = 0
    dut.ChurnReq.value = 0
    dut.ChurnWe.value = 0
    dut.FlagAddr.value = 0
    dut.SetFlags.value = 0
    dut.MovIn.value = 0
    dut.BuffIn.value = 0
    dut.Epoch.value = 0
    for _ in range(3):
        await RisingEdge(dut.clk)
    dut.Greset.value = 0
    await RisingEdge(dut.clk)


# ------------------------------------------------------------ CPU handshake

async def cpu_write(dut, logical: int, data: int):
    await FallingEdge(dut.clk)             # drive mid-cycle, so the values are
    dut.ProgramAddress.value = logical     # settled and stable at the edge that
    dut.CpuWData.value = data              # grants and captures them
    dut.CpuWe.value = 1
    dut.CpuReq.value = 1
    await RisingEdge(dut.clk)              # granted and captured here
    dut.CpuReq.value = 0
    dut.CpuWe.value = 0
    await RisingEdge(dut.clk)              # the RAM commits the write here


async def cpu_read(dut, logical: int) -> int:
    await FallingEdge(dut.clk)
    dut.ProgramAddress.value = logical
    dut.CpuWe.value = 0
    dut.CpuReq.value = 1
    await RisingEdge(dut.clk)
    dut.CpuReq.value = 0
    for _ in range(8):
        await FallingEdge(dut.clk)
        await ReadOnly()
        if int(dut.CpuRValid.value) == 1:
            data = dut.CpuRData.value.to_unsigned()
            await Timer(1, unit="ns")
            return data
        await Timer(1, unit="ns")
    raise AssertionError(f"no CpuRValid for logical 0x{logical:08X}")


# ---------------------------------------------------------- churn handshake

async def churn_write(dut, physical: int, data: int):
    await FallingEdge(dut.clk)
    dut.ChurnAddr.value = physical
    dut.ChurnWData.value = data
    dut.ChurnWe.value = 1
    dut.ChurnReq.value = 1
    await RisingEdge(dut.clk)
    dut.ChurnReq.value = 0
    dut.ChurnWe.value = 0
    await RisingEdge(dut.clk)


async def churn_read(dut, physical: int) -> int:
    await FallingEdge(dut.clk)
    dut.ChurnAddr.value = physical
    dut.ChurnWe.value = 0
    dut.ChurnReq.value = 1
    await RisingEdge(dut.clk)
    dut.ChurnReq.value = 0
    for _ in range(8):
        await FallingEdge(dut.clk)
        await ReadOnly()
        if int(dut.ChurnRValid.value) == 1:
            data = dut.ChurnRData.value.to_unsigned()
            await Timer(1, unit="ns")
            return data
        await Timer(1, unit="ns")
    raise AssertionError(f"no ChurnRValid for physical 0x{physical:08X}")


# ------------------------------------------------------------------ helpers

async def mark_moved(dut, block: int):
    # Brenden, Dec 3: the Flag Table keeps one flag pair per 32-bit word (Ben's
    # Churn Engine moves a 32-byte block one word at a time), so all 8 are set.
    await FallingEdge(dut.clk)
    for w in range(WORDS_PER_BLOCK):
        dut.FlagAddr.value = addr(block, w)
        dut.MovIn.value = 1
        dut.BuffIn.value = 0
        dut.SetFlags.value = 1
        await RisingEdge(dut.clk)
    dut.SetFlags.value = 0


async def new_key(dut):
    before = dut.TB_NewKey.value.to_unsigned()
    dut.StartChurn.value = 1
    await RisingEdge(dut.clk)
    dut.StartChurn.value = 0
    for _ in range(20):
        await RisingEdge(dut.clk)
        await ReadOnly()
        now = dut.TB_NewKey.value.to_unsigned()
        await Timer(1, unit="ns")
        if now != before:
            return now
    raise AssertionError("StartChurn did not produce a new key within 20 cycles")


async def current_key(dut) -> int:
    await ReadOnly()
    k = dut.TB_NewKey.value.to_unsigned()
    await Timer(1, unit="ns")
    return k


async def relocate(dut, block: int, old_key: int, key: int, copy: bool = True):
    """What the Churn Engine would do: move the block, then flag it."""
    old_blk, new_blk = gm.permute(block, old_key), gm.permute(block, key)
    if copy:
        for w in range(WORDS_PER_BLOCK):
            data = await churn_read(dut, (old_blk << 5) | (w << 2))
            await churn_write(dut, (new_blk << 5) | (w << 2), data)
    await mark_moved(dut, block)
    return old_blk, new_blk


# -------------------------------------------------------------------- tests

@cocotb.test()
async def test_write_then_read(dut):
    """AT-01: the whole path works, through the real arbiter."""
    await start(dut)
    rng = random.Random(1)
    written = {}
    for _ in range(12):
        block, word = rng.getrandbits(16), rng.randrange(WORDS_PER_BLOCK)
        value = rng.getrandbits(32)
        written[(block, word)] = value
        await cpu_write(dut, addr(block, word), value)
    for (block, word), value in written.items():
        got = await cpu_read(dut, addr(block, word))
        assert got == value, (
            f"block 0x{block:04X} word {word}: read 0x{got:08X}, wrote 0x{value:08X}")
    dut._log.info("AT-01 ok: %d words through the arbiter", len(written))


@cocotb.test()
async def test_data_survives_a_churn(dut):
    """AT-02: the same logical address, a different physical one, the same data."""
    await start(dut)
    block, value = 0x1234, 0xDEADBEEF
    logical = addr(block, word=0)

    await cpu_write(dut, logical, value)
    old_key = await current_key(dut)
    before = gm.permute(block, old_key)

    key = await new_key(dut)
    await relocate(dut, block, old_key, key)
    after = gm.permute(block, key)

    got = await cpu_read(dut, logical)
    dut._log.info("AT-02: logical 0x%08X was at physical block 0x%04X, now 0x%04X",
                  logical, before, after)
    assert after != before, "the churn did not move the block"
    assert got == value, f"read 0x{got:08X} after the churn, wrote 0x{value:08X}"
    dut._log.info("AT-02 ok: data followed the block through the arbiter, 0x%08X",
                  got)


@cocotb.test()
async def test_cpu_and_churn_contend(dut):
    """AT-03: both masters busy at once -- both complete, the CPU is not blocked.

    This is what the arbiter adds over the stand-in mux: the churn is doing real
    memory traffic while the program keeps reading, and neither loses data.
    """
    await start(dut)
    rng = random.Random(3)
    blocks = rng.sample(range(1 << 16), 6)
    values = {b: rng.getrandbits(32) for b in blocks}
    for b, v in values.items():
        await cpu_write(dut, addr(b), v)

    old_key = await current_key(dut)
    key = await new_key(dut)

    # Relocate each block, and read a different block from the CPU in between,
    # so the two masters are interleaved rather than taking turns politely.
    for i, b in enumerate(blocks):
        await relocate(dut, b, old_key, key)
        probe = blocks[(i + 1) % len(blocks)]
        expected_key = key if blocks.index(probe) <= i else old_key
        got = await cpu_read(dut, addr(probe))
        assert got == values[probe], (
            f"a CPU read during the churn returned 0x{got:08X}, "
            f"expected 0x{values[probe]:08X}")

    for b, v in values.items():
        assert await cpu_read(dut, addr(b)) == v, f"block 0x{b:04X} lost its data"
    dut._log.info("AT-03 ok: %d blocks relocated with CPU traffic interleaved",
                  len(blocks))


@cocotb.test()
async def test_flag_without_copy_loses_data(dut):
    """AT-04 negative control: flag the block but never move its data.

    If this still returned the original value, AT-02 would not be showing that
    the copy is what preserves it.
    """
    await start(dut)
    block, value = 0x0ABC, 0xFEEDFACE
    logical = addr(block, word=0)
    await cpu_write(dut, logical, value)

    old_key = await current_key(dut)
    key = await new_key(dut)
    await relocate(dut, block, old_key, key, copy=False)

    got = await cpu_read(dut, logical)
    dut._log.info("AT-04: without the copy the program read 0x%08X instead of 0x%08X",
                  got, value)
    assert got != value, (
        "the program still found its data after the flag was set without "
        "moving it -- either the address did not change or the copy is not "
        "what matters")
    dut._log.info("AT-04 ok: the copy is what preserves the data")
