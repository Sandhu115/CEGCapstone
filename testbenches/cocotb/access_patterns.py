"""Access-pattern STIMULUS for the testbench (lists of LOGICAL block numbers).

These only generate numbers fed into our simulation of the controller and the
disturbance model. They do not touch any real memory. They describe the access
patterns that the threat model (KAN-18) and the scenarios (KAN-25) say AMTD must
withstand, plus the normal ("benign") workload that must never be disturbed.
"""

from __future__ import annotations

import random


def double_sided(victim: int, accesses: int, num_blocks: int):
    """S1-S4: alternate the two LOGICAL neighbours of `victim` (what a targeted pattern
    would pick if it assumed logical neighbours are physical neighbours)."""
    a, b = (victim - 1) % num_blocks, (victim + 1) % num_blocks
    for i in range(accesses):
        yield a if i % 2 == 0 else b


def single_sided(aggressor: int, accesses: int, num_blocks: int, seed: int = 1):
    """S6: one row repeatedly, interleaved with a random far row (as the scenario defines)."""
    rng = random.Random(seed)
    for i in range(accesses):
        yield aggressor if i % 2 == 0 else rng.randrange(num_blocks)


def benign_uniform(accesses: int, num_blocks: int, seed: int = 2):
    """S5: a normal program, modelled as uniformly spread reads."""
    rng = random.Random(seed)
    for _ in range(accesses):
        yield rng.randrange(num_blocks)
