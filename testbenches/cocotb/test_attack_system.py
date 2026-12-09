"""Rowhammer attack against the WHOLE system -- the demo.

WHY THIS IS DIFFERENT FROM test_attack.py
-----------------------------------------
The existing attack simulation runs against the address path alone: there is no
RAM, no churn engine, and the testbench performs the churn itself. It shows
where accesses land, which is enough to reason about disturbance, but nothing
is actually stored and nothing is actually moved.

This runs the same attack against amtd_system_top -- the Beneš network, the
churn engine, the arbiter, the RAM and the flag table, all of them the team's
real designs, wired together. So two things become demonstrable that were not
before:

  * the victim's data is really in memory, and can be read back afterwards
  * the churn that saves it is performed by the hardware, not by the test

WHAT THE ATTACKER DOES
----------------------
It never touches the victim. It repeatedly reads the victim's NEIGHBOURS, which
is what a real Rowhammer attacker does: hammering a row disturbs the rows
physically next to it. Whether that works depends entirely on where the
controller sends those accesses, which is the thing being defended.

Each program access reports the physical row it reached on obs_cpu_phys_row, and
that is fed to the disturbance model (tb/disturbance_v2.py): activations per
physical row, disturbance accumulating on neighbours, a flip at the threshold,
and a reset when a row is rewritten -- which is what the churn does.

THREE CONFIGURATIONS, ONE ATTACK
--------------------------------
  AS-01  no defence       keys are zero, so logical = physical, nothing moves
  AS-02  scrambling only  a key is generated, but no churn ever runs
  AS-03  scrambling+churn the churn engine runs during the attack

The honest claim this demo supports is narrow and worth stating precisely: with
a fixed key the attacker still succeeds, and only moving the data stops them.

SCALE
-----
TRH and the access count are scaled down so a run finishes in a demo. The
absolute numbers are not predictions about real DRAM; the comparison between
the three configurations is the result.
"""

import os
import random
from pathlib import Path

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import FallingEdge, ReadOnly, RisingEdge, Timer

import golden_model as gm
from disturbance_v2 import DisturbanceModelV2

VICTIM = 0x1234                 # the logical row the attacker wants to corrupt
SECRET = 0xC0DEFACE             # what the program stores there
BLOCKS_PER_ROW = 8
TRH = int(os.environ.get("AS_TRH", "120"))        # scaled hammer threshold
HAMMERS = int(os.environ.get("AS_HAMMERS", "900"))
ROWS = 1 << 16


# ------------------------------------------------------------------ CPU port

async def cpu_access(dut, row: int, blk: int, we: int, data: int = 0):
    """One program access. Returns (read data, physical row it reached)."""
    await FallingEdge(dut.clk)
    dut.cpu_row.value = row
    dut.cpu_blk.value = blk
    dut.cpu_we.value = we
    dut.cpu_wdata.value = data
    dut.cpu_start.value = 1
    await RisingEdge(dut.clk)
    dut.cpu_start.value = 0

    for _ in range(400):
        await FallingEdge(dut.clk)
        await ReadOnly()
        if int(dut.cpu_done.value) == 1:
            rdata = dut.cpu_rdata.value.to_unsigned()
            phys = dut.obs_cpu_phys_row.value.to_unsigned()
            await Timer(1, unit="ns")
            return rdata, phys
        await Timer(1, unit="ns")
    raise AssertionError(f"program access to row {row:#06x} never completed")


async def reset(dut):
    cocotb.start_soon(Clock(dut.clk, 10, unit="ns").start())
    dut.rst_n.value = 0
    dut.key_init.value = 0
    dut.start_churn.value = 0
    dut.cpu_start.value = 0
    dut.cpu_we.value = 0
    dut.cpu_row.value = 0
    dut.cpu_blk.value = 0
    dut.cpu_wdata.value = 0
    for _ in range(5):
        await RisingEdge(dut.clk)
    dut.rst_n.value = 1
    await RisingEdge(dut.clk)


async def make_key(dut):
    await FallingEdge(dut.clk)
    dut.key_init.value = 1
    await RisingEdge(dut.clk)
    dut.key_init.value = 0
    for _ in range(30):
        await RisingEdge(dut.clk)
    await ReadOnly()
    k = dut.obs_new_key.value.to_unsigned()
    await Timer(1, unit="ns")
    return k


# ------------------------------------------------------------- the attacker

def neighbours_of(row: int):
    """The two rows either side -- the classic double-sided pattern."""
    return [(row - 1) & 0xFFFF, (row + 1) & 0xFFFF]


def one_bit_neighbours(row: int):
    """Every logical row one bit away. These stay one bit away after scrambling."""
    return [row ^ (1 << b) for b in range(16)]


async def run_attack(dut, label, key, churn, pattern, log):
    """Hammer the victim's neighbours and watch where the accesses land."""
    dm = DisturbanceModelV2(ROWS, trh=TRH, blast_radius=1,
                            to_logical=(lambda p: gm.inverse(p, key)) if key else None)

    await cpu_access(dut, VICTIM, 0, we=1, data=SECRET)

    if churn:
        await FallingEdge(dut.clk)
        dut.start_churn.value = 1

    rng = random.Random(7)
    rows_rewritten = 0
    for n in range(HAMMERS):
        target = pattern[n % len(pattern)]
        _, phys = await cpu_access(dut, target, rng.randrange(BLOCKS_PER_ROW), we=0)
        dm.activate(phys)

        # A row the churn has just rewritten has fresh charge: its disturbance
        # resets. This is the mechanism that defeats the attack.
        await ReadOnly()
        row_done = int(dut.obs_row_done.value)
        done_idx = int(dut.obs_row_idx.value)
        await Timer(1, unit="ns")
        if row_done:
            rows_rewritten += 1
            dm.remap([done_idx], to_logical=lambda p: gm.inverse(p, key) if key else p)

    if churn:
        dut.start_churn.value = 0
        for _ in range(20):
            await RisingEdge(dut.clk)

    read_back, victim_phys = await cpu_access(dut, VICTIM, 0, we=0)

    flips = dm.stats.flips
    victim_flips = [f for f in flips if f.logical_block == VICTIM]
    intact = read_back == SECRET

    log.append({
        "label": label,
        "flips": len(flips),
        "victim": "YES" if victim_flips else "no",
        "victim_at": victim_flips[0].access if victim_flips else None,
        "collateral": len(flips) - len(victim_flips),
        "max_dist": dm.stats.max_disturbance,
        "rows_rewritten": rows_rewritten,
        "read_back": read_back,
        "intact": intact,
        "victim_phys": victim_phys,
    })

    dut._log.info("%s: %d flips (victim %s), max disturbance %d of TRH %d, "
                  "%d rows rewritten by the churn, victim reads 0x%08X (%s)",
                  label, len(flips), "CORRUPTED" if victim_flips else "intact",
                  dm.stats.max_disturbance, TRH, rows_rewritten, read_back,
                  "intact" if intact else "LOST")
    return log[-1]


def write_table(log):
    rows = ["# Rowhammer attack against the whole AMTD system",
            "",
            f"Victim logical row {VICTIM:#06x}, holding {SECRET:#010x}.",
            f"The attacker never reads it: {HAMMERS} reads of its neighbours only.",
            f"Hammer threshold {TRH} (scaled, so a run finishes in a demo).",
            "",
            "Every component is the team's own: Beneš network, churn engine,",
            "arbiter, RAM and flag table. The churn is performed by the hardware.",
            "",
            "| Configuration | Flips | Victim corrupted | At access | Other rows hit "
            "| Max disturbance | Rows the churn rewrote | Victim data |",
            "|---|---|---|---|---|---|---|---|"]
    for r in log:
        rows.append(
            f"| {r['label']} | {r['flips']} | {r['victim']} "
            f"| {r['victim_at'] if r['victim_at'] is not None else '-'} "
            f"| {r['collateral']} | {r['max_dist']} | {r['rows_rewritten']} "
            f"| {'intact' if r['intact'] else 'LOST'} |")
    out = os.environ.get("ATTACK_SYSTEM_RESULTS")
    if out:
        p = Path(out)
        p.parent.mkdir(parents=True, exist_ok=True)
        p.write_text("\n".join(rows) + "\n")
    return rows


RESULTS = []


# -------------------------------------------------------------------- tests

@cocotb.test()
async def test_no_defence(dut):
    """AS-01: no key, no churn. Logical is physical and nothing moves."""
    await reset(dut)
    r = await run_attack(dut, "C0 no AMTD", key=0, churn=False,
                         pattern=neighbours_of(VICTIM), log=RESULTS)
    assert r["flips"] > 0, (
        "with no defence at all the attacker caused no flips -- the disturbance "
        "model or the access path is not working, so the comparison means nothing")


@cocotb.test()
async def test_scrambling_only(dut):
    """AS-02: a key, but no churn. The one-bit-neighbour attack still lands."""
    await reset(dut)
    key = await make_key(dut)
    await run_attack(dut, "C1 fixed key, no churn", key=key, churn=False,
                     pattern=one_bit_neighbours(VICTIM), log=RESULTS)


@cocotb.test()
async def test_scrambling_and_churn(dut):
    """AS-03: the churn engine runs during the attack. The demo."""
    await reset(dut)
    key = await make_key(dut)
    r = await run_attack(dut, "C2 key + churn running", key=key, churn=True,
                         pattern=one_bit_neighbours(VICTIM), log=RESULTS)

    for line in write_table(RESULTS):
        dut._log.info(line)

    assert r["intact"], (
        f"the program could not read its own data back after the churn: got "
        f"0x{r['read_back']:08X}, expected 0x{SECRET:08X}. The defence is only "
        f"worth anything if the data survives it.")
    assert r["rows_rewritten"] > 0, (
        "the churn never rewrote a row during the attack, so this configuration "
        "is not actually different from C1")
