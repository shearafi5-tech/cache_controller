// =============================================================================
// top.v  —  Top-Level Integration  (Arty A7-100T)
// =============================================================================
// Instantiates:
//   clk_wiz_0    — Xilinx MMCM IP: 100 MHz sys_clk → 100 MHz clk + 25.175 MHz pclk
//   cache_ctrl   — 4-way set-associative write-back cache
//   sram_ctrl    — 256 KB BRAM-backed memory
//   vga_ctrl     — 640×480 @ 60 Hz sync generator
//   vga_display  — cache-state pixel renderer
//   cpu_stim     — on-chip traffic generator (uses BTN/SW to drive patterns)
//
// Board resources used:
//   CLK100MHZ    — 100 MHz oscillator (E3)
//   sw[3:0]      — 4 slide switches: select test pattern
//   btn[3:0]     — 4 push buttons:
//                    btn[0] = manual single step
//                    btn[1] = run continuous
//                    btn[2] = reset cache
//                    btn[3] = pause / resume
//   led[3:0]     — status LEDs:
//                    led[0] = cache busy
//                    led[1] = hit on last access
//                    led[2] = miss on last access
//                    led[3] = SRAM busy (write-back or fill in progress)
//   rgb[0]       — RGB LED 0: flashes green on hit, red on miss
//   vga_r[3:0]   — VGA red
//   vga_g[3:0]   — VGA green
//   vga_b[3:0]   — VGA blue
//   vga_hs       — VGA hsync
//   vga_vs       — VGA vsync
// =============================================================================

`timescale 1ns / 1ps
`default_nettype none

module top (
    input  wire        CLK100MHZ,

    input  wire [3:0]  sw,
    input  wire [3:0]  btn,

    output wire [3:0]  led,
    output wire [2:0]  rgb0,      // {R,G,B}
    output wire [2:0]  rgb1,

    output wire [3:0]  vga_r,
    output wire [3:0]  vga_g,
    output wire [3:0]  vga_b,
    output wire        vga_hs,
    output wire        vga_vs
);

    // =========================================================================
    // Clock generation  (Xilinx MMCM via clk_wiz_0 IP)
    // clk_wiz_0 is generated in Vivado IP Catalog:
    //   Input  : 100 MHz
    //   Output0: 100.000 MHz  → sys_clk  (cache + SRAM)
    //   Output1:  25.175 MHz  → pclk     (VGA pixel clock)
    // =========================================================================
    wire sys_clk;   // 100 MHz
    wire pclk;      // 25.175 MHz
    wire mmcm_locked;

    clk_wiz_0 u_clk_wiz (
        .clk_in1  (CLK100MHZ),
        .clk_out1 (sys_clk),
        .clk_out2 (pclk),
        .locked   (mmcm_locked)
    );

    // =========================================================================
    // Reset synchronisation
    //   Active-low reset held until MMCM is locked and btn[2] is released.
    //   btn[2] = manual reset button (active HIGH on Arty A7).
    // =========================================================================
    wire rst_async = !mmcm_locked || btn[2];

    // Sync reset into sys_clk domain
    reg [2:0] rst_sync_sys;
    always @(posedge sys_clk or posedge rst_async) begin
        if (rst_async) rst_sync_sys <= 3'b000;
        else           rst_sync_sys <= {rst_sync_sys[1:0], 1'b1};
    end
    wire sys_rst_n = rst_sync_sys[2];

    // Sync reset into pclk domain
    reg [2:0] rst_sync_pclk;
    always @(posedge pclk or posedge rst_async) begin
        if (rst_async) rst_sync_pclk <= 3'b000;
        else           rst_sync_pclk <= {rst_sync_pclk[1:0], 1'b1};
    end
    wire pclk_rst_n = rst_sync_pclk[2];

    // =========================================================================
    // Button debounce  (simple 20-bit counter per button)
    // =========================================================================
    wire [3:0] btn_db;   // debounced, single-cycle pulse

    genvar gi;
    generate
        for (gi = 0; gi < 4; gi = gi+1) begin : dbnc
            reg [19:0] cnt;
            reg        prev;
            reg        pulse;
            always @(posedge sys_clk or negedge sys_rst_n) begin
                if (!sys_rst_n) begin
                    cnt   <= 20'd0;
                    prev  <= 1'b0;
                    pulse <= 1'b0;
                end else begin
                    pulse <= 1'b0;
                    if (btn[gi] != prev) begin
                        cnt  <= 20'd0;
                        prev <= btn[gi];
                    end else if (cnt == 20'hFFFFF) begin
                        if (btn[gi] && !prev) pulse <= 1'b1;
                    end else begin
                        cnt <= cnt + 1'b1;
                    end
                end
            end
            assign btn_db[gi] = pulse;
        end
    endgenerate

    // =========================================================================
    // CPU stimulus / traffic generator
    // =========================================================================
    wire [31:0] cpu_addr;
    wire [31:0] cpu_wdata;
    wire [3:0]  cpu_be;
    wire        cpu_we;
    wire        cpu_req;
    wire [31:0] cpu_rdata;
    wire        cpu_ack;

    wire [4:0]  stim_last_set;
    wire [1:0]  stim_last_way;
    wire        stim_last_valid;
    wire        stim_hit_flag;
    wire        stim_miss_flag;
    wire        stim_busy;

    cpu_stim u_cpu_stim (
        .clk        (sys_clk),
        .rst_n      (sys_rst_n),
        .sw         (sw),
        .btn_step   (btn_db[0]),
        .btn_run    (btn_db[1]),
        .btn_pause  (btn_db[3]),
        // Cache bus
        .cpu_addr   (cpu_addr),
        .cpu_wdata  (cpu_wdata),
        .cpu_be     (cpu_be),
        .cpu_we     (cpu_we),
        .cpu_req    (cpu_req),
        .cpu_rdata  (cpu_rdata),
        .cpu_ack    (cpu_ack),
        // Status back to top
        .last_set   (stim_last_set),
        .last_way   (stim_last_way),
        .last_valid (stim_last_valid),
        .hit_flag   (stim_hit_flag),
        .miss_flag  (stim_miss_flag),
        .busy       (stim_busy)
    );

    // =========================================================================
    // Cache controller
    // =========================================================================
    wire [17:0] mem_addr;
    wire [31:0] mem_wdata;
    wire [3:0]  mem_be;
    wire        mem_we;
    wire        mem_req;
    wire [31:0] mem_rdata;
    wire        mem_ack;

    // Debug port wires
    wire [4:0]  dbg_set;
    wire [1:0]  dbg_way;
    wire        dbg_valid;
    wire        dbg_dirty;
    wire [19:0] dbg_tag;
    wire [1:0]  dbg_lru;
    wire [31:0] dbg_hits;
    wire [31:0] dbg_misses;
    wire [31:0] dbg_evicts;

    cache_ctrl #(
        .ADDR_WIDTH (32),
        .DATA_WIDTH (32),
        .CACHE_SIZE (4096),
        .BLOCK_SIZE (32),
        .N_WAYS     (4),
        .MEM_ADDR_W (18)
    ) u_cache (
        .clk        (sys_clk),
        .rst_n      (sys_rst_n),
        // CPU side
        .cpu_addr   (cpu_addr),
        .cpu_wdata  (cpu_wdata),
        .cpu_be     (cpu_be),
        .cpu_we     (cpu_we),
        .cpu_req    (cpu_req),
        .cpu_rdata  (cpu_rdata),
        .cpu_ack    (cpu_ack),
        // Memory side
        .mem_addr   (mem_addr),
        .mem_wdata  (mem_wdata),
        .mem_be     (mem_be),
        .mem_we     (mem_we),
        .mem_req    (mem_req),
        .mem_rdata  (mem_rdata),
        .mem_ack    (mem_ack),
        // Debug
        .dbg_set    (dbg_set),
        .dbg_way    (dbg_way),
        .dbg_valid  (dbg_valid),
        .dbg_dirty  (dbg_dirty),
        .dbg_tag    (dbg_tag),
        .dbg_lru    (dbg_lru),
        .dbg_hits   (dbg_hits),
        .dbg_misses (dbg_misses),
        .dbg_evicts (dbg_evicts)
    );

    // =========================================================================
    // SRAM controller
    // =========================================================================
    sram_ctrl #(
        .ADDR_WIDTH (18),
        .DATA_WIDTH (32)
    ) u_sram (
        .clk        (sys_clk),
        .rst_n      (sys_rst_n),
        .mem_addr   (mem_addr),
        .mem_wdata  (mem_wdata),
        .mem_be     (mem_be),
        .mem_we     (mem_we),
        .mem_req    (mem_req),
        .mem_rdata  (mem_rdata),
        .mem_ack    (mem_ack)
    );

    // =========================================================================
    // VGA sync generator
    // =========================================================================
    wire [9:0] hpos;
    wire [9:0] vpos;
    wire       vga_active;
    wire       frame_start;

    vga_ctrl u_vga_ctrl (
        .pclk        (pclk),
        .rst_n       (pclk_rst_n),
        .hsync       (vga_hs),
        .vsync       (vga_vs),
        .hpos        (hpos),
        .vpos        (vpos),
        .active      (vga_active),
        .frame_start (frame_start)
    );

    // =========================================================================
    // VGA display engine
    // last_set/last_way: registered in pclk domain via a simple 2FF CDC
    // =========================================================================
    reg [4:0] last_set_r1, last_set_pclk;
    reg [1:0] last_way_r1, last_way_pclk;
    reg       last_valid_r1, last_valid_pclk;

    always @(posedge pclk or negedge pclk_rst_n) begin
        if (!pclk_rst_n) begin
            last_set_r1    <= 5'd0;  last_set_pclk    <= 5'd0;
            last_way_r1    <= 2'd0;  last_way_pclk    <= 2'd0;
            last_valid_r1  <= 1'b0;  last_valid_pclk  <= 1'b0;
        end else begin
            last_set_r1   <= stim_last_set;
            last_set_pclk <= last_set_r1;
            last_way_r1   <= stim_last_way;
            last_way_pclk <= last_way_r1;
            last_valid_r1  <= stim_last_valid;
            last_valid_pclk<= last_valid_r1;
        end
    end

    vga_display #(
        .N_SETS (32),
        .N_WAYS (4)
    ) u_vga_disp (
        .pclk        (pclk),
        .rst_n       (pclk_rst_n),
        .hpos        (hpos),
        .vpos        (vpos),
        .active      (vga_active),
        // Cache debug port
        .dbg_set     (dbg_set),
        .dbg_way     (dbg_way),
        .dbg_valid   (dbg_valid),
        .dbg_dirty   (dbg_dirty),
        .dbg_tag     (dbg_tag),
        .dbg_lru     (dbg_lru),
        .dbg_hits    (dbg_hits),
        .dbg_misses  (dbg_misses),
        .dbg_evicts  (dbg_evicts),
        // Last-access highlight
        .last_set    (last_set_pclk),
        .last_way    (last_way_pclk),
        .last_valid  (last_valid_pclk),
        // RGB output
        .vga_r       (vga_r),
        .vga_g       (vga_g),
        .vga_b       (vga_b)
    );

    // =========================================================================
    // Status LEDs
    // =========================================================================
    // led[0] = cache busy (not idle)
    // led[1] = last access was a hit  (latched, cleared on reset)
    // led[2] = last access was a miss
    // led[3] = MMCM locked

    reg hit_latch, miss_latch;
    always @(posedge sys_clk or negedge sys_rst_n) begin
        if (!sys_rst_n) begin
            hit_latch  <= 1'b0;
            miss_latch <= 1'b0;
        end else begin
            if (stim_last_valid) begin
                hit_latch  <= stim_hit_flag;
                miss_latch <= stim_miss_flag;
            end
        end
    end

    assign led[0] = stim_busy;
    assign led[1] = hit_latch;
    assign led[2] = miss_latch;
    assign led[3] = mmcm_locked;

    // RGB LED 0: green = hit, red = miss, blue = idle
    assign rgb0[1] = hit_latch  & stim_last_valid;   // G
    assign rgb0[2] = miss_latch & stim_last_valid;   // R
    assign rgb0[0] = !stim_busy;                     // B
    assign rgb1    = 3'b000;

endmodule

`default_nettype wire
