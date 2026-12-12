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
- **Inputs**: Display Mode (`0`–`5`), Background configurations (Charblock base 0–3, Screenblock base 0–31, tile counts, 4bpp/8bpp, map size: 32x32, 64x32, etc.), Sprite counts.
- **Logic**: Calculates physical address ranges `[start, end)` for all declared character and screen blocks.
- **Output**: JSON map indicating memory utilization percentages and **explicit overlap conflicts** (e.g., Background 0 tile data overrunning into Background 1 tilemap data).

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
