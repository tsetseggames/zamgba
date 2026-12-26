const std = @import("std");
const bdf = @import("bdf.zig");

/// Intermediate representation of a packed 1bpp glyph.
///
/// Mapping from BdfGlyph:
/// | Glyph1bpp Field  | Source in BdfGlyph          | Purpose                                                    |
/// | :--------------- | :-------------------------- | :--------------------------------------------------------- |
/// | codepoint: u21   | bdf_glyph.codepoint         | Unicode scalar value (U+0000..U+10FFFF)                    |
/// | width: u8        | bdf_glyph.bbx.width         | Effective pixel bounding box width                         |
/// | height: u8       | bdf_glyph.bbx.height        | Effective pixel bounding box height                        |
/// | advance_x: u8    | @intCast(bdf_glyph.dwidth_x)| Horizontal pen advance distance (in pixels)                |
/// | offset_x: i8     | bdf_glyph.bbx.x_offset      | Horizontal offset relative to pen origin                   |
/// | offset_y: i8     | bdf_glyph.bbx.y_offset      | Vertical baseline offset (positive = above, negative = below)|
/// | bitmap: []const u8| packed from hex_rows       | Row-aligned 1bpp binary bitstream                          |
///
/// Note on omitting `advance_y` (corresponding to BDF `dwidth_y`):
/// In horizontal typography (the standard for all GBA UI and dialogue), `dwidth_y` is identically 0.
/// Multiline flow and line wrapping are managed globally by the font/renderer (e.g., `line_height`),
/// not on a per-glyph basis. Omitting `advance_y` saves 1 to 3 KB of ROM space across CJK character sets
/// and eliminates structure alignment padding on the 32-bit ARM7TDMI bus.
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
};

pub fn bytesPerRow(width: u8) usize {
    return @divCeil(@as(usize, width), 8);
}

pub fn bitmapSize(width: u8, height: u8) usize {
    return bytesPerRow(width) * @as(usize, height);
}

fn parseHexByte(high: u8, low: u8) PackError!u8 {
    const h = std.fmt.charToDigit(high, 16) catch return error.InvalidHexCharacter;
    const l = std.fmt.charToDigit(low, 16) catch return error.InvalidHexCharacter;
    return (@as(u8, h) << 4) | @as(u8, l);
}

pub fn packGlyph(allocator: std.mem.Allocator, bdf_glyph: bdf.BdfGlyph) (PackError || std.mem.Allocator.Error)!Glyph1bpp {
    if (bdf_glyph.hex_rows.len != bdf_glyph.bbx.height) {
        return error.MismatchedRowCount;
    }

    const row_bytes = bytesPerRow(bdf_glyph.bbx.width);
    const expected_hex_len = row_bytes * 2;
    const total_size = bitmapSize(bdf_glyph.bbx.width, bdf_glyph.bbx.height);

    const buf = try allocator.alloc(u8, total_size);
    errdefer allocator.free(buf);

    var offset: usize = 0;
    for (bdf_glyph.hex_rows) |row| {
        if (row.len != expected_hex_len) {
            return error.InvalidHexLength;
        }
        var i: usize = 0;
        while (i < expected_hex_len) : (i += 2) {
            buf[offset] = try parseHexByte(row[i], row[i + 1]);
            offset += 1;
        }
    }

    const screen_offset_y = bdf_glyph.font_ascent - (@as(i16, bdf_glyph.bbx.y_offset) + @as(i16, bdf_glyph.bbx.height));

    return Glyph1bpp{
        .codepoint = bdf_glyph.codepoint,
        .width = bdf_glyph.bbx.width,
        .height = bdf_glyph.bbx.height,
        .advance_x = @intCast(bdf_glyph.dwidth_x),
        .offset_x = bdf_glyph.bbx.x_offset,
        .offset_y = @intCast(screen_offset_y),
        .bitmap = buf,
    };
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

test "[PCK006: reject invalid hex length or non-hex characters]" {
    // Odd or incorrect hex length for 8x8 (expected 2 hex chars per row)
    const odd_hex_rows = [_][]const u8{
        "1", "3C", "66", "7E", "66", "66", "66", "00",
    };
    const bdf_odd = bdf.BdfGlyph{
        .name = "odd",
        .codepoint = 65,
        .dwidth_x = 8,
        .dwidth_y = 0,
        .bbx = .{ .width = 8, .height = 8, .x_offset = 0, .y_offset = 0 },
        .hex_rows = &odd_hex_rows,
    };
    try std.testing.expectError(error.InvalidHexLength, packGlyph(std.testing.allocator, bdf_odd));

    // Non-hex character
    const bad_hex_rows = [_][]const u8{
        "1Z", "3C", "66", "7E", "66", "66", "66", "00",
    };
    const bdf_bad = bdf.BdfGlyph{
        .name = "bad",
        .codepoint = 65,
        .dwidth_x = 8,
        .dwidth_y = 0,
        .bbx = .{ .width = 8, .height = 8, .x_offset = 0, .y_offset = 0 },
        .hex_rows = &bad_hex_rows,
    };
    try std.testing.expectError(error.InvalidHexCharacter, packGlyph(std.testing.allocator, bdf_bad));
}

test "[PCK007: calculate adaptive screen_offset_y from font ascent and glyph bounding box]" {
    const font_ascent: i16 = 13;

    // 'A': h=9, y_offset=0 -> screen_offset_y = 13 - (0 + 9) = 4
    const hex_a_upper = [_][]const u8{ "00", "00", "00", "00", "00", "00", "00", "00", "00" };
    const glyph_a_upper = bdf.BdfGlyph{
        .name = "A",
        .codepoint = 'A',
        .dwidth_x = 8,
        .dwidth_y = 0,
        .bbx = .{ .width = 8, .height = 9, .x_offset = 0, .y_offset = 0 },
        .font_ascent = font_ascent,
        .hex_rows = &hex_a_upper,
    };
    var packed_a_upper = try packGlyph(std.testing.allocator, glyph_a_upper);
    defer packed_a_upper.deinit(std.testing.allocator);
    try std.testing.expectEqual(@as(i8, 4), packed_a_upper.offset_y);

    // 'a': h=6, y_offset=0 -> screen_offset_y = 13 - (0 + 6) = 7
    const hex_a_lower = [_][]const u8{ "00", "00", "00", "00", "00", "00" };
    const glyph_a_lower = bdf.BdfGlyph{
        .name = "a",
        .codepoint = 'a',
        .dwidth_x = 8,
        .dwidth_y = 0,
        .bbx = .{ .width = 8, .height = 6, .x_offset = 0, .y_offset = 0 },
        .font_ascent = font_ascent,
        .hex_rows = &hex_a_lower,
    };
    var packed_a_lower = try packGlyph(std.testing.allocator, glyph_a_lower);
    defer packed_a_lower.deinit(std.testing.allocator);
    try std.testing.expectEqual(@as(i8, 7), packed_a_lower.offset_y);

    // 'g': h=8, y_offset=-2 -> screen_offset_y = 13 - (-2 + 8) = 7
    const hex_g_lower = [_][]const u8{ "00", "00", "00", "00", "00", "00", "00", "00" };
    const glyph_g_lower = bdf.BdfGlyph{
        .name = "g",
        .codepoint = 'g',
        .dwidth_x = 8,
        .dwidth_y = 0,
        .bbx = .{ .width = 8, .height = 8, .x_offset = 0, .y_offset = -2 },
        .font_ascent = font_ascent,
        .hex_rows = &hex_g_lower,
    };
    var packed_g_lower = try packGlyph(std.testing.allocator, glyph_g_lower);
    defer packed_g_lower.deinit(std.testing.allocator);
    try std.testing.expectEqual(@as(i8, 7), packed_g_lower.offset_y);

    // '.': h=1, y_offset=0 -> screen_offset_y = 13 - (0 + 1) = 12
    const hex_period = [_][]const u8{"00"};
    const glyph_period = bdf.BdfGlyph{
        .name = "period",
        .codepoint = '.',
        .dwidth_x = 8,
        .dwidth_y = 0,
        .bbx = .{ .width = 8, .height = 1, .x_offset = 0, .y_offset = 0 },
        .font_ascent = font_ascent,
        .hex_rows = &hex_period,
    };
    var packed_period = try packGlyph(std.testing.allocator, glyph_period);
    defer packed_period.deinit(std.testing.allocator);
    try std.testing.expectEqual(@as(i8, 12), packed_period.offset_y);
}
