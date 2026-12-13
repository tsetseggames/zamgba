# Agent Integration Specification: Mergen & Zamgba Skill

This document details the architectural design and implementation plan for integrating AI coding assistants (such as the Zed Agent and Gemini CLI) into the Zamgba development ecosystem.

---

## 1. Target User Persona

The primary users of this integration are game developers transitioning from modern game engines and frameworks (e.g., Unity, Godot, pygame, Unreal Engine) into Game Boy Advance (GBA) development.

### User Characteristics & Mental Model Gaps
- **High Abstraction Expectations**: Accustomed to automatic double buffering, dynamic heap allocations (`malloc`, `new`, garbage collection), floating-point vectors (`Vector2`, `deltaTime`), and camera transform hierarchies.
- **Unfamiliar with Constrained Hardware**:
  - GBA features an ARM7TDMI processor with **no FPU** and **no hardware division**.
  - Distinct tiered memory spaces: 32 KB fast IWRAM (32-bit bus), 256 KB slower EWRAM (16-bit bus), 96 KB unified VRAM, and 32 MB ROM.
  - Strict display raster timings: 160 active scanlines followed by a 68-scanline Vertical Blank period (VBlank, ~4.97 ms / 83,784 CPU cycles).
  - Fixed hardware tables: 128 Object Attribute Memory (OAM) slots, 16 background and 16 sprite palettes (4bpp / 16 colors per palette).

---

## 2. Core Functional Requirements

1. **GBA Concept Demystification**: Translate modern engine abstractions into GBA hardware primitives (e.g., Unity `SpriteRenderer` $\rightarrow$ GBA OAM entry; `Camera` $\rightarrow$ `REG_BGxHOFS` / `REG_BGxVOFS` scroll registers).
2. **Deterministic Hardware Resource Accounting**: Calculate exact VRAM footprint (Charblock and Screenblock distribution), detect address overlaps, and verify section boundaries.
3. **Coding Pattern Guidance**: Detect and advise against common GBA anti-patterns (e.g., division in inner loops, software floats, un-synchronized busy-waiting loops, missing `.iwram` linkage for ISRs).
4. **Prompt-Triggered Auditing (Phase 1 Target)**: Enable users to request inspections via natural language prompts without requiring a heavy language server daemon.

---

## 3. Minimal Viable Architecture

To minimize maintenance overhead for solo developers while maximizing cross-agent reusability, the architecture consists of two decoupled components kept directly in the `zamgba` repository:

```
+-------------------------------------------------------------------------+
|                              Developer                                  |
|                 (Prompt: "Check my GBA resource usage")                 |
+------------------------------------+------------------------------------+
                                     |
                                     v
+------------------------------------+------------------------------------+
|                      Agent Host (Zed / Gemini CLI)                      |
|                                                                         |
|   +-----------------------------------------------------------------+   |
|   |                       zamgba Skill (SKILL.md)                   |   |
|   |  - Concept bridge & guidance rules (Modern -> GBA)              |   |
|   |  - Audit SOP (inspect source code -> extract params -> report)  |   |
|   +--------------------------------+--------------------------------+   |
|                                    |                                    |
|                       Reads code / executes CLI                         |
+------------------------------------+------------------------------------+
                                     |
                                     v
+------------------------------------+------------------------------------+
|                        mergen (CLI Tool)                                |
|                        (Mongolian: мэргэн)                              |
|                                                                         |
|  - VRAM block interval intersection & overlap detection                 |
|  - ELF binary section size validator (.iwram, .ewram, .rom)             |
|  - PNG asset palette count and tile deduplication                       |
|  - VBlank DMA transfer cycle budgeting                                  |
+-------------------------------------------------------------------------+
```

### Component 1: `mergen` (CLI Tool)
- **Name Origin**: Mongolian **мэргэн** (*mergen*), meaning "wise person" or "sharpshooter / master marksman".
- **Nature**: A lightweight, deterministic native command-line utility implemented in Zig under `tools/mergen/`.
- **Role**: Handles all mathematically exact, binary-level, and hardware-boundary calculations that LLMs cannot reliably perform without hallucination.

### Component 2: `zamgba` (Agent Skill)
- **Nature**: A standardized skill definition file (`skills/zamgba/SKILL.md`) compliant with the Zed Agent Skills specification and transferable to Gemini CLI system instructions.
- **Role**: Provides the LLM with domain-specific knowledge, modern-to-GBA concept translations, and a step-by-step Standard Operating Procedure (SOP) to audit code and invoke `mergen`.

---

## 4. Division of Responsibilities

| Responsibility | Handled By `mergen` | Handled By `zamgba` Skill |
| :--- | :---: | :---: |
| Natural language translation of modern concepts | No | **Yes** |
| Extracting mode and dimensions from `main.zig` | No | **Yes** |
| Exact VRAM Charblock & Screenblock overlap math | **Yes** | No |
| Parsing ELF binary section headers (`.iwram`, `.ewram`) | **Yes** | No |
| Counting unique colors in PNG files & Tile hashing | **Yes** | No |
| Calculating CPU / DMA cycle budget vs 83,784 VBlank limit | **Yes** | No |
| Suggesting fixed-point replacement for division/floats | No | **Yes** |
| Providing code refactoring diffs for the developer | No | **Yes** |

---

## 5. Planned Capabilities of `mergen`

`mergen` accepts CLI flags and emits structured JSON output for consumption by agents.

### 5.1. VRAM Topology & Collision Engine (`mergen vram`)

The VRAM auditor is the centerpiece of `mergen`, designed to guarantee that complex multi-layer GBA graphical setups are mathematically sound and free of hardware address corruption before code is executed on hardware or emulators.

#### 5.1.1. Core Capabilities & Algorithmic Verifications

1. **Background Character Block (CBB) vs. Screen Block (SBB) Interleaved Collision Detection**:
   - In Mode 0, 1, and 2, the lower 64 KB of VRAM (`0x06000000`–`0x0600FFFF`) is shared between:
     - 4 Character Base Blocks (CBB 0..3), 16 KB (16,384 bytes) each, storing raw tile pixel data.
     - 32 Screen Base Blocks (SBB 0..31), 2 KB (2,048 bytes) each, storing tilemap map entries (`ScreenEntry`, 2 bytes per cell).
   - Because 1 CBB spans exactly 8 SBBs (e.g., CBB 0 occupies the address range of SBB 0..7), loading large tilesets can quietly overwrite tilemap matrices.
   - **Mathematical Check**: For each background layer $i \in [0, 3]$:
     $$\text{CBB\_Interval}_i = \left[\text{CBB}_i \times 16384,\, \text{CBB}_i \times 16384 + \text{tile\_count}_i \times \text{bytes\_per\_tile}\right)$$
     where $\text{bytes\_per\_tile} = 32$ (4-bpp) or $64$ (8-bpp).
     For each background layer $j \in [0, 3]$:
     $$\text{SBB\_Interval}_j = \left[\text{SBB}_j \times 2048,\, \text{SBB}_j \times 2048 + \text{map\_sbb\_count}_j \times 2048\right)$$
     where $\text{map\_sbb\_count}$ is determined by map size: $32 \times 32 \to 1\text{ SBB}$, $64 \times 32 \text{ or } 32 \times 64 \to 2\text{ SBBs}$, $64 \times 64 \to 4\text{ SBBs}$.
     `mergen` verifies:
     $$\forall i, j: \quad \text{CBB\_Interval}_i \cap \text{SBB\_Interval}_j = \emptyset$$
     Any non-empty intersection is flagged with exact byte boundaries and overlapping tile/map indices.

2. **Multi-Layer SBB Overlap & Wrapping Verification**:
   - Ensures distinct active background layers (BG0–BG3) do not point to overlapping SBB intervals:
     $$\forall j \ne k: \quad \text{SBB\_Interval}_j \cap \text{SBB\_Interval}_k = \emptyset$$
   - Confirms that multi-SBB maps do not overflow past SBB 31 (exceeding `0x0600FFFF`).

3. **OBJ VRAM Physical Boundary Enforcement**:
   - Sprite tiles reside in Character Blocks 4 and 5 (`0x06010000`–`0x06017FFF`), providing strictly 32 KB of storage.
   - In 1D OBJ mapping, hardware Attribute 2 indexes tiles in 32-byte units (10-bit `tile_index` $\in [0, 1023]$).
   - Validates that every sprite allocation satisfies:
     $$\text{tile\_index} + \text{tile\_count} \le 1024$$
   - For 8-bpp sprites (where 1 tile = 64 bytes = 2 base units), verifies even-index alignment and checks that capacity does not exceed 512 8-bpp tiles.

4. **Buddy Allocator Internal Fragmentation & "Dead Zone" Audit**:
   - Because the runtime zero-heap Buddy allocator rounds requests up to powers of two ($2^N$), allocating an arbitrary tile count creates internal fragmentation:
     $$\text{wasted\_units} = 2^{\lceil \log_2(\text{tile\_count}) \rceil} - \text{tile\_count}$$
   - *Example*: An animated character needing 33 tiles occupies an Order-6 block (64 units), wasting 31 units (992 bytes, ~3% of entire OBJ VRAM).
   - `mergen` analyzes all sprite assets, identifies high-waste allocations ($\ge 25\%$ wasted units), and provides refactoring recommendations (e.g., trimming redundant frames or padding to an exact power-of-two).

5. **Dual-Paradigm Conflict Detection (Buddy vs. Manual `tile_index`)**:
   - While casual mixing of manual `options.tile_index` and runtime Buddy allocation is strongly discouraged, high-control projects may partition VRAM.
   - `mergen` audits manual tile ranges against the buddy allocator's allocation tree, detecting:
     - Direct address collisions between manually placed sprites and buddy-allocated blocks.
     - "Dead zone incursions": when a developer attempts to manually place a small sprite into the unallocated tail/padding of an active buddy block. Because buddy deallocation will coalesce the entire block, this pattern guarantees silent memory corruption when the parent block is freed.

6. **Deterministic Offline Layout Planner (`--plan-layout`)**:
   - For advanced developers who reject runtime buddy fragmentation entirely and choose manual `tile_index` assignment, `mergen` operates as an offline bin-packer.
   - Ingests all static and streaming sprite assets, computes an optimal, 100% dense zero-fragmentation layout, and outputs the exact `tile_index` constants to paste into `options.tile_index`.

#### 5.1.2. CLI Command & Arguments

```bash
zig build mergen -- vram \
  --mode 0 \
  --bg0-cbb 0 --bg0-tiles 256 --bg0-bpp 4 --bg0-sbb 24 --bg0-size 32x32 \
  --bg1-cbb 1 --bg1-tiles 192 --bg1-bpp 4 --bg1-sbb 26 --bg1-size 64x32 \
  --sprite player --tiles 33 --bpp 4 --alloc buddy \
  --sprite hud_font --tiles 16 --bpp 4 --alloc manual --tile-index 0 \
  --plan-layout
```

#### 5.1.3. Structured Output Specification (JSON)

When invoked with `--json`, `mergen vram` outputs machine-readable JSON structured specifically for LLM agent reasoning:

```json
{
  "status": "ERROR",
  "vram_utilization": {
    "bg_bytes_used": 20480,
    "bg_bytes_total": 65536,
    "bg_percent": 31.25,
    "obj_units_used": 78,
    "obj_units_total": 1024,
    "obj_percent": 7.62
  },
  "fragmentation": {
    "buddy_internal_waste_units": 31,
    "waste_percent_of_allocated": 39.74,
    "high_waste_sprites": [
      {
        "name": "player",
        "requested_units": 33,
        "allocated_order": 6,
        "allocated_units": 64,
        "wasted_units": 31,
        "recommendation": "Reduce frame count by 1 tile or split into 32 + 1 to avoid Order 6 rounding."
      }
    ]
  },
  "conflicts": [
    {
      "severity": "FATAL",
      "type": "CBB_SBB_OVERLAP",
      "description": "Background 0 tile data in CBB 0 overflows into Background 1 Screen Base Block 2.",
      "cbb_index": 0,
      "cbb_byte_range": [0, 8192],
      "conflicting_sbb": 2,
      "sbb_byte_range": [4096, 6144],
      "remedy": "Move BG1 SBB to SBB 4 or higher, or reduce BG0 tile count below 128."
    },
    {
      "severity": "WARNING",
      "type": "BUDDY_MANUAL_HAZARD",
      "description": "Manual sprite 'hud_font' (tile_index 0) falls within Buddy root order partition.",
      "remedy": "Separate manual sprites to high tile indices (e.g. 960..1023) or leave tile_index null to let buddy manage it."
    }
  ],
  "ascii_memory_map": [
    "0x06000000 [CBB 0: BG0 Tiles (256 tiles, 8KB)      ] [SBB 0-3: OVERLAP WARN]",
    "0x06002000 [CBB 1: BG1 Tiles (192 tiles, 6KB)      ]",
    "0x0600C000 [SBB 24: BG0 Map (2KB)                  ]",
    "0x0600D000 [SBB 26-27: BG1 Map (4KB)               ]",
    "0x06010000 [OBJ Slot 0: Manual 'hud_font' (16 tiles)]",
    "0x06010200 [OBJ Slot 16-79: Buddy 'player' (Order 6, 33 used, 31 wasted)]"
  ]
}
```

### 5.2. ELF Section Sizer (`mergen elf`)
- **Inputs**: Path to the compiled game ELF binary (e.g., `zig-out/bin/mygame`).
- **Logic**: Inspects ELF section headers to compute byte usage against physical limits:
  - `.iwram`: $\le 32,768$ bytes (32 KB).
  - `.ewram`: $\le 262,144$ bytes (256 KB).
  - `.rom`: $\le 33,554,432$ bytes (32 MB).
- **Output**: Utilization percentage and status flags (`OK`, `WARN`, `OVERFLOW`).

### 5.3. Asset & Palette Verifier (`mergen asset`)
- **Inputs**: Path to source image (PNG).
- **Logic**:
  - Scans pixel data to determine true color count ($\le 16$ colors including transparent index for 4bpp, $\le 256$ for 8bpp).
  - Slices image into $8 \times 8$ tiles, performs hash-based deduplication, and calculates the net tile count.
- **Output**: Total colors found, color limit validation, raw tile count, and deduplicated tile count.

### 5.4. VBlank Cycle Budgeting (`mergen timing`)
- **Inputs**: Payload size in bytes to transfer during VBlank, transfer mechanism (`cpu_memcpy` or `dma3`).
- **Logic**: Uses hardware bus timing formulas (DMA word transfers ~2 cycles/word vs CPU unrolled copies) to evaluate if the transfer fits within the 83,784-cycle VBlank window.
- **Output**: Cycles consumed, percentage of VBlank window, and tearing risk verdict.

---

## 6. Deployment & Distribution Workflow

Because developers create their games in standalone repositories that depend on `zamgba` (via `build.zig.zon`), the tool and skill must bootstrap seamlessly.

### 6.1. Repository Layout
Both `mergen` and the `zamgba` skill reside in the primary `zamgba` repository:

```text
zamgba/
├── src/                      # Hal, Engine, Build utilities
├── tools/
│   ├── zurag/                # Existing asset pipeline converter
│   └── mergen/               # [New] GBA resource & binary analyzer
│       ├── main.zig
│       └── ...
├── skills/
│   └── zamgba/               # [New] AI Agent Skill
│       └── SKILL.md
└── build.zig                 # Exposes 'mergen' and 'setup-agent'
```

### 6.2. Bootstrapping with `setup-agent`
When downstream developers create their standalone game project, `zamgba` provides a build step to configure their local workspace:

```bash
# In downstream game repository:
zig build setup-agent
```

This step automatically copies or links `skills/zamgba/SKILL.md` from the cached `zamgba` dependency into:
- `.zed/skills/zamgba/SKILL.md` (for local Zed workspace activation)
- `.agents/skills/zamgba/SKILL.md` (for global/general agent compatibility)

### 6.3. Direct Artifact Invocation
Downstream agents can directly execute `mergen` via Zig's native package artifact mechanism without requiring global binary installations:

```bash
zig build mergen -- vram --mode 0 --bg0-tiles 256 --bg0-bpp 4
```

---

## 7. Calling & Interaction Workflow

### 7.1. Zed Editor Interaction
1. The developer opens their game project in Zed.
2. In the Zed Assistant panel, the developer submits a prompt:
   > *"Check if my current background layout and sprites exceed GBA hardware limits."*
3. Zed activates the `zamgba` skill based on prompt intent and the workspace skill definition.
4. The Agent scans the project's Zig code, identifies the configured video mode and tile data, and executes `zig build mergen -- vram ...` in the integrated terminal.
5. `mergen` returns the resource breakdown in JSON.
6. The Agent translates the technical JSON output into an actionable, modern-developer-friendly report with proposed fixes.

### 7.2. Gemini CLI Interaction
For terminal-based CLI agents:
1. The developer passes the skill as context or points the agent to `.agents/skills/zamgba/SKILL.md`.
2. The agent reads the SOP and uses its terminal execution capability to run `mergen`.
3. The agent summarizes the verification results and suggests code refactoring.
