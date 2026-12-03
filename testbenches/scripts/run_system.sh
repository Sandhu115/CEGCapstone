#!/usr/bin/env bash
# =============================================================================
# run_system.sh  --  build and run the whole-system test (tb_amtd_system.vhd)
# -----------------------------------------------------------------------------
# Uses every team file straight from components/ (Ben's Churn Engine and
# Beneš network, Michael's switch, Satveer's Arbiter, Brenden's KeyGen,
# KeyStorage, RAM, Flag Table and bridge) and top_level/amtd_system_top.vhd. Satveer's toplevel_pkg.vhd sets RAM_ADDR_WIDTH = 19
# since his Dec 2 push (a85200b) and is used as is; an older copy with 12 is
# patched to 19 in the build folder. Nothing in the repo is changed.
#
#   bash testbenches/scripts/run_system.sh            quick: 2 blocks per row (131,072 blocks)
#   bash testbenches/scripts/run_system.sh --full     the real size: 8 blocks per row (524,288 blocks, slow)
#   bash testbenches/scripts/run_system.sh --behavioural          Ben's behavioural engine: shows the lost-write race (FAILS)
#   bash testbenches/scripts/run_system.sh --behavioural --guard  ...with the one-cycle guard in the top level (passes)
#   bash testbenches/scripts/run_system.sh --trace    also write results/churn_trace.js (for misc/demo/visualizer/churn.html)
#   bash testbenches/scripts/run_system.sh --waves    also write sim_build/system/system.ghw (big)
#   bash testbenches/scripts/run_system.sh --diagram-ram    RAM wired exactly as the Dec 2 diagram (no read strobe): FAILS
#   bash testbenches/scripts/run_system.sh --diagram-buff   Buff picks the engine's write data, as drawn, instead of waiting: FAILS
#   bash testbenches/scripts/run_system.sh --flag-model     behavioural flag model (Dec 1) instead of flag_table + churn_flag_bridge
#   bash testbenches/scripts/run_system.sh --read-first     flag_table with write-first switched off: shows why the bridge needs it
# =============================================================================
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"                    # testbenches/scripts
ROOT="${AMTD_REPO:-$(cd "$HERE/../.." && pwd)}"          # repo root
C="$ROOT/components"; T="$ROOT/top_level"; TBV="$ROOT/testbenches/vhdl"
[ -f "$C/churn_engine/churn_engine.vhd" ] || { echo "components/ not found in $ROOT: run inside the CEGCapstone repo, or set AMTD_REPO" >&2; exit 1; }
BUILD="${AMTD_BUILD:-$ROOT/sim_build/system}"   # AMTD_BUILD lets two runs go side by side (brenden_demo.sh)
mkdir -p "$BUILD" "$ROOT/results"

BPR=2; BIW=1; GUARD=false; BEHAV=false; TRACE=""; WAVES=""; DRAM=false; DBUFF=false; FRTL=true; WFIRST=true
for a in "$@"; do
    case "$a" in
        --full)     BPR=8; BIW=3 ;;
        --guard)    GUARD=true ;;
        --behavioural|--behavioral) BEHAV=true ;;
        --trace)    TRACE="$ROOT/results/churn_trace.js" ;;
        --waves)    WAVES="--wave=$BUILD/system.ghw" ;;
        --diagram-ram)  DRAM=true ;;
        --diagram-buff) DBUFF=true ;;
        --flag-model)   FRTL=false ;;
        --read-first)   WFIRST=false ;;
        *) echo "unknown option: $a" >&2; exit 2 ;;
    esac
done

# Satveer's package with a 19-bit RAM word address (65,536 rows x up to 8 blocks)
if grep -qE "RAM_ADDR_WIDTH *: *natural *:= *19;" "$C/arbiter/toplevel_pkg.vhd"; then
    PKG="$C/arbiter/toplevel_pkg.vhd"                       # Satveer's file, unchanged (Dec 2 onward)
else
    sed -E 's/(RAM_ADDR_WIDTH[[:space:]]*:[[:space:]]*natural[[:space:]]*:=[[:space:]]*)12;/\119;/' \
        "$C/arbiter/toplevel_pkg.vhd" > "$BUILD/toplevel_pkg_ram19.vhd"
    grep -q "RAM_ADDR_WIDTH *: *natural *:= *19;" "$BUILD/toplevel_pkg_ram19.vhd" \
        || { echo "could not set RAM_ADDR_WIDTH to 19 in toplevel_pkg.vhd" >&2; exit 1; }
    PKG="$BUILD/toplevel_pkg_ram19.vhd"
    echo "note: toplevel_pkg.vhd has an old RAM_ADDR_WIDTH; using a copy patched to 19"
fi

# Brenden's flag_table; --read-first builds a copy with write-first switched off
FT_SRC="$C/flag_table/flag_table.vhd"
if [ "$WFIRST" = false ]; then
    sed -E 's/(fwd[[:space:]]*<=[[:space:]]*)WRITE_FIRST and/\1false and/' "$C/flag_table/flag_table.vhd" > "$BUILD/flag_table_read_first.vhd"
    grep -q "fwd    <= false and" "$BUILD/flag_table_read_first.vhd" || { echo "could not switch off write-first" >&2; exit 1; }
    FT_SRC="$BUILD/flag_table_read_first.vhd"
fi

SRC=(
    "$PKG"
    "$C/address_permutation/switch.vhd" "$C/address_permutation/permutation_network.vhd"
    "$C/key_generation/primitives.vhd"
    "$C/churn_engine/churn_engine_datapath.vhd" "$C/churn_engine/churn_engine_controlpath.vhd" "$C/churn_engine/churn_engine.vhd"
    "$C/arbiter/watchdog.vhd" "$C/arbiter/arbiter_fsm.vhd" "$C/arbiter/arbiter_bus_mux_controller.vhd"
    "$C/arbiter/arbiter_outregister.vhd" "$C/arbiter/arbiter_demux.vhd" "$C/arbiter/arbiter_toplevel.vhd"
    "$C/key_generation/key_gen.vhd" "$C/key_generation/key_storage.vhd" "$C/memory/amtd_ram.vhd"
    "$FT_SRC" "$C/flag_table/churn_flag_bridge.vhd"
    "$T/amtd_system_top.vhd" "$TBV/system/tb_amtd_system.vhd"
)
cd "$BUILD"
rm -f work-obj08.cf
ghdl -a --std=08 -frelaxed "${SRC[@]}"
ghdl -e --std=08 -frelaxed tb_amtd_system

echo "== AMTD whole-system test: $((65536 * BPR)) blocks, behavioural engine $BEHAV, hazard guard $GUARD, diagram RAM $DRAM, diagram Buff $DBUFF, RTL flag table $FRTL (write-first $WFIRST) =="
start=$(date +%s)
set +e
ghdl -r --std=08 -frelaxed tb_amtd_system \
    -gBLOCKS_PER_ROW=$BPR -gBLK_IDX_W=$BIW -gHAZARD_GUARD=$GUARD -gENGINE_BEHAV=$BEHAV ${TRACE:+-gTRACE_FILE=$TRACE} \
    -gDIAGRAM_RAM=$DRAM -gDIAGRAM_BUFF=$DBUFF -gFLAG_RTL=$FRTL \
    --ieee-asserts=disable --max-stack-alloc=0 $WAVES 2>&1 | tee "$BUILD/system.log" | \
    grep -E "AMTD system|Initial key|DI-01|CE-0|DIAGRAM|Keys after|SYSTEM|MISMATCH|error|failure" | sed -E 's/^.*\(report (note|error)\): //'
set -e
echo "   took $(( $(date +%s) - start )) s (full log: ${BUILD#$ROOT/}/system.log)"
if [ -n "$TRACE" ] && [ -f "$TRACE" ]; then
    sed -i "s/__MADE__/$(date '+%Y-%m-%d %H:%M')/" "$TRACE"
    cp "$TRACE" "$ROOT/misc/demo/visualizer/churn_trace.js"
    echo "   churn replay data: results/churn_trace.js (copied to misc/demo/visualizer/)"
fi
grep -q "SYSTEM PASS" "$BUILD/system.log"
