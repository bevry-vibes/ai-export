// Unless explicitly acquired and licensed from Licensor under another
// license, the contents of this file are subject to the Reciprocal Public
// License ("RPL") Version 1.5, or subsequent versions as allowed by the RPL,
// and You may not copy or use this file in either source code or executable
// form, except in compliance with the terms and conditions of the RPL.
//
// All software distributed under the RPL is provided strictly on an "AS IS" basis, WITHOUT WARRANTY OF ANY KIND. See LICENSE.md (RPL-1.5).

const std = @import("std");
const desertant = @import("desertant.zig");
const exec = @import("exec.zig");
const model = @import("model.zig");
const render = @import("render.zig");
const cache_mod = @import("cache.zig");
const tool = @import("tool.zig");

const unavailable =
    "Desert Ant Title is required to title session entries.\n" ++
    "Install the Desert Ant CLI from https://desertant.com/models/title/ or pass --no-titles.\n";

/// Runs Desert Ant Title over message bodies. Only the short `title` field is read; the longer `description` is ignored for the heading.
pub const Generator = struct {
    a: std.mem.Allocator,
    io: std.Io,
    env: *const std.process.Environ.Map,
    exe: ?[]const u8 = null,
    mcp: desertant.Client,
    last_error: []const u8 = "",

    pub fn init(a: std.mem.Allocator, io: std.Io, env: *const std.process.Environ.Map) Generator {
        return .{ .a = a, .io = io, .env = env, .mcp = desertant.Client.init(a, io, env) };
    }

    pub fn deinit(self: *Generator) void {
        self.mcp.deinit();
    }

    pub fn apply(self: *Generator, text: []const u8) !?[]const u8 {
        self.last_error = "";
        if (std.mem.trim(u8, text, " \t\r\n").len == 0) return null;

        if (try self.mcp.call("desertant_title", text)) |value| {
            const result = self.titleFromValue(value) catch |err| switch (err) {
                error.TitleFailed => null,
                else => return err,
            };
            if (result) |title| return title;
        }

        if (self.exe) |cached| {
            const cached_result = self.run(cached, text) catch |err| switch (err) {
                error.TitleFailed => null,
                else => return err,
            };
            if (cached_result) |value| return value;
        }
        const names = [_][]const u8{ "desertant", "da" };
        for (names) |name| {
            const exe = (try tool.find(self.a, self.io, self.env, "DESERTANT", name)) orelse continue;
            if (self.exe) |cached| {
                if (std.mem.eql(u8, cached, exe)) continue;
            }
            const result = self.run(exe, text) catch |err| switch (err) {
                error.TitleFailed => null,
                else => return err,
            };
            if (result) |value| {
                self.exe = exe;
                return value;
            }
        }
        if (self.last_error.len == 0) self.last_error = unavailable;
        return error.TitleUnavailable;
    }

    /// Whether the Desert Ant CLI resolves on this host.
    /// Used before a transcript is rendered so a missing optional tool prints one warning and falls back to untitled headings instead of aborting the whole session.
    pub fn available(self: *Generator) bool {
        if (self.exe != null) return true;
        const names = [_][]const u8{ "desertant", "da" };
        for (names) |name| {
            const found = tool.find(self.a, self.io, self.env, "DESERTANT", name) catch return false;
            if (found) |exe| {
                self.exe = exe;
                return true;
            }
        }
        return false;
    }

    /// `null` means "not found on this candidate"; a real failure returns an error.
    fn run(self: *Generator, exe: []const u8, text: []const u8) !?[]const u8 {
        const argv = [_][]const u8{ exe, "title", "--json", "--quiet" };
        const result = exec.run(self.a, self.io, &argv, text) catch |err| switch (err) {
            error.FileNotFound => return null,
            else => return err,
        };
        if (result.code != 0) {
            self.last_error = std.fmt.allocPrint(self.a, "desertant title failed ({s}): {s}\n", .{
                exe,
                std.mem.trim(u8, result.stderr, " \t\r\n"),
            }) catch "desertant title failed\n";
            return error.TitleFailed;
        }
        const parsed = std.json.parseFromSlice(std.json.Value, self.a, result.stdout, .{}) catch {
            self.last_error = "desertant title returned invalid JSON\n";
            return error.TitleFailed;
        };
        return try self.titleFromValue(parsed.value);
    }

    fn titleFromValue(self: *Generator, value: std.json.Value) !?[]const u8 {
        if (value != .object) {
            self.last_error = "desertant title returned an unexpected JSON value\n";
            return error.TitleFailed;
        }
        const raw = model.jstr(value.object, "title") orelse {
            self.last_error = "desertant title returned no title\n";
            return error.TitleFailed;
        };
        const title = try clean(self.a, raw);
        if (title.len == 0) return null;
        return title;
    }

    fn filterThunk(ctx: *anyopaque, harness: []const u8, session: []const u8, message: []const u8, text: []const u8) anyerror!?[]const u8 {
        _ = harness;
        _ = session;
        _ = message;
        const self: *Generator = @ptrCast(@alignCast(ctx));
        return self.apply(text);
    }

    pub fn titleFilter(self: *Generator) render.TitleFilter {
        return .{ .ctx = self, .filter_fn = filterThunk };
    }
};

/// Cache-aware title resolver: reuse a remembered title for a message, and record every newly generated one for the next regeneration.
pub const Cached = struct {
    cache: *cache_mod.Cache,
    generator: *Generator,

    pub fn apply(self: *Cached, harness: []const u8, session: []const u8, message: []const u8, text: []const u8) !?[]const u8 {
        if (self.cache.titleFor(harness, session, message)) |title| return title;
        const title = try self.generator.apply(text);
        if (title) |value| try self.cache.putTitle(self.generator.a, harness, session, message, value);
        return title;
    }

    fn filterThunk(ctx: *anyopaque, harness: []const u8, session: []const u8, message: []const u8, text: []const u8) anyerror!?[]const u8 {
        const self: *Cached = @ptrCast(@alignCast(ctx));
        return self.apply(harness, session, message, text);
    }

    pub fn titleFilter(self: *Cached) render.TitleFilter {
        return .{ .ctx = self, .filter_fn = filterThunk };
    }
};

/// One line, no wrapping quotes, no trailing period, capped for a heading.
fn clean(a: std.mem.Allocator, raw: []const u8) ![]const u8 {
    var line: []const u8 = "";
    var lines = std.mem.splitScalar(u8, raw, '\n');
    while (lines.next()) |candidate| {
        const trimmed = std.mem.trim(u8, candidate, " \t\r");
        if (trimmed.len > 0) {
            line = trimmed;
            break;
        }
    }
    if (line.len >= 2) {
        const first = line[0];
        if ((first == '"' or first == '\'' or first == '“' or first == '‘') and line[line.len - 1] == first) {
            line = std.mem.trim(u8, line[1 .. line.len - 1], " \t");
        }
    }
    while (line.len > 0 and line[line.len - 1] == '.') line = line[0 .. line.len - 1];
    if (line.len > 120) {
        const cut = std.mem.lastIndexOfScalar(u8, line[0..120], ' ') orelse 117;
        line = line[0..cut];
    }
    var out: std.ArrayList(u8) = .empty;
    var pending_space = false;
    for (line) |c| {
        if (std.ascii.isWhitespace(c)) {
            pending_space = out.items.len > 0;
            continue;
        }
        if (pending_space) try out.append(a, ' ');
        pending_space = false;
        try out.append(a, c);
    }
    return out.toOwnedSlice(a);
}

test "clean keeps one line, drops wrapping quotes and the trailing period" {
    const a = std.testing.allocator;
    const one = try clean(a, "  \"A short title.\"  ");
    defer a.free(one);
    try std.testing.expectEqualStrings("A short title", one);
    const multiline = try clean(a, "\n\nFirst line\nSecond line\n");
    defer a.free(multiline);
    try std.testing.expectEqualStrings("First line", multiline);
    const long = try clean(a, "one two three four five six seven eight nine ten eleven twelve thirteen fourteen fifteen sixteen seventeen eighteen nineteen twenty twentyone twentytwo twentythree twentyfour twentyfive");
    defer a.free(long);
    try std.testing.expect(long.len <= 120);
    try std.testing.expect(long.len > 0);
}

test "available is false without a Desert Ant CLI and true with one" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var env = std.process.Environ.Map.init(a);
    try env.put("PATH", "/nonexistent");
    var missing = Generator.init(a, std.testing.io, &env);
    try std.testing.expect(!missing.available());

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "desertant", .data = "" });
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "desertant.exe", .data = "" });
    const dir = try std.fs.path.join(a, &.{ std.testing.TmpDir.parent_dir_path, tmp.sub_path[0..] });
    try env.put("PATH", dir);
    var found = Generator.init(a, std.testing.io, &env);
    try std.testing.expect(found.available());
}
