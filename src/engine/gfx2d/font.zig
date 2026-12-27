const std = @import("std");
const Color = @import("color.zig").Color;
const Point2 = @import("point.zig").Point2;

/// Runtime glyph metrics and 1bpp row-aligned bitmap slice.
/// Compatible with generated glyph definitions emitted by `tools/useg`.
pub const Glyph = struct {
    width: u8,
    height: u8,
    advance_x: u8,
    offset_x: i8,
    offset_y: i8,
    bitmap: []const u8,
};

/// Configuration options for text typesetting and bounds clipping.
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

/// Diagnostic and positional feedback returned after rasterizing text.
pub const TextResult = struct {
    end_pos: Point2,
    rendered_bytes: usize,
    rendered_chars: usize,
    overflow_x: bool = false,
    overflow_y: bool = false,

    pub fn hasOverflow(self: TextResult) bool {
        return self.overflow_x or self.overflow_y;
    }
};

fn bytesPerRow(width: u8) usize {
    return @divCeil(@as(usize, width), 8);
}

fn getFontLineHeight(comptime Font: type, fallback_height: u8) i32 {
    if (@hasDecl(Font, "line_height")) return @as(i32, Font.line_height);
    return @as(i32, fallback_height);
}

fn lookupGlyph(comptime Font: type, codepoint: u21) ?Glyph {
    const raw = Font.getGlyph(codepoint) orelse return null;
    return .{
        .width = raw.width,
        .height = raw.height,
        .advance_x = raw.advance_x,
        .offset_x = raw.offset_x,
        .offset_y = raw.offset_y,
        .bitmap = raw.bitmap,
    };
}

/// Generic color adapter to convert either `u16` BGR555, `Color` struct with `toBgr555()`,
/// or any type providing a `.value` field.
inline fn toRawColor(color: anytype) u16 {
    const T = @TypeOf(color);
    if (T == u16) return color;
    if (@hasDecl(T, "toBgr555")) return color.toBgr555();
    if (@hasField(T, "value")) return color.value;
    return @as(u16, @truncate(color));
}

const PenState = struct {
    pos: Point2,
    overflow_x: bool = false,
    overflow_y: bool = false,

    pub fn advance(
        self: *PenState,
        start_pos: Point2,
        glyph: Glyph,
        comptime Font: type,
        options: TextOptions,
    ) bool {
        if (options.max_height) |max_height| {
            if ((self.pos.y - start_pos.y) + @as(i32, glyph.height) > max_height) {
                self.overflow_y = true;
                return false;
            }
        }
        if (options.max_width) |max_width| {
            if ((self.pos.x - start_pos.x) + @as(i32, glyph.advance_x) > max_width) {
                if (!options.wrap or self.pos.x == start_pos.x) {
                    self.overflow_x = true;
                    return false;
                }
                const font_line_height = getFontLineHeight(Font, glyph.height);
                const next_y = self.pos.y + font_line_height + options.line_spacing;
                if (options.max_height) |max_height| {
                    if ((next_y - start_pos.y) + @as(i32, glyph.height) > max_height) {
                        self.overflow_y = true;
                        return false;
                    }
                }
                self.pos.x = start_pos.x;
                self.pos.y = next_y;
                if ((self.pos.x - start_pos.x) + @as(i32, glyph.advance_x) > max_width) {
                    self.overflow_x = true;
                    return false;
                }
            }
        }
        return true;
    }
};

/// Draws a single 1bpp glyph to a generic drawing context.
///
/// NOTE: This function and `drawText` rasterize directly via `context.drawPixel(x, y, color)`.
/// They are designed for bitmap modes (Mode 3 / Mode 5) and offscreen software buffers.
/// They do NOT operate on the default Mode 0 tiled background system.
/// For hardware Mode 0 text rendering, use `engine.TextLayer` instead.
pub fn drawGlyph(
    context: anytype,
    pos: Point2,
    glyph: Glyph,
    color: anytype,
) void {
    const raw_color = toRawColor(color);
    const origin_x = pos.x + glyph.offset_x;
    const origin_y = pos.y + glyph.offset_y;
    const row_bytes = bytesPerRow(glyph.width);

    for (0..glyph.height) |row| {
        const row_offset = row * row_bytes;
        for (0..glyph.width) |col| {
            const byte_idx = row_offset + (col / 8);
            const bit_idx: u3 = @intCast(col % 8);
            const mask = @as(u8, 0x80) >> bit_idx;
            if ((glyph.bitmap[byte_idx] & mask) != 0) {
                const px = origin_x + @as(i32, @intCast(col));
                const py = origin_y + @as(i32, @intCast(row));
                context.drawPixel(px, py, raw_color);
            }
        }
    }
}

/// Draws a UTF-8 encoded text string to a drawing context with custom bounds, wrapping, and overflow diagnostics.
///
/// NOTE: Operates on bitmap drawing contexts (`drawPixel`). Does NOT draw to Mode 0 tile backgrounds.
/// For Mode 0 dialogue and typography, use `engine.TextLayer` instead.
/// Pass `.{}` for default formatting options.
pub fn drawText(
    context: anytype,
    pos: Point2,
    text: []const u8,
    comptime Font: type,
    color: anytype,
    options: TextOptions,
) TextResult {
    var pen = PenState{ .pos = pos };
    var rendered_bytes: usize = 0;
    var rendered_chars: usize = 0;

    const view = std.unicode.Utf8View.init(text) catch return .{
        .end_pos = pos,
        .rendered_bytes = 0,
        .rendered_chars = 0,
    };
    var iter = view.iterator();
    while (iter.nextCodepointSlice()) |slice| {
        const codepoint = std.unicode.utf8Decode(slice) catch break;
        const glyph = lookupGlyph(Font, codepoint) orelse continue;

        if (!pen.advance(pos, glyph, Font, options)) break;

        drawGlyph(context, pen.pos, glyph, color);
        pen.pos.x += glyph.advance_x;
        rendered_chars += 1;
        rendered_bytes += slice.len;
    }

    return .{
        .end_pos = pen.pos,
        .rendered_bytes = rendered_bytes,
        .rendered_chars = rendered_chars,
        .overflow_x = pen.overflow_x,
        .overflow_y = pen.overflow_y,
    };
}

/// Calculates horizontal pixel width of a UTF-8 string given a font.
pub fn getTextWidth(text: []const u8, comptime Font: type) u32 {
    var width: u32 = 0;
    const view = std.unicode.Utf8View.init(text) catch return 0;
    var iter = view.iterator();
    while (iter.nextCodepoint()) |codepoint| {
        if (lookupGlyph(Font, codepoint)) |glyph| {
            width += glyph.advance_x;
        }
    }
    return width;
}

// ============================================================================
// Unit Tests
// ============================================================================

const MockContext = struct {
    pixels: [32][32]u16 = std.mem.zeroes([32][32]u16),

    pub fn drawPixel(self: *@This(), x: i32, y: i32, color: u16) void {
        if (x >= 0 and x < 32 and y >= 0 and y < 32) {
            self.pixels[@intCast(y)][@intCast(x)] = color;
        }
    }
};

test "[FNT001: draw single 1bpp glyph to context with correct bitmask decoding]" {
    var ctx = MockContext{};

    // 8x8 glyph for 'T':
    const t_bitmap = [_]u8{ 0xFF, 0x18, 0x18, 0x18, 0x18, 0x18, 0x18, 0x00 };
    const glyph: Glyph = .{
        .width = 8,
        .height = 8,
        .advance_x = 8,
        .offset_x = 0,
        .offset_y = 0,
        .bitmap = &t_bitmap,
    };

    drawGlyph(&ctx, Point2.init(0, 0), glyph, @as(u16, 0x7FFF));

    // Row 0 should be fully set across 8 pixels
    for (0..8) |col| {
        try std.testing.expectEqual(@as(u16, 0x7FFF), ctx.pixels[0][col]);
    }
    // Row 1 should have bits 3 and 4 set (0x18 = 0001 1000)
    try std.testing.expectEqual(@as(u16, 0), ctx.pixels[1][2]);
    try std.testing.expectEqual(@as(u16, 0x7FFF), ctx.pixels[1][3]);
    try std.testing.expectEqual(@as(u16, 0x7FFF), ctx.pixels[1][4]);
    try std.testing.expectEqual(@as(u16, 0), ctx.pixels[1][5]);
    // Row 7 should be empty
    try std.testing.expectEqual(@as(u16, 0), ctx.pixels[7][3]);
}

test "[FNT002: respect glyph offset_x and offset_y relative to pen position]" {
    var ctx = MockContext{};

    const dot_bitmap = [_]u8{ 0x80, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 };
    const glyph: Glyph = .{
        .width = 8,
        .height = 8,
        .advance_x = 8,
        .offset_x = 2,
        .offset_y = 3,
        .bitmap = &dot_bitmap,
    };

    drawGlyph(&ctx, Point2.init(10, 10), glyph, @as(u16, 0x001F));

    // Pen at (10, 10) + offset (2, 3) + pixel (0, 0) => (12, 13)
    try std.testing.expectEqual(@as(u16, 0x001F), ctx.pixels[13][12]);
    try std.testing.expectEqual(@as(u16, 0), ctx.pixels[10][10]);
}

test "[FNT003: draw utf8 string across multiple characters with advance_x cursor advance]" {
    var ctx = MockContext{};

    const dot_bitmap = [_]u8{ 0x80, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 };
    const glyph_a: Glyph = .{
        .width = 8,
        .height = 8,
        .advance_x = 8,
        .offset_x = 0,
        .offset_y = 0,
        .bitmap = &dot_bitmap,
    };
    const glyph_b: Glyph = .{
        .width = 8,
        .height = 8,
        .advance_x = 6,
        .offset_x = 0,
        .offset_y = 0,
        .bitmap = &dot_bitmap,
    };

    const DummyFont = struct {
        pub const line_height: u8 = 8;
        pub fn getGlyph(codepoint: u21) ?Glyph {
            if (codepoint == 'A') return glyph_a;
            if (codepoint == 'B') return glyph_b;
            return null;
        }
    };

    const res = drawText(&ctx, Point2.init(0, 0), "AB", DummyFont, @as(u16, 0x03E0), .{});

    // First char 'A' placed at x=0 => pixel at (0, 0)
    try std.testing.expectEqual(@as(u16, 0x03E0), ctx.pixels[0][0]);
    // 'A' has advance_x = 8, so second char 'B' placed at x=8 => pixel at (8, 0)
    try std.testing.expectEqual(@as(u16, 0x03E0), ctx.pixels[0][8]);

    try std.testing.expectEqual(@as(i32, 14), res.end_pos.x); // 0 + 8 + 6 = 14
    try std.testing.expectEqual(@as(i32, 0), res.end_pos.y);
    try std.testing.expectEqual(@as(usize, 2), res.rendered_bytes);
    try std.testing.expectEqual(@as(usize, 2), res.rendered_chars);
    try std.testing.expect(!res.hasOverflow());
}

test "[FNT004: measure utf8 text width accurately]" {
    const glyph_wide: Glyph = .{
        .width = 12,
        .height = 12,
        .advance_x = 12,
        .offset_x = 0,
        .offset_y = 0,
        .bitmap = &[_]u8{},
    };
    const glyph_narrow: Glyph = .{
        .width = 8,
        .height = 8,
        .advance_x = 7,
        .offset_x = 0,
        .offset_y = 0,
        .bitmap = &[_]u8{},
    };

    const MockFont = struct {
        pub fn getGlyph(codepoint: u21) ?Glyph {
            if (codepoint == 'W') return glyph_wide;
            if (codepoint == 'i') return glyph_narrow;
            return null;
        }
    };

    const width = getTextWidth("WiW", MockFont);
    // 12 + 7 + 12 = 31
    try std.testing.expectEqual(@as(u32, 31), width);
}

test "[FNT005: detect horizontal and vertical overflow with TextOptions]" {
    var ctx = MockContext{};

    const dot_bitmap = [_]u8{ 0x80, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 };
    const glyph_a: Glyph = .{
        .width = 8,
        .height = 8,
        .advance_x = 8,
        .offset_x = 0,
        .offset_y = 0,
        .bitmap = &dot_bitmap,
    };

    const DummyFont = struct {
        pub const line_height: u8 = 8;
        pub fn getGlyph(codepoint: u21) ?Glyph {
            if (codepoint == 'A') return glyph_a;
            return null;
        }
    };

    // max_width=12: first 'A' fits (0..8 <= 12), second 'A' would reach 16 (> 12)
    const res_x = drawText(&ctx, Point2.init(0, 0), "AAA", DummyFont, @as(u16, 0x03E0), .{
        .max_width = 12,
    });
    try std.testing.expect(res_x.overflow_x);
    try std.testing.expect(!res_x.overflow_y);
    try std.testing.expectEqual(@as(usize, 1), res_x.rendered_chars);

    // max_height=6: glyph height is 8 (> 6), so vertical overflow occurs immediately
    const res_y = drawText(&ctx, Point2.init(0, 0), "A", DummyFont, @as(u16, 0x03E0), .{
        .max_height = 6,
    });
    try std.testing.expect(res_y.overflow_y);
    try std.testing.expectEqual(@as(usize, 0), res_y.rendered_chars);
}

test "[FNT006: wrap text across multiple lines when exceeding max_width]" {
    var ctx = MockContext{};

    const dot_bitmap = [_]u8{ 0x80, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 };
    const glyph_a: Glyph = .{
        .width = 8,
        .height = 8,
        .advance_x = 8,
        .offset_x = 0,
        .offset_y = 0,
        .bitmap = &dot_bitmap,
    };

    const DummyFont = struct {
        pub const line_height: u8 = 8;
        pub fn getGlyph(codepoint: u21) ?Glyph {
            if (codepoint == 'A') return glyph_a;
            return null;
        }
    };

    // Drawing "AA" with max_width=10 and wrap=true:
    const res = drawText(&ctx, Point2.init(0, 0), "AA", DummyFont, @as(u16, 0x03E0), .{
        .max_width = 10,
        .wrap = true,
        .line_spacing = 2,
    });

    try std.testing.expect(!res.hasOverflow());
    try std.testing.expectEqual(@as(usize, 2), res.rendered_chars);
    // Pixel for first char at (0, 0)
    try std.testing.expectEqual(@as(u16, 0x03E0), ctx.pixels[0][0]);
    // Pixel for second char wrapped to (0, 10)
    try std.testing.expectEqual(@as(u16, 0x03E0), ctx.pixels[10][0]);
    try std.testing.expectEqual(@as(i32, 8), res.end_pos.x);
    try std.testing.expectEqual(@as(i32, 10), res.end_pos.y);
}
