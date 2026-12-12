const gba = @import("zamgba");
const hal = gba.hal;
const engine = gba.engine;
const broom = @import("tsetseg_broom");
const large_dirt_map = @import("large_dirt_map");

const Fixed24_8 = engine.physics.Fixed24_8;
const Color = engine.Color;

// GBA ROM Header
export var gameHeader linksection(".gba.header") = hal.setupROMHeader(
    "HUDSPRITE",
    "AHUD",
    "00",
    0,
);

const Game = struct {
    player: engine.AnimatedSprite,
    camera: engine.Camera2D,
    bg_layer: engine.TileMapLayer,
    hud_hearts: [3]engine.StaticSprite,
    input: engine.input.InputState = .{},

    pub fn init() !Game {
        engine.log.info("HUD Sprite Demo: Starting init", .{});

        // 1. Load player sprite palette into OBJ Palette RAM (bank 0)
        broom.sheet.loadPalette(null);

        // 2. Configure Background layer (BG1, priority 2)
        var vram_mgr = engine.BgVramManager.init();
        const bg = try engine.TileMapLayer.init(&vram_mgr, &large_dirt_map.Level_0_Background_data, .{
            .bg_id = .bg1,
            .priority = 2,
        });

        // 3. Initialize player AnimatedSprite (flying broom in world space)
        // Broom uses 8-bpp 32x32 tiles spanning tile indices 0..255.
        var player_spr = try engine.AnimatedSprite.init(
            &broom.sheet,
            .static,
            Fixed24_8.fromInt(120),
            Fixed24_8.fromInt(100),
            .{ .tile_index = 0, .priority = 1 },
        );
        try player_spr.setAnimation("flying");

        // 4. Initialize 3 screen-space HUD StaticSprites in top-right: (190, 8), (204, 8), (218, 8)
        // We use tile index 300 (above the broom's 0..255 range) and palette bank 1.
        // All 3 hearts can share the same tile graphic in VRAM.
        const HUD_TILE_INDEX: u16 = 300;
        const hud_positions = [_]i32{ 190, 204, 218 };
        var hearts: [3]engine.StaticSprite = undefined;
        for (hud_positions, 0..) |pos_x, i| {
            hearts[i] = try engine.StaticSprite.init(
                Fixed24_8.fromInt(pos_x),
                Fixed24_8.fromInt(8),
                8,
                8,
                .{
                    .tile_index = HUD_TILE_INDEX,
                    .palette_bank = 1,
                    .priority = 0,
                },
            );
        }

        // Fill HUD tile with solid RED color in OBJ VRAM and palette bank 1
        try hearts[0].fillSolidColor(Color.RED);

        // 5. Initialize Camera2D with 512x512 world bounds
        var cam = engine.Camera2D.init(Fixed24_8.zero, Fixed24_8.zero);
        cam.limits = .{
            .min_x = Fixed24_8.zero,
            .min_y = Fixed24_8.zero,
            .max_x = Fixed24_8.fromInt(512 - hal.Screen.WIDTH_PIXELS),
            .max_y = Fixed24_8.fromInt(512 - hal.Screen.HEIGHT_PIXELS),
        };
        cam.smooth_speed = Fixed24_8.fromFloat(0.125);
        cam.centerOn(player_spr.sprite.aabb.x, player_spr.sprite.aabb.y);

        engine.log.info("HUD Sprite Demo: Init finished", .{});

        return .{
            .player = player_spr,
            .camera = cam,
            .bg_layer = bg,
            .hud_hearts = hearts,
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

        // Clamp player within 512x512 world boundaries
        const max_x: i32 = 512 - @as(i32, @intCast(self.player.sprite.aabb.width));
        const max_y: i32 = 512 - @as(i32, @intCast(self.player.sprite.aabb.height));
        if (x < 0) x = 0;
        if (x > max_x) x = max_x;
        if (y < 0) y = 0;
        if (y > max_y) y = max_y;

        self.player.sprite.aabb.x = Fixed24_8.fromInt(x);
        self.player.sprite.aabb.y = Fixed24_8.fromInt(y);

        // 2. Camera smoothly follows the player
        self.camera.follow(self.player.sprite.aabb);
        self.camera.update();
        self.camera.applyToTileMap(&self.bg_layer);
        engine.setCamera(&self.camera);

        // 3. Update player animation
        self.player.update();

        // 4. Submit player sprite (world space, subject to camera and frustum culling)
        engine.drawSprite(&self.player);

        // 5. Submit 3 HUD heart sprites (screen space, bypassing camera translation)
        for (&self.hud_hearts) |*heart| {
            engine.drawUi(engine.uiSprite(heart));
        }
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
