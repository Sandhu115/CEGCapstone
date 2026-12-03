"""cocotb tests for components/flag_table/churn_flag_bridge.vhd (Ben's Churn Engine -> Brenden's Flag Table, Dec 3).

Built with ROW_BITS = 4 (16 rows) so a whole "churn" of row progress fits in a few
hundred cycles; the address networks are the real ones (Ben's permutation_network,
16-bit window 20..5), checked against the golden model's inverse().
Engine addresses: row in bits 23..8, block in 2..0 (Ben's layout).
Flag Table addresses: the team's byte address, Index 20..5, Block 4..2.

BR-01  Buff event (engine READ physical block p): one Flag Table write, Buff = 1,
       Mov = 0, at the LOGICAL block Old^-1(p) (golden model), same cycle
BR-02  A second Buff event on a place already read writes nothing (it would undo
       the Mov = 1 of a block that has already been moved)
BR-03  Mov event (engine WROTE p): one write, Mov = 1, Buff = 0, at New^-1(p)
BR-04  ram_blk_is_erased: 400 random events against a Python model of the
       physical "read, new data not here yet" bits, including the same-cycle case
       (write-first) the engine relies on
BR-05  Row progress: rows done out of order do not move lowest_unchurned_row;
       when the lowest row is done the search moves one row per clock and
       StartChurnOut is held low until it stops on a row that is not done
BR-06  Every row done -> all_rows_churned = 1 (lowest_unchurned_row stays a real row)
BR-07  Epoch: flips only at the key shift AFTER a finished churn (not at the first
       key), once; a new StartChurnIn rising edge starts a new churn: rows not done
       again with no clearing pass
"""

import random

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import FallingEdge, ReadOnly, RisingEdge, Timer

from golden_model import inverse, make_address

ROWS = 16          # ROW_BITS = 4 in the runner
BLOCKS = 8         # BLK_IDX_W = 3
LAST = BLOCKS - 1


def eng_addr(row, blk):
    """Ben's engine layout: row 23..8, block 2..0."""
    return (row << 8) | blk


async def start(dut, old_key=0, new_key=0):
    cocotb.start_soon(Clock(dut.clk, 10, unit="ns").start())
    dut.rst_n.value = 0
    dut.OldKey.value = old_key
    dut.NewKey.value = new_key
    dut.KeyShift.value = 0
    dut.StartChurnIn.value = 0
    dut.flag_we.value = 0
    dut.flag_mov.value = 0
    dut.flag_buff.value = 0
    dut.flag_addr.value = 0
    dut.ram_address.value = 0
    await RisingEdge(dut.clk)
    await RisingEdge(dut.clk)
    dut.rst_n.value = 1
    await FallingEdge(dut.clk)


async def event(dut, row, blk, mov, ram_row=None, ram_blk=None):
    """Drive one engine flag event for a cycle (from a falling edge), return the
    Flag Table write the bridge makes in that cycle: (SetFlags, MovIn, BuffIn, FlagAddr)."""
    dut.flag_addr.value = eng_addr(row, blk)
    dut.flag_we.value = 1
    dut.flag_mov.value = 1 if mov else 0
    dut.flag_buff.value = 0 if mov else 1
    if ram_row is not None:
        dut.ram_address.value = eng_addr(ram_row, ram_blk)
    await ReadOnly()
    out = (int(dut.SetFlags.value), int(dut.MovIn.value), int(dut.BuffIn.value), int(dut.FlagAddr.value))
    await FallingEdge(dut.clk)
    dut.flag_we.value = 0
    dut.flag_mov.value = 0
    dut.flag_buff.value = 0
    return out


async def idle(dut, n=1):
    for _ in range(n):
        await FallingEdge(dut.clk)


async def settle_row_search(dut, limit=100):
    """Clocks until StartChurnOut follows StartChurnIn again; returns the cycles waited."""
    n = 0
    while True:
        await ReadOnly()
        if int(dut.StartChurnOut.value) == int(dut.StartChurnIn.value):
            break
        await FallingEdge(dut.clk)
        n += 1
        assert n < limit, "row search never finished"
    await FallingEdge(dut.clk)
    return n


@cocotb.test()
async def test_flag_events_and_erased(dut):
    """BR-01..BR-04 (blocks 0..6 only, so no row is finished here)"""
    rng = random.Random(4912)
    old_key, new_key = rng.getrandbits(56), rng.getrandbits(56)
    await start(dut, old_key, new_key)

    # BR-01: Buff at physical (5, 2) -> logical Old^-1(5), Buff = 1, Mov = 0
    se, mi, bi, fa = await event(dut, 5, 2, mov=False)
    want = make_address(inverse(5, old_key), 2)
    assert (se, mi, bi) == (1, 0, 1), f"BR-01: Buff event wrote SetFlags/MovIn/BuffIn = {(se, mi, bi)}"
    assert fa == want, f"BR-01: Flag Table address 0x{fa:08X}, golden model says 0x{want:08X}"
    dut._log.info("BR-01 pass: physical row 5 block 2 read -> logical row %d (0x%08X) Buff = 1",
                  inverse(5, old_key), fa)

    # BR-02: read the same place again (engine's future-row read of an erased block)
    se, _, _, _ = await event(dut, 5, 2, mov=False)
    assert se == 0, "BR-02: a second Buff on a place already read must not write the Flag Table"
    dut._log.info("BR-02 pass: second read of the same place writes nothing")

    # BR-03: Mov at physical (5, 2) -> logical New^-1(5), Mov = 1, Buff = 0
    se, mi, bi, fa = await event(dut, 5, 2, mov=True)
    want = make_address(inverse(5, new_key), 2)
    assert (se, mi, bi) == (1, 1, 0), f"BR-03: Mov event wrote SetFlags/MovIn/BuffIn = {(se, mi, bi)}"
    assert fa == want, f"BR-03: Flag Table address 0x{fa:08X}, golden model says 0x{want:08X}"
    dut._log.info("BR-03 pass: physical row 5 block 2 written -> logical row %d Mov = 1", inverse(5, new_key))

    # BR-04: random events against a model of the physical bits; erased is
    # registered, so it shows the bit at ram_address one clock after it was driven,
    # with that clock's own flag event already applied (write-first)
    phys = {}
    checks = same_cycle = 0
    for _ in range(400):
        row, blk = rng.randrange(ROWS), rng.randrange(LAST)          # never block 7
        mov = phys.get((row, blk), 0) == 1 and rng.random() < 0.5
        if rng.random() < 0.3:
            r_row, r_blk = row, blk
            same_cycle += 1
        else:
            r_row, r_blk = rng.randrange(ROWS), rng.randrange(LAST)
        se, mi, bi, fa = await event(dut, row, blk, mov, r_row, r_blk)
        if mov:
            assert (se, mi, bi) == (1, 1, 0)
            assert fa == make_address(inverse(row, new_key), blk)
            phys[(row, blk)] = 0
        else:
            first = phys.get((row, blk), 0) == 0
            assert se == (1 if first else 0), f"BR-04: Buff at ({row},{blk}) wrote {se}, place already read: {not first}"
            if first:
                assert fa == make_address(inverse(row, old_key), blk)
            phys[(row, blk)] = 1
        await ReadOnly()
        got = int(dut.ram_blk_is_erased.value)
        assert got == phys.get((r_row, r_blk), 0), \
            f"BR-04: ram_blk_is_erased for ({r_row},{r_blk}) = {got}, model {phys.get((r_row, r_blk), 0)}"
        checks += 1
        await FallingEdge(dut.clk)
    # leave every place written back (new data arrived), so later tests start clean
    for (row, blk), v in list(phys.items()):
        if v:
            await event(dut, row, blk, mov=True)
    dut._log.info("BR-04 pass: %d erased checks, %d of them on the place written in the same cycle", checks, same_cycle)


@cocotb.test()
async def test_rows_search_and_epoch(dut):
    """BR-05..BR-07"""
    await start(dut)
    dut.StartChurnIn.value = 1
    await ReadOnly()
    assert int(dut.StartChurnOut.value) == 1 and int(dut.lowest_unchurned_row.value) == 0
    await FallingEdge(dut.clk)

    # the very first key (no churn finished yet) must not flip Epoch
    dut.KeyShift.value = 1
    await FallingEdge(dut.clk)
    dut.KeyShift.value = 0
    await ReadOnly()
    assert int(dut.Epoch.value) == 0, "BR-07: Epoch flipped at the first key, before any churn finished"
    await FallingEdge(dut.clk)

    # BR-05: rows 2 and 1 done first, row 0 only partly: lowest stays 0
    await event(dut, 2, LAST, mov=True)
    await event(dut, 1, LAST, mov=True)
    await event(dut, 0, 3, mov=True)
    await ReadOnly()
    assert int(dut.lowest_unchurned_row.value) == 0 and int(dut.StartChurnOut.value) == 1, \
        "BR-05: lowest row moved before row 0 was done"
    assert int(dut.RowsDone.value) == 2
    await FallingEdge(dut.clk)
    await event(dut, 0, LAST, mov=True)        # row 0 done: lowest -> 1 at this edge
    await ReadOnly()
    assert int(dut.lowest_unchurned_row.value) == 1
    assert int(dut.StartChurnOut.value) == 0, "BR-05: engine not held while the search passes done rows"
    await FallingEdge(dut.clk)
    waited = await settle_row_search(dut)
    await ReadOnly()
    assert int(dut.lowest_unchurned_row.value) == 3, f"BR-05: search stopped at {int(dut.lowest_unchurned_row.value)}"
    await FallingEdge(dut.clk)
    dut.StartChurnIn.value = 0
    await ReadOnly()
    assert int(dut.StartChurnOut.value) == 0
    await FallingEdge(dut.clk)
    dut.StartChurnIn.value = 1
    dut._log.info("BR-05 pass: rows 2, 1 done early; row 0 done -> search 0 -> 3, engine held %d more cycle(s)", waited)

    # BR-06: every other row, in random order
    rest = list(range(3, ROWS))
    random.Random(7).shuffle(rest)
    for r in rest:
        await event(dut, r, LAST, mov=True)
    await settle_row_search(dut)
    await ReadOnly()
    assert int(dut.all_rows_churned.value) == 1, "BR-06: all rows done but all_rows_churned = 0"
    assert int(dut.RowsDone.value) == ROWS
    assert int(dut.lowest_unchurned_row.value) < ROWS
    assert int(dut.Epoch.value) == 0, "BR-07: Epoch must wait for the next key, not flip at the end of the churn"
    await FallingEdge(dut.clk)
    dut._log.info("BR-06 pass: all %d rows done -> all_rows_churned = 1", ROWS)

    # BR-07: the next churn's key flips Epoch, once
    for want in (1, 1):
        dut.KeyShift.value = 1
        await FallingEdge(dut.clk)
        dut.KeyShift.value = 0
        await ReadOnly()
        assert int(dut.Epoch.value) == want, f"BR-07: Epoch = {int(dut.Epoch.value)} after key shift, expected {want}"
        await FallingEdge(dut.clk)
    # a new StartChurnIn rising edge: every row "not done" again, no clearing pass
    dut.StartChurnIn.value = 0
    await FallingEdge(dut.clk)
    dut.StartChurnIn.value = 1
    await FallingEdge(dut.clk)
    await ReadOnly()
    assert int(dut.all_rows_churned.value) == 0 and int(dut.lowest_unchurned_row.value) == 0
    assert int(dut.RowsDone.value) == 0 and int(dut.StartChurnOut.value) == 1
    await FallingEdge(dut.clk)
    await event(dut, 0, LAST, mov=True)
    await ReadOnly()
    assert int(dut.lowest_unchurned_row.value) == 1 and int(dut.StartChurnOut.value) == 1, \
        "BR-07: row 1 still counted done from the last churn"
    await Timer(1, unit="ns")
    dut._log.info("BR-07 pass: Epoch 0 at the first key, 1 after the churn's next key (once); "
                  "new churn starts with every row not done")
