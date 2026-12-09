"""Pull the real keys and real address mappings out of the hardware.

The animation that explains this demo must show the permutation the demo
actually performed, not an invented one. This runs amtd_system_top, lets the
hardware generate its keys, and records, for a handful of logical rows, the
physical row each key sends them to -- straight off obs_cpu_phys_row.

Writes results/demo_trace.json.
"""

import json
import os
from pathlib import Path

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import FallingEdge, ReadOnly, RisingEdge, Timer

# The rows the demo talks about, and what each one is there to show.
ROWS = [
    (0x0100, "D1 the baseline row"),
    (0x0200, "D2 the row that gets relocated"),
    (0x2121, "D3 the row caught mid-move"),
    (0xF000, "D5 the row the churn had not reached"),
]


async def cpu(dut, row, blk, we, data=0):
    await FallingEdge(dut.clk)
    dut.cpu_row.value = row
    dut.cpu_blk.value = blk
    dut.cpu_we.value = we
    dut.cpu_wdata.value = data
    dut.cpu_start.value = 1
    await RisingEdge(dut.clk)
    dut.cpu_start.value = 0
    for _ in range(600):
        await FallingEdge(dut.clk)
        await ReadOnly()
        done = int(dut.cpu_done.value)
        rdata = dut.cpu_rdata.value.to_unsigned()
        phys = dut.obs_cpu_phys_row.value.to_unsigned()
        await Timer(1, unit="ns")
        if done:
            return rdata, phys
    raise AssertionError(f"access to row {row:#06x} never completed")


async def keys(dut):
    await ReadOnly()
    old = dut.obs_old_key.value.to_unsigned()
    new = dut.obs_new_key.value.to_unsigned()
    await Timer(1, unit="ns")
    return old, new


@cocotb.test()
async def dump(dut):
    cocotb.start_soon(Clock(dut.clk, 10, unit="ns").start())
    for sig in ("rst_n", "key_init", "start_churn", "cpu_start", "cpu_we",
                "cpu_row", "cpu_blk", "cpu_wdata"):
        getattr(dut, sig).value = 0
    for _ in range(5):
        await RisingEdge(dut.clk)
    dut.rst_n.value = 1
    await RisingEdge(dut.clk)

    # --- first key: the layout the program starts out seeing
    await FallingEdge(dut.clk)
    dut.key_init.value = 1
    await RisingEdge(dut.clk)
    dut.key_init.value = 0
    for _ in range(30):
        await RisingEdge(dut.clk)
    k0_old, k0_new = await keys(dut)

    before = {}
    for row, _ in ROWS:
        await cpu(dut, row, 0, we=1, data=0xAAAA0000 | (row & 0xFFFF))
        _, phys = await cpu(dut, row, 0, we=0)
        before[row] = phys

    # --- one churn epoch, long enough that every row of interest has moved
    await FallingEdge(dut.clk)
    dut.start_churn.value = 1
    for _ in range(60_000):
        await RisingEdge(dut.clk)
        await ReadOnly()
        n = int(dut.obs_rows_done.value)
        await Timer(1, unit="ns")
        if n > 0xF000:
            break
    dut.start_churn.value = 0
    for _ in range(40):
        await RisingEdge(dut.clk)
    k1_old, k1_new = await keys(dut)
    await ReadOnly()
    rows_done = int(dut.obs_rows_done.value)
    await Timer(1, unit="ns")

    after = {}
    for row, _ in ROWS:
        data, phys = await cpu(dut, row, 0, we=0)
        after[row] = (phys, data)

    out = {
        "note": "Keys and mappings read from amtd_system_top under GHDL. "
                "Physical rows are obs_cpu_phys_row, straight off the design.",
        "rows_done_after_churn": rows_done,
        "key_before": {"old": k0_old, "new": k0_new},
        "key_after": {"old": k1_old, "new": k1_new},
        "rows": [
            {
                "logical": row,
                "what": what,
                "phys_before": before[row],
                "phys_after": after[row][0],
                "data_after": after[row][1],
                "moved": before[row] != after[row][0],
            }
            for row, what in ROWS
        ],
    }

    dut._log.info("key before churn: old=0x%014X new=0x%014X", k0_old, k0_new)
    dut._log.info("key after  churn: old=0x%014X new=0x%014X", k1_old, k1_new)
    for r in out["rows"]:
        dut._log.info("logical 0x%04X: 0x%04X -> 0x%04X %s (data 0x%08X)",
                      r["logical"], r["phys_before"], r["phys_after"],
                      "MOVED" if r["moved"] else "same", r["data_after"])

    dest = os.environ.get("DEMO_TRACE_JSON")
    if dest:
        p = Path(dest)
        p.parent.mkdir(parents=True, exist_ok=True)
        p.write_text(json.dumps(out, indent=2) + "\n")
        dut._log.info("written to %s", dest)
