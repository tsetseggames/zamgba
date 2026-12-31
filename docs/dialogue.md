# Dialogue System & Mode 0 Text Layer Architecture

This document specifies the design of the **Dialogue System** and **Mode 0 Text Layer** in Zamgba v0.4.0+, detailing the separation between pure state management and hardware-backed text rendering.

---

## 1. Architectural Philosophy & Layer Separation

GBA hardware operates primarily in **Mode 0** (tiled backgrounds and hardware sprites). True-color bitmap modes (Mode 3 / Mode 5) do not support hardware sprites or hardware background scrolling. Consequently, the dialogue and typography pipeline is divided into two distinct components:

```
+-------------------------------------------------------------+
|                        Game Scene                           |
|  - Spawns and manages DialogueBox instances                 |
|  - Manages dialogue frames/portraits (AnimatedSprite/TileMap)|
+-------------------------------------------------------------+
                             |
         +-------------------+-------------------+
         |                                       |
         v                                       v
+-----------------------+              +-----------------------+
|      DialogueBox      |              |       TextLayer       |
|  (Pure State Machine) |              | (Mode 0 Tile Pipeline)|
|-----------------------|              |-----------------------|
| - Typewriter cadence  |              | - Static Screenblock  |
| - Codepoint progression              |   window layout       |
| - Fast-forward & skip |              | - Dynamic Tile Soft-  |
| - Pagination          |              |   Rasterization (4bpp)|
| - Event status stream |              | - Cross-tile Blitting |
| - No drawing code     |              | - Reactive consumer   |
+-----------------------+              +-----------------------+
         |                                       ^
         | DialogueUpdateStatus (new_char, etc.) |
         +---------------------------------------+
```

1. **`DialogueBox` (Pure Logic & State Machine)**:
   - Zero drawing assumptions and zero direct VRAM / register dependencies.
   - Manages text typing cadence, fast-forwarding, pagination, edge input detection, and dismiss requests.
   - Outputs revealed UTF-8 slices (`getRevealedText() []const u8`).
   - Completely testable on host machines without hardware mocks.

2. **`TextLayer` (Hardware Tile Rendering Layer)**:
   - Binds to a Mode 0 hardware background channel (`bg_id: BgId`, e.g., `.bg0`) and depth priority (`priority: u2`, e.g., `0`).
   - Receives text slices from `DialogueBox` (or static strings) and maps them into VRAM screen entries and CharBlock 4bpp tiles.
   - Responsible for hardware layout, tile caching, and VRAM upload.

3. **Decoupled Visual Framing**:
   - Dialogue boxes do not internally draw backgrounds, borders, or portraits.
   - Visual frames are assembled using `StaticSprite` / `AnimatedSprite` (e.g. character portraits, floating dialogue bubble corners) or a dedicated HUD `TileMapLayer`.

---

## 2. DialogueBox Specification

### 2.1 State Transitions

```mermaid
stateDiagram-v2
    [*] --> idle
    idle --> typing : start() / startSingle()
    
    typing --> typing : frame advance (timer < delay)
    typing --> typing : reveal next codepoint (timer >= delay)
    typing --> waiting_prompt : confirm_key pressed (fast-forward)
    typing --> waiting_prompt : all page codepoints revealed
    typing --> finished : dismiss_key pressed / dismiss()
    
    waiting_prompt --> typing : confirm_key pressed (more pages)
    waiting_prompt --> finished : confirm_key pressed (last page)
    waiting_prompt --> finished : dismiss_key pressed / dismiss()
    
    finished --> idle : start() / startSingle()
    finished --> finished : update() (isJustFinished() false next frame)
```

- **`idle`**: Inactive, waiting for a dialogue sequence to start.
- **`typing`**: Incrementally revealing codepoints according to `char_delay_frames`. Pressing `confirm_key` instantly completes the current page.
- **`waiting_prompt`**: Entire page visible, waiting for user input to advance or close.
- **`finished`**: Reached end of dialogue or dismissed. `isJustFinished()` returns `true` on the exact frame the finish occurred.

### 2.2 Data Structures & Configuration

```zig
pub const DialogueState = enum {
    idle,
    typing,
    waiting_prompt,
    finished,
};

/// Feedback returned from each `update()` tick.
/// Designed for incremental Mode 0 tile streaming, audio SFX triggers, and event polling.
pub const DialogueUpdateStatus = struct {
    /// Newly revealed UTF-8 slice on this exact frame (empty if no new codepoint revealed).
    new_char: []const u8 = "",
    /// Whether the current page has just reached its end on this frame.
    page_completed: bool = false,
    /// Whether the dialogue sequence was finished or dismissed on this frame.
    dialogue_finished: bool = false,
};

pub const DialogueBoxConfig = struct {
    /// Frames to wait between revealing successive UTF-8 codepoints.
    char_delay_frames: u8 = 2,
    /// Key used to fast-forward current page or advance to next page.
    confirm_key: ?Key = .A,
    /// Key used to immediately abort and close dialogue.
    dismiss_key: ?Key = .B,
};
```

### 2.3 API Reference

- `init(config: DialogueBoxConfig) DialogueBox`: Creates an instance in `idle` state.
- `start(self: *DialogueBox, pages: []const []const u8) void`: Starts a multi-page dialogue sequence.
- `startSingle(self: *DialogueBox, text: []const u8) void`: Convenience helper for a single text page.
- `update(self: *DialogueBox, input: ?*const InputState) DialogueUpdateStatus`: Advances the state machine by one frame, processing button edge triggers and returning incremental frame event details (`new_char`, `page_completed`, `dialogue_finished`).
- `getRevealedText(self: *const DialogueBox) []const u8`: Returns the full UTF-8 slice of the current page revealed so far. **Intended primarily for debugging, test verification, and full redraws**, as opposed to incremental Mode 0 streaming.
- `dismiss(self: *DialogueBox) void`: Immediately transitions to `finished`.
- State query helpers:
  - `isOpen() bool`: Returns `true` if state is `typing` or `waiting_prompt`.
  - `isTyping() bool`: Returns `true` while text is actively revealing.
  - `isWaitingPrompt() bool`: Returns `true` when a page is fully revealed and awaiting confirmation.
  - `isLastPage() bool`: Returns `true` if currently displaying the final page of the sequence.
  - `isFinished() bool`: Returns `true` when the sequence is completed or dismissed.
  - `isJustFinished() bool`: Returns `true` only on the frame the dialogue completed or was dismissed.
  - `isIdle() bool`: Returns `true` when not active.

---

## 3. TextLayer (Mode 0) Specification

### 3.1 Architecture: Reactive Streaming & Dynamic Tile Soft-Rasterization

Zamgba exclusively standardizes on a **single unified text output paradigm**:
1. **Event-Driven Reactive API**: Text rendering is strictly reactive. `TextLayer` consumes the incremental `DialogueUpdateStatus` stream emitted by `DialogueBox.update()`. Characters are always output via typewriter progression.
2. **Dynamic Tile Soft-Rasterization**: Rather than mapping static pre-baked 8x8 character tiles into Screenblocks, `TextLayer` treats a designated rectangular region of Mode 0 tiles as a **sub-pixel software canvas**:
   - The Screenblock window ($W \times H$ tiles, e.g. $28 \times 4 = 112$ tiles) is populated once at initialization with sequential tile indices (`base_tile + 0`, `base_tile + 1`, ...) and `palette_bank`. The Screenblock remains static during typing.
   - Text rasterization occurs directly into the backing 4bpp Charblock tiles by computing the pixel offset `(pen_x, pen_y)`.
   - **Cross-Tile Boundary Blitting**: Because West/Latin fonts are proportional (e.g. `'i'` is 3px wide, `'W'` is 7px wide) and CJK fonts are larger than single hardware tiles (e.g. 12x12 or 16x16 px), glyphs frequently cross 8x8 tile boundaries. The soft-rasterizer uses bitwise shifts and bitwise OR masks to write glyph bits into adjacent tiles seamlessly.
   - **Zero-Bake Palette Rule & Color Constants**:
     - `TextLayer.BG_COLOR_INDEX: u4 = 0`: The background color index within the chosen 4bpp palette bank. `clearWindow()` fills tile words with `BG_COLOR_INDEX`, representing transparent background on GBA tiled background layers.
     - `TextLayer.FG_COLOR_INDEX: u4 = 1`: The text glyph foreground color index within the chosen 4bpp palette bank. The soft-rasterizer (`drawSubTilePixel`) renders font glyph pixels strictly as `FG_COLOR_INDEX`.
     - **Decoupled Palette Ownership**: `TextLayer` intentionally avoids mutating hardware PALRAM directly. Colors are determined entirely by the active `palette_bank` (0..15) configured via `TextLayerOptions` or `text_layer.setPaletteBank(bank)`. Background colors remain centrally managed by the engine or tilemap to prevent unexpected cross-layer palette corruption.
   - **Automatic Alignment**: Both proportional Western fonts and CJK monospace fonts use the identical rasterizer. For CJK fonts, constant `advance_x` (e.g. 12px) guarantees crisp, automatic grid alignment without special-casing.

### 3.2 Hardware Registration & Options

```zig
pub const TextWindow = struct {
    x_tiles: u5 = 2,
    y_tiles: u5 = 15,
    width_tiles: u5 = 26,
    height_tiles: u5 = 4,
};

pub const TextLayerOptions = struct {
    bg_id: ?BgId = null,
    priority: ?u2 = null,
    palette_bank: u4 = 0,
    base_tile: u10 = 0,
    line_spacing: u8 = 2,
    window: TextWindow = .{},
    manual_placement: ?struct {
        charblock: u2,
        screenblock: u5,
    } = null,
    /// Optional mock buffers for unit tests on host machines.
    mock_screen_buffer: ?[]u16 = null,
    mock_char_buffer: ?[]u32 = null,
};
```

- **Unified VRAM Allocation**: Consistent with `TileMapLayer`, initializing `TextLayer` accepts an optional `*BgVramManager` (`TextLayer.init(manager: ?*BgVramManager, options: TextLayerOptions)`).
  - When `manager != null`, it automatically allocates an available hardware background channel (`BgId`), Charblock (`0..3`), and Screenblock (`0..31`), avoiding overlap with other layers.
  - Specifying `manual_placement` overrides automatic allocation while validating that the requested Charblock and Screenblock do not collide with existing allocations.
- **`bg_id`**: Configures the hardware background generator (`REG_BG0CNT` through `REG_BG3CNT`). When `null`, automatically allocated by `BgVramManager`.
- **`priority`**: PPU priority bits (`0` = top/foreground, `3` = bottom/background). Defaults to the layer ID order when `null`.
- **`window`**: Defines the rectangular tile region on the screen for text display.
- **`base_tile`**: The starting tile offset inside the Charblock reserved for the dynamic tile buffer.

### 3.3 Reactive API

- `consumeStatus(self: *TextLayer, status: DialogueUpdateStatus, comptime Font: type) void`:
  Processes an incremental update from `DialogueBox`:
  - If `status.dialogue_finished` or page is cleared: resets pen `(0, 0)` and clears the Charblock tile buffer to zero.
  - If `status.new_char.len > 0`: decodes the UTF-8 codepoint, looks up the glyph from `Font`, soft-rasterizes it into the dynamic tile buffer at `(pen_x, pen_y)`, and advances `pen_x += glyph.advance_x`. If `pen_x + glyph.advance_x > max_width_pixels`, wraps to next line `(0, pen_y + line_height + line_spacing)`.
- `stepDialogue(self: *TextLayer, dialogue: *DialogueBox, input: ?*const InputState, comptime Font: type) DialogueUpdateStatus`:
  Convenience helper ticking the dialogue box and consuming its returned status in a single call.

### 3.4 Dialogue Bounds Validation (Compile-time & Runtime)

To prevent visual truncation and text spilling outside the designated dialogue box area on hardware, `TextLayer` provides a two-tier validation system for page bounds:

```zig
pub const PageFitStatus = enum {
    ok,
    line_width_overflow,
    page_height_overflow,
};

pub const PageValidationResult = struct {
    status: PageFitStatus = .ok,
    overflow_page: usize = 0,
    overflow_line: usize = 0,
    actual_pixels: u32 = 0,
    limit_pixels: u32 = 0,
};
```

1. **`validatePages(pages, comptime Font, window, line_spacing) PageValidationResult`**:
   - Iterates through all pages, calculating line widths and total vertical height based on glyph metrics, explicit newlines (`\n`), and line spacing.
   - Usable at both compile-time (`comptime`) and runtime (e.g., dynamic dialogue validation or tool authoring).
   - Detects two failure modes:
     - `line_width_overflow`: A line exceeds `window.pixelWidth()`.
     - `page_height_overflow`: Total vertical line count exceeds `window.pixelHeight()`.

2. **`assertPagesFit(pages, comptime Font, window, line_spacing) void`**:
   - Zero-overhead compile-time assertion intended for hardcoded dialogue arrays (`PAGES`).
   - Invokes `@compileError` with descriptive page number, line number, pixel measurements, and limit if an overflow occurs, stopping ROM generation before deployment.

```zig
comptime {
    engine.TextLayer.assertPagesFit(&PAGES, Font, TEXT_WINDOW, LINE_SPACING);
}
```

---

## 4. Open Questions & Future Decisions

The following items are identified for resolution during implementation and post-0.4.0 evolution:

### 1. Mode 0 Text Rendering API Design
- **Question**: How should client code upload and bind text into the `TextLayer`?
- **Options**:
  - *Option A (Direct Buffer)*: `text_layer.writeText(x, y, text, comptime Font)` expands tiles directly into VRAM on each update.
  - *Option B (Tile Cache / Deduplication)*: An internal dynamic tilemap allocator caches distinct rendered glyphs, re-using repeated characters (like space, common letters) to conserve VRAM CharBlock slots.
  - *Current Direction*: For v0.4.0, a simple direct CharBlock slot mapping or fixed text buffer is preferred for deterministic cycle counts and simplicity.

### 2. Relocation of Bitmap Mode 3 / Mode 5 Font APIs
- **Decision**: Bitmap font APIs (`drawGlyph`, `drawText`) remain in `src/engine/gfx2d/font.zig` alongside `gfx2d/line.zig` as generic context-based 2D rasterization algorithms.
- **Rationale**:
  - `zamgba.hal` focuses on hardware register abstractions and bare-metal interfaces, where high-level geometry constructs like `Point2` and font layout models do not belong.
  - Context-based drawing APIs in `gfx2d/font.zig` are explicitly documented as operating on arbitrary software drawing contexts (such as Mode 3/5 bitmap buffers), while Mode 0 tiled rendering is cleanly provided by `TextLayer`.

### 3. Word Wrap & Character Wrap Rules
- **Question**: How should automatic text wrapping behave for mixed Western (Latin) and CJK text?
- **Analysis**:
  - Latin words should ideally break on whitespace rather than splitting words in half.
  - CJK characters can break at any character boundary (ideally respecting punctuation rules like no opening punctuation at end of line).
  - *Proposed Direction*: v0.4.0 implements strict bounding width character wrap. Advanced hyphenation / punctuation rules are deferred to v0.5.0+.

### 4. Page Break & Pagination Calculation
- **Question**: Should pagination be pre-computed at compile-time/authoring time, or calculated dynamically by the engine?
- **Analysis**:
  - Dynamic page breaking requires font metrics evaluation across the entire text string at runtime.
  - Pre-sliced string pages (`[]const []const u8`) require zero runtime memory allocation and zero CPU overhead on GBA.
  - *Current Direction*: `DialogueBox` accepts pre-sliced pages (`[]const []const u8`). Host tools (`useg`) or convenience authoring formatters can automate page splitting offline.

---

## 5. Implementation Roadmap & Status

- [x] **`DialogueBox` Pure Model (`src/engine/dialogue.zig`)**:
  - [x] State transitions (`idle`, `typing`, `waiting_prompt`, `finished`).
  - [x] Non-blocking input polling with edge detection (`confirm_key`, `dismiss_key`).
  - [x] Typewriter cadence (`char_delay_frames`) and fast-forwarding.
  - [x] Multi-page pagination (`start()`) and single-page convenience (`startSingle()`).
  - [x] Incremental frame streaming via `DialogueUpdateStatus` (`new_char`, `page_completed`, `dialogue_finished`).
  - [x] Full unit test coverage (`test/unittest.zig` / `[DLG001]`–`[DLG007]`).
- [x] **Mode 0 `TextLayer` (`src/engine/text_layer.zig`)**:
  - [x] Hardware background allocation (`bg_id`, `priority`, `charblock`, `screenblock`) with automated `BgVramManager` integration and `manual_placement` override.
  - [x] 1bpp glyph to 4bpp CharBlock tile dynamic expansion.
  - [x] Tile upload via VBlank DMA or direct buffer write.
  - [x] Two-tier compile-time and runtime text bounds validation (`assertPagesFit`, `validatePages`).
- [x] **Font API Placement Decision**:
  - [x] Retained context-based bitmap font APIs (`drawGlyph`, `drawText`) in `engine/gfx2d/font.zig` alongside line rasterization algorithms (`gfx2d/line.zig`), while Mode 0 `TextLayer` provides the dedicated tile-based typography engine.
- [x] **Interactive Demo ROM (`demo/engine/dialogue_demo.zig`)**:
  - [x] Mode 0 scene showcasing `DialogueBox` driving `TextLayer` with typewriter reveal, pagination, and fast-forwarding alongside sprites and tilemaps.
