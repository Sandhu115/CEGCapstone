# AMTD Memory Controller — CEG 4912 Group 3

A moving-target defence against Rowhammer: program addresses go through a keyed Beneš permutation, and a churn
engine keeps moving the data to a new key, so an attacker never hammers the same physical rows for long.
Team: Ben Doiron, Satveer Sandhu, Michael Nuwayo, Brenden Thambipillai.

## What's where

```
components/            the building blocks
  address_permutation/   switch (Michael), permutation_network + double network (Ben), benes_addr32, Beneš stub
  key_generation/        TRNG model, ChaCha20 core and its parts (Ben), key_gen, key_storage (Brenden)
  flag_table/            flag_table, churn_flag_bridge (Brenden)
  churn_engine/          churn_engine, control path, data path (Ben)
  arbiter/               toplevel_pkg, watchdog, arbiter FSM, bus mux, out register, demux, top (Satveer)
  memory/                amtd_ram (Brenden), behavioral_ram + amtd_ram_arbiter (Ben)
  common/                muxes, n-bit register
top_level/             the tops that wire components together
  request_path           Flag Table + Beneš Old/New + Old/New Mux (Brenden, Michael)
  amtd_sim_top           KeyGen + KeyStorage + request path (attack simulation)
  amtd_mem_top           ... + RAM (Michael)
  amtd_arb_top           ... + Satveer's arbiter (Michael)
  amtd_system_top        everything, with Ben's Churn Engine (whole-system test)
testbenches/
  vhdl/team/             each member's own VHDL testbench
  vhdl/team_copies/      updated copies for GHDL (Dec 2 address layout, low-memory RAM)
  vhdl/system/, stages/  whole-system testbench, stage 1 golden check
  vhdl/waves/            GTKWave layouts (.gtkw) and signal lists (.opt)
  cocotb/                Python tests for every component, golden model, attack model, planted bugs
  scripts/               run_system.sh, check_laptop.sh, setup_ghdl_cocotb.sh
proofs/                test proofs: 2026-12-03_1422/ (20 of 20, full size, this layout), 2026-12-03_1150/ (20 of 20,
                       before the reorganization), screenshots/ (12 of 12 on Brenden's laptop)
misc/
  demo/                  demo scripts, DEMO_RUNBOOK.md, replay pages (visualizer/), demo video tools (reel/)
  docs/                  TESTING.md (every test explained), INTEGRATION.md, VERIFICATION_LOG.md
  Makefile               Ben's quick build (make -f misc/Makefile)
junk/                  files to review and delete (see junk/README.md)
```

## Run the tests

Inside WSL (Ubuntu), from the repo root, with the Python environment active (first time:
`bash testbenches/scripts/setup_ghdl_cocotb.sh`):

```bash
unset PYTHONPATH
bash run_all_tests.sh --quick       # 12 runs, about 4 minutes on a laptop
bash run_all_tests.sh               # 19 runs, about 16 minutes
bash run_all_tests.sh --full-size   # 20 runs, about 23 minutes, needs about 6.5 GB free
pytest -v                           # just the cocotb suite: 22 passed, 1 skipped
```

Each run saves `proofs/<date_time>/SUMMARY.html` (every test, owner, result and time), `logs/` and `waves/`.
Every test is explained in `misc/docs/TESTING.md`.

## Demo (Dec 7)

```bash
bash misc/demo/brenden_demo.sh      # Brenden's live segment
bash misc/demo/attack_demo.sh       # Rowhammer attack through the VHDL + replay
bash misc/demo/live_demo.sh         # whole system + attack, with both replays
```

Steps and what to say: `misc/demo/DEMO_RUNBOOK.md`.
