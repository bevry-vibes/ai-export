// Unless explicitly acquired and licensed from Licensor under another
// license, the contents of this file are subject to the Reciprocal Public
// License ("RPL") Version 1.5, or subsequent versions as allowed by the RPL,
// and You may not copy or use this file in either source code or executable
// form, except in compliance with the terms and conditions of the RPL.
//
// All software distributed under the RPL is provided strictly on an "AS IS" basis, WITHOUT WARRANTY OF ANY KIND. See LICENSE.md (RPL-1.5).

const std = @import("std");
const builtin = @import("builtin");

/// The operating systems the exporter knows how to address. Tests exercise all three; the running binary uses `currentOs`.
pub const Os = enum { macos, linux, windows };

/// A platform data root. Harness rows name one of these roots and carry a relative path, so a path table row reads as one line per operating system.
pub const Location = enum {
    home,
    data,
    config,
    app_data,
    local_app_data,
};

/// One candidate store location. `os = null` means every operating system.
pub const StorePath = struct {
    os: ?Os = null,
    location: Location,
    relative: []const u8,
};

pub fn currentOs() Os {
    return switch (builtin.os.tag) {
        .windows => .windows,
        .macos => .macos,
        else => .linux,
    };
}

fn envValue(env: *const std.process.Environ.Map, key: []const u8) ?[]const u8 {
    const value = env.get(key) orelse return null;
    if (value.len == 0) return null;
    return value;
}

/// `HOME` on macOS and Linux, `USERPROFILE` on Windows. The other variable is still accepted as a fallback so a POSIX-style shell on Windows keeps working.
pub fn homeDir(env: *const std.process.Environ.Map, os: Os) ?[]const u8 {
    if (os == .windows) return envValue(env, "USERPROFILE") orelse envValue(env, "HOME");
    return envValue(env, "HOME") orelse envValue(env, "USERPROFILE");
}

fn joinOs(a: std.mem.Allocator, os: Os, parts: []const []const u8) ![]const u8 {
    const sep: []const u8 = if (os == .windows) "\\" else "/";
    return std.mem.join(a, sep, parts);
}

fn nativeJoin(a: std.mem.Allocator, os: Os, parts: []const []const u8) ![]const u8 {
    // On the host we can use the native join, which resolves drive and UNC forms correctly. Tests on Linux still target the requested OS spelling.
    if (currentOs() == os) return std.fs.path.join(a, parts);
    return joinOs(a, os, parts);
}

pub fn dataDir(a: std.mem.Allocator, env: *const std.process.Environ.Map, os: Os) !?[]const u8 {
    return switch (os) {
        .macos => if (homeDir(env, os)) |home| try nativeJoin(a, os, &.{ home, "Library/Application Support" }) else null,
        .linux => if (envValue(env, "XDG_DATA_HOME")) |xdg|
            try a.dupe(u8, xdg)
        else if (homeDir(env, os)) |home|
            try nativeJoin(a, os, &.{ home, ".local/share" })
        else
            null,
        .windows => if (envValue(env, "LOCALAPPDATA")) |local|
            try a.dupe(u8, local)
        else if (homeDir(env, os)) |home|
            try nativeJoin(a, os, &.{ home, "AppData/Local" })
        else
            null,
    };
}

pub fn configDir(a: std.mem.Allocator, env: *const std.process.Environ.Map, os: Os) !?[]const u8 {
    return switch (os) {
        .macos => dataDir(a, env, os),
        .linux => if (envValue(env, "XDG_CONFIG_HOME")) |xdg|
            try a.dupe(u8, xdg)
        else if (homeDir(env, os)) |home|
            try nativeJoin(a, os, &.{ home, ".config" })
        else
            null,
        .windows => if (envValue(env, "APPDATA")) |roaming|
            try a.dupe(u8, roaming)
        else if (homeDir(env, os)) |home|
            try nativeJoin(a, os, &.{ home, "AppData/Roaming" })
        else
            null,
    };
}

/// The XDG state root. OpenCode keeps its TUI pin store under `<state>/opencode/session.json`, and
/// `packages/util/src/global-roots.ts` uses `XDG_STATE_HOME` or `~/.local/state` on every platform.
pub fn stateDir(a: std.mem.Allocator, env: *const std.process.Environ.Map, os: Os) !?[]const u8 {
    if (envValue(env, "XDG_STATE_HOME")) |xdg| return try a.dupe(u8, xdg);
    if (homeDir(env, os)) |home| return try nativeJoin(a, os, &.{ home, ".local/state" });
    return null;
}

pub fn localAppDataDir(a: std.mem.Allocator, env: *const std.process.Environ.Map, os: Os) !?[]const u8 {
    return switch (os) {
        .windows => if (envValue(env, "LOCALAPPDATA")) |local|
            try a.dupe(u8, local)
        else if (homeDir(env, os)) |home|
            try nativeJoin(a, os, &.{ home, "AppData/Local" })
        else
            null,
        else => dataDir(a, env, os),
    };
}

/// The roaming application-data root. macOS shares Application Support, while Linux keeps configuration under XDG_CONFIG_HOME.
pub fn appDataDir(a: std.mem.Allocator, env: *const std.process.Environ.Map, os: Os) !?[]const u8 {
    return configDir(a, env, os);
}

pub fn baseDir(a: std.mem.Allocator, env: *const std.process.Environ.Map, os: Os, location: Location) !?[]const u8 {
    return switch (location) {
        .home => if (homeDir(env, os)) |home| try a.dupe(u8, home) else null,
        .data => dataDir(a, env, os),
        .config => configDir(a, env, os),
        .app_data => appDataDir(a, env, os),
        .local_app_data => localAppDataDir(a, env, os),
    };
}

/// Resolve one store candidate, or null when the platform root is unavailable or the candidate does not apply to this operating system.
pub fn resolveStorePath(a: std.mem.Allocator, env: *const std.process.Environ.Map, os: Os, path: StorePath) !?[]const u8 {
    if (path.os) |only| {
        if (only != os) return null;
    }
    const base = try baseDir(a, env, os, path.location) orelse return null;
    if (path.relative.len == 0) return base;
    return try nativeJoin(a, os, &.{ base, path.relative });
}

fn comparable(a: std.mem.Allocator, os: Os, path: []const u8) ![]const u8 {
    var resolved = path;
    if (currentOs() == os) resolved = std.fs.path.resolve(a, &.{path}) catch path;
    var out = try a.dupe(u8, resolved);
    if (os == .windows) {
        for (out) |*c| {
            if (c.* == '\\') c.* = '/';
        }
    }
    while (out.len > 1 and out[out.len - 1] == '/') out = out[0 .. out.len - 1];
    return out;
}

/// Case-insensitive on Windows, exact elsewhere. Used to match a stored cwd to the shell's cwd without rejecting Windows' separator and case differences.
pub fn pathEqual(a: std.mem.Allocator, os: Os, left: []const u8, right: []const u8) bool {
    const l = comparable(a, os, left) catch left;
    const r = comparable(a, os, right) catch right;
    if (os == .windows) return std.ascii.eqlIgnoreCase(l, r);
    return std.mem.eql(u8, l, r);
}

/// Default executable suffix handling. The caller only uses this when a bare command name has to be resolved through PATH.
/// Windows tries native `.exe`/`.com` images before batch shims. An extensionless npm shim is a shell script that `CreateProcess` cannot run, so it is not a candidate.
pub fn executableNames(a: std.mem.Allocator, os: Os, name: []const u8) ![]const []const u8 {
    if (os != .windows) {
        const names = try a.alloc([]const u8, 1);
        names[0] = name;
        return names;
    }
    if (std.fs.path.extension(name).len > 0) {
        const names = try a.alloc([]const u8, 1);
        names[0] = name;
        return names;
    }
    const suffixes = [_][]const u8{ ".exe", ".com", ".cmd", ".bat" };
    const names = try a.alloc([]const u8, suffixes.len);
    for (suffixes, 0..) |suffix, i| {
        names[i] = try std.mem.concat(a, u8, &.{ name, suffix });
    }
    return names;
}

// Windows console code page — the default OEM page mangles UTF-8 output.
extern "kernel32" fn SetConsoleOutputCP(code_page: u32) callconv(.winapi) c_int;
extern "kernel32" fn SetConsoleCP(code_page: u32) callconv(.winapi) c_int;

pub fn initConsole() void {
    if (builtin.os.tag == .windows) {
        _ = SetConsoleOutputCP(65001);
        _ = SetConsoleCP(65001);
    }
}

test "homeDir follows the platform variable" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var env = std.process.Environ.Map.init(a);
    try env.put("HOME", "/home/tester");
    try env.put("USERPROFILE", "C:\\Users\\Tester");
    try std.testing.expectEqualStrings("/home/tester", homeDir(&env, .linux).?);
    try std.testing.expectEqualStrings("/home/tester", homeDir(&env, .macos).?);
    try std.testing.expectEqualStrings("C:\\Users\\Tester", homeDir(&env, .windows).?);
}

test "data, config, and app roots follow each operating system" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var env = std.process.Environ.Map.init(a);
    try env.put("HOME", "/home/tester");
    try env.put("USERPROFILE", "C:\\Users\\Tester");
    try env.put("XDG_DATA_HOME", "/home/tester/.xdg-data");
    try env.put("XDG_CONFIG_HOME", "/home/tester/.xdg-config");
    try env.put("LOCALAPPDATA", "C:\\Users\\Tester\\AppData\\Local");
    try env.put("APPDATA", "C:\\Users\\Tester\\AppData\\Roaming");

    try std.testing.expectEqualStrings("/home/tester/Library/Application Support", (try dataDir(a, &env, .macos)).?);
    try std.testing.expectEqualStrings("/home/tester/.xdg-data", (try dataDir(a, &env, .linux)).?);
    try std.testing.expectEqualStrings("C:\\Users\\Tester\\AppData\\Local", (try dataDir(a, &env, .windows)).?);

    try std.testing.expectEqualStrings("/home/tester/Library/Application Support", (try configDir(a, &env, .macos)).?);
    try std.testing.expectEqualStrings("/home/tester/.xdg-config", (try configDir(a, &env, .linux)).?);
    try std.testing.expectEqualStrings("C:\\Users\\Tester\\AppData\\Roaming", (try configDir(a, &env, .windows)).?);

    try std.testing.expectEqualStrings("/home/tester/.local/state", (try stateDir(a, &env, .macos)).?);
    try std.testing.expectEqualStrings("/home/tester/.local/state", (try stateDir(a, &env, .linux)).?);
    try std.testing.expectEqualStrings("C:\\Users\\Tester\\.local/state", (try stateDir(a, &env, .windows)).?);
}

test "stateDir follows XDG_STATE_HOME on every platform" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var env = std.process.Environ.Map.init(a);
    try env.put("HOME", "/home/tester");
    try env.put("USERPROFILE", "C:\\Users\\Tester");
    try env.put("XDG_STATE_HOME", "/home/tester/.xdg-state");
    try std.testing.expectEqualStrings("/home/tester/.xdg-state", (try stateDir(a, &env, .linux)).?);
    try std.testing.expectEqualStrings("/home/tester/.xdg-state", (try stateDir(a, &env, .windows)).?);
}

test "store paths resolve only on their operating system" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var env = std.process.Environ.Map.init(a);
    try env.put("HOME", "/home/tester");

    const linux_only = StorePath{ .os = .linux, .location = .data, .relative = "opencode/opencode.db" };
    try std.testing.expectEqualStrings("/home/tester/.local/share/opencode/opencode.db", (try resolveStorePath(a, &env, .linux, linux_only)).?);
    try std.testing.expect((try resolveStorePath(a, &env, .macos, linux_only)) == null);

    const everywhere = StorePath{ .location = .home, .relative = ".codex/sessions" };
    try std.testing.expectEqualStrings("/home/tester/.codex/sessions", (try resolveStorePath(a, &env, .macos, everywhere)).?);
}

test "pathEqual is case-insensitive only on Windows" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try std.testing.expect(pathEqual(a, .windows, "C:\\Users\\Tester\\Project", "c:/users/tester/project/"));
    try std.testing.expect(!pathEqual(a, .linux, "/home/Tester", "/home/tester"));
    try std.testing.expect(pathEqual(a, .linux, "/home/tester/", "/home/tester"));
}
