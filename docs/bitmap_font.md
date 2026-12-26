# Bitmap Font Subsystem Design (ZamGBA 0.4.0)

## 1. Overview
The Game Boy Advance (GBA) has an internal screen resolution of **240 × 160** pixels. Due to hardware resource constraints (16.78 MHz ARM7TDMI CPU, 32 KB IWRAM, 256 KB EWRAM, and cartridge ROM typically between 4 MB and 32 MB), real-time vector font rasterization (such as TrueType/OpenType) is impractical.

ZamGBA implements an offline-processed, 1-bit-per-pixel (1bpp) compact bitmap font rendering subsystem designed for both bitmap modes (Mode 3/Mode 5) and tiled background text layers (Mode 0).

---

## 2. Recommended Font Dimensions for GBA

Screen estate on the GBA is strictly limited. Font dimensions must balance legibility against UI layout space:

### Latin / English
- **5×7 / 6×8 pixels**: Ideal for dense HUD statistics, debug monitors, and compact menu labels.
- **8×8 pixels** (Recommended Standard): Perfectly matches the GBA's 8×8 background tile unit. Renders smoothly without horizontal tile-boundary splits and enables direct 1-to-1 VRAM tile mapping in Mode 0.

### CJK / Chinese
- **10×10 pixels**: Minimal legible dot-matrix size for Chinese characters. Useful for dense status windows, but intricate ideographs have reduced clarity.
- **12×12 pixels** (Recommended Standard): The golden ratio for handheld consoles (e.g., Ark Pixel 12px). Provides distinct character structures while fitting up to 20 columns × 13 rows on screen.
- **16×16 pixels**: Standard GB2312 dot-matrix size. Highly legible and crisp, but takes up substantial screen space (limiting a line to at most 15 characters).

---

## 3. Supported File Formats

ZamGBA standardizes on two complementary format tiers:

### Source Formats (Input to Asset Pipeline)
1. **BDF (Bitmap Distribution Format, X11)**:
   - Plain-text, human-readable bitmap font specification.
   - Cleanly specifies glyph bounding boxes, Unicode codepoints, metrics, and hex-encoded pixel bitmaps.
   - Easily parsed with Zig standard library (`std.mem.tokenizeAny`, `std.fmt.parseInt`) without third-party C library dependencies.
2. **1-bit Glyph Atlas PNG**:
   - Monospaced or grid-based image sheets primarily suitable for standard ASCII character sets (code points 32–126).

### Runtime Binary Formats (ROM-resident)
- **Compact 1bpp Binary (`.zbf` / ZamGBA Bitmap Font)** and **Compiled Zig Structs (`codegen.zig`)**:
  - Direct 1-bit-per-pixel bitstream representation.
  - An 8×8 glyph consumes exactly **8 bytes**.
  - A 12×12 glyph consumes **24 bytes** (row-aligned 2 bytes per row).
  - A 16×16 glyph consumes **32 bytes**.
  - Glyphs can be directly queried and streamed from ROM without RAM decompression buffers.

---

## 4. 1bpp Packing & Storage Specifications

### Why 1bpp Over Existing 4bpp/8bpp Sprite Formats?
`tools/useg` natively packages bitmap fonts into compact 1-bit-per-pixel (1bpp) format, decoupled from `tools/zurag` sprite atlas containers. Specifically:
- Fonts are monochrome masks (foreground vs. transparent/background).
- Storing glyphs as 4bpp incurs a **4× memory penalty** (an 8×8 glyph becomes 32 bytes instead of 8 bytes; a set of 1,000 Chinese characters would inflate from ~24 KB to ~96 KB).
- Therefore, font data is stored in ROM strictly as **1bpp**, decoupled from sprite atlas containers.

### Bit-Packing Strategy: Row-Aligned Packing
ZamGBA adopts **Row-aligned Packing** (left-to-right, MSB first) for all 1bpp glyphs:
- $\text{bytes\_per\_row} = \lceil \text{width} / 8 \rceil = (\text{width} + 7) / 8$
- $\text{glyph\_size\_in\_bytes} = \text{bytes\_per\_row} \times \text{height}$

Within each byte, bit 7 (MSB) corresponds to the leftmost pixel, and bit 0 (LSB) to the rightmost:
```
Byte 0: [Bit 7 (x=0) | Bit 6 (x=1) | ... | Bit 0 (x=7)]
Byte 1: [Bit 7 (x=8) | Bit 6 (x=9) | ... | Bit 4 (x=11) | 0 0 0 0 (Padding)]
```

#### Dimensions Breakdown:
- **8×8 Glyph**: 1 byte/row × 8 rows = **8 bytes**.
- **12×12 Glyph**: 2 bytes/row (12 bits valid + 4 bits padding) × 12 rows = **24 bytes**. Row-aligned access avoids cross-byte bit-stitching on ARM7TDMI.
- **16×16 Glyph**: 2 bytes/row × 16 rows = **32 bytes**.

### In-Memory Representation in `tools/useg`
`tools/useg` defines a lightweight intermediate representation for parsed glyphs:
```zig
pub const Glyph1bpp = struct {
    codepoint: u21,
    width: u8,
    height: u8,
    advance_x: u8,
    offset_x: i8,
    offset_y: i8,
    bitmap: []const u8, // Packed 1bpp bytes (row-aligned)
};
```

#### Field Mapping from Source `BdfGlyph`:
| `Glyph1bpp` Field | Source in `BdfGlyph` | Type | Purpose |
| :--- | :--- | :--- | :--- |
| `codepoint` | `bdf_glyph.codepoint` | `u21` | Unicode scalar value (U+0000..U+10FFFF) |
| `width` | `bdf_glyph.bbx.width` | `u8` | Effective glyph bounding box width |
| `height` | `bdf_glyph.bbx.height` | `u8` | Effective glyph bounding box height |
| `advance_x` | `@intCast(bdf_glyph.dwidth_x)` | `u8` | Horizontal pen advance distance (in pixels) |
| `offset_x` | `bdf_glyph.bbx.x_offset` | `i8` | Horizontal offset relative to pen position |
| `offset_y` | `bdf_glyph.bbx.y_offset` | `i8` | Vertical baseline offset (positive = above, negative = below) |
| `bitmap` | Packed from `bdf_glyph.hex_rows` | `[]const u8` | Row-aligned 1bpp binary bitstream |

#### Why `advance_y` (BDF `dwidth_y`) is Omitted:
In standard GBA UI, HUDs, and dialogue boxes, typography is exclusively horizontal. In all horizontal dot-matrix fonts, `dwidth_y` is identically `0`. Furthermore:
1. **ROM Conservation**: Omitting `advance_y` saves 1 to 3 KB of cartridge ROM across full CJK character sets and eliminates structure padding alignment overhead on the 32-bit ARM7TDMI bus.
2. **Renderer Responsibilities**: Multi-line layouts and line breaking are driven globally by the font/renderer (e.g., `font.line_height` or `bbx.height + line_spacing`), rather than per-glyph vertical displacements.

---

## 5. Architecture: Three-Stage Pipeline

ZamGBA decouples font processing into three explicit, dependency-free stages:

```
[ BDF / Atlas PNG ]
       │
       ▼ (Stage 1: Offline Conversion via `tools/useg`)
[ Subsetting & Glyph Packing ] -> [ `.zbf` Binary or Generated `.zig` Data ]
       │
       ▼ (Stage 2: Target Data Structures)
[ `Font`, `Glyph`, and Lookup Index in ROM ]
       │
       ▼ (Stage 3: Rendering Subsystem)
[ Mode 3/5 Blitter or Mode 0 Tilemap Streamer ]
```

### Stage 1: Offline Conversion (`tools/useg font`)
- **Parsing**: Reads input `.bdf` or atlas files entirely with `std`.
- **Subsetting (Glyph Filtering)**: Extracts only the glyphs required by the game project or script texts to minimize ROM consumption.
- **Emission**: Generates either a compact binary payload (`.zbf`) or a `.zig` source file with compile-time array declarations.

### Stage 2: Target Data Structures
The engine provides clean, zero-allocation data structures (`src/engine/gfx2d/font.zig`):

#### 1. Runtime Glyph (`Glyph`)
```zig
pub const Glyph = struct {
    width: u8,
    height: u8,
    advance_x: u8,
    offset_x: i8,
    offset_y: i8,
    bitmap: []const u8, // Packed 1bpp bytes (row-aligned)
};
```

#### 2. Typesetting Options (`TextOptions`)
Allows callers to constrain rendering bounds, enable automatic multiline word/char wrapping, and set line spacing:
```zig
pub const TextOptions = struct {
    /// Maximum allowed horizontal width in pixels from starting x. If null, no horizontal bound.
    max_width: ?i32 = null,
    /// Maximum allowed vertical height in pixels from starting y. If null, no vertical bound.
    max_height: ?i32 = null,
    /// Whether to wrap to next line (at x=start_x) when exceeding max_width.
    wrap: bool = false,
    /// Line spacing in pixels added to font line height during wrap.
    line_spacing: i32 = 2,
};
```

#### 3. Execution Diagnostics (`TextResult`)
Provides exact metrics on where the pen stopped and whether horizontal/vertical overflow occurred:
```zig
pub const TextResult = struct {
    end_x: i32,
    end_y: i32,
    rendered_bytes: usize,
    rendered_chars: usize,
    overflow_x: bool = false,
    overflow_y: bool = false,

    pub fn hasOverflow(self: TextResult) bool {
        return self.overflow_x or self.overflow_y;
    }
};
```

#### 4. Font Layout & Lookup (`Font`)
Generated font files emitted by `tools/useg font` adhere to a standard compile-time interface:
- `pub const line_height: u8`: Base line height.
- Direct $O(1)$ table mapping for contiguous ASCII ranges (codepoints 32–126).
- Sorted sparse index table using $O(\log N)$ binary search for wide Unicode/CJK characters.
- Query API: `pub fn getGlyph(codepoint: u21) ?Glyph`.

### Stage 3: Rendering Pipeline & API Design

#### 1. Rendering Modes
- **Bitmap Modes (Mode 3 / Mode 5)**:
  - Direct consumption of 1bpp ROM masks with zero extra RAM overhead.
  - Loops over the row bytes, testing each bit `(row_byte & (0x80 >> bit_idx)) != 0`.
  - For active bits, writes the 15-bit BGR555 color directly to VRAM.
- **Tile Modes (Mode 0 Text Layer)**:
  - GBA background CharBlocks require 4bpp or 8bpp tile structures.
  - **Dynamic 1bpp-to-4bpp Expansion**: When uploading glyph tiles to VRAM CharBlocks, the engine expands 1 byte (8 pixels of 1bpp) into 4 bytes (8 pixels of 4bpp nibbles, referencing palette indices for text/transparent).
  - Keeps cartridge ROM storage minimal (75% savings over storing raw 4bpp tiles) while satisfying hardware video controller constraints.

#### 2. Two-Tiered Rendering API (`drawGlyph` vs. `drawText`)
The engine explicitly separates rasterization into two discrete functions:
- **`drawGlyph(context, pos: Point2, glyph: Glyph, color: Color) void` (Low-Level Blitter)**:
  - Focuses solely on rasterizing a single glyph's 1bpp bitmask at exact pixel coordinates $(pos.x + \text{offset\_x}, pos.y + \text{offset\_y})$.
  - Grants higher-level gameplay systems fine-grained control for dialogue effects: typewriter reveal animations, per-character color highlight switches, floating damage numbers, and sine-wave wobble/shake text effects.
- **`drawText(context, pos: Point2, text: []const u8, comptime Font: type, color: Color, options: TextOptions) TextResult` (High-Level Typesetter)**:
  - Sequentially decodes UTF-8 codepoints using `std.unicode.Utf8View`.
  - Queries `Font.getGlyph(codepoint)` and coordinates horizontal pen advancement (`pos.x += glyph.advance_x`).
  - Evaluates `options.max_width`, `options.max_height`, and performs automatic newline wrapping when `options.wrap == true`.
  - Returns `TextResult` reporting final pen position and overflow flags.
  - Delegates actual pixel rasterization to `drawGlyph`.

#### 3. Compile-Time Duck-Typing (`context: anytype`)
- To ensure zero-overhead abstraction on the 16.78 MHz ARM7TDMI CPU, drawing contexts are accepted via compile-time duck-typing (`anytype`) rather than dynamic virtual table dispatch (`vtable`).
- Requires only that `context` exposes `drawPixel(x: i32, y: i32, color: u16) void`.
- Seamlessly interoperates with `Mode3Context`, `Mode5Context`, or host-side test harnesses (`MockContext`) with zero runtime memory or pointer indirection cost.

#### 4. Type Consistency (`Point2` & `Color`)
- Coordinates: Represented via `Point2` (`{ x: i32, y: i32 }`), providing clear semantic coupling and matching existing 2D drawing primitives in `src/engine/gfx2d/`.
- Colors: Represented via engine `Color` (`r: u8, g: u8, b: u8, a: u8`), which automatically converts to hardware BGR555 format via `.toBgr555()`, avoiding raw integer magic numbers.

---

## 6. Default Bundled Fonts

ZamGBA defaults to two open-source pixel fonts under the **SIL Open Font License 1.1 (OFL-1.1)**:

1. **Ark Pixel Font (方舟像素字体)**:
   - Repository: `https://github.com/TakWolf/ark-pixel-font`
   - Role: Primary CJK / Multi-language font.
   - Recommended Sizes: **10px** and **12px**.
   - License: SIL Open Font License 1.1.
2. **Retro Pixel Font (复古像素字体)**:
   - Repository: `https://github.com/TakWolf/retro-pixel-font`
   - Role: Stylized Latin/ASCII pixel font for retro UI, menus, and HUD displays.
   - Recommended Sizes: **8px** (8×8 monospaced or proportional).
   - License: SIL Open Font License 1.1.

Both fonts comply with the redistribution and embedding requirements of ZamGBA as long as copyright notices and the OFL 1.1 license texts are retained.
