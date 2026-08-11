## =============================================================================
## create_project.tcl  —  Vivado Project Creation Script
## =============================================================================
## Usage (from Vivado Tcl Console or vivado -mode batch):
##   cd <repo_root>/fpga_cache_vga
##   vivado -mode batch -source scripts/create_project.tcl
##
## Or from within the Vivado GUI Tcl Console:
##   source scripts/create_project.tcl
##
## What this script does:
##   1. Creates a new Vivado project targeting XC7A100TCSG324-1
##   2. Adds all RTL source files
##   3. Adds the XDC constraints file
##   4. Adds both simulation testbenches
##   5. Generates the clk_wiz_0 MMCM IP (100→100+25.175 MHz)
##   6. Sets top module and simulation top
##   7. Optionally launches synthesis + implementation + bitstream
##      (set DO_IMPL = 1 below to enable)
## =============================================================================

## --- User settings -----------------------------------------------------------
set PROJECT_NAME  "cache_vga"
set BOARD_PART    "digilentinc.com:arty-a7-100:part0:1.1"
set PART          "xc7a100tcsg324-1"
set DO_IMPL       0   ;# set to 1 to auto-run synth→impl→bitstream after setup

## --- Resolve script directory ------------------------------------------------
set SCRIPT_DIR  [file dirname [file normalize [info script]]]
set PROJECT_DIR [file normalize "$SCRIPT_DIR/.."]

## --- Create project ----------------------------------------------------------
create_project $PROJECT_NAME "$PROJECT_DIR/vivado/$PROJECT_NAME" -part $PART -force

## Set board part (optional, enables board-level constraints in IP Catalog)
catch { set_property BOARD_PART $BOARD_PART [current_project] }

## Set default language
set_property TARGET_LANGUAGE Verilog [current_project]
set_property SIMULATOR_LANGUAGE Mixed [current_project]

## --- Add RTL sources ---------------------------------------------------------
set RTL_DIR "$PROJECT_DIR/rtl"

add_files -norecurse [list \
    "$RTL_DIR/sram_ctrl.v"   \
    "$RTL_DIR/cache_ctrl.v"  \
    "$RTL_DIR/vga_ctrl.v"    \
    "$RTL_DIR/vga_display.v" \
    "$RTL_DIR/cpu_stim.v"    \
    "$RTL_DIR/top.v"         \
]

set_property FILE_TYPE {Verilog} [get_files "$RTL_DIR/sram_ctrl.v"]
set_property FILE_TYPE {Verilog} [get_files "$RTL_DIR/cache_ctrl.v"]
set_property FILE_TYPE {Verilog} [get_files "$RTL_DIR/vga_ctrl.v"]
set_property FILE_TYPE {Verilog} [get_files "$RTL_DIR/vga_display.v"]
set_property FILE_TYPE {Verilog} [get_files "$RTL_DIR/cpu_stim.v"]
set_property FILE_TYPE {Verilog} [get_files "$RTL_DIR/top.v"]

## Set top-level synthesis module
set_property TOP top [current_fileset]

## --- Add constraints ---------------------------------------------------------
add_files -fileset constrs_1 -norecurse \
    "$PROJECT_DIR/constraints/arty_a7_100t.xdc"
set_property USED_IN {synthesis implementation} \
    [get_files "$PROJECT_DIR/constraints/arty_a7_100t.xdc"]

## --- Add simulation sources --------------------------------------------------
set TB_DIR "$PROJECT_DIR/tb"

add_files -fileset sim_1 -norecurse [list \
    "$TB_DIR/tb_cache_ctrl.v"  \
    "$TB_DIR/tb_vga_ctrl.v"    \
]

set_property TOP tb_cache_ctrl [get_fileset sim_1]

## --- Generate clk_wiz_0 MMCM IP ---------------------------------------------
## Produces sys_clk = 100 MHz (clk_out1) and pclk = 25.175 MHz (clk_out2)
## from a 100 MHz reference.

create_ip -name clk_wiz -vendor xilinx.com -library ip -version 6.0 \
          -module_name clk_wiz_0

set_property -dict [list \
    CONFIG.PRIM_IN_FREQ      {100.000} \
    CONFIG.CLKOUT1_USED      {true}    \
    CONFIG.CLKOUT1_REQUESTED_OUT_FREQ {100.000} \
    CONFIG.CLKOUT1_REQUESTED_PHASE    {0.000}   \
    CONFIG.CLKOUT2_USED      {true}    \
    CONFIG.CLKOUT2_REQUESTED_OUT_FREQ {25.175}  \
    CONFIG.CLKOUT2_REQUESTED_PHASE    {0.000}   \
    CONFIG.USE_RESET         {false}   \
    CONFIG.USE_LOCKED        {true}    \
    CONFIG.RESET_TYPE        {ACTIVE_HIGH} \
    CONFIG.USE_POWER_DOWN    {false}   \
    CONFIG.PRIMITIVE         {MMCM}    \
] [get_ips clk_wiz_0]

generate_target all [get_ips clk_wiz_0]
catch { config_ip_cache -export [get_ips clk_wiz_0] }

## --- Set synthesis strategy --------------------------------------------------
set_property STEPS.SYNTH_DESIGN.ARGS.FLATTEN_HIERARCHY rebuilt \
    [get_runs synth_1]
set_property STRATEGY "Vivado Synthesis Defaults" [get_runs synth_1]

## --- Set implementation strategy --------------------------------------------
set_property STRATEGY "Performance_ExplorePostRoutePhysOpt" [get_runs impl_1]

## --- Upgrade IPs (if needed) ------------------------------------------------
catch { upgrade_ip [get_ips] }

## --- Optional: run full flow -------------------------------------------------
if { $DO_IMPL == 1 } {
    puts "INFO: Launching synthesis..."
    launch_runs synth_1 -jobs 4
    wait_on_run synth_1
    if { [get_property PROGRESS [get_runs synth_1]] != "100%" } {
        error "ERROR: Synthesis failed."
    }

    puts "INFO: Launching implementation..."
    launch_runs impl_1 -to_step write_bitstream -jobs 4
    wait_on_run impl_1
    if { [get_property PROGRESS [get_runs impl_1]] != "100%" } {
        error "ERROR: Implementation failed."
    }

    puts "INFO: Bitstream written to:"
    puts "  $PROJECT_DIR/vivado/$PROJECT_NAME/$PROJECT_NAME.runs/impl_1/top.bit"
} else {
    puts "INFO: Project created. Open in Vivado GUI and run Flow → Generate Bitstream."
    puts "INFO: Or re-run this script with DO_IMPL=1 for a batch build."
}

puts "INFO: Done. Project: $PROJECT_DIR/vivado/$PROJECT_NAME/$PROJECT_NAME.xpr"
