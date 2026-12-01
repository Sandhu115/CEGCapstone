# Verification Log — Beneš Permutation Network

Michael Nuwayo · verification · CEG4912/4913 AMTD memory controller
Last updated: 2026-11-29

Running record of verification work, kept so the presentation and demo can be
written from it. Each claim is tagged with how strongly it is backed:

- **[HW]** confirmed against the real VHDL in cocotb under GHDL
- **[MODEL]** confirmed in a Python model only — not yet run against hardware
- **[OPEN]** not yet done

---

## 1. What this role does

The permutation network turns a logical address into a physical one. If it is
wrong, the Rowhammer defence silently does less than we claim — the memory
controller still works, nothing crashes, and the weakness is invisible from the
outside. Verification is how we know the scrambling is as strong as the design
says.

Method: a **golden model** (an independent Python implementation of what the
design should do) driven side by side with the RTL in cocotb. Same inputs to
both, compare outputs. The model is derived from the design decisions, never by
reading the VHDL — otherwise a bug gets reproduced on both sides and the test
agrees with itself.

---

## 2. Faults found in the original network

Against `permutation_network.vhd` at commit `37d5e5d`.

### 2.1 The two address halves never mixed — [HW]

Measured reachability, meaning which physical positions each logical bit could
ever reach, over random keys:

```
logical bits  8-15  ->  physical  8-11, 16-19   (8 positions, not 16)
logical bits 16-23  ->  physical 12-15, 20-23   (8 positions, not 16)
```

Two sealed groups of 8. A bit could never cross between them, for any key.

Consequence, as a number:

| | Reachable address layouts |
|---|---|
| Design intends (16!) | 2.1 x 10^13 |
| Actually reachable (8! x 8!) | 1.6 x 10^9 |

A **12,870x reduction** in the defence's key space. That factor is exactly
C(16,8) — the choices the network was structurally unable to make.

### 2.2 Stage 0 was redundant — [HW]

8 of the 56 key bits had no effect on the output for any input. The RNG was
feeding entropy into switches that could not change anything.

### 2.3 Measured stage pairing was not a Beneš — [HW]

Each stage swaps wires that differ in one index bit. A rearrangeable 16x16
Beneš requires the sequence `0 1 2 3 2 1 0`. Measured: `0 0 1 2 1 2 0`.
Findings 2.1 and 2.2 are both consequences of this.

### 2.4 The `reversal` path was not an inverse — [HW]

`double_permutation_network.vhd` with `reversal` asserted failed to undo the
forward permutation for **0 of 500 keys tested**. It never worked, for any key.

### 2.5 First churn ran on an all-zero key — [HW]

Read directly out of the DUT: after the first churn, `key_1 = 0x00000000000000`.
Key zero is the identity permutation, so the first re-randomisation moved
nothing.

---

## 3. The fix, independently re-verified

Ben rewrote the network in commit `85dc430` (2026-11-22).

Re-verified by probing the hardware, not by reading it: with key = 0 the network
is the identity, so flipping exactly one key bit produces a single transposition
— and that transposition is precisely the wire pair that bit controls. All 56
bits probed.

| Check | Before | After |
|---|---|---|
| Stage pairing pattern | `0 0 1 2 1 2 0` | `0 1 2 3 2 1 0` — correct [HW] |
| Dead key bits | 8 of 56 | none [HW] |
| Wires reaching all 16 positions | 0 of 16 | 16 of 16 [HW] |
| Reachable layouts | 1.6 x 10^9 | 2.1 x 10^13 |

---

## 4. The inverse is free — [HW] (2026-12-01)

The corrected network is a palindrome: its stage pairing pattern is
`0 1 2 3 2 1 0`, identical read forwards or backwards. Running a Beneš in
reverse gives the inverse permutation, and because the pattern is symmetric the
reversed network is wired the same as the forward one. The only thing left to
undo is which key byte drives which stage:

```
stage:  0  1  2  3  4  5  6
key:    K0 K1 K2 K3 K4 K5 K6
rev:    K6 K5 K4 K3 K2 K1 K0
```

So the same instance inverts itself when the key's seven 8-bit chunks are fed
in the opposite order. Verified on the RTL by `tb/test_inverse.py`, 5/5:

| Test | Result |
|---|---|
| IN-01 fixed addresses round trip | PASS |
| IN-02 **all 65,536 block indices round trip**, one key | PASS |
| IN-03 50 random keys x 200 random addresses | PASS |
| IN-04 reversed key is the **exact inverse permutation**, 25 keys | PASS |
| IN-05 negative control: the same key twice must NOT undo it | PASS, 0/300 |

IN-04 is the one that carries it. A round trip alone could pass if the network
were doing something odd that happened to cancel out, so IN-04 reads the
permutation directly — it sends all 16 one-hot block indices through, which says
where every bit lands, then checks the reversed key returns each to its origin.
It also asserts a one-hot input stays one-hot, catching the network not being a
bit permutation at all.

IN-05 is why the rest means anything: applying the same key twice returned the
original on **0 of 300** attempts, so the chunk reversal is unambiguously what
is doing the work.

**Why it matters:** churn needs the inverse to map physical addresses back to
logical ones. It does not have to be built. One component removed from the
design, found by testing rather than by design review.

Run it with:

```
cd vhdl-sim && python3 tb/run_inverse.py
```

---

## 5. Integration with the system simulation

Brenden's `vhdl-sim/` runs 15 tests and an attack simulation against
`amtd_benes_stub.vhd`, a **placeholder** Beneš rather than the team's hardware.
The demo currently proves the concept, not the RTL. Replacing the stub makes the
demo run on real hardware.

### 5.1 Key remap — DONE [HW] (2026-11-29)

The stub and Ben's network are the **same topology** (both measured
`0 1 2 3 2 1 0`) but they number the key differently:

- stage order is reversed — Ben's stage 0 is `key(7:0)`, the stub's is `key(55:48)`
- within stages 1 to 5, the switch numbering also differs

So the golden model did not need rewriting, only a 56-bit key translation:
`vhdl-sim/tb/key_remap.py`.

Verified by `vhdl-sim/tb/test_permutation_remap.py`, 5/5 passing in 3.7 s:

| Test | Result |
|---|---|
| PR-01 key = 0 is the identity | PASS |
| PR-02 Base[31:24] / Offset[7:0] pass through, 200 random keys | PASS |
| PR-03 **exhaustive: all 65,536 block indices** | PASS |
| PR-04 20 random keys x 400 random addresses | PASS |
| PR-05 negative control, model must FAIL without the remap | PASS, disagrees 299/300 |

PR-05 is what makes the rest mean something: without the translation the model
is wrong on essentially every key, so PR-03 and PR-04 are not passing by
accident.

Run it with:

```
source ~/amtd-tests/.venv/bin/activate
cd vhdl-sim && python3 tb/run_permutation_remap.py
```

### 5.2 Component swap — DONE [HW] (2026-12-01)

The stub is out of the design. `benes_addr32.vhd` now instantiates
`permutation_network`; `REQUEST_PATH_SRC` in `test_runner.py` builds
`switch.vhd` and `permutation_network.vhd` from the repo root instead.

`benes_addr32.vhd` collapsed to a six-line adapter, because Ben's network
already takes a 32-bit address, windows 21:6 itself and passes Base and Offset
through. The old `pass_reg` is gone with it.

The remap moved **inside** `golden_model.stage_keys()`. Eight call sites across
four files used the model, so translating at each one was a bug waiting to
happen; now every caller just passes a key in the RTL's format.

Two consequences, both real:

1. **Timing.** The stub registered its output (1 clock); the real network is
   combinational. `flag_table`'s `REGISTERED_READ` is therefore `false`, so the
   Mov flag and the two candidate addresses still reach the mux together. The
   mismatch is what breaks, not the delay: both at 0 cycles is fine, both at 1
   is fine, one of each is not.
2. **The Mov flag now applies immediately.** A flag written on cycle 7's edge
   used to be visible on cycle 8. It is now visible on cycle 7. This is the
   safer order: the churn engine sets Mov only once a block's data has been
   copied, so the old behaviour left a one-cycle window where the CPU was still
   sent to an address the churn engine may already have erased.

`amtd_benes_stub.vhd` stays in the repo as a mutation-test target
(`INJECT_BUG`), just not wired into the design.

### 5.3 Full suite on real hardware — 15/15 [HW] (2026-12-01)

```
15 passed in 71.13s
```

Everything, including `test_attack_simulation` and `test_demo_waveform`. Two
tests needed their expectations corrected, both because they encoded the
placeholder's 1-cycle latency rather than anything about correctness:

| Test | Was | Now |
|---|---|---|
| `test_latency_one_per_cycle` | answer 1 cycle later | answer in the same cycle |
| `test_demo_waveform` | Mov visible at cycle 8 | Mov visible at cycle 7 |

`results/attack_results.md` and `results/demo_waveform.txt` were regenerated by
this run, so their numbers now come from the team's RTL rather than a
placeholder. The attack file states it itself: every address went through the
VHDL (KeyGen, KeyStorage, Flag Table, Beneš x2, Mux) and matched the golden
model.

---

### 5.4 Do the tests actually catch bugs? — [HW] (2026-12-01)

Every test in this repo reports PASS. That is worth nothing unless FAIL is
reachable: a comparison that cannot fail proves nothing however many inputs it
sweeps. `amtd_benes_stub.vhd` carries an `INJECT_BUG` generic for exactly this,
and until now nothing in the repo had ever built with it.

`tb/test_mutation.py` builds the stub three times and runs the same
golden-model comparison against each, inverting its assertion when a fault is
planted — finding a mismatch becomes the pass condition.

| Build | Fault | Disagreed with the model | Verdict |
|---|---|---|---|
| `INJECT_BUG=0` | none | 0 / 2000 (0%) | agrees, as it must |
| `INJECT_BUG=1` | stage 3 stuck straight | 1808 / 2000 (90%) | **caught** |
| `INJECT_BUG=2` | output bit 0 stuck at 0 | caught | **caught** |

Bug 1 is the one that matters. A dead stage is invisible from outside: the
network still permutes, still looks random, still round trips. It is the same
class of fault as the mis-wired stages found in the original network, so this
is not an artificial exercise — it asks whether the method would have caught
the real bug.

**The 90% is the interesting number.** A dead stage only reveals itself when
the two wires it should have crossed are carrying different bits, so roughly
one random test case in ten does not expose it. A single hand-picked test would
have had a 1-in-10 chance of passing against broken hardware. That is the
argument for exhaustive sweeps, in one figure.

Run it with:

```
cd vhdl-sim && python3 tb/run_mutation.py
```

---

## 6. Known limitation worth stating out loud

The network permutes **bit positions**, which makes it a linear map on the
address. Two consequences hold for *every* key:

- Hamming weight is preserved, so `0x0000` and `0xFFFF` are fixed points
- addresses differing in one bit still differ in one bit after permutation, so
  **physical adjacency is preserved**

An attacker who hammers the 16 one-bit neighbours of a victim address lands on a
physically adjacent row with probability 1, regardless of key. Address
scrambling alone does not stop a double-sided attack; the defence rests on
**churn rate**, re-randomising before enough hammers accumulate.

### Confirmed in simulation on the real RTL — [HW] (2026-12-01)

From `results/attack_results.md`, regenerated through Ben's network:

| Configuration | Victim flipped |
|---|---|
| one-bit neighbours, fixed key #1 | **YES**, at access 15,998 |
| one-bit neighbours, fixed key #2 | **YES**, at access 15,988 |
| one-bit neighbours, churn every 10,000 | no |

The attacker never reads the victim and never needs the key — two keys out of
two fell. Churn is what stopped it. So this is no longer a limitation argued
from the maths; it is a measured result on the team's hardware, with the
mitigation measured alongside it.

For the ordinary double-sided attack the same file gives the boundary: with a
new key at least every 1,900 accesses, no block flips at all. That is roughly
2 x TRH, because each of the two aggressors gets half the reads.

Stating all of this is a strength, not a weakness. It shows the threat model is
understood and sets up next semester's work.

---

## 7. Open items

| Item | Status |
|---|---|
| Rearrangeability proof (routing algorithm) | [OPEN] — not started |
| Read-during-churn correctness (CM-06) | [OPEN] — mid-churn reads return another block's data |
| Flag table has no write strobe | [OPEN] — the churn engine's `flag_we` has nowhere to connect |
| Component swap (5.2) | DONE 2026-12-01 |
| Bit window 23:8 vs 21:6 | DONE — 21:6, 64-byte blocks |
| Confirm the free inverse on hardware | DONE 2026-12-01 — 5/5, section 4 |
| Exercise `INJECT_BUG` | DONE 2026-12-01 — both faults caught, section 5.4 |

Everything testable without the arbiter and the RAM is now done. What remains
open is either someone else's component, a decision for the team, or a proof
rather than a test.

### What blocks a real top level

The arbiter and the RAM are not in the simulation at all. Before they can be,
the team has to agree on numbers that currently disagree three ways:

| | arbiter | churn engine | request path |
|---|---|---|---|
| row address | 8 bits | 16 bits | — |
| block index | 4 bits | 3 bits | 16 bits (flat) |
| data width | 512 | 32 | — |

Also outstanding:

- **Shape.** The request path emits one flat 32-bit address; the arbiter wants
  row and block-within-row as separate ports. Nobody has defined the split.
- **No request signal.** `request_path` has no `cpu_req` or valid output, which
  the arbiter needs in order to know a request exists.
- **No data lane.** Nothing takes the 32-bit word back from RAM and selects a
  byte using address bits 1:0, and nothing drives byte enables on writes.
- **`amtd_ram.vhd` is one bit short.** 2^16 rows x 16 words = 2^20 words, so a
  word address needs 20 bits; the entity declares `ADDR_BITS = 19`.
- `churn_engine.vhd` still comments `Matches 16-bit Benes window [23:8]`, stale
  since the window moved to 21:6.

Timing, at least, is settled. The arbiter latches `cpu_row_addr` on the same
clock edge it sees `cpu_req`, so the combinational request path is exactly what
it wants and `REGISTERED_READ` should stay `false`.

---

## 8. Evidence collected

What exists, what each item actually proves, and what is still missing.

### Screenshots

| Evidence | What it proves |
|---|---|
| Permutation network 5/5, `PR-02 Base[31:22] and Offset[5:0]`, `PR-03 65536 block indices match` | The network is correct at the shipped window, exhaustively |
| The same run FAILING with the remap bypassed, `DUT 0x... != model 0x...` | The test detects a wrong network. Pairs with the above |
| GHDL command line listing `switch.vhd` and `permutation_network.vhd` | The simulation builds the real RTL, not the placeholder |
| Request path 5/6 with the latency failure and its two mismatched addresses | The swap landed; the one failure was a stale latency assumption |
| Full suite `15 passed`, verbose, all names visible | Everything green on real hardware, attack simulation included |
| GTKWave: `mov` flips, `physaddress` jumps `0000B240` -> `00032440` | The defence working, visibly, in one frame |
| Inverse test 5/5, `IN-04 exact inverse permutation`, `IN-05 0/300` | The inverse is free, and the test could have failed |
| Mutation summary: all three builds as expected | The tests catch planted faults — a PASS means something |

The GTKWave frame carries a second point for free: at its right edge the next
block's physical address is `0010B240` against the victim's `0000B240`. Two
logical neighbours, physical addresses one bit apart — the adjacency limitation
visible in the same picture that shows the defence working.

### Generated files (paste as text, do not screenshot)

| File | Contents |
|---|---|
| `vhdl-sim/results/attack_results.md` | The full attack table, regenerated through the real RTL |
| `vhdl-sim/results/demo_waveform.txt` | The cycle-by-cycle OLD -> NEW table as markdown |
| `vhdl-sim/sim_build/demo_wave/request_path.ghw` | The waveform itself, for GTKWave |

### Gaps

- **No captured "before" run.** The faults in section 2 were measured on the
  original network and are recorded here as numbers, but there is no saved
  terminal output of them failing. The old network is still in git history at
  `37d5e5d`, so a before/after pair could be regenerated if one is wanted.
- **The reachability table in section 2.1 is not a graphic yet.** It is the
  single best slide and currently exists only as text.

---

## 9. Presentation material

Ready-to-use lines, strongest first.

1. **"We found the permutation network could only reach 1 in 12,870 of its
   intended address layouts — and we found it before it shipped."** Needs the
   before/after reachability table from section 2.1. This is the single best
   slide.
2. **"Exhaustively verified across all 65,536 inputs."** Section 5.1. Stronger
   than "we tested it", and it is literally true.
3. **"My tests can fail, and I proved it."** Section 5.4. Two faults planted in
   hardware, both caught — and the subtle one slipped past one random test case
   in ten, which is the argument for sweeping every input rather than picking a
   few. Plus the negative controls, PR-05 and IN-05, whose whole job is to fail
   if the others are passing for the wrong reason. This is what separates
   verification from running scripts.
4. **"Verification found a design simplification, not just a bug."** Section 4 —
   the inverse is free, confirmed on hardware, so a whole component does not
   need to be built. Protect this line if running short.
5. **"The demo now runs on our real hardware, not a placeholder."** Section 5.
   Done — 15/15, attack simulation included. The screenshot of the GHDL command
   line compiling `permutation_network.vhd` is the proof, and the attack results
   file states it in its own header.
6. **"Here is what address scrambling cannot do — and we measured it."**
   Section 6. Two fixed keys out of two fell to an attacker who never reads the
   victim and never learns the key; churn stopped it. Threat-model awareness
   backed by numbers from our own RTL, and the handoff into next semester.
7. **"Here is exactly what has to be agreed before a top level exists."**
   Section 7. Three components, three different address widths, no request
   signal and no data lane. Knowing precisely what is missing is itself a
   result, and it is the natural lead-in to next semester's plan.

### Suggested 5-minute structure

| Time | Content |
|---|---|
| 0:00-0:45 | Role and method: how do you know the hardware is right? |
| 0:45-2:30 | What was found — section 2, with the before/after table |
| 2:30-3:30 | The fix re-verified, plus the free inverse — sections 3 and 4 |
| 3:30-4:15 | Integration — section 5 |
| 4:15-5:00 | What is not solved — sections 6 and 7 — and next semester |
