const std = @import("std");

// Pub is a must. User projects use it to reference to zamgba's build
// script.
pub const arm = @import("./src/build/arm.zig");

const LibName = "zamgba";

// ====================================================================
// The target definition and gba.ld are initialized from two projects:
//
// https://github.com/wendigojaeger/ZigGBA
// https://github.com/ryankurte/rust-gba
//
// It has been modified to fit the changes in zamgba.
//
pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    // Hardware Abstraction Layer module
    const hal_module = b.addModule("zamgba-hal", .{
        .root_source_file = b.path("src/hal/hal.zig"),
    });

    // High-Level Framework (Tier 3)
    const engine_module = b.addModule("zamgba-engine", .{
        .root_source_file = b.path("src/engine/engine.zig"),
    });

    engine_module.addImport("zamgba-hal", hal_module);

    // 2D Drawing Algorithm module (platform-agnostic)

    // Define a module that can be referenced by client project.
    // It's also the interface for client project to consume zamgba.
    //
    // Note: the module name can change fast as zamgba is in an
    // early stage. To keep a stable @import("...") names in
    // client project, consider defining alias in root_module.addImport().
    //
    // see https://github.com/fuzhouch/consumezamgba for how to use it.
    const m = b.addModule(LibName, .{ .root_source_file = b.path("src/zamgba.zig") });

    // Root module exposes submodules to clients referencing "zamgba"
    m.addImport("zamgba-hal", hal_module);
    m.addImport("zamgba-engine", engine_module);

    // Step 2: Create demo executables
    var first = arm.addROM(b, .{
        .optimize = optimize,
        .name = "mode3_lines",
        .root_source_file = b.path("demo/hal/mode3_lines.zig"),
    });

    first.root_module.addImport(LibName, m);

    var second = arm.addROM(b, .{
        .optimize = optimize,
        .name = "sprite_hal",
        .root_source_file = b.path("demo/hal/sprite_hal.zig"),
    });

    second.root_module.addImport(LibName, m);

    var third = arm.addROM(b, .{
        .optimize = optimize,
        .name = "sprite_engine",
        .root_source_file = b.path("demo/engine/sprite_engine.zig"),
    });

    third.root_module.addImport(LibName, m);

    var fourth = arm.addROM(b, .{
        .optimize = optimize,
        .name = "sprite_instanced",
        .root_source_file = b.path("demo/engine/sprite_instanced.zig"),
    });

    fourth.root_module.addImport(LibName, m);

    var fifth = arm.addROM(b, .{
        .optimize = optimize,
        .name = "joypad_hal",
        .root_source_file = b.path("demo/hal/joypad_hal.zig"),
    });

    fifth.root_module.addImport(LibName, m);

    var sixth = arm.addROM(b, .{
        .optimize = optimize,
        .name = "joypad_instanced",
        .root_source_file = b.path("demo/engine/joypad_instanced.zig"),
    });

    sixth.root_module.addImport(LibName, m);

    var seventh = arm.addROM(b, .{
        .optimize = optimize,
        .name = "collision_demo",
        .root_source_file = b.path("demo/engine/collision_demo.zig"),
    });

    seventh.root_module.addImport(LibName, m);

    var eighth = arm.addROM(b, .{
        .optimize = optimize,
        .name = "pong",
        .root_source_file = b.path("demo/engine/pong.zig"),
    });

    eighth.root_module.addImport(LibName, m);

    var panic_rom = arm.addROM(b, .{
        .optimize = optimize,
        .name = "panic_demo",
        .root_source_file = b.path("demo/hal/panic_demo.zig"),
    });

    panic_rom.root_module.addImport(LibName, m);

    var mgba_init_rom = arm.addROM(b, .{
        .optimize = optimize,
        .name = "mgba_init",
        .root_source_file = b.path("demo/hal/mgba_init.zig"),
    });

    mgba_init_rom.root_module.addImport(LibName, m);

    var background_hal_rom = arm.addROM(b, .{
        .optimize = optimize,
        .name = "background_hal",
        .root_source_file = b.path("demo/hal/background_hal.zig"),
    });

    background_hal_rom.root_module.addImport(LibName, m);

    var sprite_static_fill_rom = arm.addROM(b, .{
        .optimize = optimize,
        .name = "sprite_static_fill",
        .root_source_file = b.path("demo/engine/sprite_static_fill.zig"),
    });

    sprite_static_fill_rom.root_module.addImport(LibName, m);

    // ====================================================================
    // Host Tool: zurag (Aseprite PNG+JSON to GBA converter)
    // ====================================================================
    const zurag_exe = b.addExecutable(.{
        .name = "zurag",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tools/zurag/main.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    zurag_exe.root_module.addImport("zamgba-hal", hal_module);
    zurag_exe.root_module.addImport("zamgba-engine", engine_module);
    b.installArtifact(zurag_exe);

    // ====================================================================
    // Host Tool: useg (BDF Font to GBA 1bpp converter)
    // ====================================================================
    const useg_exe = b.addExecutable(.{
        .name = "useg",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tools/useg/main.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    b.installArtifact(useg_exe);

    // Build step: Automatically convert tsetseg flying broom asset to Zig
    const convert_broom_sprite = b.addRunArtifact(zurag_exe);
    convert_broom_sprite.addArg("sprite");
    convert_broom_sprite.addArg("--png");
    convert_broom_sprite.addFileArg(b.path("assets/tsetseg-ride-on-broom-64x64-0001.png"));
    convert_broom_sprite.addArg("--json");
    convert_broom_sprite.addFileArg(b.path("assets/tsetseg-ride-on-broom-64x64-0001.json"));
    convert_broom_sprite.addArg("--output");
    const broom_sprite_zig = convert_broom_sprite.addOutputFileArg("tsetseg_broom.zig");

    const broom_sprite_mod = b.createModule(.{
        .root_source_file = broom_sprite_zig,
    });
    broom_sprite_mod.addImport("zamgba-engine", engine_module);
    broom_sprite_mod.addImport("zamgba-hal", hal_module);

    var sprite_animation_static_rom = arm.addROM(b, .{
        .optimize = optimize,
        .name = "sprite_animation_static",
        .root_source_file = b.path("demo/engine/sprite_animation_static.zig"),
    });

    sprite_animation_static_rom.root_module.addImport(LibName, m);
    sprite_animation_static_rom.root_module.addImport("tsetseg_broom", broom_sprite_mod);

    var sprite_animation_streaming_rom = arm.addROM(b, .{
        .optimize = optimize,
        .name = "sprite_animation_streaming",
        .root_source_file = b.path("demo/engine/sprite_animation_streaming.zig"),
    });

    sprite_animation_streaming_rom.root_module.addImport(LibName, m);
    sprite_animation_streaming_rom.root_module.addImport("tsetseg_broom", broom_sprite_mod);

    // Build step: Automatically convert large dirt map LDtk asset to Zig
    const large_dirt_tileset_png = b.path("assets/tileset/tileset-8x8-dirt.png");

    const convert_large_dirt_map = b.addRunArtifact(zurag_exe);
    convert_large_dirt_map.addArg("tilemap");
    convert_large_dirt_map.addArg("--input");
    convert_large_dirt_map.addFileArg(b.path("assets/tileset/T06-large-map-512-512.ldtk"));
    convert_large_dirt_map.addFileInput(large_dirt_tileset_png);
    convert_large_dirt_map.addArg("--output");
    const large_dirt_map_zig = convert_large_dirt_map.addOutputFileArg("large_dirt_map.zig");

    const large_dirt_map_mod = b.createModule(.{
        .root_source_file = large_dirt_map_zig,
    });
    large_dirt_map_mod.addImport("zamgba-engine", engine_module);
    large_dirt_map_mod.addImport("zamgba-hal", hal_module);

    var camera_demo_rom = arm.addROM(b, .{
        .optimize = optimize,
        .name = "camera_demo",
        .root_source_file = b.path("demo/engine/camera_demo.zig"),
    });

    camera_demo_rom.root_module.addImport(LibName, m);
    camera_demo_rom.root_module.addImport("tsetseg_broom", broom_sprite_mod);
    camera_demo_rom.root_module.addImport("large_dirt_map", large_dirt_map_mod);

    var tilemap_collision_rom = arm.addROM(b, .{
        .optimize = optimize,
        .name = "tilemap_collision",
        .root_source_file = b.path("demo/engine/tilemap_collision.zig"),
    });

    tilemap_collision_rom.root_module.addImport(LibName, m);
    tilemap_collision_rom.root_module.addImport("tsetseg_broom", broom_sprite_mod);
    tilemap_collision_rom.root_module.addImport("large_dirt_map", large_dirt_map_mod);

    var parallax_scroll_rom = arm.addROM(b, .{
        .optimize = optimize,
        .name = "parallax_scroll",
        .root_source_file = b.path("demo/engine/parallax_scroll.zig"),
    });

    parallax_scroll_rom.root_module.addImport(LibName, m);
    parallax_scroll_rom.root_module.addImport("tsetseg_broom", broom_sprite_mod);
    parallax_scroll_rom.root_module.addImport("large_dirt_map", large_dirt_map_mod);

    var hud_sprite_rom = arm.addROM(b, .{
        .optimize = optimize,
        .name = "hud_sprite",
        .root_source_file = b.path("demo/engine/hud_sprite.zig"),
    });

    hud_sprite_rom.root_module.addImport(LibName, m);
    hud_sprite_rom.root_module.addImport("tsetseg_broom", broom_sprite_mod);
    hud_sprite_rom.root_module.addImport("large_dirt_map", large_dirt_map_mod);

    var hud_tilemap_rom = arm.addROM(b, .{
        .optimize = optimize,
        .name = "hud_tilemap",
        .root_source_file = b.path("demo/engine/hud_tilemap.zig"),
    });

    hud_tilemap_rom.root_module.addImport(LibName, m);
    hud_tilemap_rom.root_module.addImport("tsetseg_broom", broom_sprite_mod);
    hud_tilemap_rom.root_module.addImport("large_dirt_map", large_dirt_map_mod);

    // Build step: Automatically convert T01 16x16 auto-split LDtk asset to Zig
    const t01_tileset_png = b.path("assets/tileset/tileset-16x16-dirt.png");

    const convert_t01_map = b.addRunArtifact(zurag_exe);
    convert_t01_map.addArg("tilemap");
    convert_t01_map.addArg("--input");
    convert_t01_map.addFileArg(b.path("assets/tileset/T01-auto-split-16x16-tile-256x256.ldtk"));
    convert_t01_map.addFileInput(t01_tileset_png);
    convert_t01_map.addArg("--output");
    const t01_map_zig = convert_t01_map.addOutputFileArg("t01_map.zig");

    const t01_map_mod = b.createModule(.{
        .root_source_file = t01_map_zig,
    });
    t01_map_mod.addImport("zamgba-engine", engine_module);
    t01_map_mod.addImport("zamgba-hal", hal_module);

    var ldtk_minimal_rom = arm.addROM(b, .{
        .optimize = optimize,
        .name = "ldtk_minimal",
        .root_source_file = b.path("demo/engine/ldtk_minimal.zig"),
    });

    ldtk_minimal_rom.root_module.addImport(LibName, m);
    ldtk_minimal_rom.root_module.addImport("t01_map", t01_map_mod);

    var level_reload_rom = arm.addROM(b, .{
        .optimize = optimize,
        .name = "level_reload",
        .root_source_file = b.path("demo/engine/level_reload.zig"),
    });

    level_reload_rom.root_module.addImport(LibName, m);
    level_reload_rom.root_module.addImport("t01_map", t01_map_mod);
    level_reload_rom.root_module.addImport("large_dirt_map", large_dirt_map_mod);

    // Build step: Automatically scan localization CSV to Zig and unique chars
    const scan_texts = b.addRunArtifact(useg_exe);
    scan_texts.addArg("text-scan");
    scan_texts.addArg("--csv");
    scan_texts.addFileArg(b.path("assets/texts/font_demo.csv"));
    scan_texts.addArg("--chars-out");
    const font_demo_chars = scan_texts.addOutputFileArg("chars.txt");
    scan_texts.addArg("--out");
    const texts_zig = scan_texts.addOutputFileArg("font_demo.zig");

    const texts_mod = b.createModule(.{
        .root_source_file = texts_zig,
    });

    // Build step: Automatically subset BDF font and convert to Zig
    const convert_font = b.addRunArtifact(useg_exe);
    convert_font.addArg("font");
    convert_font.addArg("--bdf");
    convert_font.addFileArg(b.path("assets/fonts/ark-pixel-12px-proportional-zh_hans.bdf"));
    convert_font.addArg("--text-file");
    convert_font.addFileArg(font_demo_chars);
    convert_font.addArg("--name");
    convert_font.addArg("ark12");
    convert_font.addArg("--out");
    const font_ark12_zig = convert_font.addOutputFileArg("font_ark12.zig");

    const font_ark12_mod = b.createModule(.{
        .root_source_file = font_ark12_zig,
    });

    var font_demo_rom = arm.addROM(b, .{
        .optimize = optimize,
        .name = "font_demo",
        .root_source_file = b.path("demo/engine/font_demo.zig"),
    });

    font_demo_rom.root_module.addImport(LibName, m);
    font_demo_rom.root_module.addImport("font_demo", texts_mod);
    font_demo_rom.root_module.addImport("font_ark12", font_ark12_mod);

    var dialogue_demo_rom = arm.addROM(b, .{
        .optimize = optimize,
        .name = "dialogue_demo",
        .root_source_file = b.path("demo/engine/dialogue_demo.zig"),
    });

    dialogue_demo_rom.root_module.addImport(LibName, m);
    dialogue_demo_rom.root_module.addImport("font_ark12", font_ark12_mod);

    // Build step: Automatically convert demo-dialogue LDtk asset to Zig
    const dialogue_tileset_png = b.path("assets/tileset/dialogue-8x8-0001.png");

    const convert_dialogue_stage = b.addRunArtifact(zurag_exe);
    convert_dialogue_stage.addArg("tilemap");
    convert_dialogue_stage.addArg("--input");
    convert_dialogue_stage.addFileArg(b.path("assets/tileset/demo-dialogue.ldtk"));
    convert_dialogue_stage.addFileInput(dialogue_tileset_png);
    convert_dialogue_stage.addArg("--output");
    const dialogue_stage_zig = convert_dialogue_stage.addOutputFileArg("dialogue_stage.zig");

    const dialogue_stage_mod = b.createModule(.{
        .root_source_file = dialogue_stage_zig,
    });
    dialogue_stage_mod.addImport("zamgba-engine", engine_module);
    dialogue_stage_mod.addImport("zamgba-hal", hal_module);

    // Build step: Automatically convert 64x64 avatar sprite asset to Zig
    const avatar_png = b.path("assets/tsetseg-big-picture-64x64-0001.png");

    const convert_avatar_sprite = b.addRunArtifact(zurag_exe);
    convert_avatar_sprite.addArg("sprite");
    convert_avatar_sprite.addArg("--png");
    convert_avatar_sprite.addFileArg(avatar_png);
    convert_avatar_sprite.addArg("--json");
    convert_avatar_sprite.addFileArg(b.path("assets/tsetseg-big-picture-64x64-0001.json"));
    convert_avatar_sprite.addArg("--output");
    const avatar_sprite_zig = convert_avatar_sprite.addOutputFileArg("tsetseg_avatar.zig");

    const avatar_sprite_mod = b.createModule(.{
        .root_source_file = avatar_sprite_zig,
    });
    avatar_sprite_mod.addImport("zamgba-engine", engine_module);
    avatar_sprite_mod.addImport("zamgba-hal", hal_module);

    // Build step: Automatically convert 8x8 heart sprite asset to Zig
    const convert_heart_sprite = b.addRunArtifact(zurag_exe);
    convert_heart_sprite.addArg("sprite");
    convert_heart_sprite.addArg("--png");
    convert_heart_sprite.addFileArg(b.path("assets/heart-8x8-0001.png"));
    convert_heart_sprite.addArg("--json");
    convert_heart_sprite.addFileArg(b.path("assets/heart-8x8-0001.json"));
    convert_heart_sprite.addArg("--output");
    const heart_sprite_zig = convert_heart_sprite.addOutputFileArg("heart_sprite.zig");

    const heart_sprite_mod = b.createModule(.{
        .root_source_file = heart_sprite_zig,
    });
    heart_sprite_mod.addImport("zamgba-engine", engine_module);
    heart_sprite_mod.addImport("zamgba-hal", hal_module);

    // Build step: Automatically convert 8x8 triangle cursor sprite asset to Zig
    const convert_cursor_sprite = b.addRunArtifact(zurag_exe);
    convert_cursor_sprite.addArg("sprite");
    convert_cursor_sprite.addArg("--png");
    convert_cursor_sprite.addFileArg(b.path("assets/icon-triangle-8x8-0001.png"));
    convert_cursor_sprite.addArg("--json");
    convert_cursor_sprite.addFileArg(b.path("assets/icon-triangle-8x8-0001.json"));
    convert_cursor_sprite.addArg("--output");
    const cursor_sprite_zig = convert_cursor_sprite.addOutputFileArg("cursor_sprite.zig");

    const cursor_sprite_mod = b.createModule(.{
        .root_source_file = cursor_sprite_zig,
    });
    cursor_sprite_mod.addImport("zamgba-engine", engine_module);
    cursor_sprite_mod.addImport("zamgba-hal", hal_module);

    var dialogue_showcase_rom = arm.addROM(b, .{
        .optimize = optimize,
        .name = "dialogue_showcase",
        .root_source_file = b.path("demo/engine/dialogue_showcase.zig"),
    });

    dialogue_showcase_rom.root_module.addImport(LibName, m);
    dialogue_showcase_rom.root_module.addImport("font_demo", texts_mod);
    dialogue_showcase_rom.root_module.addImport("dialogue_stage", dialogue_stage_mod);
    dialogue_showcase_rom.root_module.addImport("tsetseg_avatar", avatar_sprite_mod);
    dialogue_showcase_rom.root_module.addImport("heart_sprite", heart_sprite_mod);
    dialogue_showcase_rom.root_module.addImport("cursor_sprite", cursor_sprite_mod);
    dialogue_showcase_rom.root_module.addImport("font_ark12", font_ark12_mod);

    // Unit tests are compiled and executed in host machine. Some
    // GBA-specific code, e.g., manipulation of registers, will not be
    // covered by unit tests.
    const hal_unit_tests = b.addTest(.{
        .name = "zamgba-hal-test",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/hal/hal.zig"),
            .optimize = optimize,
            .target = target,
        }),
        .use_llvm = true,
        .use_lld = true,
    });
    const run_hal_unit_tests = b.addRunArtifact(hal_unit_tests);

    const lib_unit_tests = b.addTest(.{
        .name = "zamgba-engine-test",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/unittest.zig"),
            .optimize = optimize,
            .target = target,
        }),
        .use_llvm = true,
        .use_lld = true,
    });

    // Add submodules to unit tests so we can test them on desktop
    lib_unit_tests.root_module.addImport("zamgba-hal", hal_module);
    lib_unit_tests.root_module.addImport("zamgba-engine", engine_module);

    const run_lib_unit_tests = b.addRunArtifact(lib_unit_tests);
    const test_step = b.step("test", "Run unit tests");
    test_step.dependOn(&run_hal_unit_tests.step);
    test_step.dependOn(&run_lib_unit_tests.step);

    // Install unittest executable binary to zig-out/tests/unittest
    const install_unittest_bin = b.addInstallArtifact(lib_unit_tests, .{
        .dest_dir = .{ .override = .{ .custom = "tests" } },
        .dest_sub_path = "unittest",
    });
    test_step.dependOn(&install_unittest_bin.step);

    const test_palettes_mod = b.createModule(.{
        .root_source_file = b.path("assets/test_assets.zig"),
    });

    const zurag_unit_tests = b.addTest(.{
        .name = "zurag-test",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tools/zurag/main.zig"),
            .target = target,
            .optimize = optimize,
        }),
        .use_llvm = true,
        .use_lld = true,
    });
    zurag_unit_tests.root_module.addImport("test_palettes", test_palettes_mod);
    zurag_unit_tests.root_module.addImport("zamgba-hal", hal_module);
    zurag_unit_tests.root_module.addImport("zamgba-engine", engine_module);
    const run_zurag_unit_tests = b.addRunArtifact(zurag_unit_tests);
    test_step.dependOn(&run_zurag_unit_tests.step);

    const useg_unit_tests = b.addTest(.{
        .name = "useg-test",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tools/useg/main.zig"),
            .target = target,
            .optimize = optimize,
        }),
        .use_llvm = true,
        .use_lld = true,
    });
    const run_useg_unit_tests = b.addRunArtifact(useg_unit_tests);
    test_step.dependOn(&run_useg_unit_tests.step);

    // If kcov is available on the host system, generate HTML coverage report into zig-out/tests/
    if (b.findProgram(.{ .names = &.{"kcov"} })) |kcov_path| {
        const tests_dir = b.pathJoin(&.{ "zig-out", "tests" });

        // Step 1: Trace hal_unit_tests (src/hal/ tests)
        const run_kcov_hal = b.addSystemCommand(&.{
            kcov_path,
            "--clean",
            "--include-pattern=src/,tools/",
            tests_dir,
        });
        run_kcov_hal.addFileArg(hal_unit_tests.getEmittedBin());

        // Step 2: Trace lib_unit_tests (src/ engine and physics tests)
        const run_kcov_lib = b.addSystemCommand(&.{
            kcov_path,
            "--include-pattern=src/,tools/",
            tests_dir,
        });
        run_kcov_lib.addFileArg(lib_unit_tests.getEmittedBin());
        run_kcov_lib.step.dependOn(&run_kcov_hal.step);

        // Step 3: Trace zurag_unit_tests (tools/zurag/ asset converter tests) and merge
        const run_kcov_zurag = b.addSystemCommand(&.{
            kcov_path,
            "--include-pattern=src/,tools/",
            tests_dir,
        });
        run_kcov_zurag.addFileArg(zurag_unit_tests.getEmittedBin());
        run_kcov_zurag.step.dependOn(&run_kcov_lib.step);

        // Run kcov for coverage step
        const coverage_step = b.step("coverage", "Generate HTML test coverage report with kcov");
        coverage_step.dependOn(&run_kcov_zurag.step);
        coverage_step.dependOn(&install_unittest_bin.step);
    }
}
