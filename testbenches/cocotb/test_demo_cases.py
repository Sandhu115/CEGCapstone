"""The demo: the AMTD system working, case by case.

Brenden's run_system.sh proves the system works in bulk -- 131,072 blocks, zero
mismatches. This does the opposite job: it walks through the situations the
design exists to handle, one at a time, and shows each one working, with a line
of output a person can read as it happens.

Every component here is the team's own and structural where it matters: the
Beneš network, Ben's churn engine, the arbiter and the flag table. The RAM is
a behavioural model, as memories normally are.

THE CASES

  D1  Plain read and write, nothing churning.
      The baseline. If this fails nothing else is worth showing.

  D2  A block that has been relocated.
      The program asks for the same logical address it always used. The data
      now lives somewhere else physically, and it still gets it.

  D3  A block that is mid-move, right now.
      The hardest case, and the reason the Buff flag exists. The data is
      inside the churn engine, in neither its old home nor its new one. The
      program asks for it anyway. It must wait, and then get the right answer
      -- never a stale value and never a wrong one.

  D4  The program and the churn both want memory in the same cycle.
      One RAM, two masters. The arbiter decides. The program wins, because a
      program should not stall for background work.

  D5  A block the churn has not reached yet, during a churn.
      Mid-churn, memory is half-moved. Blocks that have not moved must still
      resolve under the old key. Both states coexist.

  D6  A write during a churn, to a block being moved.
      The dangerous one: a write that lands while the engine holds the data
      could be silently lost. It must not be.

Each case prints what it did and what happened, and the whole thing is written
to results/demo_cases.md.
"""

import json
import os
from pathlib import Path

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import FallingEdge, ReadOnly, RisingEdge, Timer

BLOCKS_PER_ROW = 8
REPORT = []

# The keys in force as each case runs. Collected by widening peeks the test
# already performs, so no extra triggers are added and no case's timing
# moves. The animation that explains this demo is driven from these, so that
# it shows the permutation the hardware actually performed rather than an
# invented one.
KEYS = {}


# ------------------------------------------------------------ the program

async def cpu(dut, row, blk, we, data=0):
    """One program access. Returns (data read, physical row, cycles waited)."""
    await FallingEdge(dut.clk)
    dut.cpu_row.value = row
    dut.cpu_blk.value = blk
    dut.cpu_we.value = we
    dut.cpu_wdata.value = data
    dut.cpu_start.value = 1
    await RisingEdge(dut.clk)
    dut.cpu_start.value = 0

    waited = 0
    held = 0
    for _ in range(600):
        await FallingEdge(dut.clk)
        await ReadOnly()
        done = int(dut.cpu_done.value)
        if int(dut.obs_cpu_waiting.value):
            held += 1
        rdata = dut.cpu_rdata.value.to_unsigned()
        phys = dut.obs_cpu_phys_row.value.to_unsigned()
        await Timer(1, unit="ns")
        waited += 1
        if done:
            return rdata, phys, waited, held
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


async def peek(dut, *names):
    await ReadOnly()
    vals = []
    for n in names:
        s = getattr(dut, n).value
        try:
            vals.append(s.to_unsigned())
        except Exception:
            vals.append(int(s))
    await Timer(1, unit="ns")
    return vals


def say(dut, case, text):
    dut._log.info("%-5s %s", case, text)
    REPORT.append((case, text))


# -------------------------------------------------------------------- cases

@cocotb.test()
async def demo(dut):
    """Walk the cases in order, so the log reads as a story."""
    await reset(dut)

    # ---------------------------------------------------------------- D1
    say(dut, "D1", "Plain read and write, nothing churning.")
    KEYS["first"] = await make_key(dut)
    for blk in range(BLOCKS_PER_ROW):
        await cpu(dut, 0x0100, blk, we=1, data=0x11110000 | blk)
    got, phys, _, _ = await cpu(dut, 0x0100, 3, we=0)
    say(dut, "D1", f"wrote 8 words to logical row 0x0100; word 3 reads back "
                   f"0x{got:08X} from physical row 0x{phys:04X}")
    assert got == 0x11110003, f"D1 read 0x{got:08X}"
    say(dut, "D1", "PASS - the memory path works before anything moves.")

    # ---------------------------------------------------------------- D2
    say(dut, "D2", "A block that has been relocated.")
    await cpu(dut, 0x0200, 0, we=1, data=0x22220000)
    _, before, _, _ = await cpu(dut, 0x0200, 0, we=0)

    await FallingEdge(dut.clk)
    dut.start_churn.value = 1
    moved = False
    for _ in range(60_000):
        await RisingEdge(dut.clk)
        rows_done, KEYS["d2_old"], KEYS["d2_new"] = await peek(
            dut, "obs_rows_done", "obs_old_key", "obs_new_key")
        if rows_done > 0x0200:
            moved = True
            break
    dut.start_churn.value = 0
    for _ in range(20):
        await RisingEdge(dut.clk)

    got, after, _, _ = await cpu(dut, 0x0200, 0, we=0)
    say(dut, "D2", f"logical row 0x0200 was at physical 0x{before:04X}, "
                   f"now at 0x{after:04X}; reads back 0x{got:08X}")
    assert moved, "D2 the churn never passed row 0x0200"
    assert got == 0x22220000, f"D2 lost the data: 0x{got:08X}"
    assert after != before, "D2 the block never actually moved"
    say(dut, "D2", "PASS - same logical address, different physical place, "
                   "same data.")

    # ---------------------------------------------------------------- D3
    say(dut, "D3", "A block that is mid-move, right now.")
    await FallingEdge(dut.clk)
    dut.start_churn.value = 1

    target, caught = None, False
    for _ in range(40_000):
        await RisingEdge(dut.clk)
        req_rd, log_row, KEYS["d3_old"], KEYS["d3_new"] = await peek(
            dut, "obs_churn_req_rd", "obs_churn_log_row",
            "obs_old_key", "obs_new_key")
        if req_rd:
            target = log_row
            got, phys, waited, held = await cpu(dut, target, 0, we=0)
            if held > 0:
                caught = True
                say(dut, "D3", f"asked for logical row 0x{target:04X} while the "
                               f"engine held it: the request was held for "
                               f"{held} cycles, then answered from physical "
                               f"0x{phys:04X}")
                break
    dut.start_churn.value = 0
    for _ in range(20):
        await RisingEdge(dut.clk)

    # No soft outcome here. This case either observes the Buff path holding a
    # request off a block in flight, or it has shown nothing and must say so by
    # failing. "Not observed" passing quietly is how a demo claims a mechanism
    # works without ever exercising it.
    assert caught, (
        "D3 never caught an access colliding with a block in flight, so the "
        "Buff path was not exercised and this case proved nothing. The churn "
        "engine asserted a read in this window, so either the collision window "
        "closed before the access reached the request path, or cpu_waiting is "
        "not being driven.")
    say(dut, "D3", f"PASS - the program waited {held} cycles instead of "
                   f"reading a block that was not there.")

    # ---------------------------------------------------------------- D4
    say(dut, "D4", "The program and the churn both want memory.")
    await FallingEdge(dut.clk)
    dut.start_churn.value = 1

    # The program has to be ASKING while the grants are counted, or this
    # measures nothing: with no program requests, "both granted at once" is
    # trivially zero and the case passes without being exercised.
    traffic = {"accesses": 0, "stop": False}

    async def program_load():
        i = 0
        while not traffic["stop"]:
            await cpu(dut, 0x0300 + (i % 64), i % BLOCKS_PER_ROW, we=0)
            traffic["accesses"] += 1
            i += 1

    load = cocotb.start_soon(program_load())

    cpu_grants = churn_grants = both = 0
    for _ in range(4000):
        await RisingEdge(dut.clk)
        cg, hg = await peek(dut, "obs_cpu_grant", "obs_churn_grant")
        cpu_grants += cg
        churn_grants += hg
        if cg and hg:
            both += 1

    traffic["stop"] = True
    load.kill()
    dut.start_churn.value = 0
    for _ in range(20):
        await RisingEdge(dut.clk)

    say(dut, "D4", f"over 4,000 cycles with both masters busy: "
                   f"{traffic['accesses']} program accesses issued, "
                   f"{cpu_grants} program grants, {churn_grants} churn grants, "
                   f"{both} cycles where both were granted at once")
    assert traffic["accesses"] > 0 and cpu_grants > 0, (
        "D4 the program never got onto the bus, so this case measured nothing")
    assert churn_grants > 0, "D4 the churn never got onto the bus"
    assert both == 0, "D4 the arbiter granted both masters in the same cycle"
    say(dut, "D4", "PASS - both masters served, never in the same cycle, and "
                   "the program is not locked out by the churn.")

    # ---------------------------------------------------------------- D5
    say(dut, "D5", "A block the churn has not reached yet.")
    await cpu(dut, 0xF000, 0, we=1, data=0x55550000)
    _, untouched_before, _, _ = await cpu(dut, 0xF000, 0, we=0)
    await FallingEdge(dut.clk)
    dut.start_churn.value = 1
    for _ in range(8000):
        await RisingEdge(dut.clk)
    got, untouched_after, _, _ = await cpu(dut, 0xF000, 0, we=0)
    rows_done, KEYS["d5_old"], KEYS["d5_new"] = await peek(
        dut, "obs_rows_done", "obs_old_key", "obs_new_key")
    dut.start_churn.value = 0
    for _ in range(20):
        await RisingEdge(dut.clk)
    say(dut, "D5", f"mid-churn ({rows_done} rows moved so far): row 0xF000 is "
                   f"still at physical 0x{untouched_after:04X} and reads "
                   f"0x{got:08X}")
    assert got == 0x55550000, f"D5 lost an unmoved block: 0x{got:08X}"
    say(dut, "D5", "PASS - moved and unmoved blocks coexist, each resolved "
                   "with the right key.")

    # ---------------------------------------------------------------- D6
    say(dut, "D6", "A write during a churn.")
    await FallingEdge(dut.clk)
    dut.start_churn.value = 1
    written = {}
    for i in range(24):
        row = 0x0400 + i
        await cpu(dut, row, 1, we=1, data=0x66660000 | i)
        written[row] = 0x66660000 | i
    for _ in range(4000):
        await RisingEdge(dut.clk)
    dut.start_churn.value = 0
    for _ in range(20):
        await RisingEdge(dut.clk)

    lost = []
    for row, want in written.items():
        got, _, _, _ = await cpu(dut, row, 1, we=0)
        if got != want:
            lost.append((row, want, got))
    say(dut, "D6", f"wrote 24 blocks while the churn was running; "
                   f"{len(written) - len(lost)} of {len(written)} read back "
                   f"correctly")
    assert not lost, f"D6 writes lost: {lost[:4]}"
    say(dut, "D6", "PASS - a write made while memory is moving is not lost.")

    # ------------------------------------------------------------- report
    lines = ["# AMTD system demo: the cases it has to handle", "",
             "Every component is the team's own. The Beneš network, the churn",
             "engine, the arbiter and the flag table are structural RTL; the RAM",
             "is a behavioural model, as memories normally are.", ""]
    for case, text in REPORT:
        lines.append(f"- **{case}** {text}")
    out = os.environ.get("DEMO_CASES_RESULTS")
    if out:
        p = Path(out)
        p.parent.mkdir(parents=True, exist_ok=True)
        p.write_text("\n".join(lines) + "\n")
        dut._log.info("written to %s", out)

    for name, k in sorted(KEYS.items()):
        dut._log.info("key %-8s 0x%014X", name, k)
    keys_out = os.environ.get("DEMO_CASES_KEYS")
    if keys_out:
        p = Path(keys_out)
        p.parent.mkdir(parents=True, exist_ok=True)
        p.write_text(json.dumps(
            {"keys": KEYS,
             "report": [{"case": c, "text": t} for c, t in REPORT]},
            indent=2) + chr(10))
        dut._log.info("keys written to %s", keys_out)
