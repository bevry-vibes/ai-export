// Unless explicitly acquired and licensed from Licensor under another
// license, the contents of this file are subject to the Reciprocal Public
// License ("RPL") Version 1.5, or subsequent versions as allowed by the RPL,
// and You may not copy or use it in either source code or executable
// form, except in compliance with the terms and conditions of the RPL.
//
// All software distributed under the RPL is provided strictly on an "AS IS" basis, WITHOUT WARRANTY OF ANY KIND. See LICENSE.md (RPL-1.5).

const std = @import("std");
const model = @import("model.zig");
const platform = @import("platform.zig");
const tool = @import("tool.zig");
const help = @import("help.zig");
const identity = @import("identity.zig");
const view = @import("view.zig");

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

fn sqlQuote(a: std.mem.Allocator, raw: []const u8) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    try out.append(a, '\'');
    for (raw) |c| {
        if (c == '\'') try out.append(a, '\'');
        try out.append(a, c);
    }
    try out.append(a, '\'');
    return out.toOwnedSlice(a);
}

fn sqliteJson(a: std.mem.Allocator, io: std.Io, env: *const std.process.Environ.Map, db: []const u8, sql: []const u8) ![]u8 {
    const exe = (try tool.find(a, io, env, null, "sqlite3")) orelse return error.SqliteUnavailable;
    const db_z = try a.dupeSentinel(u8, db, 0);
    const sql_z = try a.dupeSentinel(u8, sql, 0);
    var argv = [_][]const u8{ exe, "-json", "-batch", db_z, sql_z };
    var child = std.process.spawn(io, .{
        .argv = &argv,
        .stdout = .pipe,
        .stderr = .ignore,
    }) catch |err| switch (err) {
        error.FileNotFound => return error.SqliteUnavailable,
        else => return error.SqliteSpawnFailed,
    };
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(a);
    var buf: [8192]u8 = undefined;
    var reader = child.stdout.?.reader(io, &buf);
    while (true) {
        var chunk: [8192]u8 = undefined;
        const n = reader.interface.readSliceShort(&chunk) catch break;
        if (n == 0) break;
        try out.appendSlice(a, chunk[0..n]);
    }
    const term = child.wait(io) catch return error.SqliteSpawnFailed;
    switch (term) {
        .exited => |code| if (code != 0) return error.SqliteError,
        else => return error.SqliteError,
    }
    return out.toOwnedSlice(a);
}

fn opencodeDb(a: std.mem.Allocator, io: std.Io, env: *const std.process.Environ.Map, home: []const u8) !?[]const u8 {
    var candidates: std.ArrayList([]const u8) = .empty;
    if (try platform.dataDir(a, env, platform.currentOs())) |data| {
        try candidates.append(a, try std.fs.path.join(a, &.{ data, "opencode/opencode.db" }));
    }
    try candidates.append(a, try std.fs.path.join(a, &.{ home, ".local/share/opencode/opencode.db" }));
    for (candidates.items) |candidate| {
        if (std.Io.Dir.cwd().statFile(io, candidate, .{})) |_| return candidate else |_| {}
    }
    return null;
}

fn firstObject(a: std.mem.Allocator, text: []const u8) !?std.json.Value {
    const parsed = std.json.parseFromSlice(std.json.Value, a, text, .{}) catch return null;
    if (parsed.value != .array or parsed.value.array.items.len == 0) return null;
    const item = parsed.value.array.items[0];
    if (item != .object) return null;
    return item;
}

fn rawSession(a: std.mem.Allocator, io: std.Io, env: *const std.process.Environ.Map, db: []const u8, session: []const u8) ![]const u8 {
    const quoted = try sqlQuote(a, session);
    const queries = [_][]const u8{
        try std.fmt.allocPrint(a, "SELECT * FROM session_v2 WHERE id={s}", .{quoted}),
        try std.fmt.allocPrint(a, "SELECT * FROM session WHERE id={s}", .{quoted}),
    };
    for (queries) |sql| {
        const text = sqliteJson(a, io, env, db, sql) catch |err| switch (err) {
            error.SqliteUnavailable => return error.SqliteUnavailable,
            else => continue,
        };
        if (try firstObject(a, text)) |value| {
            return try std.json.Stringify.valueAlloc(a, value, .{});
        }
    }
    return error.SessionNotFound;
}

const RawMessage = struct {
    id: []const u8,
    role: []const u8,
    time: ?[]const u8,
    raw: []const u8,
};

fn rawMessages(a: std.mem.Allocator, io: std.Io, env: *const std.process.Environ.Map, db: []const u8, session: []const u8) ![]RawMessage {
    const quoted = try sqlQuote(a, session);
    const queries = [_][]const u8{
        try std.fmt.allocPrint(a, "SELECT id, type AS role, time_created AS time, data FROM session_message WHERE session_id={s} ORDER BY time_created, seq", .{quoted}),
        try std.fmt.allocPrint(a, "SELECT id, json_extract(data,'$.role') AS role, time_created AS time, data FROM message WHERE session_id={s} ORDER BY time_created", .{quoted}),
    };
    var messages: std.ArrayList(RawMessage) = .empty;
    for (queries) |sql| {
        const text = sqliteJson(a, io, env, db, sql) catch |err| switch (err) {
            error.SqliteUnavailable => return error.SqliteUnavailable,
            else => continue,
        };
        const parsed = std.json.parseFromSlice(std.json.Value, a, text, .{}) catch continue;
        if (parsed.value != .array) continue;
        for (parsed.value.array.items) |row| {
            if (row != .object) continue;
            const id = model.jstr(row.object, "id") orelse continue;
            const role = model.jstr(row.object, "role") orelse continue;
            if (!std.mem.eql(u8, role, "user") and !std.mem.eql(u8, role, "assistant")) continue;
            const data = model.jstr(row.object, "data") orelse continue;
            const parsed_data = std.json.parseFromSlice(std.json.Value, a, data, .{}) catch null;
            const raw = if (parsed_data) |inner|
                try std.json.Stringify.valueAlloc(a, inner.value, .{})
            else
                try std.json.Stringify.valueAlloc(a, .{ .string = data }, .{});
            var time = try model.isoTime(a, model.firstTime(row.object));
            if (time == null) {
                if (parsed_data) |inner| {
                    if (inner.value == .object) {
                        const fallback = model.firstTime(inner.value.object);
                        if (fallback.len > 0) time = try model.isoTime(a, fallback);
                    }
                }
            }
            try messages.append(a, .{ .id = id, .role = role, .time = time, .raw = raw });
        }
        if (messages.items.len > 0) break;
    }
    return messages.toOwnedSlice(a);
}

fn writeRecord(a: std.mem.Allocator, out: *std.ArrayList(u8), harness: []const u8, session: []const u8, message: ?[]const u8, kind: []const u8, time: ?[]const u8, raw: []const u8, only_raw: bool) !void {
    if (only_raw) {
        try out.appendSlice(a, raw);
        try out.append(a, '\n');
        return;
    }
    try out.appendSlice(a, "{\"harness\":");
    try appendJsonString(a, out, harness);
    try out.appendSlice(a, ",\"session\":");
    try appendJsonString(a, out, session);
    if (message) |id| {
        try out.appendSlice(a, ",\"message\":");
        try appendJsonString(a, out, id);
    }
    try out.appendSlice(a, ",\"type\":");
    try appendJsonString(a, out, kind);
    if (message != null) {
        try out.appendSlice(a, ",\"time\":");
        try appendJsonNullableString(a, out, time);
    }
    try out.appendSlice(a, ",\"raw\":");
    try out.appendSlice(a, raw);
    try out.appendSlice(a, "}\n");
}

pub fn run(a: std.mem.Allocator, io: std.Io, home: []const u8, env: *const std.process.Environ.Map, args: []const []const u8) !Outcome {
    var session_args: std.ArrayList([]const u8) = .empty;
    var message_args: std.ArrayList([]const u8) = .empty;
    var only: view.Only = .all;
    var only_seen = false;
    var only_raw = false;
    var inherit = true;
    for (args) |arg| {
        if (std.mem.startsWith(u8, arg, "--session=")) {
            try session_args.append(a, arg["--session=".len..]);
        } else if (std.mem.startsWith(u8, arg, "--message=")) {
            try message_args.append(a, arg["--message=".len..]);
        } else if (std.mem.startsWith(u8, arg, "--only=")) {
            if (only_seen) return usageFail(a, "only one of --only and --only-prompts may be used", .{});
            only = view.parseOnly(arg["--only=".len..]) orelse return usageFail(a, "invalid --only value: {s}", .{arg["--only=".len..]});
            only_seen = true;
        } else if (std.mem.eql(u8, arg, "--only-prompts")) {
            if (only_seen) return usageFail(a, "only one of --only and --only-prompts may be used", .{});
            only = .prompts;
            only_seen = true;
        } else if (std.mem.eql(u8, arg, "--only-raw")) {
            only_raw = true;
        } else if (std.mem.eql(u8, arg, "--dry-run") or std.mem.eql(u8, arg, "--dry") or std.mem.eql(u8, arg, "--no-dry")) {
            // Read-only action: the global dry option has no effect.
        } else if (std.mem.eql(u8, arg, "--inherit")) {
            inherit = true;
        } else if (std.mem.eql(u8, arg, "--no-inherit")) {
            inherit = false;
        } else {
            return usageFail(a, "unrecognised argument: {s}", .{arg});
        }
    }

    var resolver = identity.Resolver.init(a, io, home, env);
    var loaded = view.Loaded{};
    for (session_args.items) |raw| {
        const ref = view.parseSessionRef(raw) catch return usageFail(a, "invalid --session selector: {s}", .{raw});
        const index = loaded.ensure(a, io, env, ref.harness, ref.id) catch |err| switch (err) {
            error.SessionNotFound => return fail(a, "session not found: {s}\n", .{raw}),
            error.SessionAmbiguous => return fail(a, "session id is ambiguous; pass --session=<harness>/<id>: {s}\n", .{raw}),
            error.SqliteUnavailable => return fail(a, "sqlite3 is not installed — harness session stores were not read\n", .{}),
            else => return err,
        };
        if (loaded.default_index == null) loaded.default_index = index;
    }
    if (inherit and loaded.default_index == null) {
        const current = view.detectCurrent(a, io, home, env, &resolver) catch |err| switch (err) {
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

    var choices: std.ArrayList(view.Choice) = .empty;
    if (message_args.items.len > 0) {
        for (message_args.items) |raw| {
            const ref = view.parseMessageRef(raw) catch return usageFail(a, "invalid --message selector: {s}", .{raw});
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
                var found: ?view.Choice = null;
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

    const db = opencodeDb(a, io, env, home) catch null;
    var out: std.ArrayList(u8) = .empty;
    var session_records = std.StringHashMap(void).init(a);

    if (choices.items.len == 0) {
        for (loaded.sessions.items) |session| {
            writeSession(a, io, env, &out, &session_records, db, session, only, only_raw) catch |err| switch (err) {
                error.UnsupportedHarness => return fail(a, "raw inspection is not supported for {s}\n", .{session.harness}),
                error.SessionNotFound => return fail(a, "session not found in the raw store: {s}\n", .{session.id}),
                error.SqliteUnavailable => return fail(a, "sqlite3 is not installed — raw harness stores were not read\n", .{}),
                else => return err,
            };
            for (session.messages) |message| {
                if (message.kind == .summary) continue;
                if (!view.roleAllowed(only, message.role)) continue;
                writeMessage(a, io, env, &out, db, session, message, only_raw) catch |err| switch (err) {
                    error.UnsupportedHarness => return fail(a, "raw inspection is not supported for {s}\n", .{session.harness}),
                    error.MessageNotFound => return fail(a, "message not found in the raw store: {s}\n", .{message.id}),
                    error.SqliteUnavailable => return fail(a, "sqlite3 is not installed — raw harness stores were not read\n", .{}),
                    else => return err,
                };
            }
        }
    } else {
        for (choices.items) |choice| {
            const session = loaded.sessions.items[choice.session];
            const message = session.messages[choice.message];
            if (message.kind == .summary) continue;
            if (!view.roleAllowed(only, message.role)) continue;
            if (session_args.items.len > 0) {
                writeSession(a, io, env, &out, &session_records, db, session, only, only_raw) catch |err| switch (err) {
                    error.UnsupportedHarness => return fail(a, "raw inspection is not supported for {s}\n", .{session.harness}),
                    error.SessionNotFound => return fail(a, "session not found in the raw store: {s}\n", .{session.id}),
                    error.SqliteUnavailable => return fail(a, "sqlite3 is not installed — raw harness stores were not read\n", .{}),
                    else => return err,
                };
            }
            writeMessage(a, io, env, &out, db, session, message, only_raw) catch |err| switch (err) {
                error.UnsupportedHarness => return fail(a, "raw inspection is not supported for {s}\n", .{session.harness}),
                error.MessageNotFound => return fail(a, "message not found in the raw store: {s}\n", .{message.id}),
                error.SqliteUnavailable => return fail(a, "sqlite3 is not installed — raw harness stores were not read\n", .{}),
                else => return err,
            };
        }
    }
    return .{ .stdout = try out.toOwnedSlice(a) };
}

fn writeSession(a: std.mem.Allocator, io: std.Io, env: *const std.process.Environ.Map, out: *std.ArrayList(u8), seen: *std.StringHashMap(void), db: ?[]const u8, session: model.Session, only: view.Only, only_raw: bool) !void {
    if (!std.mem.eql(u8, session.harness, "opencode")) return error.UnsupportedHarness;
    if (seen.contains(session.id)) return;
    const raw = rawSession(a, io, env, db orelse return error.UnsupportedHarness, session.id) catch |err| switch (err) {
        error.SessionNotFound => return error.SessionNotFound,
        error.SqliteUnavailable => return error.SqliteUnavailable,
        else => return err,
    };
    try writeRecord(a, out, session.harness, session.id, null, "session", null, raw, only_raw);
    try seen.put(session.id, {});
    _ = only;
}

fn writeMessage(a: std.mem.Allocator, io: std.Io, env: *const std.process.Environ.Map, out: *std.ArrayList(u8), db: ?[]const u8, session: model.Session, message: model.Message, only_raw: bool) !void {
    if (!std.mem.eql(u8, session.harness, "opencode")) return error.UnsupportedHarness;
    const database = db orelse return error.UnsupportedHarness;
    const messages = rawMessages(a, io, env, database, session.id) catch |err| switch (err) {
        error.SqliteUnavailable => return error.SqliteUnavailable,
        else => return err,
    };
    for (messages) |raw_message| {
        if (!std.mem.eql(u8, raw_message.id, message.id)) continue;
        const kind = if (std.mem.eql(u8, raw_message.role, "user")) "message" else "response";
        try writeRecord(a, out, session.harness, session.id, message.id, kind, raw_message.time, raw_message.raw, only_raw);
        return;
    }
    return error.MessageNotFound;
}
