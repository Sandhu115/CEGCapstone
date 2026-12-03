"""Rowhammer attack simulation through the AMTD hardware (v1, Nov 25).

WHAT RUNS WHERE
  * The attacker, the emulated DRAM (disturbance model) and the memory contents
    are Python. Nothing touches real memory: FPGA/laptop RAM can't be hammered,
    so the effect is emulated, exactly as in the midterm report (§2.5, §3.4).
  * The address translation is the REAL VHDL: KeyGen, KeyStorage, Flag Table,
    two Beneš networks and the Old/New Mux (top_level/amtd_sim_top.vhd). Every one of
    the attacker's accesses goes through it, and the physical block it lands on
    is the one the hardware produced (checked against the golden model).

THE ATTACKER (Michael's attack model, KAN-18)
  An unprivileged program. It only ever reads its OWN two blocks, the logical
  neighbours of a victim block it does not own (VICTIM - 1 and VICTIM + 1), over
  and over: the classic double-sided pattern, which works when logical
  neighbours are physical neighbours. It never reads or writes the victim.
  Success for the attacker = a bit in the victim's data flips. Every block holds
  random filler bytes, so nothing meaningful could ever be taken.

CONFIGURATIONS
  C0  no AMTD (keys = 0, addresses pass straight through)
  S5  normal program (benign, uniform reads), no AMTD: should cause no flips
  C1  AMTD with one fixed key (5 keys, each from KeyGen at a different moment)
  C2  AMTD with churn every P attacker accesses (new key from KeyGen each time)
  A2  a smarter attacker that doesn't need the key: it reads the victim's 16
      ONE-BIT NEIGHBOURS (victim XOR 1, XOR 2, XOR 4, ...) in turn. The Beneš
      network moves address bits but never changes how many bits two addresses
      differ by, so one of those 16 always lands right next to the victim,
      whatever the key. Worst case assumed: the attacker owns all 16 blocks.

SIMPLIFICATIONS (v1; say these when presenting)
  * Churn is INSTANT: the test plays the Churn Engine (not built yet). After
    StartChurn, KeyGen and KeyStorage make and shift the key in hardware, the
    test flips Epoch, then writes Mov = 1 for the blocks this run reads, as if
    the churn had just finished. Flags of blocks never read don't affect the
    result. When Ben's Churn Engine exists, it replaces this step.
  * One line (the 16-bit Index the Beneš permutes; 8 blocks, 32 bytes) = one DRAM row;
    TRH scaled to 1,000 (real DDR4 about 10,000).
  * Churn's own reads/writes are not counted as hammering (each row gets about
    2 per churn, far below TRH).
"""

from __future__ import annotations

import datetime
import json
import os
import random
from functools import lru_cache

import cocotb
import golden_model as gm
from access_patterns import benign_uniform, double_sided
from cocotb.clock import Clock
from cocotb.triggers import ReadOnly, RisingEdge, Timer
from disturbance_v2 import DisturbanceModelV2

N = 1 << 16                       # logical lines (16-bit Index, the part the Beneš permutes)
TRH = 1_000                       # scaled Rowhammer threshold
WINDOW = 50_000                   # accesses per refresh window (scaled 64 ms)
BUDGET = int(os.environ.get("ATTACK_BUDGET", "6000"))   # attacker accesses per run
VICTIM = 0x1234
BLOCK_BYTES = gm.LINE_BYTES       # data held in one line (8 blocks x 4 bytes = 32 bytes)
C1_KEY_DELAYS = (1, 1_000, 5_000, 20_000, 50_000)   # cycles before StartChurn -> 5 keys
C2_PERIODS = (500, 1_000, 1_900, 2_100, 3_000)
A2_BUDGET = 20_000                            # 16 aggressors need about 16 x TRH reads
A2_CHURN = 10_000


def one_bit_neighbours(victim, accesses):
    """A2: read victim ^ (1 << j) for j = 0..15 in turn (never the victim itself)."""
    aggressors = [victim ^ (1 << j) for j in range(16)]
    for i in range(accesses):
        yield aggressors[i % 16]


def addr(line):
    return gm.make_address(line)          # byte address of the line's first byte (block 0)


def block_of(a):
    return gm.block_of(a)                 # line Index, bits 20..5


@lru_cache(maxsize=None)
def fwd(key, b):
    return gm.permute(b, key) if key else b


@lru_cache(maxsize=None)
def inv(key, p):
    return gm.inverse(p, key) if key else p


class Harness:
    """Drives amtd_sim_top and plays the parts that aren't built yet (Churn Engine)."""

    def __init__(self, dut):
        self.dut = dut
        self.epoch = 0
        self.old_key = self.new_key = 0

    async def reset(self, touched):
        d = self.dut
        d.Greset.value = 1
        d.StartChurn.value = 0
        d.SetFlags.value = 0
        d.MovIn.value = 0
        d.BuffIn.value = 0
        d.Epoch.value = 0
        d.ProgramAddress.value = 0
        d.FlagAddr.value = 0
        await RisingEdge(d.clk)
        await RisingEdge(d.clk)
        d.Greset.value = 0
        await RisingEdge(d.clk)
        self.epoch = 0
        self.old_key = self.new_key = 0
        await self.write_flags(touched, mov=0)       # Flag Table isn't cleared by reset

    async def write_flags(self, blocks, mov):
        d = self.dut
        d.MovIn.value = mov
        d.BuffIn.value = 0
        d.SetFlags.value = 1
        for b in blocks:                               # a churn moves whole lines:
            for blk in range(gm.BLOCKS_PER_LINE):      # one flag pair per block, 8 per line
                d.FlagAddr.value = gm.make_address(b, blk)
                await RisingEdge(d.clk)
        d.SetFlags.value = 0

    async def idle(self, cycles):
        if cycles:
            await Timer(cycles * 10, unit="ns")       # KeyGen's LFSR keeps stepping meanwhile
            await RisingEdge(self.dut.clk)

    async def churn(self, touched):
        """StartChurn -> KeyGen makes a key, KeyStorage shifts (hardware); then an instant churn."""
        d = self.dut
        d.StartChurn.value = 1
        await RisingEdge(d.clk)                        # KeyGen captures a key
        d.StartChurn.value = 0
        await RisingEdge(d.clk)                        # KeyStorage shifts
        await RisingEdge(d.clk)
        await ReadOnly()
        old, new = d.TB_OldKey.value.to_unsigned(), d.TB_NewKey.value.to_unsigned()
        await Timer(1, unit="ns")
        assert old == self.new_key, "KeyStorage did not move the New key to Old"
        assert new != 0 and new != self.new_key, "KeyGen did not produce a fresh non-zero key"
        self.old_key, self.new_key = old, new
        self.epoch ^= 1                                # every block now reads "not moved"
        d.Epoch.value = self.epoch
        await self.write_flags(touched, mov=1)         # churn done: these blocks are moved

    async def access(self, block):
        """One memory access by the program; returns the PHYSICAL block from the hardware."""
        d = self.dut
        d.ProgramAddress.value = addr(block)
        await RisingEdge(d.clk)
        await ReadOnly()
        phys = block_of(d.PhysAddress.value.to_unsigned())
        await Timer(1, unit="ns")
        return phys


async def run_config(h, label, pattern, amtd, churn_period=None, key_delay=0, seed=0):
    pattern = list(pattern)
    assert VICTIM not in pattern, "the attacker must never access the victim directly"
    touched = sorted(set(pattern) | {VICTIM})
    await h.reset(touched)
    await h.idle(key_delay)                            # when the churn starts picks the key
    churns = 0
    if amtd:
        await h.churn(touched)
        churns += 1

    rng = random.Random(seed)
    filler = {VICTIM: bytes(rng.getrandbits(8) for _ in range(BLOCK_BYTES))}
    memory = {VICTIM: bytearray(filler[VICTIM])}       # only blocks that matter are stored
    dm = DisturbanceModelV2(N, trh=TRH, window_accesses=WINDOW,
                            to_logical=lambda p: inv(h.new_key, p))
    seen_flips = 0
    attackers = sorted(set(pattern)) if len(set(pattern)) <= 16 else []   # benign run: too many to draw
    every = max(1, len(pattern) // 150)
    frames, flip_log = [], []

    def snapshot(i, churned=False):
        frames.append({
            "i": i, "c": churns, "churn": churned,
            "v": fwd(h.new_key, VICTIM),
            "a": [fwd(h.new_key, b) for b in attackers],
            # hottest rows only (a normal program touches thousands; 64 is plenty to draw)
            "d": sorted(sorted(([r, lvl] for r, lvl in dm.disturb.items() if lvl),
                               key=lambda x: -x[1])[:64]),
            "f": sorted(dm.flipped),
        })

    snapshot(0)
    for i, logical in enumerate(pattern):
        if amtd and churn_period and i and i % churn_period == 0:
            snapshot(i)                                               # just before the churn
            await h.churn(touched)
            dm.remap(None, to_logical=lambda p: inv(h.new_key, p))   # churn rewrote every row
            churns += 1
            snapshot(i, churned=True)
        phys = await h.access(logical)
        expected = fwd(h.new_key, logical)
        assert phys == expected, (f"{label}: access {i}: hardware sent block {logical} to "
                                  f"{phys}, golden model says {expected}")
        dm.activate(phys)
        for f in dm.stats.flips[seen_flips:]:          # a flip corrupts one bit of that block
            blk = memory.setdefault(f.logical_block,
                                    bytearray(rng.getrandbits(8) for _ in range(BLOCK_BYTES)))
            blk[0] ^= 1 << (f.bit % 8)
            flip_log.append({"i": f.access, "row": f.physical_row, "victim": f.logical_block == VICTIM})
        seen_flips = len(dm.stats.flips)
        if (i + 1) % every == 0 or i + 1 == len(pattern):
            snapshot(i + 1)

    flips = dm.stats.flips
    victim_hits = sum(1 for f in flips if f.logical_block == VICTIM)
    return {
        "label": label,
        "keys": f"{h.new_key:014x}" if amtd else "none",
        "churns": churns,
        "max_dist": dm.stats.max_disturbance,
        "flips": len(flips),
        "victim_hits": victim_hits,
        "collateral": len(flips) - victim_hits,
        "first": flips[0].access if flips else None,
        "victim_first": next((f.access for f in flips if f.logical_block == VICTIM), None),
        "victim_intact": bytes(memory[VICTIM]) == filler[VICTIM],
        "trace": {
            "label": label, "accesses": len(pattern), "amtd": amtd, "churn_period": churn_period,
            "victim_logical": VICTIM, "attacker_logical": attackers, "frames": frames, "flips": flip_log,
        },
    }


def table(results):
    lines = [
        "| Configuration | Churns | Max disturbance (TRH 1,000) | Flips | Victim flipped | Other blocks flipped | 1st flip (any row) at access | Victim data intact |",
        "|---|---|---|---|---|---|---|---|",
    ]
    for r in results:
        first = f"{r['first']:,}" if r["first"] is not None else "never"
        lines.append(
            f"| {r['label']} | {r['churns']} | {r['max_dist']:,} | {r['flips']} | "
            f"{'YES at ' + format(r['victim_first'], ',') if r['victim_hits'] else 'no'} | "
            f"{r['collateral']} | {first} | "
            f"{'yes' if r['victim_intact'] else 'NO'} |")
    return lines


@cocotb.test()
async def test_rowhammer_attack_simulation(dut):
    """Double-sided attack on one victim block, through the AMTD hardware, with and without AMTD."""
    cocotb.start_soon(Clock(dut.clk, 10, unit="ns").start())
    h = Harness(dut)
    results = []

    attack = double_sided(VICTIM, BUDGET, N)
    results.append(await run_config(h, "C0 no AMTD", attack, amtd=False))
    results.append(await run_config(h, "S5 normal program, no AMTD", benign_uniform(BUDGET, N, seed=2),
                                     amtd=False))

    c1 = []
    for k, delay in enumerate(C1_KEY_DELAYS, start=1):
        r = await run_config(h, f"C1 fixed key #{k}", double_sided(VICTIM, BUDGET, N),
                             amtd=True, key_delay=delay, seed=k)
        c1.append(r)
        results.append(r)

    c2 = {}
    for p in C2_PERIODS:
        r = await run_config(h, f"C2 churn every {p:,}", double_sided(VICTIM, BUDGET, N),
                             amtd=True, churn_period=p, seed=p)
        c2[p] = r
        results.append(r)

    a2 = []
    for k, delay in enumerate((3_000, 30_000), start=1):
        r = await run_config(h, f"A2 one-bit neighbours, fixed key #{k}",
                             one_bit_neighbours(VICTIM, A2_BUDGET), amtd=True, key_delay=delay, seed=100 + k)
        a2.append(r)
        results.append(r)
    a2_churn = await run_config(h, f"A2 one-bit neighbours, churn every {A2_CHURN:,}",
                                one_bit_neighbours(VICTIM, A2_BUDGET), amtd=True,
                                churn_period=A2_CHURN, seed=200)
    results.append(a2_churn)

    # ---------------------------------------------------------------- report
    c0 = results[0]
    keys_hit = sum(1 for r in c1 if r["victim_hits"])
    a2_firsts = ", ".join(format(r["victim_first"], ",") for r in a2 if r["victim_first"])
    summary = [
        f"AMTD attack simulation, {datetime.datetime.now():%Y-%m-%d %H:%M}",
        f"Victim block {VICTIM:#06x}. C runs: the attacker reads only blocks {VICTIM - 1:#06x} and "
        f"{VICTIM + 1:#06x} ({BUDGET:,} reads per run); A2 runs: only the victim's 16 one-bit neighbours "
        f"({A2_BUDGET:,} reads). It never reads the victim. TRH {TRH:,} (scaled). Every address went "
        f"through the VHDL (KeyGen, KeyStorage, Flag Table, Beneš x2, Mux) and matched the golden model.",
        "",
        *table(results),
        "",
        f"No AMTD: the victim flips at access {c0['victim_first']:,}, as soon as its two neighbours have been read "
        f"{TRH:,} times in total.",
        f"Fixed key: the targeted victim flipped under {keys_hit} of {len(c1)} keys, but other blocks still "
        f"flipped ({sum(r['collateral'] for r in c1)} in total): scrambling hides the target, it doesn't stop flips.",
        f"Churn: with a new key at least every {max(p for p in C2_PERIODS if c2[p]['flips'] == 0):,} accesses, "
        f"no block flips at all. The boundary is about 2 x TRH, because each aggressor gets half the reads.",
        f"One-bit-neighbour attack: with a fixed key the victim flipped under "
        f"{sum(1 for r in a2 if r['victim_hits'])} of {len(a2)} keys (at access {a2_firsts}): "
        f"it doesn't need the key. "
        f"Churn every {A2_CHURN:,} accesses (under 16 x TRH) stopped it "
        f"({'victim intact' if a2_churn['victim_intact'] else 'victim FLIPPED'}).",
    ]
    for r in results:
        dut._log.info("key %-28s %s", r["label"], r["keys"])
    for line in summary:
        dut._log.info(line)
    trace_out = os.environ.get("ATTACK_TRACE")
    if trace_out:
        os.makedirs(os.path.dirname(trace_out), exist_ok=True)
        trace = json.dumps({"made": f"{datetime.datetime.now():%Y-%m-%d %H:%M}", "trh": TRH, "blocks": N,
                            "runs": [r["trace"] for r in results]}, separators=(",", ":"))
        with open(trace_out, "w") as fh:
            fh.write(trace)
        # Same data as a script, so visualizer/index.html can load it offline (file:// blocks fetch)
        with open(os.path.splitext(trace_out)[0] + ".js", "w") as fh:
            fh.write("window.AMTD_TRACE = " + trace + ";\n")
        dut._log.info("Trace for the visualizer written to %s (+ .js)", trace_out)
    out = os.environ.get("ATTACK_RESULTS")
    if out:
        os.makedirs(os.path.dirname(out), exist_ok=True)
        with open(out, "w") as fh:
            fh.write("\n".join(summary) + "\n")
        dut._log.info("Results written to %s", out)

    # ---------------------------------------------------------------- checks
    assert c0["victim_hits"] and not c0["victim_intact"], "without AMTD the attack should flip the victim"
    assert results[1]["flips"] == 0, "a normal program must not cause flips"
    for p in (500, 1_000, 1_900):
        assert c2[p]["flips"] == 0 and c2[p]["victim_intact"], f"churn every {p} should stop every flip"
    for p in (2_100, 3_000):
        assert c2[p]["flips"] > 0, f"churn every {p} (> 2 x TRH) should be too slow (model sanity check)"
    for r in a2:
        assert r["victim_hits"], f"{r['label']}: the one-bit-neighbour attack should hit under any fixed key"
    assert a2_churn["victim_intact"], "churn faster than 16 x TRH should stop the one-bit-neighbour attack"
