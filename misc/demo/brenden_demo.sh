#!/usr/bin/env bash
# =============================================================================
# brenden_demo.sh  --  Brenden's live demo for Mon Dec 7 (KAN-70), about 5 minutes
# -----------------------------------------------------------------------------
#   cd ~/CEGCapstone && bash misc/demo/brenden_demo.sh             live: Enter before each step
#   cd ~/CEGCapstone && bash misc/demo/brenden_demo.sh --no-pause  rehearsal: runs straight through
#
# GO   starts the whole-system test in the background (all four members' code, 1-2 min)
# 1    LIVE: plants 4 bugs, one at a time, in a copy of my components: every one is caught (~30 s)
# 2    LIVE: the real components pass the same tests (~25 s)
# 3    LIVE: the waveform: one block switches from the old key to the new key
# 4    LIVE: back to the whole-system run: 0 wrong reads during a full churn
# 5    PRE-RUN: the runs that must fail (first churn engine, the diagram wired as drawn, a read-first Flag Table), with their times
# 6    PRE-RUN: all 24 planted bugs, with which test caught each and the time
# 7    PRE-RUN: the proof page (every test run, its time, log and waveform)
#
# Before the demo: run  bash run_all_tests.sh --full-size  once (about 23 minutes) so steps 5-7 have their proof.
# The planted bugs go into a copy of the one file (sim_build/planted/); the real file is never changed.
# =============================================================================
set -u
cd "$(dirname "$0")/../.."      # repo root
HERE="$PWD"
PAUSE=1; [[ "${1:-}" == "--no-pause" ]] && PAUSE=0

if [[ -z "${VIRTUAL_ENV:-}" ]]; then
    for v in .venv/bin/activate vhdl-sim/.venv/bin/activate "$HOME/vhdl-sim/.venv/bin/activate"; do
        # shellcheck disable=SC1090
        [[ -f "$v" ]] && { source "$v"; break; }
    done
fi
unset PYTHONPATH

C='\033[1;36m'; G='\033[1;32m'; R='\033[1;31m'; D='\033[2m'; B='\033[1m'; N='\033[0m'
step() { printf "\n${C}== %s ==${N}\n" "$1"; }
say()  { printf "${D}   %s${N}\n" "$1"; }
wait_key() { if [[ $PAUSE == 1 ]]; then read -rp "   [Enter] " _; fi; }
open_file() {
    if command -v wslview >/dev/null 2>&1; then wslview "$1" >/dev/null 2>&1 &
    elif command -v explorer.exe >/dev/null 2>&1; then explorer.exe "$(wslpath -w "$1")" >/dev/null 2>&1 &
    elif command -v xdg-open >/dev/null 2>&1; then xdg-open "$1" >/dev/null 2>&1 &
    else say "open it yourself: $1"; fi
}
timed() { local t0; t0=$(date +%s); "$@"; local rc=$?; say "took $(( $(date +%s) - t0 )) s"; return $rc; }

SYS_OUT="$HERE/sim_build/demo_system.out"; mkdir -p sim_build
SYS_PID=""
cleanup() { [[ -n "$SYS_PID" ]] && kill "$SYS_PID" 2>/dev/null; }
trap cleanup EXIT
trap 'echo; echo "Stopped."; exit 130' INT TERM

PROOF=$(ls -td proofs/20*/ 2>/dev/null | head -1); PROOF=${PROOF%/}

printf "${B}Brenden: verification and the whole-system simulation${N}\n"
say "I built the test system, six of the blocks, and the simulation that runs all four of our parts together."

step "GO  Start the whole-system test: everyone's code in one simulation"
say "KeyGen, KeyStorage, Flag Table, RAM (me) + Beneš networks and Churn Engine (Ben, with Michael's switch) + Arbiter (Satveer)."
say "The program writes every block, the churn moves every block while the program keeps reading,"
say "and a scoreboard checks every single read. It runs in the background while I show the rest."
wait_key
bash testbenches/scripts/run_system.sh > "$SYS_OUT" 2>&1 &
SYS_PID=$!
say "running (pid $SYS_PID)"

step "1/7  LIVE: plant 4 realistic bugs, one at a time, in a copy of my components"
say "A test that has never failed proves nothing. Each bug is one line, the kind of mistake people really make."
wait_key
timed python3 testbenches/cocotb/run_planted_bugs.py --show RAM-2 KS-1 FT-1 RP-1 | grep -v "table:"

step "2/7  LIVE: the real components pass those same tests"
wait_key
t0=$(date +%s)
python3 -m pytest -q -p no:cacheprovider testbenches/cocotb/test_runner.py \
    -k "ram_fpga_size or key_storage or flag_table_combinational or request_path" 2>&1 | tail -n 1
say "took $(( $(date +%s) - t0 )) s"

step "3/7  LIVE: waveform: line 0x1234 (block 0) switches from the old key to the new key"
python3 -m pytest -q -p no:cacheprovider -k "test_demo_waveform" 2>&1 | tail -n 1
if command -v gtkwave >/dev/null 2>&1 && [[ -n "${DISPLAY:-}${WAYLAND_DISPLAY:-}" ]]; then
    gtkwave sim_build/demo_wave/request_path.ghw testbenches/vhdl/waves/demo_wave.gtkw >/dev/null 2>&1 &
    say "GTKWave is opening. Point at Mov going high and physaddress changing in that same cycle."
else
    sed -n '3,20p' results/demo_waveform.txt
fi
wait_key

step "4/7  LIVE: back to the whole-system test"
t0=$(date +%s)
while kill -0 "$SYS_PID" 2>/dev/null; do
    printf "\r   still running... %ss " "$(( $(date +%s) - t0 ))"; sleep 1
done
printf "\r%40s\r" ""
wait "$SYS_PID"; SYS_PID=""
grep -E "engine structural|CE-02:|CE-03:|SYSTEM|took" "$SYS_OUT" | sed -E 's/ during it \([0-9]+ reads, [0-9]+ writes\)//'
if grep -q "SYSTEM PASS" "$SYS_OUT"; then printf "${G}   Every read during a full churn came back correct.${N}\n"
else printf "${R}   Not a pass: see %s${N}\n" "$SYS_OUT"; fi
wait_key

if [[ -z "$PROOF" ]]; then
    say "No proof run found. Run  bash run_all_tests.sh --full-size  the night before (about 23 minutes)."
    exit 0
fi
row_time() { grep -E "^\| $1 \|" "$PROOF/SUMMARY.md" | awk -F'|' '{gsub(/ /,"",$6); print $6}'; }

step "5/7  PRE-RUN ($PROOF): the runs that MUST fail, and do"
say "Together about 6 minutes (each 1-2 minutes), so here is the proof run's log with each run's time."
for spec in "race_check|race_check_behavioural_engine.log|Ben's first churn engine (the lost-write race)" \
            "diagram_ram_check|diagram_ram_check.log|RAM wired exactly as drawn: no read strobe" \
            "diagram_buff_check|diagram_buff_check.log|Buff choosing the engine's write data, as drawn" \
            "read_first_check|read_first_check.log|Flag Table not write-first (the Dec 3 bridge needs it)"; do
    IFS='|' read -r name log what <<< "$spec"
    [[ -f "$PROOF/logs/$log" ]] || continue
    printf "${B}   %s${N}  (took %s)\n" "$what" "$(row_time "$name")"
    grep -E "SYSTEM FAIL" "$PROOF/logs/$log" | sed -E 's/^.*SYSTEM FAIL: /     caught: /'
done
say "The built system passes the same test. Section 1 of my test guide explains each one."
wait_key

step "6/7  PRE-RUN: all 24 planted bugs (about 2 minutes, so not live)"
if [[ -f "$PROOF/logs/planted_bugs.log" ]]; then
    grep -vE "^   table:" "$PROOF/logs/planted_bugs.log" | cut -c1-150
else
    say "Not in this proof run: run  python3 testbenches/cocotb/run_planted_bugs.py  (about 2 minutes)."
fi
wait_key

step "7/7  PRE-RUN: proof page: every test run, its time, log and waveform"
grep -E "test runs passed" "$PROOF/SUMMARY.md" | head -1
[[ -f "$PROOF/SUMMARY.html" ]] && open_file "$HERE/$PROOF/SUMMARY.html" && say "Opened $PROOF/SUMMARY.html"
echo
say "Done."
