"""Runner for the whole-system Rowhammer attack demo.

    (from the repo root)
    python3 testbenches/cocotb/run_attack_system.py

Writes a table to results/attack_system.md.

Shorten it while iterating:
    AS_HAMMERS=200 AS_TRH=40 python3 testbenches/cocotb/run_attack_system.py
"""

import os
import sys

from cocotb_tools.runner import get_results, get_runner

from amtd_paths import COCOTB_DIR as TB, RESULTS, SIM_BUILD, vhdl

# Order matters: packages and sub-blocks before whatever instantiates them.
SRC = [vhdl(f) for f in (
    "toplevel_pkg.vhd", "watchdog.vhd", "arbiter_fsm.vhd",
    "arbiter_bus_mux_controller.vhd", "arbiter_outregister.vhd",
    "arbiter_demux.vhd", "arbiter_toplevel.vhd", "primitives.vhd",
    "churn_engine_controlpath.vhd", "churn_engine_datapath.vhd",
    "churn_engine.vhd", "switch.vhd", "permutation_network.vhd",
    "benes_addr32.vhd", "nbit_mux2.vhd", "flag_table.vhd",
    "request_path.vhd", "key_gen.vhd", "key_storage.vhd",
    "amtd_ram.vhd", "churn_flag_bridge.vhd", "amtd_system_top.vhd")]


# amtd_system_top uses to_hstring, which is VHDL-2008, and -frelaxed for the
# shared-variable style in the team's older files. The same flags testbenches/scripts/
# run_system.sh uses, and GHDL needs them on all three steps.
STD = ["--std=08", "-frelaxed"]


def main():
    build_dir = SIM_BUILD / "attack_system"
    results = RESULTS / "attack_system.md"
    runner = get_runner(os.getenv("VHDL_SIM", "ghdl"))

    runner.build(sources=SRC, hdl_toplevel="amtd_system_top",
                 build_dir=build_dir, build_args=STD, always=True)
    try:
        runner.test(
            hdl_toplevel="amtd_system_top",
            hdl_toplevel_lang="vhdl",
            test_module="test_attack_system",
            build_dir=build_dir,
            test_dir=build_dir,
            results_xml=str(build_dir / "results.xml"),
            elab_args=STD,
            test_args=STD,
            plusargs=["--ieee-asserts=disable-at-0"],
            extra_env={
                "ATTACK_SYSTEM_RESULTS": str(results),
                "AS_TRH": os.environ.get("AS_TRH", "120"),
                "AS_HAMMERS": os.environ.get("AS_HAMMERS", "900"),
                "PYTHONPATH": str(TB) + os.pathsep
                + os.environ.get("PYTHONPATH", ""),
            },
        )
    except SystemExit:
        pass

    total, failed = get_results(build_dir / "results.xml")
    print(f"\n{total - failed}/{total} tests passed")
    if results.exists():
        print(f"\n{results}\n")
        print(results.read_text())
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
