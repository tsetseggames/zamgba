const std = @import("std");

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

/// Calculates horizontal pixel width of a UTF-8 string given a font.
pub fn getTextWidth(text: []const u8, font: anytype) u32 {
    _ = text;
    _ = font;
    return 0;
}

/// Draws a single 1bpp glyph to a drawing context.
/// Context must implement `drawPixel(self, x: i32, y: i32, color: u16) void`.
pub fn drawGlyph(
    context: anytype,
    x: i32,
    y: i32,
    glyph: Glyph,
    color: u16,
) void {
    _ = context;
    _ = x;
    _ = y;
    _ = glyph;
    _ = color;
}

/// Draws a UTF-8 encoded text string to a drawing context with default options.
pub fn drawText(
    context: anytype,
    x: i32,
    y: i32,
    text: []const u8,
    font: anytype,
    color: u16,
) TextResult {
    return drawTextWithOptions(context, x, y, text, font, color, .{});
}

/// Draws a UTF-8 encoded text string with custom bounds, wrapping, and overflow diagnostics.
pub fn drawTextWithOptions(
    context: anytype,
    x: i32,
    y: i32,
    text: []const u8,
    font: anytype,
    color: u16,
    options: TextOptions,
) TextResult {
    _ = context;
    _ = text;
    _ = font;
    _ = color;
    _ = options;
    return .{
        .end_x = x,
        .end_y = y,
        .rendered_bytes = 0,
        .rendered_chars = 0,
    };
}

// ============================================================================
// Unit Tests (TDD Red)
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
    // 0xFF (########)
    // 0x18 (...##...)
    // 0x18 (...##...)
    // 0x18 (...##...)
    // 0x18 (...##...)
    // 0x18 (...##...)
    // 0x18 (...##...)
    // 0x00 (........)
    const t_bitmap = [_]u8{ 0xFF, 0x18, 0x18, 0x18, 0x18, 0x18, 0x18, 0x00 };
    const glyph: Glyph = .{
        .width = 8,
        .height = 8,
        .advance_x = 8,
        .offset_x = 0,
        .offset_y = 0,
        .bitmap = &t_bitmap,
    };

    drawGlyph(&ctx, 0, 0, glyph, 0x7FFF);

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

    // Single pixel at (0, 0) inside 8x8 glyph
    const dot_bitmap = [_]u8{ 0x80, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 };
    const glyph: Glyph = .{
        .width = 8,
        .height = 8,
        .advance_x = 8,
        .offset_x = 2,
        .offset_y = 3,
        .bitmap = &dot_bitmap,
    };

    drawGlyph(&ctx, 10, 10, glyph, 0x001F);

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

    const res = drawText(&ctx, 0, 0, "AB", DummyFont, 0x03E0);

    // First char 'A' placed at x=0 => pixel at (0, 0)
    try std.testing.expectEqual(@as(u16, 0x03E0), ctx.pixels[0][0]);
    // 'A' has advance_x = 8, so second char 'B' placed at x=8 => pixel at (8, 0)
    try std.testing.expectEqual(@as(u16, 0x03E0), ctx.pixels[0][8]);

    try std.testing.expectEqual(@as(i32, 14), res.end_x); // 0 + 8 + 6 = 14
    try std.testing.expectEqual(@as(i32, 0), res.end_y);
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
    const res_x = drawTextWithOptions(&ctx, 0, 0, "AAA", DummyFont, 0x03E0, .{
        .max_width = 12,
    });
    try std.testing.expect(res_x.overflow_x);
    try std.testing.expect(!res_x.overflow_y);
    try std.testing.expectEqual(@as(usize, 1), res_x.rendered_chars);

    // max_height=6: glyph height is 8 (> 6), so vertical overflow occurs immediately
    const res_y = drawTextWithOptions(&ctx, 0, 0, "A", DummyFont, 0x03E0, .{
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
    // First 'A' fits at (0, 0). Next 'A' exceeds 10, so wraps to (0, 0 + line_height(8) + line_spacing(2) = 10).
    const res = drawTextWithOptions(&ctx, 0, 0, "AA", DummyFont, 0x03E0, .{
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
    try std.testing.expectEqual(@as(i32, 8), res.end_x);
    try std.testing.expectEqual(@as(i32, 10), res.end_y);
}
