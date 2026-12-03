# Dec 3: Ben's Churn Engine drives Brenden's Flag Table

This package sits on top of Michael's branch `integration/arbiter-top` (8131c87, his PR #3: `amtd_arb_top`, the
address path + Satveer's arbiter + RAM), which itself sits on `main` 12d79e1 (PR #2: 32-byte blocks, network
window 20:5, `amtd_mem_top`). Building on PR #3 means the two pull requests merge cleanly in either order (both
add tests at the same place in `testbenches/cocotb/test_runner.py`). It holds everything from Brenden that was not on GitHub yet:
the Dec 1–2 work (whole-system test, proof runner, stages, demo scripts, planted bugs) and the Dec 3 fix below.
Ben's and Satveer's files at the repo root are not changed.

Checked Dec 3: **20 of 20 test runs pass** (`bash run_all_tests.sh --full-size`, 23 min; `proofs/2026-12-03_1150/`, and again after the
repo reorganization in `proofs/2026-12-03_1422/`),
with 22 cocotb tests (Michael's arbiter and `amtd_arb_top` tests included), 24 of 24 planted bugs caught and
4 system checks that must fail and do.

## What Michael found (it was real)

The Flag Table and Ben's Churn Engine could not be connected directly, so a top level with both did not build
without leaving one out. There were six mismatches:

| # | Churn Engine (Ben) | Flag Table | Effect |
|---|---|---|---|
| 1 | Writes flags at the PHYSICAL place it is reading or writing | Indexed by the program's LOGICAL address | Flags would be set on the wrong block |
| 2 | `flag_addr` layout: row 23:8, block 2:0 | Byte address: Index 20:5, Block 4:2 | Wrong bits used as the index |
| 3 | `flag_buff` = "I just read p", `flag_mov` = "I just wrote p" | Needs the logical block: Old⁻¹(p) for Buff, New⁻¹(p) for Mov | Needs two inverse networks |
| 4 | Needs `ram_blk_is_erased`, `lowest_unchurned_row`, `all_rows_churned` | Produces only Mov and Buff | Engine inputs left undriven |
| 5 | Nothing toggles `Epoch` between churns | Relies on Epoch to avoid clearing 524,288 Mov flags | Second churn would read every block as moved |
| 6 | Ben's repo-root `flag_table.vhd` (Nov 22, for his first behavioural engine) declares an entity also called `flag_table`, with different ports | Brenden's `junk/flag_table.vhd` | Built into one library, the one analysed last replaces the other: one always has to be left out |

On 6: nothing in the repo instantiates Ben's root `flag_table.vhd` any more (his testbench keeps its flags in
arrays), and what it did (per-row status for the engine: lowest unchurned row, all rows churned, block already in
the buffer) is now inside `churn_flag_bridge.vhd`. Brenden's Flag Table is the one used. Leave the root file out of
any build with `components/`. Since the Dec 3 reorganization it sits in `junk/` for the team to review and delete.

The whole-system test passed before only because `top_level/amtd_system_top.vhd` used a behavioural flag model
(VHDL variables) in place of the Flag Table.

## The fix: `components/flag_table/churn_flag_bridge.vhd` (Brenden)

One new block between the engine and the Flag Table. Neither the engine nor the table's logic is changed.

- **Flag writes.** Buff event at physical place p: write Buff = 1, Mov = 0 at logical Old⁻¹(p). Mov event: write
  Mov = 1, Buff = 0 at New⁻¹(p). The inverses are Ben's `permutation_network` with the key's 7 stage bytes in
  reverse order (Michael's test_inverse proves this). Buff and Mov never happen in the same cycle (the engine's
  states are one-hot: Buff comes from s3/s4/s7_wait, Mov from s5/s8), so one write port is enough. (The Dec 2
  note asking for a second write port was wrong.)
- **A second read of the same place writes nothing.** At the end of a cycle of rows the engine reads its start
  row again; that block's logical owner may already be Mov = 1, and writing Buff = 1, Mov = 0 would undo it.
- **`ram_blk_is_erased`.** One bit per physical block: set on Buff, cleared on Mov; the bit at the engine's
  `ram_address`, registered, with the event of the same clock already applied.
- **Row progress.** A row is done when its last block gets its new data. `lowest_unchurned_row` is the lowest row
  not done, found by a search that moves one row per clock; `start_churn` to the engine is held low while that
  search is still moving, so the engine waits in s1. Ben's structural engine reads `lowest_unchurned_row`
  directly for every block of the row, so it must not change mid-row, and it does not.
- **Epoch.** Flips in the same clock edge as the keys shift for the NEXT churn (not at the first key). A new
  rising edge of `start_churn` after a finished churn starts the next one; row bits use the same epoch trick.
- **Flag Table `WRITE_FIRST` (new generic, default false).** The program's request has to see a Buff written in
  this clock edge in this same edge. Without it a program write slips into a block the engine has just copied:
  `run_system.sh --read-first` gives 23,240 such writes, 7,291 wrong reads and 18,259 wrong blocks. With it: 0.
  `request_path` and the system top build the table with `WRITE_FIRST => true`.

### For Michael's top level (`amtd_arb_top.vhd`): wiring

The bridge needs the keys and the key-shift pulse, which are internal to `amtd_arb_top`, so it goes inside it,
next to `request_path`. With Ben's engine in place, the test's flag and churn ports become internal signals.

| From | To |
|---|---|
| engine `flag_we`, `flag_mov`, `flag_buff`, `flag_addr`, `ram_address` | bridge, same names |
| bridge `lowest_unchurned_row`, `all_rows_churned`, `ram_blk_is_erased` | engine, same names |
| system start signal | bridge `StartChurnIn`; bridge `StartChurnOut` → engine `start_churn` |
| key_storage `OldKey`, `NewKey`; key_gen `NewKey` (the shift pulse) | bridge `OldKey`, `NewKey`, `KeyShift` |
| bridge `FlagAddr`, `SetFlags`, `MovIn`, `BuffIn`, `Epoch` | `request_path` / `amtd_mem_top` ports with the same names |
| engine `ram_address` → Arbiter `churn_addr` | `"00000000000" & ram_address(23 downto 8) & ram_address(2 downto 0) & "00"` |
| engine `ram_req`, `ram_we`, `ram_data_out` | Arbiter `churn_controls` (REQ, WE bits), `churn_wdata` |
| Arbiter `churn_grant`, `churn_rvalid`, `churn_rdata` | engine `ram_grant`, `ram_rvalid`, `ram_data_in` |
| engine `gen_new_key` (or a first-key pulse) | KeyGen `Gen` (today `StartChurn` drives it directly; with the engine the key must come when the engine asks, in s2) |
| engine `curr_row_query` → Old⁻¹ then New → `future_row_in` | two more `permutation_network`s, rows at 20:5 (as in `amtd_system_top`) |
| `CpuReq` | `CpuReq and not Buff` (hold the program while its block is in the engine's buffer) |
| any row going INTO or OUT OF `permutation_network` | bits **20:5** (Michael's window) |
| engine-format addresses (`flag_addr`, `ram_address`) | stay row 23:8, block 2:0 |

Also keep from the Dec 2 notes: Buff holds the CPU request back (`CPU_req and not Buff`), and the Arbiter's
`ram_en` drives the RAM's Read Enable. `top_level/amtd_system_top.vhd` is a working reference for all of it.

## Does this change the simulation?

The results stay correct; the churn takes a little longer.

| Whole-system test | Behavioural flag model (Dec 1) | Flag Table + bridge (Dec 3) |
|---|---|---|
| Quick (2 blocks per row, 131,072 blocks): wrong reads during / blocks wrong after | 0 / 0 | 0 / 0 |
| Quick: churn length | 1,016,426 cycles | 1,068,794 cycles (+5%) |
| Quick: engine RAM operations | 275,584 | 275,584 (identical) |
| Full size (8 blocks per row, 524,288 blocks): wrong reads / blocks wrong after | 0 / 0 (Dec 2, old window) | 0 / 0 (170,151 program accesses during the churn) |
| Full size: churn length, program wait | 3,570,526 cycles, mean 21 / max 70 (Dec 2, old window) | 3,626,194 cycles, mean 20 / max 70 |
| Full size: run time, peak memory | about 300 s, 5.2 GB | 414 s, 6.1 GB |

The 5% is the engine waiting in s1 while the bridge's row search steps past rows that are already done
(one row per clock). The engine does exactly the same reads and writes. `run_system.sh --flag-model` still runs
the old behavioural model for comparison.

## Michael's network window (20:5) and Brenden's files

Michael's PR #2 moved Ben's `permutation_network` window from 23:8 to 20:5. Brenden's files now follow it:
`top_level/amtd_system_top.vhd` (`win()` and every network output), and the team testbench copies
`tb_permutation_network_v2.vhd` (24 golden vectors regenerated), `tb_churn_engine_lite.vhd` and
`tb_double_permutation_network_fixed.vhd`. `testbenches/cocotb/test_mem_top.py` (Michael's) now writes the 8 per-block flags of a
32-byte line, because the Flag Table is per 32-bit block.

**Not changed, needs Ben or Michael:** Ben's own `churn_engine_tb.vhd` at the repo root still feeds and reads the
network at 23:8 (`pack_32b_addr` when used as a network input, and lines 165, 167, 177, 306, 333), so it no longer
matches the network. Those uses move to 20:5; the engine-format lines (183, 213, 243) stay at 23:8.
`testbenches/vhdl/team_copies/tb_churn_engine_lite.vhd` shows the change. `VERIFICATION_LOG.md` §7 (Michael's) still says the RAM is one
bit short and that `flag_wr` has nowhere to connect; both are fixed now.

## How to push it (Brenden)

See the commands in the Dec 3 message: new branch from `main`, unzip, quick test, commit, push, open a pull request.

## The layout (team decision, Dec 2)

| Bits of the 32-bit byte address | Field | Width |
|---|---|---|
| 31:21 | Base | 11 |
| 20:5 | Index (line number, the only bits the Beneš permutes) | 16 |
| 4:2 | Block (which 32-bit block in the line) | 3 |
| 1:0 | Byte | 2 |

RAM word address = Index & Block = bits 20:2 = **19 bits** (2 MB of 32-bit blocks, 8 blocks per 32-byte line).
The Flag Table keeps one Mov/Buff pair per block: 19-bit index, 524,288 entries, about 1 Mbit.
(Michael's `amtd_mem_top` calls the 32-byte line a "block" of 8 words; same layout, different word.)

## What changed, file by file (vs main 12d79e1)

| File | Owner | Change |
|---|---|---|
| `components/flag_table/churn_flag_bridge.vhd` | Brenden | **New (Dec 3).** Engine ↔ Flag Table, above |
| `junk/flag_table.vhd` | Brenden (Michael: combinational read) | Per block (19 / 2); new `WRITE_FIRST` generic |
| `top_level/request_path.vhd` | Brenden, Michael | Flag Table 19 / 2, combinational, `WRITE_FIRST => true` |
| `components/memory/amtd_ram.vhd` | Brenden | Header only (Address = Index & Block; Read Enable needed with the Arbiter) |
| `top_level/amtd_system_top.vhd`, `testbenches/vhdl/system/`, `testbenches/scripts/run_system.sh` | Brenden | Whole-system test; `FLAG_RTL` (default) uses the Flag Table + bridge; window 20:5; `--flag-model`, `--read-first` |
| `testbenches/cocotb/test_churn_flag_bridge.py` | Brenden | **New.** BR-01..07 |
| `testbenches/cocotb/test_flag_table.py` | Brenden | FT-01..08 at 524,288 entries; new FT-09 (write-first) |
| `testbenches/cocotb/test_runner.py` | Michael, Brenden | Michael's test_mem_top, test_arbiter, test_arb_top kept; adds the bridge test, write-first Flag Table configs, `AMTD_RTL` / `AMTD_SIM_BUILD` |
| `testbenches/cocotb/run_planted_bugs.py` | Brenden | 24 bugs (adds FT-4, BR-1..5; BN-1/2 rewritten for Michael's thin `benes_addr32`) |
| `testbenches/cocotb/test_mem_top.py`, `test_arb_top.py` | Michael | `mark_moved` sets the flags of all 8 words of a 32-byte block (the Flag Table is per 32-bit word); AT-03 picks random words, so it needs this |
| `testbenches/cocotb/golden_model.py`, `test_request_path.py`, `test_attack.py`, `test_demo_wave.py`, `test_ram.py` | Brenden, Michael | Dec 2 layout helpers and per-block flags; RAM-01 resets right after a read |
| `testbenches/vhdl/team_copies/` | Brenden | Copies of team testbenches for GHDL (window 20:5, RAM lite for Satveer's 19-bit RAM) |
| `testbenches/vhdl/stages/`, `run_all_tests.sh`, `check_laptop.sh`, demo scripts, `misc/demo/visualizer/`, `reel/` | Brenden | Dec 1–2 work: three progress stages, proof runner, demo |
| `proofs/<date>/` | Brenden | The full run's SUMMARY and logs (waveforms are left out of git; they are in the Drive) |

Not included on purpose: Michael's `benes_addr32.vhd`, `test_inverse.py`, `test_permutation_remap.py`,
`amtd_mem_top.vhd`, `amtd_arb_top.vhd`, `test_arbiter.py` (his versions are used as they are), `sim_build/`,
`results/`, waveforms.

## Checks that must FAIL (and do)

| Check | Run | Result |
|---|---|---|
| Ben's first, behavioural engine | `run_system.sh --behavioural` | lost-write race caught |
| RAM wired exactly as the Dec 2 diagram | `run_system.sh --diagram-ram` | caught |
| Buff returns the engine's write data, as drawn | `run_system.sh --diagram-buff` | caught |
| Flag Table without write-first | `run_system.sh --read-first` | 23,240 writes to a block just copied; 7,291 wrong reads, 18,259 wrong blocks (quick size) |

(The Dec 2 full-size numbers used the old network window, so the keys scatter rows differently; the quick rows
above compare the two flag versions on the same window.)
