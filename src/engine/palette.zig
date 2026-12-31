const std = @import("std");
const hal = @import("zamgba-hal");
const Color = @import("gfx2d/color.zig").Color;

const TOTAL_BANKS = hal.specs.Palette.TOTAL_BANKS;
const COLORS_PER_BANK = hal.specs.Palette.COLORS_PER_BANK;

pub const PaletteError = error{
    OutOfPaletteBanks,
    InvalidBank,
    PaletteTooLarge,
};

/// 4-bpp / 8-bpp Object Palette RAM allocator.
/// Manages 16 4-bpp banks (Bank 0..15), provides reference-counted leasing,
/// identical palette deduplication, and 8-bpp bank range locking.
pub const PaletteAllocator = struct {
    ref_counts: [TOTAL_BANKS]u16 = @splat(0),
    cached_colors: [TOTAL_BANKS][COLORS_PER_BANK]u16 = @splat(@splat(0)),
    is_8bpp_locked: [TOTAL_BANKS]bool = @splat(false),
    pal_buffer: ?[*]volatile u16 = null,

    pub fn init(buffer: ?[*]volatile u16) PaletteAllocator {
        return .{
            .pal_buffer = buffer,
        };
    }

    /// Resets all allocations, reference counts, and 8-bpp locks.
    pub fn reset(self: *PaletteAllocator) void {
        self.ref_counts = @splat(0);
        self.cached_colors = @splat(@splat(0));
        self.is_8bpp_locked = @splat(false);
    }

    /// Allocates or shares a 4-bpp bank for the given 16-color slice.
    pub fn allocBank(self: *PaletteAllocator, colors: []const u16) PaletteError!u4 {
        const count = @min(colors.len, COLORS_PER_BANK);

        // 1. Check for deduplication with existing active 4-bpp banks
        for (0..TOTAL_BANKS) |i| {
            if (!self.is_8bpp_locked[i] and self.ref_counts[i] > 0) {
                if (std.mem.eql(u16, self.cached_colors[i][0..count], colors[0..count])) {
                    self.ref_counts[i] += 1;
                    return @intCast(i);
                }
            }
        }

        // 2. Find lowest unallocated, unlocked bank
        var free_slot: ?u4 = null;
        for (0..TOTAL_BANKS) |i| {
            if (!self.is_8bpp_locked[i] and self.ref_counts[i] == 0) {
                free_slot = @intCast(i);
                break;
            }
        }

        const slot = free_slot orelse return error.OutOfPaletteBanks;

        // 3. Store in cache and update ref count
        @memset(&self.cached_colors[slot], 0);
        for (colors[0..count], 0..) |col, j| {
            self.cached_colors[slot][j] = col;
        }
        self.ref_counts[slot] = 1;

        // 4. Upload to hardware palette buffer if available
        if (self.pal_buffer) |buf| {
            const base_offset = @as(usize, slot) * COLORS_PER_BANK;
            for (colors[0..count], 0..) |col, j| {
                buf[base_offset + j] = col;
            }
        }

        return slot;
    }

    /// Reserves banks starting from Bank 0 for an 8-bpp palette slice.
    ///
    /// NOTE (GBA Hardware Constraint):
    /// In 8-bpp mode (OAM Attr0 bit 13 = 1), the GBA PPU ignores OAM Attr2 `palette_bank`
    /// and strictly uses the 8-bit pixel value (0..255) as an absolute color index into OBJ PALRAM.
    /// Therefore, 8-bpp sprite palettes MUST always map from color offset 0 (Bank 0) upwards
    /// and cannot be offset to an arbitrary bank.
    pub fn alloc8Bpp(self: *PaletteAllocator, colors: []const u16) PaletteError!void {
        if (colors.len == 0) return;
        const banks_needed = std.math.divCeil(usize, colors.len, COLORS_PER_BANK) catch unreachable;
        if (banks_needed > TOTAL_BANKS) return error.OutOfPaletteBanks;

        // Check if all needed banks are completely free
        for (0..banks_needed) |i| {
            if (self.is_8bpp_locked[i] or self.ref_counts[i] > 0) {
                return error.OutOfPaletteBanks;
            }
        }

        // Lock banks
        for (0..banks_needed) |i| {
            self.is_8bpp_locked[i] = true;
        }

        // Upload to palette buffer
        if (self.pal_buffer) |buf| {
            for (colors, 0..) |col, j| {
                buf[j] = col;
            }
        }
    }

    /// Decrements the reference count of a 4-bpp bank and clears it if zero.
    pub fn freeBank(self: *PaletteAllocator, bank: u4) void {
        if (self.ref_counts[bank] > 0) {
            self.ref_counts[bank] -= 1;
            if (self.ref_counts[bank] == 0) {
                @memset(&self.cached_colors[bank], 0);
            }
        }
    }

    /// Releases 8-bpp bank reservation starting from Bank 0.
    pub fn free8Bpp(self: *PaletteAllocator, color_count: usize) void {
        const banks = @min(std.math.divCeil(usize, color_count, COLORS_PER_BANK) catch unreachable, TOTAL_BANKS);
        for (0..banks) |i| {
            self.is_8bpp_locked[i] = false;
        }
    }

    /// Explicitly overrides and claims a specific 4-bpp bank with the given colors,
    /// bypassing 8-bpp locks or existing allocations for that slot.
    ///
    /// NOTE (GBA Hardware Constraint):
    /// A single 4-bpp palette bank strictly holds 16 colors (32 bytes). Providing more than
    /// 16 colors cannot fit into a single hardware bank without corrupting the next bank.
    /// Therefore, colors.len > COLORS_PER_BANK returns error.PaletteTooLarge.
    pub fn overrideBank(self: *PaletteAllocator, bank: u4, colors: []const u16) PaletteError!void {
        if (colors.len > COLORS_PER_BANK) return error.PaletteTooLarge;

        const count = colors.len;
        @memset(&self.cached_colors[bank], 0);
        for (colors[0..count], 0..) |col, j| {
            self.cached_colors[bank][j] = col;
        }
        self.is_8bpp_locked[bank] = false;
        self.ref_counts[bank] = @max(self.ref_counts[bank], 1);
        if (self.pal_buffer) |buf| {
            const base_offset = @as(usize, bank) * COLORS_PER_BANK;
            for (colors[0..count], 0..) |col, j| {
                buf[base_offset + j] = col;
            }
        }
    }
};

/// Global palette allocator instance for the engine.
pub var palette_allocator: PaletteAllocator = PaletteAllocator.init(
    if (hal.specs.is_gba_target) hal.MemorySections.OBJ_PALRAM else null,
);

/// Loads a 16-color palette slice into a specific 4-bpp OBJ palette bank (0..15).
pub fn loadObjBank(bank: u4, colors: []const Color) void {
    if (comptime !hal.specs.is_gba_target) return;
    loadObjBankToBuffer(bank, colors, hal.MemorySections.OBJ_PALRAM);
}

/// Internal buffer-backed implementation for loading into an OBJ palette bank.
fn loadObjBankToBuffer(bank: u4, colors: []const Color, pal_buffer: [*]volatile u16) void {
    const start_idx = @as(usize, bank) * 16;
    const count = @min(colors.len, 16);
    for (0..count) |i| {
        pal_buffer[start_idx + i] = colors[i].toBgr555();
    }
}

/// Loads raw colors into OBJ PALRAM starting at a specific color index offset (0..255).
pub fn loadObjColors(start_color_index: u9, colors: []const Color) void {
    if (comptime !hal.specs.is_gba_target) return;
    loadObjColorsToBuffer(start_color_index, colors, hal.MemorySections.OBJ_PALRAM);
}

/// Internal buffer-backed implementation for loading colors starting at an offset.
fn loadObjColorsToBuffer(start_color_index: u9, colors: []const Color, pal_buffer: [*]volatile u16) void {
    const start = @as(usize, start_color_index);
    if (start >= 256) return;
    const max_available = 256 - start;
    const count = @min(colors.len, max_available);
    for (0..count) |i| {
        pal_buffer[start + i] = colors[i].toBgr555();
    }
}

/// Loads a 16-color palette slice into a specific 4-bpp Background palette bank (0..15).
pub fn loadBgBank(bank: u4, colors: []const Color) void {
    if (comptime !hal.specs.is_gba_target) return;
    loadBgBankToBuffer(bank, colors, hal.MemorySections.PALRAM);
}

/// Internal buffer-backed implementation for loading into a Background palette bank.
fn loadBgBankToBuffer(bank: u4, colors: []const Color, pal_buffer: [*]volatile u16) void {
    const start_idx = @as(usize, bank) * 16;
    const count = @min(colors.len, 16);
    for (0..count) |i| {
        pal_buffer[start_idx + i] = colors[i].toBgr555();
    }
}

// ====================================================================
// Unit Tests (TDD Red Phase)
// ====================================================================

test "PAL001: palette.loadObjBankToBuffer writes 16 colors to target bank" {
    var mock_pal: [256]u16 = @splat(0);
    const colors = [_]Color{
        Color.fromBgr555(0x0001), Color.fromBgr555(0x0002), Color.fromBgr555(0x0003), Color.fromBgr555(0x0004),
        Color.fromBgr555(0x0005), Color.fromBgr555(0x0006), Color.fromBgr555(0x0007), Color.fromBgr555(0x0008),
        Color.fromBgr555(0x0009), Color.fromBgr555(0x000A), Color.fromBgr555(0x000B), Color.fromBgr555(0x000C),
        Color.fromBgr555(0x000D), Color.fromBgr555(0x000E), Color.fromBgr555(0x000F), Color.fromBgr555(0x0010),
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
    const colors = [_]Color{
        Color.fromBgr555(0x1234),
        Color.fromBgr555(0x5678),
        Color.fromBgr555(0x1ABC),
    };

    loadObjColorsToBuffer(100, &colors, &mock_pal);

    try std.testing.expectEqual(@as(u16, 0x1234), mock_pal[100]);
    try std.testing.expectEqual(@as(u16, 0x5678), mock_pal[101]);
    try std.testing.expectEqual(@as(u16, 0x1ABC), mock_pal[102]);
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

test "PAL011: PaletteAllocator.overrideBank forcibly claims slot, clears 8bpp lock and updates buffer" {
    var mock_pal: [256]u16 = @splat(0);
    var alloc = PaletteAllocator.init(&mock_pal);

    // Lock all banks with 256-color 8-bpp palette
    const colors_256: [256]u16 = @splat(0x1111);
    try alloc.alloc8Bpp(&colors_256);

    // Explicitly override Bank 1 with custom 4-bpp palette
    const pal_custom: [16]u16 = @splat(0x7777);
    try alloc.overrideBank(1, &pal_custom);

    // Bank 1 lock should be cleared, ref_counts updated, and buffer written
    try std.testing.expectEqual(false, alloc.is_8bpp_locked[1]);
    try std.testing.expect(alloc.ref_counts[1] >= 1);
    try std.testing.expectEqual(@as(u16, 0x7777), mock_pal[16]);
    try std.testing.expectEqual(@as(u16, 0x7777), mock_pal[31]);

    // Subsequent allocBank with same palette should dedupe to Bank 1
    const deduped_bank = try alloc.allocBank(&pal_custom);
    try std.testing.expectEqual(@as(u4, 1), deduped_bank);
    try std.testing.expectEqual(@as(u16, 2), alloc.ref_counts[1]);
}

test "PAL012: PaletteAllocator.overrideBank returns PaletteTooLarge when colors exceed 16" {
    var alloc = PaletteAllocator.init(null);
    const too_many_colors: [17]u16 = @splat(0x1234);
    try std.testing.expectError(error.PaletteTooLarge, alloc.overrideBank(0, &too_many_colors));
}

test "PAL013: palette.loadBgBankToBuffer writes 16 colors to target background palette bank" {
    var mock_pal: [256]u16 = @splat(0);
    const colors = [_]Color{
        Color.fromBgr555(0x1001), Color.fromBgr555(0x1002), Color.fromBgr555(0x1003), Color.fromBgr555(0x1004),
        Color.fromBgr555(0x1005), Color.fromBgr555(0x1006), Color.fromBgr555(0x1007), Color.fromBgr555(0x1008),
        Color.fromBgr555(0x1009), Color.fromBgr555(0x100A), Color.fromBgr555(0x100B), Color.fromBgr555(0x100C),
        Color.fromBgr555(0x100D), Color.fromBgr555(0x100E), Color.fromBgr555(0x100F), Color.fromBgr555(0x1010),
    };

    loadBgBankToBuffer(4, &colors, &mock_pal);

    // Bank 4 starts at index 64 (4 * 16)
    try std.testing.expectEqual(@as(u16, 0x1001), mock_pal[64]);
    try std.testing.expectEqual(@as(u16, 0x1010), mock_pal[79]);
    // Other banks should remain untouched
    try std.testing.expectEqual(@as(u16, 0), mock_pal[0]);
    try std.testing.expectEqual(@as(u16, 0), mock_pal[63]);
    try std.testing.expectEqual(@as(u16, 0), mock_pal[80]);
}
