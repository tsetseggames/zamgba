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

const TEXT_WINDOW = engine.TextWindow{
    .x_tiles = 2,
    .y_tiles = 11,
    .width_tiles = 26,
    .height_tiles = 7,
};

const LINE_SPACING = 2;

const PAGES = [_][]const u8{
    "ZamGBA Dialogue Engine\nMode 0 TextLayer Demo",
    "Typewriter cadence is active.\nPress A to advance page!",
    "欢迎来到 GBA 世界！\n1bpp font with zero RAM overhead.",
    "The dialogue sequence has finished.\nPress B to restart!",
};

// Validate at compile time that all dialogue pages strictly fit within window dimensions
comptime {
    engine.TextLayer.assertPagesFit(&PAGES, Font, TEXT_WINDOW, LINE_SPACING);
}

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

        // Reset VRAM allocations and clear BG VRAM hardware memory
        var vram_mgr = engine.BgVramManager.init();
        vram_mgr.reset();

        // Configure TextLayer at bottom dialogue box area using BgVramManager automated allocation:
        // Screen resolution: 30x20 tiles (240x160 px)
        // Text window: (2, 11) with size 26x7 tiles (208x56 px)
        var text_layer = try engine.TextLayer.init(&vram_mgr, .{
            .palette_bank = 0,
            .base_tile = 1,
            .line_spacing = LINE_SPACING,
            .window = TEXT_WINDOW,
        });

        text_layer.initWindow();

        var dialogue_box = engine.DialogueBox.init(.{
            .char_delay_frames = 2,
            .confirm_key = .A,
            .dismiss_key = null,
        });

        dialogue_box.start(&PAGES);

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
