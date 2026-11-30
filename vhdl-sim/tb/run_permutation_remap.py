"""Standalone runner for test_permutation_remap.py.

Kept separate from test_runner.py on purpose: the real permutation network lives
at the REPO ROOT, not in vhdl-sim/rtl/, and keeping this out of Brenden's suite
means iterating here cannot break his 15 passing tests.

    cd vhdl-sim
    python3 tb/run_permutation_remap.py

Shorten the exhaustive sweep while iterating:
    AMTD_SWEEP=4096 python3 tb/run_permutation_remap.py

To fold it into `pytest -v` once it passes, add this to tb/test_runner.py --
pathlib makes `RTL / <absolute path>` return the absolute path, so his existing
run() helper reaches outside rtl/ unchanged:

    def test_permutation_network_remap():
        root = ROOT.parent
        check(run("perm_remap",
                  [root / "switch.vhd", root / "permutation_network.vhd"],
                  "permutation_network", "test_permutation_remap"))
"""

import os
import sys
from pathlib import Path

from cocotb_tools.runner import get_results, get_runner

TB = Path(__file__).resolve().parent
ROOT = TB.parent              # vhdl-sim/
REPO = ROOT.parent            # the team repo root, where the real RTL lives

# The team's RTL is VHDL-2008, and GHDL needs --std=08 on all three steps
# (analyse, elaborate, run), not just the build.
STD = ["--std=08"]


def main():
    build_dir = ROOT / "sim_build" / "perm_remap"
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
            test_module="test_permutation_remap",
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
