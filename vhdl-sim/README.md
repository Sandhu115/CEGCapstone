# vhdl-sim — AMTD components + GHDL/cocotb tests (CEG4912 Group 3)

Brenden's component work for the **Nov 25 system diagram**: the small parts Ben asked for,
the reworked RAM, a request-path integration test, and a reference model of the churn.
Everything is self-checking under GHDL + cocotb.

| Part (diagram name) | File | Tests |
|---|---|---|
| RAM | `rtl/amtd_ram.vhd` | `tb/test_ram.py` (RAM-01..09) |
| Old/New Mux (n-bit 2:1 mux) | `rtl/nbit_mux2.vhd` | `tb/test_mux.py` (MX-01..03) |
| KeyStorage (Old \| New) | `rtl/key_storage.vhd` | `tb/test_key_storage.py` (KS-01..07) |
| KeyGen | `rtl/key_gen.vhd` | `tb/test_key_gen.py` (KG-01..09) |
| Flag Table | `rtl/flag_table.vhd` | `tb/test_flag_table.py` (FT-01..08) |
| Request path = Flag Table + Beneš Old + Beneš New + Mux | `rtl/request_path.vhd`, `rtl/benes_addr32.vhd` | `tb/test_request_path.py` (RP-01..07) |
| Churn reference model (Python, cycle following) | `tb/churn_model.py` | `tb/test_churn_model.py` (CM-01..06) |
| **Attack simulation**: KeyGen + KeyStorage + request path, attacked | `rtl/amtd_sim_top.vhd` | `tb/test_attack.py` → `results/attack_results.md`, `results/attack_trace.json` → `visualizer/index.html` |

`rtl/amtd_benes_stub.vhd` is the testbench's **placeholder** Beneš network (from `amtd-tb`).
Ben's real one is `permutation_network.vhd` in the repo root; see "Notes for integrating with the repo"
below before swapping it into `rtl/benes_addr32.vhd` (bit window, latency and key order differ).
The Nov 12 RAM (512-bit blocks, OE) stays on Brenden's laptop in `rtl/old/`; it isn't in the repo because
its entity is also called `amtd_ram`.

## Run it

First time: `bash setup_ghdl_cocotb.sh` from this folder in WSL (Ubuntu). It installs GHDL + cocotb and
copies the folder to `~/vhdl-sim` (no spaces in the path, faster than OneDrive).
After that:
```bash
cd ~/vhdl-sim && source .venv/bin/activate && unset PYTHONPATH
pytest -v                     # 15 passed, ~30 s (about 2 min on Brenden's laptop)
pytest -v -s -k churn_model   # also prints the churn statistics
gtkwave sim_build/demo_wave/request_path.ghw demo_wave.gtkw &   # demo: one block moves OLD -> NEW key
```
Other waveforms: `sim_build/ram_fpga/`, `key_storage/`, `key_gen/`, `flags_reg/`.

## Demo waveform (for slides and the Dec 7 demo)

`pytest -v -s -k demo` runs ~20 clock cycles on the request path and prints a table; `demo_wave.gtkw` opens the
waveform with the right signals already loaded. Program reads block 0x1234 (`programaddress` 00048D00):
`physaddress` = `old_addr` while `mov` = 0; one cycle after the churn's `setflags` pulse, `mov` = 1 and
`physaddress` = `new_addr`. Then block 0x1235 (not moved) goes back to the old key.

## Attack simulation (Nov 25)

`pytest -v -s -k attack` runs a **simulated** Rowhammer attack through the real VHDL and prints a results table;
the same table is saved to `results/attack_results.md`.

- **What's real:** every address the attacker uses goes through KeyGen, KeyStorage, the Flag Table, both Beneš
  networks and the Old/New Mux, and is checked against the golden model on every access.
- **What's emulated (Python):** the attacker's access pattern, the DRAM's disturbance (`tb/disturbance_v2.py`,
  TRH 1,000 scaled) and the memory contents (random filler bytes). No real memory is hammered: block RAM can't be.
- **The attacker** only ever reads its own blocks and never the victim. Success = a bit of the victim's data flips.
- **Simplification:** the test plays the Churn Engine, and a churn is instant (end state: every block moved).
  Ben's Churn Engine replaces that step when it exists.

| Run | What it shows |
|---|---|
| C0 no AMTD | Double-sided attack flips the victim at access 1,000 (= TRH) |
| S5 normal program | Ordinary traffic causes no flips |
| C1 fixed key ×5 | Victim usually missed (hit under 1 of 5 keys), but other blocks still flip |
| C2 churn every P | No flips at all when P ≤ 1,900 (about 2 × TRH); flips again at 2,100 and 3,000 |
| A2 one-bit neighbours | **Finding:** a fixed key never protects the victim from an attacker who reads its 16 one-bit neighbours: one of them always lands next to it, whatever the key (checked for 500/500 random keys). Churn faster than 16 × TRH stops it. |

Also noticed: KeyGen keys taken a few cycles apart are shifted copies of each other (it's an LFSR), so they give
similar permutations. Churns are millions of cycles apart in practice, but it's one more reason to feed a real TRNG
into `EntropyIn` on the FPGA.

Fix (Nov 26): the A2 summary line used to quote the first flip of *any* row (7,999 and 15,985). The table's
"Victim flipped" column now gives the victim's own flip time (15,986 and 15,993) and the summary uses it. The
conclusion is unchanged.

## Attack visualizer (Nov 26)

`visualizer/index.html` replays the attack test as an animation. Double-click it, or use the claude.ai artifact
"AMTD attack replay". Two panels side by side (for example No AMTD vs churn every 1,900), each showing:

- a map of all 65,536 rows: heat = disturbance, white ring = victim, blue squares = rows the attacker reads,
  red X = a row that flipped, dashed trails = where blocks moved at a churn;
- close-ups of the 5 rows around the victim and around the busiest attacker row, as % of TRH;
- counters (accesses, key changes, rows flipped, victim data intact/corrupted) and a sentence on what's happening.

The test writes the data: `results/attack_trace.json` (for the page's Load button) and `results/attack_trace.js`
(copy it next to `index.html` so the page opens with your run, offline). Every frame is the real test state:
the victim's and attacker's physical rows come from the VHDL key, and the heat is `disturbance_v2.py`'s count.

## The parts, as built

**RAM** (diagram: Address 19, DataIn 32, Write Enable, Dout 32, OutValid). Word-addressed.
Write on the edge when `WriteEnable = 1`; read when `ReadEnable = 1` (not on the diagram, defaults to 1).
`Dout` + `OutValid` one cycle after a read; `OutValid` is 0 after writes and idle cycles.
`MEM_BITS` sets how much is really stored: 19 = 2 MB (sim only) → use 17 on an Artix-7 100T, 15 on a 35T.

**Old/New Mux**: `Sel = Mov`: 0 → A (Old Beneš), 1 → B (New Beneš). Combinational, generic width `N`.

**KeyStorage**: `Shift` (= KeyGen's NewKey) does Old ← New, New ← KeyIn. Reset → both 0
(zero key = no scrambling, so Old and New agree until the first churn).

**KeyStorage** (detail): one clock edge with `Shift = 1` moves the **whole 56-bit key at once** (parallel,
not 1 bit per clock): Old gets all 56 bits of New, New gets all 56 bits of KeyIn. KS-06 walks a single 1
through all 56 bit positions to prove every bit lands in the same position. `Shift` is a level-sensitive
enable, so held high for 2 edges it shifts twice (KS-07); KeyGen's one-cycle `NewKey` pulse is what
guarantees exactly one shift per churn. Synthesizes to 112 flip-flops (2 × 56).

**KeyGen**: 56-bit maximal LFSR (taps 56, 55, 35, 34) stepping every cycle; the rising edge of `Gen`
(StartChurn) captures it as `Key` and pulses `NewKey` for one cycle. Never all zeros. `EntropyIn`
(defaults to 0) is the hook for a real ring-oscillator TRNG on the FPGA.
*Honest limit:* without a TRNG on `EntropyIn`, the keys are pseudo-random.

**Flag Table**: 2 bits per logical block, `Mov` and `Buff`, 65,536 blocks. Read by `ProgramAddress`
(block index = bits 21..6), 1-cycle registered read so `Mov` reaches the mux in step with the
registered Beneš outputs (`REGISTERED_READ => false` for a combinational Beneš). Written by the
churn through `Addr` + `SetFlags` + `MovIn`/`BuffIn`. `Epoch` input = Michael's "flags never need
clearing" trick: flip it at the start of each churn and every block reads "not moved" again.

## What the tests found (for the team)

1. **`Buff` must be wired, not left dangling.** Mid-churn, the block in the move buffer still maps
   (with the old key) to a slot the churn has already filled with another block. Reading RAM for it
   returns the *other* block's data (CM-06 shows this happens in every churn). The Arbiter must stall
   or serve from the buffer when `Buff = 1`. On the diagram, Buff isn't connected.
2. **RAM size vs Beneš size don't match.** The Beneš scrambles a 16-bit block index; with 64-byte
   blocks that spans 65,536 × 64 B = **4 MB = 20 word-address bits**. The RAM address on the diagram
   is **19 bits (2 MB)**. If the Arbiter drops the top bit, two logical blocks can land on the same
   word. Either the RAM address needs 20 bits, or the index has to shrink. A Beneš network needs a
   power-of-two number of lines, so the next size down is an 8-bit index (256 blocks, 16 KB, 20-bit key),
   not 15 bits. 4 MB also doesn't fit in Artix-7 block RAM, so an FPGA build needs the board's external
   DRAM or the smaller index.
3. **KeyGen must react to the edge of StartChurn**, not its level, or a StartChurn held high for
   several cycles shifts KeyStorage several times and loses the old key. Fixed in `key_gen.vhd` (KG-09).
4. **Churn facts for Ben** (from the model, 16-bit index): one full churn = 65,520 reads + 65,520 writes
   (16 blocks are fixed points); chains are short (longest 18 in the test run, never more than 140, because
   the Beneš permutes bit positions); never more than **2** blocks in buffers at once.
5. Flag Table write strobe: the diagram shows Addr + Mov + Buff going in but no write strobe. I added
   `SetFlags` as the strobe. Confirm with Ben.
6. **New key timing for the Churn Engine:** StartChurn sampled at edge *t* → KeyGen `NewKey` pulse after *t*
   → KeyStorage `NewKey` holds the new key after edge *t+1*. The Churn Engine must not use the "New" Beneš
   output until 2 edges after StartChurn (3 with a registered Beneš).
7. **Flag write vs CPU read in the same cycle:** the registered Flag Table read returns the OLD flags for
   that one cycle (FT-08, read-first like Xilinx block RAM). The Arbiter shouldn't grant a CPU request in the
   cycle right after the churn writes that block's flags, or the table should be switched to write-first.
8. **RAM `OutValid` without a read enable:** the diagram has no read enable, so `ReadEnable` defaults to 1
   and `OutValid` is high after every non-write cycle: it means "Dout = the word at last cycle's address",
   not "your read is done". Wire the Arbiter's RAM enable (Ben's `amtd_ram_arbiter` has `ram_en`) to
   `ReadEnable`, or have the Arbiter count the 1-cycle latency itself.
9. **The Epoch trick needs every block's Mov written in every churn**, including the 16 fixed points
   (blocks whose old and new slot are the same, so nothing moves). A block the churn skips keeps its old
   stored bit, and after the *next* Epoch flip it reads `Mov = 1` ("moved") before that churn has moved it,
   so it gets the new key's address while its data is still at the old one. `churn_model.py` marks fixed
   points as moved for this reason; the Churn Engine has to write `SetFlags` with `MovIn = 1` for them too.

## Notes for integrating with the repo (checked Nov 26 against `Sandhu115/CEGCapstone` main)

- **Reset convention.** Everything here uses `Greset` (active HIGH, synchronous), as on the diagram. Ben's
  `churn_engine`, `amtd_ram_arbiter`, `flag_table` and `n_bit_register` use `rst_n` (active LOW,
  asynchronous). In the top level, drive theirs with `rst_n <= not Greset`, or the team picks one style.
- **Beneš bit window.** Ben's `permutation_network.vhd` permutes **bits 23..8** (256-byte blocks), and
  `churn_engine.vhd` says the same. Everything in this folder, `toplevel_pkg.vhd` (`OFFSET_WIDTH = 6`) and the
  Nov 12 decision use **64-byte blocks, bits 21..6**. The team has to pick one. For 64-byte: in
  `permutation_network.vhd` use `logical_address(21 downto 6)` in and `physical_address(21 downto 6)` out,
  with 31..22 and 5..0 passed through. For 256-byte: set `OFFSET_BITS => 8` on the Flag Table here and
  `OFFSET_BITS = 8` in `tb/golden_model.py`.
- **Latency.** Ben's network is combinational; the stub here is registered (1 cycle). When swapping his in,
  remove the registers in `benes_addr32.vhd` and set `REGISTERED_READ => false` in `request_path.vhd`.
- **Key order / wiring.** Ben's stage 0 uses `key(7 downto 0)` and an unshuffle/shuffle layout; the stub and
  `golden_model.py` use `key(55 downto 48)` for stage 0 and distances 1,2,4,8,4,2,1. Same idea, different
  permutation for the same key, so `golden_model.py` needs a model of Ben's wiring before the request-path
  and attack tests can check his network.
- **Two `flag_table` entities.** Ben's root `flag_table.vhd` (Nov 22, row-based: `row_moved`, `block_moved`,
  `lowest_unchurned_row`) and this folder's (Nov 25 diagram: `Mov`/`Buff` per block, `ProgramAddress`) have the
  same entity name, so they can't be analysed into one `work` library together. The team needs to keep one.
- Ben's `mux2to1_nbit` (`d0`/`d1`/`sel`/`y`) does the same job as `nbit_mux2` (diagram names `A`/`B`/`Sel`/`Y`).
- `trng_sim_model.vhd` uses `ieee.math_real`, so it is simulation-only; `key_gen.vhd` is the synthesizable KeyGen.

## Do the tests catch bugs? (checked Nov 25 by breaking copies on purpose)

| Planted bug | Caught by |
|---|---|
| Mux: A and B swapped | MX-01, 02, 03 |
| KeyStorage: Old loads KeyIn instead of New | KS-02, 03, 04 |
| KeyStorage: shifts 1 bit per Shift instead of the whole 56-bit key (Nov 26) | KS-02, 03, 04, 06, 07 |
| KeyStorage: Old bit 55 not wired (Nov 26) | KS-04 (only by luck of the random keys), KS-06 |
| KeyStorage: New drops bit 0 (Nov 26) | KS-02, 04, 06 |
| KeyGen: wrong LFSR tap | KG-05 |
| KeyGen: no edge detect on Gen | KG-09 |
| Flag Table: Epoch ignored on read | FT-06 |
| Flag Table: block index from the wrong address bits | FT-02..08 |
| Request path: Old/New swapped at the mux | RP-02, 03, 06, 07 |
| Request path: flag read 1 cycle out of step with the Beneš | RP-06 |
| RAM: OutValid never set | RAM-02, 03, 05, 06, 08, 09 |
| RAM: OutValid stuck high | RAM-03, 06 |
| Request path: Old/New swapped (attack simulation) | attack test fails on its first access |

Reference runs: GHDL 4.1.0, cocotb 2.1.0, Python 3.13, Ubuntu 24.04 → **15 passed in ~25 s** (Nov 26, after the
KS-06/07 tests and the RAM fix). Brenden's laptop (Ubuntu 22.04, Python 3.10, GHDL 4.1 built from source), Nov 25:
**14 passed in 2:00** (before the demo test was added).

All VHDL is plain VHDL-93 and also compiles as VHDL-2008 (checked Nov 26 with `ghdl -a --std=93` and `--std=08`;
`amtd_ram.vhd` needed a named `DEPTH` constant for strict VHDL-93). Every part also synthesizes for Xilinx
7-series (Yosys `synth_xilinx` + GHDL plugin): Flag Table → 4 RAMB36, RAM with `MEM_BITS => 15` → 32 RAMB36
(fits an Artix-7 35T), KeyStorage → 112 FFs, KeyGen → 114 FFs, Mux → 32 LUTs.
