const std = @import("std");
const hal = @import("zamgba-hal");

/// Runtime glyph metrics and 1bpp row-aligned bitmap slice.
/// Re-exported from `zamgba.hal.font.Glyph`.
pub const Glyph = hal.font.Glyph;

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
// Unit Tests (Engine Text Metrics)
// ============================================================================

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
