const std = @import("std");
const hal = @import("zamgba-hal");

pub const PaletteError = error{
    OutOfPaletteBanks,
    InvalidBank,
};

/// 4-bpp / 8-bpp Object Palette RAM allocator.
/// Manages 16 4-bpp banks (Bank 0..15), provides reference-counted leasing,
/// identical palette deduplication, and 8-bpp bank range locking.
pub const PaletteAllocator = struct {
    ref_counts: [16]u16 = @splat(0),
    cached_colors: [16][16]u16 = @splat(@splat(0)),
    is_8bpp_locked: [16]bool = @splat(false),
    pal_buffer: ?[*]volatile u16 = null,

    pub fn init(buffer: ?[*]volatile u16) PaletteAllocator {
        return .{
            .pal_buffer = buffer,
        };
    }

    /// Resets all allocations, reference counts, and 8-bpp locks.
    pub fn reset(self: *PaletteAllocator) void {
        _ = self;
    }

    /// Allocates or shares a 4-bpp bank for the given 16-color slice.
    pub fn allocBank(self: *PaletteAllocator, colors: []const u16) PaletteError!u4 {
        _ = self;
        _ = colors;
        return error.OutOfPaletteBanks;
    }

    /// Reserves banks starting from Bank 0 for an 8-bpp palette slice.
    pub fn alloc8Bpp(self: *PaletteAllocator, colors: []const u16) PaletteError!void {
        _ = self;
        _ = colors;
        return error.OutOfPaletteBanks;
    }

    /// Decrements the reference count of a 4-bpp bank and clears it if zero.
    pub fn freeBank(self: *PaletteAllocator, bank: u4) void {
        _ = self;
        _ = bank;
    }

    /// Releases 8-bpp bank reservation starting from Bank 0.
    pub fn free8Bpp(self: *PaletteAllocator, color_count: usize) void {
        _ = self;
        _ = color_count;
    }
};

/// Global palette allocator instance for the engine.
pub var palette_allocator: PaletteAllocator = PaletteAllocator.init(
    if (hal.specs.is_gba_target) hal.MemorySections.OBJ_PALRAM else null,
);

/// Loads a 16-color palette slice into a specific 4-bpp OBJ palette bank (0..15).
pub fn loadObjBank(bank: u4, colors: []const u16) void {
    if (comptime !hal.specs.is_gba_target) return;
    loadObjBankToBuffer(bank, colors, hal.MemorySections.OBJ_PALRAM);
}

/// Internal buffer-backed implementation for loading into an OBJ palette bank.
fn loadObjBankToBuffer(bank: u4, colors: []const u16, pal_buffer: [*]volatile u16) void {
    const start_idx = @as(usize, bank) * 16;
    const count = @min(colors.len, 16);
    for (0..count) |i| {
        pal_buffer[start_idx + i] = colors[i];
    }
}

/// Loads raw colors into OBJ PALRAM starting at a specific color index offset (0..255).
pub fn loadObjColors(start_color_index: u9, colors: []const u16) void {
    if (comptime !hal.specs.is_gba_target) return;
    loadObjColorsToBuffer(start_color_index, colors, hal.MemorySections.OBJ_PALRAM);
}

/// Internal buffer-backed implementation for loading colors starting at an offset.
fn loadObjColorsToBuffer(start_color_index: u9, colors: []const u16, pal_buffer: [*]volatile u16) void {
    const start = @as(usize, start_color_index);
    if (start >= 256) return;
    const max_available = 256 - start;
    const count = @min(colors.len, max_available);
    for (0..count) |i| {
        pal_buffer[start + i] = colors[i];
    }
}

// ====================================================================
// Unit Tests (TDD Red Phase)
// ====================================================================

test "PAL001: palette.loadObjBankToBuffer writes 16 colors to target bank" {
    var mock_pal: [256]u16 = @splat(0);
    const colors = [_]u16{
        0x0001, 0x0002, 0x0003, 0x0004,
        0x0005, 0x0006, 0x0007, 0x0008,
        0x0009, 0x000A, 0x000B, 0x000C,
        0x000D, 0x000E, 0x000F, 0x0010,
    };

    loadObjBankToBuffer(2, &colors, &mock_pal);

    // Bank 2 starts at index 32
    try std.testing.expectEqual(@as(u16, 0x0001), mock_pal[32]);
    try std.testing.expectEqual(@as(u16, 0x0010), mock_pal[47]);
    // Other banks should remain untouched
    try std.testing.expectEqual(@as(u16, 0), mock_pal[0]);
    try std.testing.expectEqual(@as(u16, 0), mock_pal[48]);
}

test "PAL002: palette.loadObjColorsToBuffer writes slice of colors at starting offset" {
    var mock_pal: [256]u16 = @splat(0);
    const colors = [_]u16{ 0x1234, 0x5678, 0x9ABC };

    loadObjColorsToBuffer(100, &colors, &mock_pal);

    try std.testing.expectEqual(@as(u16, 0x1234), mock_pal[100]);
    try std.testing.expectEqual(@as(u16, 0x5678), mock_pal[101]);
    try std.testing.expectEqual(@as(u16, 0x9ABC), mock_pal[102]);
    try std.testing.expectEqual(@as(u16, 0), mock_pal[99]);
    try std.testing.expectEqual(@as(u16, 0), mock_pal[103]);
}

test "PAL004: PaletteAllocator.allocBank assigns sequential banks on new palettes" {
    var mock_pal: [256]u16 = @splat(0);
    var alloc = PaletteAllocator.init(&mock_pal);

    const pal_a: [16]u16 = @splat(1);
    const pal_b: [16]u16 = @splat(2);

    const bank_0 = try alloc.allocBank(&pal_a);
    const bank_1 = try alloc.allocBank(&pal_b);

    try std.testing.expectEqual(@as(u4, 0), bank_0);
    try std.testing.expectEqual(@as(u4, 1), bank_1);
    try std.testing.expectEqual(@as(u16, 1), alloc.ref_counts[0]);
    try std.testing.expectEqual(@as(u16, 1), alloc.ref_counts[1]);
    try std.testing.expectEqual(@as(u16, 1), mock_pal[0]);
    try std.testing.expectEqual(@as(u16, 2), mock_pal[16]);
}

test "PAL005: PaletteAllocator.allocBank dedupes identical palette and increments ref count" {
    var mock_pal: [256]u16 = @splat(0);
    var alloc = PaletteAllocator.init(&mock_pal);

    const pal_a: [16]u16 = @splat(0x1234);

    const bank_first = try alloc.allocBank(&pal_a);
    const bank_second = try alloc.allocBank(&pal_a);

    try std.testing.expectEqual(@as(u4, 0), bank_first);
    try std.testing.expectEqual(@as(u4, 0), bank_second);
    try std.testing.expectEqual(@as(u16, 2), alloc.ref_counts[0]);
    try std.testing.expectEqual(@as(u16, 0), alloc.ref_counts[1]);
}

test "PAL006: PaletteAllocator.freeBank decrements ref count and frees bank at zero" {
    var mock_pal: [256]u16 = @splat(0);
    var alloc = PaletteAllocator.init(&mock_pal);

    const pal_a: [16]u16 = @splat(1);
    const pal_b: [16]u16 = @splat(2);

    _ = try alloc.allocBank(&pal_a); // bank 0, ref = 1
    _ = try alloc.allocBank(&pal_a); // bank 0, ref = 2

    alloc.freeBank(0);
    try std.testing.expectEqual(@as(u16, 1), alloc.ref_counts[0]);

    alloc.freeBank(0);
    try std.testing.expectEqual(@as(u16, 0), alloc.ref_counts[0]);

    // Now bank 0 is free, pal_b should reuse bank 0
    const reused_bank = try alloc.allocBank(&pal_b);
    try std.testing.expectEqual(@as(u4, 0), reused_bank);
    try std.testing.expectEqual(@as(u16, 1), alloc.ref_counts[0]);
}

test "PAL007: PaletteAllocator.allocBank returns OutOfPaletteBanks when all 16 banks full" {
    var mock_pal: [256]u16 = @splat(0);
    var alloc = PaletteAllocator.init(&mock_pal);

    // Fill all 16 banks with distinct palettes
    for (0..16) |i| {
        const pal: [16]u16 = @splat(@intCast(i + 1));
        const bank = try alloc.allocBank(&pal);
        try std.testing.expectEqual(@as(u4, @intCast(i)), bank);
    }

    // 17th distinct palette must fail
    const overflow_pal: [16]u16 = @splat(99);
    try std.testing.expectError(error.OutOfPaletteBanks, alloc.allocBank(&overflow_pal));
}

test "PAL008: PaletteAllocator.reset clears all ref counts and frees banks" {
    var mock_pal: [256]u16 = @splat(0);
    var alloc = PaletteAllocator.init(&mock_pal);

    const pal: [16]u16 = @splat(1);
    _ = try alloc.allocBank(&pal);
    _ = try alloc.allocBank(&pal);

    alloc.reset();

    try std.testing.expectEqual(@as(u16, 0), alloc.ref_counts[0]);
    try std.testing.expectEqual(false, alloc.is_8bpp_locked[0]);

    // After reset, first allocation takes bank 0
    const new_bank = try alloc.allocBank(&pal);
    try std.testing.expectEqual(@as(u4, 0), new_bank);
    try std.testing.expectEqual(@as(u16, 1), alloc.ref_counts[0]);
}

test "PAL009: PaletteAllocator.alloc8Bpp locks banks starting from bank 0 based on color count" {
    var mock_pal: [256]u16 = @splat(0);
    var alloc = PaletteAllocator.init(&mock_pal);

    const colors_32: [32]u16 = @splat(0x5555);
    try alloc.alloc8Bpp(&colors_32);

    // ceil(32 / 16) = 2 banks (bank 0 and bank 1 locked)
    try std.testing.expectEqual(true, alloc.is_8bpp_locked[0]);
    try std.testing.expectEqual(true, alloc.is_8bpp_locked[1]);
    try std.testing.expectEqual(false, alloc.is_8bpp_locked[2]);
    try std.testing.expectEqual(@as(u16, 0x5555), mock_pal[0]);
    try std.testing.expectEqual(@as(u16, 0x5555), mock_pal[31]);

    alloc.free8Bpp(32);
    try std.testing.expectEqual(false, alloc.is_8bpp_locked[0]);
    try std.testing.expectEqual(false, alloc.is_8bpp_locked[1]);
}

test "PAL010: PaletteAllocator.allocBank skips 8bpp locked banks or returns OutOfPaletteBanks if fully locked" {
    var mock_pal: [256]u16 = @splat(0);
    var alloc = PaletteAllocator.init(&mock_pal);

    // Lock first 2 banks with 32-color 8-bpp palette
    const colors_32: [32]u16 = @splat(0x1111);
    try alloc.alloc8Bpp(&colors_32);

    // 4-bpp alloc should skip banks 0 and 1, getting bank 2
    const pal_4bpp: [16]u16 = @splat(0x2222);
    const bank = try alloc.allocBank(&pal_4bpp);
    try std.testing.expectEqual(@as(u4, 2), bank);

    // Reset and test full 256 colors locking all 16 banks
    alloc.reset();
    const colors_256: [256]u16 = @splat(0x3333);
    try alloc.alloc8Bpp(&colors_256);

    for (0..16) |b| {
        try std.testing.expectEqual(true, alloc.is_8bpp_locked[b]);
    }

    try std.testing.expectError(error.OutOfPaletteBanks, alloc.allocBank(&pal_4bpp));
}
