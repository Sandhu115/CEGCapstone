#!/usr/bin/env bash
# =============================================================================
# attack_demo.sh  --  live Rowhammer attack demo (Dec 7 demonstration)
# -----------------------------------------------------------------------------
# 1. Runs the attack simulation: every attacker access goes through the AMTD
#    VHDL in GHDL (KeyGen, KeyStorage, Flag Table, two of Ben's Beneš networks,
#    Mux). A Python model counts how much each DRAM row is disturbed.
# 2. Prints the result table (no AMTD vs churn).
# 3. Copies the new trace next to misc/demo/visualizer/index.html and opens the replay,
#    which starts playing "No AMTD vs churn every 1,900" from access 0.
#
# Usage (from the repo root, venv active):
#   bash misc/demo/attack_demo.sh            run, print, open the replay
#   bash misc/demo/attack_demo.sh --no-open  run and print only (rehearsal / no display)
#   bash misc/demo/attack_demo.sh --replay   skip the run, just open the last replay
# Takes about 10 seconds plus the browser.
# =============================================================================
set -euo pipefail
cd "$(dirname "$0")"                      # misc/demo (the replay pages are in visualizer/ here)
ROOT="$(cd ../.. && pwd)"                 # repo root: the tests run from there, results/ is there

OPEN=1; RUN=1
for a in "$@"; do
    case "$a" in
        --no-open) OPEN=0 ;;
        --replay)  RUN=0 ;;
        *) echo "unknown option: $a" >&2; exit 2 ;;
    esac
done

bold() { printf '\n\033[1m%s\033[0m\n' "$*"; }

if [ "$RUN" = 1 ]; then
    bold "== 1. Attack simulation through the AMTD VHDL (GHDL + cocotb) =="
    start=$(date +%s)
    ( cd "$ROOT" && python3 -m pytest -q -k attack -p no:cacheprovider )
    echo "   took $(( $(date +%s) - start )) s"
    cp "$ROOT"/results/attack_trace.js visualizer/attack_trace.js
fi

[ -f "$ROOT"/results/attack_results.md ] || { echo "no results yet: run without --replay first" >&2; exit 1; }

bold "== 2. Result (attacker reads only the two blocks beside the victim, TRH 1,000 scaled) =="
grep -E '^\| (Configuration|C0 no AMTD|C1 fixed key #1 |C2 churn every (1,900|2,100))' "$ROOT"/results/attack_results.md \
    | awk -F'|' '{ printf "   %-28s %-8s %-6s %-16s %s\n", $2, $3, $5, $6, $9 }'
echo
grep -E '^(No AMTD|Churn:)' "$ROOT"/results/attack_results.md | sed 's/^/   /'

[ "$OPEN" = 1 ] || exit 0
[ -f visualizer/attack_trace.js ] || cp "$ROOT"/results/attack_trace.js visualizer/attack_trace.js

bold "== 3. Opening the replay (No AMTD vs churn every 1,900) =="
page="$PWD/visualizer/live.html"
if grep -qi microsoft /proc/version 2>/dev/null; then          # WSL: open in the Windows browser
    if command -v wslview >/dev/null; then wslview "$page"
    else explorer.exe "$(wslpath -w "$page")" || true; fi     # explorer.exe returns 1 even when it works
elif command -v xdg-open >/dev/null; then
    xdg-open "$page" >/dev/null 2>&1 &
else
    echo "   open this file in a browser: $page"
fi
echo "   If no browser opened: $page"
