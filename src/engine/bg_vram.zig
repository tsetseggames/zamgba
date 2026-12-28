const std = @import("std");
const hal = @import("zamgba-hal");

pub const BgVramError = error{
    OutOfCharblocks,
    OutOfScreenblocks,
    OutOfBgLayers,
    Conflict,
};

/// Automated Mode 0 Background VRAM Layout and Resource Manager.
/// Manages Charblock (CBB 0..3), Screenblock (SBB 0..31), and BG channel (BG0..BG3) allocations,
/// automatically handling resource deduplication, multi-screenblock contiguous layout,
/// and mutual CBB/SBB overlap conflict prevention.
pub const BgVramManager = struct {
    cbb_occupied: [4]bool = @splat(false),
    cbb_resources: [4]?*const anyopaque = @splat(null),
    sbb_occupied: [32]bool = @splat(false),
    sbb_map_occupied: [32]bool = @splat(false),
    bg_occupied: [4]bool = @splat(false),

    pub fn init() BgVramManager {
        return .{};
    }

    pub fn reset(self: *BgVramManager) void {
        self.* = .{};
        hal.display.clearBgVram();
    }

    /// Returns the number of contiguous 2 KB Screenblocks required by a given BgSize.
    pub fn screenblockCount(size: hal.display.BgSize) u6 {
        return switch (size) {
            .size_32x32 => 1,
            .size_64x32 => 2,
            .size_32x64 => 2,
            .size_64x64 => 4,
        };
    }

    /// Allocates an unoccupied Charblock (0..3) without associating it with a fixed resource
    /// (e.g. for dynamic soft-rasterized layers such as TextLayer).
    pub fn allocateCharblock(self: *BgVramManager) BgVramError!u2 {
        for (0..4) |i| {
            if (self.cbb_occupied[i]) continue;
            var sbb_conflict = false;
            for (0..8) |s| {
                if (self.sbb_occupied[i * 8 + s]) {
                    sbb_conflict = true;
                    break;
                }
            }
            if (sbb_conflict) continue;

            self.cbb_occupied[i] = true;
            self.cbb_resources[i] = null;
            for (0..8) |s| {
                self.sbb_occupied[i * 8 + s] = true;
            }
            return @as(u2, @intCast(i));
        }

        return error.OutOfCharblocks;
    }

    /// Allocates or retrieves an existing Charblock (0..3) for the given resource pointer (e.g. *const TileSet).
    /// If the resource is already allocated to a Charblock, returns the same Charblock (deduplication).
    pub fn allocateResource(self: *BgVramManager, resource_ptr: *const anyopaque) BgVramError!u2 {
        // 1. Deduplication check: return existing Charblock if resource was already assigned
        for (0..4) |i| {
            if (self.cbb_occupied[i] and self.cbb_resources[i] == resource_ptr) {
                return @as(u2, @intCast(i));
            }
        }

        // 2. Find lowest free CBB whose corresponding 8 SBBs are completely unallocated
        for (0..4) |i| {
            if (self.cbb_occupied[i]) continue;
            var sbb_conflict = false;
            for (0..8) |s| {
                if (self.sbb_occupied[i * 8 + s]) {
                    sbb_conflict = true;
                    break;
                }
            }
            if (sbb_conflict) continue;

            self.cbb_occupied[i] = true;
            self.cbb_resources[i] = resource_ptr;
            for (0..8) |s| {
                self.sbb_occupied[i * 8 + s] = true;
            }
            return @as(u2, @intCast(i));
        }

        return error.OutOfCharblocks;
    }

    /// Helper for typed TileSet allocation (accepts any pointer type).
    pub fn allocateTileSet(self: *BgVramManager, tileset: anytype) BgVramError!u2 {
        return self.allocateResource(@ptrCast(tileset));
    }

    /// Allocates contiguous Screenblocks (0..31) for the requested background size.
    pub fn allocateScreenblocks(self: *BgVramManager, size: hal.display.BgSize) BgVramError!u5 {
        const count = screenblockCount(size);
        var i: usize = 0;
        while (i + count <= 32) : (i += 1) {
            var fits = true;
            for (0..count) |offset| {
                if (self.sbb_occupied[i + offset]) {
                    fits = false;
                    break;
                }
            }
            if (fits) {
                for (0..count) |offset| {
                    self.sbb_occupied[i + offset] = true;
                    self.sbb_map_occupied[i + offset] = true;
                }
                return @as(u5, @intCast(i));
            }
        }
        return error.OutOfScreenblocks;
    }

    /// Allocates the next available hardware BG channel (bg0..bg3).
    pub fn allocateBgId(self: *BgVramManager) BgVramError!hal.display.BgId {
        const bg_ids = [_]hal.display.BgId{ .bg0, .bg1, .bg2, .bg3 };
        for (0..4) |i| {
            if (!self.bg_occupied[i]) {
                self.bg_occupied[i] = true;
                return bg_ids[i];
            }
        }
        return error.OutOfBgLayers;
    }

    /// Claims a specific hardware BG channel, erroring on conflict.
    pub fn claimBgId(self: *BgVramManager, bg_id: hal.display.BgId) BgVramError!void {
        const idx = @backingInt(bg_id);
        if (self.bg_occupied[idx]) return error.Conflict;
        self.bg_occupied[idx] = true;
    }

    /// Manually marks a Charblock as occupied, associating it with an optional resource pointer.
    pub fn markCharblockOccupied(self: *BgVramManager, cbb: u2, resource_ptr: ?*const anyopaque) BgVramError!void {
        if (self.cbb_occupied[cbb]) {
            if (resource_ptr != null and self.cbb_resources[cbb] == resource_ptr) {
                return;
            }
            return error.Conflict;
        }
        for (0..8) |s| {
            if (self.sbb_occupied[@as(usize, cbb) * 8 + s]) {
                return error.Conflict;
            }
        }
        self.cbb_occupied[cbb] = true;
        self.cbb_resources[cbb] = resource_ptr;
        for (0..8) |s| {
            self.sbb_occupied[@as(usize, cbb) * 8 + s] = true;
        }
    }

    /// Manually marks contiguous Screenblocks as occupied.
    pub fn markScreenblocksOccupied(self: *BgVramManager, base_sbb: u5, count: u6) BgVramError!void {
        if (@as(u6, base_sbb) + count > 32) return error.Conflict;
        for (0..count) |offset| {
            if (self.sbb_occupied[base_sbb + offset]) return error.Conflict;
        }
        for (0..count) |offset| {
            self.sbb_occupied[base_sbb + offset] = true;
            self.sbb_map_occupied[base_sbb + offset] = true;
        }
    }

    /// Manually marks a hardware BG channel as occupied.
    pub fn markBgIdOccupied(self: *BgVramManager, bg_id: hal.display.BgId) BgVramError!void {
        return self.claimBgId(bg_id);
    }
};

// ===================================================================
// BgVramManager Unit Tests (BVM001 - BVM006)
// ===================================================================

test "BVM001: BgVramManager tileset deduplication in Charblock allocation" {
    var mgr = BgVramManager.init();

    const dummy_resource1: u32 = 0x1234;
    const dummy_resource2: u32 = 0x5678;

    const cbb1 = try mgr.allocateResource(&dummy_resource1);
    const cbb1_dup = try mgr.allocateResource(&dummy_resource1);
    try std.testing.expectEqual(cbb1, cbb1_dup);

    const cbb2 = try mgr.allocateResource(&dummy_resource2);
    try std.testing.expect(cbb1 != cbb2);

    const cbb2_dup = try mgr.allocateResource(&dummy_resource2);
    try std.testing.expectEqual(cbb2, cbb2_dup);
}

test "BVM002: BgVramManager screenblock allocation sizing and non-overlap" {
    try std.testing.expectEqual(@as(u6, 1), BgVramManager.screenblockCount(.size_32x32));
    try std.testing.expectEqual(@as(u6, 2), BgVramManager.screenblockCount(.size_64x32));
    try std.testing.expectEqual(@as(u6, 2), BgVramManager.screenblockCount(.size_32x64));
    try std.testing.expectEqual(@as(u6, 4), BgVramManager.screenblockCount(.size_64x64));

    var mgr = BgVramManager.init();

    const sbb1 = try mgr.allocateScreenblocks(.size_32x32);
    const sbb2 = try mgr.allocateScreenblocks(.size_64x32);
    const sbb3 = try mgr.allocateScreenblocks(.size_32x64);
    const sbb4 = try mgr.allocateScreenblocks(.size_64x64);

    try std.testing.expect(sbb2 >= sbb1 + 1);
    try std.testing.expect(sbb3 >= sbb2 + 2);
    try std.testing.expect(sbb4 >= sbb3 + 2);
    try std.testing.expect(@as(u6, sbb4) + 4 <= 32);
}

test "BVM003: BgVramManager memory overlap conflict prevention between CBB and SBB" {
    var mgr = BgVramManager.init();

    const dummy_resource: u32 = 0xCAFE;

    // Allocate CBB 0 for resource (occupies SBB 0..7)
    const cbb = try mgr.allocateResource(&dummy_resource);
    try std.testing.expectEqual(@as(u2, 0), cbb);

    // Any subsequent screenblock allocation must NOT fall into SBB 0..7
    const sbb = try mgr.allocateScreenblocks(.size_32x32);
    try std.testing.expect(sbb >= 8);
}

test "BVM004: BgVramManager out-of-resource error reporting" {
    var mgr = BgVramManager.init();

    // 1. BG Layer channel exhaustion: max 4 layers (bg0..bg3)
    _ = try mgr.allocateBgId();
    _ = try mgr.allocateBgId();
    _ = try mgr.allocateBgId();
    _ = try mgr.allocateBgId();
    try std.testing.expectError(error.OutOfBgLayers, mgr.allocateBgId());

    // 2. Charblock exhaustion: max 4 CBBs
    const dummy_res1: u32 = 1;
    const dummy_res2: u32 = 2;
    const dummy_res3: u32 = 3;
    const dummy_res4: u32 = 4;
    const dummy_res5: u32 = 5;

    var mgr2 = BgVramManager.init();
    _ = try mgr2.allocateResource(&dummy_res1);
    _ = try mgr2.allocateResource(&dummy_res2);
    _ = try mgr2.allocateResource(&dummy_res3);
    _ = try mgr2.allocateResource(&dummy_res4);
    try std.testing.expectError(error.OutOfCharblocks, mgr2.allocateResource(&dummy_res5));

    // 3. Screenblock exhaustion: 32 SBBs total.
    // Allocating 8 x 64x64 maps (8 * 4 = 32 SBBs) consumes all SBBs.
    var mgr3 = BgVramManager.init();
    for (0..8) |_| {
        _ = try mgr3.allocateScreenblocks(.size_64x64);
    }
    try std.testing.expectError(error.OutOfScreenblocks, mgr3.allocateScreenblocks(.size_32x32));
}

test "BVM005: BgVramManager manual placement and conflict rejection" {
    var mgr = BgVramManager.init();

    const dummy_res1: u32 = 10;
    const dummy_res2: u32 = 20;

    // 1. Manual BG channel reservation and conflict
    try mgr.markBgIdOccupied(.bg2);
    try std.testing.expectError(error.Conflict, mgr.markBgIdOccupied(.bg2));
    const auto_bg = try mgr.allocateBgId();
    try std.testing.expect(auto_bg != .bg2);

    // 2. Manual Charblock reservation and conflict
    try mgr.markCharblockOccupied(0, &dummy_res1);
    try std.testing.expectError(error.Conflict, mgr.markCharblockOccupied(0, &dummy_res2));

    // 3. Manual Screenblock reservation in reserved CBB 0 (SBB 0..7) should conflict
    try std.testing.expectError(error.Conflict, mgr.markScreenblocksOccupied(0, 4));

    // 4. Valid manual Screenblock reservation
    try mgr.markScreenblocksOccupied(20, 4);
    try std.testing.expectError(error.Conflict, mgr.markScreenblocksOccupied(22, 2));
}

test "BVM006: BgVramManager.reset resets allocation states and clears hardware BG VRAM" {
    var mgr = BgVramManager.init();

    const dummy_res: u32 = 99;

    _ = try mgr.allocateResource(&dummy_res);
    _ = try mgr.allocateScreenblocks(.size_64x64);
    _ = try mgr.allocateBgId();

    try std.testing.expect(mgr.cbb_occupied[0]);
    try std.testing.expect(mgr.sbb_occupied[0]);
    try std.testing.expect(mgr.bg_occupied[0]);

    hal.display.bg_vram_cleared = false;
    mgr.reset();

    for (0..4) |i| {
        try std.testing.expect(!mgr.cbb_occupied[i]);
        try std.testing.expect(mgr.cbb_resources[i] == null);
        try std.testing.expect(!mgr.bg_occupied[i]);
    }
    for (0..32) |i| {
        try std.testing.expect(!mgr.sbb_occupied[i]);
        try std.testing.expect(!mgr.sbb_map_occupied[i]);
    }
    try std.testing.expect(hal.display.bg_vram_cleared);
}
