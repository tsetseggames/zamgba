const std = @import("std");
const zamgba = @import("zamgba");
const hal = zamgba.hal;
const engine = zamgba.engine;
const font_ark12 = @import("font_ark12");
const Font = font_ark12.Font;

// Set up mandatory GBA ROM Header
export var gameHeader linksection(".gba.header") = hal.setupROMHeader(
    "DLGDEMO",
    "ADGE",
    "00",
    0,
);

const PAGES = [_][]const u8{
    "ZamGBA Dialogue Engine\nMode 0 TextLayer Demo",
    "Typewriter cadence is active.\nPress A to advance page!",
    "欢迎来到 GBA 世界！\n1bpp font with zero RAM overhead.",
    "The dialogue sequence has finished.\nPress B to restart!",
};

const DialogueDemoGame = struct {
    text_layer: engine.TextLayer,
    dialogue_box: engine.DialogueBox,
    input: engine.input.InputState = .{},

    pub fn init() !DialogueDemoGame {
        // Set up background palette:
        // Color 0: Dark slate blue background (0x18C6)
        // Color 1: Crisp white text foreground (0x7FFF)
        hal.MemorySections.PALRAM[0] = 0x18C6;
        hal.MemorySections.PALRAM[1] = 0x7FFF;

        // Clear Tile 0 in Charblock 0 to ensure non-window tiles remain transparent/blank
        const cb0: [*]volatile u32 = @ptrCast(@alignCast(hal.display.getCharblockPtr(0)));
        for (0..8) |i| {
            cb0[i] = 0;
        }

        // Clear Screenblock 31 to zero (points to transparent Tile 0)
        const sb31 = hal.display.getScreenblockPtr(31);
        for (0..1024) |i| {
            sb31[i] = 0;
        }

        // Configure TextLayer at bottom dialogue box area:
        // Screen resolution: 30x20 tiles (240x160 px)
        // Text window: (2, 11) with size 26x7 tiles (208x56 px)
        var text_layer = engine.TextLayer.init(.{
            .bg_id = .bg0,
            .priority = 0,
            .charblock = 0,
            .screenblock = 31,
            .palette_bank = 0,
            .base_tile = 1,
            .line_spacing = 2,
            .window = .{
                .tile_x = 2,
                .tile_y = 11,
                .tile_w = 26,
                .tile_h = 7,
            },
        });

        text_layer.initWindow();
        text_layer.clearWindow();

        var dialogue_box = engine.DialogueBox.init(.{
            .char_delay_frames = 2,
            .confirm_key = .A,
            .dismiss_key = null,
        });

        dialogue_box.start(&PAGES);

        // Configure Mode 0 and enable BG0
        hal.display.setMode0();
        hal.display.enableBgLayer(.bg0);
        hal.display.writeRegister();

        return .{
            .text_layer = text_layer,
            .dialogue_box = dialogue_box,
        };
    }

    pub fn tick(self: *DialogueDemoGame) void {
        self.input.update();

        _ = self.text_layer.stepDialogue(&self.dialogue_box, &self.input, Font);

        // Restart dialogue sequence on B press when dialogue is finished
        if (self.dialogue_box.isFinished() and self.input.isJustPressed(.B)) {
            self.dialogue_box.start(&PAGES);
        }
    }
};

export fn main() noreturn {
    engine.initHardware();
    var game = DialogueDemoGame.init() catch |err| {
        engine.log.fatal("DialogueDemoGame.init failed: {s}", .{@errorName(err)});
        while (true) {}
    };
    engine.run(&game);
}
