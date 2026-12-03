"""cocotb integration tests for top_level/request_path.vhd
(Flag Table + Beneš "Old" + Beneš "New" + Old/New Mux, wired as on the Nov 25 diagram).

The test plays the Churn Engine and KeyStorage: it sets the keys and writes
the Flag Table, then checks every PhysAddress against the golden model
(testbenches/cocotb/golden_model.py): physical = permute_address(logical, NEW key if the
block's Mov flag says moved, else OLD key).

RP-01  Before any churn (both keys 0): physical address == logical address
RP-02  After a churn has finished (all blocks moved), every address uses the NEW key
RP-03  MID-CHURN: the test runs the churn reference model (testbenches/cocotb/churn_model.py,
       cycle following) and copies its Mov/Buff flags into the hardware at
       5 points during the churn. Every sampled address must come out exactly
       where the model says that block's data is, and Buff must match.
RP-04  At those points, blocks NOT in a buffer never share a physical block.
       (A block that IS in a buffer does collide with the block that took its
       slot -- that's expected, and it's why Buff has to reach the Arbiter.)
RP-05  Base, Block and Byte bits pass through untouched; only Index bits 20..5 change
RP-06  Pipelined like a real CPU: a new address goes on the bus right after every
       edge; PhysAddress for the previous one must stay right for the whole cycle
       (catches a Flag Table that is out of step with the Beneš outputs)
RP-07  Epoch flip at the start of the next churn: every block goes back to the OLD key
RP-08  Blocks of the same line move independently (one flag pair per block):
       block 3 of a line moved, blocks 2 and 4 not -> only block 3 uses the NEW key

Address contract (team decision, Dec 2): Base [31:21] | Index [20:5] | Block [4:2] | Byte [1:0].
The Beneš permutes the 16-bit line Index; the Flag Table keeps one Mov/Buff pair per
32-bit block (Index & Block, 524,288 entries), so marking a whole line = 8 writes.
"""

import random

import cocotb
import golden_model as gm
from churn_model import ChurnModel
from cocotb.clock import Clock
from cocotb.triggers import FallingEdge, ReadOnly, RisingEdge, Timer

BLOCKS = 1 << 16                 # lines (the 16-bit Index the Beneš permutes)
PER_LINE = gm.BLOCKS_PER_LINE    # 8 blocks per line, one flag pair each
EPOCH = [0]                      # Epoch value the table is in; tests share one simulation


def addr(line, blk=0, byte=0, base=0):
    return gm.make_address(line, blk, byte, base)


def block_of(a):
    """Line Index of a byte address (bits 20..5)."""
    return gm.block_of(a)


async def start(dut, old_key=0, new_key=0):
    cocotb.start_soon(Clock(dut.clk, 10, unit="ns").start())
    dut.Greset.value = 1
    dut.ProgramAddress.value = 0
    dut.OldKey.value = old_key
    dut.NewKey.value = new_key
    dut.FlagAddr.value = 0
    dut.SetFlags.value = 0
    dut.MovIn.value = 0
    dut.BuffIn.value = 0
    dut.Epoch.value = EPOCH[0]
    await RisingEdge(dut.clk)
    await RisingEdge(dut.clk)
    dut.Greset.value = 0
    await RisingEdge(dut.clk)


async def mark(dut, lines, mov=1, buff=0):
    """Churn Engine role: write Mov (and Buff) for every block of each line."""
    dut.MovIn.value = mov
    dut.BuffIn.value = buff
    dut.SetFlags.value = 1
    for L in lines:
        for b in range(PER_LINE):
            dut.FlagAddr.value = addr(L, b)
            await RisingEdge(dut.clk)
    dut.SetFlags.value = 0


async def translate(dut, logical):
    dut.ProgramAddress.value = logical
    await RisingEdge(dut.clk)
    await ReadOnly()
    phys = dut.PhysAddress.value.to_unsigned()
    await Timer(1, unit="ns")
    return phys


async def clear_flags(dut, blocks):
    await mark(dut, blocks, mov=0)


@cocotb.test()
async def test_before_any_churn(dut):
    """RP-01"""
    await start(dut, 0, 0)
    rng = random.Random(1)
    for _ in range(200):
        a = rng.getrandbits(32)
        assert await translate(dut, a) == a


@cocotb.test()
async def test_after_full_churn(dut):
    """RP-02 (every block marked moved -> new key everywhere)"""
    rng = random.Random(2)
    old_k, new_k = rng.getrandbits(56) | 1, rng.getrandbits(56) | 1
    await start(dut, old_k, new_k)
    await mark(dut, range(BLOCKS))
    for _ in range(300):
        a = rng.getrandbits(32)
        assert await translate(dut, a) == gm.permute_address(a, new_k), f"addr {a:#010x}"
    # Every stored flag is now the same, so one Epoch flip makes the whole table read
    # "not moved" (Michael's trick) instead of 524,288 clearing writes.
    EPOCH[0] ^= 1
    dut.Epoch.value = EPOCH[0]
    await RisingEdge(dut.clk)
    for _ in range(100):
        a = rng.getrandbits(32)
        assert await translate(dut, a) == gm.permute_address(a, old_k), "table should read clean after Epoch"


@cocotb.test()
async def test_mid_churn(dut):
    """RP-03, RP-04"""
    rng = random.Random(3)
    old_k, new_k = rng.getrandbits(56) | 1, rng.getrandbits(56) | 1
    await start(dut, old_k, new_k)                      # RP-02 left the table reading clean
    model = ChurnModel(16, old_k, new_k)
    hw_flags = {}                                        # block -> (mov, buff) written so far
    checkpoints = {500, 5_000, 40_000, 90_000, 150_000}
    checked = 0
    for step_no, _ in enumerate(model.steps(), start=1):
        if step_no not in checkpoints:
            continue
        # Churn Engine role: copy the model's changed flags into the Flag Table
        dut.SetFlags.value = 1
        for L in range(BLOCKS):
            f = (model.mov[L], model.buff[L])
            if hw_flags.get(L, (0, 0)) != f:
                dut.MovIn.value, dut.BuffIn.value = f
                for b in range(PER_LINE):               # the model moves whole lines
                    dut.FlagAddr.value = addr(L, b)
                    await RisingEdge(dut.clk)
                hw_flags[L] = f
        dut.SetFlags.value = 0
        # Check a sample: buffered blocks + random others
        sample = [L for L in range(BLOCKS) if model.buff[L]] + rng.sample(range(BLOCKS), 400)
        seen = {}
        for L in sample:
            a = addr(L, rng.randrange(PER_LINE), rng.randrange(4), rng.randrange(2048))
            dut.ProgramAddress.value = a
            await RisingEdge(dut.clk)
            await ReadOnly()
            phys, buff = dut.PhysAddress.value.to_unsigned(), int(dut.Buff.value)
            await Timer(1, unit="ns")
            assert block_of(phys) == model.location(L), \
                f"step {step_no}: block {L} sent to {block_of(phys)}, model says {model.location(L)}"
            assert buff == model.buff[L], f"step {step_no}: Buff wrong for block {L}"
            if not buff:
                assert block_of(phys) not in seen or seen[block_of(phys)] == L, \
                    f"step {step_no}: blocks {seen.get(block_of(phys))} and {L} share a physical block"
                seen[block_of(phys)] = L
            checked += 1
    dut._log.info("RP-03/04: %d translations checked at %d points in a real churn", checked,
                  len(checkpoints))
    # no clean-up needed: RP-05..RP-08 write every flag they rely on


@cocotb.test()
async def test_base_offset_pass_through(dut):
    """RP-05"""
    rng = random.Random(5)
    k = rng.getrandbits(56) | 1
    await start(dut, k, k)
    for _ in range(200):
        a = rng.getrandbits(32)
        phys = await translate(dut, a)
        assert phys & gm.PASS_MASK == a & gm.PASS_MASK, "base/block/byte bits changed"


@cocotb.test()
async def test_latency_one_per_cycle(dut):
    """RP-06: a new address every cycle, each result in that SAME cycle.

    This used to expect the answer 1 cycle later, which was true of the
    registered placeholder Beneš. permutation_network.vhd is combinational and
    the flag table now matches it, so the whole path has no latency: whatever
    sits on ProgramAddress is reflected in PhysAddress within the same cycle.
    The throughput being checked is unchanged -- one request per cycle.
    """
    rng = random.Random(6)
    old_k, new_k = rng.getrandbits(56) | 1, rng.getrandbits(56) | 1
    await start(dut, old_k, new_k)
    blocks = rng.sample(range(BLOCKS), 40)
    moved = set(blocks[::2])
    await mark(dut, [b for b in blocks if b not in moved], mov=0)
    await mark(dut, moved)
    addrs = [addr(b, rng.randrange(PER_LINE), rng.randrange(4)) for b in blocks]
    for i, a in enumerate(addrs):
        await RisingEdge(dut.clk)
        dut.ProgramAddress.value = a                    # this cycle's request
        await FallingEdge(dut.clk)                      # check mid-cycle, not just at the edge
        await ReadOnly()
        key = new_k if blocks[i] in moved else old_k
        assert dut.PhysAddress.value.to_unsigned() == gm.permute_address(a, key), \
            f"cycle {i}: wrong physical address mid-cycle"
    await Timer(1, unit="ns")                           # leave ReadOnly before driving again
    await clear_flags(dut, moved)


@cocotb.test()
async def test_epoch_flip_next_churn(dut):
    """RP-07: churn #1 finished (all moved), keys shift, Epoch flips -> everything uses OLD again."""
    rng = random.Random(7)
    k1, k2, k3 = (rng.getrandbits(56) | 1 for _ in range(3))
    await start(dut, k1, k2)
    await mark(dut, range(BLOCKS))                      # churn #1 done: all on k2
    dut.OldKey.value = k2                               # KeyStorage shift for churn #2
    dut.NewKey.value = k3
    EPOCH[0] ^= 1
    dut.Epoch.value = EPOCH[0]                          # flags now mean "moved in churn #2"
    await RisingEdge(dut.clk)
    for _ in range(200):
        a = rng.getrandbits(32)
        assert await translate(dut, a) == gm.permute_address(a, k2), "should use OLD (k2)"


@cocotb.test()
async def test_blocks_of_a_line_are_independent(dut):
    """RP-08: one flag pair per block -- mid-move, part of a line is new and part is old."""
    rng = random.Random(8)
    old_k, new_k = rng.getrandbits(56) | 1, rng.getrandbits(56) | 1
    await start(dut, old_k, new_k)
    for L in rng.sample(range(BLOCKS), 20):
        await mark(dut, [L], mov=0)                     # whole line: not moved
        moved_blk = rng.randrange(PER_LINE)
        dut.FlagAddr.value = addr(L, moved_blk)          # then only one of its blocks moves
        dut.MovIn.value, dut.BuffIn.value = 1, 0
        dut.SetFlags.value = 1
        await RisingEdge(dut.clk)
        dut.SetFlags.value = 0
        for b in range(PER_LINE):
            a = addr(L, b, rng.randrange(4))
            key = new_k if b == moved_blk else old_k
            assert await translate(dut, a) == gm.permute_address(a, key), \
                f"line {L} block {b}: wrong key (moved block is {moved_blk})"
