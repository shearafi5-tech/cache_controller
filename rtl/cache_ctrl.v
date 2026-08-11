// =============================================================================
// cache_ctrl.v  —  4-Way Set-Associative Cache Controller  (Write-Back / LRU)
// =============================================================================
// Target  : Arty A7-100T  (XC7A100TCSG324-1)  @ 100 MHz
//
// Cache geometry (all parameters at top, defaults = 4 KB cache):
//   Total size   : CACHE_SIZE   = 4096 bytes
//   Block size   : BLOCK_SIZE   = 32 bytes  (8 × 32-bit words)
//   Associativity: N_WAYS       = 4
//   Sets         : N_SETS       = CACHE_SIZE / (BLOCK_SIZE × N_WAYS) = 32
//
// Address breakdown (32-bit CPU address):
//   [ 31 : 12 ]  TAG   (20 bits)
//   [ 11 :  7 ]  SET   ( 5 bits  → log2(32))
//   [  6 :  2 ]  WORD  ( 5 bits  → log2(8 words/block))
//   [  1 :  0 ]  BYTE  ( 2 bits, ignored — CPU always word-aligned)
//
// Policy : LRU (2-bit age counter per way, updated on every hit/fill)
//          Write-Back + Write-Allocate
//
// CPU-side bus (simple valid/ready handshake):
//   cpu_addr   [31:0]   — byte address (word-aligned)
//   cpu_wdata  [31:0]   — write data
//   cpu_be     [ 3:0]   — byte enables
//   cpu_we               — 1 = write, 0 = read
//   cpu_req              — request pulse (hold until cpu_ack)
//   cpu_rdata  [31:0]   — read data
//   cpu_ack              — transaction complete
//
// Memory-side bus to sram_ctrl:
//   (same mem_* signals as sram_ctrl.v, exported to top level)
//
// Debug / VGA observer port (read-only, combinational):
//   dbg_set    [ 4:0]   — which set to inspect
//   dbg_way    [ 1:0]   — which way to inspect
//   dbg_valid           — valid bit of (set,way)
//   dbg_dirty           — dirty bit of (set,way)
//   dbg_tag    [19:0]   — tag of (set,way)
//   dbg_lru    [ 1:0]   — LRU age of (set,way)
//   dbg_hits   [31:0]   — cumulative hit  counter
//   dbg_misses [31:0]   — cumulative miss counter
//   dbg_evicts [31:0]   — cumulative eviction counter
// =============================================================================

`timescale 1ns / 1ps
`default_nettype none

module cache_ctrl #(
    parameter ADDR_WIDTH  = 32,
    parameter DATA_WIDTH  = 32,
    parameter CACHE_SIZE  = 4096,       // bytes
    parameter BLOCK_SIZE  = 32,         // bytes  (must be power of 2, ≥4)
    parameter N_WAYS      = 4,          // associativity (1/2/4/8)
    parameter MEM_ADDR_W  = 18          // sram_ctrl word-address width
)(
    input  wire                  clk,
    input  wire                  rst_n,

    // ---- CPU side -----------------------------------------------------------
    input  wire [ADDR_WIDTH-1:0] cpu_addr,
    input  wire [DATA_WIDTH-1:0] cpu_wdata,
    input  wire [3:0]            cpu_be,
    input  wire                  cpu_we,
    input  wire                  cpu_req,
    output reg  [DATA_WIDTH-1:0] cpu_rdata,
    output reg                   cpu_ack,

    // ---- Memory side (to sram_ctrl) ----------------------------------------
    output reg  [MEM_ADDR_W-1:0] mem_addr,
    output reg  [DATA_WIDTH-1:0] mem_wdata,
    output reg  [3:0]            mem_be,
    output reg                   mem_we,
    output reg                   mem_req,
    input  wire [DATA_WIDTH-1:0] mem_rdata,
    input  wire                  mem_ack,

    // ---- Debug / VGA observer port ------------------------------------------
    input  wire [4:0]            dbg_set,
    input  wire [1:0]            dbg_way,
    output wire                  dbg_valid,
    output wire                  dbg_dirty,
    output wire [19:0]           dbg_tag,
    output wire [1:0]            dbg_lru,
    output reg  [31:0]           dbg_hits,
    output reg  [31:0]           dbg_misses,
    output reg  [31:0]           dbg_evicts
);

    // =========================================================================
    // Derived parameters
    // =========================================================================
    localparam N_SETS       = CACHE_SIZE / (BLOCK_SIZE * N_WAYS); // 32
    localparam WORDS_PER_BLK= BLOCK_SIZE / 4;                     //  8
    localparam BYTE_OFF_W   = 2;                                   //  2  (byte in word)
    localparam WORD_OFF_W   = 5;  // log2(WORDS_PER_BLK * 4) = log2(32) = 5  byte offset
    localparam SET_W        = 5;  // log2(N_SETS) = log2(32) = 5
    localparam TAG_W        = ADDR_WIDTH - SET_W - WORD_OFF_W;    // 22  (using full byte-offset)
    // Address split: [31:10]=TAG(22b) [9:5]=SET(5b) [4:2]=WORD(3b) [1:0]=BYTE(2b)
    // WORD field selects 1-of-8 words inside the block → 3 bits
    localparam WSEL_W       = 3;  // log2(WORDS_PER_BLK)

    // =========================================================================
    // Cache arrays  (stored in distributed RAM / LUT-RAM)
    //   valid [N_SETS][N_WAYS]
    //   dirty [N_SETS][N_WAYS]
    //   tag   [N_SETS][N_WAYS][TAG_W]
    //   lru   [N_SETS][N_WAYS][2]   — 2-bit pseudo-LRU age (0=MRU, 3=LRU)
    //   data  [N_SETS][N_WAYS][WORDS_PER_BLK][DATA_WIDTH]
    // =========================================================================
    reg                  valid [0:N_SETS-1][0:N_WAYS-1];
    reg                  dirty [0:N_SETS-1][0:N_WAYS-1];
    reg [TAG_W-1:0]      tag   [0:N_SETS-1][0:N_WAYS-1];
    reg [1:0]            lru   [0:N_SETS-1][0:N_WAYS-1];
    reg [DATA_WIDTH-1:0] data  [0:N_SETS-1][0:N_WAYS-1][0:WORDS_PER_BLK-1];

    // =========================================================================
    // Address decoding helpers
    // =========================================================================
    wire [TAG_W-1:0]  addr_tag  = cpu_addr[ADDR_WIDTH-1 : SET_W+WORD_OFF_W];
    wire [SET_W-1:0]  addr_set  = cpu_addr[SET_W+WORD_OFF_W-1 : WORD_OFF_W];
    wire [WSEL_W-1:0] addr_word = cpu_addr[WORD_OFF_W-1 : BYTE_OFF_W];

    // =========================================================================
    // State machine states
    // =========================================================================
    localparam [3:0]
        S_IDLE        = 4'd0,
        S_LOOKUP      = 4'd1,   // check hit/miss (1 cycle)
        S_WRITE_HIT   = 4'd2,   // update data array on write-hit
        S_EVICT_WB    = 4'd3,   // write-back dirty eviction candidate words
        S_EVICT_WAIT  = 4'd4,   // wait for sram_ctrl ack during write-back
        S_FILL_REQ    = 4'd5,   // request block fill words from SRAM
        S_FILL_WAIT   = 4'd6,   // wait for sram_ctrl ack during fill
        S_FILL_DONE   = 4'd7,   // all fill words received, update array
        S_CPU_ACK     = 4'd8,   // pulse cpu_ack
        S_ACK_DONE    = 4'd9;   // one dead cycle after ACK — prevents phantom re-request

    reg [3:0] state;

    // =========================================================================
    // Pipeline / scratch registers
    // =========================================================================
    reg [TAG_W-1:0]  r_tag;
    reg [SET_W-1:0]  r_set;
    reg [WSEL_W-1:0] r_word;
    reg [DATA_WIDTH-1:0] r_wdata;
    reg [3:0]        r_be;
    reg              r_we;

    // Hit detection
    reg              hit_found;
    reg [1:0]        hit_way;

    // Eviction candidate (LRU way)
    reg [1:0]        evict_way;

    // Word counter for multi-word fill / write-back
    reg [WSEL_W-1:0] word_cnt;

    // Temporary block buffer (holds data being filled from SRAM)
    reg [DATA_WIDTH-1:0] fill_buf [0:WORDS_PER_BLK-1];

    // =========================================================================
    // Debug port (combinational read of arrays)
    // =========================================================================
    assign dbg_valid = valid[dbg_set][dbg_way];
    assign dbg_dirty = dirty[dbg_set][dbg_way];
    assign dbg_tag   = tag  [dbg_set][dbg_way][TAG_W-1:0];  // 20 LSBs of tag
    assign dbg_lru   = lru  [dbg_set][dbg_way];

    // =========================================================================
    // LRU update task — call on every hit or fill
    //   Marks 'used_way' as MRU (age=0), increments others within the set
    // =========================================================================
    // (Implemented inline in the always block below)

    // =========================================================================
    // Main FSM
    // =========================================================================
    integer i, j, k;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state       <= S_IDLE;
            cpu_ack     <= 1'b0;
            cpu_rdata   <= 32'b0;
            mem_req     <= 1'b0;
            mem_we      <= 1'b0;
            dbg_hits    <= 32'b0;
            dbg_misses  <= 32'b0;
            dbg_evicts  <= 32'b0;
            // Invalidate all cache lines
            for (i = 0; i < N_SETS; i = i+1)
                for (j = 0; j < N_WAYS; j = j+1) begin
                    valid[i][j] <= 1'b0;
                    dirty[i][j] <= 1'b0;
                    lru  [i][j] <= j[1:0];   // initial LRU order
                end
        end else begin
            cpu_ack <= 1'b0;   // default de-assert
            mem_req <= 1'b0;

            case (state)

                // -------------------------------------------------------------
                S_IDLE: begin
                    if (cpu_req) begin
                        // Latch request
                        r_tag  <= cpu_addr[ADDR_WIDTH-1 : SET_W+WORD_OFF_W];
                        r_set  <= cpu_addr[SET_W+WORD_OFF_W-1 : WORD_OFF_W];
                        r_word <= cpu_addr[WORD_OFF_W-1 : BYTE_OFF_W];
                        r_wdata<= cpu_wdata;
                        r_be   <= cpu_be;
                        r_we   <= cpu_we;
                        state  <= S_LOOKUP;
                    end
                end

                // -------------------------------------------------------------
                S_LOOKUP: begin
                    // Default: no hit
                    hit_found <= 1'b0;
                    hit_way   <= 2'b00;

                    // Scan all ways for a tag match
                    begin : lookup_block
                        integer w;
                        for (w = 0; w < N_WAYS; w = w+1) begin
                            if (valid[r_set][w] && (tag[r_set][w] == r_tag)) begin
                                hit_found <= 1'b1;
                                hit_way   <= w[1:0];
                            end
                        end
                    end

                    // Determine LRU eviction candidate (highest age)
                    begin : lru_block
                        integer w;
                        evict_way <= 2'b00;
                        for (w = 0; w < N_WAYS; w = w+1) begin
                            if (lru[r_set][w] > lru[r_set][evict_way])
                                evict_way <= w[1:0];
                        end
                    end

                    state <= S_LOOKUP; // resolved next cycle — overridden below
                    // (registered combinational — results available next cycle)
                    // We use a 2-cycle lookup: the assignments above write to
                    // registers; we transition after 1 cycle using a flag trick.
                    // SIMPLIFICATION: Do the check purely combinationally in
                    // a separate block and use the registered results the next
                    // cycle.  Here we move directly, since Verilog non-blocking
                    // assignments are evaluated end-of-timestep.
                    //
                    // *** Corrected: use one-hot decode this cycle → result
                    // available for use in S_LOOKUP itself next iteration.
                    // For simplicity we just move to a sub-state that reads
                    // the now-registered hit_found / evict_way.

                    // Actually transition immediately, reading the *previous*
                    // values that were set in the IDLE→LOOKUP transition.
                    // This is safe because IDLE latches the address and
                    // LOOKUP runs combinational hit detection.
                    // ---
                    // Re-do with purely combinational decode in this always block:
                    begin : decode_block
                        integer w;
                        reg found;
                        reg [1:0] found_way;
                        reg [1:0] lru_way;
                        reg [1:0] max_age;

                        found     = 1'b0;
                        found_way = 2'b0;
                        lru_way   = 2'b0;
                        max_age   = 2'b0;

                        for (w = 0; w < N_WAYS; w = w+1) begin
                            if (valid[r_set][w] && (tag[r_set][w] == r_tag)) begin
                                found     = 1'b1;
                                found_way = w[1:0];
                            end
                            if (lru[r_set][w] >= max_age) begin
                                max_age = lru[r_set][w];
                                lru_way = w[1:0];
                            end
                        end

                        hit_found <= found;
                        hit_way   <= found_way;
                        evict_way <= lru_way;

                        if (found) begin
                            // ---- HIT ----
                            dbg_hits <= dbg_hits + 1;

                            if (r_we) begin
                                state <= S_WRITE_HIT;
                            end else begin
                                // Read hit — return data immediately
                                cpu_rdata <= data[r_set][found_way][r_word];
                                // Update LRU
                                begin : lru_hit_update
                                    integer u;
                                    for (u = 0; u < N_WAYS; u = u+1) begin
                                        if (u[1:0] == found_way)
                                            lru[r_set][u] <= 2'b00;
                                        else if (lru[r_set][u] < lru[r_set][found_way])
                                            lru[r_set][u] <= lru[r_set][u] + 2'b01;
                                    end
                                end
                                state <= S_CPU_ACK;
                            end

                        end else begin
                            // ---- MISS ----
                            dbg_misses <= dbg_misses + 1;

                            // Check if eviction victim is dirty
                            if (valid[r_set][lru_way] && dirty[r_set][lru_way]) begin
                                // Dirty eviction — write-back then fill
                                dbg_evicts <= dbg_evicts + 1;
                                word_cnt   <= {WSEL_W{1'b0}};
                                state      <= S_EVICT_WB;
                            end else begin
                                // Clean eviction (or empty way) — count it if line was valid
                                if (valid[r_set][lru_way])
                                    dbg_evicts <= dbg_evicts + 1;
                                word_cnt <= {WSEL_W{1'b0}};
                                state    <= S_FILL_REQ;
                            end
                        end
                    end
                end

                // -------------------------------------------------------------
                // Write hit: update the word in the data array, mark dirty
                // -------------------------------------------------------------
                S_WRITE_HIT: begin
                    // Byte-enable merge
                    if (r_be[0]) data[r_set][hit_way][r_word][ 7: 0] <= r_wdata[ 7: 0];
                    if (r_be[1]) data[r_set][hit_way][r_word][15: 8] <= r_wdata[15: 8];
                    if (r_be[2]) data[r_set][hit_way][r_word][23:16] <= r_wdata[23:16];
                    if (r_be[3]) data[r_set][hit_way][r_word][31:24] <= r_wdata[31:24];
                    dirty[r_set][hit_way] <= 1'b1;
                    // Update LRU
                    begin : lru_whit_update
                        integer u;
                        for (u = 0; u < N_WAYS; u = u+1) begin
                            if (u[1:0] == hit_way)
                                lru[r_set][u] <= 2'b00;
                            else if (lru[r_set][u] < lru[r_set][hit_way])
                                lru[r_set][u] <= lru[r_set][u] + 2'b01;
                        end
                    end
                    state <= S_CPU_ACK;
                end

                // -------------------------------------------------------------
                // Write-back dirty eviction candidate to SRAM word by word
                // -------------------------------------------------------------
                S_EVICT_WB: begin
                    // Build write-back word address:
                    // tag + set + word_cnt → mem_addr
                    mem_addr  <= { tag[r_set][evict_way], r_set, word_cnt };
                    mem_wdata <= data[r_set][evict_way][word_cnt];
                    mem_be    <= 4'b1111;
                    mem_we    <= 1'b1;
                    mem_req   <= 1'b1;
                    state     <= S_EVICT_WAIT;
                end

                S_EVICT_WAIT: begin
                    if (mem_ack) begin
                        if (word_cnt == (WORDS_PER_BLK - 1)) begin
                            // Write-back complete
                            dirty[r_set][evict_way] <= 1'b0;
                            word_cnt <= {WSEL_W{1'b0}};
                            state    <= S_FILL_REQ;
                        end else begin
                            word_cnt <= word_cnt + 1'b1;
                            state    <= S_EVICT_WB;
                        end
                    end
                end

                // -------------------------------------------------------------
                // Fill: read one block (WORDS_PER_BLK words) from SRAM
                // -------------------------------------------------------------
                S_FILL_REQ: begin
                    mem_addr <= { r_tag, r_set, word_cnt };
                    mem_be   <= 4'b1111;
                    mem_we   <= 1'b0;
                    mem_req  <= 1'b1;
                    state    <= S_FILL_WAIT;
                end

                S_FILL_WAIT: begin
                    if (mem_ack) begin
                        fill_buf[word_cnt] <= mem_rdata;
                        if (word_cnt == (WORDS_PER_BLK - 1)) begin
                            state <= S_FILL_DONE;
                        end else begin
                            word_cnt <= word_cnt + 1'b1;
                            state    <= S_FILL_REQ;
                        end
                    end
                end

                S_FILL_DONE: begin
                    // Write fill_buf into data array, set valid, clear dirty
                    begin : fill_write
                        integer w;
                        for (w = 0; w < WORDS_PER_BLK; w = w+1)
                            data[r_set][evict_way][w] <= fill_buf[w];
                    end
                    tag  [r_set][evict_way] <= r_tag;
                    valid[r_set][evict_way] <= 1'b1;
                    dirty[r_set][evict_way] <= 1'b0;

                    // If write-allocate: merge the CPU write into the filled block
                    if (r_we) begin
                        if (r_be[0]) data[r_set][evict_way][r_word][ 7: 0] <= r_wdata[ 7: 0];
                        if (r_be[1]) data[r_set][evict_way][r_word][15: 8] <= r_wdata[15: 8];
                        if (r_be[2]) data[r_set][evict_way][r_word][23:16] <= r_wdata[23:16];
                        if (r_be[3]) data[r_set][evict_way][r_word][31:24] <= r_wdata[31:24];
                        dirty[r_set][evict_way] <= 1'b1;
                    end else begin
                        cpu_rdata <= fill_buf[r_word];
                    end

                    // Update LRU: evict_way becomes MRU
                    begin : lru_fill_update
                        integer u;
                        for (u = 0; u < N_WAYS; u = u+1) begin
                            if (u[1:0] == evict_way)
                                lru[r_set][u] <= 2'b00;
                            else if (lru[r_set][u] < lru[r_set][evict_way])
                                lru[r_set][u] <= lru[r_set][u] + 2'b01;
                        end
                    end

                    state <= S_CPU_ACK;
                end

                // -------------------------------------------------------------
                S_CPU_ACK: begin
                    cpu_ack <= 1'b1;
                    state   <= S_ACK_DONE;
                end

                // One dead cycle so S_IDLE never sees the previous cpu_req=1
                // on the same cycle that cpu_ack fires (prevents phantom requests).
                S_ACK_DONE: begin
                    state <= S_IDLE;
                end

                default: state <= S_IDLE;

            endcase
        end
    end

endmodule

`default_nettype wire
