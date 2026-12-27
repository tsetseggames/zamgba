const zamgba = @import("zamgba");
const hal = zamgba.hal;
const engine = zamgba.engine;
const gfx2d = engine.gfx2d;
const Point2 = gfx2d.Point2;
const Color = gfx2d.Color;
const texts = @import("font_demo");
const font_ark12 = @import("font_ark12");
const Font = font_ark12.Font;

// GBA ROM Header
export var gameHeader linksection(".gba.header") = hal.setupROMHeader(
    "FONTDEMO",
    "AFTE",
    "00",
    0,
);

const Game = struct {
    ctx: hal.context.Mode3Context,
    input: engine.input.InputState = .{},
    current_lang: texts.Language = .en,

    pub fn init() !Game {
        engine.log.info("Font Demo: Starting init", .{});

        // Configure hardware display for Mode 3 (16-bit true color bitmap) with BG2 enabled
        hal.display.setMode3();
        hal.display.enableBgLayer(.bg2);
        hal.display.writeRegister();

        var game = Game{
            .ctx = hal.context.Mode3Context.init(),
            .input = .{},
            .current_lang = .en,
        };

        // Render initial UI layout
        game.renderScene();

        engine.log.info("Font Demo: Init finished successfully", .{});
        return game;
    }

    pub fn tick(self: *@This()) void {
        self.input.update();

        // Toggle language between English and Simplified Chinese on pressing 'A'
        if (self.input.isJustPressed(.A)) {
            self.current_lang = if (self.current_lang == .en) .zh else .en;
            self.renderScene();
        }
    }

    fn clearScreen(self: *@This(), bg_color_bgr: u16) void {
        const total_pixels = hal.Screen.WIDTH_PIXELS * hal.Screen.HEIGHT_PIXELS;
        for (0..total_pixels) |i| {
            self.ctx.vram[i] = bg_color_bgr;
        }
    }

    fn renderScene(self: *@This()) void {
        const bg_color = Color.rgb(12, 18, 28);
        self.clearScreen(bg_color.toBgr555());

        // 1. Header Title
        _ = hal.font.drawText(
            &self.ctx,
            Point2.init(10, 8),
            texts.get(.msg_title, self.current_lang),
            Font,
            Color.YELLOW,
            .{},
        );

        // Header Separator Line
        const sep_color = Color.rgb(60, 90, 140).toBgr555();
        gfx2d.drawLine(Point2.init(10, 23), Point2.init(230, 23), sep_color, &self.ctx);

        // 2. Subtitle / Welcome message
        _ = hal.font.drawText(
            &self.ctx,
            Point2.init(10, 28),
            texts.get(.msg_welcome, self.current_lang),
            Font,
            Color.WHITE,
            .{},
        );

        // 3. Multiline description with automatic text wrapping
        _ = hal.font.drawText(
            &self.ctx,
            Point2.init(10, 46),
            texts.get(.msg_desc, self.current_lang),
            Font,
            Color.rgb(190, 215, 250),
            .{
                .max_width = 220,
                .wrap = true,
                .line_spacing = 3,
            },
        );

        // Bottom Separator Line
        gfx2d.drawLine(Point2.init(10, 114), Point2.init(230, 114), sep_color, &self.ctx);

        // 4. Status Indicator
        _ = hal.font.drawText(
            &self.ctx,
            Point2.init(10, 120),
            texts.get(.msg_status, self.current_lang),
            Font,
            Color.GREEN,
            .{},
        );

        // 5. Interactive Button Prompt
        _ = hal.font.drawText(
            &self.ctx,
            Point2.init(10, 138),
            texts.get(.msg_prompt, self.current_lang),
            Font,
            Color.rgb(255, 190, 60),
            .{},
        );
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
