const std = @import("std");
const zamgba = @import("zamgba");
const hal = zamgba.hal;
const engine = zamgba.engine;
const dialogue_stage = @import("dialogue_stage");
const tsetseg_avatar = @import("tsetseg_avatar");
const heart_sprite = @import("heart_sprite");
const font_ark12 = @import("font_ark12");
const texts = @import("font_demo");
const Font = font_ark12.Font;

const Fixed24_8 = engine.physics.Fixed24_8;

// Mandatory GBA ROM Header setup
export var gameHeader linksection(".gba.header") = hal.setupROMHeader(
    "SHOWCASE",
    "ASHW",
    "00",
    0,
);

const TEXT_WINDOW = engine.TextWindow{
    .x_tiles = 2,
    .y_tiles = 13,
    .width_tiles = 26,
    .height_tiles = 5,
};

const LINE_SPACING = 2;

const PAGES = [_][]const u8{
    texts.strings.en.sc_p1 ++ "\n" ++ texts.strings.zh.sc_p1,
    texts.strings.en.sc_p2 ++ "\n" ++ texts.strings.zh.sc_p2,
    texts.strings.en.sc_p3 ++ "\n" ++ texts.strings.zh.sc_p3,
    texts.strings.en.sc_p4 ++ "\n" ++ texts.strings.zh.sc_p4,
};

// Validate at compile time that all dialogue pages strictly fit within window dimensions
comptime {
    @setEvalBranchQuota(50_000);
    engine.TextLayer.assertPagesFit(&PAGES, Font, TEXT_WINDOW, LINE_SPACING);
}

const CURSOR_X: i32 = 214;
const CURSOR_Y: i32 = 136;

// 8x8 4bpp tile data for downward-pointing prompt cursor (▼)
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

const DialogueShowcaseGame = struct {
    bg_layer: engine.TileMapLayer,
    text_layer: engine.TextLayer,
    dialogue_box: engine.DialogueBox,
    avatar: engine.AnimatedSprite,
    hearts: [3]engine.AnimatedSprite,
    cursor_sprite: engine.StaticSprite,
    blink_timer: u8 = 0,
    input: engine.input.InputState = .{},

    pub fn init() !DialogueShowcaseGame {
        var vram_mgr = engine.BgVramManager.init();
        vram_mgr.reset();

        // 1. Initialize dialogue stage background map on BG1 (depth priority 2)
        const bg_layer = try engine.TileMapLayer.init(
            &vram_mgr,
            &dialogue_stage.Level_0_Dialogue_data,
            .{
                .bg_id = .bg1,
                .priority = 2,
            },
        );

        // 2. Set up text layer on BG0 (depth priority 0)
        // Background palette bank 4: Color 0 is transparent (0x0000), Color 1 is dark plum text (0x2048)
        hal.MemorySections.PALRAM[4 * 16] = 0x0000;
        hal.MemorySections.PALRAM[4 * 16 + 1] = 0x2048;

        var text_layer = try engine.TextLayer.init(&vram_mgr, .{
            .bg_id = .bg0,
            .priority = 0,
            .palette_bank = 4,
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

        // 3. Load shared 8-bpp sprite palette into OBJ PALRAM
        for (tsetseg_avatar.palette, 0..) |color, i| {
            hal.MemorySections.OBJ_PALRAM[i] = color;
        }

        // 4. Position 64x64 animated avatar above the dialogue box on the left:
        // Dialogue box starts at Y=96, so Y=32 puts bottom edge at Y=96.
        // X=16 provides left-aligned layout above the dialogue box.
        const avatar = try engine.AnimatedSprite.init(
            &tsetseg_avatar.sheet,
            .streaming,
            Fixed24_8.fromInt(16),
            Fixed24_8.fromInt(32),
            .{
                .priority = 1,
                .palette_bank = 0,
            },
        );

        // 5. Place 3 animated hearts on the top-left of the screen: (10, 8), (22, 8), (34, 8)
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

        // 6. Allocate and upload downward triangle prompt cursor sprite (▼)
        const cursor_alloc = try engine.gfx2d.vram_allocator.allocUnits(1);
        const cursor_tile_index = cursor_alloc.tile_index;

        // Bank 15, Color 1: Dark plum prompt cursor foreground (0x2048)
        hal.MemorySections.OBJ_PALRAM[15 * 16 + 1] = 0x2048;

        const obj_vram32: [*]volatile u32 = @ptrCast(@alignCast(hal.MemorySections.OBJ_VRAM));
        for (TRIANGLE_TILE, 0..) |word, i| {
            obj_vram32[@as(usize, cursor_tile_index) * 8 + i] = word;
        }

        const cursor_sprite = try engine.StaticSprite.init(
            Fixed24_8.fromInt(CURSOR_X),
            Fixed24_8.fromInt(CURSOR_Y),
            8,
            8,
            .{
                .tile_index = cursor_tile_index,
                .palette_bank = 15,
                .priority = 0,
            },
        );

        return .{
            .bg_layer = bg_layer,
            .text_layer = text_layer,
            .dialogue_box = dialogue_box,
            .avatar = avatar,
            .hearts = hearts,
            .cursor_sprite = cursor_sprite,
        };
    }

    pub fn tick(self: *DialogueShowcaseGame) void {
        self.input.update();

        // Step dialogue typewriter & handle A button advances
        _ = self.text_layer.stepDialogue(&self.dialogue_box, &self.input, Font);

        // Update & draw avatar
        self.avatar.update();
        engine.drawSprite(&self.avatar);

        // Update & draw 3 HUD hearts on top-left
        for (&self.hearts) |*heart| {
            heart.update();
            engine.drawUi(engine.uiSprite(heart));
        }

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

        // Restart dialogue sequence on B press when at the end of dialogue
        const is_at_end = self.dialogue_box.isFinished() or
            (self.dialogue_box.isWaitingPrompt() and self.dialogue_box.isLastPage());
        if (is_at_end and self.input.isJustPressed(.B)) {
            self.dialogue_box.start(&PAGES);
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
