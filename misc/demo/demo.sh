#!/usr/bin/env bash
# Brenden's demo segment for Dec 7 (Jira KAN-70), about 5 minutes.
#
#   cd ~/CEGCapstone && bash misc/demo/demo.sh              # live: pauses before each step so you can talk
#   cd ~/CEGCapstone && bash misc/demo/demo.sh --no-pause   # rehearsal: runs straight through
#
# 1. Runs every test (components, request path, churn model, attack simulation).
# 2. Plants a bug live: swaps the Old and New inputs of the Old/New Mux in top_level/request_path.vhd.
# 3. Shows the integration test catching it, then puts the original file back and reruns.
# 4. Opens the request-path waveform in GTKWave: one block moves from the OLD key to the NEW key.
#
# The original request_path.vhd is always restored, even if you press Ctrl+C mid-demo.

set -u
cd "$(dirname "$0")/../.."      # repo root

PAUSE=1
[[ "${1:-}" == "--no-pause" ]] && PAUSE=0

if [[ -z "${VIRTUAL_ENV:-}" && -f .venv/bin/activate ]]; then
    # shellcheck disable=SC1091
    source .venv/bin/activate
fi
unset PYTHONPATH

RP=top_level/request_path.vhd
BACKUP=$(mktemp)
cp "$RP" "$BACKUP"
restore() { cp "$BACKUP" "$RP"; }
cleanup() { restore; rm -f "$BACKUP"; }
trap cleanup EXIT
trap 'echo; echo "Stopped: request_path.vhd restored."; exit 130' INT TERM

step() { printf '\n\033[1;36m== %s ==\033[0m\n' "$1"; }
say()  { printf '\033[2m   %s\033[0m\n' "$1"; }
wait_key() { if [[ $PAUSE == 1 ]]; then read -rp "   [Enter] to continue " _; fi; }

step "1/4  Every block checked against the golden model"
say "cocotb (Python) drives the team's VHDL in GHDL; every output is compared with a Python model."
wait_key
python3 -m pytest -q 2>&1 | tail -n 3

step "2/4  Plant a bug: swap the Old and New inputs of the Old/New Mux"
sed -i 's/A => old_addr, B => new_addr/A => new_addr, B => old_addr/' "$RP"
grep -n "port map (A =>" "$RP"
say "Every address now uses the wrong key. Nothing else changed."
wait_key
python3 -m pytest -q -s -k "test_request_path" 2>&1 \
    | grep -E "AssertionError|FAIL |failed|passed" | grep -v "^\s*$" | head -n 8

step "3/4  Undo the bug and rerun the same test"
restore
grep -n "port map (A =>" "$RP"
wait_key
python3 -m pytest -q -k "test_request_path" 2>&1 | tail -n 1

step "4/4  Waveform: line 0x1234 (block 0) switches from the OLD key to the NEW key"
python3 -m pytest -q -k "test_demo_waveform" 2>&1 | tail -n 1
sed -n '3,30p' results/demo_waveform.txt
if command -v gtkwave >/dev/null 2>&1 && [[ -n "${DISPLAY:-}${WAYLAND_DISPLAY:-}" ]]; then
    say "Opening GTKWave..."
    gtkwave sim_build/demo_wave/request_path.ghw testbenches/vhdl/waves/demo_wave.gtkw >/dev/null 2>&1 &
else
    say "No display found: open it yourself with"
    say "gtkwave sim_build/demo_wave/request_path.ghw testbenches/vhdl/waves/demo_wave.gtkw &"
fi
echo
say "Done. request_path.vhd is back to the original."
