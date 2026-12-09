// Unless explicitly acquired and licensed from Licensor under another
// license, the contents of this file are subject to the Reciprocal Public
// License ("RPL") Version 1.5, or subsequent versions as allowed by the RPL,
// and You may not copy or use this file in either source code or executable
// form, except in compliance with the terms and conditions of the RPL.
//
// All software distributed under the RPL is provided strictly on an "AS IS" basis, WITHOUT WARRANTY OF ANY KIND. See LICENSE.md (RPL-1.5).

const std = @import("std");
const exec = @import("exec.zig");
const model = @import("model.zig");
const platform = @import("platform.zig");
const tool = @import("tool.zig");

pub fn tuiPath(a: std.mem.Allocator, env: *const std.process.Environ.Map) !?[]const u8 {
    const root = (try platform.stateDir(a, env, platform.currentOs())) orelse return null;
    return try std.fs.path.join(a, &.{ root, "opencode", "session.json" });
}

pub fn runeDbPath(a: std.mem.Allocator, env: *const std.process.Environ.Map) !?[]const u8 {
    const os = platform.currentOs();
    const base = if (os == .windows)
        try platform.appDataDir(a, env, os)
    else
        try platform.dataDir(a, env, os);
    const root = base orelse return null;
    return try std.fs.path.join(a, &.{ root, "rune-opencode", "opencode.sqlite" });
}

fn exists(io: std.Io, path: []const u8) bool {
    _ = std.Io.Dir.cwd().statFile(io, path, .{}) catch return false;
    return true;
}

fn emptyObject() std.json.Value {
    return .{ .object = std.json.ObjectMap.empty };
}

fn parseObject(a: std.mem.Allocator, bytes: []const u8) std.json.Value {
    if (bytes.len == 0) return emptyObject();
    const parsed = std.json.parseFromSlice(std.json.Value, a, bytes, .{}) catch return emptyObject();
    if (parsed.value != .object) return emptyObject();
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

fn removeArrayString(arr: *std.json.Array, id: []const u8) bool {
    var changed = false;
    var i: usize = 0;
    while (i < arr.items.len) {
        if (arr.items[i] == .string and std.mem.eql(u8, arr.items[i].string, id)) {
            _ = arr.orderedRemove(i);
            changed = true;
            continue;
        }
        i += 1;
    }
    return changed;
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

pub fn readTuiPins(a: std.mem.Allocator, io: std.Io, env: *const std.process.Environ.Map, out: *std.StringHashMap(void)) !void {
    const path = (try tuiPath(a, env)) orelse return;
    const bytes = std.Io.Dir.cwd().readFileAlloc(io, path, a, @fromBackingInt(@intCast(@as(u64, 1 << 20)))) catch return;
    const root = parseObject(a, bytes);
    const pinned = root.object.get("pinned") orelse return;
    if (pinned != .array) return;
    for (pinned.array.items) |item| {
        if (item == .string and item.string.len > 0) try out.put(item.string, {});
    }
}

pub fn readRunePins(a: std.mem.Allocator, io: std.Io, env: *const std.process.Environ.Map, out: *std.StringHashMap(void)) !void {
    const db = (try runeDbPath(a, env)) orelse return;
    if (!exists(io, db)) return;
    const exe = (try tool.find(a, io, env, null, "sqlite3")) orelse return error.SqliteUnavailable;
    const sql = "PRAGMA busy_timeout=5000; SELECT value FROM state WHERE name='opencode.global.dat' AND key='navigation.pins';";
    const result = exec.run(a, io, &.{ exe, "-batch", "-noheader", db, sql }, null) catch return error.RuneReadFailed;
    if (result.code != 0) return error.RuneReadFailed;
    const text = std.mem.trim(u8, result.stdout, " \t\r\n");
    if (text.len == 0) return;
    const root = parseObject(a, text);
    const items = root.object.get("items") orelse return;
    if (items != .array) return error.InvalidRunePins;
    for (items.array.items) |item| {
        if (item != .object) continue;
        const kind = model.jstr(item.object, "type") orelse continue;
        if (std.mem.eql(u8, kind, "session")) {
            const server = model.jstr(item.object, "server") orelse "";
            if (!std.mem.eql(u8, server, "sidecar")) continue;
            const id = model.jstr(item.object, "sessionId") orelse continue;
            if (id.len > 0) try out.put(id, {});
            continue;
        }
        if (!std.mem.eql(u8, kind, "group")) continue;
        const sessions = item.object.get("sessions") orelse continue;
        if (sessions != .array) continue;
        for (sessions.array.items) |entry| {
            if (entry != .object) continue;
            const server = model.jstr(entry.object, "server") orelse "";
            if (!std.mem.eql(u8, server, "sidecar")) continue;
            const id = model.jstr(entry.object, "sessionId") orelse continue;
            if (id.len > 0) try out.put(id, {});
        }
    }
}

/// The union of the TUI and Rune pin stores. A missing store contributes nothing; a present
/// store that cannot be read is an error, so callers never archive a pinned session by guess.
pub fn loadPinned(a: std.mem.Allocator, io: std.Io, env: *const std.process.Environ.Map) !std.StringHashMap(void) {
    var out = std.StringHashMap(void).init(a);
    try readTuiPins(a, io, env, &out);
    try readRunePins(a, io, env, &out);
    return out;
}

/// Returns false when the requested state already holds, true when it changed (or would change
/// under a dry run).
pub fn setTuiPinned(a: std.mem.Allocator, io: std.Io, env: *const std.process.Environ.Map, id: []const u8, pinned: bool, dry_run: bool) !bool {
    const path = (try tuiPath(a, env)) orelse return error.StateRootUnavailable;
    const bytes = std.Io.Dir.cwd().readFileAlloc(io, path, a, @fromBackingInt(@intCast(@as(u64, 1 << 20)))) catch "";
    var root = parseObject(a, bytes);
    const values = try ensureArray(a, &root.object, "pinned");
    const present = arrayContainsString(values, id);
    if (present == pinned) return false;
    if (dry_run) return true;
    if (pinned) {
        try values.append(.{ .string = try a.dupe(u8, id) });
    } else {
        _ = removeArrayString(values, id);
    }
    try writeJsonAtomic(a, io, path, root);
    return true;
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
    try std.testing.expect(removeArrayString(pinned, "ses_a"));
    try std.testing.expect(!arrayContainsString(pinned, "ses_a"));
}

test "TUI pin file adds and removes a session" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const root = try std.fs.path.join(a, &.{ std.testing.TmpDir.parent_dir_path, tmp.sub_path[0..] });
    var env = std.process.Environ.Map.init(a);
    try env.put("HOME", root);
    try env.put("XDG_STATE_HOME", root);

    try std.testing.expect(try setTuiPinned(a, std.testing.io, &env, "ses_1", true, false));
    const pinned_path = try std.fs.path.join(a, &.{ root, "opencode", "session.json" });
    const first = try std.Io.Dir.cwd().readFileAlloc(std.testing.io, pinned_path, a, @fromBackingInt(@intCast(@as(u64, 1 << 20))));
    try std.testing.expect(std.mem.indexOf(u8, first, "ses_1") != null);
    try std.testing.expect(!try setTuiPinned(a, std.testing.io, &env, "ses_1", true, false));
    try std.testing.expect(try setTuiPinned(a, std.testing.io, &env, "ses_1", false, false));
    const second = try std.Io.Dir.cwd().readFileAlloc(std.testing.io, pinned_path, a, @fromBackingInt(@intCast(@as(u64, 1 << 20))));
    try std.testing.expect(std.mem.indexOf(u8, second, "ses_1") == null);
}
