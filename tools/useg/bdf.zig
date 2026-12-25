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
    var arena = std.heap.ArenaAllocator.init(allocator);
    errdefer arena.deinit();
    const aa = arena.allocator();

    var line_iter = std.mem.splitScalar(u8, content, '\n');

    // 1. Verify header
    var found_startfont = false;
    var font_name: ?[]const u8 = null;
    var font_bbx: ?BoundingBox = null;
    var default_char: ?u21 = null;
    var glyphs: std.ArrayList(BdfGlyph) = .empty;
    var has_endfont = false;

    // Check first non-empty line is STARTFONT
    while (line_iter.next()) |raw_line| {
        const line = std.mem.trimEnd(u8, raw_line, "\r");
        if (line.len == 0) continue;
        if (!std.mem.startsWith(u8, line, "STARTFONT")) {
            return error.InvalidBdfHeader;
        }
        found_startfont = true;
        break;
    }
    if (!found_startfont) return error.InvalidBdfHeader;

    // State machine for parsing BDF lines
    var in_properties = false;
    var in_glyph = false;
    var in_bitmap = false;

    var cur_glyph_name: []const u8 = "";
    var cur_codepoint: ?u21 = null;
    var cur_dwidth_x: i16 = 0;
    var cur_dwidth_y: i16 = 0;
    var cur_glyph_bbx: ?BoundingBox = null;
    var cur_hex_rows: std.ArrayList([]const u8) = .empty;

    while (line_iter.next()) |raw_line| {
        const line = std.mem.trimEnd(u8, raw_line, "\r");
        if (line.len == 0) continue;

        if (in_bitmap) {
            if (std.mem.eql(u8, line, "ENDCHAR")) {
                in_bitmap = false;
                in_glyph = false;
                const bbx = cur_glyph_bbx orelse return error.MalformedGlyph;
                const cp = cur_codepoint orelse return error.MalformedGlyph;
                try glyphs.append(aa, .{
                    .name = cur_glyph_name,
                    .codepoint = cp,
                    .dwidth_x = cur_dwidth_x,
                    .dwidth_y = cur_dwidth_y,
                    .bbx = bbx,
                    .hex_rows = try cur_hex_rows.toOwnedSlice(aa),
                });
                cur_hex_rows = .empty;
                continue;
            }
            // Each bitmap line is a hex string
            try cur_hex_rows.append(aa, try aa.dupe(u8, line));
            continue;
        }

        var token_iter = std.mem.tokenizeScalar(u8, line, ' ');
        const tag = token_iter.next() orelse continue;

        if (std.mem.eql(u8, tag, "FONT")) {
            const rest = std.mem.trimStart(u8, line[tag.len..], " ");
            font_name = try aa.dupe(u8, rest);
        } else if (std.mem.eql(u8, tag, "FONTBOUNDINGBOX")) {
            const w_str = token_iter.next() orelse return error.MissingBoundingBox;
            const h_str = token_iter.next() orelse return error.MissingBoundingBox;
            const x_str = token_iter.next() orelse return error.MissingBoundingBox;
            const y_str = token_iter.next() orelse return error.MissingBoundingBox;
            font_bbx = BoundingBox{
                .width = std.fmt.parseInt(u8, w_str, 10) catch return error.MissingBoundingBox,
                .height = std.fmt.parseInt(u8, h_str, 10) catch return error.MissingBoundingBox,
                .x_offset = std.fmt.parseInt(i8, x_str, 10) catch return error.MissingBoundingBox,
                .y_offset = std.fmt.parseInt(i8, y_str, 10) catch return error.MissingBoundingBox,
            };
        } else if (std.mem.eql(u8, tag, "STARTPROPERTIES")) {
            in_properties = true;
        } else if (std.mem.eql(u8, tag, "ENDPROPERTIES")) {
            in_properties = false;
        } else if (in_properties and std.mem.eql(u8, tag, "DEFAULT_CHAR")) {
            if (token_iter.next()) |val_str| {
                default_char = std.fmt.parseInt(u21, val_str, 10) catch null;
            }
        } else if (std.mem.eql(u8, tag, "STARTCHAR")) {
            in_glyph = true;
            const rest = std.mem.trimStart(u8, line[tag.len..], " ");
            cur_glyph_name = try aa.dupe(u8, rest);
            cur_codepoint = null;
            cur_dwidth_x = 0;
            cur_dwidth_y = 0;
            cur_glyph_bbx = null;
            cur_hex_rows.clearRetainingCapacity();
        } else if (in_glyph and std.mem.eql(u8, tag, "ENCODING")) {
            const enc_str = token_iter.next() orelse return error.InvalidEncoding;
            const enc_val = std.fmt.parseInt(i64, enc_str, 10) catch return error.InvalidEncoding;
            if (enc_val >= 0 and enc_val <= std.math.maxInt(u21)) {
                cur_codepoint = @intCast(enc_val);
            }
        } else if (in_glyph and std.mem.eql(u8, tag, "DWIDTH")) {
            const dx_str = token_iter.next() orelse return error.MalformedGlyph;
            const dy_str = token_iter.next() orelse "0";
            cur_dwidth_x = std.fmt.parseInt(i16, dx_str, 10) catch return error.MalformedGlyph;
            cur_dwidth_y = std.fmt.parseInt(i16, dy_str, 10) catch return error.MalformedGlyph;
        } else if (in_glyph and std.mem.eql(u8, tag, "BBX")) {
            const w_str = token_iter.next() orelse return error.MalformedGlyph;
            const h_str = token_iter.next() orelse return error.MalformedGlyph;
            const x_str = token_iter.next() orelse return error.MalformedGlyph;
            const y_str = token_iter.next() orelse return error.MalformedGlyph;
            cur_glyph_bbx = BoundingBox{
                .width = std.fmt.parseInt(u8, w_str, 10) catch return error.MalformedGlyph,
                .height = std.fmt.parseInt(u8, h_str, 10) catch return error.MalformedGlyph,
                .x_offset = std.fmt.parseInt(i8, x_str, 10) catch return error.MalformedGlyph,
                .y_offset = std.fmt.parseInt(i8, y_str, 10) catch return error.MalformedGlyph,
            };
        } else if (in_glyph and std.mem.eql(u8, tag, "BITMAP")) {
            in_bitmap = true;
        } else if (std.mem.eql(u8, tag, "ENDFONT")) {
            has_endfont = true;
            break;
        }
    }

    if (!has_endfont) return error.MissingEndFont;
    const bbx = font_bbx orelse return error.MissingBoundingBox;

    return BdfFont{
        .name = font_name orelse "unnamed",
        .bbx = bbx,
        .default_char = default_char,
        .glyphs = try glyphs.toOwnedSlice(aa),
        .arena = arena,
    };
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
