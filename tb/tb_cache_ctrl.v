// =============================================================================
// tb_cache_ctrl.v  —  Testbench for cache_ctrl + sram_ctrl
// =============================================================================
// Exercises the full cache FSM through a model sram_ctrl instance.
//
// Test sequences:
//   T1  Cold read  (compulsory miss  → fill → return data)
//   T2  Read same address (cache hit → fast return)
//   T3  Write hit  (dirty bit set)
//   T4  Read after write (dirty hit, returns written data)
//   T5  Conflict eviction  (fill all 4 ways of set 0, then access a 5th addr
//       mapped to set 0 → LRU eviction + write-back of dirty line)
//   T6  Statistics check  (verify hit/miss/evict counters)
//   T7  Byte-enable write  (write single byte, verify other bytes unchanged)
//   T8  Multi-set sequential fill  (walk 32 sets → all lines populated)
//
// Simulation passes if all $display "PASS" lines appear and no "FAIL".
// =============================================================================

`timescale 1ns / 1ps
`default_nettype none

module tb_cache_ctrl;

    // =========================================================================
    // Parameters (must match DUT)
    // =========================================================================
    localparam ADDR_W     = 32;
    localparam DATA_W     = 32;
    localparam CACHE_SIZE = 4096;
    localparam BLOCK_SIZE = 32;
    localparam N_WAYS     = 4;
    localparam N_SETS     = CACHE_SIZE / (BLOCK_SIZE * N_WAYS);  // 32
    localparam WORDS_BLK  = BLOCK_SIZE / 4;                      //  8
    localparam MEM_AW     = 18;

    // Address field positions
    localparam WOFF_W = 5;   // byte offset
    localparam SET_W  = 5;   // set index
    localparam TAG_W  = 22;  // tag

    // =========================================================================
    // Clock / reset
    // =========================================================================
    reg clk   = 0;
    reg rst_n = 0;

    always #5 clk = ~clk;  // 100 MHz

    initial begin
        rst_n = 0;
        repeat(4) @(posedge clk);
        rst_n = 1;
    end

    // =========================================================================
    // DUT wires
    // =========================================================================
    reg  [ADDR_W-1:0] cpu_addr;
    reg  [DATA_W-1:0] cpu_wdata;
    reg  [3:0]        cpu_be;
    reg               cpu_we;
    reg               cpu_req;
    wire [DATA_W-1:0] cpu_rdata;
    wire              cpu_ack;

    wire [MEM_AW-1:0] mem_addr;
    wire [DATA_W-1:0] mem_wdata;
    wire [3:0]        mem_be;
    wire              mem_we;
    wire              mem_req;
    wire [DATA_W-1:0] mem_rdata;
    wire              mem_ack;

    reg  [4:0]        dbg_set;
    reg  [1:0]        dbg_way;
    wire              dbg_valid;
    wire              dbg_dirty;
    wire [19:0]       dbg_tag;
    wire [1:0]        dbg_lru;
    wire [31:0]       dbg_hits;
    wire [31:0]       dbg_misses;
    wire [31:0]       dbg_evicts;

    // =========================================================================
    // DUT instantiation
    // =========================================================================
    cache_ctrl #(
        .ADDR_WIDTH (ADDR_W),
        .DATA_WIDTH (DATA_W),
        .CACHE_SIZE (CACHE_SIZE),
        .BLOCK_SIZE (BLOCK_SIZE),
        .N_WAYS     (N_WAYS),
        .MEM_ADDR_W (MEM_AW)
    ) u_cache (
        .clk        (clk),
        .rst_n      (rst_n),
        .cpu_addr   (cpu_addr),
        .cpu_wdata  (cpu_wdata),
        .cpu_be     (cpu_be),
        .cpu_we     (cpu_we),
        .cpu_req    (cpu_req),
        .cpu_rdata  (cpu_rdata),
        .cpu_ack    (cpu_ack),
        .mem_addr   (mem_addr),
        .mem_wdata  (mem_wdata),
        .mem_be     (mem_be),
        .mem_we     (mem_we),
        .mem_req    (mem_req),
        .mem_rdata  (mem_rdata),
        .mem_ack    (mem_ack),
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

    sram_ctrl #(
        .ADDR_WIDTH (MEM_AW),
        .DATA_WIDTH (DATA_W)
    ) u_sram (
        .clk        (clk),
        .rst_n      (rst_n),
        .mem_addr   (mem_addr),
        .mem_wdata  (mem_wdata),
        .mem_be     (mem_be),
        .mem_we     (mem_we),
        .mem_req    (mem_req),
        .mem_rdata  (mem_rdata),
        .mem_ack    (mem_ack)
    );

    // =========================================================================
    // Task: single cache read, returns rdata, waits for ack
    // =========================================================================
    task cache_read;
        input  [ADDR_W-1:0] addr;
        output [DATA_W-1:0] rdata;
        begin
            @(negedge clk);
            cpu_addr  = addr;
            cpu_wdata = 32'b0;
            cpu_be    = 4'b1111;
            cpu_we    = 1'b0;
            cpu_req   = 1'b1;
            @(posedge clk);
            while (!cpu_ack) @(posedge clk);
            rdata = cpu_rdata;
            @(negedge clk);
            cpu_req = 1'b0;
            @(posedge clk);
        end
    endtask

    // =========================================================================
    // Task: single cache write with byte-enable
    // =========================================================================
    task cache_write;
        input [ADDR_W-1:0] addr;
        input [DATA_W-1:0] wdata;
        input [3:0]        be;
        begin
            @(negedge clk);
            cpu_addr  = addr;
            cpu_wdata = wdata;
            cpu_be    = be;
            cpu_we    = 1'b1;
            cpu_req   = 1'b1;
            @(posedge clk);
            while (!cpu_ack) @(posedge clk);
            @(negedge clk);
            cpu_req = 1'b0;
            cpu_we  = 1'b0;
            @(posedge clk);
        end
    endtask

    // =========================================================================
    // Task: check value, print PASS/FAIL
    // =========================================================================
    integer pass_count = 0;
    integer fail_count = 0;

    task check;
        input [127:0] label;
        input [DATA_W-1:0] got;
        input [DATA_W-1:0] exp;
        begin
            if (got === exp) begin
                $display("  PASS  [%0s]  got=0x%08X  exp=0x%08X  time=%0t",
                         label, got, exp, $time);
                pass_count = pass_count + 1;
            end else begin
                $display("  FAIL  [%0s]  got=0x%08X  exp=0x%08X  time=%0t",
                         label, got, exp, $time);
                fail_count = fail_count + 1;
            end
        end
    endtask

    // =========================================================================
    // Address builder: tag | set | word_offset_0 | 00
    // word offset 0 = first word in block (byte addr of block start)
    // =========================================================================
    function [31:0] make_addr;
        input [21:0] tag;
        input [4:0]  set;
        input [2:0]  word;
        begin
            make_addr = {tag, set, word, 2'b00};
        end
    endfunction

    // =========================================================================
    // Initialise SRAM with known pattern  (addr[17:0] as data)
    // We can do this by forcing words directly before rst_n goes high.
    // =========================================================================
    integer si;
    initial begin
        // Initialise SRAM BRAM array via hierarchical reference
        for (si = 0; si < (1<<MEM_AW); si = si+1)
            u_sram.bram[si] = si;
    end

    // =========================================================================
    // Test body
    // =========================================================================
    reg [DATA_W-1:0] rd;
    reg [31:0] h0, m0, e0;
    // Track which way a line was placed in (scan all ways after fill)
    reg [1:0]  found_way_probe;

    task find_valid_way;
        input [4:0] set;
        input [19:0] tag_in;   // 20-bit to match dbg_tag width
        integer w;
        begin
            found_way_probe = 2'd0;
            for (w = 0; w < N_WAYS; w = w+1) begin
                dbg_set = set; dbg_way = w[1:0]; #1;
                if (dbg_valid && (dbg_tag == tag_in))
                    found_way_probe = w[1:0];
            end
        end
    endtask

    initial begin
        dbg_set   = 5'd0;
        dbg_way   = 2'd0;
        cpu_req   = 0;
        cpu_we    = 0;
        cpu_addr  = 0;
        cpu_wdata = 0;
        cpu_be    = 4'b1111;

        // Wait for reset release
        @(posedge rst_n);
        repeat(2) @(posedge clk);

        // -----------------------------------------------------------------
        $display("\n=== T1: Cold read (compulsory miss) ===");
        // Address: tag=1, set=0, word=0
        // SRAM word addr = {tag[21:0], set[4:0], word[2:0]} = {1,0,0} = 0x100 = 256
        // SRAM was initialised bram[addr]=addr, so expect 256 = 0x100
        cache_read(make_addr(22'd1, 5'd0, 3'd0), rd);
        check("T1_cold_read", rd, 32'h100);

        // -----------------------------------------------------------------
        $display("\n=== T2: Read same address — expect HIT ===");
        h0 = dbg_hits;
        cache_read(make_addr(22'd1, 5'd0, 3'd0), rd);
        check("T2_hit_data",  rd, 32'h100);
        check("T2_hit_count", dbg_hits, h0+1);

        // -----------------------------------------------------------------
        $display("\n=== T3: Write hit — dirty bit ===");
        cache_write(make_addr(22'd1, 5'd0, 3'd0), 32'hDEAD_BEEF, 4'b1111);
        // Find which way holds tag=1 in set=0 and verify dirty
        find_valid_way(5'd0, 20'd1);
        dbg_set = 5'd0; dbg_way = found_way_probe; #1;
        check("T3_dirty", {31'b0, dbg_dirty}, 32'h1);

        // -----------------------------------------------------------------
        $display("\n=== T4: Read after write — expect written data ===");
        cache_read(make_addr(22'd1, 5'd0, 3'd0), rd);
        check("T4_read_written", rd, 32'hDEAD_BEEF);

        // -----------------------------------------------------------------
        $display("\n=== T5: Byte-enable write — only update byte 0 ===");
        // Prime set=1 with known data: tag=1, set=1, word=0
        // SRAM bram[{1,1,0}] = bram[0x108] = 0x108 = 264
        cache_read(make_addr(22'd1, 5'd1, 3'd0), rd);
        check("T5_prime_read", rd, 32'h108);
        // Write only byte 0 = 0xDD
        cache_write(make_addr(22'd1, 5'd1, 3'd0), 32'hAA_BB_CC_DD, 4'b0001);
        cache_read(make_addr(22'd1, 5'd1, 3'd0), rd);
        // bytes [3:1] unchanged = 0x00_00_01 from 0x108, byte0 = 0xDD → 0x000001DD
        check("T5_be_write", rd, 32'h000001DD);

        // -----------------------------------------------------------------
        $display("\n=== T6: Fill all 4 ways in set=2, then evict (5th miss) ===");
        // Tags 10,11,12,13 → way 0..3 of set 2
        cache_read(make_addr(22'd10, 5'd2, 3'd0), rd);
        cache_read(make_addr(22'd11, 5'd2, 3'd0), rd);
        cache_read(make_addr(22'd12, 5'd2, 3'd0), rd);
        cache_read(make_addr(22'd13, 5'd2, 3'd0), rd);
        // Write to tag=10,set=2 to make it dirty
        cache_write(make_addr(22'd10, 5'd2, 3'd2), 32'hCAFEBABE, 4'b1111);
        // 5th miss → LRU eviction
        e0 = dbg_evicts;
        cache_read(make_addr(22'd14, 5'd2, 3'd0), rd);
        check("T6_evict_count", dbg_evicts, e0+1);
        // Re-read tag=14 → must HIT now
        h0 = dbg_hits;
        cache_read(make_addr(22'd14, 5'd2, 3'd0), rd);
        check("T6_hit_after_fill", dbg_hits, h0+1);

        // -----------------------------------------------------------------
        $display("\n=== T7: Multi-set sequential walk ===");
        m0 = dbg_misses;
        begin : seq_walk
            integer s;
            reg [31:0] tmp;
            for (s = 0; s < N_SETS; s = s+1) begin
                cache_read(make_addr(22'd5, s[4:0], 3'd0), tmp);
            end
        end
        // Each set gets exactly one cold miss = 32 misses total
        check("T7_miss_count", dbg_misses, m0 + N_SETS);

        // -----------------------------------------------------------------
        $display("\n=== T8: Final statistics sanity ===");
        $display("  Total hits    = %0d", dbg_hits);
        $display("  Total misses  = %0d", dbg_misses);
        $display("  Total evicts  = %0d", dbg_evicts);
        $display("  Pass: %0d   Fail: %0d", pass_count, fail_count);

        if (fail_count == 0)
            $display("\n*** ALL TESTS PASSED ***\n");
        else
            $display("\n*** %0d TEST(S) FAILED ***\n", fail_count);

        $finish;
    end

    // =========================================================================
    // Timeout watchdog
    // =========================================================================
    initial begin
        #5_000_000;
        $display("TIMEOUT — simulation exceeded 5 ms");
        $finish;
    end

    // =========================================================================
    // Optional waveform dump
    // =========================================================================
    initial begin
        $dumpfile("sim/tb_cache_ctrl.vcd");
        $dumpvars(0, tb_cache_ctrl);
    end

endmodule

`default_nettype wire
