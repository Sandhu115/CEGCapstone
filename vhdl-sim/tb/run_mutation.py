"""Mutation-test runner: build amtd_benes_stub three times and judge each build.

    cd vhdl-sim
    python3 tb/run_mutation.py

Builds INJECT_BUG = 0, 1 and 2 in turn and runs the same comparison against
each. The run as a whole succeeds only if:

    INJECT_BUG=0  the model agrees everywhere
    INJECT_BUG=1  the model catches it (stage 3 stuck straight)
    INJECT_BUG=2  the model catches it (output bit 0 stuck at 0)

Shorten while iterating:
    AMTD_TRIALS=200 python3 tb/run_mutation.py
"""

import os
import sys
from pathlib import Path

from cocotb_tools.runner import get_results, get_runner

TB = Path(__file__).resolve().parent
ROOT = TB.parent              # vhdl-sim/
RTL = ROOT / "rtl"

CASES = [
    (0, "correct build -- the model must AGREE"),
    (1, "stage 3 stuck straight -- the model must CATCH it"),
    (2, "output bit 0 stuck at 0 -- the model must CATCH it"),
]


def run_case(inject: int) -> tuple[int, int]:
    build_dir = ROOT / "sim_build" / f"mutation_{inject}"
    runner = get_runner(os.getenv("VHDL_SIM", "ghdl"))

    runner.build(
        sources=[RTL / "amtd_benes_stub.vhd"],
        hdl_toplevel="amtd_benes_stub",
        build_dir=build_dir,
        parameters={"BLOCK_BITS": 16, "INJECT_BUG": inject},
        always=True,
    )

    try:
        runner.test(
            hdl_toplevel="amtd_benes_stub",
            hdl_toplevel_lang="vhdl",
            test_module="test_mutation",
            parameters={"BLOCK_BITS": 16, "INJECT_BUG": inject},
            build_dir=build_dir,
            test_dir=build_dir,     # GHDL mcode keeps the library here
            results_xml=str(build_dir / "results.xml"),
            plusargs=["--ieee-asserts=disable-at-0"],
            extra_env={
                "AMTD_INJECT": str(inject),
                "AMTD_TRIALS": os.environ.get("AMTD_TRIALS", "2000"),
                "PYTHONPATH": str(TB) + os.pathsep + os.environ.get("PYTHONPATH", ""),
            },
        )
    except SystemExit:
        pass

    return get_results(build_dir / "results.xml")


def main():
    print("=" * 70)
    results = []
    for inject, label in CASES:
        print(f"\n### INJECT_BUG = {inject}: {label}\n")
        total, failed = run_case(inject)
        results.append((inject, label, total, failed))

    print("\n" + "=" * 70)
    print("MUTATION TEST SUMMARY")
    bad = 0
    for inject, label, total, failed in results:
        ok = failed == 0
        bad += 0 if ok else 1
        verdict = "as expected" if ok else "NOT as expected"
        print(f"  INJECT_BUG={inject}  {verdict:<16}  {label}")
    print("=" * 70)
    if bad:
        print(f"\n{bad} of {len(results)} builds behaved unexpectedly.")
    else:
        print("\nThe comparison agrees with the correct build and catches both "
              "planted faults.\nA PASS from these tests means something.")
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
