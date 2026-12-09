"""Runner for the case-by-case system demo.

    (from the repo root)
    python3 testbenches/cocotb/run_demo_cases.py

Writes results/demo_cases.md and a waveform in sim_build/demo_cases/.
"""

import os
import sys

from cocotb_tools.runner import get_results, get_runner

from amtd_paths import COCOTB_DIR as TB, RESULTS, SIM_BUILD, vhdl

# Packages and sub-blocks before whatever instantiates them.
SRC = [vhdl(f) for f in (
    "toplevel_pkg.vhd", "watchdog.vhd", "arbiter_fsm.vhd",
    "arbiter_bus_mux_controller.vhd", "arbiter_outregister.vhd",
    "arbiter_demux.vhd", "arbiter_toplevel.vhd", "primitives.vhd",
    "churn_engine_controlpath.vhd", "churn_engine_datapath.vhd",
    "churn_engine.vhd", "switch.vhd", "permutation_network.vhd",
    "benes_addr32.vhd", "nbit_mux2.vhd", "flag_table.vhd",
    "request_path.vhd", "key_gen.vhd", "key_storage.vhd",
    "amtd_ram.vhd", "churn_flag_bridge.vhd", "amtd_system_top.vhd")]

# amtd_system_top uses to_hstring (VHDL-2008) and the older files need
# -frelaxed. Same flags as testbenches/scripts/run_system.sh, on all three
# GHDL steps.
STD = ["--std=08", "-frelaxed"]


def main():
    build_dir = SIM_BUILD / "demo_cases"
    results = RESULTS / "demo_cases.md"
    runner = get_runner(os.getenv("VHDL_SIM", "ghdl"))

    runner.build(sources=SRC, hdl_toplevel="amtd_system_top",
                 build_dir=build_dir, build_args=STD, always=True)
    try:
        runner.test(
            hdl_toplevel="amtd_system_top",
            hdl_toplevel_lang="vhdl",
            test_module="test_demo_cases",
            build_dir=build_dir,
            test_dir=build_dir,
            results_xml=str(build_dir / "results.xml"),
            elab_args=STD,
            test_args=STD,
            plusargs=["--ieee-asserts=disable-at-0"],
            waves=True,
            extra_env={
                "DEMO_CASES_RESULTS": str(results),
                "DEMO_CASES_KEYS": str(results.with_name("demo_keys.json")),
                "PYTHONPATH": str(TB) + os.pathsep
                + os.environ.get("PYTHONPATH", ""),
            },
        )
    except SystemExit:
        pass

    total, failed = get_results(build_dir / "results.xml")
    print(f"\n{total - failed}/{total} tests passed")
    if results.exists():
        print()
        print(results.read_text())
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
