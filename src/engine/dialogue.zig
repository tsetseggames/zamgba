const std = @import("std");
const hal = @import("zamgba-hal");
const InputState = @import("input.zig").InputState;
const Key = hal.joypad.Key;

/// State of the dialogue box progression.
pub const DialogueState = enum {
    idle,
    typing,
    waiting_prompt,
    finished,
};

/// Feedback returned from each `update()` tick.
/// Designed for incremental Mode 0 tile streaming, audio SFX triggers, and event polling.
pub const DialogueUpdateStatus = struct {
    /// Newly revealed UTF-8 slice on this exact frame (empty if no new codepoint revealed).
    new_char: []const u8 = "",
    /// Whether the current page has just reached its end on this frame.
    page_completed: bool = false,
    /// Whether the dialogue sequence was finished or dismissed on this frame.
    dialogue_finished: bool = false,
};

pub const DialogueBoxConfig = struct {
    char_delay_frames: u8 = 2,
    confirm_key: ?Key = .A,
    dismiss_key: ?Key = .B,
};

fn countCodepoints(text: []const u8) usize {
    const view = std.unicode.Utf8View.init(text) catch return text.len;
    var count: usize = 0;
    var iter = view.iterator();
    while (iter.nextCodepoint() != null) {
        count += 1;
    }
    return count;
}

fn isKeyJustPressed(input: ?*const InputState, key: ?Key) bool {
    const in = input orelse return false;
    const k = key orelse return false;
    return in.isJustPressed(k);
}

/// Pure model state machine for dialogue progression.
/// Completely decoupled from rendering, screen coordinates, and fonts.
pub const DialogueBox = struct {
    config: DialogueBoxConfig,
    state: DialogueState = .idle,
    pages: []const []const u8 = &[_][]const u8{},
    current_page_idx: usize = 0,
    revealed_bytes: usize = 0,
    revealed_codepoints: usize = 0,
    total_codepoints_current_page: usize = 0,
    frame_timer: u8 = 0,
    just_finished: bool = false,
    single_page_buf: [1][]const u8 = undefined,

    pub fn init(config: DialogueBoxConfig) DialogueBox {
        return .{
            .config = config,
            .state = .idle,
        };
    }

    pub fn start(self: *DialogueBox, pages: []const []const u8) void {
        self.pages = pages;
        self.just_finished = false;
        if (pages.len == 0) {
            self.total_codepoints_current_page = 0;
            self.state = .finished;
            return;
        }
        self.loadPage(0);
    }

    pub fn startSingle(self: *DialogueBox, text: []const u8) void {
        self.single_page_buf[0] = text;
        self.start(&self.single_page_buf);
    }

    /// Advances dialogue progression by one frame and handles edge-triggered gamepad inputs.
    /// Returns `DialogueUpdateStatus` describing any incremental updates occurring on this frame.
    pub fn update(self: *DialogueBox, input: ?*const InputState) DialogueUpdateStatus {
        self.just_finished = false;

        if (self.state == .idle or self.state == .finished) {
            return .{};
        }

        if (isKeyJustPressed(input, self.config.dismiss_key)) {
            self.dismiss();
            return .{ .dialogue_finished = true };
        }

        switch (self.state) {
            .idle, .finished => return .{},
            .typing => return self.updateTyping(input),
            .waiting_prompt => return self.updateWaitingPrompt(input),
        }
    }

    /// Returns the complete UTF-8 slice of the current page revealed up to this moment.
    ///
    /// NOTE: This function is primarily intended for DEBUGGING, test assertions, and full
    /// static redraws. For high-performance Mode 0 streaming, prefer consuming the incremental
    /// `DialogueUpdateStatus.new_char` returned by `update()`. Furthermore, future rich-text
    /// formatting tags (e.g., color commands) may be stripped from visual stream output while
    /// remaining in raw text slices.
    pub fn getRevealedText(self: *const DialogueBox) []const u8 {
        if (self.state == .idle or self.current_page_idx >= self.pages.len) return "";
        const page = self.pages[self.current_page_idx];
        return page[0..self.revealed_bytes];
    }

    pub fn dismiss(self: *DialogueBox) void {
        if (self.state == .idle or self.state == .finished) return;
        self.finish();
    }

    fn finish(self: *DialogueBox) void {
        self.state = .finished;
        self.just_finished = true;
    }

    fn loadPage(self: *DialogueBox, page_idx: usize) void {
        self.current_page_idx = page_idx;
        self.revealed_bytes = 0;
        self.revealed_codepoints = 0;
        self.frame_timer = 0;

        const page = self.pages[page_idx];
        self.total_codepoints_current_page = countCodepoints(page);
        if (self.total_codepoints_current_page == 0) {
            self.state = .waiting_prompt;
        } else {
            self.state = .typing;
        }
    }

    fn fastForwardCurrentPage(self: *DialogueBox) void {
        const page = self.pages[self.current_page_idx];
        self.revealed_bytes = page.len;
        self.revealed_codepoints = self.total_codepoints_current_page;
        self.state = .waiting_prompt;
    }

    fn revealNextCodepoint(self: *DialogueBox) []const u8 {
        const page = self.pages[self.current_page_idx];
        if (self.revealed_bytes >= page.len) return "";

        const start_idx = self.revealed_bytes;
        const next_byte = page[start_idx];
        const cp_len = std.unicode.utf8ByteSequenceLength(next_byte) catch 1;
        self.revealed_bytes = @min(page.len, self.revealed_bytes + cp_len);
        self.revealed_codepoints += 1;
        return page[start_idx..self.revealed_bytes];
    }

    fn advanceTypewriter(self: *DialogueBox) []const u8 {
        self.frame_timer += 1;
        const delay = if (self.config.char_delay_frames == 0) 1 else self.config.char_delay_frames;
        if (self.frame_timer < delay) return "";

        self.frame_timer = 0;
        const slice = self.revealNextCodepoint();
        if (self.revealed_codepoints >= self.total_codepoints_current_page or
            self.revealed_bytes >= self.pages[self.current_page_idx].len)
        {
            self.state = .waiting_prompt;
        }
        return slice;
    }

    fn updateTyping(self: *DialogueBox, input: ?*const InputState) DialogueUpdateStatus {
        if (isKeyJustPressed(input, self.config.confirm_key)) {
            self.fastForwardCurrentPage();
            return .{ .page_completed = true };
        }
        const new_char = self.advanceTypewriter();
        const page_completed = (self.state == .waiting_prompt);
        return .{
            .new_char = new_char,
            .page_completed = page_completed,
        };
    }

    fn updateWaitingPrompt(self: *DialogueBox, input: ?*const InputState) DialogueUpdateStatus {
        if (!isKeyJustPressed(input, self.config.confirm_key)) return .{};

        if (self.current_page_idx + 1 < self.pages.len) {
            self.loadPage(self.current_page_idx + 1);
            return .{};
        } else {
            self.finish();
            return .{ .dialogue_finished = true };
        }
    }

    pub fn isOpen(self: *const DialogueBox) bool {
        return self.state == .typing or self.state == .waiting_prompt;
    }

    pub fn isTyping(self: *const DialogueBox) bool {
        return self.state == .typing;
    }

    pub fn isWaitingPrompt(self: *const DialogueBox) bool {
        return self.state == .waiting_prompt;
    }

    pub fn isFinished(self: *const DialogueBox) bool {
        return self.state == .finished;
    }

    pub fn isJustFinished(self: *const DialogueBox) bool {
        return self.just_finished;
    }

    pub fn isIdle(self: *const DialogueBox) bool {
        return self.state == .idle;
    }

    pub fn isLastPage(self: *const DialogueBox) bool {
        if (self.pages.len == 0) return false;
        return self.current_page_idx + 1 >= self.pages.len;
    }
};

// ============================================================================
// Unit Tests (TDD Red)
// ============================================================================

test "[DLG001: dialogue box initialization and idle state]" {
    const box = DialogueBox.init(.{
        .char_delay_frames = 3,
        .confirm_key = .A,
        .dismiss_key = .B,
    });

    try std.testing.expect(box.isIdle());
    try std.testing.expect(!box.isOpen());
    try std.testing.expect(!box.isTyping());
    try std.testing.expect(!box.isWaitingPrompt());
    try std.testing.expect(!box.isFinished());
    try std.testing.expect(!box.isJustFinished());
    try std.testing.expectEqualStrings("", box.getRevealedText());
}

test "[DLG002: typewriter codepoint reveal progression according to cadence]" {
    var box = DialogueBox.init(.{
        .char_delay_frames = 2,
    });

    // Multibyte UTF-8 string: "Hello 你好"
    // 'H', 'e', 'l', 'l', 'o', ' ', '你'(3 bytes), '好'(3 bytes)
    box.startSingle("Hello 你好");

    try std.testing.expect(box.isOpen());
    try std.testing.expect(box.isTyping());
    try std.testing.expectEqualStrings("", box.getRevealedText());

    var input = InputState{};

    // Frame 1: timer = 1 < 2 => no new char
    var status = box.update(&input);
    try std.testing.expectEqualStrings("", status.new_char);
    try std.testing.expect(!status.page_completed);
    try std.testing.expectEqualStrings("", box.getRevealedText());
    try std.testing.expect(box.isTyping());

    // Frame 2: timer = 2 => reveals 'H'
    status = box.update(&input);
    try std.testing.expectEqualStrings("H", status.new_char);
    try std.testing.expect(!status.page_completed);
    try std.testing.expectEqualStrings("H", box.getRevealedText());

    // Frame 3: timer = 1
    status = box.update(&input);
    try std.testing.expectEqualStrings("", status.new_char);
    try std.testing.expectEqualStrings("H", box.getRevealedText());

    // Frame 4: timer = 2 => reveals 'e'
    status = box.update(&input);
    try std.testing.expectEqualStrings("e", status.new_char);
    try std.testing.expectEqualStrings("He", box.getRevealedText());
}

test "[DLG003: fast forward instant page reveal on confirm key]" {
    var box = DialogueBox.init(.{
        .char_delay_frames = 5,
        .confirm_key = .A,
    });

    box.startSingle("ZamGBA Adventure");
    try std.testing.expect(box.isTyping());

    var input = InputState{};
    // Advance 1 frame with no button pressed
    _ = box.update(&input);
    try std.testing.expect(box.isTyping());

    // Press button A to fast-forward
    input.updateWithRaw(@backingInt(Key.A));
    const status = box.update(&input);
    try std.testing.expect(status.page_completed);
    try std.testing.expect(!status.dialogue_finished);

    // Should immediately reveal the entire text and transition to waiting_prompt
    try std.testing.expectEqualStrings("ZamGBA Adventure", box.getRevealedText());
    try std.testing.expect(box.isWaitingPrompt());
    try std.testing.expect(!box.isTyping());
}

test "[DLG004: pagination across multiple pages on confirm key]" {
    var box = DialogueBox.init(.{
        .char_delay_frames = 1,
        .confirm_key = .A,
    });

    const pages = [_][]const u8{
        "Page 1",
        "Page 2",
    };
    box.start(&pages);

    var input = InputState{};

    // Fast forward page 1
    input.updateWithRaw(@backingInt(Key.A));
    _ = box.update(&input);
    try std.testing.expect(box.isWaitingPrompt());
    try std.testing.expectEqualStrings("Page 1", box.getRevealedText());

    // Next frame: release A
    input.updateWithRaw(0);
    _ = box.update(&input);
    try std.testing.expect(box.isWaitingPrompt());

    // Press A to advance to Page 2
    input.updateWithRaw(@backingInt(Key.A));
    _ = box.update(&input);
    try std.testing.expect(box.isTyping());
    try std.testing.expectEqualStrings("", box.getRevealedText());

    // Fast forward page 2
    _ = box.update(&input);
    input.updateWithRaw(@backingInt(Key.A));
    _ = box.update(&input);
    try std.testing.expect(box.isWaitingPrompt());
    try std.testing.expectEqualStrings("Page 2", box.getRevealedText());
}

test "[DLG005: dialogue finish and just_finished polling edge detection on last page]" {
    var box = DialogueBox.init(.{
        .char_delay_frames = 1,
        .confirm_key = .A,
    });

    box.startSingle("The End");

    var input = InputState{};
    // Fast forward to waiting_prompt
    input.updateWithRaw(@backingInt(Key.A));
    _ = box.update(&input);
    try std.testing.expect(box.isWaitingPrompt());
    try std.testing.expect(!box.isJustFinished());

    // Release A
    input.updateWithRaw(0);
    _ = box.update(&input);

    // Press A while in waiting_prompt on the last page
    input.updateWithRaw(@backingInt(Key.A));
    const status = box.update(&input);

    // Finished transition frame: just_finished is true
    try std.testing.expect(status.dialogue_finished);
    try std.testing.expect(box.isFinished());
    try std.testing.expect(!box.isOpen());
    try std.testing.expect(box.isJustFinished());

    // Next frame: just_finished resets to false, but isFinished remains true until next start
    _ = box.update(&input);
    try std.testing.expect(box.isFinished());
    try std.testing.expect(!box.isJustFinished());
}

test "[DLG006: dismiss key immediately closes dialogue from typing or waiting state]" {
    var box = DialogueBox.init(.{
        .char_delay_frames = 5,
        .confirm_key = .A,
        .dismiss_key = .B,
    });

    box.startSingle("Dismiss Me");
    try std.testing.expect(box.isTyping());

    var input = InputState{};
    // Press B during typing
    // Press B during typing => immediately finishes
    input.updateWithRaw(@backingInt(Key.B));
    const status = box.update(&input);

    try std.testing.expect(status.dialogue_finished);
    try std.testing.expect(box.isFinished());
    try std.testing.expect(!box.isOpen());
    try std.testing.expect(box.isJustFinished());

    // Next frame clears just_finished
    _ = box.update(&input);
    try std.testing.expect(!box.isJustFinished());
}

test "[DLG007: explicit dismiss method immediately closes dialogue without input]" {
    var box = DialogueBox.init(.{
        .char_delay_frames = 5,
    });

    box.startSingle("Explicit Dismiss");
    try std.testing.expect(box.isTyping());

    box.dismiss();

    try std.testing.expect(box.isFinished());
    try std.testing.expect(!box.isOpen());
    try std.testing.expect(box.isJustFinished());
}

test "[DLG008: isLastPage query returns true only on the final page of dialogue sequence]" {
    var box = DialogueBox.init(.{
        .char_delay_frames = 1,
        .confirm_key = .A,
    });

    try std.testing.expect(!box.isLastPage());

    const pages = [_][]const u8{
        "First Page",
        "Second Page",
    };
    box.start(&pages);

    // On page 0: not last page
    try std.testing.expect(!box.isLastPage());

    var input = InputState{};
    // Fast forward page 0 to waiting_prompt
    input.updateWithRaw(@backingInt(Key.A));
    _ = box.update(&input);
    try std.testing.expect(!box.isLastPage());

    // Advance to page 1
    input.updateWithRaw(0);
    _ = box.update(&input);
    input.updateWithRaw(@backingInt(Key.A));
    _ = box.update(&input);

    // On page 1 (last page): isLastPage must be true
    try std.testing.expect(box.isLastPage());
}
