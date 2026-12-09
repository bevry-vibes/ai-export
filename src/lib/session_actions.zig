// Unless explicitly acquired and licensed from Licensor under another
// license, the contents of this file are subject to the Reciprocal Public
// License ("RPL") Version 1.5, or subsequent versions as allowed by the RPL,
// and You may not copy or use this file in either source code or executable
// form, except in compliance with the terms and conditions of the RPL.
//
// All software distributed under the RPL is provided strictly on an "AS IS" basis, WITHOUT WARRANTY OF ANY KIND. See LICENSE.md (RPL-1.5).

const std = @import("std");
const exec = @import("exec.zig");
const help = @import("help.zig");
const identity = @import("identity.zig");
const model = @import("model.zig");
const pin_state = @import("pin_state.zig");
const prune = @import("prune.zig");
const readers = @import("readers.zig");
const session_delete = @import("session_delete.zig");
const tool = @import("tool.zig");
const view = @import("view.zig");

pub const Outcome = struct {
    exit: u8 = 0,
    stdout: []const u8 = "",
    stderr: []const u8 = "",
};

const Action = enum {
    all,
    archived,
    unarchived,
    pinned,
    unpinned,
    archive,
    unarchive,
    pin,
    unpin,
    delete,

    fn verb(self: Action) []const u8 {
        return switch (self) {
            .all => "all",
            .archived => "archived",
            .unarchived => "unarchived",
            .pinned => "pinned",
            .unpinned => "unpinned",
            .archive => "archive",
            .unarchive => "unarchive",
            .pin => "pin",
            .unpin => "unpin",
            .delete => "delete",
        };
    }

    fn doneLabel(self: Action) []const u8 {
        return switch (self) {
            .archive, .unarchive => if (self == .archive) "archived" else "unarchived",
            .pin, .unpin => if (self == .pin) "pinned" else "unpinned",
            .delete => "deleted",
            else => self.verb(),
        };
    }

    fn dryLabel(self: Action) []const u8 {
        return switch (self) {
            .archive => "would archive",
            .unarchive => "would unarchive",
            .pin => "would pin",
            .unpin => "would unpin",
            .delete => "would delete",
            else => self.verb(),
        };
    }

    fn isListing(self: Action) bool {
        return switch (self) {
            .all, .archived, .unarchived, .pinned, .unpinned => true,
            else => false,
        };
    }

    fn isPin(self: Action) bool {
        return self == .pin or self == .unpin;
    }
};

fn parseAction(raw: []const u8) ?Action {
    if (std.mem.eql(u8, raw, "all")) return .all;
    if (std.mem.eql(u8, raw, "archived")) return .archived;
    if (std.mem.eql(u8, raw, "unarchived")) return .unarchived;
    if (std.mem.eql(u8, raw, "pinned")) return .pinned;
    if (std.mem.eql(u8, raw, "unpinned")) return .unpinned;
    if (std.mem.eql(u8, raw, "archive")) return .archive;
    if (std.mem.eql(u8, raw, "unarchive")) return .unarchive;
    if (std.mem.eql(u8, raw, "pin")) return .pin;
    if (std.mem.eql(u8, raw, "unpin")) return .unpin;
    if (std.mem.eql(u8, raw, "delete")) return .delete;
    return null;
}

fn usageFail(a: std.mem.Allocator, comptime fmt: []const u8, args: anytype) !Outcome {
    return .{ .exit = 2, .stdout = try help.withError(a, try std.fmt.allocPrint(a, fmt, args)) };
}

fn padRight(a: std.mem.Allocator, text: []const u8, width: usize) ![]const u8 {
    if (text.len >= width) return text;
    var out: std.ArrayList(u8) = .empty;
    try out.appendSlice(a, text);
    var i = text.len;
    while (i < width) : (i += 1) try out.append(a, ' ');
    return out.toOwnedSlice(a);
}

fn shortened(a: std.mem.Allocator, text: []const u8, cap: usize) ![]const u8 {
    if (text.len <= cap) return text;
    if (cap <= 3) return text[0..cap];
    return std.mem.concat(a, u8, &.{ text[0 .. cap - 3], "..." });
}

fn writeRow(a: std.mem.Allocator, out: *std.ArrayList(u8), action: []const u8, harness: []const u8, id: []const u8, title: []const u8, note: []const u8) !void {
    const line = try std.fmt.allocPrint(a, "{s}  {s}  {s}  {s}{s}{s}\n", .{
        try padRight(a, try shortened(a, action, 14), 14),
        try padRight(a, try shortened(a, harness, 10), 10),
        try padRight(a, try shortened(a, id, 44), 44),
        title,
        if (note.len > 0) "  " else "",
        note,
    });
    try out.appendSlice(a, line);
}

const Record = struct {
    harness: []const u8,
    session: []const u8,
};

fn writeRecord(a: std.mem.Allocator, out: *std.ArrayList(u8), harness: []const u8, id: []const u8) !void {
    const record = Record{ .harness = harness, .session = id };
    try out.appendSlice(a, try std.json.Stringify.valueAlloc(a, record, .{}));
    try out.append(a, '\n');
}

const Ref = struct {
    harness: []const u8 = "",
    id: []const u8 = "",
};

fn collectById(a: std.mem.Allocator, io: std.Io, env: *const std.process.Environ.Map, harness: []const u8, id: []const u8, sqlite_missing: *bool) !std.ArrayList(model.Session) {
    var sessions: std.ArrayList(model.Session) = .empty;
    var stats = readers.Stats{};
    const select = readers.Select{ .id = id, .include_empty = true, .include_archived = true };
    try readers.collectFileSessions(a, io, env, &sessions, &stats, harness, select, null);
    readers.collectSqlSessions(a, io, env, &sessions, &stats, harness, select, null) catch |err| switch (err) {
        error.SqliteUnavailable => sqlite_missing.* = true,
        else => return err,
    };
    return sessions;
}

fn collectAll(a: std.mem.Allocator, io: std.Io, env: *const std.process.Environ.Map, harness: []const u8, sqlite_missing: *bool) !std.ArrayList(model.Session) {
    var sessions: std.ArrayList(model.Session) = .empty;
    var stats = readers.Stats{};
    const select = readers.Select{ .include_empty = true, .include_archived = true };
    try readers.collectFileSessions(a, io, env, &sessions, &stats, harness, select, null);
    readers.collectSqlSessions(a, io, env, &sessions, &stats, harness, select, null) catch |err| switch (err) {
        error.SqliteUnavailable => sqlite_missing.* = true,
        else => return err,
    };
    return sessions;
}

fn resolveRef(a: std.mem.Allocator, io: std.Io, env: *const std.process.Environ.Map, harness: []const u8, id: []const u8) !model.Session {
    var sqlite_missing = false;
    const found = try collectById(a, io, env, harness, id, &sqlite_missing);
    if (found.items.len == 0) {
        if (sqlite_missing) return error.SqliteUnavailable;
        return error.SessionNotFound;
    }
    if (found.items.len > 1) return error.SessionAmbiguous;
    return found.items[0];
}

fn inheritedHarness(a: std.mem.Allocator, io: std.Io, home: []const u8, env: *const std.process.Environ.Map) !?[]const u8 {
    if (env.get("OPENCODE_SESSION_ID")) |id| {
        if (id.len > 0) return "opencode";
    }
    if (env.get("OPENCLAW_AGENT_SESSION_KEY")) |key| {
        if (key.len > 0) return "autoclaw";
    }
    var resolver = identity.Resolver.init(a, io, home, env);
    return resolver.detectHarness() catch |err| switch (err) {
        error.AgentDetectUnavailable => return error.AgentDetectUnavailable,
        else => return err,
    };
}

/// The argv after the resolved `opencode` executable. Kept pure so the command shape is testable.
pub fn archiveArgs(a: std.mem.Allocator, id: []const u8, archived: bool) ![]const []const u8 {
    const argv = try a.alloc([]const u8, 5);
    argv[0] = "api";
    argv[1] = "patch";
    argv[2] = try std.fmt.allocPrint(a, "/api/session/{s}", .{id});
    argv[3] = "--data";
    argv[4] = if (archived) "{\"archived\":true}" else "{\"archived\":false}";
    return argv;
}

pub fn legacyOpencode(a: std.mem.Allocator, io: std.Io, env: *const std.process.Environ.Map, id: []const u8) bool {
    const ids = prune.opencodeV2Ids(a, io, env) orelse return false;
    return !ids.contains(id);
}

fn apiFailure(out: exec.Output) []const u8 {
    const stderr = std.mem.trim(u8, out.stderr, " \t\r\n");
    if (stderr.len > 0) return stderr;
    const stdout = std.mem.trim(u8, out.stdout, " \t\r\n");
    if (stdout.len > 0) return stdout;
    return "opencode api exited with a non-zero status";
}

const ArchiveOutcome = union(enum) {
    done,
    ignored,
    failed: []const u8,
};

fn archiveOne(a: std.mem.Allocator, io: std.Io, env: *const std.process.Environ.Map, session: model.Session, archived: bool, dry_run: bool) ArchiveOutcome {
    if (!std.mem.eql(u8, session.harness, "opencode")) {
        return .{ .failed = std.fmt.allocPrint(a, "no archive API for {s}", .{session.harness}) catch "unsupported harness" };
    }
    if (legacyOpencode(a, io, env, session.id)) return .ignored;
    if (dry_run) return .done;

    const exe = (tool.find(a, io, env, null, "opencode") catch return .{ .failed = "opencode could not be resolved" }) orelse return .{ .failed = "opencode CLI is not installed" };
    const args = archiveArgs(a, session.id, archived) catch return .{ .failed = "out of memory" };
    const argv = tool.commandArgv(a, env, exe, args) catch return .{ .failed = "opencode command could not be prepared" };
    const out = exec.run(a, io, argv, null) catch |err| return .{ .failed = std.fmt.allocPrint(a, "opencode api failed to start: {s}", .{@errorName(err)}) catch "opencode api failed" };
    if (out.code != 0) {
        return .{ .failed = std.fmt.allocPrint(a, "opencode api failed: {s}", .{apiFailure(out)}) catch "opencode api failed" };
    }
    return .done;
}

fn pinOne(a: std.mem.Allocator, io: std.Io, env: *const std.process.Environ.Map, session: model.Session, pinned: bool, dry_run: bool) !bool {
    if (!std.mem.eql(u8, session.harness, "opencode")) return error.UnsupportedHarness;
    if (legacyOpencode(a, io, env, session.id)) return error.LegacySession;
    return pin_state.setTuiPinned(a, io, env, session.id, pinned, dry_run);
}

fn currentSessionMatches(env: *const std.process.Environ.Map, session: model.Session) bool {
    if (env.get("OPENCODE_SESSION_ID")) |id| {
        if (id.len > 0 and std.mem.eql(u8, id, session.id)) return true;
    }
    if (env.get("OPENCLAW_AGENT_SESSION_KEY")) |key| {
        const trimmed = std.mem.trim(u8, key, " \t\r\n");
        const id = if (std.mem.indexOfScalar(u8, trimmed, ':')) |index| trimmed[index + 1 ..] else trimmed;
        if (id.len > 0 and std.mem.eql(u8, id, session.id)) return true;
    }
    return false;
}

fn deleteOne(a: std.mem.Allocator, io: std.Io, env: *const std.process.Environ.Map, session: model.Session, dry_run: bool) ?[]const u8 {
    if (currentSessionMatches(env, session)) return "refusing to delete the current session";
    if (std.mem.eql(u8, session.harness, "opencode") and legacyOpencode(a, io, env, session.id)) {
        return "legacy OpenCode session cannot be deleted through the API";
    }
    const cwd = session_delete.inspectDir(session);
    if (session_delete.apiCommand(a, session.harness, session.id, cwd) == null) {
        return std.fmt.allocPrint(a, "no delete API for {s}", .{session.harness}) catch "no delete API";
    }
    if (dry_run) return null;
    session_delete.remove(a, io, env, session, cwd) catch |err| switch (err) {
        error.NoDeleteApi => return std.fmt.allocPrint(a, "no delete API for {s}", .{session.harness}) catch "no delete API",
        error.ApiUnavailable => return std.fmt.allocPrint(a, "{s} CLI is not installed", .{session.harness}) catch "CLI unavailable",
        error.ApiFailed => return std.fmt.allocPrint(a, "{s} delete failed", .{session.harness}) catch "delete failed",
        else => return std.fmt.allocPrint(a, "delete failed: {s}", .{@errorName(err)}) catch "delete failed",
    };
    return null;
}

fn readStdin(a: std.mem.Allocator, io: std.Io) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    var buf: [8192]u8 = undefined;
    var reader = std.Io.File.stdin().reader(io, &buf);
    while (true) {
        var chunk: [8192]u8 = undefined;
        const n = reader.interface.readSliceShort(&chunk) catch break;
        if (n == 0) break;
        try out.appendSlice(a, chunk[0..n]);
    }
    return out.toOwnedSlice(a);
}

fn parseStdin(a: std.mem.Allocator, text: []const u8, refs: *std.ArrayList(Ref)) !void {
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \t\r");
        if (line.len == 0) continue;
        const parsed = std.json.parseFromSlice(std.json.Value, a, line, .{}) catch return error.InvalidStdin;
        if (parsed.value != .object) return error.InvalidStdin;
        const id = model.jstr(parsed.value.object, "session") orelse return error.InvalidStdin;
        if (id.len == 0) return error.InvalidStdin;
        const harness = model.jstr(parsed.value.object, "harness") orelse "";
        try refs.append(a, .{ .harness = harness, .id = id });
    }
}

fn anyBare(refs: []const Ref) bool {
    for (refs) |ref| if (ref.harness.len == 0) return true;
    return false;
}

fn sessionKey(a: std.mem.Allocator, session: model.Session) ![]const u8 {
    return std.fmt.allocPrint(a, "{s}\x00{s}", .{ session.harness, session.id });
}

fn dedupe(a: std.mem.Allocator, sessions: *std.ArrayList(model.Session)) !void {
    var seen = std.StringHashMap(void).init(a);
    var out: std.ArrayList(model.Session) = .empty;
    for (sessions.items) |session| {
        const key = try sessionKey(a, session);
        if (seen.contains(key)) continue;
        try seen.put(key, {});
        try out.append(a, session);
    }
    sessions.* = out;
}

fn lessThan(_: void, left: model.Session, right: model.Session) bool {
    const order = std.mem.order(u8, left.harness, right.harness);
    if (order != .eq) return order == .lt;
    return std.mem.order(u8, left.id, right.id) == .lt;
}

fn sortSessions(sessions: *std.ArrayList(model.Session)) void {
    std.mem.sort(model.Session, sessions.items, {}, lessThan);
}

fn needsPinned(sessions: []const model.Session) bool {
    for (sessions) |session| if (std.mem.eql(u8, session.harness, "opencode")) return true;
    return false;
}

pub fn run(a: std.mem.Allocator, io: std.Io, home: []const u8, env: *const std.process.Environ.Map, args: []const []const u8) !Outcome {
    var action: ?Action = null;
    var selectors: std.ArrayList(Ref) = .empty;
    var harness: []const u8 = "";
    var no_inherit = false;
    var want_stdin = false;
    var dry_run = false;
    var tui = true;
    var tui_explicit = false;

    for (args) |arg| {
        if (action == null and arg.len > 0 and arg[0] != '-') {
            action = parseAction(arg) orelse return usageFail(a, "unknown session action: {s}", .{arg});
        } else if (std.mem.startsWith(u8, arg, "--session=")) {
            const raw = arg["--session=".len..];
            const ref = view.parseSessionRef(raw) catch return usageFail(a, "invalid --session selector: {s}", .{raw});
            try selectors.append(a, .{ .harness = ref.harness, .id = ref.id });
        } else if (std.mem.startsWith(u8, arg, "--harness=")) {
            harness = arg["--harness=".len..];
            if (harness.len == 0) return usageFail(a, "--harness needs a harness id", .{});
        } else if (std.mem.eql(u8, arg, "--stdin")) {
            want_stdin = true;
        } else if (std.mem.eql(u8, arg, "--no-inherit")) {
            no_inherit = true;
        } else if (std.mem.eql(u8, arg, "--dry-run")) {
            dry_run = true;
        } else if (std.mem.eql(u8, arg, "--tui")) {
            tui = true;
            tui_explicit = true;
        } else if (std.mem.eql(u8, arg, "--no-tui")) {
            tui = false;
            tui_explicit = true;
        } else if (std.mem.eql(u8, arg, "--rune")) {
            return usageFail(a, "Rune pin is not supported until OpenCode exposes a pin API", .{});
        } else if (std.mem.startsWith(u8, arg, "-")) {
            return usageFail(a, "unrecognised argument: {s}", .{arg});
        } else if (action != null) {
            const ref = view.parseSessionRef(arg) catch return usageFail(a, "invalid session selector: {s}", .{arg});
            try selectors.append(a, .{ .harness = ref.harness, .id = ref.id });
        } else {
            return usageFail(a, "missing session action", .{});
        }
    }

    const selected = action orelse return usageFail(a, "missing session action", .{});
    if (selected.isListing()) {
        if (want_stdin) return usageFail(a, "--stdin applies only to archive, unarchive, pin, unpin, and delete", .{});
        if (dry_run) return usageFail(a, "--dry-run applies only to archive, unarchive, pin, unpin, and delete", .{});
    }
    if (selected != .pin and selected != .unpin and tui_explicit) {
        return usageFail(a, "--tui and --no-tui apply only to pin and unpin", .{});
    }
    if (selected.isPin() and !tui) {
        return usageFail(a, "session {s} has no target when --no-tui is used; OpenCode has no pin API yet", .{selected.verb()});
    }
    if (selected == .delete and selectors.items.len == 0 and !want_stdin) {
        return usageFail(a, "session delete requires --stdin or explicit --session selectors", .{});
    }

    var stdin_refs: std.ArrayList(Ref) = .empty;
    if (want_stdin) {
        const text = readStdin(a, io) catch return .{ .exit = 1, .stderr = "unable to read stdin\n" };
        parseStdin(a, text, &stdin_refs) catch return usageFail(a, "stdin must contain JSONL objects with a session field", .{});
        if (stdin_refs.items.len == 0 and selectors.items.len == 0) {
            return usageFail(a, "stdin contained no sessions", .{});
        }
    }

    var stderr: std.ArrayList(u8) = .empty;
    var default_harness = harness;
    const needs_default = default_harness.len == 0 and !no_inherit and
        ((selectors.items.len == 0 and !want_stdin) or anyBare(selectors.items) or anyBare(stdin_refs.items));
    if (needs_default) {
        default_harness = inheritedHarness(a, io, home, env) catch |err| switch (err) {
            error.AgentDetectUnavailable => return .{ .exit = 1, .stderr = "agent-detect is required to detect the current harness; pass --harness or --session\n" },
            else => return err,
        } orelse "";
    }

    for (selectors.items) |*ref| {
        if (ref.harness.len > 0 and harness.len > 0 and !std.mem.eql(u8, ref.harness, harness)) {
            return usageFail(a, "session {s} is outside --harness={s}", .{ ref.id, harness });
        }
        if (ref.harness.len == 0) ref.harness = default_harness;
    }
    for (stdin_refs.items) |*ref| {
        if (ref.harness.len == 0) {
            ref.harness = default_harness;
        } else if (harness.len > 0 and !std.mem.eql(u8, ref.harness, harness)) {
            try stderr.appendSlice(a, try std.fmt.allocPrint(a, "skipped {s}/{s}: outside --harness={s}\n", .{ ref.harness, ref.id, harness }));
            ref.id = "";
        }
    }

    const has_explicit = selectors.items.len > 0 or want_stdin;
    if (!has_explicit and default_harness.len == 0) {
        return usageFail(a, "no session selection; pass --session, --stdin, or --harness (or omit --no-inherit)", .{});
    }

    var sessions: std.ArrayList(model.Session) = .empty;
    if (!has_explicit) {
        var sqlite_missing = false;
        const all = try collectAll(a, io, env, default_harness, &sqlite_missing);
        if (sqlite_missing and all.items.len == 0) {
            return .{ .exit = 1, .stderr = "sqlite3 is not installed — session stores were not read\n" };
        }
        try sessions.appendSlice(a, all.items);
    } else {
        for (selectors.items) |ref| {
            const session = resolveRef(a, io, env, ref.harness, ref.id) catch |err| {
                return .{ .exit = 1, .stderr = try std.fmt.allocPrint(a, "session not resolved: {s}/{s} ({s})\n", .{ ref.harness, ref.id, @errorName(err) }) };
            };
            try sessions.append(a, session);
        }
        for (stdin_refs.items) |ref| {
            if (ref.id.len == 0) continue;
            const session = resolveRef(a, io, env, ref.harness, ref.id) catch |err| {
                return .{ .exit = 1, .stderr = try std.fmt.allocPrint(a, "stdin session not resolved: {s}/{s} ({s})\n", .{ ref.harness, ref.id, @errorName(err) }) };
            };
            try sessions.append(a, session);
        }
    }

    try dedupe(a, &sessions);
    sortSessions(&sessions);

    if (selected.isListing()) {
        var pinned_set: ?std.StringHashMap(void) = null;
        if ((selected == .pinned or selected == .unpinned) and needsPinned(sessions.items)) {
            pinned_set = pin_state.loadPinned(a, io, env) catch |err| {
                return .{ .exit = 1, .stderr = try std.fmt.allocPrint(a, "unable to read pin stores: {s}\n", .{@errorName(err)}) };
            };
        }
        var out: std.ArrayList(u8) = .empty;
        for (sessions.items) |session| {
            const is_pinned = if (pinned_set) |set|
                std.mem.eql(u8, session.harness, "opencode") and set.contains(session.id)
            else
                false;
            const keep = switch (selected) {
                .all => true,
                .archived => session.archived,
                .unarchived => !session.archived,
                .pinned => is_pinned,
                .unpinned => !is_pinned,
                else => false,
            };
            if (!keep) continue;
            try writeRecord(a, &out, session.harness, session.id);
        }
        return .{ .exit = 0, .stdout = try out.toOwnedSlice(a), .stderr = try stderr.toOwnedSlice(a) };
    }

    var out: std.ArrayList(u8) = .empty;
    var done: usize = 0;
    var ignored: usize = 0;
    var unchanged: usize = 0;
    var failures: usize = 0;

    for (sessions.items) |session| {
        const title = if (session.title.len > 0) session.title else "(untitled)";
        const label = if (dry_run) selected.dryLabel() else selected.doneLabel();
        switch (selected) {
            .archive, .unarchive => {
                switch (archiveOne(a, io, env, session, selected == .archive, dry_run)) {
                    .done => {
                        done += 1;
                        try writeRow(a, &out, label, session.harness, session.id, title, "");
                    },
                    .ignored => {
                        ignored += 1;
                        try writeRow(a, &out, "ignored", session.harness, session.id, title, "legacy OpenCode session");
                    },
                    .failed => |message| {
                        failures += 1;
                        try writeRow(a, &out, "failed", session.harness, session.id, title, message);
                    },
                }
            },
            .pin, .unpin => {
                const result = pinOne(a, io, env, session, selected == .pin, dry_run);
                if (result) |changed| {
                    if (changed) {
                        done += 1;
                        try writeRow(a, &out, label, session.harness, session.id, title, "tui");
                    } else {
                        unchanged += 1;
                        try writeRow(a, &out, "unchanged", session.harness, session.id, title, "tui");
                    }
                } else |err| {
                    failures += 1;
                    const note = switch (err) {
                        error.UnsupportedHarness => try std.fmt.allocPrint(a, "no pin API for {s}", .{session.harness}),
                        error.LegacySession => try std.fmt.allocPrint(a, "legacy OpenCode session is not in session_v2: {s}", .{session.id}),
                        error.StateRootUnavailable => try std.fmt.allocPrint(a, "the OpenCode state directory is unavailable", .{}),
                        else => try std.fmt.allocPrint(a, "pin failed: {s}", .{@errorName(err)}),
                    };
                    try writeRow(a, &out, "failed", session.harness, session.id, title, note);
                }
            },
            .delete => {
                if (deleteOne(a, io, env, session, dry_run)) |message| {
                    failures += 1;
                    try writeRow(a, &out, "failed", session.harness, session.id, title, message);
                } else {
                    done += 1;
                    try writeRow(a, &out, label, session.harness, session.id, title, "");
                }
            },
            else => unreachable,
        }
    }

    const summary = switch (selected) {
        .archive, .unarchive => try std.fmt.allocPrint(a, "session {s}: {d} {s}, {d} ignored, {d} failed\n", .{ selected.verb(), done, if (dry_run) "pending" else selected.doneLabel(), ignored, failures }),
        .pin, .unpin => try std.fmt.allocPrint(a, "session {s}: {d} {s}, {d} unchanged, {d} failed\n", .{ selected.verb(), done, if (dry_run) "pending" else selected.doneLabel(), unchanged, failures }),
        .delete => try std.fmt.allocPrint(a, "session delete: {d} {s}, {d} failed\n", .{ done, if (dry_run) "pending" else "deleted", failures }),
        else => unreachable,
    };
    try out.appendSlice(a, summary);
    return .{ .exit = if (failures == 0) 0 else 1, .stdout = try out.toOwnedSlice(a), .stderr = try stderr.toOwnedSlice(a) };
}

test "archive command shape sends the archived flag" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const on = try archiveArgs(a, "ses_1", true);
    try std.testing.expectEqualStrings("api", on[0]);
    try std.testing.expectEqualStrings("patch", on[1]);
    try std.testing.expectEqualStrings("/api/session/ses_1", on[2]);
    try std.testing.expectEqualStrings("--data", on[3]);
    try std.testing.expectEqualStrings("{\"archived\":true}", on[4]);
    const off = try archiveArgs(a, "ses_1", false);
    try std.testing.expectEqualStrings("{\"archived\":false}", off[4]);
}

test "JSONL records contain only harness and session" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var out: std.ArrayList(u8) = .empty;
    try writeRecord(a, &out, "opencode", "ses_1");
    try std.testing.expectEqualStrings("{\"harness\":\"opencode\",\"session\":\"ses_1\"}\n", out.items);
}
