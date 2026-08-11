#!/usr/bin/env bash
# =============================================================================
# run_sim.sh  —  Run both testbenches with Icarus Verilog (iverilog / vvp)
# =============================================================================
# Usage:
#   cd <repo_root>/fpga_cache_vga
#   bash scripts/run_sim.sh
#
# Requirements:  iverilog >= 11  (sudo apt install iverilog)
#                gtkwave (optional, for waveform viewing)
#
# To view waveforms after run:
#   gtkwave sim/tb_cache_ctrl.vcd &
#   gtkwave sim/tb_vga_ctrl.vcd   &
# =============================================================================

set -e
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$SCRIPT_DIR/.."
cd "$ROOT"

mkdir -p sim

echo "============================================================"
echo " Compiling + running tb_cache_ctrl"
echo "============================================================"
iverilog -g2012 -Wall \
    -I rtl \
    -o sim/tb_cache_ctrl \
    rtl/sram_ctrl.v   \
    rtl/cache_ctrl.v  \
    tb/tb_cache_ctrl.v
vvp sim/tb_cache_ctrl

echo ""
echo "============================================================"
echo " Compiling + running tb_vga_ctrl"
echo "============================================================"
iverilog -g2012 -Wall \
    -I rtl \
    -o sim/tb_vga_ctrl \
    rtl/vga_ctrl.v   \
    tb/tb_vga_ctrl.v
vvp sim/tb_vga_ctrl

echo ""
echo "============================================================"
echo " All simulations complete."
echo " VCD files in: sim/"
echo "   gtkwave sim/tb_cache_ctrl.vcd"
echo "   gtkwave sim/tb_vga_ctrl.vcd"
echo "============================================================"
