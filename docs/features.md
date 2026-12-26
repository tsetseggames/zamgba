# Zamgba SDK Features Plan & Architectural Roadmap

The Zamgba SDK provides high-level APIs for 2D games on the Game Boy Advance. Its primary goal is to hide hardware details and provide a smooth, modern developer experience.

---

## 1. Core Architecture Layers

- **Tier 1 (HAL):** `zamgba.hal` — Direct register abstractions (`REG_DISPCNT`, `REG_BLDCNT`, `REG_VCOUNT`), memory section pointers (VRAM, EWRAM, IWRAM, IORAM, OAM, PALRAM), bare-metal boot sequence (`_start`, `_boot`), ROM header generation, and interrupt service routines.
- **Tier 2 (ENGINE):** `zamgba.engine` — High-level game programming abstractions (`Sprite`, `AnimatedSprite`, `TileMapLayer`, `Camera2D`, `CollisionMap`, `Fixed24_8`, automated memory allocators, input managers).
- **Tier 3 (TOOLING):** Companion native host tools (`zurag` asset compiler, `useg` font & localization compiler, `mergen` resource & binary auditor) and agent integration skills (`skills/zamgba/SKILL.md`).

---

## 2. Completed Milestones (v0.1.0 – v0.3.2)

### Version 0.1.0: Core HAL & Kinematics
- [x] Responsive gamepad input polling (`hal.input.isPressed`)
- [x] Single-color / procedural rectangular sprites and raw OAM staging
- [x] AABB bounding box collision detection & kinematics (`pong.gba`)
- [x] Mode 3 true-color Bresenham line rendering (`mode3_lines.gba`)
- [x] Bare-metal ARM boot sequence (`callconv(.naked) _start`) and custom linker script (`gba.ld`)

### Version 0.2.0: Mode 0 & Streaming Animation
- [x] Mode 0 4bpp/8bpp tiled background and sprite mapping
- [x] PNG sprite and palette extraction CLI (`zurag`)
- [x] Dynamic Buddy VRAM tile allocator (`VramAllocator`) and VBlank DMA queue (`DmaQueue`)
- [x] Real-time animated sprite streaming (`AnimatedSprite` in `.streaming` mode)

### Version 0.3.0: TileMap, Camera, LDtk & Continuous Physics
- [x] Mode 0 background TileMap engine (`ScreenEntry`, `TileSet`, `MapLayerData`, `TileMapLayer`)
- [x] Multi-layer parallax background scrolling (`applyToTileMapWithParallax`, `parallax_scroll.gba`)
- [x] 2D camera viewport tracking (`Camera2D`, smooth lerp, drag margins, screen shake, frustum culling)
- [x] Continuous sub-pixel physics (`Fixed24_8`) and collision sliding (`moveAndCollide`, `tilemap_collision.gba`)
- [x] LDtk level editor import pipeline in `zurag` (`.ldtk` parser, tile deduplication, IntGrid bitmasks)
- [x] True-color bitmap modes (Mode 3, 4, 5) and page flipping
- [x] Explicit palette and static tile preloading APIs (`loadPalette`, `preloadStaticTiles`)
- [x] mGBA debug register console logging and bare-metal panic handler

### Version 0.3.1: Toolchain Modernization
- [x] Upgraded compiler toolchain to Zig 0.17.0
- [x] IRQ vector 4-byte alignment fix preventing ARM-mode instruction rotation crash

### Version 0.3.2: Automated VRAM Management & Level Transitions
- [x] Automated Background VRAM layout manager (`BgVramManager`) with automatic CBB/SBB packing and tileset deduplication
- [x] Zero-magic `TileMapLayer.init` API abstracting hardware memory layout and preventing allocation conflicts
- [x] Display forced blanking (`setForcedBlank` / `DCNT_FB`) and safe VRAM wiping preventing screen tearing during transitions
- [x] Interactive multi-level transition demo ROM (`level_reload.gba`)

---

## 3. Version 0.4.0: UI, HUD, Typography, Scene Lifecycle, & AI Agent Tooling

The goal of v0.4.0 is to give developers all necessary tools to produce a complete, polished mini-game featuring an intro title sequence, dialogue scenes, in-game UI/HUD, and multi-scene gameplay with automated hardware verification.

### 3.1 Screen-Space UI & HUD Subsystem
- [x] **API**: `engine.drawUi(ui: UiSprite) void` (constructed via `engine.uiSprite(&sprite)`)
- **Behavior**:
  - Directly maps sprite coordinates to screen space ($[0, 239] \times [0, 159]$), completely bypassing `Camera2D` viewport translation and frustum culling.
  - Allows rendering health hearts, status bars, ammo counters, dialogue portraits, and cursor pointers while the game world camera scrolls freely.
- **Demo**: `demo/engine/hud_sprite.zig`.

### 3.2 2-Bit Hardware Rendering Priority
- [x] **Hardware Mapping**: GBA PPU 2-bit priority (`priority: u2`, $0 = \text{top/foreground}$, $3 = \text{bottom/background}$).
- **Sprites**: Configured via `priority: u2` in `SpriteOptions` and encoded into OAM Attribute 2 bits 10–11 (`OBJ_PRIORITY`).
- **TileMaps**: Configured in `TileMapLayer` options and written to `REG_BGxCNT` bits 0–1 (`BG_PRIORITY`).
- **Depth Layering Hierarchy**:
  - Priority 0: Screen-Space UI & HUD, Floating dialogue boxes.
  - Priority 1: Foreground props, archways, and high foliage.
  - Priority 2: Player character, enemies, and dynamic actors.
  - Priority 3: Dungeon floor, background landscape, and skybox.
- **Demo**: `demo/engine/hud_tilemap.zig`.

### 3.3 Bitmap Font, Typography & Localization Pipeline
- [x] **Core Font Formats & Specifications (`docs/bitmap_font.md`)**:
  - Source formats: X11 BDF (plain-text, zero external C library dependencies) and 1-bit grid Atlas PNG sheets.
  - Runtime format: Compact 1-bit-per-pixel (`1bpp`) row-aligned binary format (`.zbf`) and static `.zig` data tables (`codegen.zig`), saving 75% ROM storage compared to 4bpp sprite storage.
  - Sizing standards for GBA screen (240×160): Latin/English 8×8 (hardware tile-aligned) and 5×7/6×8 (compact HUD); CJK 10×10 (compact) and 12×12 (recommended handheld golden ratio).
  - Bundled open-source fonts: Ark Pixel Font (CJK 10px/12px) and Retro Pixel Font (Latin 8px), both licensed under OFL-1.1.
- **Rendering Modes**:
  - [x] **Bitmap Modes (Mode 3 / Mode 5)**: Direct 1bpp ROM mask streaming using bitwise shifts with zero auxiliary RAM allocations.
  - [ ] **Tile Modes (Mode 0 Background Text Layer)**: Dynamic 1bpp-to-4bpp tile expansion on VRAM CharBlock upload, keeping ROM 1bpp while satisfying hardware tile requirements.
- [x] **Centralized Text & Localization Subsystem (`docs/text_and_localization.md`)**:
  - Source format: Non-programmer friendly multilingual CSV tables in `assets/texts/*.csv` (e.g., `key,en,zh`).
  - Deterministic Unicode Scanner (`useg text-scan`): Decodes UTF-8 with `std.unicode.Utf8View`, collects all unique codepoints, merges with base ASCII (32–126), and automatically filters font subsets for minimal ROM footprint.
  - Type-Safe Code Generation: Generates `src/gen/texts.zig` with strongly-typed `Language` and `TextKey` enums, providing compile-time key validation and $O(1)$ zero-RAM localized string lookup.
- **Dialogue Text Box Engine**:
  - [ ] Typewriter text stream effect with configurable character reveal cadence.
  - [ ] Text formatting controls: line breaks, automatic word wrapping, pagination, and color bank switching.
  - [ ] Flashing "Press A / START" indicator and dialogue dismissal callback.
- **Demo**: `demo/engine/font_demo.zig`.

### 3.4 Tear-Free Scene Transitions & Hardware Fading
- **Scene Teardown & Reset (`engine.resetScene()`)**:
  - Clears all allocated OBJ VRAM blocks and resets the Buddy `VramAllocator`.
  - Flushes and clears any pending transfers in `dma_queue`.
  - Sets all 128 shadow OAM entries to hidden (`OAM_ATTR0_HIDE`) and copies them to hardware OAM.
  - Zeroes sprite palettes and resets the palette allocation table.
  - Restores safe baseline state before activating a new scene, preventing stale sprite ghosts or memory leaks.
- **Hardware Brightness Fade**:
  - Controls GBA hardware blend registers `REG_BLDCNT` and `REG_BLDY`.
  - Provides fade-to-black and fade-to-white transitions over configurable frame durations.
  - Enables smooth intro cutscene transitions and game-over sequences without software palette recalculations.

### 3.5 Gamepad Input Edge Detection
- [x] **Extensions in `engine.input`**:
  - `isJustPressed(key: Key) bool`: Returns `true` only on the frame the button transitions from unpressed to pressed.
  - `isJustReleased(key: Key) bool`: Returns `true` on the frame the button is released.
- **Impact**: Eliminates menu option bouncing, prevents accidental dialogue skips, and enables single-frame attack or jump triggers.

### 3.6 Automated Resource Allocators
- [x] **`PaletteAllocator`**:
  - Dynamic leasing of 4-bpp palette banks (0–15) for sprites and backgrounds with automatic reference counting.
  - Transparent deduplication for identical palettes across multiple assets and strict 8-bpp bank reservation (Banks 0..N).
  - Explicit escape hatch via `overrideBank()` with compile-time assertions and runtime errors.
- **Automated Static Sprite Allocation**:
  - [x] Extends `VramAllocator` (Buddy) to manage `.static` sprite resident tiles alongside `.streaming` dynamic slots without manual tile offset bookkeeping in v0.4.0.
  - [x] Supports explicit `tile_index` override as an escape hatch for tile sharing and zero-cost binding.
  - [x] Automatic lifecycle reclamation (`deinit` frees allocated buddy blocks on sprite despawn).

### 3.7 AI Agent Tooling (`mergen` CLI & Zamgba Skill)
- **Built-in Resource & Binary Auditor (`tools/mergen/`)**:
  - `mergen vram`: Mathematical interval intersection & boundary checks on Charblocks and Screenblocks, detecting overlap conflicts between backgrounds and sprites.
  - `mergen elf`: Inspects ELF section headers to verify byte footprint against GBA physical limits (`.iwram` $\le 32\text{ KB}$, `.ewram` $\le 256\text{ KB}$, `.rom` $\le 32\text{ MB}$).
  - `mergen asset`: Scans source PNGs for palette size violations (>16 colors for 4bpp, >256 for 8bpp) and performs 8x8 tile deduplication analysis.
  - `mergen timing`: Computes DMA cycle consumption for VBlank transfers and audits against the strict 83,784-cycle limit.
- **Standardized Agent Skill (`skills/zamgba/SKILL.md`)**:
  - Integrates with Zed Agent and Gemini CLI.
  - Provides modern-to-GBA concept translations, resource budgeting guidelines, and an automated audit SOP.
  - Direct execution via `zig build mergen -- ...` and bootstrapping via `zig build setup-agent`.

### 3.8 Target Demo ROMs & Prototype Deprecation
- [ ] `demo/hal/mode4_pageflip.zig`: 256-color Mode 4 title screen with hardware page flipping.
- [x] `demo/engine/hud_tilemap.zig`: Fixed HUD bar overlaying parallax scrolling world.
- [x] `demo/engine/hud_sprite.zig`: Screen-space animated Sprite UI.
- [x] `demo/engine/font_demo.zig`: Bilingual typography (Ark Pixel 12px), automatic line wrapping, and dynamic localization switching.
- [ ] `demo/game/tsetseg_quest.zig`: Flagship playable prologue mini-game uniting title screen, hardware fade, dialogue box, HUD, camera, kinematics, and collision.
- [x] Formally retired deprecated prototypes: `demo/engine/flappy_tsetseg.zig` and `demo/engine/flappy_tsetseg_streaming.zig`.

---

## 4. Balanced Post-0.5.0 Long-Term Roadmap

### 4.1 Version 0.5.0: Actor Management, Animation State Machine, & Cartridge Save
- **Unified Engine Lifecycle & Automated Frame Pipeline (`engine.run`)**:
  - Deterministic 5-stage frame pipeline: Pre-Tick (auto input polling & edge detection) -> User Tick (gameplay logic) -> Post-Tick (camera lerp & tilemap sync) -> VBlank IntrWait -> VBlank DMA & OAM commit.
  - "Default to convenience, escape to control": Explicit escape hatches for modal input consumption (`consume()`), instant camera teleportation (`teleportTo()`), parallax ratio layers, and combat hitstop (`setGlobalTimeScale()`).
  - Architectural reference: `docs/lifecycle_architecture.md`.
- **Unified VRAM Architecture & Offline Planning Tooling**:
  - Retain single zero-heap Buddy allocator runtime for both `.streaming` and `.static` modes (`tile_index = null`).
  - Support manual `tile_index` escape hatch for zero-overhead, tight packing in resource-critical games.
  - Offline VRAM boundary auditing, internal fragmentation warnings, and layout planning via `mergen vram` and the Zamgba Agent Skill.
  - Architectural reference: `docs/vram_allocator.md`.
- **Actor & Entity Lifecycle Pool (`ActorPool`)**:
  - Fixed-capacity contiguous entity storage with fast zero-allocation iteration.
  - Spatial partitioning and active window activation (culling inactive distant entities).
- **Hierarchical Animation State Machine**:
  - Declarative state transitions (`Idle` $\rightarrow$ `Run` $\rightarrow$ `Jump` $\rightarrow$ `Fall` $\rightarrow$ `Attack` $\rightarrow$ `Hurt`).
  - Automatic frame tagging, looped vs. one-shot playback, and animation event callbacks.
- **Cartridge Save Data Persistence**:
  - High-level serialization API (`saveGame`, `loadGame`).
  - Hardware support for SRAM, Flash 64K/128K, and EEPROM.
  - Header autodetection, wear leveling, and CRC32 payload checksum verification.

### 4.2 Version 0.6.0: Chiptune Audio (PSG) & Dynamic Terrain Physics
- **Programmable Sound Generator (PSG) Synthesizer**:
  - Direct register drivers for Channels 1 & 2 (Square wave with sweep and envelope), Channel 3 (Waveform table), and Channel 4 (White noise).
  - `duu` asset compiler: Convert MIDI / JSON score representations to compact bytecode.
  - SFX priority playback manager interrupting music channels for high-priority sound effects.
- **Dynamic Runtime TileMap Mutation**:
  - Breakable blocks, disappearing bridges, opening locked doors, and animated liquid tiles.
  - Real-time updates to both VRAM `ScreenEntry` and underlying `CollisionMap` bitmasks.
- **Advanced Platformer Physics & Kinematics**:
  - 45-degree and 26.5-degree slope sliding and walking logic.
  - One-way pass-through platforms (jump from below, drop down with Down+A).
  - Trigger zones (water buoyancy, wind draft, ladders, hazard spikes).

### 4.3 Version 0.7.0: Direct Audio (PCM) & Hardware Windowing
- **Direct Sound PCM Streaming & Mixer**:
  - Dual-channel 8-bit mono/stereo audio playback via Timer-driven DMA1/DMA2 transfers.
  - Fast fixed-point software mixer for sound effect blending over BGM.
  - WAV to GBA audio conversion in `duu`.
- **Hardware Windowing (`WIN0`, `WIN1`, `WINOBJ`)**:
  - Hardware clipping rectangles and sprite windowing (`REG_WIN0H`, `REG_WIN0V`, `REG_WININ`, `REG_WINOUT`).
  - Circular flashlight/torch effects in dark dungeons, fog-of-war, and iris wipe transitions without CPU cycle penalties.
- **Alpha Color Blending**:
  - Hardware alpha blending (`REG_BLDCNT`, `REG_BLDALPHA`) for translucent water, ghosts, and energy shields.

### 4.4 Version 0.8.0: Affine Transformations & Rotational Backgrounds
- **Hardware Affine Engine**:
  - 32-slot OAM affine parameter allocator ($P_A, P_B, P_C, P_D$).
  - Dynamic sprite rotation, scaling, and shear with expanded bounding box math.
  - Mode 1 / 2 affine background layer rotation and scaling (`REG_BG2X`, `REG_BG2Y`, `REG_BG2PA`, etc.).
  - 16.16 fixed-point trigonometric sine/cosine lookup tables.

### 4.5 Version 1.0.0: Commercial-Grade Action-RPG (*Tsetseg's Quest*)
- **Complete Feature Showcase Game**:
  - Multi-room dungeon exploration, NPC dialogue, inventory management.
  - Multi-phase boss battles utilizing affine scaling, screen shake, and windowing effects.
  - Integrated PSG/PCM audio soundtrack and sound effects.
  - Robust cartridge save states and speedrun timers.

### 4.6 Version 2.0.0 & Future Milestones
- **Mode 7 Perspective Ground Engine**:
  - Raster scanline manipulation (`HBlank` interrupt updates to affine scroll/scaling) for pseudo-3D perspective planes.
- **Raycasting Engine**:
  - Wolfenstein-style raycasting in Mode 4 bitmap mode.
- **Post-1.0.0 Audio Enhancement**:
  - Real-time Tracker module (`.xm`) music playback engine with multi-channel dynamic software mixing.
