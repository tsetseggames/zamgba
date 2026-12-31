const std = @import("std");
const zamgba = @import("zamgba");
const hal = zamgba.hal;
const engine = zamgba.engine;
const dialogue_stage = @import("dialogue_stage");

// Mandatory GBA ROM Header setup
export var gameHeader linksection(".gba.header") = hal.setupROMHeader(
    "SHOWCASE",
    "ASHW",
    "00",
    0,
);

const DialogueShowcaseGame = struct {
    bg_layer: engine.TileMapLayer,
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

        return .{
            .bg_layer = bg_layer,
        };
    }

    pub fn tick(self: *DialogueShowcaseGame) void {
        self.input.update();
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
