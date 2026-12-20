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
const render = @import("lib/render.zig");
const cache_mod = @import("lib/cache.zig");

const Stub = struct {
    id: []const u8,
};

fn stubResolve(ctx: *anyopaque, harness: []const u8, provider: []const u8, model_name: []const u8) anyerror!?[]const u8 {
    _ = harness;
    _ = provider;
    _ = model_name;
    const stub: *Stub = @ptrCast(@alignCast(ctx));
    return stub.id;
}

fn stubNoteUnresolved(ctx: *anyopaque) void {
    _ = ctx;
}

fn stubAgent(stub: *Stub) render.AgentResolver {
    return .{ .ctx = stub, .resolve_fn = stubResolve, .note_unresolved_fn = stubNoteUnresolved };
}

fn stubFilter(ctx: *anyopaque, text: []const u8) anyerror![]const u8 {
    _ = ctx;
    _ = text;
    return "[redacted]";
}

fn stubBody() render.BodyFilter {
    return .{ .ctx = undefined, .filter_fn = stubFilter };
}

fn stubTitle(ctx: *anyopaque, harness: []const u8, session: []const u8, message: []const u8, text: []const u8) anyerror!?[]const u8 {
    _ = ctx;
    _ = harness;
    _ = session;
    _ = message;
    _ = text;
    return "A short title";
}

fn stubTitleFilter() render.TitleFilter {
    return .{ .ctx = undefined, .filter_fn = stubTitle };
}

fn testSession(messages: []const model.Message) model.Session {
    return .{
        .id = "ses_1",
        .harness = "opencode",
        .title = "Chat",
        .stamp = "2026-01-01 00-00",
        .provider = "opencode-go",
        .model = "deepseek-v4.1-flash",
        .source_path = "x",
        .messages = messages,
    };
}

test "parseModelPair reads the opencode JSON shape" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const pair = model.parseModelPair(arena.allocator(), "{\"id\":\"deepseek-v4.1-flash\",\"providerID\":\"opencode-go\",\"variant\":\"default\"}");
    try testing.expectEqualStrings("opencode-go", pair.provider);
    try testing.expectEqualStrings("deepseek-v4.1-flash", pair.model);
}

test "parseModelPair leaves a plain id alone" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const pair = model.parseModelPair(arena.allocator(), "claude-sonnet-4-5");
    try testing.expectEqualStrings("", pair.provider);
    try testing.expectEqualStrings("claude-sonnet-4-5", pair.model);
}

test "messageId reads top-level, nested and numeric ids" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const direct = try std.json.parseFromSlice(std.json.Value, a, "{\"id\":\"msg_1\"}", .{});
    try testing.expectEqualStrings("msg_1", model.messageId(a, direct.value.object));
    const nested = try std.json.parseFromSlice(std.json.Value, a, "{\"payload\":{\"id\":\"msg_2\"}}", .{});
    try testing.expectEqualStrings("msg_2", model.messageId(a, nested.value.object));
    const numeric = try std.json.parseFromSlice(std.json.Value, a, "{\"id\":42}", .{});
    try testing.expectEqualStrings("42", model.messageId(a, numeric.value.object));
    const absent = try std.json.parseFromSlice(std.json.Value, a, "{\"role\":\"user\"}", .{});
    try testing.expectEqualStrings("", model.messageId(a, absent.value.object));
}

test "transcript renders prompt and response metadata below the heading" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var stub = Stub{ .id = "opencode-opencodego-deepseekv41flash" };
    const messages = [_]model.Message{
        .{ .id = "msg_1", .role = "user", .content = "hello" },
        .{ .id = "msg_2", .role = "assistant", .content = "hi", .provider = "opencode-go", .model = "deepseek-v4.1-flash" },
        .{ .role = "user", .content = "again" },
        .{ .role = "assistant", .content = "done" },
    };
    const text = try render.transcript(a, testSession(&messages), .{ .agent = stubAgent(&stub) });
    try testing.expect(std.mem.startsWith(u8, text, "# prompt\n\n``` json\n{ \"harness\": \"opencode\", \"session\": \"ses_1\", \"message\": \"msg_1\" }\n```\n\nhello\n\n"));
    try testing.expect(std.mem.indexOf(u8, text, "---\n\n# response\n\n``` json\n{ \"agent\": \"opencode-opencodego-deepseekv41flash\", \"session\": \"ses_1\", \"message\": \"msg_2\" }\n```\n\nhi\n\n") != null);
    try testing.expect(std.mem.indexOf(u8, text, "---\n\n# prompt\n\n``` json\n{ \"harness\": \"opencode\", \"session\": \"ses_1\" }\n```\n\nagain\n\n") != null);
    try testing.expect(std.mem.indexOf(u8, text, "---\n\n# response\n\n``` json\n{ \"agent\": \"opencode-opencodego-deepseekv41flash\", \"session\": \"ses_1\" }\n```\n\ndone\n\n") != null);
    try testing.expect(std.mem.indexOf(u8, text, "# session") == null);
}

test "transcript omits an absent message id line" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var stub = Stub{ .id = "opencode-opencodego-deepseekv41flash" };
    const messages = [_]model.Message{
        .{ .role = "user", .content = "hello" },
    };
    const text = try render.transcript(a, testSession(&messages), .{ .agent = stubAgent(&stub) });
    try testing.expectEqualStrings("# prompt\n\n``` json\n{ \"harness\": \"opencode\", \"session\": \"ses_1\" }\n```\n\nhello\n\n", text);
    try testing.expect(std.mem.indexOf(u8, text, "\"message\"") == null);
}

test "transcript prompts-only omits responses" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var stub = Stub{ .id = "opencode-opencodego-deepseekv41flash" };
    const messages = [_]model.Message{
        .{ .id = "msg_1", .role = "user", .content = "hello" },
        .{ .id = "msg_2", .role = "assistant", .content = "hi", .provider = "opencode-go", .model = "deepseek-v4.1-flash" },
    };
    const text = try render.transcript(a, testSession(&messages), .{ .prompts_only = true, .agent = stubAgent(&stub) });
    try testing.expect(std.mem.indexOf(u8, text, "# response") == null);
    try testing.expect(std.mem.startsWith(u8, text, "# prompt\n\n``` json\n{ \"harness\": \"opencode\", \"session\": \"ses_1\", \"message\": \"msg_1\" }\n```\n\nhello\n\n"));
}

test "body filter redacts content without touching headings" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var stub = Stub{ .id = "opencode-opencodego-deepseekv41flash" };
    const messages = [_]model.Message{
        .{ .id = "msg_1", .role = "user", .content = "hello" },
        .{ .id = "msg_2", .role = "assistant", .content = "hi", .provider = "opencode-go", .model = "deepseek-v4.1-flash" },
    };
    const text = try render.transcript(a, testSession(&messages), .{ .agent = stubAgent(&stub), .body = stubBody() });
    try testing.expect(std.mem.indexOf(u8, text, "# prompt\n\n``` json\n{ \"harness\": \"opencode\", \"session\": \"ses_1\", \"message\": \"msg_1\" }\n```\n\n[redacted]\n\n") != null);
    try testing.expect(std.mem.indexOf(u8, text, "---\n\n# response\n\n``` json\n{ \"agent\": \"opencode-opencodego-deepseekv41flash\", \"session\": \"ses_1\", \"message\": \"msg_2\" }\n```\n\n[redacted]\n\n") != null);
}

test "summary messages use a summary heading" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var stub = Stub{ .id = "opencode-opencodego-deepseekv41flash" };
    const messages = [_]model.Message{
        .{ .id = "msg_1", .role = "user", .content = "hello" },
        .{ .id = "msg_2", .kind = .summary, .role = "assistant", .content = "compacted", .provider = "opencode-go", .model = "deepseek-v4.1-flash" },
    };
    const text = try render.transcript(a, testSession(&messages), .{ .agent = stubAgent(&stub) });
    try testing.expect(std.mem.indexOf(u8, text, "---\n\n# summary\n\n``` json\n{ \"agent\": \"opencode-opencodego-deepseekv41flash\", \"session\": \"ses_1\", \"message\": \"msg_2\" }\n```\n\ncompacted\n\n") != null);
    try testing.expect(std.mem.indexOf(u8, text, "# response") == null);
    const prompts = try render.transcript(a, testSession(&messages), .{ .prompts_only = true, .agent = stubAgent(&stub) });
    try testing.expect(std.mem.indexOf(u8, prompts, "# summary") == null);
}

test "prune cache omits matching harness, session and message tuples" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var stub = Stub{ .id = "opencode-opencodego-deepseekv41flash" };
    const messages = [_]model.Message{
        .{ .id = "msg_1", .role = "user", .content = "unrelated prompt" },
        .{ .id = "msg_2", .role = "assistant", .content = "unrelated answer", .provider = "opencode-go", .model = "deepseek-v4.1-flash" },
        .{ .id = "msg_3", .role = "user", .content = "kept prompt" },
    };
    var cache = cache_mod.Cache{};
    try cache.prunes.append(a, .{ .harness = "opencode", .session = "ses_1", .message = "msg_1", .reason = "unrelated workstream" });
    try cache.prunes.append(a, .{ .harness = "opencode", .session = "ses_1", .message = "msg_2", .reason = "private" });
    const text = try render.transcript(a, testSession(&messages), .{ .agent = stubAgent(&stub), .pruned = &cache });
    try testing.expect(std.mem.indexOf(u8, text, "unrelated prompt") == null);
    try testing.expect(std.mem.indexOf(u8, text, "unrelated answer") == null);
    try testing.expect(std.mem.startsWith(u8, text, "# prompt\n\n``` json\n{ \"harness\": \"opencode\", \"session\": \"ses_1\", \"message\": \"msg_3\" }\n```\n\nkept prompt\n\n"));
}

test "prune cache does not match a different harness or session" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var stub = Stub{ .id = "opencode-opencodego-deepseekv41flash" };
    const messages = [_]model.Message{
        .{ .id = "msg_1", .role = "user", .content = "kept" },
    };
    var cache = cache_mod.Cache{};
    try cache.prunes.append(a, .{ .harness = "kilo", .session = "ses_1", .message = "msg_1", .reason = "other harness" });
    try cache.prunes.append(a, .{ .harness = "opencode", .session = "ses_2", .message = "msg_1", .reason = "other session" });
    const text = try render.transcript(a, testSession(&messages), .{ .agent = stubAgent(&stub), .pruned = &cache });
    try testing.expect(std.mem.indexOf(u8, text, "kept") != null);
}

test "original link precedes the first prompt" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var stub = Stub{ .id = "opencode-opencodego-deepseekv41flash" };
    const messages = [_]model.Message{
        .{ .id = "msg_1", .role = "user", .content = "hello" },
    };
    var session = testSession(&messages);
    session.link_to = "https://example.test/chat";
    const text = try render.transcript(a, session, .{ .agent = stubAgent(&stub) });
    try testing.expect(std.mem.startsWith(u8, text, "> Original: https://example.test/chat\n\n# prompt\n\n``` json\n"));
}

test "transcript links message and global attachments" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var stub = Stub{ .id = "opencode-opencodego-deepseekv41flash" };
    const messages = [_]model.Message{
        .{ .id = "msg_1", .role = "user", .content = "hello" },
        .{ .id = "msg_2", .role = "assistant", .content = "hi" },
    };
    const links = [_]render.AttachmentLink{
        .{ .message_index = 0, .path = "attachments/photo.jpg", .title = "photo", .extension = "jpg" },
        .{ .message_index = 1, .path = "attachments/report.pdf", .title = "report", .extension = "pdf" },
        .{ .message_index = -1, .path = "attachments/global.png", .title = "global", .extension = "png" },
    };
    const text = try render.transcript(a, testSession(&messages), .{ .agent = stubAgent(&stub), .attachments = &links });
    try testing.expect(std.mem.indexOf(u8, text, "hello\n\n![photo](<attachments/photo.jpg>)\n\n---") != null);
    try testing.expect(std.mem.indexOf(u8, text, "hi\n\n[report](<attachments/report.pdf>)\n\n# attachments") != null);
    try testing.expect(std.mem.indexOf(u8, text, "# attachments\n\n![global](<attachments/global.png>)\n") != null);
}

test "transcript writes unknown identities in lenient mode and fails in strict mode" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const messages = [_]model.Message{
        .{ .id = "msg_1", .role = "user", .content = "hello" },
        .{ .id = "msg_2", .role = "assistant", .content = "hi" },
    };
    const text = try render.transcript(a, testSession(&messages), .{});
    try testing.expect(std.mem.startsWith(u8, text, "# prompt\n\n``` json\n{ \"harness\": \"opencode\", \"session\": \"ses_1\", \"message\": \"msg_1\" }\n```\n\nhello\n\n"));
    try testing.expect(std.mem.indexOf(u8, text, "---\n\n# response\n\n``` json\n{ \"agent\": \"unknown\", \"session\": \"ses_1\", \"message\": \"msg_2\" }\n```\n\nhi\n\n") != null);
    try testing.expectError(error.IdentityUnresolved, render.transcript(a, testSession(&messages), .{ .strict = true }));
}

test "transcript appends generated titles to headings" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var stub = Stub{ .id = "opencode-opencodego-deepseekv41flash" };
    const messages = [_]model.Message{
        .{ .id = "msg_1", .role = "user", .content = "hello" },
        .{ .id = "msg_2", .role = "assistant", .content = "hi", .provider = "opencode-go", .model = "deepseek-v4.1-flash" },
    };
    const text = try render.transcript(a, testSession(&messages), .{ .agent = stubAgent(&stub), .title = stubTitleFilter() });
    try testing.expect(std.mem.startsWith(u8, text, "# prompt: A short title\n\n``` json\n"));
    try testing.expect(std.mem.indexOf(u8, text, "---\n\n# response: A short title\n\n``` json\n") != null);
}
test "writer skips unchanged sessions unless overwrite is yes" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const io = std.testing.io;
    const output = try std.fs.path.join(a, &.{ std.testing.TmpDir.parent_dir_path, tmp.sub_path[0..] });
    const harnesses = [_][]const u8{"opencode"};
    const messages = [_]model.Message{
        .{ .id = "msg_1", .role = "user", .content = "hello" },
        .{ .id = "msg_2", .role = "assistant", .content = "hi" },
    };
    const session = testSession(&messages);

    var first = try render.Writer.init(a, io, output, .changed, "", &harnesses, null, false);
    try first.writeSession(session);
    try testing.expectEqual(@as(usize, 1), first.written);
    try testing.expectEqual(@as(usize, 0), first.skipped);

    var second = try render.Writer.init(a, io, output, .changed, "", &harnesses, null, false);
    try second.writeSession(session);
    try testing.expectEqual(@as(usize, 0), second.written);
    try testing.expectEqual(@as(usize, 1), second.skipped);

    var third = try render.Writer.init(a, io, output, .no, "", &harnesses, null, false);
    try third.writeSession(session);
    try testing.expectEqual(@as(usize, 0), third.written);
    try testing.expectEqual(@as(usize, 1), third.skipped);

    const changed_messages = [_]model.Message{
        .{ .id = "msg_1", .role = "user", .content = "hello again" },
        .{ .id = "msg_2", .role = "assistant", .content = "hi again" },
    };
    const changed = testSession(&changed_messages);
    var fourth = try render.Writer.init(a, io, output, .changed, "", &harnesses, null, false);
    try fourth.writeSession(changed);
    try testing.expectEqual(@as(usize, 1), fourth.written);
    try testing.expectEqual(@as(usize, 0), fourth.skipped);
}

test "writer json preserves update and context flags" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const io = std.testing.io;
    const output = try std.fs.path.join(a, &.{ std.testing.TmpDir.parent_dir_path, tmp.sub_path[0..] });
    const harnesses = [_][]const u8{"opencode"};
    const messages = [_]model.Message{
        .{ .role = "user", .content = "injected context", .context = true },
        .{ .id = "msg_1", .role = "user", .content = "hello" },
        .{ .id = "msg_2", .role = "assistant", .content = "checking", .update = true },
        .{ .id = "msg_3", .role = "assistant", .content = "done" },
    };
    const session = testSession(&messages);
    var writer = try render.Writer.init(a, io, output, .changed, "", &harnesses, null, false);
    try writer.writeSession(session);
    const stem = try render.sessionStem(a, session);
    const json_path = try std.fs.path.join(a, &.{ output, "opencode", "json", try std.fmt.allocPrint(a, "{s}.json", .{stem}) });
    const bytes = try std.Io.Dir.cwd().readFileAlloc(io, json_path, a, @fromBackingInt(@intCast(@as(u64, 1 << 20))));
    try testing.expect(std.mem.indexOf(u8, bytes, "\"update\": true") != null);
    try testing.expect(std.mem.indexOf(u8, bytes, "\"context\": true") != null);
}

test "writer overwrite keeps unrelated files" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const io = std.testing.io;
    const output = try std.fs.path.join(a, &.{ std.testing.TmpDir.parent_dir_path, tmp.sub_path[0..] });

    for ([_][]const u8{
        "opencode/stale.md",
        "chatgpt/keep.md",
        "duplicates/opencode/stale.md",
        "duplicates/chatgpt/keep.md",
        "archives/source.json",
        "cache/response.bin",
        "duplicates 6.json",
        "conflicts 7.json",
        "state.stdout 2.log",
        "state.stdout.log",
        "state.json",
    }) |path| {
        if (std.fs.path.dirname(path)) |parent| try tmp.dir.createDirPath(io, parent);
        try tmp.dir.writeFile(io, .{ .sub_path = path, .data = "x" });
    }

    const harnesses = [_][]const u8{"opencode"};
    var writer = try render.Writer.init(a, io, output, .yes, "", &harnesses, null, false);
    _ = &writer;

    try testing.expect(try existsAt(io, output, "opencode/stale.md"));
    try testing.expect(try existsAt(io, output, "duplicates/opencode/stale.md"));
    try testing.expect(try existsAt(io, output, "chatgpt/keep.md"));
    try testing.expect(try existsAt(io, output, "duplicates/chatgpt/keep.md"));
    try testing.expect(try existsAt(io, output, "archives/source.json"));
    try testing.expect(try existsAt(io, output, "cache/response.bin"));
    try testing.expect(!try existsAt(io, output, "duplicates 6.json"));
    try testing.expect(!try existsAt(io, output, "conflicts 7.json"));
    try testing.expect(!try existsAt(io, output, "state.stdout 2.log"));
    try testing.expect(try existsAt(io, output, "state.stdout.log"));
    try testing.expect(try existsAt(io, output, "state.json"));
}

test "purge with a harness keeps other harnesses" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const io = std.testing.io;
    const output = try std.fs.path.join(a, &.{ std.testing.TmpDir.parent_dir_path, tmp.sub_path[0..] });

    for ([_][]const u8{
        "opencode/stale.md",
        "chatgpt/keep.md",
        "duplicates/opencode/stale.md",
        "duplicates/chatgpt/keep.md",
        "archives/source.json",
    }) |path| {
        if (std.fs.path.dirname(path)) |parent| try tmp.dir.createDirPath(io, parent);
        try tmp.dir.writeFile(io, .{ .sub_path = path, .data = "x" });
    }

    const harnesses = [_][]const u8{"opencode"};
    var writer = try render.Writer.init(a, io, output, .purge, "opencode", &harnesses, null, false);
    _ = &writer;

    try testing.expect(!try existsAt(io, output, "opencode/stale.md"));
    try testing.expect(!try existsAt(io, output, "duplicates/opencode/stale.md"));
    try testing.expect(try existsAt(io, output, "chatgpt/keep.md"));
    try testing.expect(try existsAt(io, output, "duplicates/chatgpt/keep.md"));
    try testing.expect(try existsAt(io, output, "archives/source.json"));
}

fn existsAt(io: std.Io, root: []const u8, rel: []const u8) !bool {
    const path = try std.fs.path.join(std.testing.allocator, &.{ root, rel });
    defer std.testing.allocator.free(path);
    _ = std.Io.Dir.cwd().statFile(io, path, .{}) catch return false;
    return true;
}

test "update responses are excluded unless include_updates is set" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var stub = Stub{ .id = "stub-agent" };
    const messages = [_]model.Message{
        .{ .id = "u", .role = "user", .content = "question" },
        .{ .id = "a", .role = "assistant", .content = "I will check.", .update = true },
        .{ .id = "b", .role = "assistant", .content = "Real answer." },
    };
    const session = testSession(&messages);
    const plain = try render.transcript(a, session, .{ .agent = stubAgent(&stub) });
    try testing.expect(std.mem.indexOf(u8, plain, "I will check.") == null);
    try testing.expect(std.mem.indexOf(u8, plain, "Real answer.") != null);
    const with_updates = try render.transcript(a, session, .{ .agent = stubAgent(&stub), .include_updates = true });
    try testing.expect(std.mem.indexOf(u8, with_updates, "I will check.") != null);
    try testing.expect(std.mem.indexOf(u8, with_updates, "# update") != null);
    try testing.expect(std.mem.indexOf(u8, with_updates, "# response") != null);
}
