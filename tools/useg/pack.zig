const std = @import("std");
const bdf = @import("bdf.zig");

pub const Glyph1bpp = struct {
    codepoint: u21,
    width: u8,
    height: u8,
    advance_x: u8,
    offset_x: i8,
    offset_y: i8,
    bitmap: []const u8,

    pub fn deinit(self: *Glyph1bpp, allocator: std.mem.Allocator) void {
        allocator.free(self.bitmap);
    }
};

pub const PackError = error{
    MismatchedRowCount,
    InvalidHexLength,
    InvalidHexCharacter,
    Unimplemented,
};

pub fn bytesPerRow(width: u8) usize {
    return (@as(usize, width) + 7) / 8;
}

pub fn bitmapSize(width: u8, height: u8) usize {
    return bytesPerRow(width) * @as(usize, height);
}

pub fn packGlyph(allocator: std.mem.Allocator, bdf_glyph: bdf.BdfGlyph) !Glyph1bpp {
    _ = allocator;
    _ = bdf_glyph;
    return error.Unimplemented;
}

// ============================================================================
// Unit Tests (TDD Red)
// ============================================================================

test "[PCK001: calculate row bytes and bitmap size for 8x8, 12x12, 16x16 glyphs]" {
    // 8x8: 1 byte per row, 8 bytes total
    try std.testing.expectEqual(@as(usize, 1), bytesPerRow(8));
    try std.testing.expectEqual(@as(usize, 8), bitmapSize(8, 8));

    // 12x12: 2 bytes per row, 24 bytes total
    try std.testing.expectEqual(@as(usize, 2), bytesPerRow(12));
    try std.testing.expectEqual(@as(usize, 24), bitmapSize(12, 12));

    // 16x16: 2 bytes per row, 32 bytes total
    try std.testing.expectEqual(@as(usize, 2), bytesPerRow(16));
    try std.testing.expectEqual(@as(usize, 32), bitmapSize(16, 16));

    // 10x10: 2 bytes per row, 20 bytes total
    try std.testing.expectEqual(@as(usize, 2), bytesPerRow(10));
    try std.testing.expectEqual(@as(usize, 20), bitmapSize(10, 10));

    // 5x7: 1 byte per row, 7 bytes total
    try std.testing.expectEqual(@as(usize, 1), bytesPerRow(5));
    try std.testing.expectEqual(@as(usize, 7), bitmapSize(5, 7));
}

test "[PCK002: pack 8x8 glyph hex bitmap to 1bpp row-aligned byte stream]" {
    const hex_rows = [_][]const u8{
        "18", // 00011000
        "3C", // 00111100
        "66", // 01100110
        "7E", // 01111110
        "66", // 01100110
        "66", // 01100110
        "66", // 01100110
        "00", // 00000000
    };

    const bdf_glyph = bdf.BdfGlyph{
        .name = "A",
        .codepoint = 65,
        .dwidth_x = 8,
        .dwidth_y = 0,
        .bbx = .{ .width = 8, .height = 8, .x_offset = 0, .y_offset = 0 },
        .hex_rows = &hex_rows,
    };

    var glyph = try packGlyph(std.testing.allocator, bdf_glyph);
    defer glyph.deinit(std.testing.allocator);

    try std.testing.expectEqual('A', glyph.codepoint);
    try std.testing.expectEqual(@as(u8, 8), glyph.width);
    try std.testing.expectEqual(@as(u8, 8), glyph.height);
    try std.testing.expectEqual(@as(u8, 8), glyph.advance_x);
    try std.testing.expectEqual(@as(usize, 8), glyph.bitmap.len);

    const expected_bytes = [_]u8{ 0x18, 0x3C, 0x66, 0x7E, 0x66, 0x66, 0x66, 0x00 };
    try std.testing.expectEqualSlices(u8, &expected_bytes, glyph.bitmap);
}

test "[PCK003: pack 12x12 glyph with padding bits at end of each row]" {
    // 12-bit wide bitmap: 0x07C0 in hex = 0000 0111 1100 0000
    // MSB first: Byte 0 = 0x07, Byte 1 = 0xC0
    const hex_rows = [_][]const u8{
        "0000", "0000", "07C0", "0C60",
        "1830", "1830", "1FE0", "1830",
        "1830", "1830", "0000", "0000",
    };

    const bdf_glyph = bdf.BdfGlyph{
        .name = "A_12px",
        .codepoint = 65,
        .dwidth_x = 12,
        .dwidth_y = 0,
        .bbx = .{ .width = 12, .height = 12, .x_offset = 0, .y_offset = 0 },
        .hex_rows = &hex_rows,
    };

    var glyph = try packGlyph(std.testing.allocator, bdf_glyph);
    defer glyph.deinit(std.testing.allocator);

    try std.testing.expectEqual(@as(usize, 24), glyph.bitmap.len);
    // Row 2 is 0x07C0 -> byte 4 = 0x07, byte 5 = 0xC0
    try std.testing.expectEqual(@as(u8, 0x07), glyph.bitmap[4]);
    try std.testing.expectEqual(@as(u8, 0xC0), glyph.bitmap[5]);
}

test "[PCK004: pack 16x16 glyph row-aligned MSB-first]" {
    const hex_rows = [_][]const u8{
        "0000", "0100", "0100", "0100",
        "3FF8", "0100", "0100", "0100",
        "0100", "0100", "0100", "0100",
        "0100", "0100", "0500", "0200",
    };

    const bdf_glyph = bdf.BdfGlyph{
        .name = "cjk_shi",
        .codepoint = '十', // 0x5341
        .dwidth_x = 16,
        .dwidth_y = 0,
        .bbx = .{ .width = 16, .height = 16, .x_offset = 0, .y_offset = 0 },
        .hex_rows = &hex_rows,
    };

    var glyph = try packGlyph(std.testing.allocator, bdf_glyph);
    defer glyph.deinit(std.testing.allocator);

    try std.testing.expectEqual(@as(usize, 32), glyph.bitmap.len);
    try std.testing.expectEqual('十', glyph.codepoint);
    var utf8_buf: [4]u8 = undefined;
    const utf8_len = try std.unicode.utf8Encode(glyph.codepoint, &utf8_buf);
    try std.testing.expectEqualStrings("十", utf8_buf[0..utf8_len]);
    // Row 4 is 0x3FF8 -> byte 8 = 0x3F, byte 9 = 0xF8
    try std.testing.expectEqual(@as(u8, 0x3F), glyph.bitmap[8]);
    try std.testing.expectEqual(@as(u8, 0xF8), glyph.bitmap[9]);
}

test "[PCK005: reject empty or dimension-mismatched hex bitmap rows]" {
    const hex_rows = [_][]const u8{
        "18", "3C", "66", // only 3 rows instead of 8
    };

    const bdf_glyph = bdf.BdfGlyph{
        .name = "broken",
        .codepoint = 65,
        .dwidth_x = 8,
        .dwidth_y = 0,
        .bbx = .{ .width = 8, .height = 8, .x_offset = 0, .y_offset = 0 },
        .hex_rows = &hex_rows,
    };

    try std.testing.expectError(error.MismatchedRowCount, packGlyph(std.testing.allocator, bdf_glyph));
}
