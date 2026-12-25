const std = @import("std");

pub const BoundingBox = struct {
    width: u8,
    height: u8,
    x_offset: i8,
    y_offset: i8,
};

pub const BdfGlyph = struct {
    name: []const u8,
    codepoint: u21,
    dwidth_x: i16,
    dwidth_y: i16,
    bbx: BoundingBox,
    hex_rows: []const []const u8,
};

pub const BdfFont = struct {
    name: []const u8,
    bbx: BoundingBox,
    default_char: ?u21,
    glyphs: []const BdfGlyph,
    arena: std.heap.ArenaAllocator,

    pub fn deinit(self: *BdfFont) void {
        self.arena.deinit();
    }
};

pub const BdfError = error{
    InvalidBdfHeader,
    MissingBoundingBox,
    MissingEndFont,
    MalformedGlyph,
    InvalidHexRow,
    InvalidEncoding,
    Unimplemented,
};

pub fn parse(allocator: std.mem.Allocator, content: []const u8) !BdfFont {
    _ = allocator;
    _ = content;
    return error.Unimplemented;
}

// ============================================================================
// Unit Tests (TDD Red)
// ============================================================================

test "[BDF001: parse valid standard BDF font header and global bounding box]" {
    const sample_bdf =
        \\STARTFONT 2.1
        \\FONT -Test-Ark-Medium-R-Normal--12-120-75-75-C-120-ISO10646-1
        \\SIZE 12 75 75
        \\FONTBOUNDINGBOX 12 12 0 -2
        \\CHARS 1
        \\STARTCHAR A
        \\ENCODING 65
        \\SWIDTH 500 0
        \\DWIDTH 12 0
        \\BBX 12 12 0 -2
        \\BITMAP
        \\0000
        \\0000
        \\07C0
        \\0C60
        \\1830
        \\1830
        \\1FE0
        \\1830
        \\1830
        \\1830
        \\0000
        \\0000
        \\ENDCHAR
        \\ENDFONT
    ;

    var font = try parse(std.testing.allocator, sample_bdf);
    defer font.deinit();

    try std.testing.expectEqualStrings("-Test-Ark-Medium-R-Normal--12-120-75-75-C-120-ISO10646-1", font.name);
    try std.testing.expectEqual(@as(u8, 12), font.bbx.width);
    try std.testing.expectEqual(@as(u8, 12), font.bbx.height);
    try std.testing.expectEqual(@as(i8, 0), font.bbx.x_offset);
    try std.testing.expectEqual(@as(i8, -2), font.bbx.y_offset);
    try std.testing.expectEqual(@as(usize, 1), font.glyphs.len);
}

test "[BDF002: parse single glyph metrics and bitmap hex rows]" {
    const sample_bdf =
        \\STARTFONT 2.1
        \\FONT TestFont
        \\FONTBOUNDINGBOX 8 8 0 0
        \\CHARS 1
        \\STARTCHAR char_65
        \\ENCODING 65
        \\DWIDTH 8 0
        \\BBX 8 8 0 0
        \\BITMAP
        \\18
        \\3C
        \\66
        \\7E
        \\66
        \\66
        \\66
        \\00
        \\ENDCHAR
        \\ENDFONT
    ;

    var font = try parse(std.testing.allocator, sample_bdf);
    defer font.deinit();

    const g = font.glyphs[0];
    try std.testing.expectEqualStrings("char_65", g.name);
    try std.testing.expectEqual('A', g.codepoint);
    var utf8_buf: [4]u8 = undefined;
    const utf8_len = try std.unicode.utf8Encode(g.codepoint, &utf8_buf);
    try std.testing.expectEqualStrings("A", utf8_buf[0..utf8_len]);
    try std.testing.expectEqual(@as(i16, 8), g.dwidth_x);
    try std.testing.expectEqual(@as(u8, 8), g.bbx.width);
    try std.testing.expectEqual(@as(u8, 8), g.bbx.height);
    try std.testing.expectEqual(@as(usize, 8), g.hex_rows.len);
    try std.testing.expectEqualStrings("18", g.hex_rows[0]);
    try std.testing.expectEqualStrings("00", g.hex_rows[7]);
}

test "[BDF003: parse multiple glyphs and ignore unknown BDF properties]" {
    const sample_bdf =
        \\STARTFONT 2.1
        \\FONT MultiFont
        \\FONTBOUNDINGBOX 8 8 0 0
        \\STARTPROPERTIES 2
        \\FOUNDRY "ZamGBA"
        \\DEFAULT_CHAR 32
        \\ENDPROPERTIES
        \\CHARS 2
        \\STARTCHAR space
        \\ENCODING 32
        \\DWIDTH 8 0
        \\BBX 8 8 0 0
        \\BITMAP
        \\00
        \\00
        \\00
        \\00
        \\00
        \\00
        \\00
        \\00
        \\ENDCHAR
        \\STARTCHAR exclamation
        \\ENCODING 33
        \\DWIDTH 8 0
        \\BBX 8 8 0 0
        \\BITMAP
        \\18
        \\18
        \\18
        \\18
        \\18
        \\00
        \\18
        \\00
        \\ENDCHAR
        \\ENDFONT
    ;

    var font = try parse(std.testing.allocator, sample_bdf);
    defer font.deinit();

    try std.testing.expectEqual(@as(usize, 2), font.glyphs.len);
    try std.testing.expectEqual(@as(u21, 32), font.glyphs[0].codepoint);
    try std.testing.expectEqual(@as(u21, 33), font.glyphs[1].codepoint);
}

test "[BDF004: return error on malformed BDF missing required fields]" {
    const invalid_bdf =
        \\FONT MissingStartFont
        \\FONTBOUNDINGBOX 8 8 0 0
        \\ENDFONT
    ;

    try std.testing.expectError(error.InvalidBdfHeader, parse(std.testing.allocator, invalid_bdf));
}

test "[BDF005: correctly handle negative offsets in font and glyph bounding box]" {
    const sample_bdf =
        \\STARTFONT 2.1
        \\FONT NegativeOffset
        \\FONTBOUNDINGBOX 10 12 -1 -3
        \\CHARS 1
        \\STARTCHAR g
        \\ENCODING 103
        \\DWIDTH 8 0
        \\BBX 8 10 -1 -3
        \\BITMAP
        \\00
        \\38
        \\44
        \\44
        \\3C
        \\04
        \\44
        \\38
        \\00
        \\00
        \\ENDCHAR
        \\ENDFONT
    ;

    var font = try parse(std.testing.allocator, sample_bdf);
    defer font.deinit();

    try std.testing.expectEqual(@as(i8, -1), font.bbx.x_offset);
    try std.testing.expectEqual(@as(i8, -3), font.bbx.y_offset);
    try std.testing.expectEqual(@as(i8, -1), font.glyphs[0].bbx.x_offset);
    try std.testing.expectEqual(@as(i8, -3), font.glyphs[0].bbx.y_offset);
}
