const std = @import("std");
const pack = @import("pack.zig");
const Glyph1bpp = pack.Glyph1bpp;

pub const SubsetError = error{
    OutOfMemory,
};

/// Deduplicates and sorts input codepoints in strictly ascending order.
/// If `include_ascii` is true, printable ASCII characters (32..126) are automatically
/// included to ensure standard Latin numerals and punctuation are never missing.
///
/// ### Why Ascending Order is Required:
/// 1. Subsequent consumer `filterGlyphs()` relies on sorted input to produce a sorted glyph subset.
/// 2. Downstream `codegen.zig` generates a sparse Unicode/CJK table in ROM. On the GBA runtime
///    (ARM7TDMI), glyph lookup uses binary search (`O(log N)`), which strictly requires the table
///    to be sorted by `codepoint` in ascending order.
pub fn dedupCodepoints(allocator: std.mem.Allocator, input_codepoints: []const u21, include_ascii: bool) (SubsetError || std.mem.Allocator.Error)![]u21 {
    var list: std.ArrayList(u21) = .empty;
    defer list.deinit(allocator);

    try list.appendSlice(allocator, input_codepoints);

    if (include_ascii) {
        var cp: u21 = 32;
        while (cp <= 126) : (cp += 1) {
            try list.append(allocator, cp);
        }
    }

    if (list.items.len == 0) {
        return try allocator.alloc(u21, 0);
    }

    std.mem.sortUnstable(u21, list.items, {}, std.sort.asc(u21));

    var unique_len: usize = 1;
    for (list.items[1..]) |cp| {
        if (cp != list.items[unique_len - 1]) {
            list.items[unique_len] = cp;
            unique_len += 1;
        }
    }
    list.shrinkRetainingCapacity(unique_len);
    return try list.toOwnedSlice(allocator);
}

pub fn filterGlyphs(allocator: std.mem.Allocator, glyphs: []const Glyph1bpp, required_codepoints: []const u21) (SubsetError || std.mem.Allocator.Error)![]Glyph1bpp {
    var map = std.AutoHashMap(u21, Glyph1bpp).init(allocator);
    defer map.deinit();

    try map.ensureTotalCapacity(@intCast(glyphs.len));
    for (glyphs) |g| {
        map.putAssumeCapacity(g.codepoint, g);
    }

    var result: std.ArrayList(Glyph1bpp) = .empty;
    errdefer result.deinit(allocator);

    for (required_codepoints) |cp| {
        if (map.get(cp)) |glyph| {
            try result.append(allocator, glyph);
        }
    }

    std.mem.sortUnstable(Glyph1bpp, result.items, {}, struct {
        fn lessThan(_: void, a: Glyph1bpp, b: Glyph1bpp) bool {
            return a.codepoint < b.codepoint;
        }
    }.lessThan);

    return try result.toOwnedSlice(allocator);
}

// ============================================================================
// Unit Tests (TDD Red)
// ============================================================================

test "[SUB001: deduplicate and sort codepoint list]" {
    const raw_cps = [_]u21{ 100, 'A', '一', 'A', ' ', 100 };
    const result = try dedupCodepoints(std.testing.allocator, &raw_cps, false);
    defer std.testing.allocator.free(result);

    try std.testing.expectEqual(@as(usize, 4), result.len);
    try std.testing.expectEqual(' ', result[0]);
    try std.testing.expectEqual('A', result[1]);
    try std.testing.expectEqual(100, result[2]);
    try std.testing.expectEqual('一', result[3]);
}

test "[SUB002: include printable ASCII range 32 to 126 automatically]" {
    const raw_cps = [_]u21{'一'};
    const result = try dedupCodepoints(std.testing.allocator, &raw_cps, true);
    defer std.testing.allocator.free(result);

    // 95 ASCII chars (32..126) + 1 CJK char = 96
    try std.testing.expectEqual(@as(usize, 96), result.len);
    try std.testing.expectEqual(@as(u21, 32), result[0]);
    try std.testing.expectEqual(@as(u21, 126), result[94]);
    try std.testing.expectEqual('一', result[95]);
}

test "[SUB003: filter glyphs to matching codepoints only and preserve sorted order]" {
    const dummy_bitmap = [_]u8{ 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 };
    const all_glyphs = [_]Glyph1bpp{
        .{ .codepoint = 10, .width = 8, .height = 8, .advance_x = 8, .offset_x = 0, .offset_y = 0, .bitmap = &dummy_bitmap },
        .{ .codepoint = 'A', .width = 8, .height = 8, .advance_x = 8, .offset_x = 0, .offset_y = 0, .bitmap = &dummy_bitmap },
        .{ .codepoint = 'B', .width = 8, .height = 8, .advance_x = 8, .offset_x = 0, .offset_y = 0, .bitmap = &dummy_bitmap },
        .{ .codepoint = '一', .width = 8, .height = 8, .advance_x = 8, .offset_x = 0, .offset_y = 0, .bitmap = &dummy_bitmap },
    };

    const target_cps = [_]u21{ 'A', '一' };
    const filtered = try filterGlyphs(std.testing.allocator, &all_glyphs, &target_cps);
    defer std.testing.allocator.free(filtered);

    try std.testing.expectEqual(@as(usize, 2), filtered.len);
    try std.testing.expectEqual('A', filtered[0].codepoint);
    try std.testing.expectEqual('一', filtered[1].codepoint);
}

test "[SUB004: handle missing glyph gracefully without crashing]" {
    const dummy_bitmap = [_]u8{ 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 };
    const all_glyphs = [_]Glyph1bpp{
        .{ .codepoint = 65, .width = 8, .height = 8, .advance_x = 8, .offset_x = 0, .offset_y = 0, .bitmap = &dummy_bitmap },
    };

    // Asking for 65 and 999 (which does not exist in all_glyphs)
    const target_cps = [_]u21{ 65, 999 };
    const filtered = try filterGlyphs(std.testing.allocator, &all_glyphs, &target_cps);
    defer std.testing.allocator.free(filtered);

    try std.testing.expectEqual(@as(usize, 1), filtered.len);
    try std.testing.expectEqual(@as(u21, 65), filtered[0].codepoint);
}
