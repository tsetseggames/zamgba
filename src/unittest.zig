const std = @import("std");

test {
    _ = @import("zamgba-hal");
    _ = @import("engine/gfx2d/vram_allocator.zig");
    _ = @import("engine/gfx2d/dma_queue.zig");
    _ = @import("engine/palette.zig");
    _ = @import("engine/bg_vram.zig");
    _ = @import("engine/tilemap.zig");
    _ = @import("engine/camera.zig");
    _ = @import("engine/gfx2d/gfx2d.zig");
    _ = @import("engine/sprite.zig");
    _ = @import("engine/ui_sprite.zig");
    _ = @import("engine/dialogue.zig");
    _ = @import("engine/text_layer.zig");
    _ = @import("engine/engine.zig");
    _ = @import("engine/log.zig");
    _ = @import("engine/physics/math.zig");
    _ = @import("engine/physics/aabb.zig");
    _ = @import("engine/physics/map.zig");
    _ = @import("engine/physics/layer.zig");
    _ = @import("engine/physics/overlap.zig");
}
