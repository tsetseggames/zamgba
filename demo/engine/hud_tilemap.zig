const gba = @import("zamgba");
const hal = gba.hal;
const engine = gba.engine;
const broom = @import("tsetseg_broom");
const large_dirt_map = @import("large_dirt_map");

const Fixed24_8 = engine.physics.Fixed24_8;

// GBA ROM Header
export var gameHeader linksection(".gba.header") = hal.setupROMHeader(
    "HUDTILEMAP",
    "AHUT",
    "00",
    0,
);

// Construct a dedicated 32x32 HUD layer at compile time.
// Top 2 rows (y=0, y=1, 16px high) form a solid top status bar.
// Remaining rows (y=2..31) are transparent (tile 0).
fn createHudEntries() [1024]engine.ScreenEntry {
    var entries: [1024]engine.ScreenEntry = @splat(engine.ScreenEntry.fromRaw(0));
    for (0..2) |y| {
        for (0..30) |x| {
            const tile_idx: u10 = if (y == 0) 2 else 14;
            entries[y * 32 + x] = .{
                .tile_index = tile_idx,
                .palette_bank = 0,
                .h_flip = false,
                .v_flip = false,
            };
        }
    }
    return entries;
}

const hud_entries: [1024]engine.ScreenEntry = createHudEntries();

const hud_map_data: engine.MapLayerData = .{
    .width = 32,
    .height = 32,
    .tileset = &large_dirt_map.tileset,
    .entries = &hud_entries,
};

const Game = struct {
    player: engine.AnimatedSprite,
    camera: engine.Camera2D,
    bg_hud: engine.TileMapLayer,
    bg_world: engine.TileMapLayer,
    input: engine.input.InputState = .{},
    a_pressed_last: bool = false,

    pub fn init() !Game {
        engine.log.info("HUD TileMap Demo: Starting init", .{});

        // 1. Load sprite palette into OBJ Palette RAM
        broom.sheet.loadPalette(null);

        // 2. Configure Background VRAM Manager
        var vram_mgr = engine.BgVramManager.init();

        // 3. Configure BG0 as static HUD Layer (priority: 0)
        // Uses dedicated top-bar data; remains fixed on screen (scroll stays 0, 0).
        const hud_layer = try engine.TileMapLayer.init(&vram_mgr, &hud_map_data, .{
            .bg_id = .bg0,
            .priority = 0,
        });

        // 4. Configure BG1 as scrolling World Layer (priority: 2)
        // Uses Dirt data; tracks with the camera.
        const world_layer = try engine.TileMapLayer.init(&vram_mgr, &large_dirt_map.Level_0_Dirt_data, .{
            .bg_id = .bg1,
            .priority = 2,
        });

        // 5. Initialize player AnimatedSprite with initial priority = 1
        var player_spr = try engine.AnimatedSprite.init(
            &broom.sheet,
            .static,
            Fixed24_8.fromInt(120),
            Fixed24_8.fromInt(20), // start near the top bar
            .{ .tile_index = 0, .priority = 1 },
        );
        try player_spr.setAnimation("flying");

        // 6. Initialize Camera2D with 512x512 world bounds
        var cam = engine.Camera2D.init(Fixed24_8.zero, Fixed24_8.zero);
        cam.limits = .{
            .min_x = Fixed24_8.zero,
            .min_y = Fixed24_8.zero,
            .max_x = Fixed24_8.fromInt(512 - hal.Screen.WIDTH_PIXELS),
            .max_y = Fixed24_8.fromInt(512 - hal.Screen.HEIGHT_PIXELS),
        };
        cam.smooth_speed = Fixed24_8.fromFloat(0.125);
        cam.centerOn(player_spr.sprite.aabb.x, player_spr.sprite.aabb.y);

        engine.log.info("HUD TileMap Demo: Init finished. Press A to toggle player priority (0 vs 1).", .{});

        return .{
            .player = player_spr,
            .camera = cam,
            .bg_hud = hud_layer,
            .bg_world = world_layer,
        };
    }

    pub fn tick(self: *@This()) void {
        self.input.update();

        // 1. Move player with D-Pad
        const speed: i32 = 2;
        var x = self.player.sprite.aabb.x.toInt();
        var y = self.player.sprite.aabb.y.toInt();

        if (self.input.isPressed(.Left)) {
            x -= speed;
            self.player.sprite.h_flip = true;
        }
        if (self.input.isPressed(.Right)) {
            x += speed;
            self.player.sprite.h_flip = false;
        }
        if (self.input.isPressed(.Up)) y -= speed;
        if (self.input.isPressed(.Down)) y += speed;

        // Clamp within 512x512 world
        const max_x: i32 = 512 - @as(i32, @intCast(self.player.sprite.aabb.width));
        const max_y: i32 = 512 - @as(i32, @intCast(self.player.sprite.aabb.height));
        if (x < 0) x = 0;
        if (x > max_x) x = max_x;
        if (y < 0) y = 0;
        if (y > max_y) y = max_y;

        self.player.sprite.aabb.x = Fixed24_8.fromInt(x);
        self.player.sprite.aabb.y = Fixed24_8.fromInt(y);

        // 2. Press A button to toggle Player rendering priority (0 vs 1)
        const a_pressed = self.input.isPressed(.A);
        if (a_pressed and !self.a_pressed_last) {
            const current_p = self.player.priority;
            const new_p: u2 = if (current_p == 0) 1 else 0;
            self.player.setPriority(new_p);
            engine.log.info("Toggled Player priority to: {d} (0=Foreground, 1=Behind HUD BG0)", .{new_p});
        }
        self.a_pressed_last = a_pressed;

        // 3. Camera follows player
        self.camera.follow(self.player.sprite.aabb);
        self.camera.update();

        // 4. Apply camera ONLY to world layer. HUD layer (BG0) remains un-scrolled at (0, 0)
        self.camera.applyToTileMap(&self.bg_world);
        engine.setCamera(&self.camera);

        // 5. Update animation and submit player sprite
        self.player.update();
        engine.drawSprite(&self.player);
    }
};

export fn main() noreturn {
    engine.initHardware();
    var game = Game.init() catch |err| {
        engine.log.fatal("Game.init failed: {s}", .{@errorName(err)});
        while (true) {}
    };
    engine.run(&game);
}
