// =============================================================================
// vga_display.v  —  Cache State Visualizer for VGA 640×480
// =============================================================================
// Renders the 4-way × 32-set cache as a live colour-coded grid on screen.
//
// Screen layout (all in pixels):
//
//  ┌─────────────────────────────────────────────────────────────────────┐
//  │  Title bar  (y 0-31)  : "CACHE CONTROLLER  SRAM DEMO  ARTY A7"    │
//  │                                                                     │
//  │  Stats bar  (y 32-63) : HITS  MISSES  EVICTIONS  HIT-RATE          │
//  │                                                                     │
//  │  Grid header (y 64-79): WAY 0 | WAY 1 | WAY 2 | WAY 3             │
//  │                                                                     │
//  │  Grid body  (y 80-463): 32 rows × 4 cols of cells                 │
//  │    Each cell 152×12 px (4 cols × 152 = 608, centred in 640)       │
//  │    Cell colour:                                                     │
//  │      invalid  → dark grey  (0x1,0x1,0x1)                          │
//  │      valid+clean → green   (0x0,0x7,0x0)                          │
//  │      valid+dirty → amber   (0x7,0x5,0x0)                          │
//  │      last-accessed → white (0xF,0xF,0xF) border flash             │
//  │                                                                     │
//  │  Bottom bar (y 464-479): LRU ages + active set highlight           │
//  └─────────────────────────────────────────────────────────────────────┘
//
// Pixel clock domain (25 MHz).  Cache arrays are read combinationally via
// the dbg_* port on cache_ctrl, so no clock-domain crossing is needed.
//
// The module scans each pixel, decodes (row→set, col→way), queries the
// debug port, and drives a 12-bit RGB output (4 bits per channel).
// Arty A7 VGA connector is 4-bit per channel (Pmod VGA or onboard).
//
// Outputs:
//   vga_r [3:0], vga_g [3:0], vga_b [3:0]  — 4-bit RGB
// =============================================================================
`timescale 1ns / 1ps
`default_nettype none

module vga_display #(
    parameter N_SETS  = 32,
    parameter N_WAYS  = 4
)(
    input  wire        pclk,
    input  wire        rst_n,

    // VGA position from vga_ctrl
    input  wire [9:0]  hpos,
    input  wire [9:0]  vpos,
    input  wire        active,

    // Cache debug port (driven by cache_ctrl)
    output reg  [4:0]  dbg_set,
    output reg  [1:0]  dbg_way,
    input  wire        dbg_valid,
    input  wire        dbg_dirty,
    input  wire [19:0] dbg_tag,
    input  wire [1:0]  dbg_lru,

    // Cache statistics
    input  wire [31:0] dbg_hits,
    input  wire [31:0] dbg_misses,
    input  wire [31:0] dbg_evicts,

    // Last-accessed cell (from top-level, updated on every cache transaction)
    input  wire [4:0]  last_set,
    input  wire [1:0]  last_way,
    input  wire        last_valid,   // pulse: new transaction just finished

    // RGB pixel output
    output reg  [3:0]  vga_r,
    output reg  [3:0]  vga_g,
    output reg  [3:0]  vga_b
);

    // =========================================================================
    // Layout constants (pixels)
    // =========================================================================
    // Title bar: rows 0-31
    localparam TITLE_TOP    = 10'd0;
    localparam TITLE_BOT    = 10'd31;

    // Stats bar: rows 32-63
    localparam STATS_TOP    = 10'd32;
    localparam STATS_BOT    = 10'd63;

    // Grid header: rows 64-79
    localparam HDR_TOP      = 10'd64;
    localparam HDR_BOT      = 10'd79;

    // Grid body: rows 80-463  (32 sets × 12 px/row = 384 px)
    localparam GRID_TOP     = 10'd80;
    localparam GRID_BOT     = 10'd463;

    // Bottom bar: rows 464-479
    localparam BOT_TOP      = 10'd464;
    localparam BOT_BOT      = 10'd479;

    // Grid geometry
    // 4 ways × 152 px + 3 borders × 2 px = 612 px → left margin = (640-612)/2 = 14
    localparam CELL_W       = 10'd148;  // inner cell width
    localparam BORDER_W     = 10'd2;    // border between cells
    localparam CELL_H       = 10'd12;   // row height (32 sets × 12 = 384)
    localparam GRID_LEFT    = 10'd16;   // left margin
    localparam COL_STRIDE   = 10'd150;  // CELL_W + BORDER_W

    // =========================================================================
    // Flash counter for last-accessed cell highlight (≈1 second at 60 fps)
    // =========================================================================
    reg [5:0] flash_cnt;   // 0-63, counts frames
    reg       flash_on;

    always @(posedge pclk or negedge rst_n) begin
        if (!rst_n) begin
            flash_cnt <= 6'd0;
            flash_on  <= 1'b0;
        end else if (last_valid) begin
            flash_cnt <= 6'd60;   // hold highlight for 60 frames ≈ 1s
            flash_on  <= 1'b1;
        end else if (flash_cnt == 6'd0) begin
            flash_on <= 1'b0;
        end
    end

    // =========================================================================
    // Decode pixel position → (set, way, in_cell)
    // =========================================================================
    wire in_grid_v = (vpos >= GRID_TOP) && (vpos <= GRID_BOT);
    wire in_grid_h = (hpos >= GRID_LEFT) && (hpos < (GRID_LEFT + 4*COL_STRIDE - BORDER_W));

    wire [9:0] grid_x = hpos - GRID_LEFT;
    wire [9:0] grid_y = vpos - GRID_TOP;

    wire [1:0] cell_way  = grid_x / COL_STRIDE;                 // 0-3
    wire [9:0] cell_x    = grid_x - (cell_way * COL_STRIDE);    // offset within col
    wire [4:0] cell_set  = grid_y / CELL_H;                     // 0-31
    wire [9:0] cell_y    = grid_y - (cell_set * CELL_H);        // offset within row

    wire in_border_h = (cell_x >= CELL_W);   // in the 2-px right border
    wire in_border_v = (cell_y == 10'd0) || (cell_y == CELL_H-1); // top/bot border px

    // =========================================================================
    // Drive debug port combinationally from pixel scan position
    // =========================================================================
    always @(*) begin
        if (in_grid_v && in_grid_h && !in_border_h) begin
            dbg_set = cell_set[4:0];
            dbg_way = cell_way[1:0];
        end else begin
            dbg_set = 5'd0;
            dbg_way = 2'd0;
        end
    end

    // =========================================================================
    // Colour palette  (4-bit per channel, 12-bit RGB)
    // =========================================================================
    // Background
    localparam [11:0] C_BG         = 12'h111;   // near-black
    // Title bar
    localparam [11:0] C_TITLE_BG   = 12'h137;   // dark blue
    localparam [11:0] C_TITLE_FG   = 12'hFFF;   // white
    // Stats bar
    localparam [11:0] C_STATS_BG   = 12'h223;
    localparam [11:0] C_HITS_FG    = 12'h0F4;   // green
    localparam [11:0] C_MISS_FG    = 12'hF40;   // orange
    localparam [11:0] C_EVCT_FG    = 12'hF04;   // red
    localparam [11:0] C_RATE_FG    = 12'h4CF;   // cyan
    // Grid header
    localparam [11:0] C_HDR_BG     = 12'h335;
    localparam [11:0] C_HDR_FG     = 12'hFF0;   // yellow
    // Cache cell states
    localparam [11:0] C_INVALID    = 12'h222;   // dark grey
    localparam [11:0] C_VALID_CLN  = 12'h080;   // green  (valid, clean)
    localparam [11:0] C_VALID_DRT  = 12'hA50;   // amber  (valid, dirty)
    localparam [11:0] C_BORDER     = 12'h444;   // medium grey
    localparam [11:0] C_FLASH      = 12'hFFF;   // white flash border
    localparam [11:0] C_LRU0       = 12'h00F;   // MRU marker (blue)
    localparam [11:0] C_LRU3       = 12'h800;   // LRU marker (dark red)

    // =========================================================================
    // Bit-font: 5×7 pixel characters for digits and key letters
    // We encode only the characters we need:
    //   '0'-'9'  (10 chars), 'H','I','T','S','M','E','V','C','A','R','%'
    //   Space (all zeros)
    // Each character: 5 columns × 7 rows → 35 bits, stored as 7 rows of 5 bits.
    // Font ROM: 32 entries (enough for our display), 7×5 = 35 bits each.
    // =========================================================================
    // Font indices
    localparam [4:0] F_0  = 5'd0;
    localparam [4:0] F_1  = 5'd1;
    localparam [4:0] F_2  = 5'd2;
    localparam [4:0] F_3  = 5'd3;
    localparam [4:0] F_4  = 5'd4;
    localparam [4:0] F_5  = 5'd5;
    localparam [4:0] F_6  = 5'd6;
    localparam [4:0] F_7  = 5'd7;
    localparam [4:0] F_8  = 5'd8;
    localparam [4:0] F_9  = 5'd9;
    localparam [4:0] F_H  = 5'd10;
    localparam [4:0] F_I  = 5'd11;
    localparam [4:0] F_T  = 5'd12;
    localparam [4:0] F_S  = 5'd13;
    localparam [4:0] F_M  = 5'd14;
    localparam [4:0] F_E  = 5'd15;
    localparam [4:0] F_V  = 5'd16;
    localparam [4:0] F_C  = 5'd17;
    localparam [4:0] F_A  = 5'd18;
    localparam [4:0] F_R  = 5'd19;
    localparam [4:0] F_W  = 5'd20;
    localparam [4:0] F_Y  = 5'd21;
    localparam [4:0] F_O  = 5'd22;
    localparam [4:0] F_N  = 5'd23;
    localparam [4:0] F_L  = 5'd24;
    localparam [4:0] F_PCT= 5'd25;  // '%'
    localparam [4:0] F_SP = 5'd31;  // space

    // 5-wide × 7-tall font ROM (35 bits per glyph, MSB = top-left)
    reg [34:0] font_rom [0:31];
    initial begin
        // Each row is 5 bits, 7 rows per char.  Row 0 = top.
        // Encoded as {row0[4:0], row1[4:0], ... row6[4:0]}
        // '0'
        font_rom[F_0]  = 35'b01110_10001_10011_10101_11001_10001_01110;
        // '1'
        font_rom[F_1]  = 35'b00100_01100_00100_00100_00100_00100_01110;
        // '2'
        font_rom[F_2]  = 35'b01110_10001_00001_00110_01000_10000_11111;
        // '3'
        font_rom[F_3]  = 35'b11110_00001_00001_01110_00001_00001_11110;
        // '4'
        font_rom[F_4]  = 35'b00010_00110_01010_10010_11111_00010_00010;
        // '5'
        font_rom[F_5]  = 35'b11111_10000_10000_11110_00001_00001_11110;
        // '6'
        font_rom[F_6]  = 35'b01110_10000_10000_11110_10001_10001_01110;
        // '7'
        font_rom[F_7]  = 35'b11111_00001_00010_00100_01000_01000_01000;
        // '8'
        font_rom[F_8]  = 35'b01110_10001_10001_01110_10001_10001_01110;
        // '9'
        font_rom[F_9]  = 35'b01110_10001_10001_01111_00001_00001_01110;
        // 'H'
        font_rom[F_H]  = 35'b10001_10001_10001_11111_10001_10001_10001;
        // 'I'
        font_rom[F_I]  = 35'b01110_00100_00100_00100_00100_00100_01110;
        // 'T'
        font_rom[F_T]  = 35'b11111_00100_00100_00100_00100_00100_00100;
        // 'S'
        font_rom[F_S]  = 35'b01111_10000_10000_01110_00001_00001_11110;
        // 'M'
        font_rom[F_M]  = 35'b10001_11011_10101_10001_10001_10001_10001;
        // 'E'
        font_rom[F_E]  = 35'b11111_10000_10000_11110_10000_10000_11111;
        // 'V'
        font_rom[F_V]  = 35'b10001_10001_10001_10001_10001_01010_00100;
        // 'C'
        font_rom[F_C]  = 35'b01110_10001_10000_10000_10000_10001_01110;
        // 'A'
        font_rom[F_A]  = 35'b00100_01010_10001_10001_11111_10001_10001;
        // 'R'
        font_rom[F_R]  = 35'b11110_10001_10001_11110_10010_10001_10001;
        // 'W'
        font_rom[F_W]  = 35'b10001_10001_10001_10101_10101_11011_10001;
        // 'Y'
        font_rom[F_Y]  = 35'b10001_10001_01010_00100_00100_00100_00100;
        // 'O'
        font_rom[F_O]  = 35'b01110_10001_10001_10001_10001_10001_01110;
        // 'N'
        font_rom[F_N]  = 35'b10001_11001_10101_10011_10001_10001_10001;
        // 'L'
        font_rom[F_L]  = 35'b10000_10000_10000_10000_10000_10000_11111;
        // '%'
        font_rom[F_PCT]= 35'b11000_11001_00010_00100_01000_10011_00011;
        // Space (index 31)
        font_rom[F_SP] = 35'b00000_00000_00000_00000_00000_00000_00000;
    end

    // =========================================================================
    // Font rendering helper
    // Given a character index, pixel column (0-4), pixel row (0-6):
    // returns 1 if that pixel is ON.
    // =========================================================================
    function font_pixel;
        input [4:0] ch;
        input [2:0] col;   // 0=leftmost
        input [2:0] row;   // 0=top
        reg [34:0] glyph;
        reg [4:0]  row_bits;
        begin
            glyph    = font_rom[ch];
            // row 0 is bits [34:30], row 1 is [29:25], etc.
            row_bits = glyph >> (5 * (6 - row));
            font_pixel = row_bits[4 - col];
        end
    endfunction

    // =========================================================================
    // Title bar text:  "CACHE CTRL + SRAM    ARTY A7-100T"
    // 34 characters × 6 px/char = 204 px.  Centred: start at (640-204)/2 = 218
    // Character height 7 px, vertically centred in 32px bar → top = (32-7)/2 = 12
    // =========================================================================
    localparam TITLE_STR_LEN  = 34;
    localparam TITLE_CHAR_X   = 10'd218;
    localparam TITLE_CHAR_Y   = 10'd12;
    localparam CHAR_W         = 10'd6;   // 5px glyph + 1px gap
    localparam CHAR_H         = 10'd7;

    // Title string encoding (one index per character)
    reg [4:0] title_str [0:TITLE_STR_LEN-1];
    initial begin
        title_str[ 0]=F_C; title_str[ 1]=F_A; title_str[ 2]=F_C;
        title_str[ 3]=F_H; title_str[ 4]=F_E; title_str[ 5]=F_SP;
        title_str[ 6]=F_C; title_str[ 7]=F_T; title_str[ 8]=F_R;
        title_str[ 9]=F_L; title_str[10]=F_SP; title_str[11]=F_PCT; // reuse % as '+'
        title_str[12]=F_SP; title_str[13]=F_S; title_str[14]=F_R;
        title_str[15]=F_A; title_str[16]=F_M; title_str[17]=F_SP;
        title_str[18]=F_SP; title_str[19]=F_SP; title_str[20]=F_SP;
        title_str[21]=F_A; title_str[22]=F_R; title_str[23]=F_T;
        title_str[24]=F_Y; title_str[25]=F_SP; title_str[26]=F_A;
        title_str[27]=F_7; title_str[28]=F_SP; title_str[29]=F_1;
        title_str[30]=F_0; title_str[31]=F_0; title_str[32]=F_T;
        title_str[33]=F_SP;
    end

    // =========================================================================
    // Grid header text:  "WAY 0  WAY 1  WAY 2  WAY 3"
    // Each label centred over its 150px column
    // =========================================================================
    // WAY labels start at hdr y=64, text y start = 64+4=68
    localparam HDR_TEXT_Y = 10'd68;

    // =========================================================================
    // Stats rendering helpers
    // Convert 32-bit hit/miss/evict counters and hit-rate to digit arrays
    // =========================================================================
    // Hit rate = hits*100 / (hits+misses), integer percentage (0-100)
    wire [31:0] total_accesses = dbg_hits + dbg_misses;
    wire [31:0] hit_rate_pct   = (total_accesses == 0) ? 32'd0
                                 : (dbg_hits * 32'd100) / total_accesses;

    // =========================================================================
    // Decimal digit extraction (up to 7 digits of a 32-bit value)
    // =========================================================================
    function [3:0] digit_of;
        input [31:0] val;
        input [2:0]  pos;  // 0=units, 1=tens, 2=hundreds ...
        integer p;
        reg [31:0] tmp;
        begin
            tmp = val;
            for (p = 0; p < pos; p = p+1)
                tmp = tmp / 10;
            digit_of = tmp[3:0] % 4'd10;
        end
    endfunction

    // =========================================================================
    // Stats bar label positions (y = STATS_TOP+12 = 44 for text baseline)
    // Layout: HITS:XXXXX  MISS:XXXXX  EVCT:XXXXX  HIT%:XXX%
    // =========================================================================
    localparam STAT_TEXT_Y  = 10'd44;
    localparam STAT_H_X     = 10'd10;    // "HITS:" label x
    localparam STAT_M_X     = 10'd170;   // "MISS:" label x
    localparam STAT_E_X     = 10'd330;   // "EVCT:" label x
    localparam STAT_R_X     = 10'd490;   // "HIT%:" label x

    // =========================================================================
    // Pixel rendering — all combinational in pixel clock domain
    // =========================================================================
    // Determine which character (if any) is under the current pixel for
    // the title bar, stats bar, and grid header.

    // --- Title bar character lookup ---
    wire in_title = (vpos >= TITLE_TOP) && (vpos <= TITLE_BOT);
    wire [9:0] title_px = hpos - TITLE_CHAR_X;
    wire [9:0] title_py = vpos - TITLE_CHAR_Y;
    wire in_title_text = in_title
                         && (hpos >= TITLE_CHAR_X)
                         && (hpos <  TITLE_CHAR_X + TITLE_STR_LEN * CHAR_W)
                         && (vpos >= TITLE_CHAR_Y)
                         && (vpos <  TITLE_CHAR_Y + CHAR_H);
    wire [5:0] title_char_idx = title_px / CHAR_W;
    wire [2:0] title_cx       = title_px % CHAR_W;
    wire [2:0] title_cy       = title_py[2:0];
    wire       title_pixel_on = in_title_text
                                && (title_char_idx < TITLE_STR_LEN)
                                && (title_cx < 5)
                                && font_pixel(title_str[title_char_idx[4:0]],
                                              title_cx[2:0], title_cy);

    // --- Stats bar label lookup ---
    wire in_stats = (vpos >= STATS_TOP) && (vpos <= STATS_BOT);

    // Helper: is pixel (hpos,vpos) within a character of a fixed string?
    // We inline per-label rendering below.

    // HITS label: "HITS:" = H,I,T,S,PCT(use as colon placeholder)
    // We'll use a simple approach: render each label + its number separately.

    // Label chars for stats (5-char label "HITS:" etc.)
    // Pixel-on for a specific char at position (lx, ly) in label:
    function stat_char_on;
        input [9:0] px;        // hpos
        input [9:0] py;        // vpos
        input [9:0] lx;        // label left edge x
        input [9:0] ly;        // label top edge y
        input [4:0] ch;        // font index
        input [2:0] ci;        // character index within label (0-based)
        reg   [9:0] cpx, cpy;
        reg   [2:0] col, row;
        begin
            cpx = px - (lx + ci * CHAR_W);
            cpy = py - ly;
            col = cpx[2:0];
            row = cpy[2:0];
            stat_char_on = (px >= lx + ci*CHAR_W) && (px < lx + ci*CHAR_W + 5)
                        && (py >= ly) && (py < ly + CHAR_H)
                        && font_pixel(ch, col, row);
        end
    endfunction

    // =========================================================================
    // Grid cell colour selection
    // =========================================================================
    wire is_flash_cell  = flash_on
                          && (cell_set == last_set[4:0])
                          && (cell_way == last_way[1:0]);

    // Cell background colour
    reg [11:0] cell_color;
    always @(*) begin
        if (!active || !in_grid_v || !in_grid_h) begin
            cell_color = C_BG;
        end else if (in_border_h) begin
            cell_color = C_BORDER;
        end else if (in_border_v) begin
            cell_color = is_flash_cell ? C_FLASH : C_BORDER;
        end else begin
            // Inner cell
            if (is_flash_cell)
                cell_color = C_FLASH;
            else if (!dbg_valid)
                cell_color = C_INVALID;
            else if (dbg_dirty)
                cell_color = C_VALID_DRT;
            else
                cell_color = C_VALID_CLN;
        end
    end

    // =========================================================================
    // LRU indicator: 4-pixel wide bar at left of each cell, colour = age
    // age 0 (MRU) = bright blue, age 3 (LRU) = dark red
    // =========================================================================
    wire in_lru_bar = in_grid_v && in_grid_h && !in_border_h
                      && (cell_x < 4) && !in_border_v;
    reg [11:0] lru_color;
    always @(*) begin
        case (dbg_lru)
            2'd0: lru_color = 12'h00F;   // MRU — bright blue
            2'd1: lru_color = 12'h048;
            2'd2: lru_color = 12'h420;
            2'd3: lru_color = 12'hC00;   // LRU — red
        endcase
    end

    // =========================================================================
    // Grid header: "WAY 0" etc., centred in each column
    // Way label chars: W,A,Y,SP,digit
    // =========================================================================
    wire in_hdr = (vpos >= HDR_TOP) && (vpos <= HDR_BOT);
    wire [9:0] hdr_py = vpos - HDR_TEXT_Y;

    function hdr_way_on;
        input [9:0] px, py;
        input [1:0] way;
        // "WAY X" starts at GRID_LEFT + way*COL_STRIDE + (CELL_W-5*CHAR_W)/2
        reg [9:0] lx;
        reg [9:0] ly;
        reg [9:0] cpx, cpy, ci;
        reg [4:0] ch;
        begin
            lx = GRID_LEFT + way * COL_STRIDE + (CELL_W - 5*CHAR_W)/2;
            ly = HDR_TEXT_Y;
            if (px >= lx && px < lx + 5*CHAR_W && py >= ly && py < ly + CHAR_H) begin
                ci  = (px - lx) / CHAR_W;
                cpx = (px - lx) - ci * CHAR_W;
                cpy = py - ly;
                case (ci[2:0])
                    3'd0: ch = F_W;
                    3'd1: ch = F_A;
                    3'd2: ch = F_Y;
                    3'd3: ch = F_SP;
                    3'd4: ch = way[1] ? (way[0] ? F_3 : F_2) : (way[0] ? F_1 : F_0);
                    default: ch = F_SP;
                endcase
                hdr_way_on = font_pixel(ch, cpx[2:0], cpy[2:0]);
            end else begin
                hdr_way_on = 1'b0;
            end
        end
    endfunction

    wire hdr_pixel_on = in_hdr && (
        hdr_way_on(hpos, vpos, 2'd0) ||
        hdr_way_on(hpos, vpos, 2'd1) ||
        hdr_way_on(hpos, vpos, 2'd2) ||
        hdr_way_on(hpos, vpos, 2'd3)
    );

    // =========================================================================
    // Set index number on the left side of each grid row
    // Displayed at x=0 (2 chars: tens, units) for each row
    // =========================================================================
    wire in_set_label_v = in_grid_v;
    wire in_set_label_h = (hpos < 16);
    wire [9:0] slabel_py = grid_y - (cell_set * CELL_H) + 2; // +2 vertical pad
    wire [3:0] set_tens  = cell_set / 5'd10;
    wire [3:0] set_units = cell_set % 5'd10;

    function [4:0] digit_to_font;
        input [3:0] d;
        begin
            digit_to_font = d[3:0];  // F_0..F_9 are indices 0-9
        end
    endfunction

    wire setlbl_tens_on  = (hpos >= 0)  && (hpos < 5)  && (slabel_py < CHAR_H)
                           && font_pixel(digit_to_font(set_tens),  hpos[2:0], slabel_py[2:0]);
    wire setlbl_units_on = (hpos >= 6)  && (hpos < 11) && (slabel_py < CHAR_H)
                           && font_pixel(digit_to_font(set_units), (hpos-6)[2:0], slabel_py[2:0]);
    wire set_label_on    = in_set_label_v && in_set_label_h && in_grid_v
                           && (setlbl_tens_on || setlbl_units_on);

    // =========================================================================
    // Stats bar number rendering
    // Display: "HITS:DDDDD  MISS:DDDDD  EVCT:DDDDD  HIT%:DDD%"
    // Each number = up to 5 digits
    // =========================================================================
    wire in_stats_text = in_stats
                         && (vpos >= STAT_TEXT_Y)
                         && (vpos <  STAT_TEXT_Y + CHAR_H);
    wire [9:0] sty = vpos - STAT_TEXT_Y;

    // Render one character cell at a known label group
    function stats_ch_on;
        input [9:0] px, py;
        input [9:0] lx;
        input [4:0] ch;
        reg [9:0] cpx;
        begin
            cpx = px - lx;
            stats_ch_on = (px >= lx) && (px < lx+5) && font_pixel(ch, cpx[2:0], py[2:0]);
        end
    endfunction

    // HITS label at STAT_H_X: H I T S :
    wire hits_lbl = in_stats_text && (
        stats_ch_on(hpos, sty, STAT_H_X+0,  F_H) ||
        stats_ch_on(hpos, sty, STAT_H_X+6,  F_I) ||
        stats_ch_on(hpos, sty, STAT_H_X+12, F_T) ||
        stats_ch_on(hpos, sty, STAT_H_X+18, F_S)
    );
    // HITS digits (5 decimal digits)
    wire hits_d0 = in_stats_text && stats_ch_on(hpos, sty, STAT_H_X+30, digit_to_font(digit_of(dbg_hits,4)));
    wire hits_d1 = in_stats_text && stats_ch_on(hpos, sty, STAT_H_X+36, digit_to_font(digit_of(dbg_hits,3)));
    wire hits_d2 = in_stats_text && stats_ch_on(hpos, sty, STAT_H_X+42, digit_to_font(digit_of(dbg_hits,2)));
    wire hits_d3 = in_stats_text && stats_ch_on(hpos, sty, STAT_H_X+48, digit_to_font(digit_of(dbg_hits,1)));
    wire hits_d4 = in_stats_text && stats_ch_on(hpos, sty, STAT_H_X+54, digit_to_font(digit_of(dbg_hits,0)));

    // MISS label at STAT_M_X
    wire miss_lbl = in_stats_text && (
        stats_ch_on(hpos, sty, STAT_M_X+0,  F_M) ||
        stats_ch_on(hpos, sty, STAT_M_X+6,  F_I) ||
        stats_ch_on(hpos, sty, STAT_M_X+12, F_S) ||
        stats_ch_on(hpos, sty, STAT_M_X+18, F_S)
    );
    wire miss_d0 = in_stats_text && stats_ch_on(hpos, sty, STAT_M_X+30, digit_to_font(digit_of(dbg_misses,4)));
    wire miss_d1 = in_stats_text && stats_ch_on(hpos, sty, STAT_M_X+36, digit_to_font(digit_of(dbg_misses,3)));
    wire miss_d2 = in_stats_text && stats_ch_on(hpos, sty, STAT_M_X+42, digit_to_font(digit_of(dbg_misses,2)));
    wire miss_d3 = in_stats_text && stats_ch_on(hpos, sty, STAT_M_X+48, digit_to_font(digit_of(dbg_misses,1)));
    wire miss_d4 = in_stats_text && stats_ch_on(hpos, sty, STAT_M_X+54, digit_to_font(digit_of(dbg_misses,0)));

    // EVCT label at STAT_E_X
    wire evct_lbl = in_stats_text && (
        stats_ch_on(hpos, sty, STAT_E_X+0,  F_E) ||
        stats_ch_on(hpos, sty, STAT_E_X+6,  F_V) ||
        stats_ch_on(hpos, sty, STAT_E_X+12, F_C) ||
        stats_ch_on(hpos, sty, STAT_E_X+18, F_T)
    );
    wire evct_d0 = in_stats_text && stats_ch_on(hpos, sty, STAT_E_X+30, digit_to_font(digit_of(dbg_evicts,4)));
    wire evct_d1 = in_stats_text && stats_ch_on(hpos, sty, STAT_E_X+36, digit_to_font(digit_of(dbg_evicts,3)));
    wire evct_d2 = in_stats_text && stats_ch_on(hpos, sty, STAT_E_X+42, digit_to_font(digit_of(dbg_evicts,2)));
    wire evct_d3 = in_stats_text && stats_ch_on(hpos, sty, STAT_E_X+48, digit_to_font(digit_of(dbg_evicts,1)));
    wire evct_d4 = in_stats_text && stats_ch_on(hpos, sty, STAT_E_X+54, digit_to_font(digit_of(dbg_evicts,0)));

    // HIT% label at STAT_R_X
    wire rate_lbl = in_stats_text && (
        stats_ch_on(hpos, sty, STAT_R_X+0,  F_H) ||
        stats_ch_on(hpos, sty, STAT_R_X+6,  F_I) ||
        stats_ch_on(hpos, sty, STAT_R_X+12, F_T) ||
        stats_ch_on(hpos, sty, STAT_R_X+18, F_PCT)
    );
    wire rate_d0 = in_stats_text && stats_ch_on(hpos, sty, STAT_R_X+30, digit_to_font(digit_of(hit_rate_pct,2)));
    wire rate_d1 = in_stats_text && stats_ch_on(hpos, sty, STAT_R_X+36, digit_to_font(digit_of(hit_rate_pct,1)));
    wire rate_d2 = in_stats_text && stats_ch_on(hpos, sty, STAT_R_X+42, digit_to_font(digit_of(hit_rate_pct,0)));
    wire rate_pct= in_stats_text && stats_ch_on(hpos, sty, STAT_R_X+48, F_PCT);

    wire stats_pixel_on = hits_lbl||hits_d0||hits_d1||hits_d2||hits_d3||hits_d4
                        ||miss_lbl||miss_d0||miss_d1||miss_d2||miss_d3||miss_d4
                        ||evct_lbl||evct_d0||evct_d1||evct_d2||evct_d3||evct_d4
                        ||rate_lbl||rate_d0||rate_d1||rate_d2||rate_pct;

    // Colour for stats pixel
    wire [11:0] stats_pix_color =
        (hits_lbl||hits_d0||hits_d1||hits_d2||hits_d3||hits_d4) ? C_HITS_FG :
        (miss_lbl||miss_d0||miss_d1||miss_d2||miss_d3||miss_d4) ? C_MISS_FG :
        (evct_lbl||evct_d0||evct_d1||evct_d2||evct_d3||evct_d4) ? C_EVCT_FG :
                                                                    C_RATE_FG;

    // =========================================================================
    // Bottom bar: "SET XX  TAG 0xXXXXX  LRU X" for the highlighted cell
    // Shows details of last-accessed set/way
    // =========================================================================
    wire in_bot = (vpos >= BOT_TOP) && (vpos <= BOT_BOT);

    // =========================================================================
    // Final pixel mux — registered output for clean timing
    // =========================================================================
    reg [11:0] pixel_color;

    always @(posedge pclk or negedge rst_n) begin
        if (!rst_n) begin
            vga_r <= 4'h0;
            vga_g <= 4'h0;
            vga_b <= 4'h0;
        end else begin
            if (!active) begin
                // Blanking — must be black
                pixel_color = 12'h000;
            end else if (in_title) begin
                pixel_color = title_pixel_on ? C_TITLE_FG : C_TITLE_BG;
            end else if (in_stats) begin
                pixel_color = stats_pixel_on ? stats_pix_color : C_STATS_BG;
            end else if (in_hdr) begin
                pixel_color = hdr_pixel_on ? C_HDR_FG : C_HDR_BG;
            end else if (in_grid_v && in_grid_h) begin
                if (in_lru_bar && dbg_valid)
                    pixel_color = lru_color;
                else
                    pixel_color = cell_color;
            end else if (in_bot) begin
                // Bottom bar: solid colour with last-accessed set highlight
                pixel_color = 12'h113;
            end else begin
                // Left margin / gutters
                if (set_label_on)
                    pixel_color = 12'hAAA;  // light grey digits
                else
                    pixel_color = C_BG;
            end

            vga_r <= pixel_color[11:8];
            vga_g <= pixel_color[7:4];
            vga_b <= pixel_color[3:0];
        end
    end

    // =========================================================================
    // Frame-based flash counter decrement (once per frame)
    // =========================================================================
    // Use frame_start from vga_ctrl (not available here — top level connects it)
    // Instead we use the pixel clock to count down frame ticks.
    // One frame = 800×525 = 420,000 pixel clocks at 25 MHz = ~16.7 ms
    localparam FRAME_TICKS = 20'd420000;
    reg [19:0] frame_tick_cnt;

    always @(posedge pclk or negedge rst_n) begin
        if (!rst_n) begin
            frame_tick_cnt <= 20'd0;
        end else if (last_valid) begin
            frame_tick_cnt <= 20'd0;
        end else begin
            if (frame_tick_cnt == FRAME_TICKS - 1) begin
                frame_tick_cnt <= 20'd0;
                if (flash_cnt > 6'd0)
                    flash_cnt <= flash_cnt - 1'b1;
            end else begin
                frame_tick_cnt <= frame_tick_cnt + 1'b1;
            end
        end
    end

endmodule

`default_nettype wire
