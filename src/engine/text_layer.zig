const std = @import("std");
const hal = @import("zamgba-hal");
const tilemap = @import("tilemap.zig");
const bg_vram = @import("bg_vram.zig");
const dialogue_mod = @import("dialogue.zig");
const DialogueBox = dialogue_mod.DialogueBox;
const DialogueUpdateStatus = dialogue_mod.DialogueUpdateStatus;
const InputState = @import("input.zig").InputState;
const font_mod = @import("gfx2d/font.zig");
const palette_mod = @import("palette.zig");
const Color = @import("gfx2d/color.zig").Color;
const text_layer = @This();
pub const Glyph = font_mod.Glyph;
pub const ScreenEntry = tilemap.ScreenEntry;
pub const Tile4bpp = tilemap.Tile4bpp;
pub const BgVramManager = bg_vram.BgVramManager;
pub const BgVramError = bg_vram.BgVramError;

/// Bounding rectangle in 8x8 tile units for Mode 0 dynamic text rasterization.
pub const TextWindow = struct {
    x_tiles: u5 = 2,
    y_tiles: u5 = 15,
    width_tiles: u5 = 26,
    height_tiles: u5 = 4,

    pub inline fn pixelWidth(self: TextWindow) u16 {
        return @as(u16, self.width_tiles) * 8;
    }

    pub inline fn pixelHeight(self: TextWindow) u16 {
        return @as(u16, self.height_tiles) * 8;
    }

    pub inline fn tileCount(self: TextWindow) u16 {
        return @as(u16, self.width_tiles) * @as(u16, self.height_tiles);
    }
};

/// Outcome status for compile-time or runtime page dimension validation.
pub const PageFitStatus = enum {
    ok,
    line_width_overflow,
    page_height_overflow,
};

/// Detailed measurement diagnostic for text page bounds validation.
pub const PageValidationResult = struct {
    status: PageFitStatus = .ok,
    overflow_page: usize = 0,
    overflow_line: usize = 0,
    actual_pixels: u16 = 0,
    limit_pixels: u16 = 0,
};

/// Validates whether all pages fit within the specified TextWindow and line spacing constraints without overflow.
pub fn validatePages(
    pages: []const []const u8,
    comptime Font: type,
    window: TextWindow,
    line_spacing: u8,
) PageValidationResult {
    const max_w = window.pixelWidth();
    const max_h = window.pixelHeight();
    const line_h: u16 = if (@hasDecl(Font, "line_height")) Font.line_height else 8;
    const line_step: u16 = line_h + @as(u16, line_spacing);

    for (pages, 0..) |page, page_idx| {
        var pen_x: u16 = 0;
        var pen_y: u16 = 0;
        var line_idx: usize = 0;

        if (pen_y + line_h > max_h) {
            return .{
                .status = .page_height_overflow,
                .overflow_page = page_idx,
                .overflow_line = line_idx,
                .actual_pixels = pen_y + line_h,
                .limit_pixels = max_h,
            };
        }

        const view = std.unicode.Utf8View.init(page) catch continue;
        var iter = view.iterator();
        while (iter.nextCodepoint()) |cp| {
            if (cp == '\n') {
                line_idx += 1;
                pen_x = 0;
                pen_y += line_step;
                if (pen_y + line_h > max_h) {
                    return .{
                        .status = .page_height_overflow,
                        .overflow_page = page_idx,
                        .overflow_line = line_idx,
                        .actual_pixels = pen_y + line_h,
                        .limit_pixels = max_h,
                    };
                }
                continue;
            }

            const glyph_raw = Font.getGlyph(cp) orelse continue;
            const advance_x: u16 = glyph_raw.advance_x;

            if (pen_x + advance_x > max_w) {
                return .{
                    .status = .line_width_overflow,
                    .overflow_page = page_idx,
                    .overflow_line = line_idx,
                    .actual_pixels = pen_x + advance_x,
                    .limit_pixels = max_w,
                };
            }
            pen_x += advance_x;
        }
    }

    return .{};
}

/// Compile-time assertion that all dialogue pages fit within the designated TextWindow dimensions.
/// Triggers a descriptive @compileError if any line exceeds window width or total lines exceed window height.
pub inline fn assertPagesFit(
    comptime pages: []const []const u8,
    comptime Font: type,
    comptime window: TextWindow,
    comptime line_spacing: u8,
) void {
    comptime {
        const res = validatePages(pages, Font, window, line_spacing);
        switch (res.status) {
            .ok => {},
            .line_width_overflow => @compileError(std.fmt.comptimePrint(
                "Dialogue Page {d} Line {d} width overflow: requires {d}px, but window max width is {d}px",
                .{ res.overflow_page, res.overflow_line, res.actual_pixels, res.limit_pixels },
            )),
            .page_height_overflow => @compileError(std.fmt.comptimePrint(
                "Dialogue Page {d} height overflow: requires {d}px, but window max height is {d}px (too many '\\n')",
                .{ res.overflow_page, res.actual_pixels, res.limit_pixels },
            )),
        }
    }
}

/// Configuration options for Mode 0 background text layer.
/// Configuration options for Mode 0 TextLayer allocation and formatting.
pub const TextLayerOptions = struct {
    bg_id: ?hal.display.BgId = null,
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
    mock_palette_buffer: ?[]u16 = null,
};

/// Expands a single 8-pixel 1bpp row bitmask into a 32-bit GBA 4bpp row word.
/// GBA 4bpp pixel format packs 8 pixels into 32 bits (bits 0..3: leftmost pixel, bits 28..31: rightmost pixel).
/// 1bpp bitmask has bit 7 (0x80) as leftmost pixel and bit 0 (0x01) as rightmost pixel.
pub fn expandGlyphRow(mask: u8, fg_color: u4) u32 {
    var word: u32 = 0;
    inline for (0..8) |col| {
        const bit: u3 = @intCast(7 - col);
        if (((mask >> bit) & 1) != 0) {
            word |= @as(u32, fg_color) << @as(u5, @intCast(col * 4));
        }
    }
    return word;
}

/// Expands an 8x8 1bpp glyph bitmap (8 bytes) into a standard 4bpp GBA tile ([8]u32).
pub fn expandGlyphToTile(bitmap: []const u8, fg_color: u4) Tile4bpp {
    var tile: Tile4bpp = undefined;
    const limit = @min(bitmap.len, 8);
    for (0..limit) |row| {
        tile[row] = expandGlyphRow(bitmap[row], fg_color);
    }
    for (limit..8) |row| {
        tile[row] = 0;
    }
    return tile;
}

/// Mode 0 hardware text rendering layer managing screenblock entries and dynamic tile expansion.
pub const TextLayer = struct {
    bg_id: hal.display.BgId = .bg0,
    charblock: u2 = 0,
    screenblock: u5 = 0,
    priority: u2 = 0,
    palette_bank: u4,
    base_tile: u10,
    line_spacing: u8,
    window: TextWindow,
    pen_x: u16 = 0,
    pen_y: u16 = 0,
    screen_buffer: ?[]u16 = null,
    char_buffer: ?[]u32 = null,
    palette_buffer: ?[]u16 = null,

    pub const validatePages = text_layer.validatePages;
    pub const assertPagesFit = text_layer.assertPagesFit;

    pub fn init(manager: ?*BgVramManager, options: TextLayerOptions) BgVramError!TextLayer {
        // 1. Resolve bg_id:
        const bg_id: hal.display.BgId = if (manager) |mgr| blk: {
            if (options.bg_id) |id| {
                try mgr.claimBgId(id);
                break :blk id;
            } else {
                break :blk try mgr.allocateBgId();
            }
        } else (options.bg_id orelse .bg0);

        // 2. Resolve CBB and SBB:
        var cbb: u2 = undefined;
        var sbb: u5 = undefined;

        if (options.manual_placement) |manual| {
            if (@as(u6, manual.screenblock) + 1 > 32) return error.Conflict;

            if (manager) |mgr| {
                // Check if SBB is already occupied by a screenblock map
                if (mgr.sbb_map_occupied[manual.screenblock]) return error.Conflict;

                // Check if SBB's underlying CBB is occupied by another layer
                const cbb_of_sbb: u2 = @intCast(manual.screenblock / 8);
                if (mgr.cbb_occupied[cbb_of_sbb] and cbb_of_sbb != manual.charblock) {
                    return error.Conflict;
                }

                // TextLayer requires exclusive CBB
                if (mgr.cbb_occupied[manual.charblock]) return error.Conflict;

                // Check if any SBB inside manual.charblock is used by another layer's mapped SBB
                for (0..8) |s| {
                    const check_sbb = @as(usize, manual.charblock) * 8 + s;
                    if (mgr.sbb_map_occupied[check_sbb] and check_sbb != manual.screenblock) {
                        return error.Conflict;
                    }
                }

                try mgr.markCharblockOccupied(manual.charblock, null);
                try mgr.markScreenblocksOccupied(manual.screenblock, 1);
            }
            cbb = manual.charblock;
            sbb = manual.screenblock;
        } else {
            if (manager) |mgr| {
                cbb = try mgr.allocateCharblock();
                sbb = try mgr.allocateScreenblocks(.size_32x32);
            } else {
                if (options.mock_screen_buffer != null or options.mock_char_buffer != null or options.mock_palette_buffer != null) {
                    cbb = 0;
                    sbb = 0;
                } else {
                    return error.OutOfScreenblocks;
                }
            }
        }

        const priority = options.priority orelse @as(u2, @intCast(@backingInt(bg_id)));

        // Hardware setup (GBA hardware target only)
        if (hal.specs.is_gba_target) {
            hal.display.setBgControl(bg_id, .{
                .priority = priority,
                .charblock = cbb,
                .screenblock = sbb,
                .is_8bpp = false,
                .size = .size_32x32,
            });
            hal.display.enableBgLayer(bg_id);
            hal.display.writeRegister();
        }

        return TextLayer{
            .bg_id = bg_id,
            .charblock = cbb,
            .screenblock = sbb,
            .priority = priority,
            .palette_bank = options.palette_bank,
            .base_tile = options.base_tile,
            .line_spacing = options.line_spacing,
            .window = options.window,
            .screen_buffer = options.mock_screen_buffer,
            .char_buffer = options.mock_char_buffer,
            .palette_buffer = options.mock_palette_buffer,
        };
    }

    /// Pre-maps Screenblock cells within TextWindow to sequential tile indices starting from base_tile,
    /// and clears Charblock pixel buffer.
    pub fn initWindow(self: *TextLayer) void {
        for (0..self.window.height_tiles) |ty| {
            for (0..self.window.width_tiles) |tx| {
                const tile_idx: u10 = @intCast(self.base_tile + ty * self.window.width_tiles + tx);
                const sx: u5 = @intCast(self.window.x_tiles + tx);
                const sy: u5 = @intCast(self.window.y_tiles + ty);
                self.setScreenEntry(sx, sy, .{
                    .tile_index = tile_idx,
                    .palette_bank = self.palette_bank,
                });
            }
        }
        self.clearWindow();
    }

    fn setScreenEntry(self: *TextLayer, x: u5, y: u5, entry: ScreenEntry) void {
        const idx = @as(usize, y) * 32 + @as(usize, x);
        if (self.screen_buffer) |buf| {
            buf[idx] = entry.raw();
        } else if (hal.specs.is_gba_target) {
            hal.display.getScreenblockPtr(self.screenblock)[idx] = entry.raw();
        }
    }

    /// Clears 4bpp Charblock tile memory for all tiles inside TextWindow, and resets pen coordinates.
    pub fn clearWindow(self: *TextLayer) void {
        const tile_count = @as(usize, self.window.tileCount());
        const start_word = @as(usize, self.base_tile) * 8;
        const total_words = tile_count * 8;
        if (self.char_buffer) |buf| {
            if (start_word + total_words <= buf.len) {
                @memset(buf[start_word .. start_word + total_words], 0);
            }
        } else if (hal.specs.is_gba_target) {
            const ptr: [*]volatile u32 = @ptrCast(@alignCast(hal.display.getCharblockPtr(self.charblock)));
            for (0..total_words) |i| {
                ptr[start_word + i] = 0;
            }
        }
        self.pen_x = 0;
        self.pen_y = 0;
    }

    fn drawSubTilePixel(self: *TextLayer, px: i32, py: i32) void {
        const max_w_px = @as(i32, self.window.pixelWidth());
        const max_h_px = @as(i32, self.window.pixelHeight());
        if (px < 0 or px >= max_w_px or py < 0 or py >= max_h_px) return;

        const tile_col = @as(usize, @intCast(px)) / 8;
        const tile_row = @as(usize, @intCast(py)) / 8;
        const tile_in_window = tile_row * self.window.width_tiles + tile_col;
        const tile_idx = self.base_tile + tile_in_window;
        const pixel_x_in_tile: u5 = @intCast(@as(usize, @intCast(px)) % 8);
        const pixel_y_in_tile = @as(usize, @intCast(py)) % 8;
        const word_idx = tile_idx * 8 + pixel_y_in_tile;
        const pixel_mask: u32 = @as(u32, 1) << (pixel_x_in_tile * 4);

        if (self.char_buffer) |buf| {
            if (word_idx < buf.len) buf[word_idx] |= pixel_mask;
        } else if (hal.specs.is_gba_target) {
            const ptr: [*]volatile u32 = @ptrCast(@alignCast(hal.display.getCharblockPtr(self.charblock)));
            ptr[word_idx] |= pixel_mask;
        }
    }

    /// Blits a 1bpp glyph bitmap into the 4bpp tile buffer at sub-tile pen pixel coordinates.
    fn bltGlyph(self: *TextLayer, pen_x: u16, pen_y: u16, glyph: Glyph) void {
        const gx = @as(i32, pen_x) + glyph.offset_x;
        const gy = @as(i32, pen_y) + glyph.offset_y;
        const row_bytes = @divCeil(@as(usize, glyph.width), 8);

        for (0..glyph.height) |row| {
            const row_offset = row * row_bytes;
            for (0..glyph.width) |col| {
                const byte_idx = row_offset + (col / 8);
                const bit_idx: u3 = @intCast(col % 8);
                const mask = @as(u8, 0x80) >> bit_idx;
                if ((glyph.bitmap[byte_idx] & mask) == 0) continue;

                const px = gx + @as(i32, @intCast(col));
                const py = gy + @as(i32, @intCast(row));
                self.drawSubTilePixel(px, py);
            }
        }
    }

    /// Consumes incremental typewriter status, blitting new glyphs and advancing pen coordinates.
    fn consumeStatus(self: *TextLayer, status: DialogueUpdateStatus, comptime Font: type) void {
        if (status.new_char.len == 0) return;
        const max_w: u16 = self.window.pixelWidth();
        const default_line_h: u16 = if (@hasDecl(Font, "line_height")) Font.line_height else 8;
        const view = std.unicode.Utf8View.init(status.new_char) catch return;
        var iter = view.iterator();
        while (iter.nextCodepoint()) |codepoint| {
            if (codepoint == '\n') {
                self.pen_x = 0;
                self.pen_y += default_line_h + self.line_spacing;
                continue;
            }
            const glyph_raw = Font.getGlyph(codepoint) orelse continue;
            const glyph: Glyph = .{
                .width = glyph_raw.width,
                .height = glyph_raw.height,
                .advance_x = glyph_raw.advance_x,
                .offset_x = glyph_raw.offset_x,
                .offset_y = glyph_raw.offset_y,
                .bitmap = glyph_raw.bitmap,
            };
            const line_h: u16 = if (@hasDecl(Font, "line_height")) Font.line_height else glyph.height;
            if (self.pen_x + glyph.advance_x > max_w) {
                self.pen_x = 0;
                self.pen_y += line_h + self.line_spacing;
            }
            self.bltGlyph(self.pen_x, self.pen_y, glyph);
            self.pen_x += glyph.advance_x;
        }
    }

    /// Advances DialogueBox state and reactively updates TextLayer.
    pub fn stepDialogue(
        self: *TextLayer,
        dialogue: *DialogueBox,
        input: ?*const InputState,
        comptime Font: type,
    ) DialogueUpdateStatus {
        if (dialogue.isTyping() and dialogue.revealed_bytes == 0 and (self.pen_x != 0 or self.pen_y != 0)) {
            self.clearWindow();
        }
        const old_bytes = dialogue.revealed_bytes;
        const status = dialogue.update(input);
        if (dialogue.revealed_bytes > old_bytes and status.new_char.len == 0) {
            // Fast-forward occurred
            const full_revealed = dialogue.getRevealedText();
            const remaining = full_revealed[old_bytes..];
            self.consumeStatus(.{
                .new_char = remaining,
                .page_completed = status.page_completed,
                .dialogue_finished = status.dialogue_finished,
            }, Font);
        } else {
            self.consumeStatus(status, Font);
        }
        return status;
    }

    pub fn setPaletteBank(self: *TextLayer, bank: u4) void {
        self.palette_bank = bank;
    }

    /// Updates the colors for this TextLayer's background palette bank.
    pub fn setPalette(self: *TextLayer, colors: []const Color) void {
        if (self.palette_buffer) |buf| {
            const start_idx = @as(usize, self.palette_bank) * 16;
            const count = @min(colors.len, 16);
            for (0..count) |i| {
                buf[start_idx + i] = colors[i].toBgr555();
            }
        } else {
            palette_mod.loadBgBank(self.palette_bank, colors);
        }
    }
};

// ============================================================================
// Unit Tests (TDD Red)
// ============================================================================

test "[TXT001: expand 1bpp row bitmask to 4bpp row word with correct nibble order]" {
    // 0x81 = 1000 0001: bit 7 (col 0) and bit 0 (col 7) set
    // Pixel 0 is in bits 0..3; Pixel 7 is in bits 28..31.
    // With fg_color = 1: 0x10000001
    const row1 = expandGlyphRow(0x81, 1);
    try std.testing.expectEqual(@as(u32, 0x10000001), row1);

    // 0xC0 = 1100 0000: bit 7 (col 0) and bit 6 (col 1) set
    // With fg_color = 2: bits 0..3 = 2, bits 4..7 = 2 => 0x00000022
    const row2 = expandGlyphRow(0xC0, 2);
    try std.testing.expectEqual(@as(u32, 0x00000022), row2);

    // 0xFF = 1111 1111: all pixels set to fg_color = 0xF => 0xFFFFFFFF
    const row3 = expandGlyphRow(0xFF, 0xF);
    try std.testing.expectEqual(@as(u32, 0xFFFFFFFF), row3);
}

test "[TXT002: expand 8x8 1bpp glyph bitmap into Tile4bpp array]" {
    // 8x8 'T' shape:
    // Row 0: 0xFF (########)
    // Row 1..6: 0x18 (...##...) => bits 3 & 4 set => nibbles 3 & 4
    // Row 7: 0x00 (........)
    const t_bitmap = [_]u8{ 0xFF, 0x18, 0x18, 0x18, 0x18, 0x18, 0x18, 0x00 };
    const tile = expandGlyphToTile(&t_bitmap, 3);

    // Row 0 with fg_color 3: 8 pixels of 3 => 0x33333333
    try std.testing.expectEqual(@as(u32, 0x33333333), tile[0]);
    // Row 1 with bits 3 and 4: nibble 3 (bits 12..15) = 3, nibble 4 (bits 16..19) = 3 => 0x00033000
    try std.testing.expectEqual(@as(u32, 0x00033000), tile[1]);
    try std.testing.expectEqual(@as(u32, 0x00033000), tile[6]);
    // Row 7: 0
    try std.testing.expectEqual(@as(u32, 0x00000000), tile[7]);
}

test "[TXT007: initWindow maps screenblock entries to sequential Charblock tile indices]" {
    var mock_screen: [1024]u16 = std.mem.zeroes([1024]u16);
    var layer = try TextLayer.init(null, .{
        .mock_screen_buffer = &mock_screen,
        .base_tile = 64,
        .palette_bank = 3,
        .window = .{
            .x_tiles = 2,
            .y_tiles = 4,
            .width_tiles = 4,
            .height_tiles = 2,
        },
    });

    layer.initWindow();

    // TextWindow is 4x2 = 8 tiles starting at base_tile 64
    for (0..2) |ty| {
        for (0..4) |tx| {
            const sx = 2 + tx;
            const sy = 4 + ty;
            const entry = ScreenEntry.fromRaw(mock_screen[sy * 32 + sx]);
            const expected_tile: u10 = @intCast(64 + ty * 4 + tx);
            try std.testing.expectEqual(expected_tile, entry.tile_index);
            try std.testing.expectEqual(@as(u4, 3), entry.palette_bank);
        }
    }

    // Outside the window should remain empty
    try std.testing.expectEqual(@as(u10, 0), ScreenEntry.fromRaw(mock_screen[0]).tile_index);
}

test "[TXT008: bltGlyph soft-rasterizes 1bpp glyph across 8x8 tile boundaries into 4bpp Charblock]" {
    // 8 tiles allocated in window: 4x2 tiles = 8 tiles * 8 words per tile = 64 words
    var mock_char: [512]u32 = std.mem.zeroes([512]u32);
    var layer = try TextLayer.init(null, .{
        .base_tile = 0,
        .mock_char_buffer = &mock_char,
        .window = .{
            .x_tiles = 0,
            .y_tiles = 0,
            .width_tiles = 4,
            .height_tiles = 2,
        },
    });

    // 4x8 glyph with all 4 pixels set on row 0: 0xF0 (1111 0000)
    const line_bitmap = [_]u8{ 0xF0, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 };
    const glyph: Glyph = .{
        .width = 4,
        .height = 8,
        .advance_x = 4,
        .offset_x = 0,
        .offset_y = 0,
        .bitmap = &line_bitmap,
    };

    // Blit at pen_x = 6, pen_y = 0:
    // Pixel 0, 1 -> sub_x = 6, 7 in Tile (0, 0) (tile index 0, row 0)
    // Pixel 2, 3 -> sub_x = 0, 1 in Tile (1, 0) (tile index 1, row 0)
    layer.bltGlyph(6, 0, glyph);

    // Tile 0 is words 0..7. Row 0 is word 0.
    // Nibbles 6 and 7 should be 1: (0x1 << 24) | (0x1 << 28) = 0x11000000
    try std.testing.expectEqual(@as(u32, 0x11000000), mock_char[0]);

    // Tile 1 is words 8..15. Row 0 is word 8.
    // Nibbles 0 and 1 should be 1: (0x1 << 0) | (0x1 << 4) = 0x00000011
    try std.testing.expectEqual(@as(u32, 0x00000011), mock_char[8]);
}

test "[TXT009: consumeStatus reactively advances pen, wraps lines, and blits glyphs from DialogueUpdateStatus]" {
    var mock_char: [512]u32 = std.mem.zeroes([512]u32);
    var layer = try TextLayer.init(null, .{
        .base_tile = 0,
        .line_spacing = 2,
        .mock_char_buffer = &mock_char,
        .window = .{
            .x_tiles = 0,
            .y_tiles = 0,
            .width_tiles = 2, // width = 16 pixels
            .height_tiles = 4, // height = 32 pixels
        },
    });

    const dot_bitmap = [_]u8{ 0x80, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 };
    const glyph_a: Glyph = .{
        .width = 8,
        .height = 8,
        .advance_x = 10,
        .offset_x = 0,
        .offset_y = 0,
        .bitmap = &dot_bitmap,
    };

    const MockFont = struct {
        pub const line_height: u8 = 8;
        pub fn getGlyph(codepoint: u21) ?Glyph {
            if (codepoint == 'A') return glyph_a;
            return null;
        }
    };

    // First char 'A' (advance 10 fits in 16px window)
    layer.consumeStatus(.{ .new_char = "A" }, MockFont);
    try std.testing.expectEqual(@as(u16, 10), layer.pen_x);
    try std.testing.expectEqual(@as(u16, 0), layer.pen_y);

    // Second char 'A' (10 + 10 = 20 > 16px => wraps to next line at pen_x=0, pen_y = 8 + 2 = 10)
    layer.consumeStatus(.{ .new_char = "A" }, MockFont);
    try std.testing.expectEqual(@as(u16, 10), layer.pen_x);
    try std.testing.expectEqual(@as(u16, 10), layer.pen_y);
}

test "[TXT010: stepDialogue integrates DialogueBox edge-triggered ticks and updates text layer]" {
    var mock_char: [512]u32 = std.mem.zeroes([512]u32);
    var layer = try TextLayer.init(null, .{
        .base_tile = 0,
        .mock_char_buffer = &mock_char,
        .window = .{
            .x_tiles = 0,
            .y_tiles = 0,
            .width_tiles = 4,
            .height_tiles = 2,
        },
    });

    var box = DialogueBox.init(.{
        .char_delay_frames = 1,
    });
    box.startSingle("A");

    const dot_bitmap = [_]u8{ 0x80, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 };
    const MockFont = struct {
        pub const line_height: u8 = 8;
        pub fn getGlyph(codepoint: u21) ?Glyph {
            if (codepoint == 'A') return .{
                .width = 8,
                .height = 8,
                .advance_x = 8,
                .offset_x = 0,
                .offset_y = 0,
                .bitmap = &dot_bitmap,
            };
            return null;
        }
    };

    var input = InputState{};
    const status = layer.stepDialogue(&box, &input, MockFont);

    try std.testing.expectEqualStrings("A", status.new_char);
    try std.testing.expectEqual(@as(u16, 8), layer.pen_x);
    try std.testing.expect(box.isWaitingPrompt());
}

test "[TXT011: full dialogue game loop lifecycle stepping multiple pages to completion]" {
    var mock_char: [512]u32 = std.mem.zeroes([512]u32);
    var layer = try TextLayer.init(null, .{
        .base_tile = 0,
        .mock_char_buffer = &mock_char,
        .window = .{
            .x_tiles = 0,
            .y_tiles = 0,
            .width_tiles = 4,
            .height_tiles = 2,
        },
    });

    var box = DialogueBox.init(.{
        .char_delay_frames = 2,
        .confirm_key = .A,
    });

    const pages = [_][]const u8{
        "AB",
        "A",
    };
    box.start(&pages);

    const dot_bitmap = [_]u8{ 0x80, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 };
    const MockFont = struct {
        pub const line_height: u8 = 8;
        pub fn getGlyph(codepoint: u21) ?Glyph {
            if (codepoint == 'A') return .{
                .width = 8,
                .height = 8,
                .advance_x = 8,
                .offset_x = 0,
                .offset_y = 0,
                .bitmap = &dot_bitmap,
            };
            if (codepoint == 'B') return .{
                .width = 8,
                .height = 8,
                .advance_x = 6,
                .offset_x = 0,
                .offset_y = 0,
                .bitmap = &dot_bitmap,
            };
            return null;
        }
    };

    var input = InputState{};
    var total_frames: usize = 0;

    // Simulated frame-by-frame game loop
    while (!box.isFinished()) {
        total_frames += 1;
        if (total_frames > 100) break; // Infinite loop guard

        // Tick dialogue progression through TextLayer
        const status = layer.stepDialogue(&box, &input, MockFont);

        // When a page completes typing and waits for player prompt:
        // simulate pressing A on the next frame to advance or finish
        if (box.isWaitingPrompt()) {
            input.updateWithRaw(@backingInt(hal.joypad.Key.A));
        } else {
            input.updateWithRaw(0);
        }

        // If dialogue finished on this frame, loop ends
        if (status.dialogue_finished) {
            break;
        }
    }

    try std.testing.expect(box.isFinished());
    try std.testing.expect(box.isJustFinished());
    try std.testing.expect(total_frames > 0);
}

test "[TXT012: explicit newline character resets pen_x and advances pen_y]" {
    var mock_char: [512]u32 = std.mem.zeroes([512]u32);
    var layer = try TextLayer.init(null, .{
        .base_tile = 0,
        .line_spacing = 3,
        .mock_char_buffer = &mock_char,
        .window = .{
            .x_tiles = 0,
            .y_tiles = 0,
            .width_tiles = 10,
            .height_tiles = 4,
        },
    });

    const dot_bitmap = [_]u8{ 0x80, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 };
    const MockFont = struct {
        pub const line_height: u8 = 8;
        pub fn getGlyph(codepoint: u21) ?Glyph {
            if (codepoint == 'A') return .{
                .width = 8,
                .height = 8,
                .advance_x = 8,
                .offset_x = 0,
                .offset_y = 0,
                .bitmap = &dot_bitmap,
            };
            return null;
        }
    };

    layer.consumeStatus(.{ .new_char = "A\nA" }, MockFont);

    // First 'A' advances pen_x to 8, pen_y to 0.
    // '\n' resets pen_x to 0, advances pen_y to 8 + 3 = 11.
    // Second 'A' advances pen_x to 8, pen_y remains 11.
    try std.testing.expectEqual(@as(u16, 8), layer.pen_x);
    try std.testing.expectEqual(@as(u16, 11), layer.pen_y);
}

test "[TXT013: automated BgVramManager CBB/SBB/BgId allocation for TextLayer]" {
    var mgr = BgVramManager.init();
    var mock_screen: [1024]u16 = std.mem.zeroes([1024]u16);
    var mock_char: [512]u32 = std.mem.zeroes([512]u32);

    // Layer 1: automated allocation
    const layer1 = try TextLayer.init(&mgr, .{
        .mock_screen_buffer = &mock_screen,
        .mock_char_buffer = &mock_char,
        .window = .{ .width_tiles = 4, .height_tiles = 2 },
    });

    try std.testing.expectEqual(hal.display.BgId.bg0, layer1.bg_id);
    try std.testing.expectEqual(@as(u2, 0), layer1.charblock);
    try std.testing.expectEqual(@as(u5, 8), layer1.screenblock);
    try std.testing.expectEqual(@as(u2, 0), layer1.priority);

    // Verify manager state:
    // BG0 claimed
    try std.testing.expect(mgr.bg_occupied[0]);
    // Charblock 0 claimed (and SBB 0..7 marked occupied)
    try std.testing.expect(mgr.cbb_occupied[0]);
    for (0..8) |s| {
        try std.testing.expect(mgr.sbb_occupied[s]);
    }
    // Screenblock 8 claimed and mapped
    try std.testing.expect(mgr.sbb_occupied[8]);
    try std.testing.expect(mgr.sbb_map_occupied[8]);

    // Layer 2: automated allocation takes next available resources without conflict
    var mock_screen2: [1024]u16 = std.mem.zeroes([1024]u16);
    var mock_char2: [512]u32 = std.mem.zeroes([512]u32);
    const layer2 = try TextLayer.init(&mgr, .{
        .mock_screen_buffer = &mock_screen2,
        .mock_char_buffer = &mock_char2,
        .window = .{ .width_tiles = 4, .height_tiles = 2 },
    });

    try std.testing.expectEqual(hal.display.BgId.bg1, layer2.bg_id);
    try std.testing.expectEqual(@as(u2, 2), layer2.charblock);
    try std.testing.expectEqual(@as(u5, 9), layer2.screenblock);
    try std.testing.expectEqual(@as(u2, 1), layer2.priority);
}

test "[TXT014: manual placement override and conflict detection with BgVramManager]" {
    var mgr = BgVramManager.init();
    var mock_screen: [1024]u16 = std.mem.zeroes([1024]u16);
    var mock_char: [512]u32 = std.mem.zeroes([512]u32);

    // Explicit manual placement on BG2, charblock 2, screenblock 28
    const layer = try TextLayer.init(&mgr, .{
        .bg_id = .bg2,
        .priority = 3,
        .manual_placement = .{
            .charblock = 2,
            .screenblock = 28,
        },
        .mock_screen_buffer = &mock_screen,
        .mock_char_buffer = &mock_char,
    });

    try std.testing.expectEqual(hal.display.BgId.bg2, layer.bg_id);
    try std.testing.expectEqual(@as(u2, 2), layer.charblock);
    try std.testing.expectEqual(@as(u5, 28), layer.screenblock);
    try std.testing.expectEqual(@as(u2, 3), layer.priority);

    // Attempting to allocate another layer on the same manual screenblock should conflict
    var mock_screen2: [1024]u16 = std.mem.zeroes([1024]u16);
    try std.testing.expectError(error.Conflict, TextLayer.init(&mgr, .{
        .bg_id = .bg1,
        .manual_placement = .{
            .charblock = 1,
            .screenblock = 28, // Already occupied by layer
        },
        .mock_screen_buffer = &mock_screen2,
    }));

    // Attempting to allocate on already claimed bg2 should error
    try std.testing.expectError(error.Conflict, TextLayer.init(&mgr, .{
        .bg_id = .bg2,
        .manual_placement = .{
            .charblock = 1,
            .screenblock = 20,
        },
        .mock_screen_buffer = &mock_screen2,
    }));
}

test "[TXT015: validatePages and assertPagesFit compile-time bounds validation]" {
    const empty_bitmap = [_]u8{ 0, 0, 0, 0, 0, 0, 0, 0 };
    const full_bitmap = [_]u8{ 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF };
    const MockFont = struct {
        pub const line_height = 8;
        pub fn getGlyph(cp: u21) ?Glyph {
            if (cp == ' ') return .{
                .width = 4,
                .height = 8,
                .advance_x = 4,
                .offset_x = 0,
                .offset_y = 0,
                .bitmap = &empty_bitmap,
            };
            return .{
                .width = 8,
                .height = 8,
                .advance_x = 8,
                .offset_x = 0,
                .offset_y = 0,
                .bitmap = &full_bitmap,
            };
        }
    };

    // Window: 4x3 tiles => 32x24 pixels.
    // Line height: 8, line_spacing: 2 => step = 10px.
    // Max width: 32px (at most 4 chars of 8px width).
    // Max height: 24px (Line 0: 0..8, Line 1: 10..18 <= 24; Line 2: 20..28 > 24 => at most 2 lines).
    const window = TextWindow{ .width_tiles = 4, .height_tiles = 3 };

    // Case 1: Valid pages
    const valid_pages = [_][]const u8{
        "1234\nABCD",
        "OK",
    };
    const valid_res = validatePages(&valid_pages, MockFont, window, 2);
    try std.testing.expectEqual(PageFitStatus.ok, valid_res.status);

    // Verify comptime assertPagesFit passes on valid pages
    assertPagesFit(&valid_pages, MockFont, window, 2);

    // Case 2: Line width overflow (page 0 line 0 has 5 chars = 40px > 32px)
    const wide_pages = [_][]const u8{
        "12345",
    };
    const wide_res = validatePages(&wide_pages, MockFont, window, 2);
    try std.testing.expectEqual(PageFitStatus.line_width_overflow, wide_res.status);
    try std.testing.expectEqual(@as(usize, 0), wide_res.overflow_page);
    try std.testing.expectEqual(@as(usize, 0), wide_res.overflow_line);
    try std.testing.expectEqual(@as(u16, 40), wide_res.actual_pixels);
    try std.testing.expectEqual(@as(u16, 32), wide_res.limit_pixels);

    // Case 3: Line width overflow on second line (page 0 line 1 has 5 chars)
    const wide_line1_pages = [_][]const u8{
        "1234\n12345",
    };
    const wide_line1_res = validatePages(&wide_line1_pages, MockFont, window, 2);
    try std.testing.expectEqual(PageFitStatus.line_width_overflow, wide_line1_res.status);
    try std.testing.expectEqual(@as(usize, 0), wide_line1_res.overflow_page);
    try std.testing.expectEqual(@as(usize, 1), wide_line1_res.overflow_line);
    try std.testing.expectEqual(@as(u16, 40), wide_line1_res.actual_pixels);
    try std.testing.expectEqual(@as(u16, 32), wide_line1_res.limit_pixels);

    // Case 4: Page height overflow (3 lines requires 28px > 24px)
    const tall_pages = [_][]const u8{
        "1\n2\n3",
    };
    const tall_res = validatePages(&tall_pages, MockFont, window, 2);
    try std.testing.expectEqual(PageFitStatus.page_height_overflow, tall_res.status);
    try std.testing.expectEqual(@as(usize, 0), tall_res.overflow_page);
    try std.testing.expectEqual(@as(u16, 28), tall_res.actual_pixels);
    try std.testing.expectEqual(@as(u16, 24), tall_res.limit_pixels);

    // Case 5: Overflow on later page (page 0 fits, page 1 overflows height)
    const multi_pages = [_][]const u8{
        "1234\nABCD",
        "A\nB\nC",
    };
    const multi_res = validatePages(&multi_pages, MockFont, window, 2);
    try std.testing.expectEqual(PageFitStatus.page_height_overflow, multi_res.status);
    try std.testing.expectEqual(@as(usize, 1), multi_res.overflow_page);
}

test "[TXT016: TextLayer.setPalette updates background palette colors]" {
    var mock_pal: [256]u16 = @splat(0);
    var layer = try TextLayer.init(null, .{
        .palette_bank = 4,
        .mock_palette_buffer = &mock_pal,
        .mock_screen_buffer = &[_]u16{},
    });

    const colors = [_]Color{
        Color.fromBgr555(0x1234),
        Color.fromBgr555(0x5678),
    };
    layer.setPalette(&colors);

    // Bank 4 starts at index 64 (4 * 16)
    try std.testing.expectEqual(@as(u16, 0x1234), mock_pal[64]);
    try std.testing.expectEqual(@as(u16, 0x5678), mock_pal[65]);
}
