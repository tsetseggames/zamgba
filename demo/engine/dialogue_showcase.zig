const std = @import("std");
const zamgba = @import("zamgba");
const hal = zamgba.hal;
const engine = zamgba.engine;
const dialogue_stage = @import("dialogue_stage");
const tsetseg_avatar = @import("tsetseg_avatar");
const heart_sprite = @import("heart_sprite");

const Fixed24_8 = engine.physics.Fixed24_8;

// Mandatory GBA ROM Header setup
export var gameHeader linksection(".gba.header") = hal.setupROMHeader(
    "SHOWCASE",
    "ASHW",
    "00",
    0,
);

const DialogueShowcaseGame = struct {
    bg_layer: engine.TileMapLayer,
    avatar: engine.AnimatedSprite,
    hearts: [3]engine.AnimatedSprite,
    input: engine.input.InputState = .{},

    pub fn init() !DialogueShowcaseGame {
        var vram_mgr = engine.BgVramManager.init();
        vram_mgr.reset();

        // Initialize dialogue stage background map on BG1 (depth priority 2)
        const bg_layer = try engine.TileMapLayer.init(
            &vram_mgr,
            &dialogue_stage.Level_0_Dialogue_data,
            .{
                .bg_id = .bg1,
                .priority = 2,
            },
        );

        // Load shared 8-bpp sprite palette into OBJ PALRAM
        for (tsetseg_avatar.palette, 0..) |color, i| {
            hal.MemorySections.OBJ_PALRAM[i] = color;
        }

        // Position 64x64 animated avatar above the dialogue box on the left:
        // Dialogue box starts at Y=96, so Y=32 puts bottom edge at Y=96.
        // X=16 provides left-aligned layout above the dialogue box.
        const avatar = try engine.AnimatedSprite.init(
            &tsetseg_avatar.sheet,
            .static,
            Fixed24_8.fromInt(16),
            Fixed24_8.fromInt(32),
            .{
                .priority = 1,
                .palette_bank = 0,
            },
        );

        // Place 3 animated hearts on the top-left of the screen: (10, 8), (22, 8), (34, 8)
        const heart_xs = [_]i32{ 10, 22, 34 };
        var hearts: [3]engine.AnimatedSprite = undefined;
        // First heart: allocates VRAM tiles, reuses OBJ PALRAM via explicit palette_bank = 0
        hearts[0] = try engine.AnimatedSprite.init(
            &heart_sprite.sheet,
            .static,
            Fixed24_8.fromInt(heart_xs[0]),
            Fixed24_8.fromInt(8),
            .{
                .priority = 0,
                .palette_bank = 0,
            },
        );
        const heart_base_tile = hearts[0].base_tile_index;
        const heart_pal_bank = hearts[0].palette_bank;

        // Subsequent hearts share the same static VRAM tile index and palette bank
        for (1..3) |i| {
            hearts[i] = try engine.AnimatedSprite.init(
                &heart_sprite.sheet,
                .static,
                Fixed24_8.fromInt(heart_xs[i]),
                Fixed24_8.fromInt(8),
                .{
                    .tile_index = heart_base_tile,
                    .palette_bank = heart_pal_bank,
                    .priority = 0,
                    .auto_preload = false,
                },
            );
        }

        return .{
            .bg_layer = bg_layer,
            .avatar = avatar,
            .hearts = hearts,
        };
    }

    pub fn tick(self: *DialogueShowcaseGame) void {
        self.input.update();

        // Update & draw avatar
        self.avatar.update();
        engine.drawSprite(&self.avatar);

        // Update & draw 3 HUD hearts on top-left
        for (&self.hearts) |*heart| {
            heart.update();
            engine.drawUi(engine.uiSprite(heart));
        }
    }
};

export fn main() noreturn {
    engine.initHardware();
    var game = DialogueShowcaseGame.init() catch |err| {
        engine.log.fatal("DialogueShowcaseGame.init failed: {s}", .{@errorName(err)});
        while (true) {}
    };
    engine.run(&game);
}
