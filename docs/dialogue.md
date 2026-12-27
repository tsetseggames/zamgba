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
| - Typewriter cadence  |              | - Allocates BG channel|
| - Codepoint progression              |   (.bg_id, .priority) |
| - Fast-forward & skip |              | - 1bpp->4bpp tile     |
| - Pagination          |              |   decompression       |
| - Pure UTF-8 slicing  |              | - VRAM CharBlock &    |
| - No drawing code     |              |   Screenblock updates |
+-----------------------+              +-----------------------+
         |                                       ^
         | getRevealedText()                     |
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
  - `isFinished() bool`: Returns `true` when the sequence is completed or dismissed.
  - `isJustFinished() bool`: Returns `true` only on the frame the dialogue completed or was dismissed.
  - `isIdle() bool`: Returns `true` when not active.

---

## 3. TextLayer (Mode 0) Specification

### 3.1 Hardware Registration & Prioritization

Because `TextLayer` is an engine-level background layer, it mirrors `TileMapLayer` conventions:

```zig
pub const TextLayerOptions = struct {
    bg_id: BgId = .bg0,
    priority: u2 = 0,
    charblock: u2 = 0,
    screenblock: u5 = 28,
    palette_bank: u4 = 0,
};
```

- **`bg_id`**: Configures the hardware background generator (`REG_BG0CNT` through `REG_BG3CNT`).
- **`priority`**: PPU priority bits (`0` = top/foreground, `3` = bottom/background).
- **1bpp-to-4bpp Dynamic Expansion**:
  - Fonts in ROM are stored as 1bpp masks.
  - When characters are rendered, `TextLayer` expands 1bpp rows into 4bpp nibbles and streams them into VRAM CharBlock tiles.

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
- **Question**: `gfx2d/font.zig` currently contains `drawText` and `drawGlyph` taking an arbitrary `context` with `drawPixel`. Should this be kept in `engine` or moved to `hal`?
- **Analysis**:
  - `engine` runs strictly in Mode 0 (`engine.initHardware()` sets Mode 0).
  - Mode 3/5 true-color bitmap drawing functions are hardware-level facilities.
  - *Proposed Direction*: Move `context`-based bitmap text rasterization into `hal.display` / `hal.font`, leaving `engine` clean and centered around Mode 0 `TextLayer`.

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
- [ ] **Mode 0 `TextLayer` (`src/engine/text_layer.zig`)**:
  - [ ] Hardware background allocation (`bg_id`, `priority`, `charblock`, `screenblock`).
  - [ ] 1bpp glyph to 4bpp CharBlock tile dynamic expansion.
  - [ ] Tile upload via VBlank DMA or direct buffer write.
- [ ] **HAL Font API Relocation**:
  - [ ] Relocate Mode 3 / Mode 5 `context`-based bitmap font drawing APIs (`drawGlyph`, `drawText`) from `engine/gfx2d/font.zig` to `zamgba.hal` (`src/hal/font.zig`), keeping `engine` strictly Mode 0.
- [ ] **Interactive Demo ROM (`demo/engine/dialogue_demo.zig`)**:
  - [ ] Mode 0 scene showcasing `DialogueBox` driving `TextLayer` alongside sprites and tilemaps.
