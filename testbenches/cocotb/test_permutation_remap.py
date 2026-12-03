"""cocotb tests for permutation_network.vhd (components/address_permutation), checked against
golden_model.py through key_remap.py.

The point of this file is to prove ONE claim:

    key_remap.rtl_key_to_model_key() correctly translates a key in the RTL's
    bit numbering into the numbering golden_model.py expects.

That translation was derived on paper and confirmed model-against-model. These
tests confirm it against the hardware itself under GHDL, which is what makes it
safe to drive the simulation from permutation_network.vhd.

  PR-01  key = 0 is the identity on the whole 32-bit address
  PR-02  Base[31:21] and Offset[4:0] pass through untouched, every key
  PR-03  exhaustive: all 65,536 block indices, one fixed key, DUT == model
  PR-04  randomised: 20 random keys x 400 random addresses, DUT == model
  PR-05  NEGATIVE CONTROL: without the remap the model must DISAGREE with the
         DUT. If this test ever "passes" quietly, PR-03/04 prove nothing.

Bit window: 32-byte blocks means a 5-bit offset, so the block index sits at
addr[20:5] and the base at addr[31:21]. These tests call golden_model.permute()
on the 16-bit block index directly and do the windowing here, so PR-02 is what
catches a window slip.
"""

import os
import random

import cocotb
from cocotb.triggers import Timer

import golden_model
from key_remap import model_key_to_rtl_key

BLOCK_LSB = 5                       # RTL window: logical_address(20 downto 5)
BLOCK_MASK = 0xFFFF << BLOCK_LSB
PASS_MASK = 0xFFFFFFFF & ~BLOCK_MASK

# Guard pattern in the bits that must NOT move, so a window slip is obvious.
BASE_GUARD = 0x5A5 << 21            # 11-bit base,   bits 31:21
OFFSET_GUARD = 0x15                 # 5-bit  offset, bits  4:0


def model_physical(addr: int, rtl_key: int) -> int:
    """What the golden model says the DUT should output, for a key in the RTL's format.

    golden_model.stage_keys() applies key_remap itself, so the key is handed
    over untranslated -- translating here as well would remap it twice.
    """
    block = (addr & BLOCK_MASK) >> BLOCK_LSB
    out = golden_model.permute(block, rtl_key)
    return (addr & PASS_MASK) | (out << BLOCK_LSB)


def model_physical_unremapped(addr: int, rtl_key: int) -> int:
    """What the model WOULD say if the key were never translated.

    Pre-applying the inverse translation cancels the one inside stage_keys, so
    the model ends up reading the RTL's key bits as though they were already in
    its own numbering. That is exactly the mistake the remap exists to prevent.
    """
    block = (addr & BLOCK_MASK) >> BLOCK_LSB
    out = golden_model.permute(block, model_key_to_rtl_key(rtl_key))
    return (addr & PASS_MASK) | (out << BLOCK_LSB)


async def drive(dut, addr: int, key: int) -> int:
    """Apply an address and key to the combinational DUT, return physical_address."""
    dut.logical_address.value = addr
    dut.key.value = key
    await Timer(1, unit="ns")
    return dut.physical_address.value.to_unsigned()


def pack(block: int) -> int:
    return BASE_GUARD | (block << BLOCK_LSB) | OFFSET_GUARD


@cocotb.test()
async def test_zero_key_is_identity(dut):
    """PR-01: every switch straight -> output == input, bit for bit."""
    for block in (0x0000, 0x1234, 0xABCD, 0xFFFF, 0x8001):
        addr = pack(block)
        got = await drive(dut, addr, 0)
        assert got == addr, f"key=0 changed 0x{addr:08X} into 0x{got:08X}"
    dut._log.info("PR-01 ok: key=0 is the identity")


@cocotb.test()
async def test_pass_through_bits(dut):
    """PR-02: bits 31:21 and 4:0 are untouched whatever the key does."""
    rng = random.Random(2)
    for _ in range(200):
        addr = rng.getrandbits(32)
        got = await drive(dut, addr, rng.getrandbits(56))
        assert (got & PASS_MASK) == (addr & PASS_MASK), (
            f"pass-through bits moved: in 0x{addr:08X} out 0x{got:08X}")
    dut._log.info("PR-02 ok: Base[31:21] and Offset[4:0] pass through")


@cocotb.test()
async def test_exhaustive_one_key(dut):
    """PR-03: all 65,536 block indices against the remapped model, one fixed key.

    Set AMTD_SWEEP to shorten this while iterating, e.g. AMTD_SWEEP=4096.
    """
    key = 0x0123456789ABCD
    limit = int(os.getenv("AMTD_SWEEP", 1 << 16))
    step = max(1, (1 << 16) // limit)
    checked = 0
    for block in range(0, 1 << 16, step):
        addr = pack(block)
        got = await drive(dut, addr, key)
        want = model_physical(addr, key)
        assert got == want, (
            f"block 0x{block:04X}: DUT 0x{got:08X} != model 0x{want:08X}")
        checked += 1
    dut._log.info(f"PR-03 ok: {checked} block indices match, key=0x{key:014X}")


@cocotb.test()
async def test_random_keys(dut):
    """PR-04: 20 random keys x 400 random addresses."""
    rng = random.Random(4)
    for _ in range(20):
        key = rng.getrandbits(56)
        for _ in range(400):
            addr = rng.getrandbits(32)
            got = await drive(dut, addr, key)
            want = model_physical(addr, key)
            assert got == want, (
                f"key 0x{key:014X} addr 0x{addr:08X}: "
                f"DUT 0x{got:08X} != model 0x{want:08X}")
    dut._log.info("PR-04 ok: 20 keys x 400 addresses match")


@cocotb.test()
async def test_remap_is_necessary(dut):
    """PR-05 negative control: feed the model the RAW key, with no remap.

    The two designs have the same topology but different key wiring, so the
    model must get the WRONG answer most of the time. If it agrees everywhere,
    something is wrong with this test file -- the remap is not being exercised,
    and PR-03/PR-04 are passing for the wrong reason.
    """
    rng = random.Random(5)
    disagreements = 0
    trials = 300
    for _ in range(trials):
        key = rng.getrandbits(56)
        addr = pack(rng.getrandbits(16))
        got = await drive(dut, addr, key)
        raw = model_physical_unremapped(addr, key)
        if got != raw:
            disagreements += 1
    pct = 100.0 * disagreements / trials
    dut._log.info(f"PR-05: raw key disagrees on {disagreements}/{trials} ({pct:.0f}%)")
    assert disagreements > trials // 2, (
        "the un-remapped key agreed with the DUT too often -- the remap is not "
        "doing anything, so the other tests are not proving what they claim")
