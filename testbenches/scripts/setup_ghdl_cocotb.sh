#!/usr/bin/env bash
# =============================================================================
# setup_ghdl_cocotb.sh -- one-time setup for VHDL simulation (run inside WSL Ubuntu)
#
#   1. installs GHDL 2.0+ (cocotb 2.x needs it)
#        Ubuntu 24.04 : sudo apt install ghdl            (gives 4.1)
#        Ubuntu 22.04 : apt only has GHDL 1.0 (too old), so this builds
#                       GHDL 4.1 from source into /usr/local (~2-5 min)
#   2. (Dec 3) works in the repo itself: clone it inside WSL (e.g. ~/CEGCapstone),
#      not on OneDrive, so the path has no spaces and runs are fast
#   3. makes a Python virtual environment at <repo>/.venv with cocotb + pytest
#   4. runs the cocotb tests: expect "22 passed, 1 skipped"
#
# Run it from WSL (Ubuntu), from the repo root:
#   bash testbenches/scripts/setup_ghdl_cocotb.sh
# It asks for your Linux password once (sudo). Safe to run again.
# =============================================================================
set -euo pipefail

# A PYTHONPATH from ROS 2 (or anything else) makes the new environment pick up the
# wrong pip and the wrong packages, so clear it for everything this script does.
unset PYTHONPATH PYTHONHOME

DEST="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"      # repo root
GHDL_TAG="v4.1.0"

say() { printf '\n\033[1;36m==> %s\033[0m\n' "$*"; }

ghdl_major() { ghdl --version 2>/dev/null | head -1 | sed -E 's/^GHDL ([0-9]+).*/\1/' || true; }

# ---------------------------------------------------------------- 1. GHDL
say "Installing base packages"
sudo apt-get update -qq
sudo apt-get install -y -qq python3-venv python3-pip make git gtkwave

major="$(ghdl_major)"
if [[ -n "$major" && "$major" -ge 2 ]]; then
    say "GHDL already installed: $(ghdl --version | head -1)"
else
    . /etc/os-release
    if [[ "${VERSION_ID}" == "24.04" || "${VERSION_ID%%.*}" -ge 24 ]]; then
        say "Ubuntu ${VERSION_ID}: installing GHDL from apt"
        sudo apt-get install -y -qq ghdl
    else
        say "Ubuntu ${VERSION_ID}: apt's GHDL is too old for cocotb 2.x -> building GHDL ${GHDL_TAG} from source"
        if dpkg -s ghdl >/dev/null 2>&1; then sudo apt-get remove -y -qq ghdl ghdl-common ghdl-mcode || true; fi
        sudo apt-get install -y -qq gnat zlib1g-dev build-essential
        build="$(mktemp -d)"
        git clone -q --depth 1 --branch "$GHDL_TAG" https://github.com/ghdl/ghdl.git "$build/ghdl"
        mkdir "$build/ghdl/build"
        ( cd "$build/ghdl/build" && ../configure --prefix=/usr/local && make -j"$(nproc)" && sudo make install )
        rm -rf "$build"
        hash -r
    fi
fi
say "Using $(ghdl --version | head -1)"

# ---------------------------------------------------------------- 2. folder
say "Using the repo in place: $DEST"

# ---------------------------------------------------------------- 3. venv
say "Creating Python environment $DEST/.venv with cocotb + pytest"
# -I (isolated) = ignore PYTHONPATH and ~/.local, use only the environment's own pip
if ! "$DEST/.venv/bin/python" -I -m pip --version >/dev/null 2>&1; then
    rm -rf "$DEST/.venv"
    python3 -m venv "$DEST/.venv"
fi
"$DEST/.venv/bin/python" -I -m pip install -q --upgrade pip
"$DEST/.venv/bin/python" -I -m pip install -q "cocotb>=2.1,<3" pytest

# ---------------------------------------------------------------- 4. test
say "Running the cocotb tests (expect 22 passed, 1 skipped)"
cd "$DEST"
"$DEST/.venv/bin/python" -m pytest -v

cat <<EOF

Done. Every new terminal:
    cd $DEST
    source .venv/bin/activate
    unset PYTHONPATH
    pytest -v                       # or: bash run_all_tests.sh --quick
Waveform:  gtkwave sim_build/demo_wave/request_path.ghw testbenches/vhdl/waves/demo_wave.gtkw &
EOF
