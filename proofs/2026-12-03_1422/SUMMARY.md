# AMTD test proof, December 3, 2026 14:46

```
Date:      Thursday December 3, 2026 14:22:19 EST
Computer:  vm (Linux 6.18.44-fc-v1157)
Memory:    7.8Gi total, 7.4Gi available
GHDL:      GHDL 4.1.0 (Ubuntu 4.1.0+dfsg-0ubuntu2.1) [Dunoon edition]
Python:    Python 3.13.18
cocotb:    2.1.0
Repo:      /home/claude/reorg
Commit:    6920e8d Brenden Thambipillai 2026-12-03 Connect Ben's Churn Engine to the Flag Table (churn_flag_bridge) + Dec 1-3 integration
Changes:   155 uncommitted file(s)
```

**Result: 20 of 20 test runs passed.**

| Test | Owner | What it checks | Result | Time | Log | Waveform |
|---|---|---|---|---|---|---|
| switch_2x2 | Michael | 2x2 switch: every input and control case | **PASS** | 1 s | logs/switch_2x2.log | waves/switch_2x2.ghw |
| benes_network | Ben | Beneš network PN-01..06: one-to-one, golden vectors, zero key, inverse | **PASS** | 13 s | logs/benes_network.log | waves/benes_network.ghw (first 30us) |
| double_network | Ben | Earlier old/new double network: one-to-one, inverse, rekey | **PASS** | 3 s | logs/double_network.log | waves/double_network.ghw (first 100us) |
| arbiter | Satveer | Arbiter (Dec 2, 19-bit RAM): 11 directed and fault tests + 5,000-cycle random scoreboard; RAM model as a variable | **PASS** | 24 s | logs/arbiter.log | waves/arbiter.ghw |
| trng | Ben | TRNG model: valid handshake, keys change | **PASS** | 1 s | logs/trng.log | waves/trng.ghw |
| chacha20 | Ben | ChaCha20 core against the RFC 8439 test vector | **PASS** | 0 s | logs/chacha20.log | waves/chacha20.ghw |
| register | Ben | n-bit register: load, hold, reset | **PASS** | 0 s | logs/register.log | waves/register.ghw |
| behavioral_ram | Ben | Tagged behavioural RAM: read, write, reset | **PASS** | 2 s | logs/behavioral_ram.log | waves/behavioral_ram.ghw |
| churn_engine_full | Ben | Churn Engine (structural): full churn of 65,536 rows x 8 blocks, every block checked | **PASS** | 158 s | logs/churn_engine_full.log | waves/churn_engine_lite.ghw (first 800 µs) |
| cocotb_suite | Brenden, Michael | Each component against the Python golden model, Michael's arbiter and amtd_arb_top tests, and the engine-to-Flag-Table bridge (22 passed, 1 skipped in 99.64s (0:01:39) ) | **PASS** | 100 s | logs/cocotb_suite.log | waves/cocotb_*.ghw |
| michael_remap | Michael | Address remap through Ben's network: zero key, pass-through bits, exhaustive key, random keys (5 tests) | **PASS** | 6 s | logs/michael_remap.log | — |
| michael_inverse | Michael | The reversed key is the exact inverse: round trips, true inverse, unreversed key fails (5 tests) | **PASS** | 7 s | logs/michael_inverse.log | — |
| michael_mutation | Michael | Golden model on a placeholder network with 2 planted faults: must agree with the good build, catch both bad ones | **PASS** | 2 s | logs/michael_mutation.log | — |
| planted_bugs | Brenden | One realistic bug at a time in a copy of each of my components; its tests must fail (24 of 24 planted bugs caught; table in planted_bugs.md) | **PASS** | 116 s | logs/planted_bugs.log | — |
| whole_system | all four | DI-01, CE-02, CE-03, CE-05: write every block, churn with program traffic, read every block back (Brenden's Flag Table driven by Ben's engine through churn_flag_bridge) | **PASS** | 98 s | logs/whole_system.log | waves/whole_system.ghw (to 100 µs into the churn) |
| race_check | Brenden | The same system test on Ben's first, behavioural engine must FAIL (lost-write race): 24383 writes hit the block being moved | **PASS** | 61 s | logs/race_check_behavioural_engine.log | — |
| diagram_ram_check | Brenden | Same system test with the RAM wired exactly as drawn (no read strobe) must FAIL: DI-01 1999, CE-02 20268, CE-03 131072 mismatches | **PASS** | 96 s | logs/diagram_ram_check.log | — |
| diagram_buff_check | Brenden | Same system test with Buff choosing the engine's write data, as drawn, instead of holding the program must FAIL: DI-01 0, CE-02 27373, CE-03 18164 mismatches | **PASS** | 110 s | logs/diagram_buff_check.log | — |
| read_first_check | Brenden | Same system test with the Flag Table read-first (write-first forwarding switched off) must FAIL: DI-01 0, CE-02 7291, CE-03 18259 mismatches | **PASS** | 104 s | logs/read_first_check.log | — |
| whole_system_full_size | all four | The same system test at the real size: 8 blocks per line, 524,288 blocks (2 MB) | **PASS** | 423 s | logs/whole_system_full_size.log | — |

Open a waveform: `gtkwave waves/<name>.ghw` (for the churn and the whole system, add the matching `.gtkw` file to get the signals laid out).
Not run here: Ben's original `churn_engine_tb.vhd` (same test as churn_engine_full, but needs about 5.5 GB of memory).
