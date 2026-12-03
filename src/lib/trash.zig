// Unless explicitly acquired and licensed from Licensor under another
// license, the contents of this file are subject to the Reciprocal Public
// License ("RPL") Version 1.5, or subsequent versions as allowed by the RPL,
// and You may not copy or use this file in either source code or executable
// form, except in compliance with the terms and conditions of the RPL.
//
// All software distributed under the RPL is provided strictly on an "AS IS" basis, WITHOUT WARRANTY OF ANY KIND. See LICENSE.md (RPL-1.5).

const std = @import("std");
const platform = @import("platform.zig");
const tool = @import("tool.zig");

fn run(io: std.Io, argv: []const []const u8) bool {
    var child = std.process.spawn(io, .{
        .argv = argv,
        .stdout = .ignore,
        .stderr = .ignore,
    }) catch return false;
    const term = child.wait(io) catch return false;
    return switch (term) {
        .exited => |code| code == 0,
        else => false,
    };
}

/// Move a path to the platform's trash. Returns false when no trash tool is
/// available; the caller then decides whether permanent deletion is acceptable.
pub fn move(a: std.mem.Allocator, io: std.Io, env: *const std.process.Environ.Map, path: []const u8) bool {
    switch (platform.currentOs()) {
        .macos => {
            if (std.Io.Dir.cwd().statFile(io, "/usr/bin/trash", .{})) |_| {
                if (run(io, &.{ "/usr/bin/trash", "-s", path })) return true;
            } else |_| {}
            if (tool.find(a, io, env, null, "trash") catch null) |exe| {
                if (run(io, &.{ exe, "-s", path })) return true;
            }
        },
        .linux => {
            if (tool.find(a, io, env, null, "gio") catch null) |exe| {
                if (run(io, &.{ exe, "trash", "--", path })) return true;
            }
            if (tool.find(a, io, env, null, "trash") catch null) |exe| {
                if (run(io, &.{ exe, "-s", path })) return true;
            }
        },
        // The Windows Recycle Bin path is validated on a Windows host before it
        // is added; until then cleanup falls back to permanent deletion.
        .windows => return false,
    }
    return false;
}

/// Trash when possible, otherwise delete permanently. On Windows the fallback
/// prints one warning because the deletion is not recoverable.
pub fn remove(a: std.mem.Allocator, io: std.Io, env: *const std.process.Environ.Map, path: []const u8) !void {
    if (move(a, io, env, path)) return;
    if (platform.currentOs() == .windows) {
        std.Io.File.stderr().writeStreamingAll(io, "warning: recycle bin is unavailable; deleting permanently\n") catch {};
    }
    try std.Io.Dir.cwd().deleteFile(io, path);
}
