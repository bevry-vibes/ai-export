// Unless explicitly acquired and licensed from Licensor under another
// license, the contents of this file are subject to the Reciprocal Public
// License ("RPL") Version 1.5, or subsequent versions as allowed by the RPL,
// and You may not copy or use it in either source code or executable
// form, except in compliance with the terms and conditions of the RPL.
//
// All software distributed under the RPL is provided strictly on an "AS IS" basis, WITHOUT WARRANTY OF ANY KIND. See LICENSE.md (RPL-1.5).

const std = @import("std");
const builtin = @import("builtin");
const model = @import("model.zig");
const readers = @import("readers.zig");
const render = @import("render.zig");
const identity = @import("identity.zig");
const redact = @import("redact.zig");
const title_mod = @import("title.zig");
const cache_mod = @import("cache.zig");
const platform = @import("platform.zig");
const help = @import("help.zig");
const view = @import("view.zig");

pub const Outcome = struct {
    exit: u8 = 0,
    stdout: []const u8 = "",
    stderr: []const u8 = "",
};

const EntryKind = enum { prompt, response, update, summary };

const Entry = struct {
    kind: EntryKind,
    heading: []const u8,
    prefix: []const u8,
    meta: []const u8,
    suffix: []const u8,
    title: ?[]const u8,
    harness: ?[]const u8,
    session: []const u8,
    message: ?[]const u8,
    time: ?[]const u8,
    body: []const u8,
    ordinal: usize,
    added: bool = false,
    removed: bool = false,
    source_body: ?[]const u8 = null,
};

const Prune = struct {
    harness: []const u8,
    session: []const u8,
    message: []const u8,
    reason: []const u8,
};

const PruneCache = struct {
    prunes: std.ArrayList(Prune) = .empty,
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

fn keyOf(a: std.mem.Allocator, session: []const u8, message: []const u8) ![]const u8 {
    return try std.fmt.allocPrint(a, "{s}\x1f{s}", .{ session, message });
}

fn lineEnd(text: []const u8, start: usize) usize {
    return if (std.mem.indexOfScalar(u8, text[start..], '\n')) |offset| start + offset else text.len;
}

const Fence = struct {
    char: u8,
    len: usize,
    blank: bool,
};

/// Recognize a backtick or tilde fence. Its length matters: a shorter fence inside a longer one is content, not a toggle.
fn fenceMarker(line: []const u8) ?Fence {
    const trimmed = std.mem.trim(u8, line, " \t\r");
    if (trimmed.len < 3) return null;
    const char = trimmed[0];
    if (char != '`' and char != '~') return null;
    var len: usize = 0;
    while (len < trimmed.len and trimmed[len] == char) : (len += 1) {}
    if (len < 3) return null;
    return .{ .char = char, .len = len, .blank = std.mem.trim(u8, trimmed[len..], " \t").len == 0 };
}

fn headingKind(line: []const u8) ?EntryKind {
    if (std.mem.eql(u8, line, "# prompt") or std.mem.startsWith(u8, line, "# prompt: ")) return .prompt;
    if (std.mem.eql(u8, line, "# response") or std.mem.startsWith(u8, line, "# response: ")) return .response;
    if (std.mem.eql(u8, line, "# update") or std.mem.startsWith(u8, line, "# update: ")) return .update;
    if (std.mem.eql(u8, line, "# summary") or std.mem.startsWith(u8, line, "# summary: ")) return .summary;
    return null;
}

fn kindLabel(kind: EntryKind) []const u8 {
    return switch (kind) {
        .prompt => "prompt",
        .response => "response",
        .update => "update",
        .summary => "summary",
    };
}

fn titleOfHeading(line: []const u8, kind: EntryKind) ?[]const u8 {
    const prefix_len = 2 + kindLabel(kind).len;
    if (line.len <= prefix_len or line[prefix_len] != ':') return null;
    const value = std.mem.trim(u8, line[prefix_len + 1 ..], " \t");
    return if (value.len > 0) value else null;
}

fn trimSeparator(text: []const u8) []const u8 {
    var end = text.len;
    while (end > 0 and (text[end - 1] == '\n' or text[end - 1] == '\r')) end -= 1;
    const line_start = if (std.mem.lastIndexOfScalar(u8, text[0..end], '\n')) |offset| offset + 1 else 0;
    const line = std.mem.trim(u8, text[line_start..end], " \t");
    if (std.mem.eql(u8, line, "---")) {
        end = line_start;
        while (end > 0 and (text[end - 1] == '\n' or text[end - 1] == '\r')) end -= 1;
    }
    return text[0..end];
}

fn parseEntry(a: std.mem.Allocator, raw: []const u8, ordinal: usize) !Entry {
    const heading_end = std.mem.indexOfScalar(u8, raw, '\n') orelse raw.len;
    const heading = raw[0..heading_end];
    const kind = headingKind(heading) orelse return error.InvalidCompanion;
    const title = titleOfHeading(heading, kind);

    const fence_marker = "``` json\n";
    const fence_offset = std.mem.indexOf(u8, raw, fence_marker) orelse return error.InvalidCompanion;
    const meta_start = fence_offset + fence_marker.len;
    const close_offset = std.mem.indexOf(u8, raw[meta_start..], "\n```") orelse return error.InvalidCompanion;
    const meta_end = meta_start + close_offset;
    const meta = raw[meta_start..meta_end];

    const parsed = std.json.parseFromSlice(std.json.Value, a, meta, .{}) catch return error.InvalidCompanion;
    if (parsed.value != .object) return error.InvalidCompanion;
    const obj = parsed.value.object;
    const session = model.jstr(obj, "session") orelse return error.InvalidCompanion;
    const message = model.jstr(obj, "message");
    const harness = model.jstr(obj, "harness");
    const time = model.jstr(obj, "time");

    const fence_line_start = meta_end + 1;
    const fence_line_end = lineEnd(raw, fence_line_start);
    var body_start = if (fence_line_end < raw.len) fence_line_end + 1 else raw.len;
    if (body_start < raw.len and raw[body_start] == '\n') body_start += 1;
    const body = std.mem.trimEnd(u8, raw[body_start..], "\r\n");

    return .{
        .kind = kind,
        .heading = heading,
        .prefix = raw[heading_end..meta_start],
        .meta = meta,
        .suffix = raw[meta_end..],
        .title = title,
        .harness = harness,
        .session = session,
        .message = message,
        .time = time,
        .body = body,
        .ordinal = ordinal,
    };
}

fn parseEntries(a: std.mem.Allocator, text: []const u8) ![]Entry {
    var starts: std.ArrayList(usize) = .empty;
    var pos: usize = 0;
    var fence: ?Fence = null;
    while (pos < text.len) {
        const end = lineEnd(text, pos);
        const line = text[pos..end];
        if (fence) |open| {
            if (fenceMarker(line)) |marker| {
                if (marker.char == open.char and marker.len >= open.len and marker.blank) fence = null;
            }
        } else if (fenceMarker(line)) |open| {
            fence = open;
        } else if (headingKind(line) != null) {
            try starts.append(a, pos);
        }
        pos = if (end < text.len) end + 1 else text.len;
    }
    if (starts.items.len == 0) {
        if (std.mem.trim(u8, text, " \t\r\n").len > 0) return error.InvalidCompanion;
        return &.{};
    }
    if (std.mem.trim(u8, text[0..starts.items[0]], " \t\r\n").len > 0) return error.InvalidCompanion;

    var entries: std.ArrayList(Entry) = .empty;
    for (starts.items, 0..) |start, index| {
        const next = if (index + 1 < starts.items.len) starts.items[index + 1] else text.len;
        const raw = trimSeparator(text[start..next]);
        try entries.append(a, try parseEntry(a, raw, index));
    }
    return entries.toOwnedSlice(a);
}

fn entryWithHeading(a: std.mem.Allocator, kind: EntryKind, title: ?[]const u8) ![]const u8 {
    if (title) |value| {
        return try std.fmt.allocPrint(a, "# {s}: {s}", .{ kindLabel(kind), value });
    }
    return try std.fmt.allocPrint(a, "# {s}", .{kindLabel(kind)});
}

fn entryWithTime(a: std.mem.Allocator, meta: []const u8, time: []const u8) ![]const u8 {
    if (std.mem.indexOf(u8, meta, "\"time\"") != null) return meta;
    const close = std.mem.lastIndexOf(u8, meta, " }") orelse return meta;
    return try std.fmt.allocPrint(a, "{s}, \"time\": \"{s}\"{s}", .{ meta[0..close], time, meta[close..] });
}

fn serializeEntries(a: std.mem.Allocator, entries: []const Entry) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    var first = true;
    for (entries) |entry| {
        if (entry.removed) continue;
        if (!first) try out.appendSlice(a, "\n\n---\n\n");
        first = false;
        try out.appendSlice(a, entry.heading);
        try out.appendSlice(a, entry.prefix);
        try out.appendSlice(a, entry.meta);
        try out.appendSlice(a, entry.suffix);
    }
    try out.append(a, '\n');
    return out.toOwnedSlice(a);
}

fn stemOf(a: std.mem.Allocator, path: []const u8) ![]const u8 {
    const base = std.fs.path.basename(path);
    if (std.mem.endsWith(u8, base, ".companion.md")) return a.dupe(u8, base[0 .. base.len - ".companion.md".len]);
    if (std.mem.endsWith(u8, base, ".session.md")) return a.dupe(u8, base[0 .. base.len - ".session.md".len]);
    return a.dupe(u8, base);
}

fn prunePath(a: std.mem.Allocator, env: *const std.process.Environ.Map, stem: []const u8) ![]const u8 {
    const data = (try platform.dataDir(a, env, platform.currentOs())) orelse return error.HomeUnavailable;
    return try std.fs.path.join(a, &.{ data, "ai-export", "companions", try std.fmt.allocPrint(a, "{s}.prune.json", .{stem}) });
}

fn legacyCachePaths(a: std.mem.Allocator, env: *const std.process.Environ.Map, home: []const u8, stem: []const u8) ![]const []const u8 {
    var paths: std.ArrayList([]const u8) = .empty;
    if (try platform.dataDir(a, env, platform.currentOs())) |data| {
        try paths.append(a, try std.fs.path.join(a, &.{ data, "ai-export", "cache", try std.fmt.allocPrint(a, "{s}.json", .{stem}) }));
    }
    const literal = try std.fs.path.join(a, &.{ home, ".local/share", "ai-export", "cache", try std.fmt.allocPrint(a, "{s}.json", .{stem}) });
    var duplicate = false;
    for (paths.items) |path| {
        if (std.mem.eql(u8, path, literal)) duplicate = true;
    }
    if (!duplicate) try paths.append(a, literal);
    return paths.toOwnedSlice(a);
}

fn parsePruneCache(a: std.mem.Allocator, text: []const u8) !PruneCache {
    const parsed = std.json.parseFromSlice(std.json.Value, a, text, .{}) catch return error.InvalidPruneCache;
    if (parsed.value != .object) return error.InvalidPruneCache;
    const prunes_value = parsed.value.object.get("prunes") orelse return .{};
    if (prunes_value != .array) return error.InvalidPruneCache;
    var cache = PruneCache{};
    for (prunes_value.array.items) |item| {
        if (item != .array or item.array.items.len != 4) return error.InvalidPruneCache;
        var fields: [4][]const u8 = undefined;
        for (item.array.items, 0..) |field, index| {
            if (field != .string) return error.InvalidPruneCache;
            fields[index] = field.string;
        }
        try cache.prunes.append(a, .{ .harness = fields[0], .session = fields[1], .message = fields[2], .reason = fields[3] });
    }
    return cache;
}

fn loadPruneCache(a: std.mem.Allocator, io: std.Io, path: []const u8) !?PruneCache {
    const text = std.Io.Dir.cwd().readFileAlloc(io, path, a, @fromBackingInt(@intCast(@as(u64, 16 << 20)))) catch |err| switch (err) {
        error.FileNotFound => return null,
        else => return err,
    };
    return try parsePruneCache(a, text);
}

fn savePruneCache(a: std.mem.Allocator, cache: PruneCache) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    try out.appendSlice(a, "{\n  \"version\": 1,\n  \"prunes\": [");
    for (cache.prunes.items, 0..) |prune, index| {
        if (index > 0) try out.append(a, ',');
        try out.appendSlice(a, "\n    [");
        try appendJsonString(a, &out, prune.harness);
        try out.appendSlice(a, ", ");
        try appendJsonString(a, &out, prune.session);
        try out.appendSlice(a, ", ");
        try appendJsonString(a, &out, prune.message);
        try out.appendSlice(a, ", ");
        try appendJsonString(a, &out, prune.reason);
        try out.append(a, ']');
    }
    if (cache.prunes.items.len > 0) try out.append(a, '\n');
    try out.appendSlice(a, "  ]\n}\n");
    return out.toOwnedSlice(a);
}

fn writeAtomic(a: std.mem.Allocator, io: std.Io, path: []const u8, data: []const u8, private: bool) !void {
    const tmp = try std.fmt.allocPrint(a, "{s}.tmp", .{path});
    if (std.fs.path.dirname(path)) |dir| {
        if (std.Io.Dir.cwd().openDir(io, dir, .{})) |existing| {
            existing.close(io);
        } else |_| {
            try std.Io.Dir.cwd().createDirPath(io, dir);
        }
    }
    var flags = std.Io.Dir.CreateFileOptions{};
    if (private and builtin.os.tag != .windows) {
        flags.permissions = std.Io.File.Permissions.fromMode(0o600);
    }
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = tmp, .data = data, .flags = flags });
    std.Io.Dir.cwd().rename(tmp, std.Io.Dir.cwd(), path, io) catch |err| {
        std.Io.Dir.cwd().deleteFile(io, tmp) catch {};
        return err;
    };
}

fn pruneContains(cache: PruneCache, session: []const u8, message: []const u8) bool {
    for (cache.prunes.items) |prune| {
        if (std.mem.eql(u8, prune.session, session) and std.mem.eql(u8, prune.message, message)) return true;
    }
    return false;
}

fn collect(a: std.mem.Allocator, io: std.Io, env: *const std.process.Environ.Map, harness: []const u8, select: ?readers.Select) !std.ArrayList(model.Session) {
    var sessions: std.ArrayList(model.Session) = .empty;
    var stats = readers.Stats{};
    try readers.collectFileSessions(a, io, env, &sessions, &stats, harness, select, null);
    readers.collectSqlSessions(a, io, env, &sessions, &stats, harness, select, null) catch |err| switch (err) {
        error.SqliteUnavailable => return error.SqliteUnavailable,
        else => return err,
    };
    return sessions;
}

const Source = struct {
    harness: []const u8,
    session: []const u8,
    message: []const u8,
    body: []const u8,
    time: ?[]const u8,
};

fn addSourceMap(a: std.mem.Allocator, map: *std.StringHashMap(Source), session: model.Session) !void {
    for (session.messages) |message| {
        if (message.id.len == 0) continue;
        const time = try model.isoTime(a, message.time);
        const key = try keyOf(a, session.id, message.id);
        try map.put(key, .{
            .harness = session.harness,
            .session = session.id,
            .message = message.id,
            .body = message.content,
            .time = time,
        });
    }
}

fn appendLoadedSession(
    a: std.mem.Allocator,
    loaded: *std.ArrayList(model.Session),
    sources: *std.ArrayList(Source),
    source_map: *std.StringHashMap(Source),
    loaded_ids: *std.StringHashMap(void),
    session: model.Session,
) !void {
    if (loaded_ids.contains(session.id)) return;
    try loaded_ids.put(session.id, {});
    try loaded.append(a, session);
    for (session.messages) |message| {
        if (message.id.len == 0) continue;
        const time = try model.isoTime(a, message.time);
        const key = try keyOf(a, session.id, message.id);
        const source = Source{
            .harness = session.harness,
            .session = session.id,
            .message = message.id,
            .body = message.content,
            .time = time,
        };
        try sources.append(a, source);
        try source_map.put(key, source);
    }
}

fn detectCurrent(a: std.mem.Allocator, io: std.Io, env: *const std.process.Environ.Map, resolver: *identity.Resolver) !model.Session {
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
        var rest = std.mem.trim(u8, key, " \t\r\n");
        if (std.mem.startsWith(u8, rest, "agent:")) rest = rest["agent:".len..];
        if (std.mem.indexOfScalar(u8, rest, ':')) |index| rest = rest[index + 1 ..];
        if (rest.len > 0) {
            const found = try collect(a, io, env, "autoclaw", .{ .id = rest });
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
    var best: usize = 0;
    for (found.items, 0..) |session, index| {
        if (std.mem.order(u8, session.stamp, found.items[best].stamp) == .gt) best = index;
    }
    return found.items[best];
}

const Target = struct {
    harness: []const u8 = "",
    id: []const u8,
};

const MessageArg = struct {
    raw: []const u8,
    ref: view.MessageRef,
};

fn parseTarget(raw: []const u8) Target {
    if (std.mem.indexOfScalar(u8, raw, '/')) |index| {
        return .{ .harness = raw[0..index], .id = raw[index + 1 ..] };
    }
    return .{ .id = raw };
}

const JsonMode = enum { none, all, changes };

const PruneSelector = struct {
    harness: ?[]const u8 = null,
    session: ?[]const u8 = null,
    message: []const u8,
};

fn parsePruneSelector(raw: []const u8) !PruneSelector {
    var parts: [3][]const u8 = undefined;
    var count: usize = 0;
    var iter = std.mem.splitScalar(u8, raw, '/');
    while (iter.next()) |part| {
        if (count == 3) return error.InvalidSelector;
        parts[count] = part;
        count += 1;
    }
    if (count == 0 or parts[count - 1].len == 0) return error.InvalidSelector;
    if (count == 3) {
        if (parts[0].len == 0 or parts[1].len == 0) return error.InvalidSelector;
        return .{ .harness = parts[0], .session = parts[1], .message = parts[2] };
    }
    if (count == 2) {
        if (parts[0].len == 0) return error.InvalidSelector;
        return .{ .session = parts[0], .message = parts[1] };
    }
    return .{ .message = parts[0] };
}

fn pruneMatches(prune: Prune, selector: PruneSelector) bool {
    if (!std.mem.eql(u8, prune.message, selector.message)) return false;
    if (selector.session) |session| {
        if (!std.mem.eql(u8, prune.session, session)) return false;
    }
    if (selector.harness) |harness| {
        if (!std.mem.eql(u8, prune.harness, harness)) return false;
    }
    return true;
}

const State = enum { kept, added, pruned };

fn stateLabel(state: State) []const u8 {
    return switch (state) {
        .kept => "kept",
        .added => "added",
        .pruned => "pruned",
    };
}

fn normalizeBody(raw: []const u8) []const u8 {
    return std.mem.trimEnd(u8, raw, "\r\n");
}

fn bodiesDiffer(source: []const u8, companion: []const u8) bool {
    return !std.mem.eql(u8, normalizeBody(source), normalizeBody(companion));
}

fn findEntryByMessage(entries: []const Entry, message: []const u8) !?usize {
    var found: ?usize = null;
    for (entries, 0..) |entry, index| {
        const candidate = entry.message orelse continue;
        if (!std.mem.eql(u8, candidate, message)) continue;
        if (found != null) return error.MessageAmbiguous;
        found = index;
    }
    return found;
}

fn findSourceByMessage(map: *std.StringHashMap(Source), sources: []const Source, message: []const u8) ?Source {
    _ = map;
    var found: ?Source = null;
    for (sources) |source| {
        if (!std.mem.eql(u8, source.message, message)) continue;
        if (found != null) return null;
        found = source;
    }
    return found;
}

fn applyLegacyTitle(a: std.mem.Allocator, entries: []Entry, title: cache_mod.Title) void {
    for (entries) |*entry| {
        if (entry.title != null) continue;
        const message = entry.message orelse continue;
        if (!std.mem.eql(u8, entry.session, title.session) or !std.mem.eql(u8, message, title.message)) continue;
        entry.title = title.title;
        entry.heading = std.fmt.allocPrint(a, "# {s}: {s}", .{ kindLabel(entry.kind), title.title }) catch entry.heading;
    }
}

fn pruneKeyEquals(prune: Prune, session: []const u8, message: []const u8) bool {
    return std.mem.eql(u8, prune.session, session) and std.mem.eql(u8, prune.message, message);
}

fn resolvePruneTarget(a: std.mem.Allocator, io: std.Io, env: *const std.process.Environ.Map, entries: []const Entry, sources: []const Source, raw: []const u8) !Prune {
    var parts: [3][]const u8 = undefined;
    var count: usize = 0;
    var iter = std.mem.splitScalar(u8, raw, '/');
    while (iter.next()) |part| {
        if (count == 3) return error.InvalidSelector;
        parts[count] = part;
        count += 1;
    }
    if (count == 0) return error.InvalidSelector;
    if (count == 3) {
        if (parts[0].len == 0 or parts[1].len == 0 or parts[2].len == 0) return error.InvalidSelector;
        return .{ .harness = parts[0], .session = parts[1], .message = parts[2], .reason = "" };
    }
    if (count == 2) {
        if (parts[0].len == 0 or parts[1].len == 0) return error.InvalidSelector;
        return .{ .harness = "", .session = parts[0], .message = parts[1], .reason = "" };
    }
    // Bare message: resolve against the companion first, then local sources.
    var found: ?Prune = null;
    for (entries) |entry| {
        const message = entry.message orelse continue;
        if (!std.mem.eql(u8, message, parts[0])) continue;
        if (found != null) return error.MessageAmbiguous;
        found = .{ .harness = entry.harness orelse "", .session = entry.session, .message = message, .reason = "" };
    }
    for (sources) |source| {
        if (!std.mem.eql(u8, source.message, parts[0])) continue;
        if (found) |existing| {
            if (std.mem.eql(u8, existing.session, source.session)) continue;
            return error.MessageAmbiguous;
        }
        found = .{ .harness = source.harness, .session = source.session, .message = source.message, .reason = "" };
    }
    if (found == null) {
        // The message may live in a session that was not loaded yet. Use the same scan as view's bare --message.
        const all = try collect(a, io, env, "", null);
        for (all.items) |session| {
            for (session.messages) |message| {
                if (!std.mem.eql(u8, message.id, parts[0])) continue;
                if (found != null) return error.MessageAmbiguous;
                found = .{ .harness = session.harness, .session = session.id, .message = message.id, .reason = "" };
            }
        }
    }
    return found orelse error.MessageNotFound;
}

pub fn run(a: std.mem.Allocator, io: std.Io, home: []const u8, env: *const std.process.Environ.Map, args: []const []const u8) !Outcome {
    var path: []const u8 = "";
    var session_args: std.ArrayList([]const u8) = .empty;
    var message_args: std.ArrayList(MessageArg) = .empty;
    var prune_args: std.ArrayList([]const u8) = .empty;
    var unprune_args: std.ArrayList([]const u8) = .empty;
    var reason: []const u8 = "";
    var json_mode: JsonMode = .none;
    var dry_run = false;
    var no_titles = false;
    var inherit = true;
    var include_updates = false;
    var list_prunes = false;

    for (args) |arg| {
        if (std.mem.startsWith(u8, arg, "--session=")) {
            try session_args.append(a, arg["--session=".len..]);
        } else if (std.mem.startsWith(u8, arg, "--message=")) {
            const raw = arg["--message=".len..];
            try message_args.append(a, .{
                .raw = raw,
                .ref = view.parseMessageRef(raw) catch return usageFail(a, "invalid --message selector: {s}", .{raw}),
            });
        } else if (std.mem.startsWith(u8, arg, "--prune=")) {
            try prune_args.append(a, arg["--prune=".len..]);
        } else if (std.mem.startsWith(u8, arg, "--unprune=")) {
            try unprune_args.append(a, arg["--unprune=".len..]);
        } else if (std.mem.startsWith(u8, arg, "--reason=")) {
            reason = arg["--reason=".len..];
        } else if (std.mem.eql(u8, arg, "--json")) {
            json_mode = .all;
        } else if (std.mem.startsWith(u8, arg, "--json=")) {
            const value = arg["--json=".len..];
            if (std.ascii.eqlIgnoreCase(value, "all")) {
                json_mode = .all;
            } else if (std.ascii.eqlIgnoreCase(value, "changes")) {
                json_mode = .changes;
            } else {
                return usageFail(a, "invalid --json value: {s}", .{value});
            }
        } else if (std.mem.eql(u8, arg, "--dry-run")) {
            dry_run = true;
        } else if (std.mem.eql(u8, arg, "--no-titles")) {
            no_titles = true;
        } else if (std.mem.eql(u8, arg, "--inherit")) {
            inherit = true;
        } else if (std.mem.eql(u8, arg, "--no-inherit")) {
            inherit = false;
        } else if (std.mem.eql(u8, arg, "--include-updates")) {
            include_updates = true;
        } else if (std.mem.eql(u8, arg, "--no-include-updates")) {
            include_updates = false;
        } else if (std.mem.eql(u8, arg, "--prunes")) {
            list_prunes = true;
        } else if (std.mem.startsWith(u8, arg, "-")) {
            return usageFail(a, "unrecognised argument: {s}", .{arg});
        } else if (path.len == 0) {
            path = arg;
        } else {
            return usageFail(a, "unexpected argument: {s}", .{arg});
        }
    }
    if (path.len == 0) return usageFail(a, "missing companion path", .{});
    if (list_prunes and (json_mode != .none or dry_run or prune_args.items.len > 0 or unprune_args.items.len > 0)) {
        return usageFail(a, "--prunes is standalone", .{});
    }

    const stem = try stemOf(a, path);
    const prune_path = prunePath(a, env, stem) catch |err| switch (err) {
        error.HomeUnavailable => return fail(a, "the home directory is not set\n", .{}),
        else => return err,
    };

    var stderr: std.ArrayList(u8) = .empty;
    const existing_text = std.Io.Dir.cwd().readFileAlloc(io, path, a, @fromBackingInt(@intCast(@as(u64, 64 << 20)))) catch |err| switch (err) {
        error.FileNotFound => "",
        else => return err,
    };
    var entries: std.ArrayList(Entry) = .empty;
    try entries.appendSlice(a, parseEntries(a, existing_text) catch return fail(a, "invalid companion: {s}\n", .{path}));

    const prune_opt = loadPruneCache(a, io, prune_path) catch |err| switch (err) {
        error.InvalidPruneCache => return fail(a, "invalid prune cache: {s}\n", .{prune_path}),
        else => return err,
    };
    var prune_cache = prune_opt orelse PruneCache{};
    var legacy_paths: std.ArrayList([]const u8) = .empty;
    var legacy_titles: std.ArrayList(cache_mod.Title) = .empty;

    if (prune_opt == null) {
        const legacy_paths_all = try legacyCachePaths(a, env, home, stem);
        for (legacy_paths_all) |legacy_path| {
            const legacy = cache_mod.load(a, io, legacy_path) catch |err| switch (err) {
                error.FileNotFound => continue,
                error.InvalidCache => return fail(a, "invalid legacy cache: {s}\n", .{legacy_path}),
                else => return err,
            };
            for (legacy.titles.items) |title| try legacy_titles.append(a, title);
            for (legacy.prunes.items) |legacy_prune| {
                var exists = false;
                for (prune_cache.prunes.items) |prune| {
                    if (std.mem.eql(u8, prune.session, legacy_prune.session) and std.mem.eql(u8, prune.message, legacy_prune.message)) exists = true;
                }
                if (!exists) try prune_cache.prunes.append(a, .{
                    .harness = legacy_prune.harness,
                    .session = legacy_prune.session,
                    .message = legacy_prune.message,
                    .reason = legacy_prune.reason,
                });
            }
            try legacy_paths.append(a, legacy_path);
        }
    }

    for (legacy_titles.items) |title| applyLegacyTitle(a, entries.items, title);

    for (unprune_args.items) |raw| {
        const selector = parsePruneSelector(raw) catch return usageFail(a, "invalid --unprune selector: {s}", .{raw});
        var removed = false;
        var index: usize = 0;
        while (index < prune_cache.prunes.items.len) {
            if (pruneMatches(prune_cache.prunes.items[index], selector)) {
                _ = prune_cache.prunes.orderedRemove(index);
                removed = true;
                continue;
            }
            index += 1;
        }
        if (!removed) try stderr.appendSlice(a, try std.fmt.allocPrint(a, "warning: {s} is not in the prune cache\n", .{raw}));
    }

    var resolver = identity.Resolver.init(a, io, home, env);
    var target_map = std.StringHashMap(void).init(a);
    var targets: std.ArrayList(Target) = .empty;
    var entry_sessions = std.StringHashMap(void).init(a);
    for (entries.items) |entry| {
        try entry_sessions.put(entry.session, {});
        if (target_map.contains(entry.session)) continue;
        try target_map.put(entry.session, {});
        try targets.append(a, .{ .harness = entry.harness orelse "", .id = entry.session });
    }

    var required = std.StringHashMap(void).init(a);
    var whole_sessions = std.StringHashMap(void).init(a);
    for (session_args.items) |raw| {
        const target = parseTarget(raw);
        if (target.id.len == 0 or (target.harness.len == 0 and std.mem.indexOfScalar(u8, raw, '/') != null)) {
            return usageFail(a, "invalid --session selector: {s}", .{raw});
        }
        if (!target_map.contains(target.id)) {
            try target_map.put(target.id, {});
            try targets.append(a, target);
        }
        try required.put(target.id, {});
        try whole_sessions.put(target.id, {});
    }
    for (message_args.items) |item| {
        if (item.ref.session.len == 0) continue;
        if (!target_map.contains(item.ref.session)) {
            try target_map.put(item.ref.session, {});
            try targets.append(a, .{ .harness = item.ref.harness, .id = item.ref.session });
        }
        try required.put(item.ref.session, {});
    }
    if (inherit and session_args.items.len == 0) {
        const current = detectCurrent(a, io, env, &resolver) catch |err| switch (err) {
            error.SessionNotFound => return fail(a, "unable to detect the current session; pass --session=<id>\n", .{}),
            error.AgentDetectUnavailable => return fail(a, "agent-detect is required to detect the current session; install it or pass --session\n", .{}),
            error.HarnessUnavailable => return fail(a, "unable to detect the current harness; pass --session=<id>\n", .{}),
            error.SqliteUnavailable => return fail(a, "sqlite3 is not installed — harness session stores were not read\n", .{}),
            else => return err,
        };
        if (!target_map.contains(current.id)) {
            try target_map.put(current.id, {});
            try targets.append(a, .{ .harness = current.harness, .id = current.id });
        }
        try required.put(current.id, {});
        try whole_sessions.put(current.id, {});
    }

    var loaded: std.ArrayList(model.Session) = .empty;
    var sources: std.ArrayList(Source) = .empty;
    var source_map = std.StringHashMap(Source).init(a);
    var loaded_ids = std.StringHashMap(void).init(a);
    for (targets.items) |target| {
        if (loaded_ids.contains(target.id)) continue;
        const found = collect(a, io, env, target.harness, .{ .id = target.id }) catch |err| switch (err) {
            error.SqliteUnavailable => return fail(a, "sqlite3 is not installed — harness session stores were not read\n", .{}),
            else => return err,
        };
        if (found.items.len == 0) {
            if (required.contains(target.id)) return fail(a, "session not found: {s}\n", .{target.id});
            continue;
        }
        if (found.items.len > 1 and target.harness.len == 0) {
            return fail(a, "session id is ambiguous; pass --session=<harness>/<id>: {s}\n", .{target.id});
        }
        try appendLoadedSession(a, &loaded, &sources, &source_map, &loaded_ids, found.items[0]);
    }

    // Resolve --message selectors after their sessions and local sources are loaded.
    var selected = std.StringHashMap(void).init(a);
    for (message_args.items) |item| {
        const ref = item.ref;
        if (ref.session.len > 0) {
            var session_index: ?usize = null;
            for (loaded.items, 0..) |session, index| {
                if (!std.mem.eql(u8, session.id, ref.session)) continue;
                if (ref.harness.len > 0 and !std.mem.eql(u8, session.harness, ref.harness)) continue;
                session_index = index;
                break;
            }
            const index = session_index orelse return fail(a, "session not found: {s}\n", .{ref.session});
            const session = loaded.items[index];
            var found = false;
            for (session.messages) |message| {
                if (!std.mem.eql(u8, message.id, ref.message)) continue;
                if (found) return fail(a, "message id is ambiguous within {s}: {s}\n", .{ session.id, ref.message });
                found = true;
            }
            if (!found) return fail(a, "message not found: {s}\n", .{item.raw});
            try selected.put(try keyOf(a, session.id, ref.message), {});
            continue;
        }

        var match_session: ?[]const u8 = null;
        var matches: usize = 0;
        for (loaded.items) |session| {
            for (session.messages) |message| {
                if (!std.mem.eql(u8, message.id, ref.message)) continue;
                matches += 1;
                match_session = session.id;
            }
        }
        if (matches == 0) {
            for (entries.items) |entry| {
                const message = entry.message orelse continue;
                if (!std.mem.eql(u8, message, ref.message)) continue;
                matches += 1;
                match_session = entry.session;
            }
        }
        if (matches == 0) {
            const all = collect(a, io, env, ref.harness, null) catch |err| switch (err) {
                error.SqliteUnavailable => return fail(a, "sqlite3 is not installed — harness session stores were not read\n", .{}),
                else => return err,
            };
            for (all.items) |session| {
                var session_matches: usize = 0;
                for (session.messages) |message| {
                    if (!std.mem.eql(u8, message.id, ref.message)) continue;
                    session_matches += 1;
                    matches += 1;
                    match_session = session.id;
                }
                if (session_matches > 0) try appendLoadedSession(a, &loaded, &sources, &source_map, &loaded_ids, session);
            }
        }
        if (matches == 0) return fail(a, "message not found: {s}\n", .{item.raw});
        if (matches > 1) return fail(a, "message id is ambiguous; pass --message=<session>/<id>: {s}\n", .{item.raw});
        try selected.put(try keyOf(a, match_session.?, ref.message), {});
    }

    for (prune_args.items) |raw| {
        const target = resolvePruneTarget(a, io, env, entries.items, sources.items, raw) catch |err| switch (err) {
            error.InvalidSelector => return usageFail(a, "invalid --prune selector: {s}", .{raw}),
            error.MessageNotFound => return fail(a, "message not found for --prune: {s}\n", .{raw}),
            error.MessageAmbiguous => return fail(a, "message id is ambiguous for --prune: {s}\n", .{raw}),
            error.SqliteUnavailable => return fail(a, "sqlite3 is not installed — harness session stores were not read\n", .{}),
            else => return err,
        };
        var exists = false;
        for (prune_cache.prunes.items) |prune| {
            if (pruneKeyEquals(prune, target.session, target.message)) exists = true;
        }
        if (!exists) {
            try prune_cache.prunes.append(a, .{
                .harness = target.harness,
                .session = target.session,
                .message = target.message,
                .reason = reason,
            });
        }
    }

    if (list_prunes) {
        var out: std.ArrayList(u8) = .empty;
        for (prune_cache.prunes.items) |prune| {
            try out.appendSlice(a, "{\"harness\":");
            try appendJsonString(a, &out, prune.harness);
            try out.appendSlice(a, ",\"session\":");
            try appendJsonString(a, &out, prune.session);
            try out.appendSlice(a, ",\"message\":");
            try appendJsonString(a, &out, prune.message);
            try out.appendSlice(a, ",\"reason\":");
            try appendJsonString(a, &out, prune.reason);
            try out.appendSlice(a, "}\n");
        }
        return .{ .stdout = try out.toOwnedSlice(a), .stderr = try stderr.toOwnedSlice(a) };
    }

    var redactor = redact.Redactor.init(a, io, env);
    var title_gen = title_mod.Generator.init(a, io, env);
    var titles_available = !no_titles;
    if (titles_available and !title_gen.available()) {
        titles_available = false;
        try stderr.appendSlice(a, "warning: Desert Ant Title is not installed; missing titles will stay untitled\n");
    }

    // Hydrate existing entries from canonical local sources.
    for (entries.items) |*entry| {
        const message = entry.message orelse {
            try stderr.appendSlice(a, try std.fmt.allocPrint(a, "warning: entry in {s} has no message id; hydration and pruning are limited\n", .{entry.session}));
            continue;
        };
        const key = try keyOf(a, entry.session, message);
        if (source_map.get(key)) |source| {
            entry.source_body = source.body;
            if (entry.harness == null) entry.harness = source.harness;
            if (entry.time == null) {
                if (source.time) |time| {
                    entry.time = time;
                    entry.meta = try entryWithTime(a, entry.meta, time);
                }
            }
        }
        if (entry.title == null and titles_available) {
            const generated = title_gen.apply(entry.body) catch null;
            if (generated) |value| {
                entry.title = value;
                entry.heading = try entryWithHeading(a, entry.kind, value);
            }
        }
    }

    // Whole-session targets add every missing message. Message-only targets add just their selection.
    for (loaded.items) |session| {
        const advance_all = whole_sessions.contains(session.id) or (inherit and entry_sessions.contains(session.id));
        for (session.messages, 0..) |message, message_index| {
            if (message.id.len == 0) continue;
            const key = try keyOf(a, session.id, message.id);
            if (!advance_all and !selected.contains(key)) continue;
            if (pruneContains(prune_cache, session.id, message.id)) continue;
            if (source_map.contains(key)) {
                var exists = false;
                for (entries.items) |entry| {
                    const existing_message = entry.message orelse continue;
                    if (std.mem.eql(u8, entry.session, session.id) and std.mem.eql(u8, existing_message, message.id)) exists = true;
                }
                if (exists) continue;
            }
            const body_filter: ?render.BodyFilter = redactor.bodyFilter();
            const title_filter: ?render.TitleFilter = if (titles_available) title_gen.titleFilter() else null;
            var options = render.Options{
                .include_summaries = true,
                .include_updates = include_updates,
                .include_time = true,
                .strict = true,
                .agent = resolver.agentResolver(),
                .body = body_filter,
                .title = title_filter,
            };
            const rendered = render.entryText(a, session, message, message_index, options) catch |err| switch (err) {
                error.RedactUnavailable, error.RedactFailed => return .{ .exit = 1, .stderr = redactor.last_error },
                error.TitleUnavailable, error.TitleFailed => blk: {
                    options.title = null;
                    break :blk try render.entryText(a, session, message, message_index, options);
                },
                else => return err,
            };
            const rendered_entry = rendered orelse continue;
            const parsed = parseEntries(a, rendered_entry) catch return fail(a, "unable to parse rendered entry for {s}\n", .{message.id});
            if (parsed.len == 0) continue;
            var new_entry = parsed[0];
            new_entry.added = true;
            new_entry.ordinal = entries.items.len;
            new_entry.source_body = message.content;
            try entries.append(a, new_entry);
        }
    }

    // Remove pruned entries and collect them for the JSON representation.
    var pruned_entries: std.ArrayList(Entry) = .empty;
    for (entries.items) |*entry| {
        const message = entry.message orelse continue;
        if (pruneContains(prune_cache, entry.session, message)) {
            entry.removed = true;
            if (!entry.added) try pruned_entries.append(a, entry.*);
        }
    }
    var visible: std.ArrayList(Entry) = .empty;
    for (entries.items) |entry| {
        if (entry.removed) continue;
        try visible.append(a, entry);
    }

    var all_timed = true;
    for (visible.items) |entry| {
        if (entry.time == null) all_timed = false;
    }
    if (all_timed and visible.items.len > 1) {
        std.mem.sort(Entry, visible.items, {}, struct {
            fn lessThan(_: void, left: Entry, right: Entry) bool {
                const order = std.mem.order(u8, left.time.?, right.time.?);
                if (order == .lt) return true;
                if (order == .gt) return false;
                return left.ordinal < right.ordinal;
            }
        }.lessThan);
    }

    const serialized = try serializeEntries(a, visible.items);

    if (!dry_run) {
        if (!std.mem.eql(u8, existing_text, serialized)) {
            writeAtomic(a, io, path, serialized, false) catch |err| return fail(a, "unable to write companion {s}: {s}\n", .{ path, @errorName(err) });
        }
        const prune_text = try savePruneCache(a, prune_cache);
        writeAtomic(a, io, prune_path, prune_text, true) catch |err| return fail(a, "unable to write prune cache {s}: {s}\n", .{ prune_path, @errorName(err) });
        for (legacy_paths.items) |legacy_path| {
            std.Io.Dir.cwd().deleteFile(io, legacy_path) catch |err| {
                try stderr.appendSlice(a, try std.fmt.allocPrint(a, "warning: unable to remove legacy cache {s}: {s}\n", .{ legacy_path, @errorName(err) }));
            };
        }
    }

    if (json_mode != .none) {
        var out: std.ArrayList(u8) = .empty;
        for (visible.items) |entry| {
            const state: State = if (entry.added) .added else .kept;
            if (json_mode == .changes and state == .kept) continue;
            try writeJsonEntry(a, &out, entry, state, source_map.get(try keyOf(a, entry.session, entry.message orelse "")), dry_run);
        }
        for (pruned_entries.items) |entry| {
            try writeJsonEntry(a, &out, entry, .pruned, source_map.get(try keyOf(a, entry.session, entry.message orelse "")), dry_run);
        }
        return .{ .stdout = try out.toOwnedSlice(a), .stderr = try stderr.toOwnedSlice(a) };
    }

    if (dry_run) {
        return .{ .stdout = serialized, .stderr = try stderr.toOwnedSlice(a) };
    }

    return .{ .stderr = try stderr.toOwnedSlice(a) };
}

fn writeJsonEntry(a: std.mem.Allocator, out: *std.ArrayList(u8), entry: Entry, state: State, source: ?Source, dry_run: bool) !void {
    const harness = entry.harness orelse if (source) |value| value.harness else null;
    const time = entry.time orelse if (source) |value| value.time else null;
    const title: ?[]const u8 = if (state == .pruned) null else entry.title;
    const body: ?[]const u8 = if (state == .pruned) null else entry.body;
    var redactions: ?bool = null;
    if (state != .pruned) {
        if (source) |value| {
            if (state == .kept or !dry_run) redactions = bodiesDiffer(value.body, entry.body);
        }
    }
    try out.appendSlice(a, "{\"harness\":");
    try appendJsonNullableString(a, out, harness);
    try out.appendSlice(a, ",\"session\":");
    try appendJsonString(a, out, entry.session);
    try out.appendSlice(a, ",\"message\":");
    try appendJsonNullableString(a, out, entry.message);
    try out.appendSlice(a, ",\"body\":");
    try appendJsonNullableString(a, out, body);
    try out.appendSlice(a, ",\"time\":");
    try appendJsonNullableString(a, out, time);
    try out.appendSlice(a, ",\"title\":");
    try appendJsonNullableString(a, out, title);
    try out.appendSlice(a, ",\"redactions\":");
    if (redactions) |value| {
        try out.appendSlice(a, if (value) "true" else "false");
    } else {
        try out.appendSlice(a, "null");
    }
    try out.appendSlice(a, ",\"state\":");
    try appendJsonString(a, out, stateLabel(state));
    try out.appendSlice(a, "}\n");
}

test "parseEntries skips headings inside fences and preserves body trailing spaces" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const text =
        "# prompt: One\n\n``` json\n{ \"harness\": \"opencode\", \"session\": \"s\", \"message\": \"m1\" }\n```\n\nbody one  \n\n---\n\n# response\n\n``` json\n{ \"agent\": \"a\", \"session\": \"s\", \"message\": \"m2\" }\n```\n\n``` text\n# prompt: not an entry\n```\n\nbody two\n";
    const entries = try parseEntries(a, text);
    try std.testing.expectEqual(@as(usize, 2), entries.len);
    try std.testing.expectEqualStrings("m1", entries[0].message.?);
    try std.testing.expectEqualStrings("One", entries[0].title.?);
    try std.testing.expectEqualStrings("body one  ", entries[0].body);
    try std.testing.expectEqualStrings("m2", entries[1].message.?);
    try std.testing.expectEqualStrings("``` text\n# prompt: not an entry\n```\n\nbody two", entries[1].body);
    const serialized = try serializeEntries(a, entries);
    try std.testing.expect(std.mem.indexOf(u8, serialized, "body one  ") != null);
}

test "parseEntries keeps headings inside a longer nested fence as body text" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const text =
        "# response: One\n\n``` json\n{ \"agent\": \"a\", \"session\": \"s\", \"message\": \"m1\" }\n```\n\n````markdown\n# prompt: not an entry\n\n``` json\n{ \"harness\": \"opencode\", \"session\": \"s\", \"message\": \"m2\" }\n```\n\n---\n\n# response: not an entry either\n\n``` json\n{ \"agent\": \"a\", \"session\": \"s\", \"message\": \"m3\" }\n```\n````\n\nbody tail\n";
    const entries = try parseEntries(a, text);
    try std.testing.expectEqual(@as(usize, 1), entries.len);
    try std.testing.expectEqualStrings("m1", entries[0].message.?);
    try std.testing.expectEqualStrings("One", entries[0].title.?);
    try std.testing.expect(std.mem.indexOf(u8, entries[0].body, "````markdown\n# prompt: not an entry") != null);
    try std.testing.expect(std.mem.indexOf(u8, entries[0].body, "# response: not an entry either") != null);
    try std.testing.expect(std.mem.indexOf(u8, entries[0].body, "body tail") != null);
}

test "entryWithTime inserts the field before the metadata close" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const meta = "{ \"harness\": \"opencode\", \"session\": \"s\", \"message\": \"m\" }";
    const updated = try entryWithTime(a, meta, "2026-12-04T00:40:08.453Z");
    try std.testing.expectEqualStrings("{ \"harness\": \"opencode\", \"session\": \"s\", \"message\": \"m\", \"time\": \"2026-12-04T00:40:08.453Z\" }", updated);
    const again = try entryWithTime(a, updated, "2026-12-04T00:40:09.000Z");
    try std.testing.expectEqualStrings(updated, again);
}

test "prune selectors match by message, session, or harness" {
    const prune = Prune{ .harness = "opencode", .session = "ses_1", .message = "msg_1", .reason = "" };
    try std.testing.expect(pruneMatches(prune, try parsePruneSelector("msg_1")));
    try std.testing.expect(pruneMatches(prune, try parsePruneSelector("ses_1/msg_1")));
    try std.testing.expect(pruneMatches(prune, try parsePruneSelector("opencode/ses_1/msg_1")));
    try std.testing.expect(!pruneMatches(prune, try parsePruneSelector("ses_2/msg_1")));
    try std.testing.expect(!pruneMatches(prune, try parsePruneSelector("opencode/ses_2/msg_1")));
}
