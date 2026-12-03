"""Stage 1 proof: the Python golden model predicts the hardware, address for address.

The golden model (testbenches/cocotb/golden_model.py) was written on Oct 18, from the specification,
before any hardware existed. This test runs it next to the real VHDL today: Ben's Beneš
network (permutation_network.vhd, Michael's switch.vhd) behind components/address_permutation/benes_addr32.vhd.

  part 1: 12 hand-picked cases, 2 clock cycles each, for the waveform and a printed table
          (zero key = no scrambling, the key from Ben's drawing, random keys; Base, Block
          and Byte bits set, so the pass-through bits are visible too)
  part 2: 3,000 random address/key pairs, all compared, no waveform needed

Expected (driven from the model) and AddrOut (the hardware) sit side by side in the
waveform; Match is 1 on every cycle. Results go to results/stage1_golden.txt.
"""

import os
import random

import cocotb
import golden_model as gm
from cocotb.clock import Clock
from cocotb.triggers import ReadOnly, RisingEdge, Timer

DRAWING_KEY = gm.key_from_stage_keys(gm.DRAWING_KEY_BYTES)      # the worked example on the design drawing


def cases():
    rnd = random.Random(18)                     # Oct 18
    out = [
        ("zero key: no scrambling", gm.make_address(0x1234), 0),
        ("zero key, other line", gm.make_address(0xBEEF, block=5, byte=2), 0),
        ("key from Ben's drawing", gm.make_address(0x1234), DRAWING_KEY),
        ("same key, next line", gm.make_address(0x1235), DRAWING_KEY),
        ("same line, block 7 + byte 3", gm.make_address(0x1234, block=7, byte=3), DRAWING_KEY),
        ("base bits set (pass through)", gm.make_address(0x0001, base=0x5A5), DRAWING_KEY),
    ]
    for i in range(6):
        line = rnd.getrandbits(16)
        out.append((f"random key {i + 1}", gm.make_address(line, block=rnd.getrandbits(3), byte=rnd.getrandbits(2),
                                                          base=rnd.getrandbits(11)), rnd.getrandbits(56)))
    return out


@cocotb.test()
async def test_golden_model_predicts_hardware(dut):
    """STG1-01/02: hardware AddrOut == golden_model.permute_address() on 12 shown + 3,000 random cases."""
    cocotb.start_soon(Clock(dut.clk, 10, unit="ns").start())
    dut.Addr.value = 0
    dut.Key.value = 0
    dut.Expected.value = 0
    await RisingEdge(dut.clk)

    lines = ["Stage 1: golden model prediction vs hardware (Ben's Benes network via benes_addr32)",
             f"{'case':32} {'address':>10} {'key':>16} {'model says':>11} {'hardware':>11}  match"]
    bad = 0
    for name, addr, key in cases():
        want = gm.permute_address(addr, key)
        await Timer(1, unit="ns")
        dut.Addr.value, dut.Key.value, dut.Expected.value = addr, key, want
        for _ in range(2):
            await RisingEdge(dut.clk)
        await ReadOnly()
        got = int(dut.AddrOut.value)
        ok = got == want and int(dut.Match.value) == 1
        bad += not ok
        lines.append(f"{name:32} 0x{addr:08X} 0x{key:014X} 0x{want:08X} 0x{got:08X}  {'yes' if ok else 'NO'}")
        await RisingEdge(dut.clk)

    rnd = random.Random(2026)
    n_rand, bad_rand = 3000, 0
    for _ in range(n_rand):
        addr, key = rnd.getrandbits(32), rnd.getrandbits(56)
        want = gm.permute_address(addr, key)
        await Timer(1, unit="ns")
        dut.Addr.value, dut.Key.value, dut.Expected.value = addr, key, want
        await RisingEdge(dut.clk)
        await ReadOnly()
        bad_rand += int(dut.AddrOut.value) != want
        await Timer(1, unit="ns")

    lines.append("")
    lines.append(f"12 shown cases: {12 - bad} of 12 match.  {n_rand:,} random cases: {n_rand - bad_rand:,} of {n_rand:,} match.")
    text = "\n".join(lines)
    dut._log.info("\n" + text)
    path = os.environ.get("STAGE1_RESULTS")
    if path:
        with open(path, "w") as f:
            f.write(text + "\n")
    assert bad == 0 and bad_rand == 0, f"{bad} shown and {bad_rand} random cases disagree with the golden model"
