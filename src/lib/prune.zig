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
const platform = @import("platform.zig");
const readers = @import("readers.zig");
const session_delete = @import("session_delete.zig");
const tool = @import("tool.zig");
const trash = @import("trash.zig");

pub const Candidate = struct {
    session: model.Session,
    matched: []const u8,
};

/// Discover the same sessions the exporter would see, then keep only those the exporter would filter out as agent-detect noise.
/// Both list and delete use this so the reviewed set and the deleted set match.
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

/// OpenCode's harness API only resolves sessions in session_v2; legacy rows in the old session table cannot be deleted and are therefore ignored.
pub fn opencodeV2Ids(a: std.mem.Allocator, io: std.Io, env: *const std.process.Environ.Map) ?std.StringHashMap(void) {
    const os = platform.currentOs();
    const sqlite = (tool.find(a, io, env, null, "sqlite3") catch return null) orelse return null;
    for (readers.sql_specs) |spec| {
        if (!std.mem.eql(u8, spec.harness, "opencode")) continue;
        for (spec.paths) |path| {
            const maybe_db = platform.resolveStorePath(a, env, os, path) catch continue;
            const db = maybe_db orelse continue;
            if (std.Io.Dir.cwd().statFile(io, db, .{})) |_| {} else |_| continue;
            // OpenCode may hold the store while a session runs. Wait for the lock, then retry once if the CLI still fails.
            const sql = "PRAGMA busy_timeout=5000; SELECT id FROM session_v2;";
            const bytes = captureLines(a, io, &.{ sqlite, "-batch", "-noheader", db, sql }) catch
                captureLines(a, io, &.{ sqlite, "-batch", "-noheader", db, sql }) catch return null;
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
    return null;
}

pub fn collect(a: std.mem.Allocator, io: std.Io, env: *const std.process.Environ.Map, only: []const u8, include_sql: bool) !std.ArrayList(Candidate) {
    var sessions: std.ArrayList(model.Session) = .empty;
    errdefer sessions.deinit(a);
    var stats = readers.Stats{};
    try readers.collectFileSessions(a, io, env, &sessions, &stats, only, null, null);
    if (include_sql) try readers.collectSqlSessions(a, io, env, &sessions, &stats, only, null, null);

    var out: std.ArrayList(Candidate) = .empty;
    errdefer out.deinit(a);
    for (sessions.items) |session| {
        if (noise.match(a, session)) |matched| {
            try out.append(a, .{ .session = session, .matched = matched });
        }
    }
    return out;
}

fn removeFile(a: std.mem.Allocator, io: std.Io, env: *const std.process.Environ.Map, path: []const u8) void {
    trash.remove(a, io, env, path) catch {
        std.Io.Dir.cwd().deleteFile(io, path) catch {};
    };
}

/// Directory a harness CLI needs in order to find the session. Crush keeps sessions in project-local stores, so its --cwd must point at the project.
pub fn inspectDir(session: model.Session) []const u8 {
    return session_delete.inspectDir(session);
}

/// A read-only command that displays a local file, for the list output.
/// Windows uses `type`; macOS and Linux use `cat`.
pub fn showPathCommand(a: std.mem.Allocator, path: []const u8) ![]const u8 {
    const reader = if (platform.currentOs() == .windows) "type" else "cat";
    return std.fmt.allocPrint(a, "{s} \"{s}\"", .{ reader, path });
}

/// A read-only command that displays the session, for the list output.
pub fn showCommand(a: std.mem.Allocator, session: model.Session, cwd: []const u8) ![]const u8 {
    const id = session.id;
    if (std.mem.eql(u8, session.harness, "opencode")) return std.fmt.allocPrint(a, "opencode api GET /api/session/{s}", .{id});
    if (std.mem.eql(u8, session.harness, "kilo")) return std.fmt.allocPrint(a, "kilo export {s}", .{id});
    if (std.mem.eql(u8, session.harness, "crush")) return std.fmt.allocPrint(a, "crush session show {s} --cwd \"{s}\"", .{ id, cwd });
    for (readers.file_specs) |spec| {
        if (std.mem.eql(u8, spec.harness, session.harness)) return showPathCommand(a, session.source_path);
    }
    return std.fmt.allocPrint(a, "# no show API for {s}", .{session.harness});
}

/// The exact CLI invocation used to delete one harness session, or null when that harness has no supported delete API. Pure so it can be tested.
pub fn apiCommand(a: std.mem.Allocator, harness: []const u8, id: []const u8, cwd: []const u8) ?[]const []const u8 {
    return session_delete.apiCommand(a, harness, id, cwd);
}

/// The copy-pasteable command that would delete this session via its harness API.
pub fn deleteCommand(a: std.mem.Allocator, session: model.Session, cwd: []const u8) ![]const u8 {
    return session_delete.commandLabel(a, session, cwd);
}

/// Delete one session through its harness CLI/API. No direct DB writes.
pub fn remove(a: std.mem.Allocator, io: std.Io, env: *const std.process.Environ.Map, candidate: Candidate) !void {
    const cwd = session_delete.inspectDir(candidate.session);
    return session_delete.remove(a, io, env, candidate.session, cwd);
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

/// Read the exported message shape directly so update/context flags survive;
/// generic harness normalization would discard them and over-count updates as responses.
fn exportMessages(a: std.mem.Allocator, value: std.json.Value) ![]model.Message {
    if (value != .array) return &.{};
    var out: std.ArrayList(model.Message) = .empty;
    for (value.array.items) |item| {
        if (item != .object) continue;
        const obj = item.object;
        const role = model.jstr(obj, "role") orelse continue;
        if (!std.mem.eql(u8, role, "user") and !std.mem.eql(u8, role, "assistant")) continue;
        const content = model.jstr(obj, "content") orelse continue;
        const kind: model.MessageKind = if (model.jstr(obj, "kind")) |raw| (if (std.mem.eql(u8, raw, "summary")) .summary else .text) else .text;
        try out.append(a, .{
            .id = model.jstr(obj, "id") orelse "",
            .kind = kind,
            .role = role,
            .content = content,
            .time = model.jstr(obj, "time") orelse "",
            .provider = model.jstr(obj, "provider") orelse "",
            .model = model.jstr(obj, "model") orelse "",
            .update = if (obj.get("update")) |flag| flag == .bool and flag.bool else false,
            .context = if (obj.get("context")) |flag| flag == .bool and flag.bool else false,
        });
    }
    return out.toOwnedSlice(a);
}

fn collectJsonDir(a: std.mem.Allocator, io: std.Io, path: []const u8, out: *std.ArrayList(ExportEntry)) !void {
    var dir = std.Io.Dir.cwd().openDir(io, path, .{ .iterate = true }) catch return;
    defer dir.close(io);
    var it = dir.iterate();
    while (it.next(io) catch null) |entry| {
        if (entry.kind != .file or !std.mem.endsWith(u8, entry.name, ".json")) continue;
        const json_path = try std.fs.path.join(a, &.{ path, entry.name });
        const bytes = std.Io.Dir.cwd().readFileAlloc(io, json_path, a, @fromBackingInt(@intCast(@as(u64, 16 << 20)))) catch continue;
        const parsed = std.json.parseFromSlice(std.json.Value, a, bytes, .{}) catch continue;
        if (parsed.value != .object) continue;
        const info = parsed.value.object.get("session") orelse continue;
        if (info != .object) continue;
        const id = model.jstr(info.object, "id") orelse continue;
        const harness = model.jstr(info.object, "harness") orelse continue;
        const messages_value = parsed.value.object.get("messages") orelse continue;
        const messages = try exportMessages(a, messages_value);
        const session = model.Session{
            .id = id,
            .harness = harness,
            .title = model.jstr(info.object, "title") orelse "",
            .stamp = model.jstr(info.object, "stamp") orelse "",
            .source_path = json_path,
            .messages = messages,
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
pub fn removeExport(a: std.mem.Allocator, io: std.Io, env: *const std.process.Environ.Map, entry: ExportEntry) void {
    removeFile(a, io, env, entry.json_path);
    removeFile(a, io, env, entry.md_path);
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
        removeFile(a, io, env, path);
    }
}
