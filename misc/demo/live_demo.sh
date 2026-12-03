#!/usr/bin/env bash
# =============================================================================
# live_demo.sh  --  Part 1 of the Dec 7 demonstration: the whole system, live
# -----------------------------------------------------------------------------
#   Step 1  Whole-system test (about 1 minute): every team block in one
#           simulation. The program writes all 131,072 blocks, Ben's Churn
#           Engine moves every one of them through Satveer's Arbiter while the
#           program keeps reading and writing, then every block is read back.
#           Opens the churn replay (misc/demo/visualizer/churn.html) of the run.
#   Step 2  Rowhammer attack (about 10 seconds) through the AMTD VHDL, then the
#           attack replay: no AMTD vs churn every 1,900 accesses.
#
# Usage (from the repo root, venv active):
#   bash misc/demo/live_demo.sh             run both steps, pause before each, open both pages
#   bash misc/demo/live_demo.sh --no-pause  don't wait for Enter between steps
#   bash misc/demo/live_demo.sh --no-open   rehearsal without a browser
# Needs about 2 GB of free memory (the RAM model holds 131,072 words, plus the Flag Table).
# =============================================================================
set -euo pipefail
cd "$(dirname "$0")"                      # misc/demo
ROOT="$(cd ../.. && pwd)"                 # repo root

PAUSE=1; OPEN=1
for a in "$@"; do
    case "$a" in
        --no-pause) PAUSE=0 ;;
        --no-open)  OPEN=0 ;;
        *) echo "unknown option: $a" >&2; exit 2 ;;
    esac
done

bold()  { printf '\n\033[1m%s\033[0m\n' "$*"; }
pause() { if [ "$PAUSE" = 1 ]; then read -r -p "   [Enter] $1 " _; fi; }
open_page() {
    local page="$PWD/visualizer/$1"
    [ "$OPEN" = 1 ] || { echo "   (page: $page)"; return 0; }
    if grep -qi microsoft /proc/version 2>/dev/null; then
        if command -v wslview >/dev/null; then wslview "$page"
        else explorer.exe "$(wslpath -w "$page")" || true; fi
    elif command -v xdg-open >/dev/null; then
        xdg-open "$page" >/dev/null 2>&1 &
    fi
    echo "   If no browser opened: $page"
}

bold "== Step 1: the whole AMTD controller in one simulation =="
echo "   KeyGen, KeyStorage, RAM (Brenden) · Beneš x7 (Ben, Michael's switch) · Churn Engine (Ben) · Arbiter (Satveer)"
pause "to run it"
bash "$ROOT/testbenches/scripts/run_system.sh" --trace
open_page churn_live.html

bold "== Step 2: a Rowhammer attack, with and without AMTD =="
pause "to run the attack"
if [ "$OPEN" = 1 ]; then bash attack_demo.sh; else bash attack_demo.sh --no-open; fi
