const std = @import("std");
const hal = @import("zamgba-hal");
const tilemap = @import("tilemap.zig");
const dialogue_mod = @import("dialogue.zig");
const DialogueBox = dialogue_mod.DialogueBox;
const DialogueUpdateStatus = dialogue_mod.DialogueUpdateStatus;
const InputState = @import("input.zig").InputState;
const font_mod = @import("gfx2d/font.zig");
pub const Glyph = font_mod.Glyph;
const ScreenEntry = tilemap.ScreenEntry;
const Tile4bpp = tilemap.Tile4bpp;

/// 2D tile coordinate cursor within a 32x32 background screenblock.
pub const Cursor = struct {
    x: u5 = 0,
    y: u5 = 0,
};

/// Bounding rectangle in 8x8 tile units for Mode 0 dynamic text rasterization.
pub const TextWindow = struct {
    tile_x: u5 = 2,
    tile_y: u5 = 15,
    tile_w: u5 = 26,
    tile_h: u5 = 4,

    pub inline fn pixelWidth(self: TextWindow) u16 {
        return @as(u16, self.tile_w) * 8;
    }

    pub inline fn pixelHeight(self: TextWindow) u16 {
        return @as(u16, self.tile_h) * 8;
    }

    pub inline fn tileCount(self: TextWindow) u16 {
        return @as(u16, self.tile_w) * @as(u16, self.tile_h);
    }
};

/// Configuration options for Mode 0 background text layer.
pub const TextLayerOptions = struct {
    bg_id: hal.display.BgId = .bg0,
    priority: u2 = 0,
    charblock: u2 = 0,
    screenblock: u5 = 28,
    palette_bank: u4 = 0,
    base_tile: u10 = 0,
    line_spacing: u8 = 2,
    window: TextWindow = .{},
    start_col: u5 = 0,
    max_col: u5 = 30,
    /// Optional mock screenbuffer (1024 u16 entries) for testing on host without hardware MMIO.
    mock_screen_buffer: ?[]u16 = null,
    /// Optional mock charbuffer (words) for testing tile expansion.
    mock_char_buffer: ?[]u32 = null,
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
    options: TextLayerOptions,
    cursor: Cursor = .{},
    start_col: u5,
    max_col: u5,
    palette_bank: u4,
    base_tile: u10,
    line_spacing: u8,
    window: TextWindow,
    pen_x: u16 = 0,
    pen_y: u16 = 0,
    screen_buffer: ?[]u16 = null,
    char_buffer: ?[]u32 = null,

    pub fn init(options: TextLayerOptions) TextLayer {
        const layer = TextLayer{
            .options = options,
            .cursor = .{ .x = options.start_col, .y = 0 },
            .start_col = options.start_col,
            .max_col = options.max_col,
            .palette_bank = options.palette_bank,
            .base_tile = options.base_tile,
            .line_spacing = options.line_spacing,
            .window = options.window,
            .screen_buffer = options.mock_screen_buffer,
            .char_buffer = options.mock_char_buffer,
        };

        if (hal.specs.is_gba_target) {
            hal.display.setBgControl(options.bg_id, .{
                .priority = options.priority,
                .charblock = options.charblock,
                .screenblock = options.screenblock,
                .is_8bpp = false,
                .size = .size_32x32,
            });
            hal.display.enableBgLayer(options.bg_id);
            hal.display.writeRegister();
        }

        return layer;
    }

    /// Pre-maps Screenblock cells within TextWindow to sequential tile indices starting from base_tile.
    pub fn initWindow(self: *TextLayer) void {
        for (0..self.window.tile_h) |ty| {
            for (0..self.window.tile_w) |tx| {
                const tile_idx: u10 = @intCast(self.base_tile + ty * self.window.tile_w + tx);
                const sx: u5 = @intCast(self.window.tile_x + tx);
                const sy: u5 = @intCast(self.window.tile_y + ty);
                self.writeScreenEntry(sx, sy, .{
                    .tile_index = tile_idx,
                    .palette_bank = self.palette_bank,
                });
            }
        }
    }

    /// Clears 4bpp Charblock tile memory for all tiles inside TextWindow, and resets pen coordinates.
    pub fn clearWindow(self: *TextLayer) void {
        const tile_count = @as(usize, self.window.tile_w) * @as(usize, self.window.tile_h);
        const start_word = @as(usize, self.base_tile) * 8;
        const total_words = tile_count * 8;
        if (self.char_buffer) |buf| {
            if (start_word + total_words <= buf.len) {
                @memset(buf[start_word .. start_word + total_words], 0);
            }
        } else if (hal.specs.is_gba_target) {
            const ptr = hal.display.getCharblockPtr(self.options.charblock);
            for (0..total_words) |i| {
                ptr[start_word + i] = 0;
            }
        }
        self.pen_x = 0;
        self.pen_y = 0;
    }

    fn drawSubTilePixel(self: *TextLayer, px: i32, py: i32) void {
        const max_w_px = @as(i32, self.window.tile_w) * 8;
        const max_h_px = @as(i32, self.window.tile_h) * 8;
        if (px < 0 or px >= max_w_px or py < 0 or py >= max_h_px) return;

        const tile_col = @as(usize, @intCast(px)) / 8;
        const tile_row = @as(usize, @intCast(py)) / 8;
        const tile_in_window = tile_row * self.window.tile_w + tile_col;
        const tile_idx = self.base_tile + tile_in_window;
        const pixel_x_in_tile: u5 = @intCast(@as(usize, @intCast(px)) % 8);
        const pixel_y_in_tile = @as(usize, @intCast(py)) % 8;
        const word_idx = tile_idx * 8 + pixel_y_in_tile;
        const pixel_mask: u32 = @as(u32, 1) << (pixel_x_in_tile * 4);

        if (self.char_buffer) |buf| {
            if (word_idx < buf.len) buf[word_idx] |= pixel_mask;
        } else if (hal.specs.is_gba_target) {
            hal.display.getCharblockPtr(self.options.charblock)[word_idx] |= pixel_mask;
        }
    }

    /// Blits a 1bpp glyph bitmap into the 4bpp tile buffer at sub-tile pen pixel coordinates.
    pub fn bltGlyph(self: *TextLayer, pen_x: u16, pen_y: u16, glyph: Glyph) void {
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
    pub fn consumeStatus(self: *TextLayer, status: DialogueUpdateStatus, comptime Font: type) void {
        if (status.new_char.len == 0) return;
        const max_w: u16 = @as(u16, self.window.tile_w) * 8;
        const view = std.unicode.Utf8View.init(status.new_char) catch return;
        var iter = view.iterator();
        while (iter.nextCodepoint()) |codepoint| {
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

    pub fn setCursor(self: *TextLayer, x: u5, y: u5) void {
        self.cursor = .{ .x = x, .y = y };
    }

    pub fn getCursor(self: *const TextLayer) Cursor {
        return self.cursor;
    }

    pub fn setStartCol(self: *TextLayer, col: u5) void {
        self.start_col = col;
    }

    pub fn setMaxCol(self: *TextLayer, col: u5) void {
        self.max_col = col;
    }

    pub fn setPaletteBank(self: *TextLayer, bank: u4) void {
        self.palette_bank = bank;
    }

    pub fn clear(self: *TextLayer) void {
        if (self.screen_buffer) |buf| {
            @memset(buf, 0);
        } else if (hal.specs.is_gba_target) {
            const ptr = hal.display.getScreenblockPtr(self.options.screenblock);
            for (0..1024) |i| {
                ptr[i] = 0;
            }
        }
    }

    pub fn writeScreenEntry(self: *TextLayer, x: u5, y: u5, entry: ScreenEntry) void {
        const idx = @as(usize, y) * 32 + @as(usize, x);
        if (self.screen_buffer) |buf| {
            buf[idx] = entry.raw();
        } else if (hal.specs.is_gba_target) {
            hal.display.getScreenblockPtr(self.options.screenblock)[idx] = entry.raw();
        }
    }

    pub fn getScreenEntry(self: *const TextLayer, x: u5, y: u5) ScreenEntry {
        const idx = @as(usize, y) * 32 + @as(usize, x);
        if (self.screen_buffer) |buf| {
            return ScreenEntry.fromRaw(buf[idx]);
        } else if (hal.specs.is_gba_target) {
            return ScreenEntry.fromRaw(hal.display.getScreenblockPtr(self.options.screenblock)[idx]);
        }
        return .{};
    }

    pub fn writeChar(self: *TextLayer, char_code: u8, base_tile: u10) void {
        if (char_code == '\n') {
            self.cursor.x = self.start_col;
            self.cursor.y +%= 1;
            return;
        }

        const tile_offset: u10 = if (char_code >= 32) @as(u10, char_code - 32) else 0;
        const tile_idx = base_tile + tile_offset;
        self.writeScreenEntry(self.cursor.x, self.cursor.y, .{
            .tile_index = tile_idx,
            .palette_bank = self.palette_bank,
        });

        self.cursor.x +%= 1;
        if (self.cursor.x >= self.max_col) {
            self.cursor.x = self.start_col;
            self.cursor.y +%= 1;
        }
    }

    pub fn writeText(self: *TextLayer, text: []const u8, base_tile: u10) void {
        for (text) |b| {
            self.writeChar(b, base_tile);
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

test "[TXT003: map (tile_x, tile_y) to 32x32 screenblock index and write ScreenEntry]" {
    var mock_screen: [1024]u16 = std.mem.zeroes([1024]u16);
    var layer = TextLayer.init(.{
        .mock_screen_buffer = &mock_screen,
        .palette_bank = 2,
    });

    const entry: ScreenEntry = .{
        .tile_index = 42,
        .palette_bank = 2,
    };

    // Write at (5, 3) => index = 3 * 32 + 5 = 101
    layer.writeScreenEntry(5, 3, entry);
    try std.testing.expectEqual(entry.raw(), mock_screen[101]);

    const read_back = layer.getScreenEntry(5, 3);
    try std.testing.expectEqual(entry.tile_index, read_back.tile_index);
    try std.testing.expectEqual(entry.palette_bank, read_back.palette_bank);
}

test "[TXT004: cursor advance, newline handling, and boundary wrapping]" {
    var mock_screen: [1024]u16 = std.mem.zeroes([1024]u16);
    var layer = TextLayer.init(.{
        .start_col = 2,
        .max_col = 5,
        .mock_screen_buffer = &mock_screen,
    });

    // Initial cursor should start at start_col
    try std.testing.expectEqual(@as(u5, 2), layer.getCursor().x);
    try std.testing.expectEqual(@as(u5, 0), layer.getCursor().y);

    // Writing a single char advances x
    layer.writeChar('A', 10);
    try std.testing.expectEqual(@as(u5, 3), layer.getCursor().x);
    try std.testing.expectEqual(@as(u5, 0), layer.getCursor().y);

    // Newline resets x to start_col and increments y
    layer.writeChar('\n', 10);
    try std.testing.expectEqual(@as(u5, 2), layer.getCursor().x);
    try std.testing.expectEqual(@as(u5, 1), layer.getCursor().y);

    // Writing until max_col (5) triggers wrapping to next line at start_col
    layer.writeChar('B', 10); // at x=2 -> now 3
    layer.writeChar('C', 10); // at x=3 -> now 4
    layer.writeChar('D', 10); // at x=4 -> now 5 (reaches max_col) -> wraps to (start_col=2, y=2)
    try std.testing.expectEqual(@as(u5, 2), layer.getCursor().x);
    try std.testing.expectEqual(@as(u5, 2), layer.getCursor().y);
}

test "[TXT005: clear screenblock buffer with empty screen entries]" {
    var mock_screen: [1024]u16 = @as([1024]u16, @splat(0xFFFF));
    var layer = TextLayer.init(.{
        .mock_screen_buffer = &mock_screen,
    });

    layer.clear();

    for (mock_screen) |entry| {
        try std.testing.expectEqual(@as(u16, 0), entry);
    }
}

test "[TXT006: stream ASCII text into mock screenbuffer and advance cursor]" {
    var mock_screen: [1024]u16 = std.mem.zeroes([1024]u16);
    var layer = TextLayer.init(.{
        .start_col = 0,
        .max_col = 30,
        .palette_bank = 1,
        .mock_screen_buffer = &mock_screen,
    });

    // Write "HI\nZ" with base_tile = 100
    // ASCII 'H' = 72, 'I' = 73, 'Z' = 90
    // Using base_tile + (char_code - 32)
    layer.writeText("HI\nZ", 100);

    // 'H' at (0, 0) => index 0
    const entry_h = layer.getScreenEntry(0, 0);
    try std.testing.expectEqual(@as(u10, 100 + ('H' - 32)), entry_h.tile_index);
    try std.testing.expectEqual(@as(u4, 1), entry_h.palette_bank);

    // 'I' at (1, 0) => index 1
    const entry_i = layer.getScreenEntry(1, 0);
    try std.testing.expectEqual(@as(u10, 100 + ('I' - 32)), entry_i.tile_index);

    // 'Z' at (0, 1) => index 32
    const entry_z = layer.getScreenEntry(0, 1);
    try std.testing.expectEqual(@as(u10, 100 + ('Z' - 32)), entry_z.tile_index);

    // Cursor should now be at (1, 1)
    try std.testing.expectEqual(@as(u5, 1), layer.getCursor().x);
    try std.testing.expectEqual(@as(u5, 1), layer.getCursor().y);
}

test "[TXT007: initWindow maps screenblock entries to sequential Charblock tile indices]" {
    var mock_screen: [1024]u16 = std.mem.zeroes([1024]u16);
    var layer = TextLayer.init(.{
        .mock_screen_buffer = &mock_screen,
        .base_tile = 64,
        .palette_bank = 3,
        .window = .{
            .tile_x = 2,
            .tile_y = 4,
            .tile_w = 4,
            .tile_h = 2,
        },
    });

    layer.initWindow();

    // TextWindow is 4x2 = 8 tiles starting at base_tile 64
    for (0..2) |ty| {
        for (0..4) |tx| {
            const entry = layer.getScreenEntry(@intCast(2 + tx), @intCast(4 + ty));
            const expected_tile: u10 = @intCast(64 + ty * 4 + tx);
            try std.testing.expectEqual(expected_tile, entry.tile_index);
            try std.testing.expectEqual(@as(u4, 3), entry.palette_bank);
        }
    }

    // Outside the window should remain empty
    try std.testing.expectEqual(@as(u10, 0), layer.getScreenEntry(0, 0).tile_index);
}

test "[TXT008: bltGlyph soft-rasterizes 1bpp glyph across 8x8 tile boundaries into 4bpp Charblock]" {
    // 8 tiles allocated in window: 4x2 tiles = 8 tiles * 8 words per tile = 64 words
    var mock_char: [512]u32 = std.mem.zeroes([512]u32);
    var layer = TextLayer.init(.{
        .base_tile = 0,
        .mock_char_buffer = &mock_char,
        .window = .{
            .tile_x = 0,
            .tile_y = 0,
            .tile_w = 4,
            .tile_h = 2,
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
    var layer = TextLayer.init(.{
        .base_tile = 0,
        .line_spacing = 2,
        .mock_char_buffer = &mock_char,
        .window = .{
            .tile_x = 0,
            .tile_y = 0,
            .tile_w = 2, // width = 16 pixels
            .tile_h = 4, // height = 32 pixels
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
    var layer = TextLayer.init(.{
        .base_tile = 0,
        .mock_char_buffer = &mock_char,
        .window = .{
            .tile_x = 0,
            .tile_y = 0,
            .tile_w = 4,
            .tile_h = 2,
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
    var layer = TextLayer.init(.{
        .base_tile = 0,
        .mock_char_buffer = &mock_char,
        .window = .{
            .tile_x = 0,
            .tile_y = 0,
            .tile_w = 4,
            .tile_h = 2,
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
