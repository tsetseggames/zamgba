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
| `offset_y` | `font_ascent - (bbx.y_offset + bbx.height)` | `i8` | Screen vertical offset from line top to glyph box top |
| `bitmap` | Packed from `bdf_glyph.hex_rows` | `[]const u8` | Row-aligned 1bpp binary bitstream |

### Typographic Baseline & Coordinate System Transformation

#### The Role of the Baseline
In professional typography, characters of different heights (e.g. uppercase `'A'`, lowercase `'a'`, descenders `'g'`, and punctuation `'.'`) are **never** top-aligned or center-aligned. Instead, they sit on an invisible horizontal reference line called the **Typographic Baseline**.
- Letters without descenders (e.g. `'A'`, `'a'`, `'x'`, `'.'`) sit directly on the baseline.
- Letters with descenders (e.g. `'g'`, `'p'`, `'q'`, `'y'`, `'j'`) extend below the baseline.
- If glyphs are top-aligned to the text line without taking baseline offsets into account, smaller glyphs like `'a'` or `'.'` will float in mid-air, while descenders like `'g'` will be shifted upwards, causing jarring visual height discrepancies.

```
Line Box Top (Y = 0)  --------------------------------------------
                       ▲           ▲           ▲           ▲
                       │           │           │           │
                       │ (offset=4)│ (offset=7)│ (offset=7)│ (offset=12)
                       ▼           ▼           ▼           ▼
                      ┌───┐
                      │ A │       ┌───┐       ┌───┐
                      │   │       │ a │       │ g │
Typographic Baseline ─┴───┴───────┴───┴───────┼───┼───────■ (period)
(Y = FONT_ASCENT = 13)                        │   │ (y_offset = -2)
Line Box Bottom (Y = 16) ---------------------└───┘---------------
```

#### Dual Coordinate Systems: BDF Cartesian vs. GBA Screen
1. **BDF Specification Coordinate System (Cartesian, $+Y$ Upwards)**:
   - Origin $(0, 0)$ is placed on the **Typographic Baseline**.
   - `bbx.y_offset`: The vertical distance from the baseline to the **bottom** edge of the glyph bounding box ($0$ for sitting on the baseline, negative for descenders extending below).
   - Top of the glyph bounding box relative to baseline: $\text{bbx.y\_offset} + \text{bbx.height}$.
2. **GBA Screen Coordinate System (Raster, $+Y$ Downwards)**:
   - Origin $(0, 0)$ is placed at the **top-left corner** of the current text line bounding box (`pos.y`).
   - The Typographic Baseline sits at $\text{screen\_baseline} = \text{pos.y} + \text{font\_ascent}$.

#### Analysis of the Misalignment Bug & The Fix Principle
##### 1. Symptoms & Root Cause
In early implementations, Latin text appeared wildly uneven in size and vertical position. For example, `'A'` ($h=9$), `'a'` ($h=6$), and `'.'` ($h=1$) appeared to float at varying vertical levels, while letters with descenders like `'g'` were shifted upwards.
- **Root Cause**: BDF trims all glyphs to tight bounding boxes (BBX) containing only valid pixels. Because the naive implementation assigned `offset_y = bdf_glyph.bbx.y_offset`, characters with `bbx.y_offset == 0` (`'A'`, `'a'`, `'.'`) had their bounding box tops aligned directly to the text line top (`pos.y`). This forced shorter characters like `'a'` and `'.'` to float in mid-air near the top of the line box, while `'g'` ($y\_offset = -2$) was pulled up by 2 pixels.

##### 2. The Mathematical Fix
To ensure uniform baseline alignment without incurring runtime CPU overhead on the GBA:
1. **Baseline Anchor**: All glyphs must sit on a common baseline located at $\text{pos.y} + \text{font\_ascent}$.
2. **Offline Coordinate Transformation**:
   The distance from the text line top (`pos.y`) to the glyph's top-left corner is computed ahead-of-time in `tools/useg`:
   $$\text{screen\_offset\_y} = \text{font\_ascent} - (\text{bbx.y\_offset} + \text{bbx.height})$$
3. **Runtime Zero-Cost Rendering**:
   The runtime renderer simply evaluates `origin_y = pos.y + glyph.offset_y`. When drawn, the bottom of the bounding box automatically lands on:
   $$\text{origin\_y} + \text{bbx.height} = \text{pos.y} + \text{font\_ascent} - \text{bbx.y\_offset}$$
   - When $\text{bbx.y\_offset} = 0$, the bottom lands precisely on the baseline.
   - When $\text{bbx.y\_offset} = -2$ (descender), the bottom extends 2 pixels below the baseline.
   - Shorter glyphs like `'a'` and `'.'` automatically receive larger `screen_offset_y` offsets, pushing them down to rest firmly on the baseline.

#### Differing Semantic Interpretations of offset_y: BDF vs. useg vs. engine/font.zig

A key source of confusion in font pipelines is that different layers attach completely different semantic meanings to the concept of vertical offset. ZamGBA enforces a strict **Producer-Consumer Contract** between the offline compiler (`tools/useg`) and the runtime engine (`src/engine/gfx2d/font.zig`):

| Layer / Context | Variable / Identifier | Coordinate System | Origin $(0, 0)$ | Direction | Semantic Meaning |
| :--- | :--- | :--- | :--- | :--- | :--- |
| **Source Asset (BDF)** | `bbx.y_offset` | Cartesian | Typographic Baseline | $+Y$ Upwards | Distance from the baseline to the **bottom** edge of the glyph bounding box ($0$ = rests on baseline; negative = descender below baseline). |
| **Compiler / Asset Tool (`tools/useg`)** | `screen_offset_y` (in `packGlyph`) | Converter Bridge | Baseline $\to$ Line Box Top | Inverts $+Y$ to Downwards | Bridges the two coordinate systems by computing: `font_ascent - (bbx.y_offset + bbx.height)`. Emits this value into `Glyph1bpp.offset_y`. |
| **ROM Data (`codegen.zig`)** | `Glyph.offset_y` | Screen Space (Raster) | Current Line Top (`pos.y`) | $+Y$ Downwards | Pre-calculated pixel offset from the line top (`pos.y`) to the glyph bitmap's first row. |
| **Runtime Engine (`src/engine/gfx2d/font.zig`)** | `glyph.offset_y` (in `drawGlyph`) | Screen Space (Raster) | Current Line Top (`pos.y`) | $+Y$ Downwards | **Pure raster displacement**. The engine has **zero awareness** of baselines, ascents, descenders, or Cartesian geometry. It blindly renders at: `origin_y = pos.y + glyph.offset_y`. |

##### Why This Architectural Separation Matters:
1. **Zero-Cost GBA Execution**: The 16.78 MHz ARM7TDMI processor has no hardware floating point and limited instruction bandwidth. Shifting all baseline, ascent, and bounding-box arithmetic to compile-time saves several CPU cycles per rendered character on the GBA.
2. **Decoupled Engine Blitter**: `engine/font.zig` is designed as a universal, lightweight 1bpp raster blitter. It remains completely agnostic to font authoring formats (BDF, TrueType, BMFont, or custom spritesheets). It only cares about placing pixel rectangles on the screen.
3. **Single Responsibility Principle**:
   - `tools/useg` is the **Producer**: parses font metadata, interprets typographic metrics, and normalizes all characters into a unified screen-space coordinate frame.
   - `engine/font.zig` is the **Consumer**: strictly blits pixels and advances the horizontal pen position.

#### The Offline Alignment Equation
To render glyphs correctly with zero runtime CPU overhead, `tools/useg` converts the vertical offset offline during asset compilation:
$$\text{screen\_offset\_y} = \text{font\_ascent} - (\text{bbx.y\_offset} + \text{bbx.height})$$

At runtime, the renderer simply computes:
$$\text{origin\_y} = \text{pos.y} + \text{glyph.offset\_y}$$

When rendered, the bottom of any glyph's bounding box automatically lands at:
$$\text{origin\_y} + \text{bbx.height} = \text{pos.y} + \text{font\_ascent} - \text{bbx.y\_offset}$$
- For standard glyphs with $\text{bbx.y\_offset} = 0$, the bottom lands exactly on the baseline ($\text{pos.y} + \text{font\_ascent}$).
- For descenders with $\text{bbx.y\_offset} = -2$, the bottom extends exactly $2$ pixels below the baseline.
- For punctuation with $\text{bbx.y\_offset} = 0$ and $\text{bbx.height} = 1$, the dot lands right on the baseline.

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
    /// Screen vertical offset (+Y downwards) from current line top (`pos.y`) to the first row of glyph pixels.
    /// Pre-calculated by `tools/useg` so the runtime engine requires zero baseline arithmetic.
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

#### 3. Source File Layout & Rendering Responsibilities
The following table summarizes the key rendering and compilation modules across the pipeline:

| Module / File Path | Architectural Tier | Core Responsibility & Key Logic |
| :--- | :--- | :--- |
| `tools/useg/bdf.zig` | Tooling (Asset Parsing) | Parses BDF properties (`FONT_ASCENT`), bounding box metrics (`BBX width height x_off y_off`), character advances (`DWIDTH`), and hex bitmap rows. Fallbacks to `height + y_offset` when `FONT_ASCENT` is absent. |
| `tools/useg/pack.zig` | Tooling (Bit-Packing) | Packs glyph bitmasks into row-aligned 1bpp byte buffers (`packGlyph`). Computes the offline coordinate transformation: `offset_y = font_ascent - (bbx.y_offset + bbx.height)` so that the GBA runtime performs zero arithmetic on baselines. |
| `tools/useg/codegen.zig` | Tooling (Code Generator) | Emits static Zig source code containing constant ROM arrays of `Glyph` structs, $O(1)$ ASCII direct lookup tables (ASCII 32–126), and sorted binary search tables for CJK / non-ASCII codepoints. |
| `src/engine/gfx2d/font.zig` | Engine (`gfx2d`) | High-level typesetter and low-level blitter:<br>• `drawGlyph`: Bitwise unpacks 1bpp rows `(byte & (0x80 >> bit))` and writes to target context at `(pos.x + offset_x, pos.y + offset_y)`.<br>• `drawText`: Decodes UTF-8 codepoints, tracks pen advance `pos.x += glyph.advance_x`, handles multiline wrapping, line spacing, and boundary clipping. |
| `src/hal/context.zig` | HAL (Display Contexts) | Implements hardware VRAM contexts (`Mode3Context`, `Mode5Context`) exposing `drawPixel(x, y, color)`. Performs bounds checks against `Screen.WIDTH_PIXELS` (240) and `HEIGHT_PIXELS` (160) and writes 15-bit BGR555 colors to VRAM. |

#### 4. Compile-Time Duck-Typing (`context: anytype`)
- To ensure zero-overhead abstraction on the 16.78 MHz ARM7TDMI CPU, drawing contexts are accepted via compile-time duck-typing (`anytype`) rather than dynamic virtual table dispatch (`vtable`).
- Requires only that `context` exposes `drawPixel(x: i32, y: i32, color: u16) void`.
- Seamlessly interoperates with `Mode3Context`, `Mode5Context`, or host-side test harnesses (`MockContext`) with zero runtime memory or pointer indirection cost.

#### 5. Type Consistency (`Point2` & `Color`)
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
