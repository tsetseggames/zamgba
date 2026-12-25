const std = @import("std");
pub const bdf = @import("bdf.zig");
pub const pack = @import("pack.zig");
pub const subset = @import("subset.zig");
pub const codegen = @import("codegen.zig");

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
    font_name: []const u8 = "default_font",
    subset_chars: ?[]const u8 = null,
    ascii_only: bool = false,
    show_help: bool = false,
};

pub fn parseFontArgs(args: []const []const u8) !FontCliArgs {
    _ = args;
    return error.Unimplemented;
}

pub fn main() !void {
    const stdout = std.io.getStdOut().writer();
    try stdout.print("useg: ZamGBA Font & Localization Tool\n", .{});
}

// ============================================================================
// Unit Tests (TDD Red)
// ============================================================================

test "[USE001: parse CLI arguments for font subcommand]" {
    const args = [_][]const u8{
        "--bdf",        "assets/fonts/ark_pixel_12px.bdf",
        "--out",        "src/gen/font_ark12.zig",
        "--name",       "ark12",
        "--ascii-only",
    };

    const parsed = try parseFontArgs(&args);
    try std.testing.expectEqualStrings("assets/fonts/ark_pixel_12px.bdf", parsed.bdf_path.?);
    try std.testing.expectEqualStrings("src/gen/font_ark12.zig", parsed.out_path.?);
    try std.testing.expectEqualStrings("ark12", parsed.font_name);
    try std.testing.expect(parsed.ascii_only);
}

test "[USE002: display help when unknown option or missing required arguments]" {
    const args = [_][]const u8{"--unknown-arg"};
    try std.testing.expectError(error.UnknownArgument, parseFontArgs(&args));
}

// Import all submodules to ensure test runner executes their tests
test {
    _ = bdf;
    _ = pack;
    _ = subset;
    _ = codegen;
}
