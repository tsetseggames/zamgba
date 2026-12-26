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

/// Configuration for DialogueBox timing and gamepad keys.
pub const DialogueBoxConfig = struct {
    char_delay_frames: u8 = 2,
    confirm_key: ?Key = .A,
    dismiss_key: ?Key = .B,
};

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
        _ = self;
        _ = pages;
        // Stub for TDD Red
    }

    pub fn startSingle(self: *DialogueBox, text: []const u8) void {
        _ = self;
        _ = text;
        // Stub for TDD Red
    }

    pub fn update(self: *DialogueBox, input: ?*const InputState) void {
        _ = self;
        _ = input;
        // Stub for TDD Red
    }

    pub fn dismiss(self: *DialogueBox) void {
        _ = self;
        // Stub for TDD Red
    }

    pub fn getRevealedText(self: *const DialogueBox) []const u8 {
        _ = self;
        // Stub for TDD Red
        return "";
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
    box.update(&input);
    try std.testing.expectEqualStrings("", box.getRevealedText());
    try std.testing.expect(box.isTyping());

    // Frame 2: timer = 2 => reveals 'H'
    box.update(&input);
    try std.testing.expectEqualStrings("H", box.getRevealedText());

    // Frame 3: timer = 1
    box.update(&input);
    try std.testing.expectEqualStrings("H", box.getRevealedText());

    // Frame 4: timer = 2 => reveals 'He'
    box.update(&input);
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
    box.update(&input);
    try std.testing.expect(box.isTyping());

    // Press button A to fast-forward
    input.updateWithRaw(@backingInt(Key.A));
    box.update(&input);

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
    box.update(&input);
    try std.testing.expect(box.isWaitingPrompt());
    try std.testing.expectEqualStrings("Page 1", box.getRevealedText());

    // Next frame: release A
    input.updateWithRaw(0);
    box.update(&input);
    try std.testing.expect(box.isWaitingPrompt());

    // Press A to advance to Page 2
    input.updateWithRaw(@backingInt(Key.A));
    box.update(&input);
    try std.testing.expect(box.isTyping());
    try std.testing.expectEqualStrings("", box.getRevealedText());

    // Fast forward page 2
    box.update(&input);
    input.updateWithRaw(@backingInt(Key.A));
    box.update(&input);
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
    box.update(&input);
    try std.testing.expect(box.isWaitingPrompt());
    try std.testing.expect(!box.isJustFinished());

    // Release A
    input.updateWithRaw(0);
    box.update(&input);

    // Press A while in waiting_prompt on the last page
    input.updateWithRaw(@backingInt(Key.A));
    box.update(&input);

    // Finished transition frame: just_finished is true
    try std.testing.expect(box.isFinished());
    try std.testing.expect(!box.isOpen());
    try std.testing.expect(box.isJustFinished());

    // Next frame: just_finished resets to false, but isFinished remains true until next start
    box.update(&input);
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
    input.updateWithRaw(@backingInt(Key.B));
    box.update(&input);

    try std.testing.expect(box.isFinished());
    try std.testing.expect(!box.isOpen());
    try std.testing.expect(box.isJustFinished());

    // Next frame clears just_finished
    box.update(&input);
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
