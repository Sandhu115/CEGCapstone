"""Planted bugs: do Brenden's tests actually catch real mistakes?

    (from the repo root, venv active)
    python3 testbenches/cocotb/run_planted_bugs.py            # all 24 bugs, about 4 minutes
    python3 testbenches/cocotb/run_planted_bugs.py --list     # just print the list
    python3 testbenches/cocotb/run_planted_bugs.py RAM-2 RP-1 # only these
    python3 testbenches/cocotb/run_planted_bugs.py --show RP-1  # also print the exact line that was changed

WHY
  A test that has never failed proves nothing: it might not be able to fail.
  So for every component Brenden wrote, this script makes a COPY of that one
  file, puts ONE realistic bug into the copy (the kind of mistake a person really
  makes: an inverted enable, a swapped wire, a dropped bit, the wrong address
  bits), and runs that component's normal tests with the copy in its place.
  The tests must FAIL. The real file in components/ or top_level/ is never touched.

  A bug counts as CAUGHT only if the design still builds and at least one
  cocotb test fails. A bug that doesn't compile would be caught by the
  compiler, not by the tests, so it is reported as BUILD ERROR and counts as
  not caught.

  System-level checks of the same kind are in run_all_tests.sh (race check on
  Ben's first churn engine, the two Dec 2 diagram wirings, a read-first Flag
  Table), and Michael's run_mutation.py plants 2 bugs in a Beneš network for
  the golden model.

OUTPUT
  A table on screen, and results/planted_bugs.md (bug, which tests caught it,
  time). Exit code 0 only if every bug is caught.
"""

import os
import shutil
import subprocess
import sys
import time
import xml.etree.ElementTree as ET
from pathlib import Path

from amtd_paths import COCOTB_DIR as TB, REPO as ROOT, RESULTS, SIM_BUILD, vhdl

WORK = SIM_BUILD / "planted"

# id, component, file, find, replace, test_runner test, what the bug is, what would go wrong in the system
BUGS = [
    # ---------------------------------------------------------------- RAM
    ("RAM-1", "RAM", "amtd_ram.vhd",
     "elsif WriteEnable = '1' then", "elsif WriteEnable = '0' then",
     "test_ram_fpga_size",
     "Write Enable inverted (active low)",
     "every read would overwrite memory and every write would be lost"),
    ("RAM-2", "RAM", "amtd_ram.vhd",
     "mem(idx) <= DataIn;\n                valid    <= '0';", "mem(idx) <= DataIn;\n                valid    <= '1';",
     "test_ram_fpga_size",
     "OutValid goes high after a WRITE",
     "the Arbiter would take old Dout as read data (the same fault as the diagram_ram_check)"),
    ("RAM-3", "RAM", "amtd_ram.vhd",
     "idx <= to_integer(unsigned(Address(MEM_BITS - 1 downto 0)));",
     "idx <= to_integer(unsigned(Address(MEM_BITS downto 1)));",
     "test_ram_fpga_size",
     "Address decoded one bit too high (uses bits 10..1)",
     "blocks 0 and 1 of a line would share one word: data overwritten"),
    ("RAM-4", "RAM", "amtd_ram.vhd",
     "rd_data <= (others => '0');\n                valid   <= '0';", "rd_data <= (others => '0');",
     "test_ram_fpga_size",
     "Reset doesn't clear OutValid",
     "after a reset the Arbiter could see a read that never happened"),
    # ---------------------------------------------------------------- Old/New Mux
    ("MUX-1", "Old/New Mux", "nbit_mux2.vhd",
     "Y <= B when Sel = '1' else A;", "Y <= A when Sel = '1' else B;",
     "test_mux_32bit",
     "Select inverted",
     "moved blocks would use the OLD key and unmoved ones the NEW key: wrong data everywhere"),
    ("MUX-2", "Old/New Mux", "nbit_mux2.vhd",
     "Y <= B when Sel = '1' else A;", "Y <= (B(N - 1 downto 1) & '0') when Sel = '1' else A;",
     "test_mux_32bit",
     "Bit 0 of the B input stuck at 0",
     "after a move, half the addresses would land one byte off"),
    # ---------------------------------------------------------------- KeyStorage
    ("KS-1", "KeyStorage", "key_storage.vhd",
     "old_r <= new_r;", "old_r <= KeyIn;",
     "test_key_storage",
     "Shift loads the new key into Old instead of moving New to Old",
     "the key the data is under would be lost: no block could be found mid-churn"),
    ("KS-2", "KeyStorage", "key_storage.vhd",
     "                new_r <= (others => '0');\n", "",
     "test_key_storage",
     "Reset doesn't clear the New key",
     "after a reset the two keys would disagree before any churn"),
    ("KS-3", "KeyStorage", "key_storage.vhd",
     "new_r <= KeyIn;", "new_r <= KeyIn(KEY_BITS - 1 downto 1) & '0';",
     "test_key_storage",
     "One key bit dropped on Shift",
     "one switch in the Beneš network would never flip: a weaker key"),
    # ---------------------------------------------------------------- KeyGen
    ("KG-1", "KeyGen", "key_gen.vhd",
     "if Gen = '1' and gen_d = '0' then", "if Gen = '1' then",
     "test_key_gen",
     "New key on Gen's level, not its rising edge",
     "Gen held high would shift the keys every cycle and lose the old key"),
    ("KG-2", "KeyGen", "key_gen.vhd",
     "lfsr(34) xor lfsr(33)", "lfsr(34) xor lfsr(32)",
     "test_key_gen",
     "Wrong LFSR tap (bit 32 instead of 33)",
     "not the maximal-length sequence we documented: keys could repeat sooner"),
    # ---------------------------------------------------------------- Flag Table
    ("FT-1", "Flag Table", "flag_table.vhd",
     "Mov  <= rd_flag(1) xor Epoch;", "Mov  <= rd_flag(1);",
     "test_flag_table_combinational",
     "Epoch not applied when reading Mov",
     "after the first churn every block would still say 'moved': the next churn reads with the wrong key"),
    ("FT-2", "Flag Table", "flag_table.vhd",
     "w_flag <= (MovIn xor Epoch) & BuffIn;", "w_flag <= BuffIn & (MovIn xor Epoch);",
     "test_flag_table_combinational",
     "Mov and Buff swapped when writing",
     "a block in the buffer would be treated as moved, and a moved block as in the buffer"),
    ("FT-3", "Flag Table", "flag_table.vhd",
     "ProgramAddress(OFFSET_BITS + BLOCK_BITS - 1 downto OFFSET_BITS)",
     "ProgramAddress(OFFSET_BITS + BLOCK_BITS - 1 downto OFFSET_BITS + 3)",
     "test_flag_table_combinational",
     "Read side indexed per LINE (old layout) instead of per block",
     "the 8 blocks of a line would share one flag while the engine moves them one at a time"),
    ("FT-4", "Flag Table", "flag_table.vhd",
     "fwd    <= WRITE_FIRST and SetFlags", "fwd    <= false and SetFlags",
     "test_flag_table_write_first",
     "WRITE_FIRST forwarding missing (read-first even when asked for write-first)",
     "a program write slips into a block the engine has just copied: 7,291 wrong reads and 18,259 "
     "wrong blocks in the system test (run_system.sh --read-first)"),
    # ---------------------------------------------------------------- Beneš wrapper (benes_addr32)
    # (Dec 3: Michael's benes_addr32 is now only a port adapter; the 20:5 window is inside Ben's network)
    ("BN-1", "Beneš wrapper", "benes_addr32.vhd",
     "key              => Key,", "key              => (others => '0'),",
     "test_request_path",
     "Key not connected (tied to zero)",
     "no address would be permuted: the defence would do nothing"),
    ("BN-2", "Beneš wrapper", "benes_addr32.vhd",
     "begin\n    u_benes : entity work.permutation_network\n        port map (\n"
     "            logical_address  => Addr,\n            key              => Key,",
     "    signal key_rev : std_logic_vector(55 downto 0);\nbegin\n"
     "    key_rev <= Key(7 downto 0) & Key(15 downto 8) & Key(23 downto 16) & Key(31 downto 24) "
     "& Key(39 downto 32) & Key(47 downto 40) & Key(55 downto 48);\n"
     "    u_benes : entity work.permutation_network\n        port map (\n"
     "            logical_address  => Addr,\n            key              => key_rev,",
     "test_request_path",
     "Key stage bytes reversed (the INVERSE network by mistake)",
     "physical places would be computed with the inverse permutation: data written and read in different places"),
    # ---------------------------------------------------------------- request path (the wiring)
    ("RP-1", "Request path", "request_path.vhd",
     "port map (A => old_addr, B => new_addr,", "port map (A => new_addr, B => old_addr,",
     "test_request_path",
     "Old/New Mux inputs swapped (the live-demo bug)",
     "every address uses the wrong key"),
    ("RP-2", "Request path", "request_path.vhd",
     "Sel => mov_s,", "Sel => '0',",
     "test_request_path",
     "Mux select not wired to Mov (always Old)",
     "after a churn nothing would use the new key: the data would never be found"),
    # ---------------------------------------------------------------- Churn Engine -> Flag Table bridge (Dec 3)
    ("BR-1", "Engine-flag bridge", "churn_flag_bridge.vhd",
     "log_new32(20 downto 5) & blk3 & \"00\" when flag_mov = '1'", "log_old32(20 downto 5) & blk3 & \"00\" when flag_mov = '1'",
     "test_churn_flag_bridge",
     "Mov written at Old^-1 instead of New^-1",
     "the wrong logical block is marked moved: its program reads go to the new place before its data is there"),
    ("BR-2", "Engine-flag bridge", "churn_flag_bridge.vhd",
     "ev_buff <= flag_we and flag_buff and not p_was_read;", "ev_buff <= flag_we and flag_buff;",
     "test_churn_flag_bridge",
     "Second read of a place not ignored",
     "a block already moved gets Buff = 1, Mov = 0 again: the program waits forever or reads the old place"),
    ("BR-3", "Engine-flag bridge", "churn_flag_bridge.vhd",
     "StartChurnOut <= StartChurnIn and (all_done or not lowest_done);", "StartChurnOut <= StartChurnIn;",
     "test_churn_flag_bridge",
     "Engine not held while the row search runs",
     "the engine restarts on a row already done (or makes a new key mid-churn): data moved twice"),
    ("BR-4", "Engine-flag bridge", "churn_flag_bridge.vhd",
     "if flag_we = '1' and not is_x(flag_addr) and q = p_idx then", "if false then",
     "test_churn_flag_bridge",
     "ram_blk_is_erased misses the event of its own cycle (read-first)",
     "the engine stores an already-copied block a second time when a row maps onto itself"),
    ("BR-5", "Engine-flag bridge", "churn_flag_bridge.vhd",
     "if KeyShift = '1' and flip_pend = '1' then", "if KeyShift = '1' then",
     "test_churn_flag_bridge",
     "Epoch flips at every key, including the first one",
     "at the first churn every block would read Mov = 1: the program uses the new key before anything moved"),
]


def failing_tests(build_root: Path) -> tuple[bool, list[str]]:
    """(built and ran, names of failed cocotb tests) from every results.xml under build_root."""
    files = list(build_root.glob("*/results.xml"))
    failed = []
    for f in files:
        try:
            for tc in ET.parse(f).getroot().iter("testcase"):
                if tc.find("failure") is not None or tc.find("error") is not None:
                    failed.append(tc.get("name"))
        except ET.ParseError:
            pass
    return bool(files), failed


def run_bug(bug) -> dict:
    bid, part, fname, find, repl, test, what, why = bug
    work = WORK / bid
    shutil.rmtree(work, ignore_errors=True)
    copy = work / "rtl"
    copy.mkdir(parents=True)
    shutil.copy2(vhdl(fname), copy / fname)
    src = (copy / fname).read_text()
    n = src.count(find)
    if n != 1:
        return dict(id=bid, part=part, what=what, why=why, test=test, caught=False,
                    status=f"SETUP ERROR: the text to change is in {fname} {n} times, not once", by=[], secs=0)
    (copy / fname).write_text(src.replace(find, repl))

    env = {**os.environ, "AMTD_RTL": str(copy), "AMTD_SIM_BUILD": str(work / "build")}
    t0 = time.time()
    r = subprocess.run([sys.executable, "-m", "pytest", "-q", "-p", "no:cacheprovider",
                        str(TB / "test_runner.py"), "-k", test],
                       cwd=ROOT, env=env, capture_output=True, text=True)
    secs = round(time.time() - t0)
    (work / "pytest.log").write_text(r.stdout + r.stderr)
    built, by = failing_tests(work / "build")
    if not built:
        status, caught = "BUILD ERROR (not counted)", False
    elif by:
        status, caught = "CAUGHT", True
    elif r.returncode != 0:
        status, caught = "CAUGHT (pytest failed)", True
    else:
        status, caught = "MISSED", False
    return dict(id=bid, part=part, what=what, why=why, test=test, caught=caught, status=status, by=by, secs=secs)


def main(argv):
    if "--list" in argv:
        for b in BUGS:
            print(f"{b[0]:6} {b[1]:14} {b[6]}")
        return 0
    show = "--show" in argv
    argv = [a for a in argv if a != "--show"]
    chosen = [b for b in BUGS if not argv or b[0] in argv]
    if not chosen:
        print("no such bug id; use --list")
        return 2
    print(f"== Planted bugs: {len(chosen)} realistic bugs, one at a time, each in a copy of its file ==")
    print(f"{'bug':6} {'component':14} {'result':9} {'time':>5}  caught by")
    t_all = time.time()
    rows = []
    for b in chosen:
        if show:
            one = lambda t: " | ".join(x.strip() for x in t.splitlines()) or "(line removed)"
            print(f"{b[0]:6} {b[1]}: {b[6]}\n         in {vhdl(b[2]).relative_to(ROOT)}:  {one(b[3])}\n         becomes:  {one(b[4])}", flush=True)
        res = run_bug(b)
        rows.append(res)
        by = ", ".join(res["by"]) if res["by"] else res["status"]
        print(f"{res['id']:6} {res['part']:14} {('CAUGHT' if res['caught'] else 'NOT CAUGHT'):9} {res['secs']:>4}s  {by}",
              flush=True)
    total = round(time.time() - t_all)
    caught = sum(r["caught"] for r in rows)
    verdict = "ALL CAUGHT" if caught == len(rows) else "SOME BUGS WERE NOT CAUGHT"
    print(f"== {caught} of {len(rows)} planted bugs caught ({verdict}) in {total} s ==")

    out = RESULTS / "planted_bugs.md"
    out.parent.mkdir(exist_ok=True)
    with out.open("w") as f:
        f.write(f"# Planted bugs: {caught} of {len(rows)} caught ({time.strftime('%Y-%m-%d %H:%M')}, {total} s)\n\n")
        f.write("Each bug was put into a copy of its file on its own, and that component's normal tests were run "
                "with the copy in its place. CAUGHT = it still built and at least one test failed.\n\n")
        f.write("| Bug | Component | The bug | What it would break | Result | Caught by | Time |\n|---|---|---|---|---|---|---|\n")
        for r in rows:
            f.write(f"| {r['id']} | {r['part']} | {r['what']} | {r['why']} | **{r['status']}** | "
                    f"{', '.join(r['by']) or '—'} | {r['secs']} s |\n")
    print(f"   table: {out.relative_to(ROOT)}")
    return 0 if caught == len(rows) else 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
