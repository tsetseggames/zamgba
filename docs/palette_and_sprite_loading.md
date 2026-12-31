# Palette and Sprite Tile Loading Architecture

This document specifies the design of palette and sprite tile loading APIs in `zamgba-engine`, detailing both the **explicit index loading APIs** (delivered in **v0.3.0**) and the **automated resource allocators** (planned for **v0.4.0**).

---

## 1. Motivation & Problem Statement

In the Game Boy Advance architecture, Object Palette RAM (`OBJ_PALRAM` at `0x05000200`) and Object Video RAM (`OBJ_VRAM` at `0x06010000`) are globally shared hardware memory regions. 

Prior to v0.3.0, demo ROMs were forced to manipulate memory directly via low-level pointer arithmetic:
```zig
// Low-level raw pointer access previously required in demo code
const obj_pal = hal.MemorySections.OBJ_PALRAM;
for (sheet.palette, 0..) |col, i| {
    obj_pal[i] = col;
}

const obj_vram = hal.MemorySections.OBJ_VRAM;
const raw_tile_words: [*]const u16 = @ptrCast(@alignCast(sheet.raw_tiles.ptr));
for (0..total_words) |i| {
    obj_vram[i] = raw_tile_words[i];
}
```

This presents two major issues:
1. **Breach of Engine Abstraction**: High-level game code (`demo/engine/`) should not require raw pointer casts, word-offset math, or direct hardware memory section imports.
2. **Resource Collision in Multi-Sprite Games**: When multiple sprites coexist, copying blindly to `OBJ_PALRAM` or `OBJ_VRAM` at offset 0 causes subsequent sprites to overwrite previous ones.

---

## 2. GBA Hardware Constraints & Memory Layout

### 2.1 Object Palette RAM (`OBJ_PALRAM`)
- Total capacity: **512 bytes** (256 entries of 16-bit BGR555 colors).
- **4-bpp Mode**: Divided into **16 banks** (Bank 0 to 15), each containing 16 colors (color 0 is always transparent). Sprites select their palette via OAM Attr2 `palette_bank: u4`.
- **8-bpp Mode**: Uses the entire 256-color palette globally. OAM Attr2 `palette_bank` is ignored by hardware.

### 2.2 Object Video RAM (`OBJ_VRAM`)
- Total capacity: **32 KB** (located at `0x06010000` to `0x06017FFF`).
- In 4-bpp mode, contains up to **1024 tiles** (32 bytes per 8x8 tile).
- In 8-bpp mode, contains up to **512 tiles** (64 bytes per 8x8 tile).
- Sprites reference their visual graphic using a 10-bit base `tile_index` in OAM Attr2.

---

## 3. Two-Stage Evolution Roadmap

| Phase | Milestone | Scope & Philosophy |
| :--- | :---: | :--- |
| **Stage 1: Explicit Index APIs** | `v0.3.0` | Provides zero-cost, type-safe functions with explicit slot/bank parameters (`bank: u4`, `tile_index: u16`). Eliminates raw pointer arithmetic while keeping hardware control explicit. |
| **Stage 2: Automated Resource Allocators** | `v0.4.0` | Extends `VramAllocator` to manage static sprite allocations, and introduces `PaletteAllocator` to dynamically lease 4-bpp banks without manual slot tracking. |

---

## 4. Stage 1 (v0.3.0): Explicit Index Loading APIs

### 4.1 Palette Loading APIs

```zig
pub const palette = struct {
    /// Loads a 16-color palette slice into a specific 4-bpp OBJ palette bank (0..15).
    pub fn loadObjBank(bank: u4, colors: []const Color) void;

    /// Loads raw colors into OBJ PALRAM starting at a specific color index offset (0..255).
    /// Used for 8-bpp palettes (256 colors) or partial custom slices.
    pub fn loadObjColors(start_color_index: u9, colors: []const Color) void;

    /// Loads a 16-color palette slice into a specific 4-bpp Background palette bank (0..15).
    pub fn loadBgBank(bank: u4, colors: []const Color) void;
};
```

**Convenience Method on `SpriteSheet`**:
```zig
impl SpriteSheet {
    /// Loads the sheet's palette into OBJ PALRAM.
    /// - For 4-bpp sheets, requires explicit bank index (0..15).
    /// - For 8-bpp sheets, loads into color offset 0.
    pub fn loadPalette(self: *const SpriteSheet, bank: ?u4) void;
}
```

### 4.2 Static Sprite Tile Preloading in `init`

When initializing an `AnimatedSprite` in `.static` mode, tiles are preloaded into OBJ VRAM automatically by default:
```zig
pub const Options = struct {
    tile_index: u16 = 0,
    palette_bank: u4 = 0,
    auto_preload: bool = true,
};
```
If `auto_preload` is `true` (default), `AnimatedSprite.init` calls internal tile loading to write all frames into OBJ VRAM starting at `options.tile_index`.

### 4.3 Stage 1 Usage Example in Demos

```zig
// 1. Load 256-color palette for 8-bpp animated sprite:
broom.sheet.loadPalette(null);

// Or load into 4-bpp Bank 1:
// enemy_sheet.loadPalette(1);

// 2. Initialize static animated sprite with explicit tile offset:
// (tiles are automatically preloaded into OBJ VRAM by default)
var hero = try engine.AnimatedSprite.init(&hero_sheet, .static, x, y, .{
    .tile_index = 0,
});

var enemy = try engine.AnimatedSprite.init(&enemy_sheet, .static, x, y, .{
    .tile_index = 64, // Sequential offset to avoid overwriting hero tiles
});
```

---

## 5. Stage 2 (v0.4.0): Automated Resource Allocators

In v0.4.0, manual tracking of palette banks and tile offsets becomes completely optional through two automated managers.

### 5.1 Automated Palette Allocator (`PaletteAllocator`)

#### 5.1.1 Core Architecture & Data Structure
- **Bank Leases & Reference Counting**: Tracks 16 4-bpp OBJ palette banks (Bank 0..15) with an array of reference counts (`ref_counts: [16]u16`).
- **Palette Deduplication**: Caches the 16 colors of active banks (`cached_colors: [16][16]u16`). If a sprite requests a palette identical to an already leased bank, the allocator increments that bank's reference count and shares it, saving precious hardware banks.
- **Buffer Abstraction**: Accepts a target memory buffer pointer (`pal_buffer: [*]volatile u16`) defaulting to `hal.MemorySections.OBJ_PALRAM`, allowing complete host-based unit test isolation with mock buffers.
- **Global Singleton & Scene Lifecycle**: Exposed via engine singleton facade functions (`engine.allocSpritePalette`, `engine.freeObjPaletteBank`). Automatically reset during `engine.initHardware()` and `engine.resetScene()`.

#### 5.1.2 4-bpp and 8-bpp Coexistence Rules
1. **8-bpp Bank Range Reservation**:
   - GBA hardware allows mixing 4-bpp and 8-bpp sprites simultaneously. However, 8-bpp sprites address the entire 256-color space starting at offset 0.
   - When an 8-bpp sheet is loaded, the allocator calculates the required bank span:
     $$\text{banks\_needed} = \left\lceil \frac{\text{colors.len}}{16} \right\rceil$$
   - It reserves and locks Bank $0$ up to $\text{banks\_needed} - 1$ to prevent 4-bpp allocations from corrupting 8-bpp graphics.
   - If an 8-bpp sprite uses all 256 colors, all 16 banks (Bank 0..15) are locked. Subsequent 4-bpp automatic allocations will fail with `error.OutOfPaletteBanks`.
   - If an 8-bpp sprite uses only 32 colors, only Bank 0 and Bank 1 are locked. Bank 2..15 remain fully available for 4-bpp sprites.
2. **Strict Error Handling**:
   - The allocator never silently overwrites an occupied bank. If no compatible or free bank exists, it returns `error.OutOfPaletteBanks`.

#### 5.1.3 API Signatures

```zig
pub const PaletteError = error{
    OutOfPaletteBanks,
    PaletteTooLarge,
    InvalidBank,
};

pub const PaletteAllocator = struct {
    ref_counts: [16]u16 = [_]u16{0} ** 16,
    cached_colors: [16][16]u16 = [_][16]u16{[_]u16{0} ** 16} ** 16,
    is_8bpp_locked: [16]bool = [_]bool{false} ** 16,
    pal_buffer: ?[*]volatile u16 = null,

    pub fn init(buffer: ?[*]volatile u16) PaletteAllocator;
    pub fn reset(self: *PaletteAllocator) void;

    /// Allocates or shares a 4-bpp bank for the given 16-color slice.
    pub fn allocBank(self: *PaletteAllocator, colors: []const u16) PaletteError!u4;

    /// Reserves banks starting from bank 0 for an 8-bpp palette slice (GBA hardware rule).
    pub fn alloc8Bpp(self: *PaletteAllocator, colors: []const u16) PaletteError!void;

    /// Forcibly overrides an explicit bank with a 16-color slice, unlocking any 8-bpp reservation.
    /// Strictly limited to a single bank (<= 16 colors); returns error.PaletteTooLarge if colors.len > 16.
    pub fn overrideBank(self: *PaletteAllocator, bank: u4, colors: []const u16) PaletteError!void;

    /// Decrements the reference count of a bank and clears it if zero.
    pub fn freeBank(self: *PaletteAllocator, bank: u4) void;
    
    /// Releases 8-bpp reservation.
    pub fn free8Bpp(self: *PaletteAllocator, color_count: usize) void;
};
```

#### 5.1.4 Usage Paradigms: Default (Automated) vs. Explicit (Escape Hatch)

##### 1. Default Automated Usage (Zero Manual Bookkeeping)
`AnimatedSprite.init` accepts an optional `palette_bank: ?u4 = null` in `Options`. When omitted or `null`, the sprite automatically requests a bank from the global `PaletteAllocator` and marks ownership:
```zig
// No manual sheet.loadPalette() call required!
// Palette bank is automatically allocated, deduplicated, and uploaded.
var player = try engine.AnimatedSprite.init(
    &player_sheet,
    .static,
    x, y,
    .{}, // palette_bank defaults to null -> auto allocated!
);

var enemy = try engine.AnimatedSprite.init(
    &enemy_sheet,
    .static,
    x, y,
    .{}, // Shares player's bank if palette is identical, or leases a new bank
);

// Automatic Cleanup on despawn/scene exit:
// Decrements reference count and frees bank when no sprites use it.
player.deinit();
enemy.deinit();
```

##### 2. Explicit Escape Hatch (Manual Control)
If developers require direct control over hardware banks or intentionally wish to alias/override palettes manually:
```zig
// Manual assignment: completely bypasses the allocator and ref-counting.
var ui_icon = try engine.AnimatedSprite.init(
    &icon_sheet,
    .static,
    x, y,
    .{ .palette_bank = 5 }, // Explicit Bank 5
);

// Explicit manual preloading via Stage 1 API:
icon_sheet.loadPalette(5);

// ui_icon.deinit() will NOT free Bank 5, leaving it intact.
ui_icon.deinit();

// Advanced Escape Hatch: Forcibly override a specific bank in the allocator
// (e.g., claiming Bank 1 even if Bank 1 was locked under an 8-bpp reservation).
// Note: Limited strictly to single-bank 16-color palettes (GBA hardware boundary).
// Supplying > 16 colors returns error.PaletteTooLarge.
try engine.palette_allocator.overrideBank(1, &custom_16_colors);
```

---

### 5.2 Automated VRAM Static Allocation
- `AnimatedSprite.init(..., .static, ...)` with `tile_index: ?u16 = null` automatically requests contiguous tile slots from the existing buddy allocator (`vram_allocator.alloc(total_frame_tiles)`).
- Calling `anim.preloadStaticTiles()` automatically transfers tile data into the allocated block without manual tile index arithmetic.
- `anim.deinit()` frees the allocated tile range back to the buddy pool.

---

## 6. References & Cross-Links

- **Features Plan**: [`docs/features.md`](features.md)
- **Demo Documentation**: [`docs/demo.md`](demo.md)
- **Engine Sprites**: `src/engine/sprite.zig`
- **VRAM Allocator**: `src/engine/gfx2d/vram_allocator.zig`
