const std = @import("std");
const pack = @import("pack.zig");
const Glyph1bpp = pack.Glyph1bpp;

pub const CodegenError = error{
    Unimplemented,
    IoError,
};

pub const CodegenOptions = struct {
    font_name: []const u8 = "zamgba_default_font",
    line_height: u8 = 12,
    base_line: i8 = 0,
};

pub fn generateZigSource(writer: *std.Io.Writer, glyphs: []const Glyph1bpp, options: CodegenOptions) !void {
    _ = writer;
    _ = glyphs;
    _ = options;
    return error.Unimplemented;
}

// ============================================================================
// Unit Tests (TDD Red)
// ============================================================================

test "[GEN001: generate valid Zig header and Glyph struct definitions]" {
    var aw: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer aw.deinit();
    const writer = &aw.writer;

    const empty_glyphs = [_]Glyph1bpp{};
    try generateZigSource(writer, &empty_glyphs, .{ .font_name = "test_font" });

    const output = aw.written();
    try std.testing.expect(std.mem.indexOf(u8, output, "pub const Glyph = struct {") != null);
    try std.testing.expect(std.mem.indexOf(u8, output, "pub const Font = struct {") != null);
    try std.testing.expect(std.mem.indexOf(u8, output, "pub fn getGlyph(") != null);
}

test "[GEN002: generate direct ASCII lookup table for codepoints 32 to 126]" {
    var aw: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer aw.deinit();
    const writer = &aw.writer;

    const dummy_bitmap = [_]u8{ 0x18, 0x3C, 0x66, 0x7E, 0x66, 0x66, 0x66, 0x00 };
    const glyphs = [_]Glyph1bpp{
        .{
            .codepoint = 65, // 'A'
            .width = 8,
            .height = 8,
            .advance_x = 8,
            .offset_x = 0,
            .offset_y = 0,
            .bitmap = &dummy_bitmap,
        },
    };

    try generateZigSource(writer, &glyphs, .{ .font_name = "ascii_font" });

    const output = aw.written();
    try std.testing.expect(std.mem.indexOf(u8, output, "ascii_table: [95]Glyph = [_]Glyph{") != null);
}

test "[GEN003: generate sorted sparse index table for CJK Unicode codepoints]" {
    var aw: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer aw.deinit();
    const writer = &aw.writer;

    const dummy_bitmap: [24]u8 = @splat(0x00);
    const glyphs = [_]Glyph1bpp{
        .{
            .codepoint = 0x4E00, // '一'
            .width = 12,
            .height = 12,
            .advance_x = 12,
            .offset_x = 0,
            .offset_y = 0,
            .bitmap = &dummy_bitmap,
        },
        .{
            .codepoint = 0x5341, // '十'
            .width = 12,
            .height = 12,
            .advance_x = 12,
            .offset_x = 0,
            .offset_y = 0,
            .bitmap = &dummy_bitmap,
        },
    };

    try generateZigSource(writer, &glyphs, .{ .font_name = "cjk_font" });

    const output = aw.written();
    try std.testing.expect(std.mem.indexOf(u8, output, "sparse_index: [2]SparseEntry = [_]SparseEntry{") != null);
    try std.testing.expect(std.mem.indexOf(u8, output, "0x4E00") != null);
    try std.testing.expect(std.mem.indexOf(u8, output, "0x5341") != null);
}

test "[GEN004: generate correct row-aligned bitmap byte arrays in Zig syntax]" {
    var aw: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer aw.deinit();
    const writer = &aw.writer;

    const bitmap = [_]u8{ 0x18, 0x3C, 0x66, 0x7E, 0x66, 0x66, 0x66, 0x00 };
    const glyphs = [_]Glyph1bpp{
        .{
            .codepoint = 65,
            .width = 8,
            .height = 8,
            .advance_x = 8,
            .offset_x = 0,
            .offset_y = 0,
            .bitmap = &bitmap,
        },
    };

    try generateZigSource(writer, &glyphs, .{ .font_name = "bitmap_font" });

    const output = aw.written();
    try std.testing.expect(std.mem.indexOf(u8, output, "0x18, 0x3C, 0x66, 0x7E, 0x66, 0x66, 0x66, 0x00") != null);
}
