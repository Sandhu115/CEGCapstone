"""Pure-Python checks of the churn reference model (testbenches/cocotb/churn_model.py). No simulator.

CM-01  Data integrity at EVERY step of a full churn (8-bit index, 256 blocks, 5 key pairs):
       every logical block reads back its own data, from RAM or from the buffer
CM-02  At every step, blocks NOT in a buffer map to distinct physical blocks
CM-03  At most 2 blocks are ever in the buffers (Michael's two-buffer design is enough)
CM-04  End of churn: every block moved, buffers empty, RAM = the NEW layout,
       one read + one write per block that actually moves
CM-05  Full prototype size (16-bit index, 65,536 blocks): end state correct,
       longest chain <= 140 (bounded because Beneš permutes bit positions)
CM-06  WHY Buff MUST BE WIRED: ignoring Buff returns the wrong block's data
       at some point during every churn
"""

import random

import golden_model as gm
from churn_model import ChurnModel


def key_pairs(n, count, seed):
    rng = random.Random(seed)
    kb = gm.key_bits(n)
    return [(rng.getrandbits(kb) | 1, rng.getrandbits(kb) | 1) for _ in range(count)]


def test_integrity_every_step_8bit():
    """CM-01, CM-02, CM-03"""
    for old_k, new_k in key_pairs(8, 5, 1):
        m = ChurnModel(8, old_k, new_k)
        for step_no, _ in enumerate(m.steps()):
            assert m.integrity_ok(), f"data lost/mixed at step {step_no}"
            assert m.unbuffered_one_to_one(), f"two unbuffered blocks collide at step {step_no}"
        assert m.max_buffered <= 2


def test_end_state_8bit():
    """CM-04"""
    for old_k, new_k in key_pairs(8, 5, 2):
        m = ChurnModel(8, old_k, new_k).run()
        moving = sum(1 for L in range(m.N) if m.p_old[L] != m.p_new[L])
        assert all(m.mov) and not any(m.buff) and not m.buffer
        assert all(m.ram[m.p_new[L]] == L for L in range(m.N))
        assert m.reads == m.writes == moving


def test_full_size_16bit():
    """CM-05"""
    old_k, new_k = key_pairs(16, 1, 5)[0]
    m = ChurnModel(16, old_k, new_k).run()
    assert all(m.mov) and not m.buffer
    assert all(m.ram[m.p_new[L]] == L for L in range(m.N))
    assert max(m.chain_lengths) <= 140
    print(f"\nCM-05: {m.N} blocks, {len(m.chain_lengths)} chains, longest {max(m.chain_lengths)}, "
          f"{m.reads} reads + {m.writes} writes, max {m.max_buffered} blocks buffered")


def test_buff_flag_is_needed():
    """CM-06"""
    for old_k, new_k in key_pairs(8, 5, 6):
        m = ChurnModel(8, old_k, new_k)
        wrong = 0
        for _ in m.steps():
            for L in range(m.N):
                if m.buff[L] and m.read_ignoring_buff(L) != L:
                    wrong += 1
        assert wrong > 0, "expected ignoring Buff to return wrong data at some step"
