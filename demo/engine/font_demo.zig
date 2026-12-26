const zamgba = @import("zamgba");
const hal = zamgba.hal;
const engine = zamgba.engine;
const texts = @import("texts");
const font_ark12 = @import("font_ark12");

export var gameHeader linksection(".gba.header") = hal.setupROMHeader(
    "FONTDEMO",
    "AFTE",
    "00",
    0,
);

export fn main() noreturn {
    hal.display.setMode3();
    hal.display.enableBgLayer(.bg2);
    hal.display.writeRegister();

    // Verify imported symbols in build
    _ = texts.Language;
    _ = font_ark12.Font;

    while (true) {}
}
