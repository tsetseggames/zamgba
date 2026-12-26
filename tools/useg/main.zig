const std = @import("std");
pub const bdf = @import("bdf.zig");
pub const pack = @import("pack.zig");
pub const subset = @import("subset.zig");
pub const codegen = @import("codegen.zig");
pub const scan = @import("scan.zig");

pub const Subcommand = enum {
    font,
    text_scan,

    pub fn fromString(str: []const u8) ?Subcommand {
        if (std.mem.eql(u8, str, "font")) return .font;
        if (std.mem.eql(u8, str, "text-scan")) return .text_scan;
        return null;
    }
};

pub const FontCliArgs = struct {
    bdf_path: ?[]const u8 = null,
    out_path: ?[]const u8 = null,
    font_name: ?[]const u8 = null,
    subset_chars: ?[]const u8 = null,
    text_file_path: ?[]const u8 = null,
    include_ascii: bool = true,
    show_help: bool = false,

    /// Resolves font name: explicit name > filename-based derivation > "default_font".
    pub fn resolveFontName(self: FontCliArgs) []const u8 {
        if (self.font_name) |name| {
            if (name.len > 0) return name;
        }
        if (self.bdf_path) |path| {
            const base = std.fs.path.basename(path);
            const stem = if (std.mem.lastIndexOfScalar(u8, base, '.')) |dot_idx|
                base[0..dot_idx]
            else
                base;
            if (stem.len > 0) return stem;
        }
        return "default_font";
    }
};

pub const TextScanCliArgs = struct {
    csv_paths: [][]const u8 = &[_][]const u8{},
    out_path: ?[]const u8 = null,
    chars_out_path: ?[]const u8 = null,
    include_ascii: bool = true,
    show_help: bool = false,
};

pub const CliError = error{
    UnknownArgument,
    MissingArgumentValue,
    MissingBdfPath,
    MissingCsvPath,
    OutOfMemory,
};

pub fn parseFontArgs(args: []const []const u8) CliError!FontCliArgs {
    var result = FontCliArgs{};
    var i: usize = 0;

    while (i < args.len) : (i += 1) {
        const arg = args[i];
        if (std.mem.eql(u8, arg, "-h") or std.mem.eql(u8, arg, "--help")) {
            result.show_help = true;
        } else if (std.mem.eql(u8, arg, "--include-ascii")) {
            result.include_ascii = true;
        } else if (std.mem.eql(u8, arg, "--no-include-ascii")) {
            result.include_ascii = false;
        } else if (std.mem.eql(u8, arg, "--bdf")) {
            i += 1;
            if (i >= args.len) return error.MissingArgumentValue;
            result.bdf_path = args[i];
        } else if (std.mem.eql(u8, arg, "--out")) {
            i += 1;
            if (i >= args.len) return error.MissingArgumentValue;
            result.out_path = args[i];
        } else if (std.mem.eql(u8, arg, "--name")) {
            i += 1;
            if (i >= args.len) return error.MissingArgumentValue;
            result.font_name = args[i];
        } else if (std.mem.eql(u8, arg, "--text")) {
            i += 1;
            if (i >= args.len) return error.MissingArgumentValue;
            result.subset_chars = args[i];
        } else if (std.mem.eql(u8, arg, "--text-file")) {
            i += 1;
            if (i >= args.len) return error.MissingArgumentValue;
            result.text_file_path = args[i];
        } else {
            return error.UnknownArgument;
        }
    }

    return result;
}

pub fn parseTextScanArgs(allocator: std.mem.Allocator, args: []const []const u8) CliError!TextScanCliArgs {
    var result = TextScanCliArgs{};
    var csv_list: std.ArrayList([]const u8) = .empty;
    errdefer csv_list.deinit(allocator);

    var i: usize = 0;
    while (i < args.len) : (i += 1) {
        const arg = args[i];
        if (std.mem.eql(u8, arg, "-h") or std.mem.eql(u8, arg, "--help")) {
            result.show_help = true;
        } else if (std.mem.eql(u8, arg, "--include-ascii")) {
            result.include_ascii = true;
        } else if (std.mem.eql(u8, arg, "--no-include-ascii")) {
            result.include_ascii = false;
        } else if (std.mem.eql(u8, arg, "--csv")) {
            i += 1;
            if (i >= args.len) return error.MissingArgumentValue;
            try csv_list.append(allocator, args[i]);
        } else if (std.mem.eql(u8, arg, "--out")) {
            i += 1;
            if (i >= args.len) return error.MissingArgumentValue;
            result.out_path = args[i];
        } else if (std.mem.eql(u8, arg, "--chars-out")) {
            i += 1;
            if (i >= args.len) return error.MissingArgumentValue;
            result.chars_out_path = args[i];
        } else {
            return error.UnknownArgument;
        }
    }

    result.csv_paths = try csv_list.toOwnedSlice(allocator);
    return result;
}

fn collectTargetCodepoints(
    allocator: std.mem.Allocator,
    io: std.Io,
    subset_chars: ?[]const u8,
    text_file_path: ?[]const u8,
    include_ascii: bool,
) ![]u21 {
    var cp_list: std.ArrayList(u21) = .empty;
    defer cp_list.deinit(allocator);

    if (subset_chars) |text| {
        const utf8_view = std.unicode.Utf8View.init(text) catch return error.InvalidUtf8;
        var iter = utf8_view.iterator();
        while (iter.nextCodepoint()) |cp| {
            try cp_list.append(allocator, cp);
        }
    }

    if (text_file_path) |path| {
        const file_content = try std.Io.Dir.readFileAlloc(.cwd(), io, path, allocator, .unlimited);
        defer allocator.free(file_content);

        const utf8_view = std.unicode.Utf8View.init(file_content) catch return error.InvalidUtf8;
        var iter = utf8_view.iterator();
        while (iter.nextCodepoint()) |cp| {
            try cp_list.append(allocator, cp);
        }
    }

    return try subset.dedupCodepoints(allocator, cp_list.items, include_ascii);
}

pub fn compileBdfToZigSource(
    allocator: std.mem.Allocator,
    bdf_content: []const u8,
    font_name: []const u8,
    target_cps: []const u21,
    writer: *std.Io.Writer,
) !void {
    var bdf_font = try bdf.parse(allocator, bdf_content);
    defer bdf_font.deinit();

    var packed_glyphs = try allocator.alloc(pack.Glyph1bpp, bdf_font.glyphs.len);
    defer {
        for (packed_glyphs) |*g| g.deinit(allocator);
        allocator.free(packed_glyphs);
    }

    for (bdf_font.glyphs, 0..) |bg, i| {
        packed_glyphs[i] = try pack.packGlyph(allocator, bg);
    }

    const filtered = try subset.filterGlyphs(allocator, packed_glyphs, target_cps);
    defer allocator.free(filtered);

    try codegen.generateZigSource(writer, filtered, .{
        .font_name = font_name,
        .line_height = bdf_font.bbx.height,
        .base_line = bdf_font.bbx.y_offset,
    });
}

fn printUsage(io: std.Io, program_name: []const u8) void {
    var buf: [2048]u8 = undefined;
    const msg = std.fmt.bufPrint(&buf,
        \\useg - GBA Font & Localization Tool for ZamGBA
        \\
        \\Usage:
        \\  {s} font --bdf <font.bdf> [options]
        \\  {s} -h | --help
        \\
        \\Subcommands:
        \\  font        Convert BDF bitmap font to compact 1bpp Zig code
        \\  text-scan   Scan CSV texts for unique characters and generate enums
        \\
        \\Options for 'font':
        \\  --bdf <path>          Path to source BDF font file (required)
        \\  --out <path>          Output .zig file path (defaults to stdout)
        \\  --name <name>         Identifier for font (defaults to BDF stem or 'default_font')
        \\  --text <chars>        Extract only specific characters (merges with ASCII by default)
        \\  --text-file <path>    Path to file containing characters to extract
        \\  --include-ascii       Include printable ASCII 32..126 (default: true)
        \\  --no-include-ascii    Exclude printable ASCII unless explicitly specified in --text
        \\  -h, --help            Show this help information
        \\
        \\Options for 'text-scan':
        \\  --csv <path>          Path to input CSV localization file (required, can be repeated)
        \\  --out <path>          Output texts.zig file path (defaults to stdout)
        \\  --chars-out <path>    Output unique UTF-8 characters file path
        \\  --include-ascii       Include printable ASCII 32..126 in chars-out (default: true)
        \\  --no-include-ascii    Exclude printable ASCII unless present in CSV
        \\  -h, --help            Show this help information
        \\
    , .{ program_name, program_name }) catch return;
    std.Io.File.writeStreamingAll(.stdout(), io, msg) catch {};
}

fn writeOutputFile(io: std.Io, out_path: []const u8, data: []const u8) !void {
    if (std.fs.path.dirname(out_path)) |dir_path| {
        if (dir_path.len > 0) {
            std.Io.Dir.createDirPath(.cwd(), io, dir_path) catch |err| switch (err) {
                error.PathAlreadyExists => {},
                else => return err,
            };
        }
    }
    try std.Io.Dir.writeFile(.cwd(), io, .{ .sub_path = out_path, .data = data });
}

fn runFontCli(allocator: std.mem.Allocator, io: std.Io, parsed: FontCliArgs) !void {
    const bdf_path = parsed.bdf_path orelse return error.MissingBdfPath;
    const bdf_file = try std.Io.Dir.readFileAlloc(.cwd(), io, bdf_path, allocator, .unlimited);
    defer allocator.free(bdf_file);

    const font_name = parsed.resolveFontName();
    const target_cps = try collectTargetCodepoints(allocator, io, parsed.subset_chars, parsed.text_file_path, parsed.include_ascii);
    defer allocator.free(target_cps);

    var aw: std.Io.Writer.Allocating = .init(allocator);
    defer aw.deinit();
    const writer = &aw.writer;

    try compileBdfToZigSource(allocator, bdf_file, font_name, target_cps, writer);

    if (parsed.out_path) |out_p| {
        try writeOutputFile(io, out_p, aw.written());
    } else {
        try std.Io.File.writeStreamingAll(.stdout(), io, aw.written());
    }
}

fn runTextScanCli(allocator: std.mem.Allocator, io: std.Io, parsed: TextScanCliArgs) !void {
    if (parsed.csv_paths.len == 0) return error.MissingCsvPath;

    // Currently read first CSV or combine them; font_demo uses 1 CSV table
    const csv_file = try std.Io.Dir.readFileAlloc(.cwd(), io, parsed.csv_paths[0], allocator, .unlimited);
    defer allocator.free(csv_file);

    var table = try scan.parseCsv(allocator, csv_file);
    defer table.deinit();

    // 1. If chars-out requested, extract unique codepoints and write to file
    if (parsed.chars_out_path) |chars_path| {
        const cps = try scan.collectCodepoints(allocator, table, parsed.include_ascii);
        defer allocator.free(cps);

        var aw_chars: std.Io.Writer.Allocating = .init(allocator);
        defer aw_chars.deinit();
        try scan.writeCodepointsAsUtf8(&aw_chars.writer, cps);

        try writeOutputFile(io, chars_path, aw_chars.written());
    }

    // 2. Generate texts.zig code
    var aw: std.Io.Writer.Allocating = .init(allocator);
    defer aw.deinit();
    try scan.generateTextsSource(&aw.writer, table);

    if (parsed.out_path) |out_p| {
        try writeOutputFile(io, out_p, aw.written());
    } else {
        try std.Io.File.writeStreamingAll(.stdout(), io, aw.written());
    }
}

pub fn main(init: std.process.Init) !void {
    const allocator = init.arena.allocator();

    var it = try std.process.Args.Iterator.initAllocator(init.minimal.args, allocator);
    defer it.deinit();

    var args_list: std.ArrayList([]const u8) = .empty;
    while (it.next()) |arg| {
        try args_list.append(allocator, arg);
    }
    const args = args_list.items;
    const program_name = if (args.len > 0) args[0] else "useg";

    if (args.len <= 1) {
        printUsage(init.io, program_name);
        return;
    }

    const sub_str = args[1];
    if (std.mem.eql(u8, sub_str, "-h") or std.mem.eql(u8, sub_str, "--help")) {
        printUsage(init.io, program_name);
        return;
    }

    const sub = Subcommand.fromString(sub_str) orelse {
        std.debug.print("Error: unknown subcommand '{s}'.\n\n", .{sub_str});
        printUsage(init.io, program_name);
        return;
    };

    switch (sub) {
        .font => {
            const parsed = parseFontArgs(args[2..]) catch |err| {
                std.debug.print("Error parsing options: {s}\n", .{@errorName(err)});
                return;
            };
            if (parsed.show_help) {
                printUsage(init.io, program_name);
                return;
            }
            runFontCli(allocator, init.io, parsed) catch |err| {
                std.debug.print("Error executing font pipeline: {s}\n", .{@errorName(err)});
            };
        },
        .text_scan => {
            const parsed = parseTextScanArgs(allocator, args[2..]) catch |err| {
                std.debug.print("Error parsing options: {s}\n", .{@errorName(err)});
                return;
            };
            if (parsed.show_help) {
                printUsage(init.io, program_name);
                return;
            }
            runTextScanCli(allocator, init.io, parsed) catch |err| {
                std.debug.print("Error executing text-scan pipeline: {s}\n", .{@errorName(err)});
            };
        },
    }
}

// ============================================================================
// Unit Tests (TDD Red & Green)
// ============================================================================

test "[USE001: parse CLI arguments for font subcommand]" {
    const default_args = [_][]const u8{
        "--bdf",  "assets/fonts/ark_pixel_12px.bdf",
        "--out",  "src/gen/font_ark12.zig",
        "--name", "ark12",
    };

    const parsed = try parseFontArgs(&default_args);
    try std.testing.expectEqualStrings("assets/fonts/ark_pixel_12px.bdf", parsed.bdf_path.?);
    try std.testing.expectEqualStrings("src/gen/font_ark12.zig", parsed.out_path.?);
    try std.testing.expectEqualStrings("ark12", parsed.resolveFontName());
    try std.testing.expect(parsed.include_ascii);

    const no_ascii_args = [_][]const u8{
        "--bdf",              "assets/fonts/ark_pixel_12px.bdf",
        "--no-include-ascii",
    };
    const parsed_no_ascii = try parseFontArgs(&no_ascii_args);
    try std.testing.expect(!parsed_no_ascii.include_ascii);
}

test "[USE002: display help when unknown option or missing required arguments]" {
    const args = [_][]const u8{"--unknown-arg"};
    try std.testing.expectError(error.UnknownArgument, parseFontArgs(&args));

    const missing_val = [_][]const u8{"--bdf"};
    try std.testing.expectError(error.MissingArgumentValue, parseFontArgs(&missing_val));
}

test "[USE003: derive font name automatically from BDF path when omitted]" {
    const args = [_][]const u8{
        "--bdf", "assets/fonts/retro_pixel_8px.bdf",
    };
    const parsed = try parseFontArgs(&args);
    try std.testing.expectEqualStrings("retro_pixel_8px", parsed.resolveFontName());

    const fallback_args = [_][]const u8{};
    const fallback_parsed = try parseFontArgs(&fallback_args);
    try std.testing.expectEqualStrings("default_font", fallback_parsed.resolveFontName());
}

test "[USE004: end-to-end BDF to Zig source compilation]" {
    const sample_bdf =
        \\STARTFONT 2.1
        \\FONT test-font
        \\SIZE 16 75 75
        \\FONTBOUNDINGBOX 8 8 0 0
        \\STARTPROPERTIES 1
        \\DEFAULT_CHAR 32
        \\ENDPROPERTIES
        \\CHARS 2
        \\STARTCHAR space
        \\ENCODING 32
        \\DWIDTH 8 0
        \\BBX 8 8 0 0
        \\BITMAP
        \\00
        \\00
        \\00
        \\00
        \\00
        \\00
        \\00
        \\00
        \\ENDCHAR
        \\STARTCHAR A
        \\ENCODING 65
        \\DWIDTH 8 0
        \\BBX 8 8 0 0
        \\BITMAP
        \\18
        \\3C
        \\66
        \\7E
        \\66
        \\66
        \\66
        \\00
        \\ENDCHAR
        \\ENDFONT
    ;

    const target_cps = try collectTargetCodepoints(std.testing.allocator, std.testing.io, null, null, true);
    defer std.testing.allocator.free(target_cps);

    var aw: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer aw.deinit();
    const writer = &aw.writer;

    try compileBdfToZigSource(
        std.testing.allocator,
        sample_bdf,
        "test_font",
        target_cps,
        writer,
    );

    const generated = aw.written();
    try std.testing.expect(std.mem.indexOf(u8, generated, "pub const name = \"test_font\";") != null);
    try std.testing.expect(std.mem.indexOf(u8, generated, "pub const ascii_table: [95]Glyph") != null);
}

test "[USE005: parse CLI arguments for text-scan subcommand]" {
    const args = [_][]const u8{
        "--csv",       "assets/texts/font_demo.csv",
        "--out",       "src/gen/texts.zig",
        "--chars-out", "zig-out/chars.txt",
    };

    const parsed = try parseTextScanArgs(std.testing.allocator, &args);
    defer std.testing.allocator.free(parsed.csv_paths);

    try std.testing.expectEqual(@as(usize, 1), parsed.csv_paths.len);
    try std.testing.expectEqualStrings("assets/texts/font_demo.csv", parsed.csv_paths[0]);
    try std.testing.expectEqualStrings("src/gen/texts.zig", parsed.out_path.?);
    try std.testing.expectEqualStrings("zig-out/chars.txt", parsed.chars_out_path.?);
    try std.testing.expect(parsed.include_ascii);
}

// Import all submodules to ensure test runner executes their tests
test {
    _ = bdf;
    _ = pack;
    _ = subset;
    _ = codegen;
    _ = scan;
}
