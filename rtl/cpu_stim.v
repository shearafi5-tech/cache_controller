// =============================================================================
// cpu_stim.v  —  On-Chip CPU Traffic Generator / Stimulus
// =============================================================================
// Drives the cache controller with configurable memory access patterns
// selected by the slide switches.  Supports manual step (btn_step),
// continuous run (btn_run), and pause (btn_pause).
//
// sw[1:0] selects test pattern:
//   2'b00  SEQUENTIAL   — walk 0x00000 → 0x3FFFF, word reads, then writes
//   2'b01  STRIDED      — stride-256 reads (stress different sets)
//   2'b10  THRASH       — 5 addresses all mapping to set 0 (conflict stress)
//   2'b11  RANDOM-LIKE  — pseudo-random LFSR addresses
//
// sw[2] = 0 → READ-only,  1 → READ+WRITE alternating
// sw[3] = 0 → normal speed (one access per N cycles), 1 → slow (visible on LED)
//
// Outputs last_set / last_way / last_valid / hit_flag / miss_flag for VGA.
// hit_flag / miss_flag are derived by comparing cpu_ack timing with a
// single-cycle busy counter (if the cache responded in ≤2 cycles → hit,
// else miss — coarse but visually useful).
// =============================================================================

`timescale 1ns / 1ps
`default_nettype none

module cpu_stim (
    input  wire        clk,
    input  wire        rst_n,

    // Board inputs
    input  wire [3:0]  sw,
    input  wire        btn_step,
    input  wire        btn_run,
    input  wire        btn_pause,

    // Cache bus
    output reg  [31:0] cpu_addr,
    output reg  [31:0] cpu_wdata,
    output reg  [3:0]  cpu_be,
    output reg         cpu_we,
    output reg         cpu_req,
    input  wire [31:0] cpu_rdata,
    input  wire        cpu_ack,

    // Status to top level / VGA
    output reg  [4:0]  last_set,
    output reg  [1:0]  last_way,
    output reg         last_valid,
    output reg         hit_flag,
    output reg         miss_flag,
    output reg         busy
);

    // =========================================================================
    // Parameters
    // =========================================================================
    // Address space: 18-bit word address → 20-bit byte address (256 KB)
    localparam ADDR_MAX   = 20'hFFFFC;   // last word-aligned byte addr in 256KB
    localparam SET_BITS   = 5;
    localparam WOFF_BITS  = 5;   // byte offset within block  (5 bits = 32 bytes)

    // Speed throttle: insert IDLE_CYCLES between accesses
    // sw[3]=0 → 100 cycles gap,  sw[3]=1 → 4 000 000 cycles (40 ms at 100MHz)
    wire [31:0] idle_target = sw[3] ? 32'd4_000_000 : 32'd100;

    // =========================================================================
    // State machine
    // =========================================================================
    localparam [2:0]
        S_IDLE   = 3'd0,
        S_WAIT   = 3'd1,   // waiting for cpu_ack
        S_DONE   = 3'd2,   // ack received, record result
        S_THROTTLE=3'd3;   // inter-access gap

    reg [2:0] state;

    // =========================================================================
    // Run/pause control
    // =========================================================================
    reg running;
    reg do_step;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            running <= 1'b0;
            do_step <= 1'b0;
        end else begin
            do_step <= 1'b0;
            if (btn_run)   running <= 1'b1;
            if (btn_pause) running <= 1'b0;
            if (btn_step)  do_step <= 1'b1;
        end
    end

    // =========================================================================
    // Address generator
    // =========================================================================
    reg [19:0] seq_addr;    // sequential counter
    reg [19:0] cur_addr;    // address for current access
    reg [15:0] lfsr;        // 16-bit Galois LFSR for pseudo-random pattern

    // Thrash addresses: 5 addresses all mapping to set 0
    // Set index = addr[9:5], so we need addr[9:5]=0 but different tags.
    // With block size 32 (WOFF=5) and 32 sets (SET=5), tag starts at bit 10.
    // Addresses: tag=1..5, set=0, word=0 → 0x400,0x800,0xC00,0x1000,0x1400
    reg [2:0] thrash_idx;
    wire [19:0] thrash_addrs [0:4];
    assign thrash_addrs[0] = 20'h00400;
    assign thrash_addrs[1] = 20'h00800;
    assign thrash_addrs[2] = 20'h00C00;
    assign thrash_addrs[3] = 20'h01000;
    assign thrash_addrs[4] = 20'h01400;

    // LFSR taps for 16-bit: x^16+x^14+x^13+x^11+1
    wire lfsr_fb = lfsr[15] ^ lfsr[13] ^ lfsr[12] ^ lfsr[10];

    // =========================================================================
    // Cycle counter for timing measurement (hit vs miss detection)
    // =========================================================================
    reg [7:0] wait_cycles;

    // Throttle counter
    reg [31:0] throttle_cnt;

    // =========================================================================
    // Main FSM
    // =========================================================================
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state        <= S_IDLE;
            cpu_req      <= 1'b0;
            cpu_we       <= 1'b0;
            cpu_addr     <= 32'b0;
            cpu_wdata    <= 32'b0;
            cpu_be       <= 4'b1111;
            seq_addr     <= 20'b0;
            lfsr         <= 16'hACE1;
            thrash_idx   <= 3'd0;
            last_set     <= 5'b0;
            last_way     <= 2'b0;
            last_valid   <= 1'b0;
            hit_flag     <= 1'b0;
            miss_flag    <= 1'b0;
            busy         <= 1'b0;
            wait_cycles  <= 8'b0;
            throttle_cnt <= 32'b0;
        end else begin
            last_valid <= 1'b0;   // default de-assert

            case (state)

                // -------------------------------------------------------------
                S_IDLE: begin
                    busy    <= 1'b0;
                    cpu_req <= 1'b0;
                    if (running || do_step) begin
                        // Generate next address
                        case (sw[1:0])
                            2'b00: begin  // sequential
                                cur_addr = seq_addr;
                                seq_addr <= (seq_addr >= ADDR_MAX) ? 20'b0
                                           : seq_addr + 20'd4;
                            end
                            2'b01: begin  // strided (step = cache set size = 32*32 = 0x400 bytes... use 0x80 = 128)
                                cur_addr = seq_addr;
                                seq_addr <= (seq_addr >= ADDR_MAX-20'h80) ? 20'b0
                                           : seq_addr + 20'h80;
                            end
                            2'b10: begin  // thrash set-0
                                cur_addr   = thrash_addrs[thrash_idx];
                                thrash_idx <= (thrash_idx == 3'd4) ? 3'd0 : thrash_idx + 1'b1;
                            end
                            2'b11: begin  // pseudo-random LFSR
                                lfsr     <= {lfsr[14:0], lfsr_fb};
                                cur_addr = {lfsr[17:0], 2'b00} & 20'hFFFC;
                            end
                        endcase

                        // Alternate R/W based on sw[2]
                        cpu_addr  <= {12'b0, cur_addr};
                        cpu_wdata <= {cur_addr, cur_addr[11:0]};
                        cpu_be    <= 4'b1111;
                        cpu_we    <= sw[2] && seq_addr[2];   // write every other access
                        cpu_req   <= 1'b1;
                        wait_cycles <= 8'b0;
                        busy        <= 1'b1;
                        state       <= S_WAIT;
                    end
                end

                // -------------------------------------------------------------
                S_WAIT: begin
                    if (cpu_ack) begin
                        cpu_req <= 1'b0;
                        state   <= S_DONE;
                    end else begin
                        wait_cycles <= wait_cycles + 1'b1;
                    end
                end

                // -------------------------------------------------------------
                S_DONE: begin
                    // Extract set index from last address: addr[9:5]
                    last_set   <= cpu_addr[9:5];
                    last_way   <= 2'b00;          // way not exposed here; VGA gets it from dbg port
                    last_valid <= 1'b1;
                    // Coarse hit/miss: cache hit ≤ 3 cycles, miss >> 3
                    hit_flag   <= (wait_cycles <= 8'd3);
                    miss_flag  <= (wait_cycles >  8'd3);
                    state      <= S_THROTTLE;
                    throttle_cnt <= 32'b0;
                end

                // -------------------------------------------------------------
                S_THROTTLE: begin
                    busy <= 1'b0;
                    if (throttle_cnt >= idle_target) begin
                        state <= S_IDLE;
                    end else begin
                        throttle_cnt <= throttle_cnt + 1'b1;
                    end
                end

                default: state <= S_IDLE;
            endcase
        end
    end

endmodule

`default_nettype wire
