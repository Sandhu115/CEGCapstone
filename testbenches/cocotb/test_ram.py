"""cocotb tests for components/memory/amtd_ram.vhd -- interface from the Nov 25 system diagram.

Every test drives the RAM and checks Dout / OutValid against a Python
dictionary that plays "what the memory should hold" (the scoreboard).

ID      What it checks
RAM-01  After Greset, OutValid = 0 (also when the reset comes right after a read)
RAM-02  Write then read: same data, Dout + OutValid exactly 1 cycle after the read
RAM-03  OutValid is a 1-cycle pulse per read, and 0 on write cycles
RAM-04  WriteEnable = 0 -> nothing is written
RAM-05  Fill + read back every word, then 300 random reads/writes match the scoreboard
RAM-06  ReadEnable = 0 -> no read, OutValid stays 0, Dout holds the last value
RAM-07  Address bits above MEM_BITS are ignored (smaller RAM aliases)
RAM-08  Greset keeps the stored words, and writes during reset are ignored
RAM-09  Back-to-back reads: one word per cycle, OutValid stays high
"""

import os
import random

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import ReadOnly, RisingEdge, Timer

CLK_NS = 10


def geometry(dut):
    addr_bits = len(dut.Address)
    data_bits = len(dut.DataIn)
    mem_bits = int(os.environ.get("RAM_MEM_BITS", str(addr_bits)))
    return addr_bits, data_bits, mem_bits


async def start(dut):
    cocotb.start_soon(Clock(dut.clk, CLK_NS, unit="ns").start())
    dut.Greset.value = 1
    dut.WriteEnable.value = 0
    dut.ReadEnable.value = 1
    dut.Address.value = 0
    dut.DataIn.value = 0
    for _ in range(2):
        await RisingEdge(dut.clk)
    dut.Greset.value = 0
    dut.ReadEnable.value = 0          # tests turn reads on when they want them
    await RisingEdge(dut.clk)


async def write(dut, addr, data):
    dut.Address.value = addr
    dut.DataIn.value = data
    dut.WriteEnable.value = 1
    await RisingEdge(dut.clk)
    dut.WriteEnable.value = 0


async def read(dut, addr):
    """Read one word: returns (Dout, OutValid) as seen just after the edge."""
    dut.Address.value = addr
    dut.ReadEnable.value = 1
    await RisingEdge(dut.clk)
    await ReadOnly()
    data, valid = dut.Dout.value, dut.OutValid.value
    await Timer(1, unit="ns")         # leave ReadOnly before driving again
    dut.ReadEnable.value = 0
    return data.to_unsigned(), int(valid)


@cocotb.test()
async def test_reset_clears_outvalid(dut):
    """RAM-01: OutValid is 0 after Greset -- also when the reset comes right after a read.

    The first version only checked OutValid after power-up, where it is 0 anyway, so a RAM
    whose reset forgot OutValid still passed (found by testbenches/cocotb/run_planted_bugs.py, bug RAM-4, Dec 2).
    Now: read so OutValid = 1, then hold Greset (with ReadEnable still high) and OutValid must
    be 0 on every reset cycle.
    """
    await start(dut)
    await ReadOnly()
    assert int(dut.OutValid.value) == 0, "OutValid must be 0 after power-up reset"
    await Timer(1, unit="ns")
    await write(dut, 3, 0x1234)
    dut.Address.value = 3
    dut.ReadEnable.value = 1
    await RisingEdge(dut.clk)
    await ReadOnly()
    assert int(dut.OutValid.value) == 1, "setup: the read should have raised OutValid"
    await Timer(1, unit="ns")
    dut.Greset.value = 1                       # reset arrives while OutValid = 1 and a read is requested
    for n in range(3):
        await RisingEdge(dut.clk)
        await ReadOnly()
        assert int(dut.OutValid.value) == 0, f"OutValid must be 0 during Greset (reset cycle {n + 1})"
        await Timer(1, unit="ns")
    dut.Greset.value = 0
    dut.ReadEnable.value = 0


@cocotb.test()
async def test_write_then_read(dut):
    """RAM-02"""
    _, dbits, _ = geometry(dut)
    await start(dut)
    data = random.Random(2).getrandbits(dbits)
    await write(dut, 5, data)
    dut.Address.value = 5
    dut.ReadEnable.value = 1
    await ReadOnly()
    assert int(dut.OutValid.value) == 0, "OutValid high before the clock edge"
    await RisingEdge(dut.clk)
    await ReadOnly()
    assert int(dut.OutValid.value) == 1, "OutValid should be high 1 cycle after the read"
    assert dut.Dout.value.to_unsigned() == data, "read-back data does not match"


@cocotb.test()
async def test_outvalid_is_one_pulse(dut):
    """RAM-03"""
    await start(dut)
    await write(dut, 1, 0xABCD)
    await ReadOnly()
    assert int(dut.OutValid.value) == 0, "OutValid must be 0 after a write"
    await Timer(1, unit="ns")
    data, valid = await read(dut, 1)
    assert (data, valid) == (0xABCD, 1)
    await RisingEdge(dut.clk)        # first edge with ReadEnable = 0
    await ReadOnly()
    assert int(dut.OutValid.value) == 0, "OutValid should drop after one cycle"


@cocotb.test()
async def test_we_low_does_not_write(dut):
    """RAM-04"""
    await start(dut)
    await write(dut, 3, 0x1111)
    dut.Address.value = 3
    dut.DataIn.value = 0x2222
    dut.WriteEnable.value = 0
    await RisingEdge(dut.clk)
    assert (await read(dut, 3))[0] == 0x1111


@cocotb.test()
async def test_random_scoreboard(dut):
    """RAM-05: fill every word (or the first 4,096), then random traffic."""
    _, dbits, mbits = geometry(dut)
    await start(dut)
    rng = random.Random(4912)
    words = min(2 ** mbits, 4096)
    model = {}
    for a in range(words):
        model[a] = rng.getrandbits(dbits)
        await write(dut, a, model[a])
    for a in range(words):
        data, valid = await read(dut, a)
        assert valid == 1 and data == model[a], f"word {a}: wrong data after fill"
    for _ in range(300):
        a = rng.randrange(words)
        if rng.random() < 0.5:
            model[a] = rng.getrandbits(dbits)
            await write(dut, a, model[a])
        else:
            data, valid = await read(dut, a)
            assert valid == 1 and data == model[a], f"word {a}: wrong data"
    dut._log.info("RAM-05: %d words filled and checked, then 300 random accesses", words)


@cocotb.test()
async def test_read_enable_low(dut):
    """RAM-06"""
    await start(dut)
    await write(dut, 4, 0x4444)
    await write(dut, 6, 0x6666)
    assert (await read(dut, 4)) == (0x4444, 1)
    dut.Address.value = 6
    dut.ReadEnable.value = 0
    for _ in range(3):
        await RisingEdge(dut.clk)
        await ReadOnly()
        assert int(dut.OutValid.value) == 0, "no read requested, OutValid must stay 0"
        assert dut.Dout.value.to_unsigned() == 0x4444, "Dout should hold the last read"
        await Timer(1, unit="ns")


@cocotb.test()
async def test_upper_address_bits_ignored(dut):
    """RAM-07 (only meaningful when MEM_BITS < ADDR_BITS)"""
    abits, _, mbits = geometry(dut)
    await start(dut)
    await write(dut, 7, 0x7777)
    if mbits < abits:
        assert (await read(dut, 7 | (1 << mbits)))[0] == 0x7777
    else:
        assert (await read(dut, 7))[0] == 0x7777


@cocotb.test()
async def test_reset_keeps_contents(dut):
    """RAM-08"""
    await start(dut)
    await write(dut, 2, 0x2468)
    dut.Greset.value = 1
    dut.Address.value = 2
    dut.DataIn.value = 0xDEAD
    dut.WriteEnable.value = 1        # write attempted during reset: must be ignored
    await RisingEdge(dut.clk)
    dut.WriteEnable.value = 0
    await RisingEdge(dut.clk)
    dut.Greset.value = 0
    await RisingEdge(dut.clk)
    assert (await read(dut, 2)) == (0x2468, 1)


@cocotb.test()
async def test_back_to_back_reads(dut):
    """RAM-09"""
    await start(dut)
    values = {a: 0x1000 + a for a in range(8)}
    for a, v in values.items():
        await write(dut, a, v)
    dut.ReadEnable.value = 1
    for a in range(8):
        dut.Address.value = a
        await RisingEdge(dut.clk)
        await ReadOnly()
        assert int(dut.OutValid.value) == 1, f"cycle {a}: OutValid dropped"
        assert dut.Dout.value.to_unsigned() == values[a], f"cycle {a}: wrong word"
        await Timer(1, unit="ns")
    dut.ReadEnable.value = 0
