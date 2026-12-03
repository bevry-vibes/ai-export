// Unless explicitly acquired and licensed from Licensor under another
// license, the contents of this file are subject to the Reciprocal Public
// License ("RPL") Version 1.5, or subsequent versions as allowed by the RPL,
// and You may not copy or use this file in either source code or executable
// form, except in compliance with the terms and conditions of the RPL.
//
// All software distributed under the RPL is provided strictly on an "AS IS" basis, WITHOUT WARRANTY OF ANY KIND. See LICENSE.md (RPL-1.5).

const std = @import("std");
const platform = @import("platform.zig");

fn exists(io: std.Io, path: []const u8) bool {
    _ = std.Io.Dir.cwd().statFile(io, path, .{}) catch return false;
    return true;
}

fn hasSeparator(name: []const u8) bool {
    return std.mem.indexOfAny(u8, name, "/\\") != null;
}

fn delimiter(os: platform.Os) u8 {
    return if (os == .windows) std.fs.path.delimiter_windows else std.fs.path.delimiter_posix;
}

fn searchPath(a: std.mem.Allocator, io: std.Io, env: *const std.process.Environ.Map, os: platform.Os, name: []const u8) !?[]const u8 {
    const path = env.get("PATH") orelse return null;
    const names = try platform.executableNames(a, os, name);
    var it = std.mem.splitScalar(u8, path, delimiter(os));
    while (it.next()) |dir_raw| {
        const dir = std.mem.trim(u8, dir_raw, "\"");
        if (dir.len == 0) continue;
        for (names) |candidate_name| {
            const candidate = try std.fs.path.join(a, &.{ dir, candidate_name });
            if (exists(io, candidate)) return candidate;
        }
    }
    return null;
}

/// Resolve an executable using the documented override variable first, then PATH.
/// On Windows each bare name is tried with the usual executable suffixes.
/// Returns null when the tool is absent; callers decide whether that is fatal or whether a fallback flag applies.
pub fn findForOs(a: std.mem.Allocator, io: std.Io, env: *const std.process.Environ.Map, os: platform.Os, override_key: ?[]const u8, name: []const u8) !?[]const u8 {
    if (override_key) |key| {
        if (env.get(key)) |value_raw| {
            const value = std.mem.trim(u8, value_raw, " \t\r\n");
            if (value.len > 0) {
                if (hasSeparator(value)) {
                    if (exists(io, value)) return try a.dupe(u8, value);
                } else if (try searchPath(a, io, env, os, value)) |found| {
                    return found;
                }
            }
        }
    }
    if (hasSeparator(name)) {
        if (exists(io, name)) return try a.dupe(u8, name);
        return null;
    }
    return searchPath(a, io, env, os, name);
}

pub fn find(a: std.mem.Allocator, io: std.Io, env: *const std.process.Environ.Map, override_key: ?[]const u8, name: []const u8) !?[]const u8 {
    return findForOs(a, io, env, platform.currentOs(), override_key, name);
}

pub fn require(a: std.mem.Allocator, io: std.Io, env: *const std.process.Environ.Map, override_key: ?[]const u8, name: []const u8) ![]const u8 {
    return (try find(a, io, env, override_key, name)) orelse error.ToolUnavailable;
}

/// Windows `CreateProcess` cannot start a `.cmd` or `.bat` file directly. The caller passes the resolved executable and its arguments; this helper returns an argv that starts through `cmd.exe` when needed.
pub fn commandArgvForOs(a: std.mem.Allocator, env: *const std.process.Environ.Map, os: platform.Os, exe: []const u8, args: []const []const u8) ![]const []const u8 {
    const extension = std.fs.path.extension(exe);
    const batch = os == .windows and
        (std.ascii.eqlIgnoreCase(extension, ".cmd") or std.ascii.eqlIgnoreCase(extension, ".bat"));
    if (!batch) {
        const argv = try a.alloc([]const u8, args.len + 1);
        argv[0] = exe;
        @memcpy(argv[1..], args);
        return argv;
    }
    const comspec = env.get("COMSPEC") orelse "cmd.exe";
    const argv = try a.alloc([]const u8, args.len + 5);
    argv[0] = comspec;
    argv[1] = "/d";
    argv[2] = "/s";
    argv[3] = "/c";
    argv[4] = exe;
    @memcpy(argv[5..], args);
    return argv;
}

pub fn commandArgv(a: std.mem.Allocator, env: *const std.process.Environ.Map, exe: []const u8, args: []const []const u8) ![]const []const u8 {
    return commandArgvForOs(a, env, platform.currentOs(), exe, args);
}

test "find resolves an executable through a fake PATH" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "demo-tool", .data = "#!/bin/sh\n" });
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "demo-tool.exe", .data = "" });
    const dir = try std.fs.path.join(a, &.{ std.testing.TmpDir.parent_dir_path, tmp.sub_path[0..] });

    var env = std.process.Environ.Map.init(a);
    try env.put("PATH", dir);
    const found = (try findForOs(a, std.testing.io, &env, platform.currentOs(), null, "demo-tool")).?;
    try std.testing.expect(std.mem.indexOf(u8, found, "demo-tool") != null);
}

test "Windows command names prefer native images and batch files are wrapped" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const names = try platform.executableNames(a, .windows, "kilo");
    try std.testing.expectEqualStrings("kilo.exe", names[0]);
    try std.testing.expectEqualStrings("kilo.cmd", names[2]);

    var env = std.process.Environ.Map.init(a);
    try env.put("COMSPEC", "C:\\Windows\\System32\\cmd.exe");
    const plain = try commandArgvForOs(a, &env, .windows, "C:\\tools\\opencode.exe", &.{ "session", "delete" });
    try std.testing.expectEqualStrings("C:\\tools\\opencode.exe", plain[0]);
    const batch = try commandArgvForOs(a, &env, .windows, "C:\\tools\\kilo.cmd", &.{ "session", "delete" });
    try std.testing.expectEqualStrings("C:\\Windows\\System32\\cmd.exe", batch[0]);
    try std.testing.expectEqualStrings("/c", batch[3]);
    try std.testing.expectEqualStrings("C:\\tools\\kilo.cmd", batch[4]);
}

test "the documented override wins and a missing override falls through to PATH" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "override-tool", .data = "" });
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "fallback-tool", .data = "" });
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "fallback-tool.exe", .data = "" });
    const dir = try std.fs.path.join(a, &.{ std.testing.TmpDir.parent_dir_path, tmp.sub_path[0..] });
    const override = try std.fs.path.join(a, &.{ dir, "override-tool" });

    var env = std.process.Environ.Map.init(a);
    try env.put("PATH", dir);
    try env.put("DEMO_TOOL", override);
    const found = (try findForOs(a, std.testing.io, &env, platform.currentOs(), "DEMO_TOOL", "fallback-tool")).?;
    try std.testing.expectEqualStrings(override, found);

    try env.put("DEMO_TOOL", try std.fs.path.join(a, &.{ dir, "absent-tool" }));
    const fallback = (try findForOs(a, std.testing.io, &env, platform.currentOs(), "DEMO_TOOL", "fallback-tool")).?;
    try std.testing.expect(std.mem.indexOf(u8, fallback, "fallback-tool") != null);
}
