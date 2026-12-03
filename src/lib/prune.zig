// Unless explicitly acquired and licensed from Licensor under another
// license, the contents of this file are subject to the Reciprocal Public
// License ("RPL") Version 1.5, or subsequent versions as allowed by the RPL,
// and You may not copy or use this file in either source code or executable
// form, except in compliance with the terms and conditions of the RPL.
//
// All software distributed under the RPL is provided strictly on an "AS IS" basis, WITHOUT WARRANTY OF ANY KIND. See LICENSE.md (RPL-1.5).

const std = @import("std");
const model = @import("model.zig");
const noise = @import("noise.zig");
const normalize = @import("normalize.zig");
const readers = @import("readers.zig");

pub const Candidate = struct {
    session: model.Session,
    matched: []const u8,
};

/// Discover the same sessions the exporter would see, then keep only those
/// the exporter would filter out as agent-detect noise. Both list and delete
/// use this so the reviewed set and the deleted set match.
fn captureLines(a: std.mem.Allocator, io: std.Io, argv: []const []const u8) ![]u8 {
    var child = std.process.spawn(io, .{ .argv = argv, .stdout = .pipe, .stderr = .ignore }) catch return error.SqliteUnavailable;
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
    const term = child.wait(io) catch return error.SqliteUnavailable;
    switch (term) {
        .exited => |code| if (code != 0) return error.SqliteUnavailable,
        else => return error.SqliteUnavailable,
    }
    return out.toOwnedSlice(a);
}

/// OpenCode's harness API only resolves sessions in session_v2; legacy rows in
/// the old session table cannot be deleted and are therefore ignored.
pub fn opencodeV2Ids(a: std.mem.Allocator, io: std.Io, home: []const u8) ?std.StringHashMap(void) {
    for (readers.sql_specs) |spec| {
        if (!std.mem.eql(u8, spec.harness, "opencode") or spec.db.len == 0) continue;
        const db = std.fs.path.join(a, &.{ home, spec.db }) catch return null;
        const bytes = captureLines(a, io, &.{ "sqlite3", "-batch", "-noheader", db, "SELECT id FROM session_v2;" }) catch return null;
        var ids = std.StringHashMap(void).init(a);
        var lines = std.mem.splitScalar(u8, bytes, '\n');
        while (lines.next()) |line| {
            const id = std.mem.trim(u8, line, " \t\r");
            if (id.len > 0) ids.put(id, {}) catch return null;
        }
        return ids;
    }
    return null;
}

pub fn collect(a: std.mem.Allocator, io: std.Io, home: []const u8, only: []const u8, include_sql: bool) !std.ArrayList(Candidate) {
    var sessions: std.ArrayList(model.Session) = .empty;
    errdefer sessions.deinit(a);
    var stats = readers.Stats{};
    try readers.collectFileSessions(a, io, home, &sessions, &stats, only, null, null);
    if (include_sql) try readers.collectSqlSessions(a, io, home, &sessions, &stats, only, null, null);

    var out: std.ArrayList(Candidate) = .empty;
    errdefer out.deinit(a);
    for (sessions.items) |session| {
        if (noise.match(a, session)) |matched| {
            try out.append(a, .{ .session = session, .matched = matched });
        }
    }
    return out;
}

fn runApi(io: std.Io, argv: []const []const u8) !void {
    var child = std.process.spawn(io, .{ .argv = argv, .stdout = .ignore, .stderr = .ignore }) catch |err| switch (err) {
        error.FileNotFound => return error.ApiUnavailable,
        else => return error.ApiFailed,
    };
    const term = child.wait(io) catch return error.ApiFailed;
    switch (term) {
        .exited => |code| if (code != 0) return error.ApiFailed,
        else => return error.ApiFailed,
    }
}

/// Crush sessions are discovered from per-project databases; derive the
/// project directory from the source path so the CLI finds the right store.
fn projectDir(source_path: []const u8) []const u8 {
    const hash = std.mem.lastIndexOfScalar(u8, source_path, '#') orelse return "";
    const dir = std.fs.path.dirname(source_path[0..hash]) orelse return "";
    return std.fs.path.dirname(dir) orelse "";
}

fn removeFile(io: std.Io, path: []const u8) !void {
    if (std.Io.Dir.cwd().statFile(io, "/usr/bin/trash", .{})) |_| {
        var child = std.process.spawn(io, .{
            .argv = &.{ "/usr/bin/trash", "-s", path },
            .stdout = .ignore,
            .stderr = .ignore,
        }) catch return std.Io.Dir.cwd().deleteFile(io, path);
        const term = child.wait(io) catch return std.Io.Dir.cwd().deleteFile(io, path);
        switch (term) {
            .exited => |code| if (code == 0) return,
            else => {},
        }
        return std.Io.Dir.cwd().deleteFile(io, path);
    } else |_| {}
    return std.Io.Dir.cwd().deleteFile(io, path);
}

/// Directory a harness CLI needs in order to find the session. Crush keeps
/// sessions in project-local stores, so its --cwd must point at the project.
pub fn inspectDir(session: model.Session) []const u8 {
    if (std.mem.eql(u8, session.harness, "crush")) return projectDir(session.source_path);
    return session.cwd;
}

/// A read-only command that displays the session, for the list output.
pub fn showCommand(a: std.mem.Allocator, session: model.Session, cwd: []const u8) ![]const u8 {
    const id = session.id;
    if (std.mem.eql(u8, session.harness, "opencode")) return std.fmt.allocPrint(a, "opencode api GET /api/session/{s}", .{id});
    if (std.mem.eql(u8, session.harness, "kilo")) return std.fmt.allocPrint(a, "kilo export {s}", .{id});
    if (std.mem.eql(u8, session.harness, "crush")) return std.fmt.allocPrint(a, "crush session show {s} --cwd {s}", .{ id, cwd });
    for (readers.file_specs) |spec| {
        if (std.mem.eql(u8, spec.harness, session.harness)) return std.fmt.allocPrint(a, "cat {s}", .{session.source_path});
    }
    return std.fmt.allocPrint(a, "# no show API for {s}", .{session.harness});
}

/// The exact CLI invocation used to delete one harness session, or null when
/// that harness has no supported delete API. Pure so it can be tested.
pub fn apiCommand(a: std.mem.Allocator, harness: []const u8, id: []const u8, cwd: []const u8) ?[]const []const u8 {
    const with_cwd = std.mem.eql(u8, harness, "crush") and cwd.len > 0;
    var count: usize = 4;
    if (std.mem.eql(u8, harness, "codex")) count = 3;
    if (std.mem.eql(u8, harness, "cline") or std.mem.eql(u8, harness, "goose")) count = 5;
    if (std.mem.eql(u8, harness, "crush") and with_cwd) count = 6;
    if (!(std.mem.eql(u8, harness, "opencode") or std.mem.eql(u8, harness, "kilo") or
        std.mem.eql(u8, harness, "codex") or std.mem.eql(u8, harness, "cline") or
        std.mem.eql(u8, harness, "goose") or std.mem.eql(u8, harness, "crush"))) return null;
    const argv = a.alloc([]const u8, count) catch return null;
    if (std.mem.eql(u8, harness, "opencode")) {
        argv[0] = "opencode"; argv[1] = "session"; argv[2] = "delete"; argv[3] = id;
    } else if (std.mem.eql(u8, harness, "kilo")) {
        argv[0] = "kilo"; argv[1] = "session"; argv[2] = "delete"; argv[3] = id;
    } else if (std.mem.eql(u8, harness, "codex")) {
        argv[0] = "codex"; argv[1] = "delete"; argv[2] = id;
    } else if (std.mem.eql(u8, harness, "cline")) {
        argv[0] = "cline"; argv[1] = "history"; argv[2] = "delete"; argv[3] = "--session-id"; argv[4] = id;
    } else if (std.mem.eql(u8, harness, "goose")) {
        argv[0] = "goose"; argv[1] = "session"; argv[2] = "remove"; argv[3] = "--session-id"; argv[4] = id;
    } else if (std.mem.eql(u8, harness, "crush")) {
        argv[0] = "crush"; argv[1] = "session"; argv[2] = "delete"; argv[3] = id;
        if (with_cwd) {
            argv[4] = "--cwd"; argv[5] = cwd;
        }
    }
    return argv;
}

/// Goose can remove many sessions in one call with a regex.
/// The copy-pasteable command that would delete this session via its harness API.
pub fn deleteCommand(a: std.mem.Allocator, session: model.Session, cwd: []const u8) ![]const u8 {
    const argv = apiCommand(a, session.harness, session.id, cwd) orelse return "# no delete API";
    var out: std.ArrayList(u8) = .empty;
    for (argv, 0..) |part, i| {
        if (i > 0) try out.append(a, ' ');
        try out.appendSlice(a, part);
    }
    return out.toOwnedSlice(a);
}

pub fn batchCommand(a: std.mem.Allocator, harness: []const u8, ids: []const []const u8) ?[]const []const u8 {
    if (!std.mem.eql(u8, harness, "goose") or ids.len == 0) return null;
    var pattern: std.ArrayList(u8) = .empty;
    pattern.appendSlice(a, "^(") catch return null;
    for (ids, 0..) |id, i| {
        if (i > 0) pattern.append(a, '|') catch return null;
        pattern.appendSlice(a, id) catch return null;
    }
    pattern.appendSlice(a, ")$") catch return null;
    const argv = a.alloc([]const u8, 4) catch return null;
    argv[0] = "goose"; argv[1] = "session"; argv[2] = "remove"; argv[3] = pattern.toOwnedSlice(a) catch return null;
    return argv;
}

fn runApiConfirm(io: std.Io, argv: []const []const u8, input: []const u8) !void {
    var child = std.process.spawn(io, .{ .argv = argv, .stdin = .pipe, .stdout = .ignore, .stderr = .pipe }) catch |err| switch (err) {
        error.FileNotFound => return error.ApiUnavailable,
        else => return error.ApiFailed,
    };
    child.stdin.?.writeStreamingAll(io, input) catch {};
    child.stdin.?.close(io);
    var errors: std.ArrayList(u8) = .empty;
    var buf: [4096]u8 = undefined;
    var reader = child.stderr.?.reader(io, &buf);
    while (true) {
        var chunk: [4096]u8 = undefined;
        const n = reader.interface.readSliceShort(&chunk) catch break;
        if (n == 0) break;
        errors.appendSlice(std.heap.page_allocator, chunk[0..n]) catch {};
    }
    const term = child.wait(io) catch return error.ApiFailed;
    switch (term) {
        .exited => |code| if (code == 0) return,
        else => {},
    }
    const detail = switch (term) {
        .exited => |code| std.fmt.allocPrint(std.heap.page_allocator, "goose batch exit code: {d}\n", .{code}) catch "goose batch failed\n",
        else => "goose batch terminated\n",
    };
    std.Io.File.stderr().writeStreamingAll(io, detail) catch {};
    std.Io.File.stderr().writeStreamingAll(io, errors.items) catch {};
    return error.ApiFailed;
}

/// Delete several sessions in one API call where the harness supports it.
pub fn removeIds(a: std.mem.Allocator, io: std.Io, harness: []const u8, ids: []const []const u8) !void {
    const argv = batchCommand(a, harness, ids) orelse return error.NoBatchApi;
    const pattern = argv[3];
    const command = std.fmt.allocPrint(a, "printf 'y\\n' | /usr/bin/script -q /dev/null goose session remove --regex '{s}'", .{pattern}) catch return error.ApiFailed;
    return runApi(io, &.{ "/bin/sh", "-c", command });
}

/// Delete one session through its harness CLI/API. No direct DB writes.
pub fn remove(a: std.mem.Allocator, io: std.Io, candidate: Candidate) !void {
    const cwd = projectDir(candidate.session.source_path);
    const argv = apiCommand(a, candidate.session.harness, candidate.session.id, cwd) orelse return error.NoDeleteApi;
    return runApi(io, argv);
}

pub const ExportEntry = struct {
    id: []const u8,
    harness: []const u8,
    title: []const u8,
    stamp: []const u8,
    matched: []const u8,
    cwd: []const u8,
    messages: usize,
    users: usize,
    systems: usize,
    first_prompt_len: usize,
    max_prompt_len: usize,
    json_path: []const u8,
    md_path: []const u8,
};

fn collectExportDir(a: std.mem.Allocator, io: std.Io, root: []const u8, only: []const u8, out: *std.ArrayList(ExportEntry)) !void {
    var dir = std.Io.Dir.cwd().openDir(io, root, .{ .iterate = true }) catch return;
    defer dir.close(io);
    var it = dir.iterate();
    while (it.next(io) catch null) |entry| {
        if (entry.kind != .directory) continue;
        if (only.len > 0 and !std.mem.eql(u8, entry.name, only)) continue;
        try collectJsonDir(a, io, try std.fs.path.join(a, &.{ root, entry.name, "json" }), out);
        try collectJsonDir(a, io, try std.fs.path.join(a, &.{ root, "duplicates", entry.name, "json" }), out);
    }
}

fn collectJsonDir(a: std.mem.Allocator, io: std.Io, path: []const u8, out: *std.ArrayList(ExportEntry)) !void {
    var dir = std.Io.Dir.cwd().openDir(io, path, .{ .iterate = true }) catch return;
    defer dir.close(io);
    var it = dir.iterate();
    while (it.next(io) catch null) |entry| {
        if (entry.kind != .file or !std.mem.endsWith(u8, entry.name, ".json")) continue;
        const json_path = try std.fs.path.join(a, &.{ path, entry.name });
        const bytes = std.Io.Dir.cwd().readFileAlloc(io, json_path, a, @enumFromInt(@as(u64, 16 << 20))) catch continue;
        const parsed = std.json.parseFromSlice(std.json.Value, a, bytes, .{}) catch continue;
        if (parsed.value != .object) continue;
        const info = parsed.value.object.get("session") orelse continue;
        if (info != .object) continue;
        const id = model.jstr(info.object, "id") orelse continue;
        const harness = model.jstr(info.object, "harness") orelse continue;
        const messages_value = parsed.value.object.get("messages") orelse continue;
        var messages: std.ArrayList(model.Message) = .empty;
        normalize.collectMessages(a, messages_value, &messages, 0) catch continue;
        const session = model.Session{
            .id = id,
            .harness = harness,
            .title = model.jstr(info.object, "title") orelse "",
            .stamp = model.jstr(info.object, "stamp") orelse "",
            .source_path = json_path,
            .messages = messages.items,
        };
        const matched = noise.match(a, session) orelse continue;
        const sh = noise.shape(session);
        const json_dir = std.fs.path.dirname(json_path) orelse continue;
        const harness_dir = std.fs.path.dirname(json_dir) orelse continue;
        const md_path = try std.fmt.allocPrint(a, "{s}/{s}.md", .{ harness_dir, std.fs.path.stem(entry.name) });
        try out.append(a, .{
            .id = id,
            .harness = harness,
            .title = session.title,
            .stamp = session.stamp,
            .matched = matched,
            .cwd = session.cwd,
            .messages = sh.messages,
            .users = sh.users,
            .systems = sh.systems,
            .first_prompt_len = sh.first_prompt_len,
            .max_prompt_len = sh.max_prompt_len,
            .json_path = json_path,
            .md_path = md_path,
        });
    }
}

/// Noise sessions present in the export directory (including quarantined copies).
pub fn collectExport(a: std.mem.Allocator, io: std.Io, output: []const u8, only: []const u8) !std.ArrayList(ExportEntry) {
    var out: std.ArrayList(ExportEntry) = .empty;
    errdefer out.deinit(a);
    try collectExportDir(a, io, output, only, &out);
    return out;
}

/// Remove a session's Markdown, JSON and any attachment files from the export.
pub fn removeExport(a: std.mem.Allocator, io: std.Io, entry: ExportEntry) void {
    removeFile(io, entry.json_path) catch {};
    removeFile(io, entry.md_path) catch {};
    const json_dir = std.fs.path.dirname(entry.json_path) orelse return;
    const harness_dir = std.fs.path.dirname(json_dir) orelse return;
    const attachments_dir = std.fs.path.join(a, &.{ harness_dir, "attachments" }) catch return;
    const short = model.shortId(a, entry.id) catch return;
    var dir = std.Io.Dir.cwd().openDir(io, attachments_dir, .{ .iterate = true }) catch return;
    defer dir.close(io);
    var it = dir.iterate();
    while (it.next(io) catch null) |file| {
        if (file.kind != .file or std.mem.indexOf(u8, file.name, short) == null) continue;
        const path = std.fs.path.join(a, &.{ attachments_dir, file.name }) catch continue;
        removeFile(io, path) catch {};
    }
}
