const std = @import("std");
const hal = @import("zamgba-hal");
const physics = @import("physics/physics.zig");
const sprite_mod = @import("sprite.zig");
const Sprite = sprite_mod.Sprite;
const StaticSprite = sprite_mod.StaticSprite;
const AnimatedSprite = sprite_mod.AnimatedSprite;

/// Concrete Screen-Space UI/HUD Sprite handle.
/// Encapsulates a pointer to either a StaticSprite or an AnimatedSprite,
/// allowing direct screen-space manipulation and rendering via `engine.drawUi`,
/// completely bypassing Camera2D viewport translation and frustum culling.
pub const UiSprite = struct {
    pub const Target = union(enum) {
        static: *StaticSprite,
        animated: *AnimatedSprite,
    };

    target: Target,

    pub fn fromStatic(spr: *StaticSprite) UiSprite {
        return .{ .target = .{ .static = spr } };
    }

    pub fn fromAnimated(spr: *AnimatedSprite) UiSprite {
        return .{ .target = .{ .animated = spr } };
    }

    pub fn init(sprite: anytype) UiSprite {
        const T = @TypeOf(sprite);
        const PtrInfo = @typeInfo(T);
        if (PtrInfo != .pointer) {
            @compileError("UiSprite.init expects a pointer (*StaticSprite or *AnimatedSprite), found: " ++ @typeName(T));
        }
        const Child = PtrInfo.pointer.child;
        if (Child == StaticSprite) {
            return fromStatic(sprite);
        } else if (Child == AnimatedSprite) {
            return fromAnimated(sprite);
        } else {
            @compileError("UiSprite only supports *StaticSprite or *AnimatedSprite, found: " ++ @typeName(T));
        }
    }

    pub fn getSprite(self: UiSprite) *Sprite {
        return switch (self.target) {
            .static => |s| &s.sprite,
            .animated => |a| &a.sprite,
        };
    }

    pub fn setPos(self: UiSprite, x: physics.Fixed24_8, y: physics.Fixed24_8) void {
        const spr = self.getSprite();
        spr.aabb.x = x;
        spr.aabb.y = y;
    }

    pub fn setScreenPos(self: UiSprite, x: i16, y: i16) void {
        self.setPos(physics.Fixed24_8.fromInt(x), physics.Fixed24_8.fromInt(y));
    }

    pub fn getScreenX(self: UiSprite) i16 {
        return @as(i16, @truncate(self.getSprite().aabb.x.toInt()));
    }

    pub fn getScreenY(self: UiSprite) i16 {
        return @as(i16, @truncate(self.getSprite().aabb.y.toInt()));
    }

    pub fn setPriority(self: UiSprite, priority: u2) void {
        switch (self.target) {
            .static => |s| s.setPriority(priority),
            .animated => |a| a.setPriority(priority),
        }
    }

    pub fn getPriority(self: UiSprite) u2 {
        return switch (self.target) {
            .static => |s| s.priority,
            .animated => |a| a.priority,
        };
    }

    /// Compiles into a GBA hardware OAM attribute directly in screen space.
    pub fn toOamAttr(self: UiSprite) hal.oam.ObjAttr {
        // Red phase stub: return empty
        _ = self;
        return .{
            .attr0 = 0,
            .attr1 = 0,
            .attr2 = 0,
            .fill = 0,
        };
    }
};

/// Helper function to construct a UiSprite wrapper for a *StaticSprite or *AnimatedSprite.
pub fn uiSprite(spr: anytype) UiSprite {
    return UiSprite.init(spr);
}

// ====================================================================
// Unit Tests (TDD Red)
// ====================================================================

test "UI001: UiSprite wraps StaticSprite with screen coordinates and priority" {
    const Fixed24_8 = @import("physics/physics.zig").Fixed24_8;
    var static_spr = try StaticSprite.init(Fixed24_8.fromInt(10), Fixed24_8.fromInt(20), 16, 16, .{
        .tile_index = 4,
        .palette_bank = 2,
        .priority = 0,
    });

    var ui_spr = uiSprite(&static_spr);

    try std.testing.expectEqual(@as(i16, 10), ui_spr.getScreenX());
    try std.testing.expectEqual(@as(i16, 20), ui_spr.getScreenY());
    try std.testing.expectEqual(@as(u2, 0), ui_spr.getPriority());

    ui_spr.setScreenPos(30, 40);
    try std.testing.expectEqual(@as(i16, 30), ui_spr.getScreenX());
    try std.testing.expectEqual(@as(i16, 40), ui_spr.getScreenY());
    // Verify underlying sprite was mutated directly without data duplication
    try std.testing.expectEqual(@as(i16, 30), static_spr.sprite.aabb.x.toInt());
    try std.testing.expectEqual(@as(i16, 40), static_spr.sprite.aabb.y.toInt());

    const attr = ui_spr.toOamAttr();
    // In GBA OAM: attr0 lower 8 bits is Y, attr1 lower 9 bits is X
    // Attr2 bits 10-11 is priority
    try std.testing.expectEqual(@as(u16, 40), attr.attr0 & 0x00FF);
    try std.testing.expectEqual(@as(u16, 30), attr.attr1 & 0x01FF);
    try std.testing.expectEqual(@as(u16, 0), (attr.attr2 >> 10) & 0x03);
}

test "UI002: UiSprite wraps AnimatedSprite and preserves tile and frame info" {
    const Fixed24_8 = @import("physics/physics.zig").Fixed24_8;
    const dummy_tiles: [64]u8 = @splat(0);
    const dummy_durations = [_]u16{100};
    const dummy_tags = [_]sprite_mod.AnimationTag{};
    const sheet = sprite_mod.SpriteSheet{
        .bpp = .bpp4,
        .width = 16,
        .height = 16,
        .tile_count_per_frame = 4,
        .frame_count = 1,
        .tiles = &dummy_tiles,
        .durations_ms = &dummy_durations,
        .tags = &dummy_tags,
    };

    var anim_spr = try AnimatedSprite.init(&sheet, .static, Fixed24_8.fromInt(5), Fixed24_8.fromInt(12), .{
        .tile_index = 8,
        .palette_bank = 3,
        .priority = 1,
        .auto_preload = false,
    });

    const ui_spr = uiSprite(&anim_spr);
    try std.testing.expectEqual(@as(i16, 5), ui_spr.getScreenX());
    try std.testing.expectEqual(@as(i16, 12), ui_spr.getScreenY());
    try std.testing.expectEqual(@as(u2, 1), ui_spr.getPriority());

    const attr = ui_spr.toOamAttr();
    try std.testing.expectEqual(@as(u16, 12), attr.attr0 & 0x00FF);
    try std.testing.expectEqual(@as(u16, 5), attr.attr1 & 0x01FF);
    try std.testing.expectEqual(@as(u16, 1), (attr.attr2 >> 10) & 0x03);
    try std.testing.expectEqual(@as(u16, 8), attr.attr2 & 0x03FF);
}

test "UI003: UiSprite toOamAttr reflects screen position updates and priority" {
    const Fixed24_8 = @import("physics/physics.zig").Fixed24_8;
    var static_spr = try StaticSprite.init(Fixed24_8.fromInt(100), Fixed24_8.fromInt(50), 8, 8, .{
        .tile_index = 1,
        .palette_bank = 0,
        .priority = 0,
    });

    var ui_spr = uiSprite(&static_spr);
    ui_spr.setPriority(2);
    try std.testing.expectEqual(@as(u2, 2), ui_spr.getPriority());
    try std.testing.expectEqual(@as(u2, 2), static_spr.priority);

    const attr = ui_spr.toOamAttr();
    try std.testing.expectEqual(@as(u16, 50), attr.attr0 & 0x00FF);
    try std.testing.expectEqual(@as(u16, 100), attr.attr1 & 0x01FF);
    try std.testing.expectEqual(@as(u16, 2), (attr.attr2 >> 10) & 0x03);
}
