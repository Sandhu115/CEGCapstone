"""Translate a key in Ben's permutation_network.vhd format into the format
Brenden's golden_model.py expects (amtd_benes_stub.vhd format).

Why this is needed
------------------
Both designs are the same 16x16 Benes topology: stage pairing pattern
0,1,2,3,2,1,0, verified on both. They disagree only on which key bit drives
which switch:

  * stage order is reversed.  Ben: stage 0 = key(7:0), stage 6 = key(55:48).
    Stub: K0 = key(55:48) drives stage 0, K6 = key(7:0) drives stage 6.
  * within a stage the switch numbering differs in stages 1,2,3,4,5
    (stages 0 and 6 happen to agree once the stage order is fixed).

So the fix is a bit-position permutation of the 56-bit key, nothing more.

Derivation
----------
With key = 0 both networks are the identity. Flipping one key bit therefore
produces a single transposition, and that transposition is exactly the wire
pair the bit controls, in input coordinates. Doing that for all 56 bits of
each design and matching the pairs stage by stage gives the table below.
"""

# STUB_BIT[ben_bit] = the stub key bit that drives the same switch.
STUB_BIT = [
    48, 49, 50, 51, 52, 53, 54, 55,   # stage 0  (key  7:0  -> K0)
    40, 42, 44, 46, 41, 43, 45, 47,   # stage 1  (key 15:8  -> K1)
    32, 36, 34, 38, 33, 37, 35, 39,   # stage 2  (key 23:16 -> K2)
    24, 28, 26, 30, 25, 29, 27, 31,   # stage 3  (key 31:24 -> K3)
    16, 20, 18, 22, 17, 21, 19, 23,   # stage 4  (key 39:32 -> K4)
     8, 10, 12, 14,  9, 11, 13, 15,   # stage 5  (key 47:40 -> K5)
     0,  1,  2,  3,  4,  5,  6,  7,   # stage 6  (key 55:48 -> K6)
]

assert sorted(STUB_BIT) == list(range(56)), "table must be a permutation"


def ben_key_to_model_key(key: int) -> int:
    """Key as Ben's RTL reads it -> key as golden_model.py reads it."""
    out = 0
    for ben_bit in range(56):
        if (key >> ben_bit) & 1:
            out |= 1 << STUB_BIT[ben_bit]
    return out


# The inverse, for driving Ben's RTL from a key you generated for the model.
MODEL_BIT = [0] * 56
for _b, _s in enumerate(STUB_BIT):
    MODEL_BIT[_s] = _b


def model_key_to_ben_key(key: int) -> int:
    """Key as golden_model.py reads it -> key as Ben's RTL reads it."""
    out = 0
    for stub_bit in range(56):
        if (key >> stub_bit) & 1:
            out |= 1 << MODEL_BIT[stub_bit]
    return out


if __name__ == "__main__":
    import random
    rng = random.Random(0)
    for _ in range(10000):
        k = rng.getrandbits(56)
        assert model_key_to_ben_key(ben_key_to_model_key(k)) == k
    print("round trip ok on 10000 keys")
