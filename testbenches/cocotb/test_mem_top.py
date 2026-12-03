"""cocotb tests for top_level/amtd_mem_top.vhd -- the front end with RAM behind it.

WHAT THIS ADDS
--------------
Every other test here stops at the physical address. This one stores and
retrieves real data, which lets it check the claim the whole project rests on:

    a program keeps using one logical address, the hardware quietly moves the
    data somewhere else, and the program never notices.

HOW A CHURN IS PERFORMED
------------------------
The Churn Engine is not in the build, so the test plays it, exactly as it would
behave: for each block, read the word from its OLD physical address, write it
to its NEW physical address, then set that block's Mov flag so the request path
starts translating with the new key. The churn side of amtd_mem_top takes
PHYSICAL addresses and bypasses translation, because relocating a block is work
done below the mapping.

Order matters. Setting the flag before copying the data would send the program
to an address the data has not reached yet. MT-05 is that mistake, on purpose.

ADDRESSES
---------
  31:21 base | 20:5 block index (permuted) | 4:2 word | 1:0 byte
A block is 8 words of 32 bits. The RAM sees addr(20 downto 2), 19 bits.

  MT-01  write then read back, before any churn
  MT-02  THE DEMO: a word survives a churn at the same logical address
  MT-03  a block that was not churned still resolves under the OLD key
  MT-04  several blocks churned in one pass, every word still readable
  MT-05  NEGATIVE CONTROL: set the flag but skip the copy, and the program
         must NOT find its data. If this passes quietly, MT-02 proves nothing.
"""

import random

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import ReadOnly, RisingEdge, Timer

import golden_model as gm

WORDS_PER_BLOCK = 8


def addr(block: int, word: int = 0, base: int = 0) -> int:
    """Build a 32-bit logical byte address."""
    return (base << 21) | (block << 5) | (word << 2)


def phys_word(physical_addr: int) -> int:
    """The 19-bit RAM word address the top level slices out."""
    return (physical_addr >> 2) & 0x7FFFF


async def start(dut):
    cocotb.start_soon(Clock(dut.clk, 10, unit="ns").start())
    dut.Greset.value = 1
    dut.StartChurn.value = 0
    dut.ProgramAddress.value = 0
    dut.CpuWData.value = 0
    dut.CpuWrite.value = 0
    dut.CpuRead.value = 0
    dut.ChurnAddr.value = 0
    dut.ChurnWData.value = 0
    dut.ChurnWrite.value = 0
    dut.ChurnRead.value = 0
    dut.FlagAddr.value = 0
    dut.SetFlags.value = 0
    dut.MovIn.value = 0
    dut.BuffIn.value = 0
    dut.Epoch.value = 0
    for _ in range(3):
        await RisingEdge(dut.clk)
    dut.Greset.value = 0
    await RisingEdge(dut.clk)


# ---------------------------------------------------------------- CPU access

async def cpu_write(dut, logical: int, data: int):
    dut.ProgramAddress.value = logical
    dut.CpuWData.value = data
    dut.CpuWrite.value = 1
    await RisingEdge(dut.clk)
    dut.CpuWrite.value = 0


async def cpu_read(dut, logical: int) -> int:
    dut.ProgramAddress.value = logical
    dut.CpuRead.value = 1
    await RisingEdge(dut.clk)
    dut.CpuRead.value = 0
    await ReadOnly()
    assert int(dut.CpuRValid.value) == 1, "CpuRValid did not come up after a read"
    data = dut.CpuRData.value.to_unsigned()
    await Timer(1, unit="ns")
    return data


async def physical_of(dut, logical: int) -> int:
    """Ask the hardware where a logical address currently resolves to."""
    dut.ProgramAddress.value = logical
    await Timer(1, unit="ns")              # the request path is combinational
    await ReadOnly()
    phys = dut.PhysAddress.value.to_unsigned()
    await Timer(1, unit="ns")
    return phys


# -------------------------------------------------------------- churn access

async def churn_read(dut, physical: int) -> int:
    dut.ChurnAddr.value = physical
    dut.ChurnRead.value = 1
    await RisingEdge(dut.clk)
    dut.ChurnRead.value = 0
    await ReadOnly()
    assert int(dut.ChurnRValid.value) == 1, "ChurnRValid did not come up after a read"
    data = dut.ChurnRData.value.to_unsigned()
    await Timer(1, unit="ns")
    return data


async def churn_write(dut, physical: int, data: int):
    dut.ChurnAddr.value = physical
    dut.ChurnWData.value = data
    dut.ChurnWrite.value = 1
    await RisingEdge(dut.clk)
    dut.ChurnWrite.value = 0


async def mark_moved(dut, block: int, mov: int = 1):
    # The Flag Table keeps one Mov/Buff pair per 32-bit word (19-bit index, Dec 2),
    # because Ben's churn engine moves a line one word at a time. So marking a whole
    # 32-byte block moved is 8 writes, one per word. (Brenden, Dec 3 integration.)
    for w in range(WORDS_PER_BLOCK):
        dut.FlagAddr.value = addr(block, w)
        dut.MovIn.value = mov
        dut.BuffIn.value = 0
        dut.SetFlags.value = 1
        await RisingEdge(dut.clk)
    dut.SetFlags.value = 0


async def new_key(dut):
    """Pulse StartChurn and wait for KeyStorage to shift."""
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


async def relocate(dut, block: int, old_key: int, new_k: int, copy: bool = True):
    """Do what the Churn Engine would do for one block: move it, then flag it."""
    old_blk = gm.permute(block, old_key)
    new_blk = gm.permute(block, new_k)
    if copy:
        for w in range(WORDS_PER_BLOCK):
            data = await churn_read(dut, (old_blk << 5) | (w << 2))
            await churn_write(dut, (new_blk << 5) | (w << 2), data)
    await mark_moved(dut, block)
    return old_blk, new_blk


# -------------------------------------------------------------------- tests

@cocotb.test()
async def test_write_then_read(dut):
    """MT-01: the memory path works end to end, before any churn."""
    await start(dut)
    rng = random.Random(1)
    written = {}
    for _ in range(20):
        block, word = rng.getrandbits(16), rng.randrange(WORDS_PER_BLOCK)
        value = rng.getrandbits(32)
        written[(block, word)] = value
        await cpu_write(dut, addr(block, word), value)
    for (block, word), value in written.items():
        got = await cpu_read(dut, addr(block, word))
        assert got == value, (
            f"block 0x{block:04X} word {word}: read 0x{got:08X}, wrote 0x{value:08X}")
    dut._log.info("MT-01 ok: %d words written and read back", len(written))


@cocotb.test()
async def test_data_survives_a_churn(dut):
    """MT-02: the same logical address, a different physical one, the same data."""
    await start(dut)
    block, value = 0x1234, 0xDEADBEEF
    logical = addr(block, word=0)

    await cpu_write(dut, logical, value)
    before = await physical_of(dut, logical)

    await ReadOnly()
    old_key = dut.TB_NewKey.value.to_unsigned()      # the key in use right now
    await Timer(1, unit="ns")

    key = await new_key(dut)
    await relocate(dut, block, old_key, key)

    after = await physical_of(dut, logical)
    got = await cpu_read(dut, logical)

    dut._log.info("MT-02: logical 0x%08X was at physical block 0x%04X, now 0x%04X",
                  logical, (before >> 5) & 0xFFFF, (after >> 5) & 0xFFFF)
    assert after != before, "the churn did not move the block at all"
    assert got == value, f"read 0x{got:08X} after the churn, wrote 0x{value:08X}"
    dut._log.info("MT-02 ok: data followed the block, 0x%08X intact", got)


@cocotb.test()
async def test_unchurned_block_keeps_old_key(dut):
    """MT-03: a block nobody moved still resolves and reads correctly."""
    await start(dut)
    moved, untouched = 0x1234, 0x1235
    await cpu_write(dut, addr(moved), 0xAAAA0001)
    await cpu_write(dut, addr(untouched), 0xBBBB0002)

    await ReadOnly()
    old_key = dut.TB_NewKey.value.to_unsigned()
    await Timer(1, unit="ns")

    before = await physical_of(dut, addr(untouched))
    key = await new_key(dut)
    await relocate(dut, moved, old_key, key)          # only the one block

    after = await physical_of(dut, addr(untouched))
    assert after == before, "an unchurned block moved"
    assert await cpu_read(dut, addr(untouched)) == 0xBBBB0002
    assert await cpu_read(dut, addr(moved)) == 0xAAAA0001
    dut._log.info("MT-03 ok: mid-churn, moved and unmoved blocks both read correctly")


@cocotb.test()
async def test_many_blocks_through_a_churn(dut):
    """MT-04: a churn over several blocks, every word still readable afterwards."""
    await start(dut)
    rng = random.Random(4)
    blocks = rng.sample(range(1 << 16), 12)
    data = {(b, w): rng.getrandbits(32) for b in blocks for w in range(WORDS_PER_BLOCK)}
    for (b, w), v in data.items():
        await cpu_write(dut, addr(b, w), v)

    await ReadOnly()
    old_key = dut.TB_NewKey.value.to_unsigned()
    await Timer(1, unit="ns")

    key = await new_key(dut)
    for b in blocks:
        await relocate(dut, b, old_key, key)

    for (b, w), v in data.items():
        got = await cpu_read(dut, addr(b, w))
        assert got == v, f"block 0x{b:04X} word {w}: read 0x{got:08X}, wrote 0x{v:08X}"
    dut._log.info("MT-04 ok: %d blocks x %d words survived a churn",
                  len(blocks), WORDS_PER_BLOCK)


@cocotb.test()
async def test_flag_without_copy_loses_data(dut):
    """MT-05 negative control: flag the block but never move its data.

    The program is then sent to the new physical address, where nothing was
    written. If this still returned the original value, MT-02 would not be
    proving that the copy is what preserves the data -- it would mean the
    address never really changed.
    """
    await start(dut)
    block, value = 0x0ABC, 0xFEEDFACE
    logical = addr(block, word=0)
    await cpu_write(dut, logical, value)

    await ReadOnly()
    old_key = dut.TB_NewKey.value.to_unsigned()
    await Timer(1, unit="ns")

    key = await new_key(dut)
    await relocate(dut, block, old_key, key, copy=False)   # flag only, no copy

    got = await cpu_read(dut, logical)
    dut._log.info("MT-05: without the copy the program read 0x%08X instead of 0x%08X",
                  got, value)
    assert got != value, (
        "the program still found its data after the flag was set without moving "
        "it -- either the address did not change or the copy is not what matters")
    dut._log.info("MT-05 ok: the copy is what preserves the data")
