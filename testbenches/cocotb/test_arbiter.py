"""cocotb tests for arbiter_toplevel.vhd (components/arbiter).

WHAT THE ARBITER IS FOR
-----------------------
The CPU and the Churn Engine both want the same single-port RAM. The arbiter
decides who gets it each transaction, and makes sure the churn is never blocked
forever by a busy CPU.

  CPU has priority          a program should not stall for background work
  churn uses idle cycles
  watchdog overrides        after STARVE_LIMIT cycles of waiting, churn wins
                            one transaction regardless

THE HANDSHAKE
-------------
Grants are combinational out of the idle state, so a request raised before an
edge is granted at that edge and the address is captured then.

  raise *_req (with the address already valid)
  -> *_grant goes high in that same cycle
  -> the output register latches the address at the edge
  -> for a READ, *_rvalid comes back when the RAM answers
  -> for a WRITE, the transaction ends immediately

NO REAL RAM HERE
----------------
The test plays the RAM: it watches ram_en / ram_we / ram_addr and answers on
ram_rdata / ram_rvalid one cycle later, the way amtd_ram does. That keeps this
a test of the arbiter alone -- if it fails, the arbiter is at fault and nothing
else can be.

A NOTE ON SAMPLING
------------------
The valid strobe is a pulse that lives BETWEEN clock edges: the arbiter raises
it during the cycle after the grant, and the state machine leaves that state at
the next edge. Sampling only at rising edges misses it entirely. These tests
therefore check on the falling edge -- mid-cycle, once everything has settled
and before the state moves on.

  AR-01  a CPU read alone: granted, address reaches the RAM, data comes back
  AR-02  a churn read alone: same, through churn_controls
  AR-03  both at once: the CPU wins
  AR-04  the master that did NOT win never sees a valid strobe
  AR-05  a CPU write completes without waiting for the RAM to answer
  AR-06  STARVATION: churn held off by continuous CPU traffic is eventually
         granted anyway. Without this the churn could never finish.
"""

import random

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import FallingEdge, ReadOnly, RisingEdge, Timer

STARVE_LIMIT = 1024        # toplevel_pkg.vhd
CHURN_REQ_BIT = 0
CHURN_WE_BIT = 1


def churn_ctrl(req: int = 0, we: int = 0) -> int:
    return (req << CHURN_REQ_BIT) | (we << CHURN_WE_BIT)


async def ram_model(dut, store):
    """Stand in for amtd_ram: answer a read one cycle after it is issued."""
    while True:
        await RisingEdge(dut.clk)
        await ReadOnly()
        en = int(dut.ram_en.value)
        we = int(dut.ram_we.value)
        addr = dut.ram_addr.value.to_unsigned() if en else 0
        wdata = dut.ram_wdata.value.to_unsigned() if en else 0
        await Timer(1, unit="ns")
        if en and we:
            store[addr] = wdata
            dut.ram_rvalid.value = 0
        elif en:
            dut.ram_rdata.value = store.get(addr, 0)
            dut.ram_rvalid.value = 1
        else:
            dut.ram_rvalid.value = 0


async def start(dut):
    store = {}
    cocotb.start_soon(Clock(dut.clk, 10, unit="ns").start())
    dut.rst_n.value = 0
    dut.cpu_addr.value = 0
    dut.cpu_data.value = 0
    dut.cpu_req.value = 0
    dut.cpu_we.value = 0
    dut.churn_addr.value = 0
    dut.churn_wdata.value = 0
    dut.churn_controls.value = 0
    dut.ram_rdata.value = 0
    dut.ram_rvalid.value = 0
    for _ in range(3):
        await RisingEdge(dut.clk)
    dut.rst_n.value = 1
    await RisingEdge(dut.clk)
    cocotb.start_soon(ram_model(dut, store))
    return store


async def idle(dut, cycles=2):
    dut.cpu_req.value = 0
    dut.cpu_we.value = 0
    dut.churn_controls.value = 0
    for _ in range(cycles):
        await RisingEdge(dut.clk)


# --------------------------------------------------------------------- tests

@cocotb.test()
async def test_cpu_read_alone(dut):
    """AR-01: with no competition the CPU is granted and its data comes back."""
    store = await start(dut)
    store[0x1234] = 0xC0FFEE01

    dut.cpu_addr.value = 0x1234 << 2          # the arbiter slices addr(20:2)
    dut.cpu_we.value = 0
    dut.cpu_req.value = 1
    await ReadOnly()
    assert int(dut.cpu_grant.value) == 1, "cpu_grant did not rise in the request cycle"
    await Timer(1, unit="ns")

    await RisingEdge(dut.clk)
    dut.cpu_req.value = 0

    for _ in range(5):
        await FallingEdge(dut.clk)            # mid-cycle: the pulse is live here
        await ReadOnly()
        if int(dut.cpu_rvalid.value) == 1:
            got = dut.cpu_rdata.value.to_unsigned()
            await Timer(1, unit="ns")
            assert got == 0xC0FFEE01, f"cpu_rdata was 0x{got:08X}"
            dut._log.info("AR-01 ok: CPU read granted and answered")
            await idle(dut)
            return
        await Timer(1, unit="ns")
    raise AssertionError("cpu_rvalid never came back")


@cocotb.test()
async def test_churn_read_alone(dut):
    """AR-02: with the CPU quiet the churn is granted."""
    store = await start(dut)
    store[0x0555] = 0xBEEF0002

    dut.churn_addr.value = 0x0555 << 2
    dut.churn_controls.value = churn_ctrl(req=1, we=0)
    await ReadOnly()
    assert int(dut.churn_grant.value) == 1, "churn_grant did not rise with the bus idle"
    await Timer(1, unit="ns")

    await RisingEdge(dut.clk)
    dut.churn_controls.value = 0

    for _ in range(5):
        await FallingEdge(dut.clk)            # mid-cycle: the pulse is live here
        await ReadOnly()
        if int(dut.churn_rvalid.value) == 1:
            got = dut.churn_rdata.value.to_unsigned()
            await Timer(1, unit="ns")
            assert got == 0xBEEF0002, f"churn_rdata was 0x{got:08X}"
            dut._log.info("AR-02 ok: churn read granted and answered")
            await idle(dut)
            return
        await Timer(1, unit="ns")
    raise AssertionError("churn_rvalid never came back")


@cocotb.test()
async def test_cpu_wins_a_tie(dut):
    """AR-03: both masters ask in the same cycle -- the CPU is served."""
    store = await start(dut)
    store[0x0010] = 0xAAAA0003
    store[0x0020] = 0xBBBB0004

    dut.cpu_addr.value = 0x0010 << 2
    dut.cpu_we.value = 0
    dut.cpu_req.value = 1
    dut.churn_addr.value = 0x0020 << 2
    dut.churn_controls.value = churn_ctrl(req=1, we=0)

    await ReadOnly()
    cpu_g, churn_g = int(dut.cpu_grant.value), int(dut.churn_grant.value)
    await Timer(1, unit="ns")
    assert cpu_g == 1 and churn_g == 0, (
        f"a tie went the wrong way: cpu_grant={cpu_g}, churn_grant={churn_g}")
    dut._log.info("AR-03 ok: the CPU wins a tie")
    await idle(dut)


@cocotb.test()
async def test_valid_is_gated_to_the_owner(dut):
    """AR-04: the loser of a tie must not see the winner's data."""
    store = await start(dut)
    store[0x0030] = 0xCCCC0005

    dut.cpu_addr.value = 0x0030 << 2
    dut.cpu_we.value = 0
    dut.cpu_req.value = 1
    dut.churn_addr.value = 0x0030 << 2
    dut.churn_controls.value = churn_ctrl(req=1, we=0)
    await RisingEdge(dut.clk)
    dut.cpu_req.value = 0
    dut.churn_controls.value = 0

    saw_cpu = False
    for _ in range(6):
        await FallingEdge(dut.clk)            # mid-cycle: the pulse is live here
        await ReadOnly()
        if int(dut.cpu_rvalid.value):
            saw_cpu = True
        assert int(dut.churn_rvalid.value) == 0, (
            "churn_rvalid went high although the CPU owned the transaction")
        await Timer(1, unit="ns")
    assert saw_cpu, "the CPU never got its valid strobe"
    dut._log.info("AR-04 ok: only the owner sees its valid strobe")
    await idle(dut)


@cocotb.test()
async def test_cpu_write_needs_no_answer(dut):
    """AR-05: a write finishes without waiting for the RAM to reply."""
    store = await start(dut)

    dut.cpu_addr.value = 0x0040 << 2
    dut.cpu_data.value = 0xDDDD0006
    dut.cpu_we.value = 1
    dut.cpu_req.value = 1
    await RisingEdge(dut.clk)
    dut.cpu_req.value = 0
    dut.cpu_we.value = 0
    await RisingEdge(dut.clk)
    await RisingEdge(dut.clk)

    assert store.get(0x0040) == 0xDDDD0006, (
        f"the write did not reach the RAM: {store.get(0x0040)}")
    dut._log.info("AR-05 ok: write reached the RAM and the bus was released")
    await idle(dut)


@cocotb.test()
async def test_churn_is_not_starved(dut):
    """AR-06: with the CPU hammering continuously, churn still gets a turn.

    This is the one that matters for the design: a churn that never completes
    is a defence that never re-randomises. The watchdog counts cycles that the
    churn spends waiting and overrides the CPU's priority once the limit is
    reached.
    """
    store = await start(dut)
    store[0x0060] = 0xEEEE0007

    dut.churn_addr.value = 0x0060 << 2
    dut.churn_controls.value = churn_ctrl(req=1, we=0)   # churn asks, and holds
    dut.cpu_we.value = 0
    dut.cpu_addr.value = 0x0070 << 2

    granted_at = None
    for cycle in range(STARVE_LIMIT + 200):
        dut.cpu_req.value = 1                            # CPU never lets go
        await RisingEdge(dut.clk)
        await ReadOnly()
        if int(dut.churn_grant.value) == 1:
            granted_at = cycle
            await Timer(1, unit="ns")
            break
        await Timer(1, unit="ns")

    assert granted_at is not None, (
        f"churn was never granted in {STARVE_LIMIT + 200} cycles of CPU traffic "
        f"-- the watchdog is not overriding priority, so a churn could never finish")
    dut._log.info("AR-06 ok: churn granted after %d cycles of CPU traffic "
                  "(limit %d)", granted_at, STARVE_LIMIT)
    await idle(dut)
