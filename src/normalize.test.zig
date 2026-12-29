// Unless explicitly acquired and licensed from Licensor under another
// license, the contents of this file are subject to the Reciprocal Public
// License ("RPL") Version 1.5, or subsequent versions as allowed by the RPL,
// and You may not copy or use this file in either source code or executable
// form, except in compliance with the terms and conditions of the RPL.
//
// All software distributed under the RPL is provided strictly on an "AS IS" basis, WITHOUT WARRANTY OF ANY KIND. See LICENSE.md (RPL-1.5).

const std = @import("std");
const testing = std.testing;
const model = @import("lib/model.zig");
const normalize = @import("lib/normalize.zig");
const dedupe = @import("lib/dedupe.zig");
const noise = @import("lib/noise.zig");
const platform = @import("lib/platform.zig");
const prune = @import("lib/prune.zig");
const title = @import("lib/title.zig");
const redact = @import("lib/redact.zig");
const kagi = @import("lib/kagi.zig");

test {
    _ = @import("transcript.test.zig");
    _ = @import("cache.test.zig");
    _ = @import("help.test.zig");
    _ = @import("lib/companion.zig");
    _ = @import("lib/view.zig");
    _ = @import("readers.test.zig");
    _ = @import("lib/platform.zig");
    _ = @import("lib/tool.zig");
    _ = @import("lib/trash.zig");
    _ = @import("lib/session_actions.zig");
    _ = @import("lib/session_delete.zig");
    _ = @import("lib/pin_state.zig");
    _ = @import("lib/rune_desktop.zig");
    _ = title;
    _ = redact;
    _ = @import("lib/desertant.zig");
    _ = kagi;
}

fn parse(a: std.mem.Allocator, bytes: []const u8) !std.json.Value {
    const parsed = try std.json.parseFromSlice(std.json.Value, a, bytes, .{});
    return parsed.value;
}

fn testSession(harness: []const u8, messages: []const model.Message) model.Session {
    return .{
        .id = "ses_test",
        .harness = harness,
        .title = "test",
        .stamp = "test",
        .source_path = "/tmp/project/.crush/crush.db#ses_test",
        .messages = messages,
    };
}

test "noise matches the normalized first user message" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const messages = try a.alloc(model.Message, 1);
    messages[0] = .{ .role = "user", .content = "Run AGENT-DETECT-DEV FIXTURES CAPTURE in the current working directory" };
    try testing.expect(noise.match(a, testSession("opencode", messages)) != null);
    messages[0] = .{ .role = "user", .content = "Run agent-detect.exe fixtures capture in the current working directory" };
    try testing.expect(noise.match(a, testSession("opencode", messages)) != null);
    messages[0] = .{ .role = "user", .content = "Run agent-detect-dev.exe fixtures capture in the current working directory" };
    try testing.expect(noise.match(a, testSession("opencode", messages)) != null);
    messages[0] = .{ .role = "user", .content = "Reply with the single word OK" };
    try testing.expect(noise.match(a, testSession("opencode", messages)) != null);
    messages[0] = .{ .role = "user", .content = "Reply with the single word: PONG" };
    try testing.expect(noise.match(a, testSession("opencode", messages)) != null);
}

test "noise export scan preserves update and context flags" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDirPath(std.testing.io, "pi/json");
    const output = try std.fs.path.join(a, &.{ std.testing.TmpDir.parent_dir_path, tmp.sub_path[0..] });
    const doc =
        \\{"session":{"id":"s1","harness":"pi","title":"t","stamp":"2026-01-01 00-00"},"messages":[
        \\{"kind":"text","role":"user","time":"","provider":"","model":"","content":"run `agent-detect-dev.exe fixtures capture` in the current working directory","context":true},
        \\{"kind":"text","role":"user","time":"","provider":"","model":"","content":"run `agent-detect-dev.exe fixtures capture` in the current working directory"},
        \\{"kind":"text","role":"assistant","time":"","provider":"","model":"","content":"checking","update":true},
        \\{"kind":"text","role":"assistant","time":"","provider":"","model":"","content":"checking again","update":true},
        \\{"kind":"text","role":"assistant","time":"","provider":"","model":"","content":"done"}
        \\]}
    ;
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "pi/json/s1.json", .data = doc });
    const entries = try prune.collectExport(a, std.testing.io, output, "pi");
    try testing.expectEqual(@as(usize, 1), entries.items.len);
    try testing.expectEqualStrings("s1", entries.items[0].id);
}

test "noise ignores a prompt that is not the first message" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const messages = try a.alloc(model.Message, 2);
    messages[0] = .{ .role = "assistant", .content = "hello" };
    messages[1] = .{ .role = "user", .content = "run agent-detect-dev fixtures capture" };
    try testing.expectEqual(@as(?[]const u8, null), noise.match(a, testSession("opencode", messages)));
}

test "noise allows one distinct assistant response but not two" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const one = try a.alloc(model.Message, 3);
    one[0] = .{ .role = "user", .content = "Reply with exactly: pong" };
    one[1] = .{ .role = "assistant", .content = "pong" };
    one[2] = .{ .role = "assistant", .content = "pong" };
    try testing.expect(noise.match(a, testSession("opencode", one)) != null);
    const two = try a.alloc(model.Message, 3);
    two[0] = .{ .role = "user", .content = "Reply with exactly: pong" };
    two[1] = .{ .role = "assistant", .content = "pong" };
    two[2] = .{ .role = "assistant", .content = "something else" };
    try testing.expectEqual(@as(?[]const u8, null), noise.match(a, testSession("opencode", two)));
}

test "noise filters fixture capture commands regardless of response count" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const messages = try a.alloc(model.Message, 4);
    messages[0] = .{ .role = "user", .content = "run `C:\\Users\\balup\\Projects\\vibes\\agent-detect\\zig-out\\bin\\agent-detect-dev.exe fixtures capture` in the current working directory and report the result" };
    messages[1] = .{ .role = "assistant", .content = "I'll run that command in the current working directory." };
    messages[2] = .{ .role = "assistant", .content = "Command succeeded. Let me verify what it produced." };
    messages[3] = .{ .role = "assistant", .content = "Result: success." };
    try testing.expect(noise.match(a, testSession("opencode", messages)) != null);
    messages[0] = .{ .role = "user", .content = "run `agent-detect-dev fixtures capture` in the current working directory and report its stdout, stderr, and exit status" };
    try testing.expect(noise.match(a, testSession("opencode", messages)) != null);
    messages[0] = .{ .role = "user", .content = "run `/Users/balupton/Projects/vibes/agent-detect/zig-out/bin/agent-detect-dev fixtures capture` in the current working directory and report its stdout, stderr, and exit status" };
    try testing.expect(noise.match(a, testSession("opencode", messages)) != null);
}

test "noise ignores a discussion that merely mentions fixture capture" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const messages = try a.alloc(model.Message, 3);
    messages[0] = .{ .role = "user", .content = "Why did `agent-detect-dev.exe fixtures capture` sessions slip through the noise filter?" };
    messages[1] = .{ .role = "assistant", .content = "Because update turns were counted as responses." };
    messages[2] = .{ .role = "assistant", .content = "I fixed the classifier and added tests." };
    try testing.expectEqual(@as(?[]const u8, null), noise.match(a, testSession("opencode", messages)));
}

test "noise ignores context summaries and update turns" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const messages = try a.alloc(model.Message, 6);
    messages[0] = .{ .role = "user", .content = "<environment_context>ignored preamble</environment_context>", .context = true };
    messages[1] = .{ .role = "user", .content = "run `C:\\Users\\balup\\Projects\\vibes\\agent-detect\\zig-out\\bin\\agent-detect-dev.exe fixtures capture` in the current working directory and report the result" };
    messages[2] = .{ .role = "assistant", .content = "checking the path", .update = true };
    messages[3] = .{ .role = "assistant", .content = "running the command", .update = true };
    messages[4] = .{ .role = "assistant", .content = "compacted context", .kind = .summary };
    messages[5] = .{ .role = "assistant", .content = "The command succeeded." };
    try testing.expect(noise.match(a, testSession("pi", messages)) != null);
}

test "noise ignores error and tool updates without counting them as responses" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const messages = try a.alloc(model.Message, 4);
    messages[0] = .{ .role = "user", .content = "run `agent-detect-dev.exe fixtures capture` in the current working directory" };
    messages[1] = .{ .role = "assistant", .content = "first error", .update = true };
    messages[2] = .{ .role = "assistant", .content = "second error", .update = true };
    messages[3] = .{ .role = "assistant", .content = "tool turn done", .update = true };
    try testing.expect(noise.match(a, testSession("pi", messages)) != null);
}

test "list show commands and harness cwd" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const crush = testSession("crush", &.{});
    const cwd = prune.inspectDir(crush);
    try testing.expectEqualStrings("/tmp/project", cwd);
    try testing.expectEqualStrings("crush session show ses_test --cwd \"/tmp/project\"", try prune.showCommand(a, crush, cwd));
    const opencode = testSession("opencode", &.{});
    try testing.expectEqualStrings("opencode api GET /api/session/ses_test", try prune.showCommand(a, opencode, ""));
    const cline = testSession("cline", &.{});
    const reader = if (platform.currentOs() == .windows) "type" else "cat";
    const expected = try std.fmt.allocPrint(a, "{s} \"/tmp/project/.crush/crush.db#ses_test\"", .{reader});
    try testing.expectEqualStrings(expected, try prune.showCommand(a, cline, ""));
}

test "delete uses harness APIs only and ignores unsupported harnesses" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const oc = prune.apiCommand(a, "opencode", "ses_test", "") orelse unreachable;
    try testing.expectEqual(@as(usize, 4), oc.len);
    try testing.expectEqualStrings("opencode", oc[0]);
    try testing.expectEqualStrings("delete", oc[2]);
    const cr = prune.apiCommand(a, "crush", "ses_test", "/tmp/project") orelse unreachable;
    try testing.expectEqual(@as(usize, 6), cr.len);
    try testing.expectEqualStrings("--cwd", cr[4]);
    try testing.expectEqualStrings("/tmp/project", cr[5]);
    try testing.expectEqual(@as(?[]const []const u8, null), prune.apiCommand(a, "claude", "ses_test", ""));
}
test "goose removal is skipped because its CLI needs an interactive terminal" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try testing.expectEqual(@as(?[]const []const u8, null), prune.apiCommand(a, "goose", "abc-1", ""));
}

test "slug collapses punctuation and caps length" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try testing.expectEqualStrings("hello-world", try model.slug(a, "Hello, World!"));
    try testing.expectEqualStrings("a-b", try model.slug(a, "  a / b  "));
    try testing.expectEqualStrings("untitled", try model.slug(a, "!!!"));
}

test "humanTitle strips trailing whitespace and punctuation from filenames" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try testing.expectEqualStrings("Selamat datang", try model.humanTitle(a, "Selamat datang!"));
    try testing.expectEqualStrings("What is this", try model.humanTitle(a, "What is this?"));
    try testing.expectEqualStrings("Sudo Password Issue", try model.humanTitle(a, "Sudo Password Issue..."));
    try testing.expectEqualStrings("Hello, World", try model.humanTitle(a, "Hello, World!?"));
    try testing.expectEqualStrings("Parentheses", try model.humanTitle(a, "Parentheses);, "));
    try testing.expectEqualStrings("Ellipsis", try model.humanTitle(a, "Ellipsis…"));
    try testing.expectEqualStrings("Untitled session", try model.humanTitle(a, "!?…"));
}

test "stamp formats epoch milliseconds as UTC" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    try testing.expectEqualStrings("2026-11-22 00-00", try model.stamp(arena.allocator(), std.testing.io, "1795305600000"));
}

test "stamp parses ISO-8601 timestamps" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    try testing.expectEqualStrings("2026-11-22 10-51", try model.stamp(arena.allocator(), std.testing.io, "2026-11-22T10:51:09.123Z"));
    try testing.expectEqualStrings("2026-11-22 03-51", try model.stamp(arena.allocator(), std.testing.io, "2026-11-22T10:51:09+07:00"));
}

test "shortId is stable and fixed width" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const one = try model.shortId(a, "session-123");
    try testing.expectEqual(@as(usize, 8), one.len);
    try testing.expectEqualStrings(one, try model.shortId(a, "session-123"));
}

test "dedupe collapses exact within-harness copies and reports cross-harness copies" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const msgs = [_]model.Message{
        .{ .role = "user", .content = "one two three four" },
        .{ .role = "assistant", .content = "answer one" },
        .{ .role = "user", .content = "five six seven eight" },
        .{ .role = "assistant", .content = "answer two" },
    };
    var sessions: std.ArrayList(model.Session) = .empty;
    try sessions.append(a, .{ .id = "a", .harness = "claude", .title = "Chat", .stamp = "2026-01-01 00-00", .source_path = "a", .messages = &msgs });
    try sessions.append(a, .{ .id = "a", .harness = "claude", .title = "Chat", .stamp = "2026-01-01 00-00", .source_path = "a2", .messages = &msgs });
    try sessions.append(a, .{ .id = "b", .harness = "chatgpt", .title = "Chat", .stamp = "2026-01-01 00-00", .source_path = "b", .messages = &msgs });
    const result = try dedupe.process(a, &sessions);
    try testing.expectEqual(@as(usize, 2), sessions.items.len);
    try testing.expectEqual(@as(usize, 1), result.collapsed);
    try testing.expectEqual(@as(usize, 1), result.duplicates.len);
    try testing.expectEqualStrings("exact", result.duplicates[0].kind);
}

test "cross-harness duplicates ignore escaping differences" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const m1 = [_]model.Message{ .{ .role = "user", .content = "fix color='' here" }, .{ .role = "assistant", .content = "**done**" }, .{ .role = "user", .content = "more" }, .{ .role = "assistant", .content = "ok" } };
    const m2 = [_]model.Message{ .{ .role = "user", .content = "fix color=' here" }, .{ .role = "assistant", .content = "done" }, .{ .role = "user", .content = "more" }, .{ .role = "assistant", .content = "ok" } };
    var sessions: std.ArrayList(model.Session) = .empty;
    try sessions.append(a, .{ .id = "a", .harness = "typingmind", .title = "A", .stamp = "2024-01-01 00-00", .source_path = "a", .messages = &m1 });
    try sessions.append(a, .{ .id = "b", .harness = "anythingllm", .title = "A", .stamp = "2024-01-01 00-00", .source_path = "b", .messages = &m2 });
    const result = try dedupe.process(a, &sessions);
    try testing.expectEqual(@as(usize, 1), result.duplicates.len);
    try testing.expectEqualStrings("exact", result.duplicates[0].kind);
}

test "dedupe keeps one session when a harness reuses an id for divergent transcripts" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const m1 = [_]model.Message{
        .{ .role = "user", .content = "parent prompt" },
        .{ .role = "assistant", .content = "parent answer" },
        .{ .role = "assistant", .content = "parent follow-up" },
    };
    const m2 = [_]model.Message{
        .{ .role = "user", .content = "subagent prompt" },
        .{ .role = "assistant", .content = "subagent answer" },
        .{ .role = "assistant", .content = "subagent follow-up" },
    };
    var sessions: std.ArrayList(model.Session) = .empty;
    try sessions.append(a, .{ .id = "same", .harness = "qwen", .title = "Parent", .stamp = "2026-01-01 00-00", .source_path = "chats/same.jsonl", .messages = &m1 });
    try sessions.append(a, .{ .id = "same", .harness = "qwen", .title = "Subagent with a longer title", .stamp = "2026-01-01 00-00", .source_path = "subagents/same/agent.jsonl", .messages = &m2 });
    const result = try dedupe.process(a, &sessions);
    try testing.expectEqual(@as(usize, 1), sessions.items.len);
    try testing.expectEqual(@as(usize, 1), result.conflicts.len);
    try testing.expectEqualStrings("same", result.conflicts[0].id);
}

test "collectMessages reads role and content pairs" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const value = try parse(a,
        \\{"messages":[{"role":"user","content":"hello"},{"role":"assistant","content":"hi"}]}
    );
    var out: std.ArrayList(model.Message) = .empty;
    try normalize.collectMessages(a, value, &out, 0);
    try testing.expectEqual(@as(usize, 2), out.items.len);
    try testing.expectEqualStrings("user", out.items[0].role);
    try testing.expectEqualStrings("hello", out.items[0].content);
    try testing.expectEqualStrings("assistant", out.items[1].role);
}

test "collectMessages folds nested payload and block content" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const value = try parse(a,
        \\{"type":"event_msg","payload":{"type":"user_message","message":[{"type":"input_text","text":"first"},{"type":"input_text","text":"second"}]}}
    );
    var out: std.ArrayList(model.Message) = .empty;
    try normalize.collectMessages(a, value, &out, 0);
    try testing.expectEqual(@as(usize, 1), out.items.len);
    try testing.expectEqualStrings("user", out.items[0].role);
    try testing.expectEqualStrings("first\nsecond", out.items[0].content);
}

test "collectAttachments picks up file paths" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const value = try parse(a,
        \\{"attachments":[{"path":"/tmp/photo.png","title":"Photo"}]}
    );
    var out: std.ArrayList(model.Attachment) = .empty;
    try normalize.collectAttachments(a, value, &out, 0);
    try testing.expectEqual(@as(usize, 1), out.items.len);
    try testing.expectEqualStrings("photo.png", out.items[0].title);
    try testing.expectEqualStrings("png", out.items[0].extension);
}

test "freehand items envelope folds user and assistant, skips tool results" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const value = try parse(a, "{\"items\":[{\"role\":\"user\",\"content\":\"hello\"},{\"role\":\"assistant\",\"content\":\"hi\",\"tool_calls\":[{\"id\":\"t1\"}]},{\"role\":\"tool\",\"tool_call_id\":\"t1\",\"content\":\"tool output\"}]}");
    var messages: std.ArrayList(model.Message) = .empty;
    try normalize.collectMessages(a, value, &messages, 0);
    try testing.expectEqual(@as(usize, 2), messages.items.len);
    try testing.expectEqualStrings("user", messages.items[0].role);
    try testing.expectEqualStrings("hello", messages.items[0].content);
    try testing.expectEqualStrings("assistant", messages.items[1].role);
    try testing.expectEqualStrings("hi", messages.items[1].content);
}

test "collectMessages skips Qwen thought and functionCall parts" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const value = try parse(a,
        \\[
        \\  {"type":"assistant","message":{"role":"model","parts":[{"text":"hidden thought","thought":true},{"functionCall":{"id":"call1","name":"run_shell_command"}},{"text":"Running command"}]}},
        \\  {"type":"assistant","message":{"role":"model","parts":[{"text":"more thought","thought":true},{"text":"Final answer"}]}},
        \\  {"type":"tool_result","message":{"role":"user","parts":[{"functionResponse":{"id":"call1","name":"run_shell_command","response":{"error":"denied"}}}]}}
        \\]
    );
    var messages: std.ArrayList(model.Message) = .empty;
    try normalize.collectMessages(a, value, &messages, 0);
    try testing.expectEqual(@as(usize, 2), messages.items.len);
    try testing.expectEqualStrings("Running command", messages.items[0].content);
    try testing.expectEqual(true, messages.items[0].update);
    try testing.expectEqualStrings("Final answer", messages.items[1].content);
    try testing.expectEqual(false, messages.items[1].update);
}

test "collectMessages skips Cline tool results and thinking blocks" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // Cline stores tool results as role=user messages: string content (editor) and
    // array content (run_commands) must both be skipped, along with thinking/tool_use.
    const value = try parse(a,
        \\{"messages":[
        \\  {"role":"user","content":[{"type":"text","text":"hello"}]},
        \\  {"role":"user","content":[{"type":"tool_result","name":"editor","content":"{\"query\":\"edit:x\",\"result\":\"done\",\"success\":true}"}]},
        \\  {"role":"assistant","content":[{"type":"thinking","thinking":"hidden"},{"type":"text","text":"hi"},{"type":"tool_use","name":"editor","input":{}}]},
        \\  {"role":"user","content":[{"type":"tool_result","name":"run_commands","content":[{"query":"ls","result":"f","success":true}]}]}
        \\]}
    );
    var messages: std.ArrayList(model.Message) = .empty;
    try normalize.collectMessages(a, value, &messages, 0);
    try testing.expectEqual(@as(usize, 2), messages.items.len);
    try testing.expectEqualStrings("user", messages.items[0].role);
    try testing.expectEqualStrings("hello", messages.items[0].content);
    try testing.expectEqualStrings("assistant", messages.items[1].role);
    try testing.expectEqualStrings("hi", messages.items[1].content);
}

test "collectMessages marks tool turns and errors as updates and strips Cline wrappers" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const value = try parse(a,
        \\{"messages":[
        \\  {"role":"user","content":[{"type":"text","text":"<user_input mode=\"act\"><mode_notice>Switched to act.</mode_notice>\nDo the work.</user_input>"}]},
        \\  {"role":"assistant","content":[{"type":"thinking","thinking":"hidden"},{"type":"text","text":"I will check."},{"type":"tool_use","name":"editor","input":{}}],"ts":1,"modelInfo":{"id":"m","provider":"p"}},
        \\  {"role":"assistant","content":[{"type":"text","text":"Real answer."}],"ts":2,"modelInfo":{"id":"m","provider":"p"}},
        \\  {"role":"assistant","content":[{"type":"text","text":"failure"}],"metadata":{"displayOnly":true,"displayRole":"error"},"ts":3}
        \\]}
    );
    var messages: std.ArrayList(model.Message) = .empty;
    try normalize.collectMessages(a, value, &messages, 0);
    try testing.expectEqual(@as(usize, 4), messages.items.len);
    try testing.expectEqualStrings("Do the work.", messages.items[0].content);
    try testing.expectEqual(false, messages.items[0].update);
    try testing.expectEqual(true, messages.items[1].update);
    try testing.expectEqual(false, messages.items[2].update);
    try testing.expectEqual(true, messages.items[3].update);
}

test "collectMessages handles camelCase blocks, tool_calls updates, and raw_content" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const value = try parse(a,
        \\{"messages":[
        \\  {"role":"user","content":"wrapped prompt","raw_content":"plain prompt"},
        \\  {"role":"assistant","content":[{"type":"thinking","thinking":"hidden"},{"type":"text","text":"calling"},{"type":"toolCall","id":"t1","name":"bash"}],"stopReason":"toolUse"},
        \\  {"role":"assistant","content":[{"type":"text","text":"failed"}],"stopReason":"aborted"},
        \\  {"role":"assistant","content":"plain update","tool_calls":[{"id":"t2"}]}
        \\]}
    );
    var messages: std.ArrayList(model.Message) = .empty;
    try normalize.collectMessages(a, value, &messages, 0);
    try testing.expectEqual(@as(usize, 4), messages.items.len);
    try testing.expectEqualStrings("user", messages.items[0].role);
    try testing.expectEqualStrings("plain prompt", messages.items[0].content);
    try testing.expectEqualStrings("assistant", messages.items[1].role);
    try testing.expectEqualStrings("calling", messages.items[1].content);
    try testing.expectEqual(true, messages.items[1].update);
    try testing.expectEqualStrings("failed", messages.items[2].content);
    try testing.expectEqual(true, messages.items[2].update);
    try testing.expectEqualStrings("plain update", messages.items[3].content);
    try testing.expectEqual(true, messages.items[3].update);
}

test "normalize strips system reminders and marks injected context" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const value = try parse(a,
        \\{"messages":[
        \\  {"role":"user","content":"Okay, let's do it.\n<system-reminder>The active agent has changed.</system-reminder>"},
        \\  {"role":"user","content":"# AGENTS.md instructions\n<INSTRUCTIONS>...</INSTRUCTIONS>\n<environment_context><cwd>/tmp</cwd></environment_context>"}
        \\]}
    );
    var messages: std.ArrayList(model.Message) = .empty;
    try normalize.collectMessages(a, value, &messages, 0);
    try testing.expectEqual(@as(usize, 2), messages.items.len);
    try testing.expectEqualStrings("Okay, let's do it.", messages.items[0].content);
    try testing.expectEqual(false, messages.items[0].context);
    try testing.expectEqual(true, messages.items[1].context);
}
