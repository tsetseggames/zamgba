const std = @import("std");
const subset = @import("subset.zig");

pub const ScanError = error{
    InvalidHeader,
    MismatchedColumns,
    InvalidKeyIdentifier,
    InvalidUtf8,
    EmptyCsv,
    DuplicateKey,
    DuplicateLanguage,
    OutOfMemory,
    IoError,
};

pub const CsvRecord = struct {
    key: []const u8,
    values: [][]const u8,
};

pub const LocalizationTable = struct {
    languages: [][]const u8,
    records: []CsvRecord,
    allocator: std.mem.Allocator,

    pub fn deinit(self: *LocalizationTable) void {
        for (self.languages) |lang| {
            self.allocator.free(lang);
        }
        self.allocator.free(self.languages);

        for (self.records) |rec| {
            self.allocator.free(rec.key);
            for (rec.values) |val| {
                self.allocator.free(val);
            }
            self.allocator.free(rec.values);
        }
        self.allocator.free(self.records);
    }
};

/// Validates whether a key string is a valid Zig identifier ([a-zA-Z_][a-zA-Z0-9_]*).
pub fn isValidIdentifier(name: []const u8) bool {
    if (name.len == 0) return false;
    for (name, 0..) |c, i| {
        if (i == 0) {
            if (!((c >= 'a' and c <= 'z') or (c >= 'A' and c <= 'Z') or c == '_')) {
                return false;
            }
        } else {
            if (!((c >= 'a' and c <= 'z') or (c >= 'A' and c <= 'Z') or (c >= '0' and c <= '9') or c == '_')) {
                return false;
            }
        }
    }
    return true;
}

/// Parses a single CSV line into an array of field slices.
/// Supports quoted fields (e.g. `"hello, world"`, `"say ""hi"""`).
pub fn parseCsvLine(allocator: std.mem.Allocator, line: []const u8) ![][]const u8 {
    var fields: std.ArrayList([]const u8) = .empty;
    errdefer {
        for (fields.items) |f| allocator.free(f);
        fields.deinit(allocator);
    }

    var i: usize = 0;
    while (i <= line.len) {
        if (i == line.len) {
            // Trailing empty field if line ended with comma
            if (line.len > 0 and line[line.len - 1] == ',') {
                const empty = try allocator.dupe(u8, "");
                try fields.append(allocator, empty);
            }
            break;
        }

        if (line[i] == '"') {
            // Quoted field
            i += 1;
            var val: std.ArrayList(u8) = .empty;
            defer val.deinit(allocator);

            while (i < line.len) {
                if (line[i] == '"') {
                    if (i + 1 < line.len and line[i + 1] == '"') {
                        // Escaped quote ""
                        try val.append(allocator, '"');
                        i += 2;
                    } else {
                        // Closing quote
                        i += 1;
                        break;
                    }
                } else {
                    try val.append(allocator, line[i]);
                    i += 1;
                }
            }

            // Skip until next comma or end of line
            while (i < line.len and line[i] != ',') : (i += 1) {}
            if (i < line.len and line[i] == ',') i += 1;

            const owned = try val.toOwnedSlice(allocator);
            try fields.append(allocator, owned);
        } else {
            // Unquoted field
            const start = i;
            while (i < line.len and line[i] != ',') : (i += 1) {}
            const raw = std.mem.trim(u8, line[start..i], " \t\r");
            const owned = try allocator.dupe(u8, raw);
            try fields.append(allocator, owned);
            if (i < line.len and line[i] == ',') i += 1;
        }
    }

    return try fields.toOwnedSlice(allocator);
}

/// Parses full CSV text content into a LocalizationTable.
pub fn parseCsv(allocator: std.mem.Allocator, csv_text: []const u8) !LocalizationTable {
    var lines_it = std.mem.splitScalar(u8, csv_text, '\n');

    // 1. Parse header line
    var header_fields: ?[][]const u8 = null;
    while (lines_it.next()) |raw_line| {
        const trimmed = std.mem.trim(u8, raw_line, " \t\r");
        if (trimmed.len == 0 or trimmed[0] == '#') continue;

        header_fields = try parseCsvLine(allocator, trimmed);
        break;
    }

    const headers = header_fields orelse return error.EmptyCsv;
    defer {
        for (headers) |h| allocator.free(h);
        allocator.free(headers);
    }

    if (headers.len < 2) return error.InvalidHeader;
    if (!std.ascii.eqlIgnoreCase(headers[0], "key")) return error.InvalidHeader;

    // Check duplicate language codes & valid identifiers
    var languages: std.ArrayList([]const u8) = .empty;
    errdefer {
        for (languages.items) |l| allocator.free(l);
        languages.deinit(allocator);
    }

    for (headers[1..]) |lang| {
        if (!isValidIdentifier(lang)) return error.InvalidHeader;
        for (languages.items) |existing| {
            if (std.mem.eql(u8, existing, lang)) return error.DuplicateLanguage;
        }
        const lang_dupe = try allocator.dupe(u8, lang);
        try languages.append(allocator, lang_dupe);
    }

    // 2. Parse data rows
    var records: std.ArrayList(CsvRecord) = .empty;
    errdefer {
        for (records.items) |rec| {
            allocator.free(rec.key);
            for (rec.values) |val| allocator.free(val);
            allocator.free(rec.values);
        }
        records.deinit(allocator);
    }

    var key_set = std.StringHashMap(void).init(allocator);
    defer key_set.deinit();

    while (lines_it.next()) |raw_line| {
        const trimmed = std.mem.trim(u8, raw_line, " \t\r");
        if (trimmed.len == 0 or trimmed[0] == '#') continue;

        const row = try parseCsvLine(allocator, trimmed);
        defer {
            for (row) |f| allocator.free(f);
            allocator.free(row);
        }

        if (row.len != headers.len) return error.MismatchedColumns;

        const key = row[0];
        if (!isValidIdentifier(key)) return error.InvalidKeyIdentifier;
        if (key_set.contains(key)) return error.DuplicateKey;

        const owned_key = try allocator.dupe(u8, key);
        try key_set.put(owned_key, {});

        var vals = try allocator.alloc([]const u8, languages.items.len);
        errdefer {
            for (vals) |v| allocator.free(v);
            allocator.free(vals);
        }

        for (row[1..], 0..) |v, idx| {
            vals[idx] = try allocator.dupe(u8, v);
        }

        try records.append(allocator, .{
            .key = owned_key,
            .values = vals,
        });
    }

    return LocalizationTable{
        .languages = try languages.toOwnedSlice(allocator),
        .records = try records.toOwnedSlice(allocator),
        .allocator = allocator,
    };
}

/// Collects and deduplicates all unique Unicode codepoints present across all records in the table.
/// By default, includes printable ASCII (32..126) so standard Latin numerals & punctuation are available.
pub fn collectCodepoints(
    allocator: std.mem.Allocator,
    table: LocalizationTable,
    include_ascii: bool,
) ![]u21 {
    var raw_cps: std.ArrayList(u21) = .empty;
    defer raw_cps.deinit(allocator);

    for (table.records) |rec| {
        for (rec.values) |val| {
            const utf8_view = std.unicode.Utf8View.init(val) catch return error.InvalidUtf8;
            var iter = utf8_view.iterator();
            while (iter.nextCodepoint()) |cp| {
                try raw_cps.append(allocator, cp);
            }
        }
    }

    return try subset.dedupCodepoints(allocator, raw_cps.items, include_ascii);
}

/// Writes codepoints as a compact UTF-8 encoded string to the writer.
pub fn writeCodepointsAsUtf8(writer: *std.Io.Writer, codepoints: []const u21) !void {
    var buf: [4]u8 = undefined;
    for (codepoints) |cp| {
        const len = std.unicode.utf8Encode(cp, &buf) catch continue;
        try writer.writeAll(buf[0..len]);
    }
}

fn writeEscapedString(writer: *std.Io.Writer, str: []const u8) !void {
    try writer.writeByte('"');
    for (str) |c| {
        switch (c) {
            '\\' => try writer.writeAll("\\\\"),
            '"' => try writer.writeAll("\\\""),
            '\n' => try writer.writeAll("\\n"),
            '\r' => try writer.writeAll("\\r"),
            '\t' => try writer.writeAll("\\t"),
            else => {
                if (c < 0x20) {
                    try writer.print("\\x{X:0>2}", .{c});
                } else {
                    try writer.writeByte(c);
                }
            },
        }
    }
    try writer.writeByte('"');
}

/// Generates strongly-typed Zig source file matching `docs/text_and_localization.md`.
pub fn generateTextsSource(writer: *std.Io.Writer, table: LocalizationTable) !void {
    try writer.writeAll(
        \\// Generated by zamgba useg. DO NOT EDIT MANUALLY.
        \\const std = @import("std");
        \\
        \\
    );

    // 1. Language enum
    try writer.writeAll("pub const Language = enum(u8) {\n");
    for (table.languages, 0..) |lang, idx| {
        try writer.print("    {s} = {d},\n", .{ lang, idx });
    }
    try writer.writeAll("};\n\n");

    // 2. TextKey enum
    try writer.writeAll("pub const TextKey = enum(u16) {\n");
    for (table.records) |rec| {
        try writer.print("    {s},\n", .{rec.key});
    }
    try writer.writeAll("};\n\n");

    // 3. Nested string constants: strings.<lang>.<key>
    try writer.writeAll("// Compact ROM string tables\n");
    try writer.writeAll("pub const strings = struct {\n");
    for (table.languages, 0..) |lang, lang_idx| {
        try writer.print("    pub const {s} = struct {{\n", .{lang});
        for (table.records) |rec| {
            try writer.print("        pub const {s} = ", .{rec.key});
            try writeEscapedString(writer, rec.values[lang_idx]);
            try writer.writeAll(";\n");
        }
        try writer.writeAll("    };\n");
    }
    try writer.writeAll("};\n\n");

    // 4. Flat lookup tables per language
    for (table.languages) |lang| {
        try writer.print("const table_{s} = [{d}][]const u8{{\n", .{ lang, table.records.len });
        for (table.records) |rec| {
            try writer.print("    strings.{s}.{s},\n", .{ lang, rec.key });
        }
        try writer.writeAll("};\n\n");
    }

    // 5. O(1) getter function: pub fn get(key: TextKey, lang: Language) []const u8
    try writer.writeAll(
        \\/// Lookup localized string by key and language with O(1) direct ROM indexing.
        \\pub fn get(key: TextKey, lang: Language) []const u8 {
        \\    const idx = @intFromEnum(key);
        \\    return switch (lang) {
        \\
    );
    for (table.languages) |lang| {
        try writer.print("        .{s} => table_{s}[idx],\n", .{ lang, lang });
    }
    try writer.writeAll(
        \\    };
        \\}
        \\
    );
}

// ============================================================================
// Unit Tests (TDD Red & Green)
// ============================================================================

test "[SCN001: parse multilingual CSV with standard headers and rows]" {
    const csv_sample =
        \\key,en,zh
        \\msg_start,START,开始游戏
        \\msg_welcome,Welcome to ZamGBA!,欢迎来到 ZamGBA 世界！
    ;

    var table = try parseCsv(std.testing.allocator, csv_sample);
    defer table.deinit();

    try std.testing.expectEqual(@as(usize, 2), table.languages.len);
    try std.testing.expectEqualStrings("en", table.languages[0]);
    try std.testing.expectEqualStrings("zh", table.languages[1]);

    try std.testing.expectEqual(@as(usize, 2), table.records.len);
    try std.testing.expectEqualStrings("msg_start", table.records[0].key);
    try std.testing.expectEqualStrings("START", table.records[0].values[0]);
    try std.testing.expectEqualStrings("开始游戏", table.records[0].values[1]);
}

test "[SCN002: handle quoted CSV fields with commas and escaped quotes]" {
    const csv_sample =
        \\key,en,zh
        \\msg_greet,"Hello, friend!","你好，朋友！"
        \\msg_quote,"He said, ""Go!""","他说：""走！"""
    ;

    var table = try parseCsv(std.testing.allocator, csv_sample);
    defer table.deinit();

    try std.testing.expectEqual(@as(usize, 2), table.records.len);
    try std.testing.expectEqualStrings("Hello, friend!", table.records[0].values[0]);
    try std.testing.expectEqualStrings("你好，朋友！", table.records[0].values[1]);
    try std.testing.expectEqualStrings("He said, \"Go!\"", table.records[1].values[0]);
    try std.testing.expectEqualStrings("他说：\"走！\"", table.records[1].values[1]);
}

test "[SCN003: reject invalid key identifier or mismatched column counts]" {
    const invalid_key_csv =
        \\key,en,zh
        \\123_invalid,hello,nihao
    ;
    try std.testing.expectError(error.InvalidKeyIdentifier, parseCsv(std.testing.allocator, invalid_key_csv));

    const mismatch_csv =
        \\key,en,zh
        \\msg_short,hello
    ;
    try std.testing.expectError(error.MismatchedColumns, parseCsv(std.testing.allocator, mismatch_csv));
}

test "[SCN004: scan and deduplicate unicode codepoints from multilingual texts]" {
    const csv_sample =
        \\key,en,zh
        \\msg_1,A,字
        \\msg_2,B,体
    ;

    var table = try parseCsv(std.testing.allocator, csv_sample);
    defer table.deinit();

    const cps = try collectCodepoints(std.testing.allocator, table, false);
    defer std.testing.allocator.free(cps);

    try std.testing.expectEqual(@as(usize, 4), cps.len);
    try std.testing.expectEqual('A', cps[0]);
    try std.testing.expectEqual('B', cps[1]);
    try std.testing.expectEqual('体', cps[2]);
    try std.testing.expectEqual('字', cps[3]);
}

test "[SCN005: generate valid Zig texts source code matching specification]" {
    const csv_sample =
        \\key,en,zh
        \\msg_start,START,开始
    ;

    var table = try parseCsv(std.testing.allocator, csv_sample);
    defer table.deinit();

    var aw: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer aw.deinit();
    const writer = &aw.writer;

    try generateTextsSource(writer, table);

    const generated = aw.written();
    try std.testing.expect(std.mem.indexOf(u8, generated, "pub const Language = enum(u8) {") != null);
    try std.testing.expect(std.mem.indexOf(u8, generated, "pub const TextKey = enum(u16) {") != null);
    try std.testing.expect(std.mem.indexOf(u8, generated, "pub const strings = struct {") != null);
    try std.testing.expect(std.mem.indexOf(u8, generated, "pub fn get(key: TextKey, lang: Language) []const u8") != null);
    try std.testing.expect(std.mem.indexOf(u8, generated, "table_en") != null);
    try std.testing.expect(std.mem.indexOf(u8, generated, "table_zh") != null);
}
