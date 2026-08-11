// =============================================================================
// sram_ctrl.v  —  Synchronous BRAM-backed "SRAM" Controller
// =============================================================================
// Target  : Arty A7-100T  (XC7A100T)
// Memory  : 256 KB  (64 K × 32-bit words) mapped onto Xilinx Block RAM
// Port    : Single-port, synchronous, byte-enable writes
//
// Interface (CPU / Cache side):
//   mem_addr   [17:0]  – word address  (18 bits → 64 K words)
//   mem_wdata  [31:0]  – write data
//   mem_be     [ 3:0]  – byte enables  (1 = write that byte)
//   mem_we              – write enable (1 = write, 0 = read)
//   mem_req             – transaction request (1 = active)
//   mem_rdata  [31:0]  – read data  (valid 1 cycle after req when ~we)
//   mem_ack             – transaction complete  (1 cycle pulse)
//
// The BRAM has a 1-cycle read latency so we pulse ack the cycle after req.
// =============================================================================

`timescale 1ns / 1ps
`default_nettype none

module sram_ctrl #(
    parameter ADDR_WIDTH = 18,          // 2^18 = 256 K words of 32 bits = 256 KB
    parameter DATA_WIDTH = 32
)(
    input  wire                  clk,
    input  wire                  rst_n,

    // CPU / Cache bus
    input  wire [ADDR_WIDTH-1:0] mem_addr,
    input  wire [DATA_WIDTH-1:0] mem_wdata,
    input  wire [3:0]            mem_be,     // byte enables
    input  wire                  mem_we,
    input  wire                  mem_req,
    output reg  [DATA_WIDTH-1:0] mem_rdata,
    output reg                   mem_ack
);

    // -------------------------------------------------------------------------
    // BRAM instantiation  (inferred)
    // 64 K × 32-bit = 2 Mb — fits comfortably in XC7A100T (135 × 36Kb BRAMs)
    // -------------------------------------------------------------------------
    (* ram_style = "block" *)
    reg [DATA_WIDTH-1:0] bram [0:(1<<ADDR_WIDTH)-1];

    // -------------------------------------------------------------------------
    // State machine  (2-state: IDLE → ACK in one clock)
    // -------------------------------------------------------------------------
    localparam S_IDLE = 1'b0;
    localparam S_ACK  = 1'b1;

    reg state;

    // Latch request parameters so they are stable during ACK
    reg [ADDR_WIDTH-1:0] addr_r;
    reg [DATA_WIDTH-1:0] wdata_r;
    reg [3:0]            be_r;
    reg                  we_r;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state     <= S_IDLE;
            mem_ack   <= 1'b0;
            mem_rdata <= {DATA_WIDTH{1'b0}};
        end else begin
            mem_ack <= 1'b0;   // default: de-assert

            case (state)
                // ---------------------------------------------------------
                S_IDLE: begin
                    if (mem_req) begin
                        addr_r  <= mem_addr;
                        wdata_r <= mem_wdata;
                        be_r    <= mem_be;
                        we_r    <= mem_we;
                        state   <= S_ACK;
                    end
                end

                // ---------------------------------------------------------
                S_ACK: begin
                    if (we_r) begin
                        // Byte-enable write
                        if (be_r[0]) bram[addr_r][ 7: 0] <= wdata_r[ 7: 0];
                        if (be_r[1]) bram[addr_r][15: 8] <= wdata_r[15: 8];
                        if (be_r[2]) bram[addr_r][23:16] <= wdata_r[23:16];
                        if (be_r[3]) bram[addr_r][31:24] <= wdata_r[31:24];
                    end else begin
                        // Read
                        mem_rdata <= bram[addr_r];
                    end
                    mem_ack <= 1'b1;
                    state   <= S_IDLE;
                end

                default: state <= S_IDLE;
            endcase
        end
    end

endmodule

`default_nettype wire
