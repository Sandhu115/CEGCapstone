"""One-command entry point:  pytest -v      (run from the vhdl-sim folder)

Builds each AMTD component with GHDL and runs its cocotb tests:
  RAM               rtl/amtd_ram.vhd           tb/test_ram.py
  n-bit 2:1 mux     rtl/nbit_mux2.vhd          tb/test_mux.py
  KeyStorage        rtl/key_storage.vhd        tb/test_key_storage.py
  KeyGen            rtl/key_gen.vhd            tb/test_key_gen.py
  Flag Table        rtl/flag_table.vhd         tb/test_flag_table.py
  Request path      rtl/request_path.vhd (+ the parts above and the Beneš stub)
                                               tb/test_request_path.py
  Attack simulation rtl/amtd_sim_top.vhd (KeyGen + KeyStorage + request path)
                                               tb/test_attack.py  -> results/attack_results.md

Waveforms (.ghw) land in sim_build/<config>/ for the configs run with waves=True.
Use NVC instead of GHDL:  VHDL_SIM=nvc pytest -v
"""

import os
from pathlib import Path

from cocotb_tools.runner import get_results, get_runner

ROOT = Path(__file__).resolve().parent.parent
TB_DIR = ROOT / "tb"
RTL = ROOT / "rtl"
VHDL_SIM = os.getenv("VHDL_SIM", "ghdl")


def run(config, sources, toplevel, test_module, params=None, env=None, waves=False):
    build_dir = ROOT / "sim_build" / config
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
              {"REGISTERED_READ": True}, {"FLAG_LATENCY": "1"}, waves=True))


def test_flag_table_combinational():
    """0-cycle read (distributed RAM), for a combinational Beneš network."""
    check(run("flags_comb", ["flag_table.vhd"], "flag_table", "test_flag_table",
              {"REGISTERED_READ": False}, {"FLAG_LATENCY": "0"}))


# ---------------------------------------------------------------- integration
# switch.vhd and permutation_network.vhd live at the repo root, not in rtl/.
# run() does `RTL / s`, and pathlib returns an absolute path unchanged, so
# absolute entries reach outside rtl/ as they are.
# amtd_benes_stub.vhd is deliberately no longer built here -- it stays in the
# repo as a mutation-test target (INJECT_BUG), not as part of the design.
REQUEST_PATH_SRC = [ROOT.parent / "switch.vhd",
                    ROOT.parent / "permutation_network.vhd",
                    "benes_addr32.vhd", "nbit_mux2.vhd",
                    "flag_table.vhd", "request_path.vhd"]


def test_demo_waveform():
    """~20 cycles for GTKWave: one block's Mov flips and its physical address moves to the NEW key."""
    check(run("demo_wave", REQUEST_PATH_SRC, "request_path", "test_demo_wave", waves=True,
              env={"DEMO_RESULTS": str(ROOT / "results" / "demo_waveform.txt")}))


def test_request_path():
    """Flag Table + Beneš 'Old' + Beneš 'New' + Old/New Mux, checked against the golden model."""
    check(run("request_path", REQUEST_PATH_SRC, "request_path", "test_request_path", waves=True))


# ---------------------------------------------------------------- attack simulation
ATTACK_SRC = REQUEST_PATH_SRC + ["key_gen.vhd", "key_storage.vhd", "amtd_sim_top.vhd"]

# Same front end, with the RAM behind it, so data can be stored and retrieved.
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


def test_attack_simulation():
    """Rowhammer attack (simulated) through the AMTD hardware: no AMTD vs fixed key vs churn."""
    results = ROOT / "results" / "attack_results.md"
    check(run("attack", ATTACK_SRC, "amtd_sim_top", "test_attack",
              env={"ATTACK_RESULTS": str(results),
                   "ATTACK_TRACE": str(ROOT / "results" / "attack_trace.json")}))
