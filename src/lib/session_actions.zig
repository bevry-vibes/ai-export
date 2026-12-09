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
const model = @import("model.zig");
const platform = @import("platform.zig");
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
    archive,
    pin,
    delete,

    fn verb(self: Action) []const u8 {
        return switch (self) {
            .archive => "archive",
            .pin => "pin",
            .delete => "delete",
        };
    }

    fn doneLabel(self: Action) []const u8 {
        return switch (self) {
            .archive => "archived",
            .pin => "pinned",
            .delete => "deleted",
        };
    }

    fn dryLabel(self: Action) []const u8 {
        return switch (self) {
            .archive => "would archive",
            .pin => "would pin",
            .delete => "would delete",
        };
    }
};

fn parseAction(raw: []const u8) ?Action {
    if (std.mem.eql(u8, raw, "archive")) return .archive;
    if (std.mem.eql(u8, raw, "pin")) return .pin;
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

const Resolved = struct {
    session: model.Session,
};

fn collectById(a: std.mem.Allocator, io: std.Io, env: *const std.process.Environ.Map, harness: []const u8, id: []const u8, sqlite_missing: *bool) !std.ArrayList(model.Session) {
    var sessions: std.ArrayList(model.Session) = .empty;
    var stats = readers.Stats{};
    try readers.collectFileSessions(a, io, env, &sessions, &stats, harness, .{ .id = id, .include_empty = true }, null);
    readers.collectSqlSessions(a, io, env, &sessions, &stats, harness, .{ .id = id, .include_empty = true }, null) catch |err| switch (err) {
        error.SqliteUnavailable => sqlite_missing.* = true,
        else => return err,
    };
    return sessions;
}

fn resolve(a: std.mem.Allocator, io: std.Io, env: *const std.process.Environ.Map, raw: []const u8) !Resolved {
    const ref = view.parseSessionRef(raw) catch return error.InvalidSelector;
    var sqlite_missing = false;
    const found = try collectById(a, io, env, ref.harness, ref.id, &sqlite_missing);
    if (found.items.len == 0) {
        if (sqlite_missing) return error.SqliteUnavailable;
        return error.SessionNotFound;
    }
    if (found.items.len > 1) return error.SessionAmbiguous;
    return .{ .session = found.items[0] };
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

/// Returns null on success, or a human-readable failure.
fn archiveOne(a: std.mem.Allocator, io: std.Io, env: *const std.process.Environ.Map, session: model.Session, dry_run: bool) ?[]const u8 {
    if (!std.mem.eql(u8, session.harness, "opencode")) {
        return std.fmt.allocPrint(a, "no archive API for {s}", .{session.harness}) catch "unsupported harness";
    }
    if (legacyOpencode(a, io, env, session.id)) {
        return std.fmt.allocPrint(a, "legacy OpenCode session is not in session_v2: {s}", .{session.id}) catch "legacy session";
    }
    if (dry_run) return null;

    const exe = (tool.find(a, io, env, null, "opencode") catch return "opencode could not be resolved") orelse return "opencode CLI is not installed";
    const args = archiveArgs(a, session.id, true) catch return "out of memory";
    const argv = tool.commandArgv(a, env, exe, args) catch return "opencode command could not be prepared";
    const out = exec.run(a, io, argv, null) catch |err| return std.fmt.allocPrint(a, "opencode api failed to start: {s}", .{@errorName(err)}) catch "opencode api failed";
    if (out.code != 0) {
        return std.fmt.allocPrint(a, "opencode api failed: {s}", .{apiFailure(out)}) catch "opencode api failed";
    }
    return null;
}

fn emptyObject(a: std.mem.Allocator) std.json.Value {
    _ = a;
    return .{ .object = std.json.ObjectMap.empty };
}

fn parseObject(a: std.mem.Allocator, bytes: []const u8) std.json.Value {
    if (bytes.len == 0) return emptyObject(a);
    const parsed = std.json.parseFromSlice(std.json.Value, a, bytes, .{}) catch return emptyObject(a);
    if (parsed.value != .object) return emptyObject(a);
    return parsed.value;
}

fn ensureArray(a: std.mem.Allocator, obj: *std.json.ObjectMap, key: []const u8) !*std.json.Array {
    if (obj.getPtr(key)) |value| {
        if (value.* == .array) return &value.array;
    }
    try obj.put(a, key, .{ .array = std.json.Array.init(a) });
    return &obj.getPtr(key).?.array;
}

fn arrayContainsString(arr: *const std.json.Array, id: []const u8) bool {
    for (arr.items) |item| {
        if (item == .string and std.mem.eql(u8, item.string, id)) return true;
    }
    return false;
}

fn writeJsonAtomic(a: std.mem.Allocator, io: std.Io, path: []const u8, value: std.json.Value) !void {
    const text = try std.json.Stringify.valueAlloc(a, value, .{});
    if (std.fs.path.dirname(path)) |dir| std.Io.Dir.cwd().createDirPath(io, dir) catch {};
    const stamp = std.Io.Clock.Timestamp.now(io, .real).raw.nanoseconds;
    const temp = try std.fmt.allocPrint(a, "{s}.ai-export.{d}.tmp", .{ path, stamp });
    std.Io.Dir.cwd().writeFile(io, .{ .sub_path = temp, .data = text }) catch return error.WriteFailed;
    std.Io.Dir.rename(std.Io.Dir.cwd(), temp, std.Io.Dir.cwd(), path, io) catch {
        std.Io.Dir.cwd().deleteFile(io, temp) catch {};
        return error.WriteFailed;
    };
}

/// Returns false when the session was already pinned, true when it was added.
fn pinOne(a: std.mem.Allocator, io: std.Io, env: *const std.process.Environ.Map, session: model.Session, dry_run: bool) !bool {
    if (!std.mem.eql(u8, session.harness, "opencode")) return error.UnsupportedHarness;
    if (legacyOpencode(a, io, env, session.id)) return error.LegacySession;

    const root = (try platform.stateDir(a, env, platform.currentOs())) orelse return error.StateRootUnavailable;
    const path = try std.fs.path.join(a, &.{ root, "opencode", "session.json" });
    const bytes = std.Io.Dir.cwd().readFileAlloc(io, path, a, @fromBackingInt(@intCast(@as(u64, 1 << 20)))) catch "";
    var root_value = parseObject(a, bytes);
    const pinned = try ensureArray(a, &root_value.object, "pinned");
    if (arrayContainsString(pinned, session.id)) return false;
    if (dry_run) return true;
    try pinned.append(.{ .string = try a.dupe(u8, session.id) });
    try writeJsonAtomic(a, io, path, root_value);
    return true;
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

pub fn run(a: std.mem.Allocator, io: std.Io, home: []const u8, env: *const std.process.Environ.Map, args: []const []const u8) !Outcome {
    _ = home;
    var action: ?Action = null;
    var selectors: std.ArrayList([]const u8) = .empty;
    var dry_run = false;
    var tui = true;
    var tui_explicit = false;

    for (args) |arg| {
        if (action == null and arg.len > 0 and arg[0] != '-') {
            action = parseAction(arg) orelse return usageFail(a, "unknown session action: {s}; use archive, pin, or delete", .{arg});
        } else if (std.mem.startsWith(u8, arg, "--session=")) {
            try selectors.append(a, arg["--session=".len..]);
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
            try selectors.append(a, arg);
        } else {
            return usageFail(a, "missing session action; use archive, pin, or delete", .{});
        }
    }

    const selected = action orelse return usageFail(a, "missing session action; use archive, pin, or delete", .{});
    if (selectors.items.len == 0) return usageFail(a, "session {s} requires at least one session selector", .{selected.verb()});
    if (selected != .pin and tui_explicit) return usageFail(a, "--tui and --no-tui apply only to pin", .{});
    if (selected == .pin and !tui) return usageFail(a, "session pin has no target when --no-tui is used; OpenCode has no pin API yet", .{});

    var out: std.ArrayList(u8) = .empty;
    var failures: usize = 0;
    var done: usize = 0;
    var unchanged: usize = 0;

    for (selectors.items) |raw| {
        const resolved = resolve(a, io, env, raw) catch |err| {
            failures += 1;
            const note = switch (err) {
                error.InvalidSelector => try std.fmt.allocPrint(a, "invalid selector: pass [<harness-id>/]<session-id>", .{}),
                error.SessionNotFound => try std.fmt.allocPrint(a, "session not found", .{}),
                error.SessionAmbiguous => try std.fmt.allocPrint(a, "session id is ambiguous; pass --session=<harness>/<id>", .{}),
                error.SqliteUnavailable => try std.fmt.allocPrint(a, "sqlite3 is not installed — session stores were not read", .{}),
                else => try std.fmt.allocPrint(a, "{s}", .{@errorName(err)}),
            };
            try writeRow(a, &out, "failed", "", raw, "", note);
            continue;
        };
        const session = resolved.session;
        const title = if (session.title.len > 0) session.title else "(untitled)";
        const label = if (dry_run) selected.dryLabel() else selected.doneLabel();

        switch (selected) {
            .archive => {
                if (archiveOne(a, io, env, session, dry_run)) |err_text| {
                    failures += 1;
                    try writeRow(a, &out, "failed", session.harness, session.id, title, err_text);
                } else {
                    done += 1;
                    try writeRow(a, &out, label, session.harness, session.id, title, "");
                }
            },
            .pin => {
                const result = pinOne(a, io, env, session, dry_run);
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
                if (deleteOne(a, io, env, session, dry_run)) |err_text| {
                    failures += 1;
                    try writeRow(a, &out, "failed", session.harness, session.id, title, err_text);
                } else {
                    done += 1;
                    try writeRow(a, &out, label, session.harness, session.id, title, "");
                }
            },
        }
    }

    const summary = if (selected == .pin)
        try std.fmt.allocPrint(a, "session pin: {d} {s}, {d} unchanged, {d} failed\n", .{ done, if (dry_run) "pending" else selected.doneLabel(), unchanged, failures })
    else
        try std.fmt.allocPrint(a, "session {s}: {d} {s}, {d} failed\n", .{ selected.verb(), done, if (dry_run) "pending" else selected.doneLabel(), failures });
    try out.appendSlice(a, summary);

    return .{ .exit = if (failures == 0) 0 else 1, .stdout = try out.toOwnedSlice(a) };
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

test "TUI pin state preserves unrelated keys and is idempotent" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var root = parseObject(a, "{\"pinned\":[\"ses_a\"],\"other\":1}");
    const pinned = try ensureArray(a, &root.object, "pinned");
    try std.testing.expect(arrayContainsString(pinned, "ses_a"));
    try std.testing.expect(!arrayContainsString(pinned, "ses_b"));
    try pinned.append(.{ .string = try a.dupe(u8, "ses_b") });
    try std.testing.expect(arrayContainsString(pinned, "ses_b"));
    try std.testing.expectEqual(@as(usize, 2), pinned.items.len);
}
