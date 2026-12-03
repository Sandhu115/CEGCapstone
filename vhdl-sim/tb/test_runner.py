"""One-command entry point:  pytest -v      (run from the vhdl-sim folder)

Builds each AMTD component with GHDL and runs its cocotb tests:
  RAM               rtl/amtd_ram.vhd           tb/test_ram.py
  n-bit 2:1 mux     rtl/nbit_mux2.vhd          tb/test_mux.py
  KeyStorage        rtl/key_storage.vhd        tb/test_key_storage.py
  KeyGen            rtl/key_gen.vhd            tb/test_key_gen.py
  Flag Table        rtl/flag_table.vhd         tb/test_flag_table.py
  Engine-flag bridge rtl/churn_flag_bridge.vhd tb/test_churn_flag_bridge.py
  Request path      rtl/request_path.vhd (+ the parts above and Ben's Beneš network)
                                               tb/test_request_path.py
  Attack simulation rtl/amtd_sim_top.vhd (KeyGen + KeyStorage + request path)
                                               tb/test_attack.py  -> results/attack_results.md
  Whole system      system/amtd_system_top.vhd (every team block; opt-in: AMTD_SYSTEM=1)
                                               system/tb_amtd_system.vhd via system/run_system.sh

Address contract (team decision, Dec 2): Base [31:21] | Index [20:5] | Block [4:2] | Byte [1:0];
RAM word address = Index & Block (19 bits); the Beneš permutes the Index; the Flag Table has
one Mov/Buff pair per block (19-bit index).

Waveforms (.ghw) land in sim_build/<config>/ for the configs run with waves=True.
Use NVC instead of GHDL:  VHDL_SIM=nvc pytest -v
"""

import os
import subprocess
from pathlib import Path

import pytest

from cocotb_tools.runner import get_results, get_runner

ROOT = Path(__file__).resolve().parent.parent
TB_DIR = ROOT / "tb"
RTL = Path(os.environ.get("AMTD_RTL", ROOT / "rtl"))            # tb/run_planted_bugs.py points this at a copy with one bug
SIM_BUILD = Path(os.environ.get("AMTD_SIM_BUILD", ROOT / "sim_build"))
VHDL_SIM = os.getenv("VHDL_SIM", "ghdl")


def run(config, sources, toplevel, test_module, params=None, env=None, waves=False):
    build_dir = SIM_BUILD / config
    params = params or {}
    runner = get_runner(VHDL_SIM)
    runner.build(sources=[RTL / s for s in sources], hdl_toplevel=toplevel,
                 build_dir=build_dir, parameters=params, always=True)
    try:
        runner.test(
            hdl_toplevel=toplevel,
            test_module=test_module,
            parameters=params,
            build_dir=build_dir,
            test_dir=build_dir,
            results_xml=str(build_dir / "results.xml"),
            waves=waves,
            # GHDL run option (goes after the toplevel): hide harmless 'metavalue' warnings at t=0
            plusargs=["--ieee-asserts=disable-at-0"] if VHDL_SIM == "ghdl" else [],
            extra_env={**(env or {}),
                       "PYTHONPATH": str(TB_DIR) + os.pathsep + os.environ.get("PYTHONPATH", "")},
        )
    except SystemExit:
        pass   # cocotb exits non-zero when a test fails; read the results file instead
    return get_results(build_dir / "results.xml")   # (tests run, tests failed)


def check(result):
    total, failed = result
    assert failed == 0, f"{failed}/{total} tests failed"


# ---------------------------------------------------------------- RAM
def _mem_available_mb():
    """Free memory Linux reports (MemAvailable), or None if it can't be read."""
    try:
        with open("/proc/meminfo") as f:
            for line in f:
                if line.startswith("MemAvailable:"):
                    return int(line.split()[1]) // 1024
    except OSError:
        pass
    return None


# GHDL keeps a VHDL signal array at roughly 300 bytes per bit, so the full 2 MB RAM peaks at about 5.5 GB.
@pytest.mark.skipif(os.environ.get("AMTD_BIG_RAM") != "1" and (_mem_available_mb() or 10**9) < 6000,
                    reason="needs about 5.5 GB free memory (full 2 MB RAM as a GHDL signal array); "
                           "set AMTD_BIG_RAM=1 to run it anyway")
def test_ram_diagram_size():
    """Diagram interface: 19-bit word address, 32-bit data, full 2 MB stored."""
    check(run("ram_19x32", ["amtd_ram.vhd"], "amtd_ram", "test_ram",
              {"ADDR_BITS": 19, "DATA_BITS": 32, "MEM_BITS": 19},
              {"RAM_MEM_BITS": "19"}))   # no waveform: it would be ~80 MB


def test_ram_fpga_size():
    """Same address width, smaller array (what fits an Artix-7): upper bits alias."""
    check(run("ram_fpga", ["amtd_ram.vhd"], "amtd_ram", "test_ram",
              {"ADDR_BITS": 19, "DATA_BITS": 32, "MEM_BITS": 10}, {"RAM_MEM_BITS": "10"},
              waves=True))


# ---------------------------------------------------------------- small parts
def test_mux_32bit():
    check(run("mux32", ["nbit_mux2.vhd"], "nbit_mux2", "test_mux", {"N": 32}))


def test_mux_1bit():
    check(run("mux1", ["nbit_mux2.vhd"], "nbit_mux2", "test_mux", {"N": 1}))


def test_key_storage():
    check(run("key_storage", ["key_storage.vhd"], "key_storage", "test_key_storage",
              {"KEY_BITS": 56}, waves=True))


def test_key_gen():
    check(run("key_gen", ["key_gen.vhd"], "key_gen", "test_key_gen", {"KEY_BITS": 56}, waves=True))


def test_flag_table_registered():
    """1-cycle read (block RAM), lines up with a registered Beneš network."""
    check(run("flags_reg", ["flag_table.vhd"], "flag_table", "test_flag_table",
              {"REGISTERED_READ": True}, {"FLAG_LATENCY": "1"}))


def test_flag_table_combinational():
    """0-cycle read (distributed RAM), for a combinational Beneš network."""
    check(run("flags_comb", ["flag_table.vhd"], "flag_table", "test_flag_table",
              {"REGISTERED_READ": False}, {"FLAG_LATENCY": "0"}))


def test_flag_table_write_first():
    """0-cycle read with WRITE_FIRST, as built in request_path and with churn_flag_bridge (Dec 3)."""
    check(run("flags_comb_wf", ["flag_table.vhd"], "flag_table", "test_flag_table",
              {"REGISTERED_READ": False, "WRITE_FIRST": True}, {"FLAG_LATENCY": "0", "FT_WRITE_FIRST": "1"}))


def test_flag_table_registered_write_first():
    """1-cycle read with WRITE_FIRST (block RAM in write-first mode)."""
    check(run("flags_reg_wf", ["flag_table.vhd"], "flag_table", "test_flag_table",
              {"REGISTERED_READ": True, "WRITE_FIRST": True}, {"FLAG_LATENCY": "1", "FT_WRITE_FIRST": "1"}))


# ---------------------------------------------------------------- integration
# switch.vhd and permutation_network.vhd live at the repo root, not in rtl/.
# run() does `RTL / s`, and pathlib returns an absolute path unchanged, so
# absolute entries reach outside rtl/ as they are.
# amtd_benes_stub.vhd is deliberately no longer built here -- it stays in the
# repo as a mutation-test target (INJECT_BUG), not as part of the design.
REPO = Path(os.environ.get("AMTD_REPO", ROOT.parent))
if not (REPO / "permutation_network.vhd").exists():
    raise RuntimeError(f"Ben's permutation_network.vhd not found in {REPO}: run from vhdl-sim inside the "
                       "CEGCapstone repo, or set AMTD_REPO=/path/to/CEGCapstone")
REQUEST_PATH_SRC = [REPO / "switch.vhd",
                    REPO / "permutation_network.vhd",
                    "benes_addr32.vhd", "nbit_mux2.vhd",
                    "flag_table.vhd", "request_path.vhd"]


def test_demo_waveform():
    """~20 cycles for GTKWave: one block's Mov flips and its physical address moves to the NEW key."""
    check(run("demo_wave", REQUEST_PATH_SRC, "request_path", "test_demo_wave", waves=True,
              env={"DEMO_RESULTS": str(ROOT / "results" / "demo_waveform.txt")}))


def test_request_path():
    """Flag Table + Beneš 'Old' + Beneš 'New' + Old/New Mux, checked against the golden model."""
    check(run("request_path", REQUEST_PATH_SRC, "request_path", "test_request_path"))   # no waveform: 524,288-entry flag table


# ---------------------------------------------------------------- progress stages (vhdl-sim/stages)
def test_stage1_golden():
    """Stage 1: the golden model's prediction next to Ben's Beneš network, 12 shown + 3,000 random cases."""
    check(run("stage1_golden", [REPO / "switch.vhd", REPO / "permutation_network.vhd", "benes_addr32.vhd",
                                ROOT / "stages" / "stage1_golden_check.vhd"],
              "stage1_golden_check", "test_stage1_golden", waves=True,
              env={"STAGE1_RESULTS": str(ROOT / "results" / "stage1_golden.txt")}))


# ---------------------------------------------------------------- attack simulation
ATTACK_SRC = REQUEST_PATH_SRC + ["key_gen.vhd", "key_storage.vhd", "amtd_sim_top.vhd"]

# Michael (Dec 3): the same front end with the RAM behind it, so data can be stored and retrieved.
MEM_TOP_SRC = REQUEST_PATH_SRC + ["key_gen.vhd", "key_storage.vhd",
                                  "amtd_ram.vhd", "amtd_mem_top.vhd"]


def test_mem_top():
    """Front end + RAM: a word survives a churn at the same logical address."""
    check(run("mem_top", MEM_TOP_SRC, "amtd_mem_top", "test_mem_top", waves=True))


# The arbiter and its parts live at the repo root. Package first: VHDL needs a
# declaration analysed before anything that uses it.
ARBITER_SRC = [ROOT.parent / f for f in
               ("toplevel_pkg.vhd", "watchdog.vhd", "arbiter_fsm.vhd",
                "arbiter_bus_mux_controller.vhd", "arbiter_outregister.vhd",
                "arbiter_demux.vhd", "arbiter_toplevel.vhd")]


def test_arbiter():
    """Arbiter alone: priority, grant handshake, valid gating, anti-starvation."""
    check(run("arbiter", ARBITER_SRC, "arbiter_toplevel", "test_arbiter", waves=True))


# Everything together: address path, the real arbiter, and the RAM.
ARB_TOP_SRC = ARBITER_SRC + REQUEST_PATH_SRC + ["key_gen.vhd", "key_storage.vhd",
                                                "amtd_ram.vhd", "amtd_arb_top.vhd"]


def test_arb_top():
    """Address path + arbiter + RAM: data survives a churn, with both masters busy."""
    check(run("arb_top", ARB_TOP_SRC, "amtd_arb_top", "test_arb_top", waves=True))


# Dec 3: Ben's Churn Engine -> Brenden's Flag Table (Michael found they did not fit directly)
def test_churn_flag_bridge():
    """Engine's physical flag events -> logical Flag Table writes, erased bits, row search, Epoch."""
    check(run("churn_flag_bridge", [REPO / "switch.vhd", REPO / "permutation_network.vhd", "churn_flag_bridge.vhd"],
              "churn_flag_bridge", "test_churn_flag_bridge", {"ROW_BITS": 4, "BLK_IDX_W": 3}, waves=True))


def test_attack_simulation():
    """Rowhammer attack (simulated) through the AMTD hardware: no AMTD vs fixed key vs churn."""
    results = ROOT / "results" / "attack_results.md"
    check(run("attack", ATTACK_SRC, "amtd_sim_top", "test_attack",
              env={"ATTACK_RESULTS": str(results),
                   "ATTACK_TRACE": str(ROOT / "results" / "attack_trace.json")}))


# ---------------------------------------------------------------- whole system (opt-in, about 1 minute)
@pytest.mark.skipif(os.environ.get("AMTD_SYSTEM") != "1",
                    reason="whole-system test (about 1 minute, 1.5 GB): run with AMTD_SYSTEM=1 pytest -v")
def test_whole_system():
    """Every team block in one simulation: program writes, a full churn under program traffic, full read-back."""
    r = subprocess.run(["bash", str(ROOT / "system" / "run_system.sh")], capture_output=True, text=True)
    assert r.returncode == 0 and "SYSTEM PASS" in r.stdout, r.stdout[-3000:] + r.stderr[-2000:]
