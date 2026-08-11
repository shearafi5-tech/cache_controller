## =============================================================================
## arty_a7_100t.xdc  —  Physical Constraints for Arty A7-100T
## =============================================================================
## Part: XC7A100TCSG324-1
## Board: Digilent Arty A7-100T
## =============================================================================

## ---- System Clock -----------------------------------------------------------
set_property -dict { PACKAGE_PIN E3   IOSTANDARD LVCMOS33 } [get_ports { CLK100MHZ }]
create_clock -add -name sys_clk_pin -period 10.00 -waveform {0 5} [get_ports { CLK100MHZ }]

## ---- Slide Switches ---------------------------------------------------------
set_property -dict { PACKAGE_PIN A8   IOSTANDARD LVCMOS33 } [get_ports { sw[0] }]
set_property -dict { PACKAGE_PIN C11  IOSTANDARD LVCMOS33 } [get_ports { sw[1] }]
set_property -dict { PACKAGE_PIN C10  IOSTANDARD LVCMOS33 } [get_ports { sw[2] }]
set_property -dict { PACKAGE_PIN A10  IOSTANDARD LVCMOS33 } [get_ports { sw[3] }]

## ---- Push Buttons (active HIGH) --------------------------------------------
## btn[0] = step,  btn[1] = run,  btn[2] = reset,  btn[3] = pause
set_property -dict { PACKAGE_PIN D9   IOSTANDARD LVCMOS33 } [get_ports { btn[0] }]
set_property -dict { PACKAGE_PIN C9   IOSTANDARD LVCMOS33 } [get_ports { btn[1] }]
set_property -dict { PACKAGE_PIN B9   IOSTANDARD LVCMOS33 } [get_ports { btn[2] }]
set_property -dict { PACKAGE_PIN B8   IOSTANDARD LVCMOS33 } [get_ports { btn[3] }]

## ---- LEDs -------------------------------------------------------------------
set_property -dict { PACKAGE_PIN H5   IOSTANDARD LVCMOS33 } [get_ports { led[0] }]
set_property -dict { PACKAGE_PIN J5   IOSTANDARD LVCMOS33 } [get_ports { led[1] }]
set_property -dict { PACKAGE_PIN T9   IOSTANDARD LVCMOS33 } [get_ports { led[2] }]
set_property -dict { PACKAGE_PIN T10  IOSTANDARD LVCMOS33 } [get_ports { led[3] }]

## ---- RGB LEDs ---------------------------------------------------------------
## RGB0  (LD16): R=G2  G=B2  B=A2  (active LOW on Arty)
set_property -dict { PACKAGE_PIN G6   IOSTANDARD LVCMOS33 } [get_ports { rgb0[2] }]
set_property -dict { PACKAGE_PIN F6   IOSTANDARD LVCMOS33 } [get_ports { rgb0[1] }]
set_property -dict { PACKAGE_PIN E1   IOSTANDARD LVCMOS33 } [get_ports { rgb0[0] }]
## RGB1  (LD17)
set_property -dict { PACKAGE_PIN G3   IOSTANDARD LVCMOS33 } [get_ports { rgb1[2] }]
set_property -dict { PACKAGE_PIN J4   IOSTANDARD LVCMOS33 } [get_ports { rgb1[1] }]
set_property -dict { PACKAGE_PIN G4   IOSTANDARD LVCMOS33 } [get_ports { rgb1[0] }]

## ---- VGA Connector (Pmod connector JB mapped to VGA Pmod) ------------------
## Digilent Pmod VGA plugged into JB (top row) + JC (top row)
## Pmod VGA pinout uses two Pmods side-by-side.
##
## JB (top): R3,R2,R1,R0 on pins JB[3:0]
## JC (top): G3,G2,G1,G0 on pins JC[3:0]
## JD (top): B3,B2,B1,B0 on pins JD[3:0]
## JB (bottom): HS, VS
##
## Pmod VGA: https://digilent.com/reference/pmod/pmodvga/reference-manual
##   R channel → JB top  (R0=JB1, R1=JB2, R2=JB3, R3=JB4)
##   G channel → JC top  (G0=JC1, G1=JC2, G2=JC3, G3=JC4)
##   B channel → JD top  (B0=JD1, B1=JD2, B2=JD3, B3=JD4)
##   HS        → JB7
##   VS        → JB8

## JB Pmod
set_property -dict { PACKAGE_PIN E15  IOSTANDARD LVCMOS33 } [get_ports { vga_r[0] }]
set_property -dict { PACKAGE_PIN E16  IOSTANDARD LVCMOS33 } [get_ports { vga_r[1] }]
set_property -dict { PACKAGE_PIN D15  IOSTANDARD LVCMOS33 } [get_ports { vga_r[2] }]
set_property -dict { PACKAGE_PIN C15  IOSTANDARD LVCMOS33 } [get_ports { vga_r[3] }]
set_property -dict { PACKAGE_PIN J17  IOSTANDARD LVCMOS33 } [get_ports { vga_hs }]
set_property -dict { PACKAGE_PIN J18  IOSTANDARD LVCMOS33 } [get_ports { vga_vs }]

## JC Pmod
set_property -dict { PACKAGE_PIN U12  IOSTANDARD LVCMOS33 } [get_ports { vga_g[0] }]
set_property -dict { PACKAGE_PIN V12  IOSTANDARD LVCMOS33 } [get_ports { vga_g[1] }]
set_property -dict { PACKAGE_PIN V10  IOSTANDARD LVCMOS33 } [get_ports { vga_g[2] }]
set_property -dict { PACKAGE_PIN V11  IOSTANDARD LVCMOS33 } [get_ports { vga_g[3] }]

## JD Pmod
set_property -dict { PACKAGE_PIN H4   IOSTANDARD LVCMOS33 } [get_ports { vga_b[0] }]
set_property -dict { PACKAGE_PIN H1   IOSTANDARD LVCMOS33 } [get_ports { vga_b[1] }]
set_property -dict { PACKAGE_PIN G1   IOSTANDARD LVCMOS33 } [get_ports { vga_b[2] }]
set_property -dict { PACKAGE_PIN G3   IOSTANDARD LVCMOS33 } [get_ports { vga_b[3] }]

## ---- Timing Constraints -----------------------------------------------------
## VGA pixel clock is derived from MMCM; Vivado will handle it automatically.
## Set false paths on the CDC registers (sys_clk → pclk for last_set/last_way).
set_false_path -from [get_cells -hierarchical -filter {NAME =~ *last_set_r1*}]
set_false_path -from [get_cells -hierarchical -filter {NAME =~ *last_way_r1*}]
set_false_path -from [get_cells -hierarchical -filter {NAME =~ *last_valid_r1*}]

## ---- Bitstream Configuration ------------------------------------------------
set_property CFGBVS VCCO                [current_design]
set_property CONFIG_VOLTAGE 3.3         [current_design]
set_property BITSTREAM.GENERAL.COMPRESS TRUE [current_design]
