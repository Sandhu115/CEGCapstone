#!/usr/bin/env bash
# =============================================================================
# run_all_tests.sh  --  run every test in the project and keep the proof
# -----------------------------------------------------------------------------
# Runs, in order:
#   1. every team component testbench (testbenches/vhdl/team + team_copies), in GHDL
#   2. the cocotb suite (testbenches/cocotb, 22 tests, Michael's included)
#   3. the whole-system test (every block in one simulation, with Brenden's Flag
#      Table driven by Ben's Churn Engine through churn_flag_bridge), and the
#      checks that must FAIL: the first (behavioural) Churn Engine, the two Dec 2
#      diagram wirings, and a read-first Flag Table
# and saves everything in proofs/<date_time>/:
#   SUMMARY.md / SUMMARY.html   one table: test, owner, what it checks, PASS/FAIL, time
#   logs/          the full terminal output of every run
#   waves/         a waveform (.ghw) per testbench, plus .gtkw files that open
#                  the churn and whole-system waveforms with the signals laid out
#   machine.txt    date, computer, GHDL/Python versions, git commit
#
# Usage (from the repo root, venv active):
#   bash run_all_tests.sh           everything, 19 runs (about 16 minutes, needs about 2 GB free)
#   bash run_all_tests.sh --quick   12 runs, about 1.5 minutes: skips the full churn, planted bugs and system tests
#   bash run_all_tests.sh --full-size   20 runs, about 23 minutes: adds the system test at the real size (+7.5 minutes, needs about 6.5 GB free)
#   bash run_all_tests.sh --no-waves
# Open a waveform:  gtkwave proofs/<date_time>/waves/churn_engine_lite.ghw proofs/<date_time>/waves/churn_engine_lite.gtkw
# =============================================================================
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"            # repo root (this script lives there)
ROOT="${AMTD_REPO:-$HERE}"
C="$ROOT/components"; TBV="$ROOT/testbenches/vhdl"; WAVECFG="$TBV/waves"; SCRIPTS="$ROOT/testbenches/scripts"
COCOTB="$ROOT/testbenches/cocotb"
[ -f "$C/churn_engine/churn_engine.vhd" ] || { echo "components/ not found in $ROOT: run inside the CEGCapstone repo, or set AMTD_REPO" >&2; exit 1; }

QUICK=0; WAVES=1; FULLSIZE=0
for a in "$@"; do
    case "$a" in
        --quick) QUICK=1 ;;
        --full-size) FULLSIZE=1 ;;
        --no-waves) WAVES=0 ;;
        *) echo "unknown option: $a" >&2; exit 2 ;;
    esac
done

STAMP="$(date +%Y-%m-%d_%H%M)"
OUT="$ROOT/proofs/$STAMP"
mkdir -p "$OUT/logs" "$OUT/waves"
BUILD="$ROOT/sim_build/team"
rm -rf "$BUILD"; mkdir -p "$BUILD"

G='\033[32m'; R='\033[31m'; B='\033[1m'; N='\033[0m'
ROWS=()          # "name|owner|checks|result|seconds|log|wave"
FAILS=0

{
    echo "Date:      $(date '+%A %B %-d, %Y %H:%M:%S %Z')"
    echo "Computer:  $(hostname) ($(uname -sr))"
    grep -qi microsoft /proc/version 2>/dev/null && echo "WSL:       yes"
    echo "Memory:    $(free -h 2>/dev/null | awk '/Mem:/ {print $2 " total, " $7 " available"}')"
    echo "GHDL:      $(ghdl --version 2>/dev/null | head -1)"
    echo "Python:    $(python3 --version 2>&1)"
    echo "cocotb:    $(python3 -c 'import cocotb; print(cocotb.__version__)' 2>/dev/null || echo 'not found')"
    echo "Repo:      $ROOT"
    echo "Commit:    $(git -C "$ROOT" log -1 --format='%h %an %ad %s' --date=short 2>/dev/null)"
    echo "Changes:   $(git -C "$ROOT" status --short 2>/dev/null | wc -l) uncommitted file(s)"
} > "$OUT/machine.txt"

printf "${B}== AMTD: every test, with proof ==${N}\n"; cat "$OUT/machine.txt"; echo

# ---------------------------------------------------------------- 1. team testbenches
# every component + the team's own testbenches (their two Beneš testbenches are replaced by the
# updated copies in team_copies/, which keep the same checks for the Dec 2 layout)
TEAM_SRC=$(ls "$C"/*/*.vhd "$TBV"/team/*.vhd | grep -v -e '/tb_permutation_network.vhd$' -e '/tb_double_permutation_network.vhd$')
ghdl -i --std=08 --workdir="$BUILD" $TEAM_SRC "$TBV"/team_copies/*.vhd > "$OUT/logs/ghdl_import.log" 2>&1

# run_tb <name> <owner> <checks> <testbench> <pass text> <timeout s> [stop-time] [wave-opt file] [extra run args] [snapshot stop-time]
#   snapshot stop-time: the test runs without a waveform, then once more up to that time with one (keeps big waveforms small)
run_tb() {
    local name="$1" owner="$2" checks="$3" tb="$4" pass="$5" tmo="$6" stop="${7:-}" wopt="${8:-}" extra="${9:-}" wstop="${10:-}"
    local log="$OUT/logs/$name.log" wave="" args=() t0 rc res
    printf "  %-34s" "$name ($owner)"
    t0=$(date +%s)
    ( cd "$BUILD" && ghdl -m --std=08 --workdir="$BUILD" "$tb" ) > "$log" 2>&1
    if [ "$WAVES" = 1 ] && [ "$wopt" != "NOWAVE" ] && [ -z "$wstop" ]; then
        wave="$OUT/waves/$name.ghw"; args+=("--wave=$wave")
        [ -n "$wopt" ] && args+=("--read-wave-opt=$WAVECFG/$wopt")
    fi
    [ -n "$stop" ] && args+=("--stop-time=$stop")
    ( cd "$BUILD" && timeout "$tmo" ghdl -r --std=08 --workdir="$BUILD" "$tb" --ieee-asserts=disable $extra "${args[@]}" ) >> "$log" 2>&1
    rc=$?
    if grep -qF -- "$pass" "$log" && ! grep -qE '\((assertion|report) (error|failure)\)' "$log" && { [ $rc -eq 0 ] || [ -n "$stop" ]; }; then
        res=PASS; printf "${G}PASS${N}"
    else
        res=FAIL; FAILS=$((FAILS + 1)); printf "${R}FAIL${N} (see logs/$name.log)"
    fi
    local secs=$(( $(date +%s) - t0 ))
    printf "  %4ss  %s\n" "$secs" "$(grep -F -- "$pass" "$log" | head -1 | sed -E 's/^.*\(report note\): //' | cut -c1-70)"
    if [ "$WAVES" = 1 ] && [ -n "$wstop" ]; then
        wave="$OUT/waves/$name.ghw"
        ( cd "$BUILD" && timeout "$tmo" ghdl -r --std=08 --workdir="$BUILD" "$tb" --ieee-asserts=disable $extra \
            --stop-time="$wstop" --wave="$wave" ${wopt:+--read-wave-opt=$WAVECFG/$wopt} ) > "$OUT/logs/${name}_wave_snapshot.log" 2>&1
        ROWS+=("$name|$owner|$checks|$res|$secs|logs/$name.log|waves/$name.ghw (first $wstop)")
        return
    fi
    ROWS+=("$name|$owner|$checks|$res|$secs|logs/$name.log|${wave:+waves/$name.ghw}")
}

printf "${B}1. Team component testbenches (GHDL)${N}\n"
run_tb switch_2x2          Michael "2x2 switch: every input and control case"           switch_tb                  "All tests completed successfully" 60
run_tb benes_network       Ben     "Beneš network PN-01..06: one-to-one, golden vectors, zero key, inverse" tb_permutation_network_v2 "PN PASS: 6 of 6" 120 "" "" "" 30us
run_tb double_network      Ben     "Earlier old/new double network: one-to-one, inverse, rekey"  tb_double_permutation_network "[ALL TESTS PASSED]" 120 100ms "" "" 100us
# Satveer's arbiter test (Dec 2, a85200b) sizes Ben's behavioral_ram to the real 2^19 words: as a signal array that
# needs over 6 GB, so it is built in its own folder with team_copies/lite/behavioral_ram_lite.vhd (same entity and
# behaviour, memory as a variable, about 20 MB). His files and Ben's are compiled unchanged.
ARB_BUILD="$BUILD/arbiter_lite"; mkdir -p "$ARB_BUILD"
ghdl -i --std=08 --workdir="$ARB_BUILD" "$C/arbiter/toplevel_pkg.vhd" "$C/arbiter/watchdog.vhd" "$C"/arbiter/arbiter_*.vhd \
    "$TBV/team/tb_arbiter_toplevel.vhd" "$TBV/team_copies/lite/behavioral_ram_lite.vhd" > "$OUT/logs/ghdl_import_arbiter.log" 2>&1
MAIN_BUILD="$BUILD"; BUILD="$ARB_BUILD"
run_tb arbiter             Satveer "Arbiter (Dec 2, 19-bit RAM): 11 directed and fault tests + 5,000-cycle random scoreboard; RAM model as a variable" tb_arbiter_toplevel "ALL 12 DIRECTED" 120
BUILD="$MAIN_BUILD"
run_tb trng                Ben     "TRNG model: valid handshake, keys change"                tb_trng_sim_model          "VERIFICATION PASSED" 60
run_tb chacha20            Ben     "ChaCha20 core against the RFC 8439 test vector"         tb_chacha20_structural_top "RFC 8439 VERIFICATION PASSED" 120
run_tb register            Ben     "n-bit register: load, hold, reset"                      tb_n_bit_register          "All register tests completed successfully" 60 1ms
run_tb behavioral_ram      Ben     "Tagged behavioural RAM: read, write, reset"            behavioral_ram_tb          "All behavioral_ram tests passed" 60
if [ "$QUICK" = 0 ]; then
    run_tb churn_engine_full Ben "Churn Engine (structural): full churn of 65,536 rows x 8 blocks, every block checked" tb_churn_engine_lite "SUCCESS: Full 65,536-row" 900 "" NOWAVE "--max-stack-alloc=0"
    if [ "$WAVES" = 1 ]; then
        # the full run is 4.3 M cycles: keep a waveform of the fill and the first ~15,000 churn cycles
        ( cd "$BUILD" && timeout 300 ghdl -r --std=08 --workdir="$BUILD" tb_churn_engine_lite --ieee-asserts=disable \
            --stop-time=800us --read-wave-opt="$WAVECFG/churn_engine_lite.opt" --wave="$OUT/waves/churn_engine_lite.ghw" ) \
            > "$OUT/logs/churn_engine_wave_snapshot.log" 2>&1
        ROWS[${#ROWS[@]}-1]="${ROWS[${#ROWS[@]}-1]%|*}|waves/churn_engine_lite.ghw (first 800 µs)"
    fi
fi

# ---------------------------------------------------------------- 2. cocotb suite
printf "\n${B}2. The cocotb suite (KeyGen, KeyStorage, Flag Table, bridge, Mux, RAM, request path, mem and arbiter tops, churn model, attack)${N}\n"
printf "  %-34s" "cocotb suite (Brenden)"
t0=$(date +%s)
( cd "$ROOT" && python3 -m pytest -v -p no:cacheprovider --junitxml="$OUT/logs/pytest_results.xml" ) > "$OUT/logs/cocotb_suite.log" 2>&1
rc=$?
line=$(grep -E '[0-9]+ passed' "$OUT/logs/cocotb_suite.log" | tail -1 | sed -E 's/=//g; s/^ +//')
if [ $rc -eq 0 ]; then res=PASS; printf "${G}PASS${N}"; else res=FAIL; FAILS=$((FAILS + 1)); printf "${R}FAIL${N}"; fi
secs=$(( $(date +%s) - t0 )); printf "  %4ss  %s\n" "$secs" "$line"
ROWS+=("cocotb_suite|Brenden, Michael|Each component against the Python golden model, Michael's arbiter and amtd_arb_top tests, and the engine-to-Flag-Table bridge ($line)|$res|$secs|logs/cocotb_suite.log|waves/cocotb_*.ghw")
if [ "$WAVES" = 1 ]; then
    for w in "$ROOT"/sim_build/*/*.ghw; do
        [ -f "$w" ] || continue
        cp "$w" "$OUT/waves/cocotb_$(basename "$(dirname "$w")")_$(basename "$w")"
    done
    cp "$WAVECFG/demo_wave.gtkw" "$OUT/waves/" 2>/dev/null || true
fi

# ---------------------------------------------------------------- 2b. Michael's network checks + planted bugs
printf "\n${B}2b. Michael's Beneš checks, and planted bugs (tests that must FAIL on purpose)${N}\n"
py_check() {   # name owner what script success-text
    printf "  %-34s" "$1 ($2)"
    t0=$(date +%s)
    ( cd "$ROOT" && python3 "$4" ) > "$OUT/logs/$1.log" 2>&1
    rc=$?
    if [ $rc -eq 0 ] && grep -q "$5" "$OUT/logs/$1.log"; then res=PASS; printf "${G}PASS${N}"; else res=FAIL; FAILS=$((FAILS + 1)); printf "${R}FAIL${N}"; fi
    secs=$(( $(date +%s) - t0 ))
    printf "  %4ss  %s\n" "$secs" "$(grep -E "$5" "$OUT/logs/$1.log" | tail -1 | sed -E 's/^ +//' | cut -c1-70)"
    ROWS+=("$1|$2|$3|$res|$secs|logs/$1.log|")
}
py_check michael_remap    Michael "Address remap through Ben's network: zero key, pass-through bits, exhaustive key, random keys (5 tests)" testbenches/cocotb/run_permutation_remap.py "5/5 tests passed"
py_check michael_inverse  Michael "The reversed key is the exact inverse: round trips, true inverse, unreversed key fails (5 tests)" testbenches/cocotb/run_inverse.py "5/5 tests passed"
py_check michael_mutation Michael "Golden model on a placeholder network with 2 planted faults: must agree with the good build, catch both bad ones" testbenches/cocotb/run_mutation.py "catches both planted faults"
if [ "$QUICK" = 0 ]; then
    printf "  %-34s" "planted bugs (Brenden)"
    t0=$(date +%s)
    ( cd "$ROOT" && python3 testbenches/cocotb/run_planted_bugs.py ) > "$OUT/logs/planted_bugs.log" 2>&1
    rc=$?
    line=$(grep -oE '[0-9]+ of [0-9]+ planted bugs caught' "$OUT/logs/planted_bugs.log" | tail -1)
    if [ $rc -eq 0 ]; then res=PASS; printf "${G}PASS${N}"; else res=FAIL; FAILS=$((FAILS + 1)); printf "${R}FAIL${N}"; fi
    secs=$(( $(date +%s) - t0 )); printf "  %4ss  %s\n" "$secs" "${line:-see log}"
    cp "$ROOT/results/planted_bugs.md" "$OUT/" 2>/dev/null || true
    ROWS+=("planted_bugs|Brenden|One realistic bug at a time in a copy of each of my components; its tests must fail (${line:-?}; table in planted_bugs.md)|$res|$secs|logs/planted_bugs.log|")
fi

# ---------------------------------------------------------------- 3. whole system
if [ "$QUICK" = 0 ]; then
    printf "\n${B}3. Whole system: every block in one simulation${N}\n"
    printf "  %-34s" "whole system (all four)"
    t0=$(date +%s)
    ( cd "$ROOT" && bash "$SCRIPTS/run_system.sh" --trace ) > "$OUT/logs/whole_system.log" 2>&1
    rc=$?
    cp "$ROOT/sim_build/system/system.log" "$OUT/logs/whole_system_full.log" 2>/dev/null
    if [ $rc -eq 0 ] && grep -q "SYSTEM PASS" "$OUT/logs/whole_system.log"; then res=PASS; printf "${G}PASS${N}"; else res=FAIL; FAILS=$((FAILS + 1)); printf "${R}FAIL${N}"; fi
    secs=$(( $(date +%s) - t0 ))
    printf "  %4ss  %s\n" "$secs" "$(grep -oE 'CE-02: .*read mismatches = [0-9]+' "$OUT/logs/whole_system.log" | sed -E 's/ during it \(.*\)//' | cut -c1-70)"
    wave=""
    if [ "$WAVES" = 1 ]; then
        start_ns=$(grep -oE 'Churn started at cycle [0-9]+ \(([0-9]+) ' "$OUT/logs/whole_system_full.log" | grep -oE '\([0-9]+' | tr -d '(')
        start_ns=${start_ns:-5400000}
        stop_us=$(( start_ns / 1000 + 100 ))
        ( cd "$ROOT/sim_build/system" && timeout 600 ghdl -r --std=08 -frelaxed tb_amtd_system -gBLOCKS_PER_ROW=2 -gBLK_IDX_W=1 \
            --ieee-asserts=disable --max-stack-alloc=0 --stop-time=${stop_us}us \
            --read-wave-opt="$WAVECFG/system.opt" --wave="$OUT/waves/whole_system.ghw" ) \
            > "$OUT/logs/whole_system_wave_snapshot.log" 2>&1
        wave="waves/whole_system.ghw (to 100 µs into the churn)"
        sed "s/__START__/$(( start_ns * 1000000 + 2000000000 ))/g" "$WAVECFG/system.gtkw" > "$OUT/waves/system.gtkw"
    fi
    ROWS+=("whole_system|all four|DI-01, CE-02, CE-03, CE-05: write every block, churn with program traffic, read every block back (Brenden's Flag Table driven by Ben's engine through churn_flag_bridge)|$res|$secs|logs/whole_system.log|$wave")
    cp "$ROOT/results/churn_trace.js" "$OUT/" 2>/dev/null || true

    # the same test must FAIL on Ben's first (behavioural) engine: proof the system test catches the lost-write race
    printf "  %-34s" "race check (first engine)"
    t0=$(date +%s)
    ( cd "$ROOT" && AMTD_BUILD="$ROOT/sim_build/system_behav" bash "$SCRIPTS/run_system.sh" --behavioural ) > "$OUT/logs/race_check_behavioural_engine.log" 2>&1
    lost=$(grep -oE 'writes to the block just read: [0-9]+' "$OUT/logs/race_check_behavioural_engine.log" | grep -oE '[0-9]+$')
    if grep -q "SYSTEM FAIL" "$OUT/logs/race_check_behavioural_engine.log" && [ "${lost:-0}" -gt 0 ]; then
        res=PASS; printf "${G}PASS${N}"; else res=FAIL; FAILS=$((FAILS + 1)); printf "${R}FAIL${N}"; fi
    secs=$(( $(date +%s) - t0 ))
    printf "  %4ss  %s\n" "$secs" "first engine caught: ${lost:-?} writes hit a block mid-move"
    ROWS+=("race_check|Brenden|The same system test on Ben's first, behavioural engine must FAIL (lost-write race): ${lost:-?} writes hit the block being moved|$res|$secs|logs/race_check_behavioural_engine.log|")

    # Dec 2 system diagram, wired literally: both versions must FAIL (that is why the built system differs there)
    diagram_check() {   # name  option  what
        printf "  %-34s" "$1"
        t0=$(date +%s)
        ( cd "$ROOT" && AMTD_BUILD="$ROOT/sim_build/system_$1" bash "$SCRIPTS/run_system.sh" "$2" ) > "$OUT/logs/$1.log" 2>&1
        bad=$(grep -oE 'SYSTEM FAIL: .*' "$OUT/logs/$1.log" | sed -E 's/SYSTEM FAIL: //; s/;.*//')
        if [ -n "$bad" ]; then res=PASS; printf "${G}PASS${N}"; else res=FAIL; FAILS=$((FAILS + 1)); printf "${R}FAIL${N}"; fi
        secs=$(( $(date +%s) - t0 ))
        printf "  %4ss  %s\n" "$secs" "caught: ${bad:-nothing}"
        ROWS+=("$1|Brenden|$3 must FAIL: ${bad:-nothing caught}|$res|$secs|logs/$1.log|")
    }
    diagram_check diagram_ram_check  --diagram-ram  "Same system test with the RAM wired exactly as drawn (no read strobe)"
    diagram_check diagram_buff_check --diagram-buff "Same system test with Buff choosing the engine's write data, as drawn, instead of holding the program"
    # Dec 3: Brenden's Flag Table driven by Ben's engine through churn_flag_bridge must be WRITE_FIRST
    diagram_check read_first_check --read-first "Same system test with the Flag Table read-first (write-first forwarding switched off)"

    # the real size (8 blocks per line, 524,288 blocks): about 7 minutes and 6.1 GB, so only on request
    if [ "$FULLSIZE" = 1 ]; then
        printf "  %-34s" "whole system, full size (all four)"
        t0=$(date +%s)
        ( cd "$ROOT" && AMTD_BUILD="$ROOT/sim_build/system_full" bash "$SCRIPTS/run_system.sh" --full ) > "$OUT/logs/whole_system_full_size.log" 2>&1
        rc=$?
        if [ $rc -eq 0 ] && grep -q "SYSTEM PASS" "$OUT/logs/whole_system_full_size.log"; then res=PASS; printf "${G}PASS${N}"; else res=FAIL; FAILS=$((FAILS + 1)); printf "${R}FAIL${N}"; fi
        secs=$(( $(date +%s) - t0 ))
        printf "  %4ss  %s\n" "$secs" "$(grep -oE 'CE-02: .*read mismatches = [0-9]+' "$OUT/logs/whole_system_full_size.log" | sed -E 's/ during it \(.*\)//' | cut -c1-70)"
        ROWS+=("whole_system_full_size|all four|The same system test at the real size: 8 blocks per line, 524,288 blocks (2 MB)|$res|$secs|logs/whole_system_full_size.log|")
    fi
fi

# ---------------------------------------------------------------- GTKWave layouts for the two big waveforms
if [ "$WAVES" = 1 ]; then
    for spec in churn_engine_lite; do
        f="$WAVECFG/$spec.gtkw"
        [ -f "$f" ] && cp "$f" "$OUT/waves/"
    done
fi

# ---------------------------------------------------------------- summary
TOTAL=${#ROWS[@]}
{
    echo "# AMTD test proof, $(date '+%B %-d, %Y %H:%M')"
    echo
    echo '```'; cat "$OUT/machine.txt"; echo '```'
    echo
    echo "**Result: $((TOTAL - FAILS)) of $TOTAL test runs passed.**"
    echo
    echo "| Test | Owner | What it checks | Result | Time | Log | Waveform |"
    echo "|---|---|---|---|---|---|---|"
    for r in "${ROWS[@]}"; do
        IFS='|' read -r n o c res s l w <<< "$r"
        echo "| $n | $o | $c | **$res** | ${s} s | $l | ${w:-—} |"
    done
    echo
    echo "Open a waveform: \`gtkwave waves/<name>.ghw\` (for the churn and the whole system, add the matching \`.gtkw\` file to get the signals laid out)."
    if [ "$FULLSIZE" = 1 ]; then
        echo "Not run here: Ben's original \`churn_engine_tb.vhd\` (same test as churn_engine_full, but needs about 5.5 GB of memory)."
    else
        echo "Not run here: Ben's original \`churn_engine_tb.vhd\` (same test as churn_engine_full, but needs about 5.5 GB of memory) and the full-size system test (\`bash run_all_tests.sh --full-size\`, +7 minutes, 6.1 GB)."
    fi
} > "$OUT/SUMMARY.md"

{
    echo '<!DOCTYPE html><html lang="en"><head><meta charset="utf-8"><title>AMTD test proof</title><style>'
    echo 'body{font:15px/1.5 system-ui,"Segoe UI",sans-serif;margin:32px;color:#14212b}table{border-collapse:collapse;margin-top:16px}'
    echo 'th,td{border:1px solid #d5dde2;padding:6px 10px;text-align:left;vertical-align:top}th{background:#1f3864;color:#fff}'
    echo '.PASS{color:#0e7a3a;font-weight:700}.FAIL{color:#c62828;font-weight:700}pre{background:#f4f7f8;padding:12px}</style></head><body>'
    echo "<h1>AMTD test proof</h1><pre>$(cat "$OUT/machine.txt")</pre><p><b>Result: $((TOTAL - FAILS)) of $TOTAL test runs passed.</b></p>"
    echo '<table><tr><th>Test</th><th>Owner</th><th>What it checks</th><th>Result</th><th>Time</th><th>Log</th><th>Waveform</th></tr>'
    for r in "${ROWS[@]}"; do
        IFS='|' read -r n o c res s l w <<< "$r"
        echo "<tr><td>$n</td><td>$o</td><td>$c</td><td class=\"$res\">$res</td><td>${s} s</td><td><a href=\"$l\">$l</a></td><td>${w:-—}</td></tr>"
    done
    echo '</table></body></html>'
} > "$OUT/SUMMARY.html"

echo
if [ "$FAILS" = 0 ]; then printf "${G}${B}ALL $TOTAL TEST RUNS PASSED${N}\n"; else printf "${R}${B}$FAILS of $TOTAL TEST RUNS FAILED${N}\n"; fi
echo "Proof saved in: proofs/$STAMP/  (SUMMARY.md / SUMMARY.html, logs/, waves/, machine.txt)"
[ "$FAILS" = 0 ]
