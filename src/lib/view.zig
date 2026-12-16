// Unless explicitly acquired and licensed from Licensor under another
// license, the contents of this file are subject to the Reciprocal Public
// License ("RPL") Version 1.5, or subsequent versions as allowed by the RPL,
// and You may not copy or use it in either source code or executable
// form, except in compliance with the terms and conditions of the RPL.
//
// All software distributed under the RPL is provided strictly on an "AS IS" basis, WITHOUT WARRANTY OF ANY KIND. See LICENSE.md (RPL-1.5).

const std = @import("std");
const model = @import("model.zig");
const readers = @import("readers.zig");
const render = @import("render.zig");
const identity = @import("identity.zig");
const redact = @import("redact.zig");
const title_mod = @import("title.zig");
const help = @import("help.zig");

pub const Outcome = struct {
    exit: u8 = 0,
    stdout: []const u8 = "",
    stderr: []const u8 = "",
};

fn fail(a: std.mem.Allocator, comptime fmt: []const u8, args: anytype) !Outcome {
    return .{ .exit = 1, .stderr = try std.fmt.allocPrint(a, fmt, args) };
}

fn usageFail(a: std.mem.Allocator, comptime fmt: []const u8, args: anytype) !Outcome {
    return .{ .exit = 2, .stdout = try help.withError(a, try std.fmt.allocPrint(a, fmt, args)) };
}

fn autoclawSession(raw: []const u8) []const u8 {
    var rest = std.mem.trim(u8, raw, " \t\r\n");
    if (std.mem.startsWith(u8, rest, "agent:")) rest = rest["agent:".len..];
    if (std.mem.indexOfScalar(u8, rest, ':')) |index| return rest[index + 1 ..];
    return "";
}

pub fn collect(a: std.mem.Allocator, io: std.Io, env: *const std.process.Environ.Map, harness: []const u8, select: ?readers.Select) !std.ArrayList(model.Session) {
    var sessions: std.ArrayList(model.Session) = .empty;
    var stats = readers.Stats{};
    try readers.collectFileSessions(a, io, env, &sessions, &stats, harness, select, null);
    readers.collectSqlSessions(a, io, env, &sessions, &stats, harness, select, null) catch |err| switch (err) {
        error.SqliteUnavailable => return error.SqliteUnavailable,
        else => return err,
    };
    return sessions;
}

fn newestIndex(sessions: []const model.Session) usize {
    var newest: usize = 0;
    for (sessions, 0..) |session, index| {
        if (std.mem.order(u8, session.stamp, sessions[newest].stamp) == .gt) newest = index;
    }
    return newest;
}

const Split = struct { left: []const u8 = "", right: []const u8 = "" };

fn splitFirst(raw: []const u8) Split {
    if (std.mem.indexOfScalar(u8, raw, '/')) |index| {
        return .{ .left = raw[0..index], .right = raw[index + 1 ..] };
    }
    return .{ .right = raw };
}

pub const SessionRef = struct {
    harness: []const u8 = "",
    id: []const u8 = "",
};

pub fn parseSessionRef(raw: []const u8) !SessionRef {
    const split = splitFirst(raw);
    if (split.left.len == 0) {
        if (split.right.len == 0) return error.InvalidSelector;
        return .{ .id = split.right };
    }
    if (split.right.len == 0) return error.InvalidSelector;
    return .{ .harness = split.left, .id = split.right };
}

pub const MessageRef = struct {
    harness: []const u8 = "",
    session: []const u8 = "",
    message: []const u8 = "",
};

pub fn parseMessageRef(raw: []const u8) !MessageRef {
    const first = splitFirst(raw);
    if (first.left.len == 0) {
        if (first.right.len == 0) return error.InvalidSelector;
        return .{ .message = first.right };
    }
    const second = splitFirst(first.right);
    if (second.left.len == 0) {
        if (second.right.len == 0) return error.InvalidSelector;
        return .{ .session = first.left, .message = second.right };
    }
    if (second.right.len == 0) return error.InvalidSelector;
    if (std.mem.indexOfScalar(u8, second.right, '/') != null) return error.InvalidSelector;
    return .{ .harness = first.left, .session = second.left, .message = second.right };
}

pub const Only = enum { all, prompts, responses, updates, contexts };

pub const Choice = struct { session: usize, message: usize };

pub fn parseOnly(raw: []const u8) ?Only {
    if (std.ascii.eqlIgnoreCase(raw, "prompt") or std.ascii.eqlIgnoreCase(raw, "prompts")) return .prompts;
    if (std.ascii.eqlIgnoreCase(raw, "response") or std.ascii.eqlIgnoreCase(raw, "responses")) return .responses;
    if (std.ascii.eqlIgnoreCase(raw, "update") or std.ascii.eqlIgnoreCase(raw, "updates")) return .updates;
    if (std.ascii.eqlIgnoreCase(raw, "context") or std.ascii.eqlIgnoreCase(raw, "contexts")) return .contexts;
    return null;
}

pub fn messageAllowed(show_prompts: bool, show_responses: bool, show_updates: bool, show_contexts: bool, message: model.Message) bool {
    if (message.context) return show_contexts;
    if (message.update) return show_updates;
    if (std.mem.eql(u8, message.role, "user")) return show_prompts;
    if (std.mem.eql(u8, message.role, "assistant")) return show_responses;
    return false;
}

fn appendJsonString(a: std.mem.Allocator, out: *std.ArrayList(u8), value: []const u8) !void {
    const encoded = try std.json.Stringify.valueAlloc(a, value, .{});
    try out.appendSlice(a, encoded);
}

fn appendJsonNullableString(a: std.mem.Allocator, out: *std.ArrayList(u8), value: ?[]const u8) !void {
    if (value) |text| {
        try appendJsonString(a, out, text);
    } else {
        try out.appendSlice(a, "null");
    }
}

pub const Loaded = struct {
    sessions: std.ArrayList(model.Session) = .empty,
    default_index: ?usize = null,

    pub fn find(self: *Loaded, harness: []const u8, id: []const u8) ?usize {
        for (self.sessions.items, 0..) |session, index| {
            if (!std.mem.eql(u8, session.id, id)) continue;
            if (harness.len > 0 and !std.mem.eql(u8, session.harness, harness)) continue;
            return index;
        }
        return null;
    }

    pub fn ensure(self: *Loaded, a: std.mem.Allocator, io: std.Io, env: *const std.process.Environ.Map, harness: []const u8, id: []const u8) !usize {
        if (self.find(harness, id)) |index| return index;
        const found = try collect(a, io, env, harness, .{ .id = id });
        if (found.items.len == 0) return error.SessionNotFound;
        if (found.items.len > 1) return error.SessionAmbiguous;
        const index = self.sessions.items.len;
        try self.sessions.append(a, found.items[0]);
        return index;
    }

    pub fn searchMessage(self: *Loaded, a: std.mem.Allocator, io: std.Io, env: *const std.process.Environ.Map, harness: []const u8, message: []const u8) !?Choice {
        const all = try collect(a, io, env, harness, null);
        var found_session: ?usize = null;
        var found_message: ?usize = null;
        for (all.items) |session| {
            for (session.messages, 0..) |candidate, index| {
                if (!std.mem.eql(u8, candidate.id, message)) continue;
                if (found_session != null) return error.MessageAmbiguous;
                const existing = self.find(session.harness, session.id);
                const session_index = if (existing) |value| value else blk: {
                    const value = self.sessions.items.len;
                    try self.sessions.append(a, session);
                    break :blk value;
                };
                found_session = session_index;
                found_message = index;
            }
        }
        if (found_session) |session_index| return .{ .session = session_index, .message = found_message.? };
        return null;
    }
};

pub fn detectCurrent(a: std.mem.Allocator, io: std.Io, home: []const u8, env: *const std.process.Environ.Map, resolver: *identity.Resolver) !model.Session {
    _ = home;
    if (env.get("HERMES_SESSION_ID")) |id| {
        if (id.len > 0) {
            const found = try collect(a, io, env, "hermes", .{ .id = id });
            if (found.items.len == 0) return error.SessionNotFound;
            return found.items[0];
        }
    }
    if (env.get("HERMES_SESSION_CHAT_ID")) |id| {
        if (id.len > 0) {
            const found = try collect(a, io, env, "hermes", .{ .id = id });
            if (found.items.len == 0) return error.SessionNotFound;
            return found.items[0];
        }
    }
    if (env.get("OPENCODE_SESSION_ID")) |id| {
        if (id.len > 0) {
            const found = try collect(a, io, env, "opencode", .{ .id = id });
            if (found.items.len == 0) return error.SessionNotFound;
            return found.items[0];
        }
    }
    if (env.get("OPENCLAW_AGENT_SESSION_KEY")) |key| {
        const id = autoclawSession(key);
        if (id.len > 0) {
            const found = try collect(a, io, env, "autoclaw", .{ .id = id });
            if (found.items.len == 0) return error.SessionNotFound;
            return found.items[0];
        }
    }
    const harness = (resolver.detectHarness() catch |err| switch (err) {
        error.AgentDetectUnavailable => return error.AgentDetectUnavailable,
        else => return err,
    }) orelse return error.HarnessUnavailable;
    const cwd = try std.process.currentPathAlloc(io, a);
    const found = try collect(a, io, env, harness, .{ .cwd = cwd });
    if (found.items.len == 0) return error.SessionNotFound;
    const best = newestIndex(found.items);
    var ties: usize = 0;
    for (found.items) |session| {
        if (std.mem.eql(u8, session.stamp, found.items[best].stamp)) ties += 1;
    }
    if (ties > 1) return error.SessionAmbiguous;
    return found.items[best];
}

fn appendWarning(stderr: *std.ArrayList(u8), a: std.mem.Allocator, missing: usize) !void {
    if (missing == 0) return;
    try stderr.appendSlice(a, try std.fmt.allocPrint(a, "warning: {d} message(s) have no timestamp; time omitted\n", .{missing}));
}

pub fn run(a: std.mem.Allocator, io: std.Io, home: []const u8, env: *const std.process.Environ.Map, args: []const []const u8, titles: bool, include_prompts: bool, include_responses: bool, include_updates: bool, include_contexts: bool) !Outcome {
    var session_args: std.ArrayList([]const u8) = .empty;
    var message_args: std.ArrayList([]const u8) = .empty;
    var as_json = false;
    var want_redact = false;
    var inherit = true;

    for (args) |arg| {
        if (std.mem.startsWith(u8, arg, "--session=")) {
            try session_args.append(a, arg["--session=".len..]);
        } else if (std.mem.startsWith(u8, arg, "--message=")) {
            try message_args.append(a, arg["--message=".len..]);

        } else if (std.mem.eql(u8, arg, "--json")) {
            as_json = true;
        } else if (std.mem.eql(u8, arg, "--redact")) {
            want_redact = true;
        } else if (std.mem.eql(u8, arg, "--inherit")) {
            inherit = true;
        } else if (std.mem.eql(u8, arg, "--no-inherit")) {
            inherit = false;
        } else {
            return usageFail(a, "unrecognised argument: {s}", .{arg});
        }
    }

    var resolver = identity.Resolver.init(a, io, home, env);
    var loaded = Loaded{};
    var stderr: std.ArrayList(u8) = .empty;

    for (session_args.items) |raw| {
        const ref = parseSessionRef(raw) catch return usageFail(a, "invalid --session selector: {s}", .{raw});
        const index = loaded.ensure(a, io, env, ref.harness, ref.id) catch |err| switch (err) {
            error.SessionNotFound => return fail(a, "session not found: {s}\n", .{raw}),
            error.SessionAmbiguous => return fail(a, "session id is ambiguous; pass --session=<harness>/<id>: {s}\n", .{raw}),
            error.SqliteUnavailable => return fail(a, "sqlite3 is not installed — harness session stores were not read\n", .{}),
            else => return err,
        };
        if (loaded.default_index == null) loaded.default_index = index;
    }

    if (inherit and loaded.default_index == null) {
        const current = detectCurrent(a, io, home, env, &resolver) catch |err| switch (err) {
            error.SessionNotFound => return fail(a, "unable to detect the current session; pass --session=<id>\n", .{}),
            error.SessionAmbiguous => return fail(a, "several sessions share the newest timestamp; pass --session=<id>\n", .{}),
            error.AgentDetectUnavailable => return fail(a, "agent-detect is required to detect the current session; install it or pass --session\n", .{}),
            error.HarnessUnavailable => return fail(a, "unable to detect the current harness; pass --session=<id>\n", .{}),
            error.SqliteUnavailable => return fail(a, "sqlite3 is not installed — harness session stores were not read\n", .{}),
            else => return err,
        };
        const index = loaded.sessions.items.len;
        try loaded.sessions.append(a, current);
        loaded.default_index = index;
    }

    var choices: std.ArrayList(Choice) = .empty;
    if (message_args.items.len > 0) {
        for (message_args.items) |raw| {
            const ref = parseMessageRef(raw) catch return usageFail(a, "invalid --message selector: {s}", .{raw});
            if (ref.session.len > 0) {
                const session_index = loaded.ensure(a, io, env, ref.harness, ref.session) catch |err| switch (err) {
                    error.SessionNotFound => return fail(a, "session not found: {s}\n", .{ref.session}),
                    error.SessionAmbiguous => return fail(a, "session id is ambiguous; pass --message=<harness>/<session>/<message>: {s}\n", .{raw}),
                    else => return err,
                };
                const session = loaded.sessions.items[session_index];
                var found: ?usize = null;
                for (session.messages, 0..) |message, message_index| {
                    if (!std.mem.eql(u8, message.id, ref.message)) continue;
                    if (found != null) return fail(a, "message id is ambiguous within {s}: {s}\n", .{ session.id, ref.message });
                    found = message_index;
                }
                if (found == null) return fail(a, "message not found: {s}\n", .{raw});
                try choices.append(a, .{ .session = session_index, .message = found.? });
            } else {
                var found: ?Choice = null;
                if (loaded.default_index) |default_index| {
                    const session = loaded.sessions.items[default_index];
                    for (session.messages, 0..) |message, message_index| {
                        if (std.mem.eql(u8, message.id, ref.message)) {
                            found = .{ .session = default_index, .message = message_index };
                            break;
                        }
                    }
                }
                if (found == null) {
                    found = loaded.searchMessage(a, io, env, ref.harness, ref.message) catch |err| switch (err) {
                        error.MessageAmbiguous => return fail(a, "message id is ambiguous; pass --message=<session>/<id>: {s}\n", .{ref.message}),
                        else => return err,
                    };
                }
                if (found == null) return fail(a, "message not found: {s}\n", .{ref.message});
                try choices.append(a, found.?);
            }
        }
    }

    if (choices.items.len == 0 and loaded.sessions.items.len == 0) {
        return fail(a, "no session selected; pass --session=<id> or use --inherit\n", .{});
    }

    var redactor = redact.Redactor.init(a, io, env);
    defer redactor.deinit();
    var title_gen = title_mod.Generator.init(a, io, env);
    defer title_gen.deinit();
    var titles_available = titles;
    if (titles_available and !title_gen.available()) {
        try stderr.appendSlice(a, "warning: Desert Ant Title is not installed; headings will be untitled\n");
        titles_available = false;
    }

    const body_filter: ?render.BodyFilter = if (want_redact) redactor.bodyFilter() else null;
    const title_filter: ?render.TitleFilter = if (titles_available) title_gen.titleFilter() else null;
    const options = render.Options{
        .include_summaries = false,
        .include_updates = include_updates,
        .include_contexts = include_contexts,
        .include_prompts = include_prompts,
        .include_responses = include_responses,
        .include_time = true,
        .strict = true,
        .agent = resolver.agentResolver(),
        .body = body_filter,
        .title = title_filter,
    };

    if (as_json) {
        var out: std.ArrayList(u8) = .empty;
        var missing: usize = 0;
        var all_choices: std.ArrayList(Choice) = .empty;
        const iter: []Choice = if (choices.items.len > 0) choices.items else blk: {
            for (loaded.sessions.items, 0..) |_, session_index| {
                try all_choices.appendSlice(a, try messageChoicesForSession(a, &loaded, session_index, include_prompts, include_responses, include_updates, include_contexts));
            }
            break :blk all_choices.items;
        };

        for (iter) |choice| {
            const session = loaded.sessions.items[choice.session];
            const message = session.messages[choice.message];
            if (message.kind == .summary) return fail(a, "summary entries are not supported by view\n", .{});
            if (!std.mem.eql(u8, message.role, "user") and !std.mem.eql(u8, message.role, "assistant")) return fail(a, "unsupported message role: {s}\n", .{message.role});
            if (!messageAllowed(include_prompts, include_responses, include_updates, include_contexts, message)) return fail(a, "selected message does not match --only\n", .{});
            if (message.update and !include_updates) continue;

            const raw_body = message.content;
            var body = raw_body;
            var did_redact = false;
            if (want_redact) {
                body = redactor.apply(raw_body) catch |err| switch (err) {
                    error.RedactUnavailable, error.RedactFailed => return .{ .exit = 1, .stderr = redactor.last_error },
                    else => return err,
                };
                did_redact = !std.mem.eql(u8, body, raw_body);
            }
            var title: ?[]const u8 = null;
            if (titles_available) title = title_gen.apply(body) catch |err| switch (err) {
                error.TitleUnavailable, error.TitleFailed => null,
                else => return err,
            };
            const time = try model.isoTime(a, message.time);
            if (time == null) missing += 1;

            try out.appendSlice(a, "{\"harness\":");
            try appendJsonString(a, &out, session.harness);
            try out.appendSlice(a, ",\"session\":");
            try appendJsonString(a, &out, session.id);
            try out.appendSlice(a, ",\"message\":");
            try appendJsonNullableString(a, &out, if (message.id.len > 0) message.id else null);
            try out.appendSlice(a, ",\"type\":");
            try appendJsonString(a, &out, if (std.mem.eql(u8, message.role, "user")) "message" else "response");
            try out.appendSlice(a, ",\"time\":");
            try appendJsonNullableString(a, &out, time);
            try out.appendSlice(a, ",\"body\":");
            try appendJsonString(a, &out, body);
            if (titles_available) {
                try out.appendSlice(a, ",\"title\":");
                try appendJsonNullableString(a, &out, title);
            }
            if (want_redact) {
                try out.appendSlice(a, ",\"redactions\":");
                try out.appendSlice(a, if (did_redact) "true" else "false");
            }
            try out.appendSlice(a, "}\n");
        }
        try appendWarning(&stderr, a, missing);
        return .{ .stdout = try out.toOwnedSlice(a), .stderr = try stderr.toOwnedSlice(a) };
    }

    // Markdown output.
    var out: std.ArrayList(u8) = .empty;
    if (choices.items.len > 0) {
        var first = true;
        var missing: usize = 0;
        for (choices.items) |choice| {
            const session = loaded.sessions.items[choice.session];
            const message = session.messages[choice.message];
            if (message.kind == .summary) continue;
            if (!messageAllowed(include_prompts, include_responses, include_updates, include_contexts, message)) return fail(a, "selected message does not match --only\n", .{});
            const rendered = try render.entryText(a, session, message, choice.message, options) orelse continue;
            if (!first) try out.appendSlice(a, "\n---\n\n");
            first = false;
            try out.appendSlice(a, rendered);
            if ((try model.isoTime(a, message.time)) == null) missing += 1;
        }
        try appendWarning(&stderr, a, missing);
    } else {
        var first_session = true;
        var missing: usize = 0;
        for (loaded.sessions.items) |session| {
            var messages: std.ArrayList(model.Message) = .empty;
            for (session.messages) |message| {
                if (message.kind == .summary) continue;
                if (!std.mem.eql(u8, message.role, "user") and !std.mem.eql(u8, message.role, "assistant")) continue;
                if (!messageAllowed(include_prompts, include_responses, include_updates, include_contexts, message)) continue;
                try messages.append(a, message);
                if ((try model.isoTime(a, message.time)) == null) missing += 1;
            }
            if (messages.items.len == 0) continue;
            var filtered = session;
            filtered.messages = try messages.toOwnedSlice(a);
            const text = try render.transcript(a, filtered, options);
            if (!first_session) try out.appendSlice(a, "\n---\n\n");
            first_session = false;
            try out.appendSlice(a, text);
        }
        try appendWarning(&stderr, a, missing);
    }

    return .{ .stdout = try out.toOwnedSlice(a), .stderr = try stderr.toOwnedSlice(a) };
}

pub fn messageChoicesForSession(a: std.mem.Allocator, loaded: *Loaded, session_index: usize, show_prompts: bool, show_responses: bool, show_updates: bool, show_contexts: bool) ![]Choice {
    const session = loaded.sessions.items[session_index];
    var choices: std.ArrayList(Choice) = .empty;
    for (session.messages, 0..) |message, index| {
        if (message.kind == .summary) continue;
        if (!std.mem.eql(u8, message.role, "user") and !std.mem.eql(u8, message.role, "assistant")) continue;
        if (!messageAllowed(show_prompts, show_responses, show_updates, show_contexts, message)) continue;
        try choices.append(a, .{ .session = session_index, .message = index });
    }
    return choices.toOwnedSlice(a);
}

test "message selectors support message, session/message, and harness/session/message" {
    const one = try parseMessageRef("msg_1");
    try std.testing.expectEqualStrings("", one.harness);
    try std.testing.expectEqualStrings("", one.session);
    try std.testing.expectEqualStrings("msg_1", one.message);

    const two = try parseMessageRef("ses_1/msg_1");
    try std.testing.expectEqualStrings("", two.harness);
    try std.testing.expectEqualStrings("ses_1", two.session);
    try std.testing.expectEqualStrings("msg_1", two.message);

    const three = try parseMessageRef("opencode/ses_1/msg_1");
    try std.testing.expectEqualStrings("opencode", three.harness);
    try std.testing.expectEqualStrings("ses_1", three.session);
    try std.testing.expectEqualStrings("msg_1", three.message);
    try std.testing.expectError(error.InvalidSelector, parseMessageRef("a/b/c/d"));
}

test "only values and message filtering" {
    try std.testing.expectEqual(Only.prompts, parseOnly("prompt").?);
    try std.testing.expectEqual(Only.prompts, parseOnly("prompts").?);
    try std.testing.expectEqual(Only.responses, parseOnly("response").?);
    try std.testing.expectEqual(Only.responses, parseOnly("responses").?);
    try std.testing.expectEqual(Only.updates, parseOnly("update").?);
    try std.testing.expectEqual(Only.updates, parseOnly("updates").?);
    try std.testing.expectEqual(Only.contexts, parseOnly("context").?);
    try std.testing.expectEqual(Only.contexts, parseOnly("contexts").?);
    try std.testing.expect(parseOnly("tool") == null);
    const prompt = model.Message{ .role = "user" };
    const response = model.Message{ .role = "assistant" };
    const update = model.Message{ .role = "assistant", .update = true };
    const context = model.Message{ .role = "user", .context = true };
    try std.testing.expect(messageAllowed(true, false, false, false, prompt));
    try std.testing.expect(!messageAllowed(true, false, false, false, response));
    try std.testing.expect(messageAllowed(false, true, false, false, response));
    try std.testing.expect(!messageAllowed(false, true, false, false, prompt));
    try std.testing.expect(messageAllowed(false, false, true, false, update));
    try std.testing.expect(!messageAllowed(false, false, true, false, response));
    try std.testing.expect(!messageAllowed(true, false, false, false, update));
    try std.testing.expect(messageAllowed(false, false, false, true, context));
    try std.testing.expect(!messageAllowed(true, false, false, false, context));
}
