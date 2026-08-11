// =============================================================================
// vga_ctrl.v  —  VGA Sync Generator  640×480 @ 60 Hz
// =============================================================================
// Target  : Arty A7-100T  (XC7A100T)
// Pixel clk: 25.175 MHz  (provided externally from clk_wiz MMCM in top level)
//
// Standard 640×480 @ 60 Hz timing (VGA spec):
//
//  Horizontal (pixels, 25.175 MHz):
//    Visible        640
//    Front porch     16
//    Sync pulse      96
//    Back porch      48
//    Total          800
//
//  Vertical (lines):
//    Visible        480
//    Front porch     10
//    Sync pulse       2
//    Back porch      33
//    Total          525
//
// Outputs:
//   hsync, vsync  — sync pulses (active LOW per VGA spec)
//   hpos  [9:0]   — current horizontal pixel position (0 = first visible)
//   vpos  [9:0]   — current vertical   line position  (0 = first visible)
//   active        — 1 when in the visible area (pixel data valid)
//   frame_start   — single-cycle pulse at start of each new frame
// =============================================================================

`timescale 1ns / 1ps
`default_nettype none

module vga_ctrl (
    input  wire        pclk,       // 25.175 MHz pixel clock
    input  wire        rst_n,

    output reg         hsync,      // horizontal sync (active LOW)
    output reg         vsync,      // vertical   sync (active LOW)
    output wire [9:0]  hpos,       // visible pixel column (0-639)
    output wire [9:0]  vpos,       // visible pixel row    (0-479)
    output wire        active,     // in visible region
    output wire        frame_start // pulse at start of visible frame
);

    // -------------------------------------------------------------------------
    // Timing constants
    // -------------------------------------------------------------------------
    localparam H_VISIBLE    = 640;
    localparam H_FP         =  16;   // front porch
    localparam H_SYNC       =  96;   // sync pulse width
    localparam H_BP         =  48;   // back porch
    localparam H_TOTAL      = H_VISIBLE + H_FP + H_SYNC + H_BP; // 800

    localparam V_VISIBLE    = 480;
    localparam V_FP         =  10;
    localparam V_SYNC       =   2;
    localparam V_BP         =  33;
    localparam V_TOTAL      = V_VISIBLE + V_FP + V_SYNC + V_BP; // 525

    // Sync pulse start/end in total-scan coordinates
    localparam H_SYNC_START = H_VISIBLE + H_FP;           // 656
    localparam H_SYNC_END   = H_VISIBLE + H_FP + H_SYNC;  // 752

    localparam V_SYNC_START = V_VISIBLE + V_FP;            // 490
    localparam V_SYNC_END   = V_VISIBLE + V_FP + V_SYNC;  // 492

    // -------------------------------------------------------------------------
    // Counters
    // -------------------------------------------------------------------------
    reg [9:0] h_cnt;  // 0 .. 799
    reg [9:0] v_cnt;  // 0 .. 524

    always @(posedge pclk or negedge rst_n) begin
        if (!rst_n) begin
            h_cnt <= 10'd0;
            v_cnt <= 10'd0;
        end else begin
            if (h_cnt == H_TOTAL - 1) begin
                h_cnt <= 10'd0;
                if (v_cnt == V_TOTAL - 1)
                    v_cnt <= 10'd0;
                else
                    v_cnt <= v_cnt + 1'b1;
            end else begin
                h_cnt <= h_cnt + 1'b1;
            end
        end
    end

    // -------------------------------------------------------------------------
    // Sync signals  (active LOW)
    // -------------------------------------------------------------------------
    always @(posedge pclk or negedge rst_n) begin
        if (!rst_n) begin
            hsync <= 1'b1;
            vsync <= 1'b1;
        end else begin
            hsync <= ~((h_cnt >= H_SYNC_START) && (h_cnt < H_SYNC_END));
            vsync <= ~((v_cnt >= V_SYNC_START) && (v_cnt < V_SYNC_END));
        end
    end

    // -------------------------------------------------------------------------
    // Visible region and position outputs
    // -------------------------------------------------------------------------
    wire h_active = (h_cnt < H_VISIBLE);
    wire v_active = (v_cnt < V_VISIBLE);

    assign active      = h_active && v_active;
    assign hpos        = h_active ? h_cnt : 10'd0;
    assign vpos        = v_active ? v_cnt : 10'd0;
    assign frame_start = (h_cnt == 10'd0) && (v_cnt == 10'd0);

endmodule

`default_nettype wire
