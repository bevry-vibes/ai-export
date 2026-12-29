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

fn exists(io: std.Io, path: []const u8) bool {
    _ = std.Io.Dir.cwd().statFile(io, path, .{}) catch return false;
    return true;
}

fn addUniqueRoot(a: std.mem.Allocator, os: platform.Os, roots: *std.ArrayList([]const u8), candidate: []const u8) !void {
    for (roots.items) |root| {
        if (platform.pathEqual(a, os, root, candidate)) return;
    }
    try roots.append(a, candidate);
}

/// Every OpenCode desktop client database that can hold `navigation.pins`:
/// - the legacy Electron desktop (`ai.opencode.desktop*/drafts.sqlite`, including dev/beta/PR profiles),
/// - Rune desktop (`rune-opencode.* / opencode.sqlite`, including the stable/beta/PR channel suffixes and the unsuffixed legacy name).
/// The desktop apps keep separate client state, so the pinned set is the union across all stores present on this machine.
pub fn desktopDbPaths(a: std.mem.Allocator, io: std.Io, env: *const std.process.Environ.Map) ![]const []const u8 {
    const os = platform.currentOs();
    var roots: std.ArrayList([]const u8) = .empty;
    if (try platform.appDataDir(a, env, os)) |root| try addUniqueRoot(a, os, &roots, root);
    if (try platform.dataDir(a, env, os)) |root| try addUniqueRoot(a, os, &roots, root);

    var out: std.ArrayList([]const u8) = .empty;
    var seen = std.StringHashMap(void).init(a);
    for (roots.items) |root| {
        var dir = std.Io.Dir.cwd().openDir(io, root, .{ .iterate = true }) catch continue;
        defer dir.close(io);
        var it = dir.iterate();
        while (it.next(io) catch null) |entry| {
            const name = entry.name;
            const rune_store = std.mem.eql(u8, name, "rune-opencode") or std.mem.startsWith(u8, name, "rune-opencode.");
            const legacy_store = std.mem.eql(u8, name, "ai.opencode.desktop") or std.mem.startsWith(u8, name, "ai.opencode.desktop.");
            if (!rune_store and !legacy_store) continue;
            const file_name = if (rune_store) "opencode.sqlite" else "drafts.sqlite";
            const candidate = try std.fs.path.join(a, &.{ root, name, file_name });
            if (!exists(io, candidate)) continue;
            if (seen.contains(candidate)) continue;
            try seen.put(candidate, {});
            try out.append(a, candidate);
        }
    }
    std.mem.sort([]const u8, out.items, {}, struct {
        fn lessThan(_: void, left: []const u8, right: []const u8) bool {
            return std.mem.lessThan(u8, left, right);
        }
    }.lessThan);
    return out.toOwnedSlice(a);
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

fn readPinsQuery(a: std.mem.Allocator, io: std.Io, env: *const std.process.Environ.Map, db: []const u8) ![]const u8 {
    const exe = (try tool.find(a, io, env, null, "sqlite3")) orelse return error.SqliteUnavailable;
    const sql = "SELECT value FROM state WHERE name='opencode.global.dat' AND key='navigation.pins';";
    const result = exec.run(a, io, &.{ exe, "-batch", "-noheader", "-cmd", ".timeout 1000", db, sql }, null) catch return error.RuneReadFailed;
    if (result.code != 0) return error.RuneReadFailed;
    return std.mem.trim(u8, result.stdout, " \t\r\n");
}

fn copyFileRequired(a: std.mem.Allocator, io: std.Io, src: []const u8, dst: []const u8) !void {
    const bytes = std.Io.Dir.cwd().readFileAlloc(io, src, a, @fromBackingInt(@intCast(@as(u64, 256 << 20)))) catch return error.RuneReadFailed;
    std.Io.Dir.cwd().writeFile(io, .{ .sub_path = dst, .data = bytes }) catch return error.RuneReadFailed;
}

fn copyFileOptional(a: std.mem.Allocator, io: std.Io, src: []const u8, dst: []const u8) !void {
    if (!exists(io, src)) return;
    const bytes = std.Io.Dir.cwd().readFileAlloc(io, src, a, @fromBackingInt(@intCast(@as(u64, 256 << 20)))) catch return error.RuneReadFailed;
    std.Io.Dir.cwd().writeFile(io, .{ .sub_path = dst, .data = bytes }) catch return error.RuneReadFailed;
}

fn copyStoreToTemp(a: std.mem.Allocator, io: std.Io, db: []const u8, tmp_db: []const u8) !void {
    try copyFileRequired(a, io, db, tmp_db);
    const wal_src = try std.fmt.allocPrint(a, "{s}-wal", .{db});
    const wal_dst = try std.fmt.allocPrint(a, "{s}-wal", .{tmp_db});
    try copyFileOptional(a, io, wal_src, wal_dst);
    const journal_src = try std.fmt.allocPrint(a, "{s}-journal", .{db});
    const journal_dst = try std.fmt.allocPrint(a, "{s}-journal", .{tmp_db});
    try copyFileOptional(a, io, journal_src, journal_dst);
}

/// Rune holds an exclusive SQLite lock while running, so a direct read can fail with "database is locked".
/// Fall back to a temporary snapshot of the database and its WAL/journal sidecars, which SQLite can recover read-only.
fn readPinsText(a: std.mem.Allocator, io: std.Io, env: *const std.process.Environ.Map, db: []const u8) ![]const u8 {
    const live = readPinsQuery(a, io, env, db) catch |err| switch (err) {
        error.SqliteUnavailable => return err,
        else => null,
    };
    if (live) |text| return text;

    const tmp_root = env.get("TMPDIR") orelse env.get("TEMP") orelse env.get("TMP") orelse "/tmp";
    var attempt: usize = 0;
    while (attempt < 3) : (attempt += 1) {
        const stamp = std.Io.Clock.Timestamp.now(io, .real).raw.nanoseconds + attempt;
        const tmp_db = try std.fmt.allocPrint(a, "{s}/ai-export-pins-{d}.sqlite", .{ tmp_root, stamp });
        const tmp_wal = try std.fmt.allocPrint(a, "{s}-wal", .{tmp_db});
        const tmp_journal = try std.fmt.allocPrint(a, "{s}-journal", .{tmp_db});
        const tmp_shm = try std.fmt.allocPrint(a, "{s}-shm", .{tmp_db});
        defer {
            std.Io.Dir.cwd().deleteFile(io, tmp_db) catch {};
            std.Io.Dir.cwd().deleteFile(io, tmp_wal) catch {};
            std.Io.Dir.cwd().deleteFile(io, tmp_journal) catch {};
            std.Io.Dir.cwd().deleteFile(io, tmp_shm) catch {};
        }
        copyStoreToTemp(a, io, db, tmp_db) catch continue;
        const copied = readPinsQuery(a, io, env, tmp_db) catch |err| switch (err) {
            error.SqliteUnavailable => return err,
            else => continue,
        };
        return copied;
    }
    return error.RuneReadFailed;
}

fn appendPinItems(a: std.mem.Allocator, text: []const u8, out: *std.StringHashMap(void)) !void {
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

pub fn readRunePins(a: std.mem.Allocator, io: std.Io, env: *const std.process.Environ.Map, out: *std.StringHashMap(void)) !void {
    const dbs = try desktopDbPaths(a, io, env);
    for (dbs) |db| {
        const text = try readPinsText(a, io, env, db);
        try appendPinItems(a, text, out);
    }
}

/// The union of the TUI, legacy Electron desktop, and Rune pin stores. A missing store contributes nothing; a present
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
    const root = try std.Io.Dir.cwd().realPathFileAlloc(std.testing.io, try std.fs.path.join(a, &.{ std.testing.TmpDir.parent_dir_path, tmp.sub_path[0..] }), a);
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

test "desktop pin stores cover legacy Electron profiles and Rune channel directories" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const root = try std.Io.Dir.cwd().realPathFileAlloc(std.testing.io, try std.fs.path.join(a, &.{ std.testing.TmpDir.parent_dir_path, tmp.sub_path[0..] }), a);
    var env = std.process.Environ.Map.init(a);
    try env.put("HOME", root);
    try env.put("USERPROFILE", root);
    try env.put("XDG_DATA_HOME", root);
    try env.put("XDG_CONFIG_HOME", root);
    try env.put("APPDATA", root);
    try env.put("LOCALAPPDATA", root);

    const store_root = (try platform.dataDir(a, &env, platform.currentOs())).?;
    const stores = [_][2][]const u8{
        .{ "rune-opencode", "opencode.sqlite" },
        .{ "rune-opencode.stable", "opencode.sqlite" },
        .{ "rune-opencode.beta", "opencode.sqlite" },
        .{ "rune-opencode.pr-123", "opencode.sqlite" },
        .{ "ai.opencode.desktop", "drafts.sqlite" },
        .{ "ai.opencode.desktop.dev", "drafts.sqlite" },
    };
    var expected: std.ArrayList([]const u8) = .empty;
    for (stores) |parts| {
        const dir = try std.fs.path.join(a, &.{ store_root, parts[0] });
        try std.Io.Dir.cwd().createDirPath(std.testing.io, dir);
        const path = try std.fs.path.join(a, &.{ store_root, parts[0], parts[1] });
        try std.Io.Dir.cwd().writeFile(std.testing.io, .{ .sub_path = path, .data = "store" });
        try expected.append(a, path);
    }
    // A directory with the matching prefix but no store file is ignored.
    const unrelated = try std.fs.path.join(a, &.{ store_root, "rune-opencode.other" });
    try std.Io.Dir.cwd().createDirPath(std.testing.io, unrelated);

    const found = try desktopDbPaths(a, std.testing.io, &env);
    try std.testing.expectEqual(expected.items.len, found.len);
    for (expected.items) |want| {
        var present = false;
        for (found) |got| {
            if (std.mem.eql(u8, got, want)) present = true;
        }
        try std.testing.expect(present);
    }
}

test "desktop pin stores union legacy Electron and Rune pins" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const root = try std.Io.Dir.cwd().realPathFileAlloc(std.testing.io, try std.fs.path.join(a, &.{ std.testing.TmpDir.parent_dir_path, tmp.sub_path[0..] }), a);
    var env = std.process.Environ.Map.init(a);
    try env.put("HOME", root);
    try env.put("USERPROFILE", root);
    try env.put("XDG_DATA_HOME", root);
    try env.put("XDG_CONFIG_HOME", root);
    try env.put("APPDATA", root);
    try env.put("LOCALAPPDATA", root);
    try env.put("TEMP", root);
    try env.put("TMP", root);
    try env.put("TMPDIR", root);

    const store_root = (try platform.dataDir(a, &env, platform.currentOs())).?;
    const legacy_dir = try std.fs.path.join(a, &.{ store_root, "ai.opencode.desktop" });
    try std.Io.Dir.cwd().createDirPath(std.testing.io, legacy_dir);
    const legacy_db = try std.fs.path.join(a, &.{ store_root, "ai.opencode.desktop", "drafts.sqlite" });
    const rune_dir = try std.fs.path.join(a, &.{ store_root, "rune-opencode.stable" });
    try std.Io.Dir.cwd().createDirPath(std.testing.io, rune_dir);
    const rune_db = try std.fs.path.join(a, &.{ store_root, "rune-opencode.stable", "opencode.sqlite" });

    const schema =
        \\CREATE TABLE state (name TEXT NOT NULL, key TEXT NOT NULL, value TEXT NOT NULL, updated_at INTEGER NOT NULL, PRIMARY KEY (name, key));
        \\INSERT INTO state VALUES ('opencode.global.dat','navigation.pins',
    ;
    const legacy_sql = try std.fmt.allocPrint(a,
        \\{s}'{{"items":[{{"type":"session","server":"sidecar","sessionId":"ses_legacy"}},{{"type":"group","id":"g","name":"G","color":"red","sessions":[{{"server":"sidecar","sessionId":"ses_group"}},{{"server":"other","sessionId":"ses_ignored"}}]}}],"collapsed":{{}}}}',0);
        \\INSERT INTO state VALUES ('opencode.global.dat','prompt-history.v1','{{}}',0);
    , .{schema});
    const rune_sql = try std.fmt.allocPrint(a,
        \\{s}'{{"items":[{{"type":"session","server":"sidecar","sessionId":"ses_rune"}}],"collapsed":{{}}}}',0);
        \\INSERT INTO state VALUES ('opencode.global.dat','prompt-history.v1','{{}}',0);
    , .{schema});

    for ([_]struct { db: []const u8, sql: []const u8 }{
        .{ .db = legacy_db, .sql = legacy_sql },
        .{ .db = rune_db, .sql = rune_sql },
    }) |item| {
        const created = exec.run(a, std.testing.io, &.{ "sqlite3", item.db, item.sql }, null) catch |err| switch (err) {
            error.FileNotFound => return error.SkipZigTest,
            else => return err,
        };
        if (created.code != 0) return error.SkipZigTest;
    }

    const pinned = loadPinned(a, std.testing.io, &env) catch |err| switch (err) {
        error.SqliteUnavailable => return error.SkipZigTest,
        else => return err,
    };
    try std.testing.expect(pinned.contains("ses_legacy"));
    try std.testing.expect(pinned.contains("ses_group"));
    try std.testing.expect(pinned.contains("ses_rune"));
    try std.testing.expect(!pinned.contains("ses_ignored"));
}
