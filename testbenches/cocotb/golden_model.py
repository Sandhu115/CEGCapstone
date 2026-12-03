"""Golden (reference) model of the AMTD block-index permutation.

DESIGN:
  * Beneš network, BITS version: the switches rearrange the BIT POSITIONS of the
    16-bit line index. Address contract (team decision, Dec 2):
      Base [31:21] | Index [20:5] | Block [4:2] | Byte [1:0]
    A block is 32 bits, 8 blocks make a 32-byte line, 65,536 lines = 2 MB; the
    RAM word address is Index & Block = bits [20:2] (19 bits). Only the Index
    is permuted; Base, Block and Byte pass straight through.
    (Was Base[31:22] | Index[21:6] | Offset[5:0] for 64-byte blocks, Dec 1.)
    In this file "block index" means that 16-bit Index (the permuted unit).
  * n = 16 lines -> 2*log2(n) - 1 = 7 stages x 8 switches = 56 control bits.
  * Control bits come straight from the RNG key register: K0..K6, one byte per stage.
  * Switch rule: control bit 1 = CROSS (swap the two bits), 0 = STRAIGHT.
  * Within a stage, the TOP switch (lines B15/B14 in stage 0) uses K_s bit 7,
    the BOTTOM switch (B1/B0) uses K_s bit 0  ("top to bottom").
  * No extra XOR key.
  * An inverse network is also needed (churn).

CONFIRMED against permutation_network.vhd:
  * Wiring of stages 1..6: distances 1, 2, 4, 8, 4, 2, 1. Measured on the RTL
    by single-bit key probing -- the pairing pattern is 0 1 2 3 2 1 0 on both
    this model and the hardware, so the topology matches exactly.
  * Key packing: this model packs K0 as the most-significant byte. The RTL does
    the opposite (stage 0 = key(7:0)) and numbers switches differently inside
    stages 1..5. That is the ONLY difference, and stage_keys() translates it
    via key_remap.py, so callers always pass a key in the RTL's format.
"""

from __future__ import annotations

from key_remap import model_key_to_rtl_key, rtl_key_to_model_key

BLOCK_BITS = 16


def log2(n: int) -> int:
    lg = n.bit_length() - 1
    if n < 2 or (1 << lg) != n:
        raise ValueError(f"Beneš network needs a power-of-two number of lines, got {n}")
    return lg


def num_stages(n: int = BLOCK_BITS) -> int:
    return 2 * log2(n) - 1


def key_bits(n: int = BLOCK_BITS) -> int:
    return num_stages(n) * (n // 2)


def stage_distances(n: int = BLOCK_BITS) -> list[int]:
    """Distance between the two bits each switch can swap, per stage: 1,2,4,8,4,2,1 for n=16."""
    lg = log2(n)
    return [1 << (s if s < lg else 2 * lg - 2 - s) for s in range(num_stages(n))]


def stage_keys(key: int, n: int = BLOCK_BITS) -> list[int]:
    """Split the packed key into per-stage control words [K0, K1, ...]; K0 = most significant.

    `key` is in the RTL's numbering (permutation_network.vhd: stage 0 = key(7:0)).
    key_remap translates it into this model's numbering, which follows the
    design diagram and packs K0 as the most-significant byte. Same topology
    either way -- measured 0 1 2 3 2 1 0 on both -- only the key wiring differs.
    """
    if n == BLOCK_BITS:
        key = rtl_key_to_model_key(key)
    w, stages = n // 2, num_stages(n)
    return [(key >> ((stages - 1 - s) * w)) & ((1 << w) - 1) for s in range(stages)]


def key_from_stage_keys(ks: list[int], n: int = BLOCK_BITS) -> int:
    """Inverse of stage_keys: per-stage words -> a key in the RTL's numbering."""
    w = n // 2
    key = 0
    for k in ks:
        key = (key << w) | (k & ((1 << w) - 1))
    return model_key_to_rtl_key(key) if n == BLOCK_BITS else key


def switch_index(upper_line: int, d: int) -> int:
    """Which control bit drives the switch whose upper line is `upper_line` in a stage of distance d.

    Switches are numbered from the bottom, so the top switch gets the highest bit
    (stage 0: B15/B14 -> bit 7, ..., B1/B0 -> bit 0), as on the design diagram.
    """
    lgd = d.bit_length() - 1
    return ((upper_line >> (lgd + 1)) << lgd) | (upper_line & (d - 1))


def apply_stage(x: int, k: int, d: int, n: int = BLOCK_BITS) -> int:
    """One column of 2x2 switches: swap bit i and bit i-d wherever the control bit is 1."""
    for i in range(n):
        if i & d and (k >> switch_index(i, d)) & 1:
            hi, lo = (x >> i) & 1, (x >> (i - d)) & 1
            if hi != lo:
                x ^= (1 << i) | (1 << (i - d))
    return x


def permute(block: int, key: int, n: int = BLOCK_BITS) -> int:
    """Logical block index -> physical block index (forward network)."""
    for k, d in zip(stage_keys(key, n), stage_distances(n)):
        block = apply_stage(block, k, d, n)
    return block


def inverse(block: int, key: int, n: int = BLOCK_BITS) -> int:
    """Physical -> logical (the inverse network needed for churn): same stages, reverse order."""
    for k, d in reversed(list(zip(stage_keys(key, n), stage_distances(n)))):
        block = apply_stage(block, k, d, n)
    return block


# Address contract (Dec 2): Base[31:21] | Index[20:5] | Block[4:2] | Byte[1:0].
LINE_BYTES = 32                                    # 8 blocks x 4 bytes
BLOCKS_PER_LINE = 8
BLOCK_BYTES = 4                                    # one 32-bit RAM word
OFFSET_BITS = 5                                    # Block[4:2] + Byte[1:0] = bits below the index
BLOCK_SHIFT = OFFSET_BITS                          # Index = addr[20:5]
BLOCK_MASK = ((1 << BLOCK_BITS) - 1) << BLOCK_SHIFT    # 0x001FFFE0
PASS_MASK = 0xFFFF_FFFF & ~BLOCK_MASK              # Base[31:21] + Block + Byte = 0xFFE0001F


def block_of(addr: int) -> int:
    """16-bit line Index of a 32-bit byte address (the part the Beneš permutes)."""
    return (addr & BLOCK_MASK) >> BLOCK_SHIFT


def make_address(index: int, block: int = 0, byte: int = 0, base: int = 0) -> int:
    """Contract fields -> 32-bit byte address."""
    return (base << 21) | (index << 5) | (block << 2) | byte


def ram_word(addr: int) -> int:
    """19-bit RAM word address (Index & Block) of a 32-bit byte address, as the Arbiter slices it."""
    return (addr >> 2) & 0x7FFFF


def permute_address(addr: int, key: int) -> int:
    """Full 32-bit address: only Index[20:5] is permuted; Base, Block and Byte pass through."""
    return (addr & PASS_MASK) | (permute(block_of(addr), key) << BLOCK_SHIFT)


# Worked example from the design diagram: key register K0..K6 and stage-0 input.
DRAWING_KEY_BYTES = [0b1010_0101, 0b0011_1100, 0b1111_0000, 0b0110_1001,
                     0b0000_1111, 0b1100_0011, 0b0101_1010]
DRAWING_BLOCK_IN = 0b0100_1010_0011_1111          # B15..B0, top to bottom on the drawing
DRAWING_STAGE0_OUT = 0b1000_0110_0011_1111        # outputs drawn after stage 0


if __name__ == "__main__":
    key = key_from_stage_keys(DRAWING_KEY_BYTES)
    s0 = apply_stage(DRAWING_BLOCK_IN, DRAWING_KEY_BYTES[0], 1)
    assert s0 == DRAWING_STAGE0_OUT, f"stage 0 mismatch: {s0:016b}"
    out = permute(DRAWING_BLOCK_IN, key)
    assert inverse(out, key) == DRAWING_BLOCK_IN
    print(f"stages={num_stages()} key_bits={key_bits()} distances={stage_distances()}")
    print(f"drawing example: in {DRAWING_BLOCK_IN:016b} -> stage0 {s0:016b} -> out {out:016b} (0x{out:04X})")
