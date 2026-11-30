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

## 4. The inverse is free — [MODEL]

The corrected network is palindromic, so running it with the key's seven 8-bit
stage chunks reversed gives the exact inverse permutation.

- chunk-reversed key equals the true inverse: **3000 of 3000 keys**
- address round trips, `f_inv(f(x)) == x`: **2000 of 2000**

Why it matters: churn needs the inverse to map old physical addresses back. If
this holds on hardware, no separate inverse network has to be built — one
component removed from the design.

Still to do: confirm on the real VHDL in cocotb. The numbers above come from a
Python model of the network, not from GHDL.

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

### 5.2 Component swap — NEXT [OPEN]

Replace the stub with the real network. Two lines:

- `vhdl-sim/rtl/benes_addr32.vhd:36` — `work.amtd_benes_stub` becomes `work.permutation_network`
- `vhdl-sim/tb/test_runner.py:105` — the `REQUEST_PATH_SRC` build list

Two real differences to settle while doing it:

1. **Timing.** The stub registers its output (1 clock). Ben's network is
   combinational. `benes_addr32.vhd` has a `pass_reg` compensating for the
   stub's latency. Brenden already has `test_flag_table_combinational`
   ("0-cycle read ... for a combinational Beneš network"), so that path is
   prepared.
2. **Bit window.** Ben's RTL permutes `logical_address(23 downto 8)` (256-byte
   blocks). The sim models `Addr[21:6]` (64-byte blocks, team decision
   2026-11-12). These disagree and the team has to pick one.

Only three of Brenden's tests depend on the key mapping and will need the remap
applied: `test_request_path`, `test_demo_wave`, `test_attack`.

Keep `amtd_benes_stub.vhd` in the repo after the swap — its `INJECT_BUG`
generic is a mutation tester.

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

Stating this is a strength, not a weakness. It shows the threat model is
understood and sets up next semester's work.

---

## 7. Open items

| Item | Status |
|---|---|
| Confirm the free inverse on hardware | [OPEN] — model only so far |
| Component swap (5.2) | [OPEN] — next task |
| Exercise `INJECT_BUG` to prove the tests catch bugs | [OPEN] — never built with 1 or 2 anywhere in the repo |
| Rearrangeability proof (routing algorithm) | [OPEN] — not started |
| Read-during-churn correctness (Brenden's CM-06) | [OPEN] — mid-churn reads return another block's data |
| Bit window 23:8 vs 21:6 | [OPEN] — team decision needed |
| Flag table has no write strobe | [OPEN] — the churn engine's `flag_we` has nowhere to connect |

---

## 8. Presentation material

Ready-to-use lines, strongest first.

1. **"We found the permutation network could only reach 1 in 12,870 of its
   intended address layouts — and we found it before it shipped."** Needs the
   before/after reachability table from section 2.1. This is the single best
   slide.
2. **"Exhaustively verified across all 65,536 inputs."** Section 5.1. Stronger
   than "we tested it", and it is literally true.
3. **"My tests can fail."** PR-05, a test whose job is to prove the others are
   not passing for the wrong reason. This is what separates verification from
   running scripts.
4. **"Verification found a design simplification, not just a bug."** Section 4 —
   the free inverse removes a component. Protect this line if running short.
5. **"The demo now runs on our real hardware, not a placeholder."** Section 5,
   once the swap lands.
6. **"Here is what address scrambling cannot do."** Section 6 — threat-model
   awareness, and the handoff into next semester.

### Suggested 5-minute structure

| Time | Content |
|---|---|
| 0:00-0:45 | Role and method: how do you know the hardware is right? |
| 0:45-2:30 | What was found — section 2, with the before/after table |
| 2:30-3:30 | The fix re-verified, plus the free inverse — sections 3 and 4 |
| 3:30-4:15 | Integration — section 5 |
| 4:15-5:00 | What is not solved — sections 6 and 7 — and next semester |
