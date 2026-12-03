"""Short waveform for the presentation/demo: ONE block moves from the old key to the new key.

Address contract (Dec 2): Base [31:21] | Index [20:5] | Block [4:2] | Byte [1:0]. The program
reads block 0 of line 0x1234 (byte address 0x00024680); the churn moves that one block.

Runs on top_level/request_path.vhd (Flag Table + Beneš Old + Beneš New + Old/New Mux) for
about 20 clock cycles, so the whole thing fits on one GTKWave screen.

  cycles 1-6   program reads line 0x1234 (block 0), Mov is 0 -> PhysAddress = OLD key's answer
  cycle  7     the "churn" sets Mov = 1 for that block (SetFlags pulse)
  cycles 7-14  same address, Mov is now 1        -> PhysAddress = NEW key's answer
  cycles 15-19 program reads line 0x1235, not moved -> OLD key's answer again

It also prints the same story as a table, and saves it to results/demo_waveform.txt.
"""

import os

import cocotb
import golden_model as gm
from cocotb.clock import Clock
from cocotb.triggers import ReadOnly, RisingEdge, Timer

OLD_KEY = 0xA79E0D21F86B5F
NEW_KEY = 0x797B130E432C29
BLOCK_A, BLOCK_B = 0x1234, 0x1235


def addr(line):
    return gm.make_address(line)         # block 0, byte 0, base 0


def block_of(a):
    return gm.block_of(a)                # line Index, bits 20..5


@cocotb.test()
async def test_one_block_moves(dut):
    """Mov flips 0 -> 1: the same logical address goes from the OLD key's block to the NEW key's."""
    cocotb.start_soon(Clock(dut.clk, 10, unit="ns").start())
    dut.Greset.value = 1
    dut.ProgramAddress.value = 0
    dut.OldKey.value = OLD_KEY
    dut.NewKey.value = NEW_KEY
    dut.FlagAddr.value = 0
    dut.SetFlags.value = 0
    dut.MovIn.value = 0
    dut.BuffIn.value = 0
    dut.Epoch.value = 0
    await RisingEdge(dut.clk)
    await RisingEdge(dut.clk)
    dut.Greset.value = 0

    old_a, new_a = gm.permute(BLOCK_A, OLD_KEY), gm.permute(BLOCK_A, NEW_KEY)
    old_b = gm.permute(BLOCK_B, OLD_KEY)
    plan = ([(BLOCK_A, False)] * 6 + [(BLOCK_A, True)] + [(BLOCK_A, False)] * 7
            + [(BLOCK_B, False)] * 5)          # (block the program reads, churn sets its flag?)
    rows = []
    for cycle, (blk, set_flag) in enumerate(plan, start=1):
        dut.ProgramAddress.value = addr(blk)
        dut.SetFlags.value = int(set_flag)
        dut.FlagAddr.value = addr(BLOCK_A)
        dut.MovIn.value = 1
        await RisingEdge(dut.clk)
        await ReadOnly()
        phys, mov = block_of(dut.PhysAddress.value.to_unsigned()), int(dut.Mov.value)
        rows.append((cycle, blk, set_flag, mov, phys))
        await Timer(1, unit="ns")
    dut.SetFlags.value = 0

    lines = [f"Old key {OLD_KEY:014x}, new key {NEW_KEY:014x}",
             f"Line {BLOCK_A:#06x}: old key -> {old_a:#06x}, new key -> {new_a:#06x}; "
             f"line {BLOCK_B:#06x}: old key -> {old_b:#06x}",
             f"(byte address of line {BLOCK_A:#06x}, block 0: {addr(BLOCK_A):#010x}; "
             f"Index = bits 20..5, Block = 4..2)",
             "",
             "| Cycle | Program reads line | Churn sets Mov | Mov | Physical line | Key used |",
             "|---|---|---|---|---|---|"]
    for cycle, blk, set_flag, mov, phys in rows:
        key = "NEW" if phys == gm.permute(blk, NEW_KEY) else "OLD"
        lines.append(f"| {cycle} | {blk:#06x} | {'yes' if set_flag else ''} | {mov} | {phys:#06x} | {key} |")
    for line in lines:
        dut._log.info(line)
    out = os.environ.get("DEMO_RESULTS")
    if out:
        os.makedirs(os.path.dirname(out), exist_ok=True)
        with open(out, "w") as fh:
            fh.write("\n".join(lines) + "\n")

    by_cycle = {r[0]: r for r in rows}
    # The flag table is read combinationally now (REGISTERED_READ => false, to
    # match the real combinational Beneš), so a Mov written on cycle 7's edge is
    # visible on cycle 7 itself. It used to appear on cycle 8, one read register
    # later. Taking effect immediately is also the safer order: the churn engine
    # only sets Mov once the block's data has actually been copied, so a CPU read
    # in that same cycle should already be sent to the new location.
    for c in range(1, 7):          # before the flag write
        assert by_cycle[c][3] == 0 and by_cycle[c][4] == old_a, f"cycle {c}: should still use the OLD key"
    for c in range(7, 15):
        assert by_cycle[c][3] == 1 and by_cycle[c][4] == new_a, f"cycle {c}: should use the NEW key"
    for c in range(16, 20):
        assert by_cycle[c][3] == 0 and by_cycle[c][4] == old_b, f"cycle {c}: line 0x1235 isn't moved"
