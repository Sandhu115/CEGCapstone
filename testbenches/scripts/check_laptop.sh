#!/usr/bin/env bash
# =============================================================================
# check_laptop.sh  --  can this computer run the AMTD demo? (about 30 seconds)
# -----------------------------------------------------------------------------
# Checks the tools, the memory and the repo, runs two tiny tests, and says
# which parts of the demo will work here. Changes nothing.
#   cd ~/CEGCapstone && bash testbenches/scripts/check_laptop.sh      (venv active)
# Paste the output to Claude (or the group) if anything says NO.
# =============================================================================
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"                    # testbenches/scripts
ROOT="${AMTD_REPO:-$(cd "$HERE/../.." && pwd)}"          # repo root
C="$ROOT/components"
G='\033[32m'; R='\033[31m'; Y='\033[33m'; B='\033[1m'; N='\033[0m'
ok()   { printf "  ${G}OK${N}    %s\n" "$*"; }
bad()  { printf "  ${R}NO${N}    %s\n" "$*"; BAD=$((BAD + 1)); }
warn() { printf "  ${Y}NOTE${N}  %s\n" "$*"; }
BAD=0

printf "${B}== AMTD laptop check ==${N}\n"
echo "  $(date '+%Y-%m-%d %H:%M')  on $(hostname)"

printf "\n${B}Computer${N}\n"
if grep -qi microsoft /proc/version 2>/dev/null; then ok "running in WSL (Windows)"; WSL=1; else WSL=0; ok "running on $(uname -s)"; fi
cores=$(nproc 2>/dev/null || echo 1); ok "$cores CPU cores"
mem_total=$(free -m | awk '/Mem:/ {print $2}'); mem_free=$(free -m | awk '/Mem:/ {print $7}')
echo "        memory this Linux can use: $((mem_total / 1024)).$(( (mem_total % 1024) * 10 / 1024 )) GB total, $((mem_free / 1024)).$(( (mem_free % 1024) * 10 / 1024 )) GB free right now"
[ "$WSL" = 1 ] && echo "        (WSL gets half of the laptop's RAM by default; Windows itself uses the rest)"
disk_free=$(df -m "$ROOT" | awk 'NR==2 {print $4}')
if [ "$disk_free" -gt 2000 ]; then ok "$((disk_free / 1024)) GB free disk"; else bad "only $disk_free MB free disk (the proof run writes about 150 MB)"; fi

printf "\n${B}Tools${N}\n"
if command -v ghdl >/dev/null; then ok "$(ghdl --version | head -1)"; else bad "GHDL not found (run setup_ghdl_cocotb.sh)"; fi
if python3 -c 'import cocotb' 2>/dev/null; then ok "cocotb $(python3 -c 'import cocotb; print(cocotb.__version__)')"; else bad "cocotb not found: did you run 'source .venv/bin/activate'?"; fi
if python3 -c 'import pytest' 2>/dev/null; then ok "pytest $(python3 -c 'import pytest; print(pytest.__version__)')"; else bad "pytest not found"; fi
if command -v gtkwave >/dev/null; then ok "GTKWave (to open waveforms)"; else warn "GTKWave not found: waveforms can't be opened here (sudo apt install gtkwave)"; fi
if [ "$WSL" = 1 ]; then
    if command -v wslview >/dev/null || command -v explorer.exe >/dev/null; then ok "can open the replay pages in the Windows browser"; else warn "can't open a browser from WSL: open misc/demo/visualizer/*.html by hand"; fi
fi

printf "\n${B}Repo${N}\n"
if [ -f "$C/churn_engine/churn_engine.vhd" ] && [ -f "$C/arbiter/arbiter_toplevel.vhd" ]; then
    ok "team VHDL found in $ROOT"
    git -C "$ROOT" log -1 --format='        latest commit: %h %an %ad %s' --date=short 2>/dev/null
else
    bad "components/ not found in $ROOT: run this inside the CEGCapstone repo, or export AMTD_REPO=~/CEGCapstone"
fi
MISSING=0
for f in run_all_tests.sh testbenches/scripts/run_system.sh misc/demo/live_demo.sh testbenches/vhdl/team_copies/tb_churn_engine_lite.vhd \
         components/flag_table/churn_flag_bridge.vhd misc/demo/visualizer/index.html misc/demo/visualizer/churn.html; do
    [ -f "$ROOT/$f" ] || { bad "missing $f (pull the reorganized repo)"; MISSING=1; }
done
[ "$MISSING" = 0 ] && ok "reorganized repo (Dec 3) files present"

printf "\n${B}Two tiny tests${N}\n"
T=$(mktemp -d)
if ( cd "$T" && ghdl -a --std=08 "$C/address_permutation/switch.vhd" "$ROOT/testbenches/vhdl/team/switch_tb.vhd" && ghdl -e --std=08 switch_tb && ghdl -r --std=08 switch_tb ) 2>&1 | grep -q "All tests completed successfully"; then
    ok "GHDL runs Michael's switch testbench"
else
    bad "GHDL could not run switch_tb"
fi
rm -rf "$T"
if ( cd "$ROOT" && timeout 180 python3 -m pytest -q -p no:cacheprovider -k "key_storage" ) > /tmp/amtd_check_pytest.log 2>&1; then
    ok "cocotb runs (KeyStorage test passed)"
else
    bad "cocotb test failed: see /tmp/amtd_check_pytest.log"
fi

printf "\n${B}What will work on this computer${N}\n"
need() {  # need <MB> <what>
    if [ "$mem_free" -ge "$1" ]; then ok "$2"; else bad "$2 (needs about $(( $1 / 1024 )).$(( ($1 % 1024) * 10 / 1024 )) GB free, you have $((mem_free / 1024)).$(( (mem_free % 1024) * 10 / 1024 )) GB)"; fi
}
need 800  "all component testbenches and 21 of the 22 cocotb tests"
need 6000 "the 22nd cocotb test (RAM at full diagram size, peaks at 5.5 GB; skipped automatically below that)"
need 600  "Ben's full churn, low-memory testbench (testbenches/vhdl/team_copies/tb_churn_engine_lite.vhd, about 2 minutes)"
need 2100 "the whole-system test and live_demo.sh (about 1.8 GB)"
need 6600 "the full-size whole-system test (testbenches/scripts/run_system.sh --full, 6.1 GB since Dec 3)"
need 6200 "Ben's original churn_engine_tb.vhd (about 5.5 GB)"

echo
if [ "$BAD" = 0 ]; then
    printf "${G}${B}Everything checked works here.${N}\n"
else
    printf "${Y}${B}$BAD item(s) said NO.${N} The demo itself only needs the first three lines above.\n"
    [ "$WSL" = 1 ] && echo "To give WSL more memory: in Windows, create C:\\Users\\<you>\\.wslconfig with two lines:  [wsl2]  and  memory=6GB  then run 'wsl --shutdown' in PowerShell and reopen Ubuntu."
fi
