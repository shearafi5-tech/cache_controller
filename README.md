# Cache Controller + SRAM + VGA Visualiser
## Arty A7-100T FPGA Project

Target board: **Digilent Arty A7-100T** (XC7A100TCSG324-1)  
Toolchain: **Vivado 2022.x or later** (WebPACK licence is sufficient)  
Simulation: **Icarus Verilog 11+** (free, Linux/Windows/macOS)

---

## 1. What This Project Does

A complete, synthesisable Verilog system that demonstrates:

- A **4-way set-associative cache controller** (4 KB, write-back / write-allocate, LRU replacement)
- A **256 KB synchronous SRAM** backed by Xilinx Block RAM
- A **VGA display engine** (640×480 @ 60 Hz) that renders the live cache state as a colour-coded grid on any standard VGA monitor
- An **on-chip traffic generator** that drives configurable memory access patterns via slide switches and push buttons — no external CPU required

Every cache line state change is visible in real time on the monitor: lines turn green when clean, amber when dirty, white when just touched, and a 4-pixel LRU-age bar (blue = most-recently used, red = about to be evicted) lets you watch the replacement policy in action.

---

## 2. Repository Layout

```
fpga_cache_vga/
├── rtl/
│   ├── sram_ctrl.v        BRAM-backed synchronous SRAM controller
│   ├── cache_ctrl.v       4-way set-associative cache FSM
│   ├── vga_ctrl.v         640×480 @ 60 Hz VGA sync generator
│   ├── vga_display.v      Cache-state pixel renderer
│   ├── cpu_stim.v         On-chip traffic generator
│   └── top.v              Top-level integration + clocking
├── tb/
│   ├── tb_cache_ctrl.v    Cache controller testbench (10 tests)
│   └── tb_vga_ctrl.v      VGA timing testbench  (5 tests)
├── constraints/
│   └── arty_a7_100t.xdc   Pin assignments + timing constraints
├── scripts/
│   ├── create_project.tcl Vivado project creation script
│   └── run_sim.sh         Icarus Verilog simulation runner
└── sim/                   (created by run_sim.sh, holds VCD files)
```

---

## 3. Hardware Requirements

| Item | Detail |
|---|---|
| FPGA board | Digilent Arty A7-100T (XC7A100T-CSG324-1) |
| VGA display | Any monitor with a VGA (HD-15) input |
| Pmod VGA adapter | Digilent Pmod VGA (plugs into JB + JC + JD) |
| USB-A cable | For programming via Vivado / OpenOCD |

The Pmod VGA carries 4-bit-per-channel RGB (12-bit colour) plus HSYNC and VSYNC. It connects to three Pmod headers on the Arty board.


---

## 4. System Architecture

```
                    ┌──────────────────────────────────────────────┐
                    │                   top.v                      │
                    │                                              │
  CLK100MHZ ───────►│ clk_wiz_0 ─► sys_clk (100 MHz)             │
                    │            └► pclk    (25.175 MHz)          │
                    │                                              │
  sw[3:0]  ────────►│                                              │
  btn[3:0] ────────►│  cpu_stim.v ──► cache_ctrl.v ──► sram_ctrl.v│
                    │  (traffic gen)   (4-way LRU)    (BRAM 256KB)│
  led[3:0] ◄────────│                     │                       │
  rgb0     ◄────────│             dbg port│                       │
                    │                     ▼                       │
  vga_r[3:0]◄───────│  vga_display.v ◄── (combinational read)    │
  vga_g[3:0]◄───────│  (pixel renderer)                          │
  vga_b[3:0]◄───────│       ▲                                     │
  vga_hs   ◄────────│  vga_ctrl.v                                 │
  vga_vs   ◄────────│  (sync gen)                                 │
                    └──────────────────────────────────────────────┘
```

### Clock domains

| Domain | Source | Frequency | Used by |
|---|---|---|---|
| `sys_clk` | MMCM clk_out1 | 100 MHz | cache_ctrl, sram_ctrl, cpu_stim |
| `pclk`    | MMCM clk_out2 | 25.175 MHz | vga_ctrl, vga_display |

Reset is synchronised separately into each domain. The `last_set` / `last_way` signals crossing from `sys_clk` to `pclk` pass through a 2-flip-flop synchroniser, and `set_false_path` constraints are applied in the XDC.

---

## 5. Module Reference

### 5.1 `sram_ctrl.v` — SRAM Controller

Wraps Xilinx Block RAM as a single-port 256 KB (64 K × 32-bit) synchronous memory.

**Parameters**

| Parameter | Default | Description |
|---|---|---|
| `ADDR_WIDTH` | 18 | Word address width → 2^18 = 256 K words |
| `DATA_WIDTH` | 32 | Data bus width in bits |

**Port summary**

| Signal | Dir | Width | Description |
|---|---|---|---|
| `clk` / `rst_n` | in | 1 | Clock / active-low reset |
| `mem_addr` | in | 18 | Word address |
| `mem_wdata` | in | 32 | Write data |
| `mem_be` | in | 4 | Byte enables (one bit per byte) |
| `mem_we` | in | 1 | Write enable (1=write, 0=read) |
| `mem_req` | in | 1 | Transaction request |
| `mem_rdata` | out | 32 | Read data (valid one cycle after req) |
| `mem_ack` | out | 1 | Single-cycle transaction complete pulse |

**Behaviour:** accepts `mem_req`, latches parameters, performs the read or byte-enabled write on the next clock, then pulses `mem_ack`. The BRAM inference attribute `(* ram_style = "block" *)` ensures Vivado maps this to BRAM tiles, not LUT RAM.

---

### 5.2 `cache_ctrl.v` — Cache Controller

A 4-way set-associative, write-back / write-allocate cache with LRU replacement.

**Geometry (with default parameters)**

| Property | Value |
|---|---|
| Total size | 4 KB |
| Block (line) size | 32 bytes = 8 words |
| Number of ways | 4 |
| Number of sets | 4096 / (32 × 4) = **32** |
| Address breakdown | TAG [31:10] (22 b) · SET [9:5] (5 b) · WORD [4:2] (3 b) · BYTE [1:0] |

**Parameters**

| Parameter | Default | Description |
|---|---|---|
| `ADDR_WIDTH` | 32 | CPU byte address width |
| `DATA_WIDTH` | 32 | Data word width |
| `CACHE_SIZE` | 4096 | Cache capacity in bytes |
| `BLOCK_SIZE` | 32 | Block size in bytes |
| `N_WAYS` | 4 | Associativity |
| `MEM_ADDR_W` | 18 | Width of SRAM word address |


**CPU-side bus**

| Signal | Dir | Description |
|---|---|---|
| `cpu_addr [31:0]` | in | Byte address (must be word-aligned) |
| `cpu_wdata [31:0]` | in | Write data |
| `cpu_be [3:0]` | in | Byte enables |
| `cpu_we` | in | 1 = write, 0 = read |
| `cpu_req` | in | Assert to start a transaction; hold until `cpu_ack` |
| `cpu_rdata [31:0]` | out | Read data (valid when `cpu_ack` fires) |
| `cpu_ack` | out | Single-cycle pulse — transaction complete |

**Debug / observer port (read-only, combinational)**

| Signal | Dir | Description |
|---|---|---|
| `dbg_set [4:0]` | in | Which set to inspect (driven by vga_display) |
| `dbg_way [1:0]` | in | Which way to inspect |
| `dbg_valid` | out | Valid bit of (set, way) |
| `dbg_dirty` | out | Dirty bit of (set, way) |
| `dbg_tag [19:0]` | out | Tag of (set, way) |
| `dbg_lru [1:0]` | out | LRU age of (set, way) (0 = MRU, 3 = LRU) |
| `dbg_hits [31:0]` | out | Cumulative hit counter |
| `dbg_misses [31:0]` | out | Cumulative miss counter |
| `dbg_evicts [31:0]` | out | Cumulative eviction counter (clean + dirty) |

**FSM states**

```
IDLE → LOOKUP → (hit, read)  → CPU_ACK → ACK_DONE → IDLE
              → (hit, write) → WRITE_HIT → CPU_ACK → ACK_DONE → IDLE
              → (miss, dirty eviction) → EVICT_WB → EVICT_WAIT
                                           ↕ (8 words)
                                         FILL_REQ → FILL_WAIT
                                           ↕ (8 words)
                                         FILL_DONE → CPU_ACK → ACK_DONE → IDLE
              → (miss, clean/empty) ──── FILL_REQ → ... → CPU_ACK → ACK_DONE → IDLE
```

**LRU policy:** Each way holds a 2-bit age field (0 = MRU, 3 = LRU). On every hit or fill, the accessed way's age is set to 0 and all other ways in the same set whose age was less than the accessed way's previous age are incremented by 1. This implements strict 4-way LRU with no approximation.

**Write policy:** Write-back (dirty lines are written to SRAM only on eviction) + write-allocate (a write miss first fills the block, then merges the write into the cache).

---

### 5.3 `vga_ctrl.v` — VGA Sync Generator

Produces standard 640×480 @ 60 Hz VGA timing from a 25.175 MHz pixel clock.

| Output | Description |
|---|---|
| `hsync` | Horizontal sync (active LOW, 96-pixel pulse) |
| `vsync` | Vertical sync (active LOW, 2-line pulse) |
| `hpos [9:0]` | Current pixel column within visible area (0–639) |
| `vpos [9:0]` | Current pixel row within visible area (0–479) |
| `active` | High during the 640×480 visible region |
| `frame_start` | Single-cycle pulse at the start of each new frame |

Timing (pixel counts per line / line counts per frame):

```
Horizontal: visible=640  FP=16  sync=96  BP=48  total=800
Vertical:   visible=480  FP=10  sync=2   BP=33  total=525
```

---

### 5.4 `vga_display.v` — Cache State Pixel Renderer

Converts the live cache array state into coloured pixels at 25 MHz, one pixel per clock.

**Screen layout**

```
 y   0 – 31   Title bar:  "CACHE CTRL + SRAM    ARTY A7-100T"
 y  32 – 63   Stats bar:   HITS:XXXXX  MISS:XXXXX  EVCT:XXXXX  HIT%:XXX%
 y  64 – 79   Grid header: WAY 0  WAY 1  WAY 2  WAY 3
 y  80 – 463  Grid body:   32 rows × 4 columns of cache cells
 y 464 – 479  Bottom bar:  solid colour accent
```

**Cell colours**

| Colour | Meaning |
|---|---|
| Dark grey | Invalid (empty) line |
| Green | Valid, clean (matches SRAM) |
| Amber | Valid, dirty (modified, not yet written back) |
| White flash | Cell touched by the most recent access (~1 second) |

**LRU bar:** A 4-pixel-wide vertical bar on the left edge of each cell shows the LRU age: bright blue = most recently used (age 0), dark red = least recently used (age 3, next eviction candidate).

**Stats bar** updates every pixel clock with live cumulative counters and a calculated hit-rate percentage (integer 0–100 %).

**Font:** A built-in 5×7 pixel bitmap ROM provides digits 0–9 and the capital letters needed for all on-screen labels. No external font memory is required.

---

### 5.5 `cpu_stim.v` — Traffic Generator

Drives the cache controller with configurable memory access patterns. No external CPU is needed.

**Controls**

| Input | Function |
|---|---|
| `sw[1:0]` | Pattern select (see below) |
| `sw[2]` | 0 = reads only · 1 = alternating read / write |
| `sw[3]` | 0 = fast (100-cycle gap) · 1 = slow (40 ms gap, easy to see on LEDs) |
| `btn[0]` | Single step — one access per button press |
| `btn[1]` | Run — continuous accesses |
| `btn[2]` | Reset cache and counters |
| `btn[3]` | Pause continuous run |

**Access patterns**

| `sw[1:0]` | Pattern | What you will see on the VGA display |
|---|---|---|
| `00` | Sequential | Green cells fill left-to-right, top-to-bottom across all sets |
| `01` | Strided (128-byte steps) | Different sets light up in a repeating stride pattern |
| `10` | Thrash set 0 | 5 addresses all map to set 0 — watch the LRU bar cycle and amber (dirty) cells appear and disappear |
| `11` | LFSR pseudo-random | Scattered accesses across all sets; steady-state shows mixed hit / miss |


---

### 5.6 `top.v` — Top Level

Integrates all modules and handles board-level resources.

**Board I/O mapping**

| Board resource | Pin | Function |
|---|---|---|
| `CLK100MHZ` | E3 | 100 MHz system oscillator input |
| `sw[0]` | A8 | Access pattern bit 0 |
| `sw[1]` | C11 | Access pattern bit 1 |
| `sw[2]` | C10 | R/W mode |
| `sw[3]` | A10 | Speed select |
| `btn[0]` | D9 | Single step |
| `btn[1]` | C9 | Run |
| `btn[2]` | B9 | Reset |
| `btn[3]` | B8 | Pause |
| `led[0]` | H5 | Cache busy |
| `led[1]` | J5 | Last access was a HIT |
| `led[2]` | T9 | Last access was a MISS |
| `led[3]` | T10 | MMCM locked (clock stable) |
| `rgb0` | G6/F6/E1 | RGB LED: green=hit, red=miss, blue=idle |

**VGA pin mapping (Pmod VGA)**

| Channel | Pmod | Arty pins |
|---|---|---|
| Red [3:0] | JB top | E15, E16, D15, C15 |
| HSYNC | JB bottom | J17 |
| VSYNC | JB bottom | J18 |
| Green [3:0] | JC top | U12, V12, V10, V11 |
| Blue [3:0] | JD top | H4, H1, G1, G3 |

---

## 6. Quick-Start: Simulation

Requires `iverilog` ≥ 11 and `vvp`. Install on Ubuntu/Debian:

```bash
sudo apt update && sudo apt install iverilog
```

Run both testbenches:

```bash
cd fpga_cache_vga
bash scripts/run_sim.sh
```

Expected output:

```
=== T1: Cold read (compulsory miss) ===
  PASS  [T1_cold_read]  ...
...
*** ALL TESTS PASSED ***

=== VGA Timing Verification ===
  PASS  [_hsync_low_count]  ...
...
*** ALL VGA TIMING TESTS PASSED ***
```

View waveforms (optional):

```bash
sudo apt install gtkwave
gtkwave sim/tb_cache_ctrl.vcd &
gtkwave sim/tb_vga_ctrl.vcd   &
```

### What the cache testbench covers

| Test | Scenario |
|---|---|
| T1 | Cold read — compulsory miss, block fill from SRAM |
| T2 | Repeat read — cache hit, 1-cycle response |
| T3 | Write hit — dirty bit asserted |
| T4 | Read after write — returns written data |
| T5 | Byte-enable write — only the selected byte is modified |
| T6 | 4-way fill + 5th access — LRU eviction triggered |
| T7 | Sequential walk — 32 sets × 1 cold miss each |
| T8 | Statistics sanity — counters cross-checked |

### What the VGA testbench covers

| Test | Scenario |
|---|---|
| T1/T2 | Hsync pulse count over 2 full frames (96 low cycles/line × 525 lines × 2 frames = 100 800) |
| T5 | Active pixel count (640 × 480 × 2 frames = 614 400) |
| T6 | `hpos` / `vpos` never exceed 639 / 479 while `active` is high |
| T7 | `frame_start` fires exactly twice in 2 full frames |

---

## 7. Quick-Start: FPGA Build (Vivado)

### Step 1 — Create the Vivado project

```bash
cd fpga_cache_vga
vivado -mode batch -source scripts/create_project.tcl
```

This creates `vivado/cache_vga/cache_vga.xpr` and generates the `clk_wiz_0` MMCM IP automatically.

To auto-run synthesis → implementation → bitstream, open `create_project.tcl` and change line:

```tcl
set DO_IMPL  0
```
to:
```tcl
set DO_IMPL  1
```

then re-run the command above.

### Step 2 — Open the project (GUI)

```bash
vivado vivado/cache_vga/cache_vga.xpr
```

### Step 3 — Generate bitstream (GUI flow)

1. Flow Navigator → **Run Synthesis** → wait for completion
2. Flow Navigator → **Run Implementation** → wait for completion
3. Flow Navigator → **Generate Bitstream** → wait for completion

Expected resource utilisation (approximate):

| Resource | Used | Available | % |
|---|---|---|---|
| LUT | ~3 500 | 63 400 | ~5 % |
| FF | ~1 800 | 126 800 | ~1 % |
| BRAM (36K) | 8 | 135 | 6 % |
| DSP | 0 | 240 | 0 % |
| BUFG | 2 | 32 | 6 % |

### Step 4 — Program the board

Connect the Arty A7-100T via USB. In Vivado:

1. **Open Hardware Manager** → **Open Target** → **Auto Connect**
2. **Program Device** → select `top.bit`
3. Click **Program**

Alternatively from the Tcl console:

```tcl
open_hw_manager
connect_hw_server
open_hw_target
program_hw_devices [get_hw_devices xc7a100t_0] \
    -bitfile vivado/cache_vga/cache_vga.runs/impl_1/top.bit
```


---

## 8. Operating the Board

### Power-on sequence

1. Connect the Pmod VGA adapter to headers **JB**, **JC**, **JD**
2. Connect a VGA monitor to the Pmod VGA's HD-15 connector
3. Program the bitstream
4. `led[3]` (MMCM locked) illuminates — the system clock is stable
5. The monitor shows the cache visualiser grid with all cells dark grey (cache cold)

### Running access patterns

1. Set `sw[1:0]` to choose a pattern (see section 5.5)
2. Set `sw[2]` to add writes (amber dirty cells) or keep it 0 for read-only
3. Set `sw[3]` = 0 (fast, default) — cells update rapidly
4. Press **btn[1]** (Run) — the pattern starts

Watch on the display:
- Cells turn **green** as lines are filled (clean misses)
- Cells turn **amber** after a write (dirty = differs from SRAM)
- A **white border flash** highlights each newly-touched cell for about 1 second
- The **LRU bar** cycles through blue → teal → orange → red as lines age
- The **stats bar** shows hit/miss/eviction counts and hit-rate percentage

### Watching conflict thrashing (sw = 1010)

Set `sw[1:0]` = `10` (thrash pattern) and `sw[2]` = `1` (writes enabled):

- Only Set 0 will be active — rows 1–31 stay grey
- Five addresses cycle through Set 0's 4 ways; the 5th always evicts the LRU way
- Amber cells appear (writes) and immediately disappear (evicted → written back to SRAM)
- Hit rate visible in the stats bar will be low (mostly misses)

### Single-stepping

1. Press **btn[3]** (Pause) to stop continuous run
2. Press **btn[0]** (Step) once per access — observe each individual transition
3. `led[1]` (green) = hit, `led[2]` (red) = miss

### Resetting

Press **btn[2]** at any time to reset the cache (all lines invalidated, counters zeroed). The display returns to all-grey. SRAM contents are preserved.

---

## 9. Understanding the VGA Display

```
┌────────────────────────────────────────────────────────────────────┐
│          CACHE CTRL + SRAM    ARTY A7-100T              (title)   │
├────────────────────────────────────────────────────────────────────┤
│  HITS:00042  MISS:00180  EVCT:00010  HIT%:019%          (stats)   │
├──────────────┬──────────────┬──────────────┬──────────────────────┤
│   WAY 0      │   WAY 1      │   WAY 2      │   WAY 3    (header)  │
├──┬───────────┼──┬───────────┼──┬───────────┼──┬───────────────────┤
│ 0│ ██ V:1    │  │ ██ V:0    │  │ ██ V:1    │  │ ██ V:1  (set 0)  │
│ 1│ ██ V:0    │  │ ██ V:0    │  │ ██ V:0    │  │ ██ V:0  (set 1)  │
│  │  ...      │  │  ...      │  │  ...      │  │  ...             │
│31│ ██ V:1    │  │ ██ V:1    │  │ ██ V:0    │  │ ██ V:1  (set 31) │
└──┴───────────┴──┴───────────┴──┴───────────┴──┴───────────────────┘

Left column (2 chars): set index 00–31
Left-edge bar per cell (4 px wide): LRU age colour
  Blue  = age 0 (MRU — used most recently, last to be evicted)
  Teal  = age 1
  Orange= age 2
  Red   = age 3 (LRU — eviction candidate)
Cell fill colour:
  Dark grey = invalid (empty)
  Green     = valid, clean
  Amber     = valid, dirty (write-back pending)
  White     = last-touched cell (flash, ~1 s)
```

---

## 10. Design Decisions

| Decision | Rationale |
|---|---|
| 4-way set-associative, 32 sets, 32-byte blocks | Fits in Xilinx LUT-RAM (distributed RAM) without needing BRAM for tag/data arrays; leaves BRAM free for the 256 KB SRAM |
| Write-back + write-allocate | Minimises SRAM traffic; dirty lines are only written back on eviction |
| LRU with 2-bit age counters | Exact LRU for 4 ways; a 2-bit per-way counter is cheap at 32 sets × 4 ways = 256 flip-flops |
| SRAM on BRAM, cache on LUT-RAM | BRAM gives 1-cycle read with registered output; LUT-RAM gives same-cycle combinational read needed for debug port → avoids clock-domain problem in VGA display |
| Combinational debug port | The VGA pixel renderer scans all 32×4 = 128 cells once per frame (at 25 MHz); a synchronous port would require a FIFO or dual-port RAM and greatly complicate timing |
| S_ACK_DONE state | Prevents the phantom-request race: if `cpu_req` is still asserted on the cycle `cpu_ack` fires, S_IDLE would immediately start a new transaction. One dead cycle after ACK ensures the requestor has time to deassert `cpu_req` |
| 2-FF CDC for last_set/last_way | The 5+2 bits crossing from 100 MHz to 25 MHz are stable for many cycles; a 2-FF synchroniser is sufficient and keeps area minimal |
| MMCM not PLL | The Arty A7-100T has MMCM resources available and Vivado automatically selects the correct primitive for fractional output frequencies (25.175 MHz cannot be achieved exactly with integer dividers from PLL) |
| On-chip traffic generator | Removes the need for a soft-core CPU, making the design self-contained for demonstration without a full SoC |

---

## 11. Verifying Correct Operation on Board

### Checklist

- [ ] `led[3]` is solid ON (MMCM locked) within 1 second of programming
- [ ] VGA monitor detects signal and shows the grid layout (not "no signal")
- [ ] All 32 × 4 = 128 cells are dark grey at power-on (cache cold)
- [ ] After pressing btn[1] with sw=`0000`, cells turn green progressively (sequential read fills)
- [ ] With sw=`0100` (sequential + writes), some cells turn amber
- [ ] After btn[2] (reset), all cells return to dark grey and counters reset to 0
- [ ] With sw=`1010` (thrash), only Set 0 row shows activity; hit% stays low
- [ ] With sw=`1100` (thrash + writes), amber cells appear and disappear in Set 0

### Signals to check with ILA (if adding debug cores)

If you want to probe internal signals with Vivado's Integrated Logic Analyser:

1. In Vivado, add `mark_debug` attributes to signals of interest in `cache_ctrl.v`
2. Re-run synthesis → insert ILA core → implement → generate bitstream
3. Useful signals: `state`, `cpu_req`, `cpu_ack`, `mem_req`, `mem_ack`, `dbg_hits`, `dbg_misses`

---

## 12. Extending the Design

**Change cache geometry:** Edit the parameters in `cache_ctrl.v` instantiation inside `top.v`. Valid combinations (N_SETS × N_WAYS × BLOCK_SIZE must equal CACHE_SIZE):

| CACHE_SIZE | BLOCK_SIZE | N_WAYS | N_SETS |
|---|---|---|---|
| 4 096 | 32 | 4 | 32 (default) |
| 4 096 | 32 | 2 | 64 |
| 8 192 | 32 | 4 | 64 |
| 4 096 | 64 | 4 | 16 |

Note: changing N_SETS also changes `SET_W` which affects the address breakdown — update the VGA display `N_SETS` parameter to match.

**Add FIFO or RANDOM replacement:** Replace the LRU age-update logic in `cache_ctrl.v` with a FIFO load-order counter or a 16-bit Galois LFSR.

**Connect a real CPU:** The `cpu_*` bus is a simple valid/ready handshake compatible with a MicroBlaze or PicoRV32 data port. Replace `cpu_stim` with the CPU's data master and connect `cpu_rdata`/`cpu_ack` back.

**Increase SRAM size:** Change `MEM_ADDR_W` and the BRAM depth in `sram_ctrl.v`. The XC7A100T has 135 × 36 Kb = 4.7 Mb of BRAM; a 1 MB SRAM uses only 22 %.

---

## 13. File Checksums (simulation output reference)

After running `bash scripts/run_sim.sh`, you should see:

```
tb_cache_ctrl:  Pass: 10   Fail: 0    *** ALL TESTS PASSED ***
tb_vga_ctrl:    Pass:  5   Fail: 0    *** ALL VGA TIMING TESTS PASSED ***
```

Any other result indicates a tool-chain issue (wrong iverilog version) or an accidental edit to the RTL.

---

*Project generated for the Arty A7-100T FPGA. All RTL is synthesisable Verilog-2001 / Verilog-2005 compatible with Vivado 2022+. Simulated with Icarus Verilog 12.0.*
