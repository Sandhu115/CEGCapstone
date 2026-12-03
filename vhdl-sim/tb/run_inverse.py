"""Standalone runner for test_inverse.py.

Same shape as run_permutation_remap.py: permutation_network.vhd lives at the
REPO ROOT rather than in vhdl-sim/rtl/, and keeping this runner out of the main
suite means iterating on it cannot disturb the other tests.

    cd vhdl-sim
    python3 tb/run_inverse.py

Shorten the exhaustive sweep while iterating:
    AMTD_SWEEP=4096 python3 tb/run_inverse.py
"""

import os
import sys
from pathlib import Path

from cocotb_tools.runner import get_results, get_runner

TB = Path(__file__).resolve().parent
ROOT = TB.parent              # vhdl-sim/
REPO = ROOT.parent            # repo root, where permutation_network.vhd lives

# The RTL is VHDL-2008, and GHDL needs --std=08 on all three steps
# (analyse, elaborate, run), not just the build.
STD = ["--std=08"]


def main():
    build_dir = ROOT / "sim_build" / "inverse"
    runner = get_runner(os.getenv("VHDL_SIM", "ghdl"))

    runner.build(
        sources=[REPO / "switch.vhd", REPO / "permutation_network.vhd"],
        hdl_toplevel="permutation_network",
        build_dir=build_dir,
        build_args=STD,
        always=True,
    )

    try:
        runner.test(
            hdl_toplevel="permutation_network",
            hdl_toplevel_lang="vhdl",
            test_module="test_inverse",
            build_dir=build_dir,
            test_dir=build_dir,     # GHDL mcode keeps the library here; -r must run here
            results_xml=str(build_dir / "results.xml"),
            elab_args=STD,
            test_args=STD,
            extra_env={"PYTHONPATH": str(TB) + os.pathsep + os.environ.get("PYTHONPATH", "")},
        )
    except SystemExit:
        pass    # cocotb exits non-zero on failure; read the results file instead

    total, failed = get_results(build_dir / "results.xml")
    print(f"\n{total - failed}/{total} tests passed")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
