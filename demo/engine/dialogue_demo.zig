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

const CURSOR_TILE_INDEX: u16 = 0;
const CURSOR_X: i32 = 214;
const CURSOR_Y: i32 = 134;

// 8x8 4bpp tile data for downward-pointing prompt cursor (▼)
// Row 0: . . . . . . . . (blank)
// Row 1: . 1 1 1 1 1 1 . (6px wide top base)
// Row 2: . . 1 1 1 1 . . (4px wide middle)
// Row 3: . . . 1 1 . . . (2px wide tip)
// Rows 4-7: . . . . . . . . (blank)
const TRIANGLE_TILE = [8]u32{
    0x00000000,
    0x01111110,
    0x00111100,
    0x00011000,
    0x00000000,
    0x00000000,
    0x00000000,
    0x00000000,
};

const DialogueDemoGame = struct {
    text_layer: engine.TextLayer,
    dialogue_box: engine.DialogueBox,
    cursor_sprite: engine.StaticSprite,
    blink_timer: u8 = 0,
    input: engine.input.InputState = .{},

    pub fn init() !DialogueDemoGame {
        // Set up background palette:
        // Color 0: Dark slate blue background (0x18C6)
        // Color 1: Crisp white text foreground (0x7FFF)
        hal.MemorySections.PALRAM[0] = 0x18C6;
        hal.MemorySections.PALRAM[1] = 0x7FFF;

        // Set up OBJ palette:
        // Bank 0, Color 1: Crisp white prompt cursor foreground (0x7FFF)
        hal.MemorySections.OBJ_PALRAM[1] = 0x7FFF;

        // Upload 8x8 4bpp downward triangle cursor tile to OBJ VRAM
        const obj_vram32: [*]volatile u32 = @ptrCast(@alignCast(hal.MemorySections.OBJ_VRAM));
        for (TRIANGLE_TILE, 0..) |word, i| {
            obj_vram32[CURSOR_TILE_INDEX * 8 + i] = word;
        }

        // Initialize static sprite for the prompt cursor
        const cursor_sprite = try engine.StaticSprite.init(
            engine.physics.Fixed24_8.fromInt(CURSOR_X),
            engine.physics.Fixed24_8.fromInt(CURSOR_Y),
            8,
            8,
            .{
                .tile_index = CURSOR_TILE_INDEX,
                .palette_bank = 0,
                .priority = 0,
            },
        );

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
            .cursor_sprite = cursor_sprite,
        };
    }

    pub fn tick(self: *DialogueDemoGame) void {
        self.input.update();

        _ = self.text_layer.stepDialogue(&self.dialogue_box, &self.input, Font);

        // Display prompt cursor when dialogue is waiting for user confirmation or finished
        const show_cursor = self.dialogue_box.isWaitingPrompt() or self.dialogue_box.isFinished();
        if (show_cursor) {
            self.blink_timer +%= 1;
            // Blink cursor: visible for 16 frames, hidden for 16 frames
            if ((self.blink_timer & 16) == 0) {
                engine.drawUi(engine.uiSprite(&self.cursor_sprite));
            }
        } else {
            self.blink_timer = 0;
        }

        // Restart dialogue sequence on B press when dialogue has reached the end or finished
        const is_at_end = self.dialogue_box.isFinished() or
            (self.dialogue_box.isWaitingPrompt() and self.dialogue_box.isLastPage());
        if (is_at_end and self.input.isJustPressed(.B)) {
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
