// Unless explicitly acquired and licensed from Licensor under another
// license, the contents of this file are subject to the Reciprocal Public
// License ("RPL") Version 1.5, or subsequent versions as allowed by the RPL,
// and You may not copy or use this file in either source code or executable
// form, except in compliance with the terms and conditions of the RPL.
//
// All software distributed under the RPL is provided strictly on an "AS IS" basis, WITHOUT WARRANTY OF ANY KIND. See LICENSE.md (RPL-1.5).

//! OpenCode Desktop (Rune) client state: closing and unclosing session tabs and
//! clearing Desktop Hide marks. The Desktop app keeps these in its own SQLite
//! `state` table:
//! - `opencode.window.<id>.dat` rows `tabs`, `tabs.info`, `tabs.closed`,
//!   `tabs.recent`, `lastActiveUrl` (the same shape as Desktop's window file)
//! - `opencode.global.dat` row `session.preferences` (`hidden`, `muted`,
//!   `hiddenUntilReply`, `hiddenUntil`). Mute is separate and never touched here.
//!
//! Rune keeps the database under an exclusive SQLite lock while it runs, so
//! writes fail with `error.DesktopLocked` unless Desktop has been quit. Reads
//! (listings and dry runs) fall back to a temporary snapshot of the database
//! and its WAL/journal sidecars, as the pin reader does.

const std = @import("std");
const exec = @import("exec.zig");
const model = @import("model.zig");
const pin_state = @import("pin_state.zig");
const platform = @import("platform.zig");
const tool = @import("tool.zig");

pub const GLOBAL = "opencode.global.dat";
pub const PREFERENCES_KEY = "session.preferences";
pub const WINDOW_PREFIX = "opencode.window.";
pub const WINDOW_SUFFIX = ".dat";
pub const CLOSED_LIMIT: usize = 100;
const SIDECAR = "sidecar";
const SIDECAR_B64 = "c2lkZWNhcg"; // URL-safe base64 of "sidecar"
const SESSION_KEY_PREFIX = SIDECAR ++ "\x00";

pub const Change = struct {
    changed: bool = false,
    tab: bool = false,
    hidden: bool = false,
};

const Row = struct {
    name: []const u8,
    key: []const u8,
    value: []const u8,
};

const Update = struct {
    name: []const u8,
    key: []const u8,
    value: []const u8,
};

pub const WindowUpdate = struct {
    tabs: ?[]const u8 = null,
    info: ?[]const u8 = null,
    closed: ?[]const u8 = null,
    recent: ?[]const u8 = null,
    last_url: ?[]const u8 = null,
    changed: bool = false,
    restored: bool = false,
    already_open: bool = false,
};

/// Rune desktop databases (`rune-opencode*/opencode.sqlite`), not the legacy
/// Electron `drafts.sqlite` stores.
pub fn runeDbPaths(a: std.mem.Allocator, io: std.Io, env: *const std.process.Environ.Map) ![]const []const u8 {
    const dbs = try pin_state.desktopDbPaths(a, io, env);
    var out: std.ArrayList([]const u8) = .empty;
    for (dbs) |db| {
        if (std.mem.eql(u8, std.fs.path.basename(db), "opencode.sqlite")) try out.append(a, db);
    }
    return out.toOwnedSlice(a);
}

/// Close every open tab for session `id` in the Rune desktop windows: remove
/// matching session tabs from `tabs`, move them into `tabs.closed` (newest at
/// the end, deduplicated by session, capped at 100), mirroring Desktop's Close
/// tab. The session is not hidden and mute is not touched.
pub fn closeSession(
    a: std.mem.Allocator,
    io: std.Io,
    env: *const std.process.Environ.Map,
    id: []const u8,
    title: []const u8,
    directory: []const u8,
    prompted: bool,
    dry_run: bool,
) !Change {
    const dbs = try runeDbPaths(a, io, env);
    if (dbs.len == 0) return error.DesktopStateMissing;
    var result = Change{};
    var updates: std.ArrayList(Update) = .empty;
    for (dbs) |db| {
        updates.clearRetainingCapacity();
        const rows = try readRows(a, io, env, db, dry_run);
        const names = try windowNames(a, rows);
        for (names) |name| {
            const wu = try closeWindowJson(
                a,
                rowValue(rows, name, "tabs"),
                rowValue(rows, name, "tabs.info"),
                rowValue(rows, name, "tabs.closed"),
                rowValue(rows, name, "tabs.recent"),
                rowValue(rows, name, "lastActiveUrl"),
                id,
                title,
                directory,
                prompted,
            );
            if (!wu.changed) continue;
            result.changed = true;
            result.tab = true;
            try appendWindowUpdates(a, &updates, name, wu);
        }
        if (!dry_run and updates.items.len > 0) try writeRows(a, io, env, db, updates.items);
    }
    return result;
}

/// Reverse Close tab: restore the newest `tabs.closed` entry for session `id`
/// in each Rune desktop window that has one (at its saved index, putting it in
/// `tabs.info`, and making it the recent/active page), and clear all Desktop
/// Hide marks (`hidden`, `hiddenUntilReply`, `hiddenUntil`) so the session is
/// visible in the Recent sidebar again. Mute is left untouched.
pub fn uncloseSession(
    a: std.mem.Allocator,
    io: std.Io,
    env: *const std.process.Environ.Map,
    id: []const u8,
    title: []const u8,
    directory: []const u8,
    dry_run: bool,
) !Change {
    const dbs = try runeDbPaths(a, io, env);
    if (dbs.len == 0) return error.DesktopStateMissing;
    var result = Change{};
    var updates: std.ArrayList(Update) = .empty;
    for (dbs) |db| {
        updates.clearRetainingCapacity();
        const rows = try readRows(a, io, env, db, dry_run);
        const names = try windowNames(a, rows);
        for (names) |name| {
            const wu = try uncloseWindowJson(
                a,
                rowValue(rows, name, "tabs"),
                rowValue(rows, name, "tabs.info"),
                rowValue(rows, name, "tabs.closed"),
                rowValue(rows, name, "tabs.recent"),
                rowValue(rows, name, "lastActiveUrl"),
                id,
                title,
                directory,
            );
            if (!wu.changed) continue;
            result.changed = true;
            result.tab = true;
            try appendWindowUpdates(a, &updates, name, wu);
        }
        if (try unhidePreferencesJson(a, rowValue(rows, GLOBAL, PREFERENCES_KEY), id)) |value| {
            result.changed = true;
            result.hidden = true;
            try updates.append(a, .{ .name = GLOBAL, .key = PREFERENCES_KEY, .value = value });
        }
        if (!dry_run and updates.items.len > 0) try writeRows(a, io, env, db, updates.items);
    }
    return result;
}

/// Session ids that are closed or hidden in the local OpenCode Desktop state:
/// entries in any window's `tabs.closed` (unless the session is open somewhere)
/// plus any session with a Desktop Hide mark. Mute is ignored. A missing
/// desktop database contributes nothing; an existing unreadable one is an error.
pub fn closedSessionIds(a: std.mem.Allocator, io: std.Io, env: *const std.process.Environ.Map) !std.StringHashMap(void) {
    var out = std.StringHashMap(void).init(a);
    const dbs = try runeDbPaths(a, io, env);
    if (dbs.len == 0) return out;
    var closed_tabs = std.StringHashMap(void).init(a);
    var open = std.StringHashMap(void).init(a);
    for (dbs) |db| {
        const rows = try readRows(a, io, env, db, true);
        for (rows) |row| {
            if (std.mem.eql(u8, row.name, GLOBAL) and std.mem.eql(u8, row.key, PREFERENCES_KEY)) {
                try collectHiddenIds(a, row.value, &out);
                continue;
            }
            if (!isWindowName(row.name)) continue;
            if (std.mem.eql(u8, row.key, "tabs")) {
                try collectSessionIdsFromTabs(a, row.value, &open);
            } else if (std.mem.eql(u8, row.key, "tabs.closed")) {
                try collectSessionIdsFromClosed(a, row.value, &closed_tabs);
            }
        }
    }
    var it = closed_tabs.keyIterator();
    while (it.next()) |id_ptr| {
        if (!open.contains(id_ptr.*)) try out.put(id_ptr.*, {});
    }
    return out;
}

fn appendWindowUpdates(a: std.mem.Allocator, updates: *std.ArrayList(Update), name: []const u8, wu: WindowUpdate) !void {
    if (wu.tabs) |v| try updates.append(a, .{ .name = name, .key = "tabs", .value = v });
    if (wu.info) |v| try updates.append(a, .{ .name = name, .key = "tabs.info", .value = v });
    if (wu.closed) |v| try updates.append(a, .{ .name = name, .key = "tabs.closed", .value = v });
    if (wu.recent) |v| try updates.append(a, .{ .name = name, .key = "tabs.recent", .value = v });
    if (wu.last_url) |v| try updates.append(a, .{ .name = name, .key = "lastActiveUrl", .value = v });
}

fn isWindowName(name: []const u8) bool {
    return std.mem.startsWith(u8, name, WINDOW_PREFIX) and std.mem.endsWith(u8, name, WINDOW_SUFFIX);
}

fn rowValue(rows: []const Row, name: []const u8, key: []const u8) ?[]const u8 {
    for (rows) |row| {
        if (std.mem.eql(u8, row.name, name) and std.mem.eql(u8, row.key, key)) return row.value;
    }
    return null;
}

fn windowNames(a: std.mem.Allocator, rows: []const Row) ![]const []const u8 {
    var seen = std.StringHashMap(void).init(a);
    var out: std.ArrayList([]const u8) = .empty;
    for (rows) |row| {
        if (!isWindowName(row.name)) continue;
        if (seen.contains(row.name)) continue;
        try seen.put(row.name, {});
        try out.append(a, row.name);
    }
    return out.toOwnedSlice(a);
}

// ---------------------------------------------------------------- JSON helpers

fn parseValue(a: std.mem.Allocator, raw: []const u8) !std.json.Value {
    const parsed = std.json.parseFromSlice(std.json.Value, a, raw, .{}) catch return error.InvalidDesktopState;
    return parsed.value;
}

fn stringifyValue(a: std.mem.Allocator, value: std.json.Value) ![]const u8 {
    return std.json.Stringify.valueAlloc(a, value, .{});
}

fn sessionTabKey(a: std.mem.Allocator, id: []const u8) ![]const u8 {
    return std.fmt.allocPrint(a, "{s}\n/server/{s}/session/{s}", .{ SIDECAR, SIDECAR_B64, id });
}

fn sessionHref(a: std.mem.Allocator, id: []const u8) ![]const u8 {
    return std.fmt.allocPrint(a, "/server/{s}/session/{s}", .{ SIDECAR_B64, id });
}

fn sessionPreferenceKey(a: std.mem.Allocator, id: []const u8) ![]const u8 {
    return std.fmt.allocPrint(a, "{s}{s}", .{ SESSION_KEY_PREFIX, id });
}

fn isSidecarSessionTab(v: std.json.Value, id: ?[]const u8) bool {
    if (v != .object) return false;
    const kind = v.object.get("type") orelse return false;
    if (kind != .string or !std.mem.eql(u8, kind.string, "session")) return false;
    const server = v.object.get("server") orelse return false;
    if (server != .string or !std.mem.eql(u8, server.string, SIDECAR)) return false;
    const sid = v.object.get("sessionId") orelse return false;
    if (sid != .string or sid.string.len == 0) return false;
    if (id) |want| return std.mem.eql(u8, sid.string, want);
    return true;
}

fn closedEntryMatches(v: std.json.Value, id: []const u8) bool {
    if (v != .object) return false;
    const tab = v.object.get("tab") orelse return false;
    return isSidecarSessionTab(tab, id);
}

fn copyObjectTo(a: std.mem.Allocator, src: std.json.ObjectMap, dst: *std.json.ObjectMap) !void {
    var it = src.iterator();
    while (it.next()) |entry| {
        try dst.put(a, entry.key_ptr.*, entry.value_ptr.*);
    }
}

fn tabKeyOf(a: std.mem.Allocator, tab: std.json.Value) !?[]const u8 {
    if (tab != .object) return null;
    const kind = tab.object.get("type") orelse return null;
    if (kind != .string) return null;
    if (std.mem.eql(u8, kind.string, "session")) {
        const server = tab.object.get("server") orelse return null;
        const id = tab.object.get("sessionId") orelse return null;
        if (server != .string or id != .string) return null;
        const b64 = try base64UrlEncode(a, server.string);
        return try std.fmt.allocPrint(a, "{s}\n/server/{s}/session/{s}", .{ server.string, b64, id.string });
    }
    if (std.mem.eql(u8, kind.string, "draft")) {
        const id = tab.object.get("draftID") orelse return null;
        if (id != .string) return null;
        return try std.fmt.allocPrint(a, "draft:{s}", .{id.string});
    }
    return null;
}

fn tabHrefOf(a: std.mem.Allocator, tab: std.json.Value) !?[]const u8 {
    if (tab != .object) return null;
    const kind = tab.object.get("type") orelse return null;
    if (kind != .string) return null;
    if (std.mem.eql(u8, kind.string, "session")) {
        const server = tab.object.get("server") orelse return null;
        const id = tab.object.get("sessionId") orelse return null;
        if (server != .string or id != .string) return null;
        const b64 = try base64UrlEncode(a, server.string);
        return try std.fmt.allocPrint(a, "/server/{s}/session/{s}", .{ b64, id.string });
    }
    if (std.mem.eql(u8, kind.string, "draft")) {
        const id = tab.object.get("draftID") orelse return null;
        if (id != .string) return null;
        return try std.fmt.allocPrint(a, "/new-session?draftId={s}", .{id.string});
    }
    return null;
}

fn base64UrlEncode(a: std.mem.Allocator, input: []const u8) ![]const u8 {
    const alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_";
    var out: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    while (i < input.len) : (i += 3) {
        const chunk = input[i..@min(i + 3, input.len)];
        const n: u32 = (@as(u32, chunk[0]) << 16) | (@as(u32, if (chunk.len > 1) chunk[1] else 0) << 8) | @as(u32, if (chunk.len > 2) chunk[2] else 0);
        for (0..chunk.len + 1) |k| {
            const shift: u5 = @intCast(18 - 6 * k);
            try out.append(a, alphabet[(n >> shift) & 63]);
        }
    }
    return out.toOwnedSlice(a);
}

// ------------------------------------------------------------- window logic

pub fn closeWindowJson(
    a: std.mem.Allocator,
    tabs_raw: ?[]const u8,
    info_raw: ?[]const u8,
    closed_raw: ?[]const u8,
    recent_raw: ?[]const u8,
    url_raw: ?[]const u8,
    id: []const u8,
    title: []const u8,
    directory: []const u8,
    prompted: bool,
) !WindowUpdate {
    const tabs_raw_value = tabs_raw orelse return .{};
    var tabs_val = try parseValue(a, tabs_raw_value);
    if (tabs_val != .array) return .{};
    var info_val: std.json.Value = if (info_raw) |raw| try parseValue(a, raw) else .{ .object = std.json.ObjectMap.empty };
    if (info_val != .object) info_val = .{ .object = std.json.ObjectMap.empty };
    var closed_val: std.json.Value = if (closed_raw) |raw| try parseValue(a, raw) else .{ .array = std.json.Array.init(a) };
    if (closed_val != .array) closed_val = .{ .array = std.json.Array.init(a) };
    var recent_val: ?std.json.Value = if (recent_raw) |raw| try parseValue(a, raw) else null;
    var url_val: ?std.json.Value = if (url_raw) |raw| try parseValue(a, raw) else null;

    var matches: std.ArrayList(usize) = .empty;
    for (tabs_val.array.items, 0..) |item, idx| {
        if (isSidecarSessionTab(item, id)) try matches.append(a, idx);
    }
    if (matches.items.len == 0) return .{};

    const key = try sessionTabKey(a, id);
    const href = try sessionHref(a, id);
    const existing_info: ?std.json.Value = info_val.object.get(key);

    var new_closed = std.json.Array.init(a);
    for (closed_val.array.items) |entry| {
        if (!closedEntryMatches(entry, id)) try new_closed.append(entry);
    }

    var new_tabs = std.json.Array.init(a);
    var match_pos: usize = 0;
    const first_removed: usize = matches.items[0];
    for (tabs_val.array.items, 0..) |item, idx| {
        if (match_pos < matches.items.len and matches.items[match_pos] == idx) {
            var info_obj = std.json.ObjectMap.empty;
            if (existing_info) |ev| {
                if (ev == .object) try copyObjectTo(a, ev.object, &info_obj);
            }
            if (!info_obj.contains("title") and title.len > 0) try info_obj.put(a, "title", .{ .string = try a.dupe(u8, title) });
            if (!info_obj.contains("directory") and directory.len > 0) try info_obj.put(a, "directory", .{ .string = try a.dupe(u8, directory) });
            if (prompted) {
                try info_obj.put(a, "prompted", .{ .bool = true });
            } else {
                _ = info_obj.swapRemove("prompted");
            }
            var entry_obj = std.json.ObjectMap.empty;
            try entry_obj.put(a, "tab", item);
            try entry_obj.put(a, "index", .{ .integer = @intCast(idx) });
            if (info_obj.count() > 0) try entry_obj.put(a, "info", .{ .object = info_obj });
            try new_closed.append(.{ .object = entry_obj });
            match_pos += 1;
            continue;
        }
        try new_tabs.append(item);
    }

    if (new_closed.items.len > CLOSED_LIMIT) {
        var capped = std.json.Array.init(a);
        try capped.appendSlice(new_closed.items[new_closed.items.len - CLOSED_LIMIT ..]);
        new_closed = capped;
    }
    _ = info_val.object.swapRemove(key);

    var recent_matched = false;
    if (recent_val) |rv| {
        if (rv == .object) {
            if (rv.object.get("key")) |kv| {
                if (kv == .string and std.mem.eql(u8, kv.string, key)) recent_matched = true;
            }
        }
    }
    var url_matched = false;
    if (url_val) |uv| {
        if (uv == .string and std.mem.eql(u8, uv.string, href)) url_matched = true;
    }
    var update_recent = false;
    var update_url = false;
    if (recent_matched or url_matched) {
        if (new_tabs.items.len > 0) {
            const next_idx = @min(first_removed, new_tabs.items.len - 1);
            const next_tab = new_tabs.items[next_idx];
            if (try tabKeyOf(a, next_tab)) |nk| {
                var robj = std.json.ObjectMap.empty;
                try robj.put(a, "key", .{ .string = nk });
                recent_val = .{ .object = robj };
                update_recent = true;
            }
            if (try tabHrefOf(a, next_tab)) |nh| {
                url_val = .{ .string = nh };
                update_url = true;
            }
        } else {
            if (recent_matched) {
                recent_val = .null;
                update_recent = true;
            }
            if (url_matched) {
                url_val = .{ .string = try a.dupe(u8, "/") };
                update_url = true;
            }
        }
    }

    tabs_val.array = new_tabs;
    closed_val.array = new_closed;
    return .{
        .tabs = try stringifyValue(a, tabs_val),
        .info = try stringifyValue(a, info_val),
        .closed = try stringifyValue(a, closed_val),
        .recent = if (update_recent) try stringifyValue(a, recent_val.?) else null,
        .last_url = if (update_url) try stringifyValue(a, url_val.?) else null,
        .changed = true,
    };
}

pub fn uncloseWindowJson(
    a: std.mem.Allocator,
    tabs_raw: ?[]const u8,
    info_raw: ?[]const u8,
    closed_raw: ?[]const u8,
    recent_raw: ?[]const u8,
    url_raw: ?[]const u8,
    id: []const u8,
    title: []const u8,
    directory: []const u8,
) !WindowUpdate {
    const closed_raw_value = closed_raw orelse return .{};
    var closed_val = try parseValue(a, closed_raw_value);
    if (closed_val != .array) return .{};
    var matching: std.ArrayList(usize) = .empty;
    for (closed_val.array.items, 0..) |entry, idx| {
        if (closedEntryMatches(entry, id)) try matching.append(a, idx);
    }
    if (matching.items.len == 0) return .{};

    var tabs_val: std.json.Value = if (tabs_raw) |raw| try parseValue(a, raw) else .{ .array = std.json.Array.init(a) };
    if (tabs_val != .array) tabs_val = .{ .array = std.json.Array.init(a) };
    var info_val: std.json.Value = if (info_raw) |raw| try parseValue(a, raw) else .{ .object = std.json.ObjectMap.empty };
    if (info_val != .object) info_val = .{ .object = std.json.ObjectMap.empty };
    var url_val: ?std.json.Value = if (url_raw) |raw| try parseValue(a, raw) else null;

    const entry = closed_val.array.items[matching.items[matching.items.len - 1]];
    const entry_tab = entry.object.get("tab") orelse return .{};
    if (!isSidecarSessionTab(entry_tab, id)) return .{};
    const entry_info: ?std.json.Value = if (entry.object.get("info")) |v| v else null;

    var new_closed = std.json.Array.init(a);
    for (closed_val.array.items, 0..) |item, idx| {
        var remove = false;
        for (matching.items) |m| {
            if (m == idx) {
                remove = true;
                break;
            }
        }
        if (!remove) try new_closed.append(item);
    }

    var already_open = false;
    for (tabs_val.array.items) |item| {
        if (isSidecarSessionTab(item, id)) {
            already_open = true;
            break;
        }
    }

    var restored = false;
    var new_recent: ?std.json.Value = if (recent_raw) |raw| try parseValue(a, raw) else null;
    var update_recent = false;
    var update_url = false;
    var new_tabs = tabs_val;

    if (!already_open) {
        const old_len = tabs_val.array.items.len;
        const raw_index: i64 = if (entry.object.get("index")) |iv| switch (iv) {
            .integer => |n| n,
            .float => |f| @intFromFloat(f),
            else => @intCast(old_len),
        } else @intCast(old_len);
        const at: usize = @intCast(std.math.clamp(raw_index, 0, @as(i64, @intCast(old_len))));
        var inserted = std.json.Array.init(a);
        try inserted.appendSlice(tabs_val.array.items[0..at]);
        try inserted.append(entry_tab);
        try inserted.appendSlice(tabs_val.array.items[at..]);
        new_tabs.array = inserted;
        restored = true;

        const key = try sessionTabKey(a, id);
        var info_obj = std.json.ObjectMap.empty;
        if (info_val.object.get(key)) |ev| {
            if (ev == .object) try copyObjectTo(a, ev.object, &info_obj);
        }
        var entry_title: ?[]const u8 = null;
        var entry_directory: ?[]const u8 = null;
        if (entry_info) |ei| {
            if (ei == .object) {
                if (ei.object.get("title")) |tv| if (tv == .string) {
                    entry_title = tv.string;
                };
                if (ei.object.get("directory")) |dv| if (dv == .string) {
                    entry_directory = dv.string;
                };
            }
        }
        const final_title = entry_title orelse title;
        const final_directory = entry_directory orelse directory;
        if (final_title.len > 0) try info_obj.put(a, "title", .{ .string = try a.dupe(u8, final_title) });
        if (final_directory.len > 0) try info_obj.put(a, "directory", .{ .string = try a.dupe(u8, final_directory) });
        _ = info_obj.swapRemove("prompted");
        try info_val.object.put(a, key, .{ .object = info_obj });

        if (try tabKeyOf(a, entry_tab)) |nk| {
            var robj = std.json.ObjectMap.empty;
            try robj.put(a, "key", .{ .string = nk });
            new_recent = .{ .object = robj };
            update_recent = true;
        }
        if (try tabHrefOf(a, entry_tab)) |nh| {
            url_val = .{ .string = nh };
            update_url = true;
        }
    }

    closed_val.array = new_closed;
    return .{
        .tabs = if (restored) try stringifyValue(a, new_tabs) else null,
        .info = if (restored) try stringifyValue(a, info_val) else null,
        .closed = try stringifyValue(a, closed_val),
        .recent = if (update_recent) try stringifyValue(a, new_recent.?) else null,
        .last_url = if (update_url) try stringifyValue(a, url_val.?) else null,
        .changed = true,
        .restored = restored,
        .already_open = already_open,
    };
}

// --------------------------------------------------------- preferences logic

/// Remove session `id`'s Hide marks from `session.preferences`; returns null
/// when nothing changed. `muted` is preserved untouched.
pub fn unhidePreferencesJson(a: std.mem.Allocator, raw: ?[]const u8, id: []const u8) !?[]const u8 {
    const raw_value = raw orelse return null;
    var val = try parseValue(a, raw_value);
    if (val != .object) return null;
    const key = try sessionPreferenceKey(a, id);
    var changed = false;
    if (val.object.getPtr("hidden")) |hidden_ptr| {
        if (hidden_ptr.* == .array) {
            var arr = &hidden_ptr.array;
            var i: usize = 0;
            while (i < arr.items.len) {
                if (arr.items[i] == .string and std.mem.eql(u8, arr.items[i].string, key)) {
                    _ = arr.orderedRemove(i);
                    changed = true;
                } else {
                    i += 1;
                }
            }
        }
    }
    for ([_][]const u8{ "hiddenUntilReply", "hiddenUntil" }) |map_key| {
        if (val.object.getPtr(map_key)) |map_ptr| {
            if (map_ptr.* == .object) {
                if (map_ptr.object.swapRemove(key)) changed = true;
            }
        }
    }
    if (!changed) return null;
    return try stringifyValue(a, val);
}

fn collectHiddenIds(a: std.mem.Allocator, raw: []const u8, out: *std.StringHashMap(void)) !void {
    const val = parseValue(a, raw) catch return;
    if (val != .object) return;
    if (val.object.getPtr("hidden")) |hidden_ptr| {
        if (hidden_ptr.* == .array) {
            for (hidden_ptr.array.items) |item| {
                if (item == .string) try addPreferenceId(item.string, out);
            }
        }
    }
    for ([_][]const u8{ "hiddenUntilReply", "hiddenUntil" }) |map_key| {
        if (val.object.getPtr(map_key)) |map_ptr| {
            if (map_ptr.* == .object) {
                var it = map_ptr.object.iterator();
                while (it.next()) |entry| try addPreferenceId(entry.key_ptr.*, out);
            }
        }
    }
}

fn addPreferenceId(key: []const u8, out: *std.StringHashMap(void)) !void {
    if (!std.mem.startsWith(u8, key, SESSION_KEY_PREFIX)) return;
    const id = key[SESSION_KEY_PREFIX.len..];
    if (id.len > 0) try out.put(id, {});
}

fn collectSessionIdsFromTabs(a: std.mem.Allocator, raw: []const u8, out: *std.StringHashMap(void)) !void {
    const val = parseValue(a, raw) catch return;
    if (val != .array) return;
    for (val.array.items) |item| try addTabSessionId(item, out);
}

fn collectSessionIdsFromClosed(a: std.mem.Allocator, raw: []const u8, out: *std.StringHashMap(void)) !void {
    const val = parseValue(a, raw) catch return;
    if (val != .array) return;
    for (val.array.items) |entry| {
        if (entry != .object) continue;
        const tab = entry.object.get("tab") orelse continue;
        try addTabSessionId(tab, out);
    }
}

fn addTabSessionId(tab: std.json.Value, out: *std.StringHashMap(void)) !void {
    if (!isSidecarSessionTab(tab, null)) return;
    const sid = tab.object.get("sessionId").?;
    try out.put(sid.string, {});
}

// -------------------------------------------------------------- sqlite access

fn hexDigit(c: u8) ?u8 {
    return switch (c) {
        '0'...'9' => c - '0',
        'a'...'f' => c - 'a' + 10,
        'A'...'F' => c - 'A' + 10,
        else => null,
    };
}

fn decodeHex(a: std.mem.Allocator, hex: []const u8) ![]u8 {
    if (hex.len % 2 != 0) return error.DesktopReadFailed;
    const out = try a.alloc(u8, hex.len / 2);
    var i: usize = 0;
    while (i < out.len) : (i += 1) {
        const hi = hexDigit(hex[2 * i]) orelse return error.DesktopReadFailed;
        const lo = hexDigit(hex[2 * i + 1]) orelse return error.DesktopReadFailed;
        out[i] = (hi << 4) | lo;
    }
    return out;
}

fn parseRowsHex(a: std.mem.Allocator, text: []const u8) ![]Row {
    var rows: std.ArrayList(Row) = .empty;
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |raw_line| {
        const line = std.mem.trim(u8, raw_line, " \t\r");
        if (line.len == 0) continue;
        const first = std.mem.indexOfScalar(u8, line, '|') orelse return error.DesktopReadFailed;
        const rest = line[first + 1 ..];
        const second = std.mem.indexOfScalar(u8, rest, '|') orelse return error.DesktopReadFailed;
        const name = line[0..first];
        const key = rest[0..second];
        const hex = rest[second + 1 ..];
        try rows.append(a, .{
            .name = try a.dupe(u8, name),
            .key = try a.dupe(u8, key),
            .value = try decodeHex(a, hex),
        });
    }
    return rows.toOwnedSlice(a);
}

fn isLocked(stderr: []const u8) bool {
    var buf: [512]u8 = undefined;
    const n = @min(stderr.len, buf.len);
    for (stderr[0..n], 0..) |c, i| buf[i] = std.ascii.toLower(c);
    const text = buf[0..n];
    return std.mem.indexOf(u8, text, "locked") != null or std.mem.indexOf(u8, text, "busy") != null;
}

const stateQuery =
    "SELECT name || '|' || key || '|' || hex(value) FROM state " ++
    "WHERE name = 'opencode.global.dat' OR (name >= 'opencode.window.' AND name < 'opencode.window/') " ++
    "ORDER BY name, key;";

fn readRowsDirect(a: std.mem.Allocator, io: std.Io, env: *const std.process.Environ.Map, db: []const u8) ![]Row {
    const sqlite = (try tool.find(a, io, env, null, "sqlite3")) orelse return error.SqliteUnavailable;
    const result = exec.run(a, io, &.{ sqlite, "-batch", "-noheader", "-cmd", ".timeout 1000", db, stateQuery }, null) catch return error.DesktopReadFailed;
    if (result.code != 0) {
        if (isLocked(result.stderr)) return error.DesktopLocked;
        return error.DesktopReadFailed;
    }
    return parseRowsHex(a, result.stdout);
}

fn copyFileRequired(a: std.mem.Allocator, io: std.Io, src: []const u8, dst: []const u8) !void {
    const bytes = std.Io.Dir.cwd().readFileAlloc(io, src, a, @fromBackingInt(@intCast(@as(u64, 512 << 20)))) catch return error.DesktopReadFailed;
    std.Io.Dir.cwd().writeFile(io, .{ .sub_path = dst, .data = bytes }) catch return error.DesktopReadFailed;
}

fn copyFileOptional(a: std.mem.Allocator, io: std.Io, src: []const u8, dst: []const u8) !void {
    if (std.Io.Dir.cwd().statFile(io, src, .{})) |_| {} else |_| return;
    const bytes = std.Io.Dir.cwd().readFileAlloc(io, src, a, @fromBackingInt(@intCast(@as(u64, 512 << 20)))) catch return error.DesktopReadFailed;
    std.Io.Dir.cwd().writeFile(io, .{ .sub_path = dst, .data = bytes }) catch return error.DesktopReadFailed;
}

fn readRows(a: std.mem.Allocator, io: std.Io, env: *const std.process.Environ.Map, db: []const u8, allow_snapshot: bool) ![]Row {
    const direct = readRowsDirect(a, io, env, db) catch |err| switch (err) {
        error.DesktopLocked => if (!allow_snapshot) return error.DesktopLocked else null,
        else => return err,
    };
    if (direct) |rows| return rows;

    const tmp_root = env.get("TMPDIR") orelse env.get("TEMP") orelse env.get("TMP") orelse "/tmp";
    var attempt: usize = 0;
    while (attempt < 3) : (attempt += 1) {
        const stamp = std.Io.Clock.Timestamp.now(io, .real).raw.nanoseconds + attempt;
        const tmp_db = try std.fmt.allocPrint(a, "{s}/ai-export-desktop-{d}.sqlite", .{ tmp_root, stamp });
        const tmp_wal = try std.fmt.allocPrint(a, "{s}-wal", .{tmp_db});
        const tmp_journal = try std.fmt.allocPrint(a, "{s}-journal", .{tmp_db});
        const tmp_shm = try std.fmt.allocPrint(a, "{s}-shm", .{tmp_db});
        defer {
            std.Io.Dir.cwd().deleteFile(io, tmp_db) catch {};
            std.Io.Dir.cwd().deleteFile(io, tmp_wal) catch {};
            std.Io.Dir.cwd().deleteFile(io, tmp_journal) catch {};
            std.Io.Dir.cwd().deleteFile(io, tmp_shm) catch {};
        }
        const wal_src = try std.fmt.allocPrint(a, "{s}-wal", .{db});
        const journal_src = try std.fmt.allocPrint(a, "{s}-journal", .{db});
        copyFileRequired(a, io, db, tmp_db) catch continue;
        copyFileOptional(a, io, wal_src, tmp_wal) catch continue;
        copyFileOptional(a, io, journal_src, tmp_journal) catch continue;
        return readRowsDirect(a, io, env, tmp_db) catch |err| switch (err) {
            error.DesktopLocked => continue,
            else => return err,
        };
    }
    return error.DesktopReadFailed;
}

fn appendSqlString(a: std.mem.Allocator, out: *std.ArrayList(u8), text: []const u8) !void {
    try out.append(a, '\'');
    for (text) |c| {
        if (c == '\'') try out.append(a, '\'');
        try out.append(a, c);
    }
    try out.append(a, '\'');
}

fn writeRows(a: std.mem.Allocator, io: std.Io, env: *const std.process.Environ.Map, db: []const u8, updates: []const Update) !void {
    if (updates.len == 0) return;
    const sqlite = (try tool.find(a, io, env, null, "sqlite3")) orelse return error.SqliteUnavailable;
    var sql: std.ArrayList(u8) = .empty;
    try sql.appendSlice(a, "BEGIN IMMEDIATE;\n");
    const now_ms: i64 = @intCast(@divTrunc(std.Io.Clock.Timestamp.now(io, .real).raw.nanoseconds, 1_000_000));
    for (updates) |update| {
        try sql.appendSlice(a, "INSERT OR REPLACE INTO state (name, key, value, updated_at) VALUES (");
        try appendSqlString(a, &sql, update.name);
        try sql.appendSlice(a, ", ");
        try appendSqlString(a, &sql, update.key);
        try sql.appendSlice(a, ", ");
        try appendSqlString(a, &sql, update.value);
        try sql.appendSlice(a, ", ");
        try sql.appendSlice(a, try std.fmt.allocPrint(a, "{d}", .{now_ms}));
        try sql.appendSlice(a, ");\n");
    }
    try sql.appendSlice(a, "COMMIT;\n");
    const result = exec.run(a, io, &.{ sqlite, "-batch", "-bail", "-cmd", ".timeout 1000", db }, sql.items) catch return error.DesktopWriteFailed;
    if (result.code != 0) {
        if (isLocked(result.stderr)) return error.DesktopLocked;
        return error.DesktopWriteFailed;
    }
}

// --------------------------------------------------------------------- tests

test "closeWindowJson moves a session tab into tabs.closed and updates active page" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const wu = try closeWindowJson(
        a,
        "[{\"type\":\"session\",\"server\":\"sidecar\",\"sessionId\":\"ses_a\"},{\"type\":\"session\",\"server\":\"sidecar\",\"sessionId\":\"ses_b\"}]",
        "{\"sidecar\\n/server/c2lkZWNhcg/session/ses_a\":{\"title\":\"A\",\"directory\":\"/tmp/a\"},\"sidecar\\n/server/c2lkZWNhcg/session/ses_b\":{\"title\":\"B\",\"directory\":\"/tmp/b\"}}",
        "[]",
        "{\"key\":\"sidecar\\n/server/c2lkZWNhcg/session/ses_a\"}",
        "\"/server/c2lkZWNhcg/session/ses_a\"",
        "ses_a",
        "A",
        "/tmp/a",
        true,
    );
    try std.testing.expect(wu.changed);
    try std.testing.expectEqualStrings("[{\"type\":\"session\",\"server\":\"sidecar\",\"sessionId\":\"ses_b\"}]", wu.tabs.?);
    try std.testing.expectEqualStrings(
        "[{\"tab\":{\"type\":\"session\",\"server\":\"sidecar\",\"sessionId\":\"ses_a\"},\"index\":0,\"info\":{\"title\":\"A\",\"directory\":\"/tmp/a\",\"prompted\":true}}]",
        wu.closed.?,
    );
    try std.testing.expectEqualStrings("{\"sidecar\\n/server/c2lkZWNhcg/session/ses_b\":{\"title\":\"B\",\"directory\":\"/tmp/b\"}}", wu.info.?);
    try std.testing.expectEqualStrings("{\"key\":\"sidecar\\n/server/c2lkZWNhcg/session/ses_b\"}", wu.recent.?);
    try std.testing.expectEqualStrings("\"/server/c2lkZWNhcg/session/ses_b\"", wu.last_url.?);
}

test "closeWindowJson is a no-op when the session has no open tab" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const wu = try closeWindowJson(
        a,
        "[{\"type\":\"session\",\"server\":\"sidecar\",\"sessionId\":\"ses_b\"}]",
        null,
        null,
        null,
        null,
        "ses_a",
        "A",
        "/tmp/a",
        false,
    );
    try std.testing.expect(!wu.changed);
}

test "uncloseWindowJson restores the closed tab at its saved index" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const wu = try uncloseWindowJson(
        a,
        "[{\"type\":\"session\",\"server\":\"sidecar\",\"sessionId\":\"ses_b\"}]",
        "{\"sidecar\\n/server/c2lkZWNhcg/session/ses_b\":{\"title\":\"B\",\"directory\":\"/tmp/b\"}}",
        "[{\"tab\":{\"type\":\"session\",\"server\":\"sidecar\",\"sessionId\":\"ses_a\"},\"index\":0,\"info\":{\"title\":\"A\",\"directory\":\"/tmp/a\",\"prompted\":true}}]",
        "{\"key\":\"sidecar\\n/server/c2lkZWNhcg/session/ses_b\"}",
        "\"/server/c2lkZWNhcg/session/ses_b\"",
        "ses_a",
        "A",
        "/tmp/a",
    );
    try std.testing.expect(wu.changed);
    try std.testing.expect(wu.restored);
    try std.testing.expectEqualStrings(
        "[{\"type\":\"session\",\"server\":\"sidecar\",\"sessionId\":\"ses_a\"},{\"type\":\"session\",\"server\":\"sidecar\",\"sessionId\":\"ses_b\"}]",
        wu.tabs.?,
    );
    try std.testing.expectEqualStrings("[]", wu.closed.?);
    try std.testing.expectEqualStrings(
        "{\"sidecar\\n/server/c2lkZWNhcg/session/ses_b\":{\"title\":\"B\",\"directory\":\"/tmp/b\"},\"sidecar\\n/server/c2lkZWNhcg/session/ses_a\":{\"title\":\"A\",\"directory\":\"/tmp/a\"}}",
        wu.info.?,
    );
    try std.testing.expectEqualStrings("{\"key\":\"sidecar\\n/server/c2lkZWNhcg/session/ses_a\"}", wu.recent.?);
    try std.testing.expectEqualStrings("\"/server/c2lkZWNhcg/session/ses_a\"", wu.last_url.?);
}

test "unhidePreferencesJson clears hide marks but preserves muted" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const raw =
        "{\"hidden\":[\"sidecar\\u0000ses_a\",\"sidecar\\u0000ses_b\"]," ++
        "\"muted\":[\"sidecar\\u0000ses_a\"]," ++
        "\"hiddenUntilReply\":{\"sidecar\\u0000ses_a\":123}," ++
        "\"hiddenUntil\":{\"sidecar\\u0000ses_c\":456}}";
    const changed = (try unhidePreferencesJson(a, raw, "ses_a")).?;
    try std.testing.expectEqualStrings(
        "{\"hidden\":[\"sidecar\\u0000ses_b\"],\"muted\":[\"sidecar\\u0000ses_a\"],\"hiddenUntilReply\":{},\"hiddenUntil\":{\"sidecar\\u0000ses_c\":456}}",
        changed,
    );
    try std.testing.expect(try unhidePreferencesJson(a, changed, "ses_a") == null);
    try std.testing.expect(try unhidePreferencesJson(a, null, "ses_a") == null);
}

test "closedSessionIds reads closed tabs and hidden preferences, excluding open tabs" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const root = try std.fs.path.join(a, &.{ std.testing.TmpDir.parent_dir_path, tmp.sub_path[0..] });
    const abs_root = try std.Io.Dir.cwd().realPathFileAlloc(std.testing.io, root, a);
    var env = std.process.Environ.Map.init(a);
    try env.put("APPDATA", abs_root);
    try env.put("LOCALAPPDATA", abs_root);
    try env.put("XDG_CONFIG_HOME", abs_root);
    try env.put("XDG_DATA_HOME", abs_root);
    try env.put("TEMP", abs_root);
    try env.put("TMP", abs_root);
    try env.put("TMPDIR", abs_root);
    try env.put("USERPROFILE", abs_root);
    try env.put("HOME", abs_root);

    const app_root = (try platform.appDataDir(a, &env, platform.currentOs())) orelse abs_root;
    const db_dir = try std.fs.path.join(a, &.{ app_root, "rune-opencode.stable" });
    try std.Io.Dir.cwd().createDirPath(std.testing.io, db_dir);
    const db = try std.fs.path.join(a, &.{ db_dir, "opencode.sqlite" });
    const sql =
        \\CREATE TABLE state (name TEXT NOT NULL, key TEXT NOT NULL, value TEXT NOT NULL, updated_at INTEGER NOT NULL, PRIMARY KEY (name, key)) WITHOUT ROWID;
        \\INSERT INTO state VALUES ('opencode.window.w.dat','tabs','[{"type":"session","server":"sidecar","sessionId":"ses_open"}]',0);
        \\INSERT INTO state VALUES ('opencode.window.w.dat','tabs.closed','[{"tab":{"type":"session","server":"sidecar","sessionId":"ses_closed"},"index":0},{"tab":{"type":"session","server":"sidecar","sessionId":"ses_open"},"index":0}]',0);
        \\INSERT INTO state VALUES ('opencode.global.dat','session.preferences','{"hidden":["sidecar\u0000ses_hidden"],"muted":["sidecar\u0000ses_muted"],"hiddenUntilReply":{},"hiddenUntil":{}}',0);
    ;
    const created = exec.run(a, std.testing.io, &.{ "sqlite3", db, sql }, null) catch |err| switch (err) {
        error.FileNotFound => return error.SkipZigTest,
        else => return err,
    };
    try std.testing.expectEqual(@as(u8, 0), created.code);

    var ids = closedSessionIds(a, std.testing.io, &env) catch |err| switch (err) {
        error.SqliteUnavailable => return error.SkipZigTest,
        else => return err,
    };
    try std.testing.expect(ids.contains("ses_closed"));
    try std.testing.expect(ids.contains("ses_hidden"));
    try std.testing.expect(!ids.contains("ses_open"));
    try std.testing.expect(!ids.contains("ses_muted"));
}

test "closeSession and uncloseSession update Rune desktop state end to end" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const root = try std.fs.path.join(a, &.{ std.testing.TmpDir.parent_dir_path, tmp.sub_path[0..] });
    const abs_root = try std.Io.Dir.cwd().realPathFileAlloc(std.testing.io, root, a);
    var env = std.process.Environ.Map.init(a);
    try env.put("APPDATA", abs_root);
    try env.put("LOCALAPPDATA", abs_root);
    try env.put("XDG_CONFIG_HOME", abs_root);
    try env.put("XDG_DATA_HOME", abs_root);
    try env.put("TEMP", abs_root);
    try env.put("TMP", abs_root);
    try env.put("TMPDIR", abs_root);
    try env.put("USERPROFILE", abs_root);
    try env.put("HOME", abs_root);

    const app_root = (try platform.appDataDir(a, &env, platform.currentOs())) orelse abs_root;
    const db_dir = try std.fs.path.join(a, &.{ app_root, "rune-opencode.stable" });
    try std.Io.Dir.cwd().createDirPath(std.testing.io, db_dir);
    const db = try std.fs.path.join(a, &.{ db_dir, "opencode.sqlite" });
    const sql =
        \\CREATE TABLE state (name TEXT NOT NULL, key TEXT NOT NULL, value TEXT NOT NULL, updated_at INTEGER NOT NULL, PRIMARY KEY (name, key)) WITHOUT ROWID;
        \\INSERT INTO state VALUES ('opencode.window.w.dat','tabs','[{"type":"session","server":"sidecar","sessionId":"ses_a"},{"type":"session","server":"sidecar","sessionId":"ses_b"}]',0);
        \\INSERT INTO state VALUES ('opencode.window.w.dat','tabs.info','{"sidecar\n/server/c2lkZWNhcg/session/ses_a":{"title":"A","directory":"/tmp/a"},"sidecar\n/server/c2lkZWNhcg/session/ses_b":{"title":"B","directory":"/tmp/b"}}',0);
        \\INSERT INTO state VALUES ('opencode.window.w.dat','tabs.closed','[]',0);
        \\INSERT INTO state VALUES ('opencode.window.w.dat','tabs.recent','{"key":"sidecar\n/server/c2lkZWNhcg/session/ses_a"}',0);
        \\INSERT INTO state VALUES ('opencode.window.w.dat','lastActiveUrl','"/server/c2lkZWNhcg/session/ses_a"',0);
        \\INSERT INTO state VALUES ('opencode.global.dat','session.preferences','{"hidden":[],"muted":[],"hiddenUntilReply":{},"hiddenUntil":{}}',0);
    ;
    const created = exec.run(a, std.testing.io, &.{ "sqlite3", db, sql }, null) catch |err| switch (err) {
        error.FileNotFound => return error.SkipZigTest,
        else => return err,
    };
    try std.testing.expectEqual(@as(u8, 0), created.code);

    const closed = closeSession(a, std.testing.io, &env, "ses_a", "A", "/tmp/a", true, false) catch |err| switch (err) {
        error.SqliteUnavailable => return error.SkipZigTest,
        else => return err,
    };
    try std.testing.expect(closed.changed and closed.tab);
    var ids = try closedSessionIds(a, std.testing.io, &env);
    try std.testing.expect(ids.contains("ses_a"));
    try std.testing.expect(!ids.contains("ses_b"));

    // A Desktop Hide mark (and muted) on the closed session: unclose must clear
    // every hide mark while leaving mute untouched.
    const hide_sql =
        \\UPDATE state SET value='{"hidden":["sidecar\u0000ses_a"],"muted":["sidecar\u0000ses_a"],"hiddenUntilReply":{"sidecar\u0000ses_a":1},"hiddenUntil":{"sidecar\u0000ses_a":2}}' WHERE name='opencode.global.dat' AND key='session.preferences';
    ;
    const hidden = try exec.run(a, std.testing.io, &.{ "sqlite3", db, hide_sql }, null);
    try std.testing.expectEqual(@as(u8, 0), hidden.code);

    const reopened = try uncloseSession(a, std.testing.io, &env, "ses_a", "A", "/tmp/a", false);
    try std.testing.expect(reopened.changed and reopened.tab and reopened.hidden);
    ids = try closedSessionIds(a, std.testing.io, &env);
    try std.testing.expect(!ids.contains("ses_a"));
    const prefs = try exec.run(a, std.testing.io, &.{ "sqlite3", "-batch", "-noheader", db, "SELECT value FROM state WHERE name='opencode.global.dat' AND key='session.preferences';" }, null);
    try std.testing.expectEqualStrings(
        "{\"hidden\":[],\"muted\":[\"sidecar\\u0000ses_a\"],\"hiddenUntilReply\":{},\"hiddenUntil\":{}}",
        std.mem.trim(u8, prefs.stdout, " \r\n"),
    );
}
