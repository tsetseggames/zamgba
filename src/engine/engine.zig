const std = @import("std");
const hal = @import("zamgba-hal");

pub const sprite_mod = @import("sprite.zig");
pub const Sprite = sprite_mod.Sprite;
pub const StaticSprite = sprite_mod.StaticSprite;
pub const AnimatedSprite = sprite_mod.AnimatedSprite;
pub const SpriteSheet = sprite_mod.SpriteSheet;
pub const AnimationTag = sprite_mod.AnimationTag;
pub const AnimationDirection = sprite_mod.AnimationDirection;
pub const AnimationMode = sprite_mod.AnimationMode;
pub const SpriteError = sprite_mod.SpriteError;
pub const palette = @import("palette.zig");
pub const ui_sprite = @import("ui_sprite.zig");
pub const UiSprite = ui_sprite.UiSprite;
pub const uiSprite = ui_sprite.uiSprite;

pub const bg_vram = @import("bg_vram.zig");
pub const BgVramManager = bg_vram.BgVramManager;
pub const BgVramError = bg_vram.BgVramError;

pub const tilemap = @import("tilemap.zig");
pub const ScreenEntry = tilemap.ScreenEntry;
pub const TileSet = tilemap.TileSet;
pub const MapLayerData = tilemap.MapLayerData;
pub const TileMapLayer = tilemap.TileMapLayer;
pub const TileData = tilemap.TileData;
pub const Tile4bpp = tilemap.Tile4bpp;
pub const Tile8bpp = tilemap.Tile8bpp;
pub const mapSizeFromBgSize = tilemap.mapSizeFromBgSize;
pub const EMPTY_TILE_INDEX = tilemap.EMPTY_TILE_INDEX;
pub const Color = gfx2d.Color;

pub const dialogue = @import("dialogue.zig");
pub const DialogueBox = dialogue.DialogueBox;
pub const DialogueBoxConfig = dialogue.DialogueBoxConfig;
pub const DialogueState = dialogue.DialogueState;
pub const DialogueUpdateStatus = dialogue.DialogueUpdateStatus;

pub const text_layer = @import("text_layer.zig");
pub const TextLayer = text_layer.TextLayer;
pub const TextLayerOptions = text_layer.TextLayerOptions;
pub const TextWindow = text_layer.TextWindow;
pub const PageFitStatus = text_layer.PageFitStatus;
pub const PageValidationResult = text_layer.PageValidationResult;
pub const validatePages = text_layer.validatePages;
pub const assertPagesFit = text_layer.assertPagesFit;

pub const camera = @import("camera.zig");
pub const Camera2D = camera.Camera2D;
pub const CameraLimits = camera.CameraLimits;
pub const DragMargin = camera.DragMargin;

pub var active_camera: ?*Camera2D = null;
pub var shadow_oam: [hal.oam.TOTAL_SPRITES]hal.oam.ObjAttr = undefined;
pub var sprite_count: usize = 0;
pub var is_initialized: bool = false;

/// Sets or unsets the globally active rendering camera.
pub fn setCamera(cam: ?*Camera2D) void {
    active_camera = cam;
}

/// Returns the currently active rendering camera, or null.
pub fn getCamera() ?*Camera2D {
    return active_camera;
}

/// Initializes the global engine state, resets subsystem allocators and queues, and configures hardware display registers.
pub fn initHardware() void {
    if (hal.specs.is_gba_target) {
        _ = hal.mgba.log.init();
        hal.display.setMode0();
        hal.display.enableSpriteLayer();
        hal.display.setSpriteMapping(.linear_1d);
        hal.display.writeRegister();
    }

    for (&shadow_oam) |*obj| {
        obj.* = .{
            .attr0 = 160, // Pushed offscreen
            .attr1 = 0,
            .attr2 = 0,
            .fill = 0,
        };
    }
    sprite_count = 0;
    active_camera = null;
    vram_allocator.reset();
    palette.palette_allocator.reset();
    dma_queue.global_queue.reset();
    is_initialized = true;
}

/// Controls forced blanking via the display controller.
/// When enabled, video rendering is turned off to prevent tearing during scene transitions
/// and bulk VRAM operations.
pub fn setForcedBlank(enable: bool) void {
    hal.display.setForcedBlank(enable);
}

/// Checks if forced blanking is currently enabled.
pub fn isForcedBlank() bool {
    return hal.display.isForcedBlank();
}

/// Hides all unused sprite slots offscreen in shadow OAM.
/// Pushes all unrendered shadow OAM slots offscreen (attr0 = 160).
pub fn hideUnusedSprites() void {
    for (shadow_oam[sprite_count..]) |*obj| {
        obj.attr0 = 160;
    }
}

/// Completes the frame lifecycle:
/// 1. Waits for VBlank.
/// 2. Flushes staged DMA transfer queue to VRAM.
/// 3. Hides any unused shadow OAM slots offscreen.
/// 4. Flushes staged shadow OAM to GBA hardware OAM.
/// 5. Resets dynamic frame sprite counter.
pub fn nextFrame() void {
    // Wait for VBlank
    hal.waitForVBlank();

    // Flush DMA transfers to VRAM during VBlank
    dma_queue.global_queue.flush();

    // Park any unrendered shadow OAM slots offscreen before hardware flush
    hideUnusedSprites();

    // Flush shadow memory to hardware
    const hw_oam = @as([*]volatile hal.oam.ObjAttr, @ptrCast(@alignCast(hal.MemorySections.OAM)));
    for (shadow_oam, 0..) |obj, i| {
        hw_oam[i] = obj;
    }

    // Reset the sprite count so the next frame draws from slot 0
    sprite_count = 0;
}

/// Enqueues a DMA memory transfer to be executed during the upcoming VBlank.
pub fn enqueueDmaTask(task: hal.dma.DmaTask) dma_queue.DmaQueueError!void {
    return dma_queue.global_queue.enqueue(task);
}

/// Enqueues a raw byte transfer via DMA to be executed during the upcoming VBlank.
pub fn enqueueDmaBytes(src: [*]const u8, dest: [*]volatile u8, bytes: u16) dma_queue.DmaQueueError!void {
    return dma_queue.global_queue.enqueueBytes(src, dest, bytes);
}

/// Sets the maximum bytes permitted for DMA streaming transfer in a single VBlank.
pub fn setDmaVblankBudget(bytes: usize) void {
    dma_queue.global_queue.setMaxBytesPerVblank(bytes);
}

/// Registers a sprite to be rendered in the current frame.
/// Dynamically maps the high-level sprite into the next available OAM slot,
/// performing camera-aware frustum culling and coordinate transformation when a camera is active.
pub fn drawSprite(spr: anytype) void {
    const T = @TypeOf(spr);
    const PtrInfo = @typeInfo(T);
    const TargetType = if (PtrInfo == .pointer) PtrInfo.pointer.child else T;

    const aabb: physics.AABB = switch (TargetType) {
        StaticSprite => spr.sprite.aabb,
        AnimatedSprite => spr.sprite.aabb,
        else => @compileError("engine.drawSprite only accepts *StaticSprite or *AnimatedSprite, found: " ++ @typeName(TargetType)),
    };

    if (sprite_count >= hal.oam.TOTAL_SPRITES) return; // GBA hardware limit

    if (active_camera) |cam| {
        if (!cam.isAABBVisible(aabb)) return;
        var raw_attr = spr.toOamAttr();
        const screen_pos = cam.worldToScreen(aabb.x, aabb.y);
        const screen_y_hw: u16 = @as(u16, @bitCast(@as(i16, @truncate(screen_pos.y)))) & 0x00FF;
        const screen_x_hw: u16 = @as(u16, @bitCast(@as(i16, @truncate(screen_pos.x)))) & 0x01FF;
        raw_attr.attr0 = (raw_attr.attr0 & 0xFF00) | screen_y_hw;
        raw_attr.attr1 = (raw_attr.attr1 & 0xFE00) | screen_x_hw;
        shadow_oam[sprite_count] = raw_attr;
        sprite_count += 1;
        return;
    }

    shadow_oam[sprite_count] = spr.toOamAttr();
    sprite_count += 1;
}

/// Registers a screen-space UI sprite to be rendered in the current frame.
/// Bypasses Camera2D viewport translation and frustum culling.
pub fn drawUi(ui: UiSprite) void {
    if (sprite_count >= hal.oam.TOTAL_SPRITES) return;
    shadow_oam[sprite_count] = ui.toOamAttr();
    sprite_count += 1;
}

/// Starts the game loop using the global engine singleton.
/// Supports either:
/// 1. A static namespace/type with a public `tick() void` function (e.g. `@This()`).
/// 2. An instantiated struct pointer with a public `tick(self) void` method (e.g. `&game`).
pub fn run(context: anytype) noreturn {
    const T = @TypeOf(context);
    if (T == type) {
        // Static namespace/file context
        const has_tick = @hasDecl(context, "tick");
        if (!has_tick) {
            @compileError("Context type must define a public 'tick() void' function.");
        }
        while (true) {
            context.tick();
            nextFrame();
        }
    } else {
        // Instantiated object context
        const PtrInfo = @typeInfo(T);
        if (PtrInfo != .pointer) {
            @compileError("engine.run must be passed a pointer for struct instances (e.g., &game).");
        }
        const ChildType = PtrInfo.pointer.child;
        const has_tick = @hasDecl(ChildType, "tick");
        if (!has_tick) {
            @compileError("Instance type must define a public 'tick() void' method.");
        }
        while (true) {
            context.tick();
            nextFrame();
        }
    }
}

pub const gfx2d = @import("gfx2d/gfx2d.zig");
pub const input = @import("input.zig");
pub const physics = @import("physics/physics.zig");
pub const log = @import("log.zig");
pub const vram_allocator = gfx2d.vram_allocator;
pub const palette_allocator = &palette.palette_allocator;
pub const dma_queue = gfx2d.dma_queue;

test {
    _ = physics;
    _ = @import("sprite.zig");
    _ = palette;
    _ = tilemap;
    _ = camera;
    _ = gfx2d;
    _ = log;
    _ = dialogue;
    _ = text_layer;
}

test "ENG001: Engine singleton initHardware and drawSprite staging" {
    initHardware();
    try std.testing.expect(is_initialized);
    try std.testing.expectEqual(@as(usize, 0), sprite_count);

    // Verify all 128 shadow OAM entries were pushed offscreen (attr0 = 160)
    for (shadow_oam) |obj| {
        try std.testing.expectEqual(@as(u16, 160), obj.attr0);
    }

    const test_spr = try StaticSprite.init(physics.Fixed24_8.fromInt(10), physics.Fixed24_8.fromInt(20), 8, 8, .{});
    drawSprite(&test_spr);
    try std.testing.expectEqual(@as(usize, 1), sprite_count);
    try std.testing.expectEqual(@as(u16, 20), shadow_oam[0].attr0 & 0x00FF);
    try std.testing.expectEqual(@as(u16, 10), shadow_oam[0].attr1 & 0x01FF);
}

test "ENG002: Engine setForcedBlank and isForcedBlank proxy to display" {
    hal.display.value = 0;

    try std.testing.expect(!isForcedBlank());
    setForcedBlank(true);
    try std.testing.expect(isForcedBlank());
    try std.testing.expect(hal.display.isForcedBlank());

    setForcedBlank(false);
    try std.testing.expect(!isForcedBlank());
    try std.testing.expect(!hal.display.isForcedBlank());
}

test "ENG010: engine.drawUi stages UiSprite to shadow OAM bypassing active camera culling" {
    initHardware();

    const Fixed24_8 = @import("physics/physics.zig").Fixed24_8;

    // Setup an active camera located far away in world space (x=5000, y=5000)
    var cam = Camera2D.init(Fixed24_8.fromInt(5000), Fixed24_8.fromInt(5000));
    setCamera(&cam);

    var static_spr = try StaticSprite.init(Fixed24_8.fromInt(0), Fixed24_8.fromInt(0), 16, 16, .{
        .tile_index = 2,
        .palette_bank = 1,
    });

    // 1. Calling standard drawSprite on static_spr should be culled because world pos (0,0) is outside camera (5000,5000)
    drawSprite(&static_spr);
    try std.testing.expectEqual(@as(usize, 0), sprite_count);

    // 2. Calling drawUi on ui_spr must NOT be culled and must be staged directly to shadow_oam
    const ui_spr = ui_sprite.uiSprite(&static_spr);
    ui_spr.setScreenPos(25, 15);

    drawUi(ui_spr);
    try std.testing.expectEqual(@as(usize, 1), sprite_count);
    try std.testing.expectEqual(@as(u16, 15), shadow_oam[0].attr0 & 0x00FF);
    try std.testing.expectEqual(@as(u16, 25), shadow_oam[0].attr1 & 0x01FF);
    try std.testing.expectEqual(@as(u16, 0), (shadow_oam[0].attr2 >> 10) & 0x03);
}

test "[ENG011: hideUnusedSprites pushes remaining and unrendered shadow OAM slots offscreen]" {
    initHardware();

    const test_spr = try StaticSprite.init(physics.Fixed24_8.fromInt(10), physics.Fixed24_8.fromInt(20), 8, 8, .{});
    drawSprite(&test_spr);
    try std.testing.expectEqual(@as(usize, 1), sprite_count);
    try std.testing.expectEqual(@as(u16, 20), shadow_oam[0].attr0 & 0x00FF);

    // Frame 1 ends: hideUnusedSprites() hides slots from sprite_count (1) to TOTAL_SPRITES (128)
    hideUnusedSprites();
    try std.testing.expectEqual(@as(u16, 20), shadow_oam[0].attr0 & 0x00FF);
    try std.testing.expectEqual(@as(u16, 160), shadow_oam[1].attr0);

    // Frame 2 begins: 0 sprites drawn (sprite_count is reset to 0)
    sprite_count = 0;
    // Frame 2 ends: hideUnusedSprites() should hide slots from 0 to 128
    hideUnusedSprites();
    // shadow_oam[0] must now be pushed offscreen (attr0 == 160)
    try std.testing.expectEqual(@as(u16, 160), shadow_oam[0].attr0);
}
