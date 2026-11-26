"""Golden (reference) model of the AMTD block-index permutation.

DESIGN (team decision, Oct 15 lab, Ben + Satveer):
  * Beneš network, BITS version: the switches rearrange the BIT POSITIONS of the
    16-bit block index. Address = Base[31:22] | Block index[21:6] | Offset[5:0]
    (64-byte = 512-bit blocks, team decision Nov 12; was Base[31:24] | Block[23:8] |
    Offset[7:0] for 256-byte blocks). Only the block index is permuted, Base and
    Offset pass straight through.
  * n = 16 lines -> 2*log2(n) - 1 = 7 stages x 8 switches = 56 control bits.
  * Control bits come straight from the RNG key register: K0..K6, one byte per stage.
  * Switch rule: control bit 1 = CROSS (swap the two bits), 0 = STRAIGHT.
  * Within a stage, the TOP switch (lines B15/B14 in stage 0) uses K_s bit 7,
    the BOTTOM switch (B1/B0) uses K_s bit 0  ("top to bottom").
  * No extra XOR key. Output registered: 1 clock cycle.
  * An inverse network is also needed (churn).

ASSUMPTIONS (not on the drawing yet -- change here if the team decides otherwise):
  * Wiring of stages 1..6: stage s swaps bits that are 2^s apart going in, then
    back out: distances 1, 2, 4, 8, 4, 2, 1 (the standard Beneš layout that
    continues the team's stage 0, which swaps neighbours).
  * Key packing: K0 is the most-significant byte of the 56-bit key
    (key[55:48] = K0 ... key[7:0] = K6), matching the left-to-right drawing.
"""

from __future__ import annotations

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
    """Split the packed key into per-stage control words [K0, K1, ...]; K0 = most significant."""
    w, stages = n // 2, num_stages(n)
    return [(key >> ((stages - 1 - s) * w)) & ((1 << w) - 1) for s in range(stages)]


def key_from_stage_keys(ks: list[int], n: int = BLOCK_BITS) -> int:
    w = n // 2
    key = 0
    for k in ks:
        key = (key << w) | (k & ((1 << w) - 1))
    return key


def switch_index(upper_line: int, d: int) -> int:
    """Which control bit drives the switch whose upper line is `upper_line` in a stage of distance d.

    Switches are numbered from the bottom, so the top switch gets the highest bit
    (stage 0: B15/B14 -> bit 7, ..., B1/B0 -> bit 0), as on the team's drawing.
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


# Address split (team decision Nov 12): 64-byte (512-bit) blocks.
BLOCK_BYTES = 64
OFFSET_BITS = 6                                    # log2(BLOCK_BYTES): Offset = addr[5:0]
BLOCK_SHIFT = OFFSET_BITS                          # Block index = addr[21:6]
BLOCK_MASK = ((1 << BLOCK_BITS) - 1) << BLOCK_SHIFT    # 0x003FFFC0
PASS_MASK = 0xFFFF_FFFF & ~BLOCK_MASK              # Base[31:22] + Offset[5:0] = 0xFFC0003F


def block_of(addr: int) -> int:
    """Logical block index of a 32-bit byte address."""
    return (addr & BLOCK_MASK) >> BLOCK_SHIFT


def permute_address(addr: int, key: int) -> int:
    """Full 32-bit address: Base[31:22] | Block[21:6] | Offset[5:0] -> only the block is permuted."""
    return (addr & PASS_MASK) | (permute(block_of(addr), key) << BLOCK_SHIFT)


# Example from the team's drawing (Oct 15): key register K0..K6 and stage-0 input.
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
