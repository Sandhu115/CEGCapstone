"""cocotb tests for components/common/nbit_mux2.vhd (the Old/New Mux).

MX-01  Sel = 0 -> Y = A, Sel = 1 -> Y = B, for 500 random A/B pairs
MX-02  Y follows A/B/Sel with no clock (combinational, 0 cycles)
MX-03  Every output bit can be 0 and 1 from both inputs (no stuck or swapped bits)
"""

import random

import cocotb
from cocotb.triggers import Timer


async def settle():
    await Timer(1, unit="ns")


@cocotb.test()
async def test_select(dut):
    """MX-01"""
    n = len(dut.A)
    rng = random.Random(1)
    for _ in range(500):
        a, b = rng.getrandbits(n), rng.getrandbits(n)
        dut.A.value, dut.B.value = a, b
        for sel, want in ((0, a), (1, b)):
            dut.Sel.value = sel
            await settle()
            assert dut.Y.value.to_unsigned() == want, f"Sel={sel}: wrong input passed"


@cocotb.test()
async def test_combinational(dut):
    """MX-02: change A while Sel=0 -> Y changes right away, no clock edge needed."""
    n = len(dut.A)
    dut.Sel.value = 0
    dut.B.value = 0
    for v in (1, (1 << n) - 1, 0):
        dut.A.value = v
        await settle()
        assert dut.Y.value.to_unsigned() == v


@cocotb.test()
async def test_walking_ones(dut):
    """MX-03: a single 1 walked through every bit of A and of B."""
    n = len(dut.A)
    mask = (1 << n) - 1
    for i in range(n):
        one = 1 << i
        dut.A.value, dut.B.value = one, mask ^ one
        dut.Sel.value = 0
        await settle()
        assert dut.Y.value.to_unsigned() == one, f"bit {i} from A"
        dut.Sel.value = 1
        await settle()
        assert dut.Y.value.to_unsigned() == mask ^ one, f"bit {i} from B"
