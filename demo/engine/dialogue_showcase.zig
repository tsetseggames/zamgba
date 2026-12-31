const std = @import("std");
const zamgba = @import("zamgba");
const hal = zamgba.hal;
const engine = zamgba.engine;
const dialogue_stage = @import("dialogue_stage");
const tsetseg_avatar = @import("tsetseg_avatar");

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
            },
        );

        return .{
            .bg_layer = bg_layer,
            .avatar = avatar,
        };
    }

    pub fn tick(self: *DialogueShowcaseGame) void {
        self.input.update();

        self.avatar.update();
        engine.drawSprite(&self.avatar);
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
