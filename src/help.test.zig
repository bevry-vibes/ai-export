// Help-text contract tests for the Dorothy help structure.

const std = @import("std");
const testing = std.testing;
const help = @import("lib/help.zig");

fn indexOf(text: []const u8, needle: []const u8) usize {
    return std.mem.indexOf(u8, text, needle) orelse return std.math.maxInt(usize);
}

test "help keeps the Dorothy section order" {
    const text = help.usage;
    try testing.expect(indexOf(text, "ABOUT:") < indexOf(text, "USAGE:"));
    try testing.expect(indexOf(text, "USAGE:") < indexOf(text, "OPTIONS:"));
    try testing.expect(indexOf(text, "OPTIONS:") < indexOf(text, "ACTIONS:"));
    try testing.expect(indexOf(text, "ACTIONS:") < indexOf(text, "OUTPUT OPTIONS:"));
    try testing.expect(indexOf(text, "OUTPUT OPTIONS:") < indexOf(text, "EXIT STATUSES:"));
    try testing.expect(indexOf(text, "EXIT STATUSES:") < indexOf(text, "EXAMPLES:"));
}

test "help lists the actions and shared groups" {
    const text = help.usage;
    try testing.expect(std.mem.indexOf(u8, text, "`ai-export <action> [...arguments] [...options]`") != null);
    try testing.expect(std.mem.indexOf(u8, text, "An action is required: `companion`, `view`, `inspect`, `archive`, `session`, or `noise`.") != null);
    try testing.expect(std.mem.indexOf(u8, text, "`ai-export`\n") == null);
    try testing.expect(std.mem.indexOf(u8, text, "& companion <path> [...arguments]") != null);
    try testing.expect(std.mem.indexOf(u8, text, "& view [...arguments]") != null);
    try testing.expect(std.mem.indexOf(u8, text, "& inspect [...arguments]") != null);
    try testing.expect(std.mem.indexOf(u8, text, "& archive [...output] [...harness] [...arguments]") != null);
    try testing.expect(std.mem.indexOf(u8, text, "& session all|archived|unarchived|pinned|unpinned|archive|unarchive|pin|unpin|delete [...arguments]") != null);
    try testing.expect(std.mem.indexOf(u8, text, "Outputs JSONL objects with only `harness` and `session`.") != null);
    try testing.expect(std.mem.indexOf(u8, text, "Applies to companion, view, inspect, and session.") != null);
    try testing.expect(std.mem.indexOf(u8, text, "--[no-]dry | --dry-run\n    If enabled, print the expected outputs but do not write the expected outputs.") != null);
    try testing.expect(std.mem.indexOf(u8, text, "--[no-]tui") == null);
    try testing.expect(std.mem.indexOf(u8, text, "--only-prompts") == null);
    try testing.expect(indexOf(text, "--harness=<harness>\n        Select every session") < indexOf(text, "--stdin\n        Read JSONL objects"));
    try testing.expect(std.mem.indexOf(u8, text, "& export [...output]") == null);

    try testing.expect(std.mem.indexOf(u8, text, "& noise list [...output] [...harness] [...sources]") != null);
    try testing.expect(std.mem.indexOf(u8, text, "& noise delete [...output] [...harness] [...sources]") != null);
    try testing.expect(std.mem.indexOf(u8, text, "OUTPUT OPTIONS:") != null);
    try testing.expect(std.mem.indexOf(u8, text, "HARNESS OPTIONS:") != null);
    try testing.expect(std.mem.indexOf(u8, text, "NOISE SOURCE OPTIONS:") != null);
}

test "help appends usage errors under ERRORS" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const text = try help.withError(arena.allocator(), "missing action: use `companion`, `view`, `inspect`, `archive`, `session`, or `noise`");
    try testing.expect(std.mem.endsWith(u8, text, "\nERROR: missing action: use `companion`, `view`, `inspect`, `archive`, `session`, or `noise`\n"));
    try testing.expect(indexOf(text, "ERROR:") > indexOf(text, "EXAMPLES:"));
}

test "help has one global help option and no focused help" {
    const text = help.usage;
    try testing.expectEqual(@as(usize, 1), std.mem.count(u8, text, "--help"));
    try testing.expect(std.mem.indexOf(u8, text, "--help | -h | help") != null);
    try testing.expect(std.mem.indexOf(u8, text, "--version | -V | version") != null);
    try testing.expect(std.mem.indexOf(u8, text, "Print the `ai-export` version.") != null);
    try testing.expect(std.mem.indexOf(u8, text, "--archive=...<path>") != null);
    try testing.expect(std.mem.indexOf(u8, text, "[0]  success") != null);
    try testing.expect(std.mem.indexOf(u8, text, "Full registry under `exit status registry` inside `DESIGN.md`") != null);
}
