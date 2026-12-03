// Unless explicitly acquired and licensed from Licensor under another
// license, the contents of this file are subject to the Reciprocal Public
// License ("RPL") Version 1.5, or subsequent versions as allowed by the RPL,
// and You may not copy or use this file in either source code or executable
// form, except in compliance with the terms and conditions of the RPL.
//
// All software distributed under the RPL is provided strictly on an "AS IS" basis, WITHOUT WARRANTY OF ANY KIND. See LICENSE.md (RPL-1.5).

const std = @import("std");

pub const Prune = struct {
    harness: []const u8,
    session: []const u8,
    message: []const u8,
    reason: []const u8,
};

pub const Title = struct {
    harness: []const u8,
    session: []const u8,
    message: []const u8,
    title: []const u8,
};

/// A plan's local working cache. It holds the message ids pruned from that
/// plan's companion (with reasons) and the heading titles already generated
/// for it, so regeneration never repeats either decision. The file lives
/// outside the repository and is never committed.
pub const Cache = struct {
    titles: std.ArrayList(Title) = .empty,
    prunes: std.ArrayList(Prune) = .empty,

    pub fn containsPrune(self: Cache, harness: []const u8, session: []const u8, message: []const u8) bool {
        for (self.prunes.items) |entry| {
            if (std.mem.eql(u8, entry.harness, harness) and
                std.mem.eql(u8, entry.session, session) and
                std.mem.eql(u8, entry.message, message)) return true;
        }
        return false;
    }

    pub fn titleFor(self: Cache, harness: []const u8, session: []const u8, message: []const u8) ?[]const u8 {
        if (message.len == 0) return null;
        for (self.titles.items) |entry| {
            if (std.mem.eql(u8, entry.harness, harness) and
                std.mem.eql(u8, entry.session, session) and
                std.mem.eql(u8, entry.message, message)) return entry.title;
        }
        return null;
    }

    pub fn putTitle(self: *Cache, a: std.mem.Allocator, harness: []const u8, session: []const u8, message: []const u8, title: []const u8) !void {
        if (message.len == 0 or title.len == 0) return;
        if (self.titleFor(harness, session, message) != null) return;
        try self.titles.append(a, .{ .harness = harness, .session = session, .message = message, .title = title });
    }

    /// Write the cache back after titles have been added. Creates the parent
    /// directory so a fresh per-plan cache path works without manual setup.
    pub fn save(self: Cache, a: std.mem.Allocator, io: std.Io, path: []const u8) !void {
        var root = std.json.ObjectMap.empty;
        var titles = std.json.Array.init(a);
        for (self.titles.items) |entry| {
            try titles.append(try tupleValue(a, entry.harness, entry.session, entry.message, entry.title));
        }
        try root.put(a, "titles", .{ .array = titles });
        var prunes = std.json.Array.init(a);
        for (self.prunes.items) |entry| {
            try prunes.append(try tupleValue(a, entry.harness, entry.session, entry.message, entry.reason));
        }
        try root.put(a, "prunes", .{ .array = prunes });
        const doc: std.json.Value = .{ .object = root };
        const text = try std.json.Stringify.valueAlloc(a, doc, .{ .whitespace = .indent_2 });
        if (std.fs.path.dirname(path)) |dir| {
            if (std.Io.Dir.cwd().openDir(io, dir, .{})) |existing| {
                existing.close(io);
            } else |_| {
                try std.Io.Dir.cwd().createDirPath(io, dir);
            }
        }
        try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = text });
    }
};

pub const Error = error{InvalidCache};

/// Read and parse a cache file. Callers report the path on failure.
pub fn load(a: std.mem.Allocator, io: std.Io, path: []const u8) !Cache {
    const text = try std.Io.Dir.cwd().readFileAlloc(io, path, a, @fromBackingInt(@intCast(@as(u64, 16 << 20))));
    return parse(a, text);
}

fn parseTuple(a: std.mem.Allocator, item: std.json.Value) ![]const []const u8 {
    if (item != .array or item.array.items.len != 4) return Error.InvalidCache;
    const fields = try a.alloc([]const u8, 4);
    for (item.array.items, 0..) |field, i| {
        if (field != .string) return Error.InvalidCache;
        fields[i] = field.string;
    }
    if (fields[0].len == 0 or fields[1].len == 0 or fields[2].len == 0) return Error.InvalidCache;
    return fields;
}

pub fn parse(a: std.mem.Allocator, text: []const u8) !Cache {
    const parsed = std.json.parseFromSlice(std.json.Value, a, text, .{}) catch return Error.InvalidCache;
    if (parsed.value != .object) return Error.InvalidCache;
    var cache = Cache{};

    if (parsed.value.object.get("titles")) |titles| {
        if (titles != .array) return Error.InvalidCache;
        for (titles.array.items) |item| {
            const fields = try parseTuple(a, item);
            if (fields[3].len == 0) return Error.InvalidCache;
            try cache.titles.append(a, .{ .harness = fields[0], .session = fields[1], .message = fields[2], .title = fields[3] });
        }
    }
    if (parsed.value.object.get("prunes")) |prunes| {
        if (prunes != .array) return Error.InvalidCache;
        for (prunes.array.items) |item| {
            const fields = try parseTuple(a, item);
            try cache.prunes.append(a, .{ .harness = fields[0], .session = fields[1], .message = fields[2], .reason = fields[3] });
        }
    }
    return cache;
}

fn tupleValue(a: std.mem.Allocator, one: []const u8, two: []const u8, three: []const u8, four: []const u8) !std.json.Value {
    var row = std.json.Array.init(a);
    try row.append(.{ .string = one });
    try row.append(.{ .string = two });
    try row.append(.{ .string = three });
    try row.append(.{ .string = four });
    return .{ .array = row };
}
