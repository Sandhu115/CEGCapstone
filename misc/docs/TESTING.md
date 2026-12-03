# Testing guide — AMTD components + GHDL/cocotb tests (CEG4912 Group 3)

(Until Dec 3 this was `vhdl-sim/README.md`; since the reorganization every path here is from the repo root.
The map of the repo is in the top-level `README.md`.)

Brenden's component work for the **Nov 25 system diagram**: the small parts Ben asked for,
the reworked RAM, a request-path integration test, and a reference model of the churn.
Everything is self-checking under GHDL + cocotb.

| Part (diagram name) | File | Tests |
|---|---|---|
| RAM | `components/memory/amtd_ram.vhd` | `testbenches/cocotb/test_ram.py` (RAM-01..09) |
| Old/New Mux (n-bit 2:1 mux) | `components/common/nbit_mux2.vhd` | `testbenches/cocotb/test_mux.py` (MX-01..03) |
| KeyStorage (Old \| New) | `components/key_generation/key_storage.vhd` | `testbenches/cocotb/test_key_storage.py` (KS-01..07) |
| KeyGen | `components/key_generation/key_gen.vhd` | `testbenches/cocotb/test_key_gen.py` (KG-01..09) |
| Flag Table | `junk/flag_table.vhd` | `testbenches/cocotb/test_flag_table.py` (FT-01..09) |
| **Churn Engine → Flag Table bridge** (Dec 3) | `components/flag_table/churn_flag_bridge.vhd` | `testbenches/cocotb/test_churn_flag_bridge.py` (BR-01..07) |
| Request path = Flag Table + Beneš Old + Beneš New + Mux | `top_level/request_path.vhd`, `components/address_permutation/benes_addr32.vhd` | `testbenches/cocotb/test_request_path.py` (RP-01..07) |
| Churn reference model (Python, cycle following) | `testbenches/cocotb/churn_model.py` | `testbenches/cocotb/test_churn_model.py` (CM-01..06) |
| **Attack simulation**: KeyGen + KeyStorage + request path, attacked | `top_level/amtd_sim_top.vhd` | `testbenches/cocotb/test_attack.py` → `results/attack_results.md`, `results/attack_trace.json` → `misc/demo/visualizer/index.html` |

| **Whole system** (Dec 1): every team block in one simulation | `top_level/amtd_system_top.vhd` | `testbenches/vhdl/system/tb_amtd_system.vhd` via `bash testbenches/scripts/run_system.sh` (DI-01, CE-02..05) → `misc/demo/visualizer/churn.html` |

Since Dec 1 the request path and the attack simulation use **Ben's real Beneš network**
(`permutation_network.vhd` + Michael's `switch.vhd`, straight from the repo root) inside `components/address_permutation/benes_addr32.vhd`.
`testbenches/cocotb/golden_model.py` models his wiring and was checked against his VHDL on 3,000 random keys and addresses
(0 mismatches). `components/address_permutation/amtd_benes_stub.vhd` is the old **placeholder** network, kept so the Nov 25 numbers can be
reproduced (`TEAM_BENES => false` in `benes_addr32.vhd` and `AMTD_BENES=stub pytest -v`).
The Nov 12 RAM (512-bit blocks, OE) stays on Brenden's laptop; it isn't in the repo because
its entity is also called `amtd_ram`.

## Address contract (team decision, Dec 2)

| Bits of the 32-bit byte address | Field | Width | Notes |
|---|---|---|---|
| 31:21 | Base | 11 | passes through |
| 20:5 | Index (line number) | 16 | the only bits the Beneš network permutes (56-bit key) |
| 4:2 | Block (which block in the line) | 3 | passes through |
| 1:0 | Byte (inside the 32-bit block) | 2 | passes through |

A block is 32 bits, a line is 8 blocks (32 bytes), 65,536 lines = 2 MB. **RAM word address = Index & Block =
bits 20:2 = 19 bits**, exactly what the Arbiter slices (`RAM_ADDR_WIDTH = 19`, `ADDR_LSB = 2`). The Flag Table keeps
one Mov/Buff pair per **block** (bits 20:2, 524,288 entries), because the Churn Engine moves a line one block at a
time. Since Michael's PR #2 (Dec 3) Ben's `permutation_network.vhd` permutes bits 20:5 itself and
`components/address_permutation/benes_addr32.vhd` is only a port adapter. Ben's engine packs its own addresses (row 23:8, block 2:0); the top
level repacks them, and rows going into or out of the network use 20:5 (see `INTEGRATION.md`).

## Dec 3: Ben's Churn Engine drives the Flag Table (`components/flag_table/churn_flag_bridge.vhd`)

Michael found that the Flag Table and Ben's Churn Engine could not be connected directly: the engine writes flags
at PHYSICAL places in its own address layout and needs three status inputs a flag table does not make, while the
table is indexed by the program's LOGICAL address. `churn_flag_bridge.vhd` connects them without changing either:
inverse Beneš for each flag event (Old⁻¹ for Buff, New⁻¹ for Mov), a physical "already read" bit per block for
`ram_blk_is_erased`, a row search for `lowest_unchurned_row` / `all_rows_churned` (the engine waits in s1 while it
moves), and the Flag Table's Epoch flipped with the next churn's key. The Flag Table gets a `WRITE_FIRST` generic:
with it off, the system test loses program writes (`bash testbenches/scripts/run_system.sh --read-first`: 7,291 wrong reads).
The whole-system test now uses the real Flag Table and the bridge (`FLAG_RTL`, default); `--flag-model` runs the
Dec 1 behavioural model for comparison. Same 0 wrong; the churn takes about 5% longer. Ben's repo-root
`flag_table.vhd` (Nov 22) has the same entity name and different ports, so it must stay out of any build with
`components/` (it is in `junk/` now); nothing uses it. Details and the wiring for Michael's top level: `INTEGRATION.md`.

## Run it

First time: clone the repo inside WSL (Ubuntu), e.g. `git clone https://github.com/Sandhu115/CEGCapstone ~/CEGCapstone`
(not on OneDrive: no spaces in the path, much faster), then from the repo root
`bash testbenches/scripts/setup_ghdl_cocotb.sh`. It installs GHDL + cocotb and makes `.venv` at the repo root.
Everything runs from the repo root. After that:
```bash
cd ~/CEGCapstone && source .venv/bin/activate && unset PYTHONPATH
pytest -v                     # 22 passed, 1 skipped, about 2 min (4-5 min on Brenden's laptop)
AMTD_SYSTEM=1 pytest -v       # + the whole-system test (about 1 more minute, 1.5 GB of memory)
bash misc/demo/live_demo.sh             # Dec 7 part 1: whole system + attack, with both replays
bash misc/demo/attack_demo.sh           # just the attack and its replay
pytest -v -s -k churn_model   # also prints the churn statistics
gtkwave sim_build/demo_wave/request_path.ghw testbenches/vhdl/waves/demo_wave.gtkw &   # demo: one block moves OLD -> NEW key
```
Other waveforms: `sim_build/ram_fpga/`, `key_storage/`, `key_gen/`, `flags_reg/`.

## Dec 2: proof runner, laptop check, updated team testbenches, looping recording

**One command runs every test and keeps the proof:**
```bash
cd ~/CEGCapstone && source .venv/bin/activate && unset PYTHONPATH
bash testbenches/scripts/check_laptop.sh            # 30 s: tools, memory, two tiny tests; says what this computer can run
bash run_all_tests.sh             # about 16 min: 19 test runs
bash run_all_tests.sh --full-size # about 23 min: 20 runs, adds the system test at the real size (needs about 6.5 GB free)
bash run_all_tests.sh --quick     # about 1.5 min: 12 runs, skips the full churn, planted bugs and system tests
```
`run_all_tests.sh` saves `proofs/<date_time>/`: `SUMMARY.html` (open it in a browser: test, owner, what it checks,
PASS/FAIL, time), `logs/` (the full terminal output of each run), `waves/` (a `.ghw` waveform per testbench) and
`machine.txt` (date, computer, tool versions, git commit). Open the churn or whole-system waveform with its signals
laid out: `gtkwave proofs/<date_time>/waves/churn_engine_lite.ghw proofs/<date_time>/waves/churn_engine_lite.gtkw`
(same for `system`). The waveforms are short snapshots (for example the first 800 µs of the churn), because a
waveform of the whole 4-million-cycle churn would be several GB; the logs cover the whole run.

**New testbenches in `testbenches/vhdl/team_copies/`** (the originals in `testbenches/vhdl/team/` are not changed):

| File | Replaces | Why |
|---|---|---|
| `tb_churn_engine_lite.vhd` | `churn_engine_tb.vhd` (Ben) | Same test, same 524,288 blocks, but the RAM is a VHDL variable: **264 MB instead of 5.5 GB**, about 2 min. Generic `BEHAVIOURAL` picks the engine. |
| `tb_permutation_network_v2.vhd` | `tb_permutation_network.vhd` (Ben, Oct 22) | The old one no longer compiles against the current network. PN-01..06: pass-through, one-to-one for 3 keys, 24 golden vectors, zero key = identity, reversed key = inverse, a new key moves most rows. |
| `tb_double_permutation_network_fixed.vhd` | `tb_double_permutation_network.vhd` (Ben, Nov 6) | Had Verilog `@(posedge clk)` in VHDL; changed to `wait until rising_edge(clk)`. Nothing else changed. |

**Runs that must FAIL on purpose** (each passes when it fails):
- **race check:** the same whole-system test on Ben's first, behavioural Churn Engine (24,243 writes land on a block
  mid-move, 18,417 blocks wrong after the churn). It proves the system test catches the bug that made the team
  switch to the structural engine.
- **diagram checks (Dec 2):** the same test with the RAM and Buff wired exactly as the Dec 2 hand-drawn diagram shows.
  See "Dec 2 diagram check" below.
- **planted bugs:** `python3 testbenches/cocotb/run_planted_bugs.py` puts 24 realistic one-line bugs, one at a time, into a copy of
  the file and runs that component's tests on it: 24 of 24 caught since Dec 3 (`results/planted_bugs.md`). Michael's
  `testbenches/cocotb/run_mutation.py` plants 2 faults in a Beneš network for the golden model.

**Brenden's live demo (Dec 7):** `bash misc/demo/brenden_demo.sh` (Enter before each step; `--no-pause` to rehearse, 58 s). Live:
the whole-system test in the background, 4 planted bugs caught (22 s), the same tests passing on the real files (25 s),
the key-switch waveform, the whole-system result. Pre-run, from the last proof folder with each run's time: the three
must-fail system runs, all 18 planted bugs, and the proof page. Run `run_all_tests.sh --full-size` the night before.

## Three stages of progress (`testbenches/vhdl/stages/`, Dec 3)

The verification story in the order it happened, each with a waveform as proof (also in the team Drive folder
"AMTD verification – 3 stages of progress"):

| Stage | Run | Waveform |
|---|---|---|
| 1. Golden model (Oct 18) | `pytest -q testbenches/cocotb/test_runner.py -k stage1` (2 s): the model's prediction next to Ben's network, 12 shown + 3,000 random cases | `gtkwave sim_build/stage1_golden/stage1_golden_check.ghw testbenches/vhdl/waves/stage1.gtkw` |
| 2. Nov 25 diagram without the Arbiter and Churn Engine | `pytest -q testbenches/cocotb/test_runner.py -k "demo_waveform or request_path"`: the test plays the missing parts | `gtkwave sim_build/demo_wave/request_path.ghw testbenches/vhdl/waves/demo_wave.gtkw` |
| 3. Dec 2 diagram, full system | `bash testbenches/scripts/run_system.sh` (1 min) or `--full` (5 min) | `gtkwave proofs/<date>/waves/whole_system.ghw proofs/<date>/waves/system.gtkw` |

## Dec 2 diagram check

The Dec 2 hand-drawn system diagram matches every block and bus width in the simulation. Two wires fail when built
exactly as drawn; both are kept behind switches so the failure can be shown, and both are in the full test run as
must-fail checks (131,072 blocks):

| Option | As drawn | Result | Built instead |
|---|---|---|---|
| `bash testbenches/scripts/run_system.sh --diagram-ram` | RAM gets Address, DataIn, Write Enable only (Read Enable crossed out) | 1,999 of 2,000 read-backs wrong; 20,268 wrong reads during the churn; all 131,072 blocks wrong after it (Dec 3 run). The RAM reads every cycle, so OutValid is already high when the Arbiter starts waiting and it takes the previous read's data | Arbiter `ram_en` drives Read Enable (`ram_en and not ram_we`) |
| `bash testbenches/scripts/run_system.sh --diagram-buff` | Buff picks the engine's write data (`churn_wdata`) as the CPU's read data | 27,373 wrong reads during the churn, 18,164 blocks wrong after (Dec 3 run; Dec 2: 26,763 and 18,454). The engine's row buffer holds up to a line but `churn_wdata` shows one block, and CPU writes to a buffered block land in the old place after it was copied | Buff = 1 holds the CPU's request until the block has landed (0 wrong; mean wait 10 cycles at 2 blocks per line, 21 at 8) |

Also needed but not drawn: the inverse Beneš that turns the engine's physical FlagAddr into the logical address the
Flag Table is indexed by, the engine's future-row lookup and its status inputs; since Dec 3 these are in
`components/flag_table/churn_flag_bridge.vhd` (one write port is enough: Buff and Mov never happen in the same cycle; see
`INTEGRATION.md`). `amtd_system_top.vhd` has the details in its header.

**Shuffle animation (`misc/demo/visualizer/shuffle.html`):** opens in any browser, no install. Four scenes on a scaled-down model
(16 rows, 4-bit row address, 6-bit key, the same disturbance rules as the attack simulation): no defence, a secret key,
a churn with the Mov and Buff flags routing reads, and repeated churns. Keys 1-4 jump to a scene, F is full screen.

**Looping recording for the demo (`reel/`):** `AMTD_demo_reel.mp4` is 85 s, 1080p, made from real runs: the
whole-system run, the churn replay, the attack run and the attack replay, each with a caption, then a results card.
It is not in git (9 MB). Since the Dec 2 class it is only the backup: the prof wants the demo live. To play it on a loop: put it next to `reel/player.html` and open
that page (F = full screen), or VLC with Loop on, or PowerPoint (insert the video, Playback, Loop until Stopped).
To make it again after a change: `bash testbenches/scripts/run_system.sh --trace > /tmp/sys_out.txt; bash misc/demo/attack_demo.sh --no-open > /tmp/atk_out.txt`, then
`python3 reel/make_reel.py --system-out /tmp/sys_out.txt --attack-out /tmp/atk_out.txt --recorded "Dec 5, 2026"`
(needs ffmpeg, Python playwright and Google Chrome; about 4 minutes).

## The whole system in one simulation (Dec 1, KAN-49 / KAN-65)

`top_level/amtd_system_top.vhd` wires **every team block** together: KeyGen, KeyStorage and the RAM (Brenden),
seven of Ben's Beneš networks (built from Michael's switch), Ben's **structural Churn Engine** and Satveer's
**Arbiter**. Since Dec 3 the Flag Table is Brenden's `junk/flag_table.vhd`, written by Ben's engine through
`components/flag_table/churn_flag_bridge.vhd` (until Dec 3 it was a behavioural model in that file, 2^19-entry flag arrays as VHDL
variables, still there behind `FLAG_RTL => false` / `--flag-model`). The engine's physical flag writes are mapped
back to logical blocks with the inverse network (Ben's reversed-key trick, checked equal to the true inverse on
5,000 random cases), and the request router sends each program access to the old place, the new place, or a short
wait while its block is in the engine's buffer.

`bash testbenches/scripts/run_system.sh` (pure VHDL testbench `testbenches/vhdl/system/tb_amtd_system.vhd`, GHDL only, no cocotb). Results of Dec 3
(Flag Table + bridge, Michael's window 20:5):

| Test | What it does | Quick run (2 blocks/row) | Full size (`--full`, 8 blocks/row) |
|---|---|---|---|
| DI-01 | program writes every block, 2,000 random read-backs | 131,072 blocks, 0 mismatches | 524,288 blocks, 0 mismatches |
| CE-02 | random reads/writes **during** the churn, last-write scoreboard | 100,338 accesses, 0 wrong reads | 170,151 accesses, 0 wrong reads |
| CE-05 | program hits the very block the engine is reading | 33,637 targeted accesses, 0 lost | 68,155 targeted accesses, 0 lost |
| CE-03 | churn finishes; **every** block read back through the new key | 65,536 rows moved, 0 mismatches | 65,536 rows moved, 0 mismatches |
| CE-04 | measured: program wait during the churn | mean 9, max 22 cycles | mean 20, max 70 cycles |
| | churn length | 1,068,794 cycles (10.7 ms at 100 MHz) | 3,626,194 cycles (36.3 ms) |
| | run time / memory | about 1.5 minutes / 1.8 GB (1.4 GB before Dec 3) | about 7 minutes / 6.1 GB (5.2 GB before Dec 3) |

`bash testbenches/scripts/run_system.sh --trace` also writes `results/churn_trace.js`; `misc/demo/visualizer/churn.html` replays the run
(every physical row lights up as its new data arrives). CE-01 (an explicit "mid-churn mapping is a bijection"
check) is not written; CE-02/CE-03 would catch any collision a read lands on. AT-01..04 need the activation tracker,
which is next term.

### What the whole-system test found (Dec 1)
1. **`RAM_ADDR_WIDTH` = 12 in `toplevel_pkg.vhd` is too small.** The Arbiter keeps byte-address bits 13..2, so
   with Ben's row in bits 23..8 it would drop row bits 15..6 and put 1,024 rows on top of each other. The system
   needs 19 (65,536 rows × 8 words). **Fixed by Satveer on Dec 2 (a85200b):** `RAM_ADDR_WIDTH := 19`, used as is.
   His testbench now sizes Ben's `behavioral_ram` to the full 2^19 words, which needs over 6 GB in GHDL as a
   signal array, so `run_all_tests.sh` builds his test with `testbenches/vhdl/team_copies/lite/behavioral_ram_lite.vhd` (same entity
   and behaviour, memory as a variable, about 20 MB): 12 of 12 pass.
2. **Ben's behavioural Churn Engine loses program writes; his structural one doesn't.** The behavioural version
   sets a block's Buff flag one cycle after the read data returns, and the Arbiter can grant the program in that
   cycle, so a program write lands in the old place after the engine has copied it.
   `run_system.sh --behavioural`: **24,243 lost writes**, 8,601 wrong reads during the churn, 18,417 wrong blocks
   after it. The structural version raises Buff in the same cycle as the data: 0 lost. Keep the structural one.
   (`--behavioural --guard` shows a one-cycle hold in the top level also fixes it.)
3. The engine's `ram_erase` has no command in the Arbiter. It isn't needed for correctness (the Buff flags carry
   that state), so it is left unconnected.
4. **Memory:** Ben's `churn_engine_tb` needs about **5.5 GB** to run (its RAM and flags are signals); the full-size
   system test needs 6.1 GB (since Dec 3: the real Flag Table and the bridge's bit arrays are signals too). A laptop with 8 GB (WSL gets half by default) can't run them: use the quick system run
   (1.4 GB) for the demo.
5. Two old testbenches no longer compile: `tb_permutation_network.vhd` (Oct 22) expects `clk`/`rst`/`churn` ports
   the network no longer has, and `tb_double_permutation_network.vhd` uses Verilog `@(posedge clk)`.
   `tb_n_bit_register.vhd` never stops on its own (no `wait;` / stop at the end).

Checked Dec 1 on the repo at `b9d274f`: Satveer's Arbiter testbench 12/12, Ben's churn testbench (65,536 rows,
4,320,651 cycles), Michael's switch testbench, TRNG, ChaCha20, register and behavioural RAM testbenches all pass.

## Demo waveform (for slides and the Dec 7 demo)

`pytest -v -s -k demo` runs ~20 clock cycles on the request path and prints a table; `testbenches/vhdl/waves/demo_wave.gtkw` opens the
waveform with the right signals already loaded. Program reads line 0x1234, block 0 (`programaddress`
00024680: Index in bits 20:5): `physaddress` = `old_addr` (00005920, line 0x02C9) while `mov` = 0; from the
churn's `setflags` pulse on, `mov` = 1 and `physaddress` = `new_addr` (00019220, line 0x0C91) in the same cycle
(the Flag Table is read combinationally since Michael's Dec 1 change). Then line 0x1235 (not moved) goes back to
the old key (00085920).

## Attack simulation (Nov 25)

`pytest -v -s -k attack` runs a **simulated** Rowhammer attack through the real VHDL and prints a results table;
the same table is saved to `results/attack_results.md`.

- **What's real:** every address the attacker uses goes through KeyGen, KeyStorage, the Flag Table, both Beneš
  networks and the Old/New Mux, and is checked against the golden model on every access.
- **What's emulated (Python):** the attacker's access pattern, the DRAM's disturbance (`testbenches/cocotb/disturbance_v2.py`,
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

`misc/demo/visualizer/index.html` replays the attack test as an animation (`bash misc/demo/attack_demo.sh` runs the test, copies the
trace next to the page and opens it playing). Double-click it, or use the claude.ai artifact "AMTD attack replay". Two panels side by side (for example No AMTD vs churn every 1,900), each showing:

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
  `OFFSET_BITS = 8` in `testbenches/cocotb/golden_model.py`.
- **Latency, key order, wiring (resolved Dec 1).** Ben's network is combinational; `benes_addr32.vhd` registers
  its output so the request path keeps its 1-cycle timing. His stage 0 uses `key(7 downto 0)` and an
  unshuffle/shuffle layout; `golden_model.py` now models exactly that (`permute_team`).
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
