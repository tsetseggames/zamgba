const std = @import("std");
const hal = @import("zamgba-hal");
const tilemap = @import("tilemap.zig");
const ScreenEntry = tilemap.ScreenEntry;
const Tile4bpp = tilemap.Tile4bpp;

/// 2D tile coordinate cursor within a 32x32 background screenblock.
pub const Cursor = struct {
    x: u5 = 0,
    y: u5 = 0,
};

/// Configuration options for Mode 0 background text layer.
pub const TextLayerOptions = struct {
    bg_id: hal.display.BgId = .bg0,
    priority: u2 = 0,
    charblock: u2 = 0,
    screenblock: u5 = 28,
    palette_bank: u4 = 0,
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
    screen_buffer: ?[]u16 = null,
    char_buffer: ?[]u32 = null,

    pub fn init(options: TextLayerOptions) TextLayer {
        const layer = TextLayer{
            .options = options,
            .cursor = .{ .x = options.start_col, .y = 0 },
            .start_col = options.start_col,
            .max_col = options.max_col,
            .palette_bank = options.palette_bank,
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
