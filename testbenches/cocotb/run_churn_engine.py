"""Runner for test_churn_engine.py -- runs it against BOTH architectures.

    (from the repo root)
    python3 testbenches/cocotb/run_churn_engine.py

churn_engine.vhd declares two architectures of the same entity: `behavioral`,
written first, and `structural`, the control-path/datapath rewrite. The same
stimulus is run against each, through the thin wrappers in
top_level/churn_engine_wrap.vhd, and each run's transaction trace is written to
results/.

The two traces are then compared. A rewrite that claims to reproduce the
original should be shown to do so -- if the structural version issues a
different sequence of reads, writes and flag updates, that is worth knowing
before anyone wires it into a design.
"""

import json
import os
import sys

from cocotb_tools.runner import get_results, get_runner

from amtd_paths import COCOTB_DIR as TB, RESULTS, SIM_BUILD, vhdl

# primitives.vhd holds the building blocks the structural architecture uses.
# Order matters: the structural architecture inside churn_engine.vhd
# instantiates the control path and datapath, so those have to be analysed
# before it, and primitives.vhd before them.
SRC = [vhdl(f) for f in ("primitives.vhd",
                         "churn_engine_controlpath.vhd",
                         "churn_engine_datapath.vhd",
                         "churn_engine.vhd",
                         "churn_engine_wrap.vhd")]

CASES = [("behavioral", "churn_beh_top"),
         ("structural", "churn_str_top")]


def run_one(arch: str, toplevel: str):
    build_dir = SIM_BUILD / f"churn_{arch}"
    trace = RESULTS / f"churn_trace_{arch}.json"
    runner = get_runner(os.getenv("VHDL_SIM", "ghdl"))

    runner.build(sources=SRC, hdl_toplevel=toplevel, build_dir=build_dir,
                 always=True)
    try:
        runner.test(
            hdl_toplevel=toplevel,
            hdl_toplevel_lang="vhdl",
            test_module="test_churn_engine",
            build_dir=build_dir,
            test_dir=build_dir,
            results_xml=str(build_dir / "results.xml"),
            plusargs=["--ieee-asserts=disable-at-0"],
            extra_env={"CHURN_TRACE": str(trace),
                       "PYTHONPATH": str(TB) + os.pathsep
                       + os.environ.get("PYTHONPATH", "")},
        )
    except SystemExit:
        pass
    total, failed = get_results(build_dir / "results.xml")
    return total, failed, trace


def main():
    results = []
    for arch, toplevel in CASES:
        print("=" * 70)
        print(f"### architecture: {arch}")
        print("=" * 70)
        results.append((arch,) + run_one(arch, toplevel))

    print("\n" + "=" * 70)
    print("CHURN ENGINE SUMMARY")
    bad = 0
    for arch, total, failed, _ in results:
        print(f"  {arch:<12} {total - failed}/{total} passed")
        bad += failed

    # Equivalence: did the two architectures do the same thing?
    traces = {}
    for arch, _, _, path in results:
        if path.exists():
            traces[arch] = json.loads(path.read_text())["trace"]

    if len(traces) == 2:
        a, b = traces["behavioral"], traces["structural"]
        if a == b:
            print(f"\n  EQUIVALENT: both architectures produced the same "
                  f"{len(a)} transactions.")
        else:
            bad += 1
            print(f"\n  NOT EQUIVALENT: behavioral made {len(a)} transactions, "
                  f"structural made {len(b)}.")
            for n, (x, y) in enumerate(zip(a, b)):
                if x != y:
                    print(f"    first difference at transaction {n}:")
                    print(f"      behavioral: {x}")
                    print(f"      structural: {y}")
                    break
            else:
                print(f"    identical up to transaction {min(len(a), len(b))}, "
                      f"then one stops")
    else:
        print("\n  (no trace comparison: one of the runs produced none)")

    print("=" * 70)
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
