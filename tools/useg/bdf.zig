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
    font_ascent: i16 = 0,
    hex_rows: []const []const u8,
};

pub const BdfFont = struct {
    name: []const u8,
    bbx: BoundingBox,
    ascent: i16,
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

fn verifyStartFont(line_iter: *std.mem.SplitIterator(u8, .scalar)) !void {
    while (line_iter.next()) |raw_line| {
        const line = std.mem.trimEnd(u8, raw_line, "\r");
        if (line.len == 0) continue;
        if (!std.mem.startsWith(u8, line, "STARTFONT")) {
            return error.InvalidBdfHeader;
        }
        return;
    }
    return error.InvalidBdfHeader;
}

fn parseBoundingBox(token_iter: *std.mem.TokenIterator(u8, .scalar), err: BdfError) !BoundingBox {
    const w_str = token_iter.next() orelse return err;
    const h_str = token_iter.next() orelse return err;
    const x_str = token_iter.next() orelse return err;
    const y_str = token_iter.next() orelse return err;
    return BoundingBox{
        .width = std.fmt.parseInt(u8, w_str, 10) catch return err,
        .height = std.fmt.parseInt(u8, h_str, 10) catch return err,
        .x_offset = std.fmt.parseInt(i8, x_str, 10) catch return err,
        .y_offset = std.fmt.parseInt(i8, y_str, 10) catch return err,
    };
}

fn parseDefaultChar(token_iter: *std.mem.TokenIterator(u8, .scalar)) ?u21 {
    const val_str = token_iter.next() orelse return null;
    return std.fmt.parseInt(u21, val_str, 10) catch null;
}

fn parseEncoding(token_iter: *std.mem.TokenIterator(u8, .scalar)) !?u21 {
    const enc_str = token_iter.next() orelse return error.InvalidEncoding;
    const enc_val = std.fmt.parseInt(i64, enc_str, 10) catch return error.InvalidEncoding;
    if (enc_val >= 0 and enc_val <= std.math.maxInt(u21)) {
        return @intCast(enc_val);
    }
    return null;
}

fn parseDwidth(token_iter: *std.mem.TokenIterator(u8, .scalar), dx: *i16, dy: *i16) !void {
    const dx_str = token_iter.next() orelse return error.MalformedGlyph;
    const dy_str = token_iter.next() orelse "0";
    dx.* = std.fmt.parseInt(i16, dx_str, 10) catch return error.MalformedGlyph;
    dy.* = std.fmt.parseInt(i16, dy_str, 10) catch return error.MalformedGlyph;
}

/// Internal transient builder for parsing a BDF glyph.
///
/// Distinction from `BdfGlyph`:
/// - `GlyphBuilder` represents a mutable in-progress state during line-by-line parsing.
///   It uses optionals (`?u21`, `?BoundingBox`) to detect missing required BDF tags
///   (`ENCODING`, `BBX`) and a dynamically resizable `ArrayList` for hex rows.
/// - `BdfGlyph` is the final immutable product with validated, non-null fields and an
///   arena-backed slice (`[]const []const u8`), guaranteeing strong-typed safety
///   for downstream stages (`pack.zig`, `codegen.zig`).
const GlyphBuilder = struct {
    name: []const u8 = "",
    codepoint: ?u21 = null,
    dwidth_x: i16 = 0,
    dwidth_y: i16 = 0,
    bbx: ?BoundingBox = null,
    hex_rows: std.ArrayList([]const u8) = .empty,

    fn reset(self: *GlyphBuilder, name: []const u8) void {
        self.name = name;
        self.codepoint = null;
        self.dwidth_x = 0;
        self.dwidth_y = 0;
        self.bbx = null;
        self.hex_rows.clearRetainingCapacity();
    }

    fn finish(self: *GlyphBuilder, aa: std.mem.Allocator) !BdfGlyph {
        const bbx = self.bbx orelse return error.MalformedGlyph;
        const cp = self.codepoint orelse return error.MalformedGlyph;
        const rows = try self.hex_rows.toOwnedSlice(aa);
        self.hex_rows = .empty;
        return BdfGlyph{
            .name = self.name,
            .codepoint = cp,
            .dwidth_x = self.dwidth_x,
            .dwidth_y = self.dwidth_y,
            .bbx = bbx,
            .hex_rows = rows,
        };
    }

    fn handleTag(
        self: *GlyphBuilder,
        aa: std.mem.Allocator,
        line: []const u8,
        tag: []const u8,
        token_iter: *std.mem.TokenIterator(u8, .scalar),
        in_properties: *bool,
        in_glyph: *bool,
        in_bitmap: *bool,
        font_name: *?[]const u8,
        font_bbx: *?BoundingBox,
        font_ascent: *?i16,
        default_char: *?u21,
    ) !void {
        if (std.mem.eql(u8, tag, "FONT")) {
            font_name.* = try aa.dupe(u8, std.mem.trimStart(u8, line[tag.len..], " "));
        } else if (std.mem.eql(u8, tag, "FONTBOUNDINGBOX")) {
            font_bbx.* = try parseBoundingBox(token_iter, error.MissingBoundingBox);
        } else if (std.mem.eql(u8, tag, "STARTPROPERTIES")) {
            in_properties.* = true;
        } else if (std.mem.eql(u8, tag, "ENDPROPERTIES")) {
            in_properties.* = false;
        } else if (in_properties.* and std.mem.eql(u8, tag, "FONT_ASCENT")) {
            font_ascent.* = std.fmt.parseInt(i16, token_iter.next() orelse "", 10) catch null;
        } else if (in_properties.* and std.mem.eql(u8, tag, "DEFAULT_CHAR")) {
            default_char.* = parseDefaultChar(token_iter);
        } else if (std.mem.eql(u8, tag, "STARTCHAR")) {
            in_glyph.* = true;
            self.reset(try aa.dupe(u8, std.mem.trimStart(u8, line[tag.len..], " ")));
        } else if (in_glyph.* and std.mem.eql(u8, tag, "ENCODING")) {
            self.codepoint = try parseEncoding(token_iter);
        } else if (in_glyph.* and std.mem.eql(u8, tag, "DWIDTH")) {
            try parseDwidth(token_iter, &self.dwidth_x, &self.dwidth_y);
        } else if (in_glyph.* and std.mem.eql(u8, tag, "BBX")) {
            self.bbx = try parseBoundingBox(token_iter, error.MalformedGlyph);
        } else if (in_glyph.* and std.mem.eql(u8, tag, "BITMAP")) {
            in_bitmap.* = true;
        }
    }
};

pub fn parse(allocator: std.mem.Allocator, content: []const u8) !BdfFont {
    var arena = std.heap.ArenaAllocator.init(allocator);
    errdefer arena.deinit();
    const aa = arena.allocator();

    var line_iter = std.mem.splitScalar(u8, content, '\n');
    try verifyStartFont(&line_iter);

    var font_name: ?[]const u8 = null;
    var font_bbx: ?BoundingBox = null;
    var font_ascent: ?i16 = null;
    var default_char: ?u21 = null;
    var glyphs: std.ArrayList(BdfGlyph) = .empty;
    var has_endfont = false;

    var in_properties = false;
    var in_glyph = false;
    var in_bitmap = false;
    var cur_glyph = GlyphBuilder{};

    while (line_iter.next()) |raw_line| {
        const line = std.mem.trimEnd(u8, raw_line, "\r");
        if (line.len == 0) continue;

        if (in_bitmap) {
            if (std.mem.eql(u8, line, "ENDCHAR")) {
                in_bitmap = false;
                in_glyph = false;
                try glyphs.append(aa, try cur_glyph.finish(aa));
                continue;
            }
            try cur_glyph.hex_rows.append(aa, try aa.dupe(u8, line));
            continue;
        }

        var token_iter = std.mem.tokenizeScalar(u8, line, ' ');
        const tag = token_iter.next() orelse continue;
        if (std.mem.eql(u8, tag, "ENDFONT")) {
            has_endfont = true;
            break;
        }
        try cur_glyph.handleTag(
            aa,
            line,
            tag,
            &token_iter,
            &in_properties,
            &in_glyph,
            &in_bitmap,
            &font_name,
            &font_bbx,
            &font_ascent,
            &default_char,
        );
    }

    if (!has_endfont) return error.MissingEndFont;
    const bbx = font_bbx orelse return error.MissingBoundingBox;
    const ascent = font_ascent orelse (@as(i16, bbx.height) + @as(i16, bbx.y_offset));

    for (glyphs.items) |*g| {
        g.font_ascent = ascent;
    }

    return BdfFont{
        .name = font_name orelse "unnamed",
        .bbx = bbx,
        .ascent = ascent,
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

test "[BDF006: parse FONT_ASCENT property and fallback to bbx height plus y_offset]" {
    const bdf_with_ascent =
        \\STARTFONT 2.1
        \\FONT FontWithAscent
        \\FONTBOUNDINGBOX 12 16 0 -3
        \\STARTPROPERTIES 1
        \\FONT_ASCENT 13
        \\ENDPROPERTIES
        \\CHARS 1
        \\STARTCHAR A
        \\ENCODING 65
        \\DWIDTH 12 0
        \\BBX 12 16 0 -3
        \\BITMAP
        \\0000
        \\0000
        \\0000
        \\0000
        \\0000
        \\0000
        \\0000
        \\0000
        \\0000
        \\0000
        \\0000
        \\0000
        \\0000
        \\0000
        \\0000
        \\0000
        \\ENDCHAR
        \\ENDFONT
    ;

    var font1 = try parse(std.testing.allocator, bdf_with_ascent);
    defer font1.deinit();
    try std.testing.expectEqual(@as(i16, 13), font1.ascent);

    const bdf_without_ascent =
        \\STARTFONT 2.1
        \\FONT FontFallbackAscent
        \\FONTBOUNDINGBOX 10 12 0 -2
        \\CHARS 1
        \\STARTCHAR A
        \\ENCODING 65
        \\DWIDTH 10 0
        \\BBX 10 12 0 -2
        \\BITMAP
        \\0000
        \\0000
        \\0000
        \\0000
        \\0000
        \\0000
        \\0000
        \\0000
        \\0000
        \\0000
        \\0000
        \\0000
        \\ENDCHAR
        \\ENDFONT
    ;

    var font2 = try parse(std.testing.allocator, bdf_without_ascent);
    defer font2.deinit();
    // Fallback: 12 + (-2) = 10
    try std.testing.expectEqual(@as(i16, 10), font2.ascent);
}
