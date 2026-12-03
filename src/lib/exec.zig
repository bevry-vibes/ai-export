// Unless explicitly acquired and licensed from Licensor under another
// license, the contents of this file are subject to the Reciprocal Public
// License ("RPL") Version 1.5, or subsequent versions as allowed by the RPL,
// and You may not copy or use this file in either source code or executable
// form, except in compliance with the terms and conditions of the RPL.
//
// All software distributed under the RPL is provided strictly on an "AS IS" basis, WITHOUT WARRANTY OF ANY KIND. See LICENSE.md (RPL-1.5).

const std = @import("std");

pub const Output = struct {
    stdout: []const u8,
    stderr: []const u8,
    code: u8,
};

fn readAll(a: std.mem.Allocator, io: std.Io, file: std.Io.File, limit: usize) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(a);
    var buf: [8192]u8 = undefined;
    var reader = file.reader(io, &buf);
    while (out.items.len < limit) {
        var chunk: [8192]u8 = undefined;
        const n = reader.interface.readSliceShort(&chunk) catch break;
        if (n == 0) break;
        const room = @min(n, limit - out.items.len);
        try out.appendSlice(a, chunk[0..room]);
    }
    return out.toOwnedSlice(a);
}

/// Run a child process, optionally feeding `input` to stdin, and capture both
/// streams. Callers check `code`; a missing executable surfaces as
/// `error.FileNotFound`.
pub fn run(a: std.mem.Allocator, io: std.Io, argv: []const []const u8, input: ?[]const u8) !Output {
    return runWithEnv(a, io, argv, input, null);
}

/// Same as `run`, with an explicit child environment when needed (for example
/// passing an embedded config through a child's environment variable).
pub fn runWithEnv(a: std.mem.Allocator, io: std.Io, argv: []const []const u8, input: ?[]const u8, environ_map: ?*const std.process.Environ.Map) !Output {
    var child = try std.process.spawn(io, .{
        .argv = argv,
        .environ_map = environ_map,
        .stdin = if (input != null) .pipe else .ignore,
        .stdout = .pipe,
        .stderr = .pipe,
    });
    if (input) |text| {
        child.stdin.?.writeStreamingAll(io, text) catch {};
        child.stdin.?.close(io);
    }
    const out = try readAll(a, io, child.stdout.?, 64 << 20);
    const err = try readAll(a, io, child.stderr.?, 1 << 20);
    const term = child.wait(io) catch return error.ProcessWaitFailed;
    const code: u8 = switch (term) {
        .exited => |value| value,
        else => 1,
    };
    return .{ .stdout = out, .stderr = err, .code = code };
}
