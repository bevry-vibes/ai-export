// Unless explicitly acquired and licensed from Licensor under another
// license, the contents of this file are subject to the Reciprocal Public
// License ("RPL") Version 1.5, or subsequent versions as allowed by the RPL,
// and You may not copy or use this file in either source code or executable
// form, except in compliance with the terms and conditions of the RPL.
//
// All software distributed under the RPL is provided strictly on an "AS IS" basis, WITHOUT WARRANTY OF ANY KIND. See LICENSE.md (RPL-1.5).

const std = @import("std");
const model = @import("model.zig");
const readers = @import("readers.zig");
const render = @import("render.zig");
const identity = @import("identity.zig");
const redact = @import("redact.zig");
const cache_mod = @import("cache.zig");
const title_mod = @import("title.zig");

pub const usage =
    \\ai-export session — print one session transcript
    \\
    \\usage:
    \\  ai-export session [--session=<session-id>] [--harness=<id>] [--cache=<path>] [--[no-]titles] [--only-prompts] [--unsafe]
    \\
    \\options:
    \\  --session=<id>         session to print (default: the current detected session)
    \\  --harness=<id>         limit discovery to one harness
    \\  --cache=<path>         JSON cache of heading titles and pruned [harness, session, message, reason] tuples
    \\  --[no-]titles          generate short heading titles with Desert Ant Title (default: on)
    \\  --only-prompts         print the prompts only, without responses
    \\  --unsafe               skip secret and identity redaction
    \\  --help                 show this help
    \\
;

pub const Outcome = struct {
    exit: u8 = 0,
    stdout: []const u8 = "",
    stderr: []const u8 = "",
};

fn fail(a: std.mem.Allocator, comptime fmt: []const u8, args: anytype) !Outcome {
    return .{ .exit = 1, .stderr = try std.fmt.allocPrint(a, fmt, args) };
}

fn autoclawSession(raw: []const u8) []const u8 {
    var rest = std.mem.trim(u8, raw, " \t\r\n");
    if (std.mem.startsWith(u8, rest, "agent:")) rest = rest["agent:".len..];
    if (std.mem.indexOfScalar(u8, rest, ':')) |index| return rest[index + 1 ..];
    return "";
}

fn collect(a: std.mem.Allocator, io: std.Io, home: []const u8, harness: []const u8, select: ?readers.Select) !std.ArrayList(model.Session) {
    var sessions: std.ArrayList(model.Session) = .empty;
    var stats = readers.Stats{};
    try readers.collectFileSessions(a, io, home, &sessions, &stats, harness, select, null);
    readers.collectSqlSessions(a, io, home, &sessions, &stats, harness, select, null) catch |err| switch (err) {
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

pub fn run(a: std.mem.Allocator, io: std.Io, home: []const u8, env: *const std.process.Environ.Map, args: []const []const u8) !Outcome {
    var requested: []const u8 = "";
    var harness: []const u8 = "";
    var prompts_only = false;
    var unsafe = false;
    var titles = true;
    var cache_path: []const u8 = "";
    for (args) |arg| {
        if (std.mem.eql(u8, arg, "--help") or std.mem.eql(u8, arg, "-h")) {
            return .{ .stdout = usage };
        } else if (std.mem.startsWith(u8, arg, "--session=")) {
            requested = arg["--session=".len..];
        } else if (std.mem.startsWith(u8, arg, "--harness=")) {
            harness = arg["--harness=".len..];
        } else if (std.mem.startsWith(u8, arg, "--cache=")) {
            cache_path = arg["--cache=".len..];
        } else if (std.mem.eql(u8, arg, "--titles")) {
            titles = true;
        } else if (std.mem.eql(u8, arg, "--no-titles")) {
            titles = false;
        } else if (std.mem.eql(u8, arg, "--only-prompts")) {
            prompts_only = true;
        } else if (std.mem.eql(u8, arg, "--unsafe")) {
            unsafe = true;
        } else {
            return .{
                .exit = 2,
                .stderr = try std.fmt.allocPrint(a, "unrecognised argument: {s}\n{s}", .{ arg, usage }),
            };
        }
    }

    var resolver = identity.Resolver.init(a, io, home, env);

    var target_id = requested;
    var cwd: []const u8 = "";
    if (target_id.len == 0) {
        if (env.get("OPENCODE_SESSION_ID")) |id| {
            if (id.len > 0 and (harness.len == 0 or std.mem.eql(u8, harness, "opencode"))) {
                target_id = id;
                if (harness.len == 0) harness = "opencode";
            }
        }
        if (target_id.len == 0) {
            if (env.get("OPENCLAW_AGENT_SESSION_KEY")) |key| {
                const id = autoclawSession(key);
                if (id.len > 0 and (harness.len == 0 or std.mem.eql(u8, harness, "autoclaw"))) {
                    target_id = id;
                    if (harness.len == 0) harness = "autoclaw";
                }
            }
        }
        if (target_id.len == 0) {
            if (harness.len == 0) {
                harness = (resolver.detectHarness() catch |err| switch (err) {
                    error.AgentDetectUnavailable => return fail(a, "agent-detect is required to detect the current session; install it or pass --session\n", .{}),
                    else => return err,
                }) orelse return fail(a, "unable to detect the current harness; pass --session=<id>\n", .{});
            }
            cwd = try std.process.currentPathAlloc(io, a);
        }
    }

    const select: readers.Select = if (cwd.len > 0) .{ .cwd = cwd } else .{ .id = target_id };
    const sessions = collect(a, io, home, harness, select) catch |err| switch (err) {
        error.SqliteUnavailable => return fail(a, "sqlite3 is not installed — harness session stores were not read\n", .{}),
        else => return err,
    };

    if (sessions.items.len == 0) {
        if (target_id.len > 0) return fail(a, "session not found: {s}\n", .{target_id});
        return fail(a, "no session found for {s} in {s}\n", .{ harness, cwd });
    }

    var target: model.Session = undefined;
    if (cwd.len > 0) {
        const best = newestIndex(sessions.items);
        target = sessions.items[best];
        var ties: usize = 0;
        for (sessions.items) |session| {
            if (std.mem.eql(u8, session.stamp, target.stamp)) ties += 1;
        }
        if (ties > 1) {
            var list: std.ArrayList(u8) = .empty;
            for (sessions.items) |session| {
                if (!std.mem.eql(u8, session.stamp, target.stamp)) continue;
                try list.appendSlice(a, try std.fmt.allocPrint(a, "  {s}/{s}\n", .{ session.harness, session.id }));
            }
            return fail(a, "several sessions share the newest timestamp; pass --session=<id>:\n{s}", .{list.items});
        }
    } else {
        if (sessions.items.len > 1) {
            var list: std.ArrayList(u8) = .empty;
            for (sessions.items) |session| {
                try list.appendSlice(a, try std.fmt.allocPrint(a, "  {s}/{s}\n", .{ session.harness, session.id }));
            }
            return fail(a, "session id is ambiguous; pass --harness=<id>:\n{s}", .{list.items});
        }
        target = sessions.items[0];
    }

    var cache = cache_mod.Cache{};
    if (cache_path.len > 0) {
        cache = cache_mod.load(a, io, cache_path) catch |err| switch (err) {
            error.FileNotFound => return fail(a, "cache not found: {s}\n", .{cache_path}),
            error.InvalidCache => return fail(a, "invalid cache: {s}\n", .{cache_path}),
            else => return err,
        };
    }

    var redactor = redact.Redactor.init(a, io, env);
    var title_gen = title_mod.Generator.init(a, io, env);
    var cached_titles = title_mod.Cached{ .cache = &cache, .generator = &title_gen };
    const document = render.transcript(a, target, .{
        .prompts_only = prompts_only,
        .strict = true,
        .agent = resolver.agentResolver(),
        .body = if (unsafe) null else redactor.bodyFilter(),
        .title = if (titles) cached_titles.titleFilter() else null,
        .pruned = if (cache_path.len > 0) &cache else null,
    }) catch |err| switch (err) {
        error.IdentityUnresolved => return fail(a, "unable to resolve the agent identity with agent-detect; no output written\n", .{}),
        error.AgentDetectUnavailable => return fail(a, "agent-detect is required to resolve provider/model ids; install it or set AGENT_DETECT\n", .{}),
        error.RedactUnavailable, error.RedactFailed => return .{ .exit = 1, .stderr = redactor.last_error },
        error.TitleUnavailable, error.TitleFailed => return .{ .exit = 1, .stderr = title_gen.last_error },
        else => return err,
    };

    if (cache_path.len > 0) {
        cache.save(a, io, cache_path) catch |err| switch (err) {
            error.OutOfMemory => return err,
            else => return fail(a, "unable to write cache ({s}): {s}\n", .{ @errorName(err), cache_path }),
        };
    }

    if (unsafe) {
        return .{
            .stdout = document,
            .stderr = "warning: --unsafe skips PII redaction; the transcript may contain personal data\n",
        };
    }
    return .{ .stdout = document };
}
