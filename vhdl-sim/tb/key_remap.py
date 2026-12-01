"""Translate a 56-bit Beneš key between the RTL's bit numbering and the golden
model's.

Why this is needed
------------------
permutation_network.vhd and golden_model.py describe the same 16x16 Beneš
topology -- stage pairing pattern 0 1 2 3 2 1 0, verified on both -- but they
disagree on which key bit drives which switch:

  * stage order is reversed. RTL: stage 0 = key(7:0), stage 6 = key(55:48).
    Model: K0 = key(55:48) drives stage 0, K6 = key(7:0) drives stage 6.
  * within a stage the switch numbering differs in stages 1,2,3,4,5
    (stages 0 and 6 agree once the stage order is accounted for).

So the two can be reconciled by permuting the 56 key bits -- no change to
either implementation.

Derivation
----------
With key = 0 every switch is straight, so both networks are the identity.
Flipping exactly one key bit therefore produces a single transposition, and
that transposition is exactly the wire pair the bit controls, in input
coordinates. Doing that for all 56 bits of each description and matching the
pairs stage by stage gives the table below.
"""

# MODEL_BIT_OF_RTL_BIT[rtl_bit] = the model key bit driving the same switch.
MODEL_BIT_OF_RTL_BIT = [
    48, 49, 50, 51, 52, 53, 54, 55,   # stage 0  (key  7:0  -> K0)
    40, 42, 44, 46, 41, 43, 45, 47,   # stage 1  (key 15:8  -> K1)
    32, 36, 34, 38, 33, 37, 35, 39,   # stage 2  (key 23:16 -> K2)
    24, 28, 26, 30, 25, 29, 27, 31,   # stage 3  (key 31:24 -> K3)
    16, 20, 18, 22, 17, 21, 19, 23,   # stage 4  (key 39:32 -> K4)
     8, 10, 12, 14,  9, 11, 13, 15,   # stage 5  (key 47:40 -> K5)
     0,  1,  2,  3,  4,  5,  6,  7,   # stage 6  (key 55:48 -> K6)
]

assert sorted(MODEL_BIT_OF_RTL_BIT) == list(range(56)), "table must be a permutation"

RTL_BIT_OF_MODEL_BIT = [0] * 56
for _rtl, _model in enumerate(MODEL_BIT_OF_RTL_BIT):
    RTL_BIT_OF_MODEL_BIT[_model] = _rtl


def rtl_key_to_model_key(key: int) -> int:
    """Key as permutation_network.vhd reads it -> key as golden_model.py reads it."""
    out = 0
    for rtl_bit in range(56):
        if (key >> rtl_bit) & 1:
            out |= 1 << MODEL_BIT_OF_RTL_BIT[rtl_bit]
    return out


def model_key_to_rtl_key(key: int) -> int:
    """Key as golden_model.py reads it -> key as permutation_network.vhd reads it."""
    out = 0
    for model_bit in range(56):
        if (key >> model_bit) & 1:
            out |= 1 << RTL_BIT_OF_MODEL_BIT[model_bit]
    return out


if __name__ == "__main__":
    import random
    rng = random.Random(0)
    for _ in range(10000):
        k = rng.getrandbits(56)
        assert model_key_to_rtl_key(rtl_key_to_model_key(k)) == k
    print("round trip ok on 10000 keys")
