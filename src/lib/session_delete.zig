// Unless explicitly acquired and licensed from Licensor under another
// license, the contents of this file are subject to the Reciprocal Public
// License ("RPL") Version 1.5, or subsequent versions as allowed by the RPL,
// and You may not copy or use this file in either source code or executable
// form, except in compliance with the terms and conditions of the RPL.
//
// All software distributed under the RPL is provided strictly on an "AS IS" basis, WITHOUT WARRANTY OF ANY KIND. See LICENSE.md (RPL-1.5).

const std = @import("std");
const model = @import("model.zig");
const tool = @import("tool.zig");

/// Crush sessions are discovered from per-project databases; derive the project directory from the source path so the CLI finds the right store.
pub fn projectDir(source_path: []const u8) []const u8 {
    const hash = std.mem.lastIndexOfScalar(u8, source_path, '#') orelse return "";
    const dir = std.fs.path.dirname(source_path[0..hash]) orelse return "";
    return std.fs.path.dirname(dir) orelse "";
}

/// Directory a harness CLI needs in order to find the session. Crush keeps sessions in project-local stores, so its --cwd must point at the project.
pub fn inspectDir(session: model.Session) []const u8 {
    if (std.mem.eql(u8, session.harness, "crush")) return projectDir(session.source_path);
    return session.cwd;
}

/// The exact CLI invocation used to delete one harness session, or null when that harness has no supported delete API. Pure so it can be tested.
pub fn apiCommand(a: std.mem.Allocator, harness: []const u8, id: []const u8, cwd: []const u8) ?[]const []const u8 {
    const with_cwd = std.mem.eql(u8, harness, "crush") and cwd.len > 0;
    var count: usize = 4;
    if (std.mem.eql(u8, harness, "codex")) count = 3;
    if (std.mem.eql(u8, harness, "cline")) count = 5;
    if (std.mem.eql(u8, harness, "crush") and with_cwd) count = 6;
    // Goose asks for confirmation with a terminal prompt and has no non-interactive `--yes` flag (aaif-goose/goose#13777), so a spawned delete always fails with "not connected". Never guess a direct-store delete.
    if (!(std.mem.eql(u8, harness, "opencode") or std.mem.eql(u8, harness, "kilo") or
        std.mem.eql(u8, harness, "codex") or std.mem.eql(u8, harness, "cline") or
        std.mem.eql(u8, harness, "crush"))) return null;
    const argv = a.alloc([]const u8, count) catch return null;
    if (std.mem.eql(u8, harness, "opencode")) {
        argv[0] = "opencode";
        argv[1] = "session";
        argv[2] = "delete";
        argv[3] = id;
    } else if (std.mem.eql(u8, harness, "kilo")) {
        argv[0] = "kilo";
        argv[1] = "session";
        argv[2] = "delete";
        argv[3] = id;
    } else if (std.mem.eql(u8, harness, "codex")) {
        argv[0] = "codex";
        argv[1] = "delete";
        argv[2] = id;
    } else if (std.mem.eql(u8, harness, "cline")) {
        argv[0] = "cline";
        argv[1] = "history";
        argv[2] = "delete";
        argv[3] = "--session-id";
        argv[4] = id;
    } else if (std.mem.eql(u8, harness, "crush")) {
        argv[0] = "crush";
        argv[1] = "session";
        argv[2] = "delete";
        argv[3] = id;
        if (with_cwd) {
            argv[4] = "--cwd";
            argv[5] = cwd;
        }
    }
    return argv;
}

/// The copy-pasteable command that would delete this session via its harness API.
pub fn commandLabel(a: std.mem.Allocator, session: model.Session, cwd: []const u8) ![]const u8 {
    const argv = apiCommand(a, session.harness, session.id, cwd) orelse return "# no delete API";
    var out: std.ArrayList(u8) = .empty;
    for (argv, 0..) |part, i| {
        if (i > 0) try out.append(a, ' ');
        try out.appendSlice(a, part);
    }
    return out.toOwnedSlice(a);
}

fn runApi(io: std.Io, argv: []const []const u8) !void {
    var child = std.process.spawn(io, .{ .argv = argv, .stdout = .ignore, .stderr = .ignore }) catch |err| switch (err) {
        error.FileNotFound => return error.ApiUnavailable,
        else => return error.ApiFailed,
    };
    const term = child.wait(io) catch return error.ApiFailed;
    switch (term) {
        .exited => |code| if (code != 0) return error.ApiFailed,
        else => return error.ApiFailed,
    }
}

/// Delete one session through its harness CLI/API. No direct DB writes.
pub fn remove(a: std.mem.Allocator, io: std.Io, env: *const std.process.Environ.Map, session: model.Session, cwd: []const u8) !void {
    var argv = apiCommand(a, session.harness, session.id, cwd) orelse return error.NoDeleteApi;
    if (try tool.find(a, io, env, null, argv[0])) |exe| {
        const resolved = try a.alloc([]const u8, argv.len);
        @memcpy(resolved, argv);
        resolved[0] = exe;
        argv = resolved;
    }
    const wrapped = try tool.commandArgv(a, env, argv[0], argv[1..]);
    return runApi(io, wrapped);
}

test "delete commands follow each harness API" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const oc = apiCommand(a, "opencode", "ses_test", "") orelse unreachable;
    try std.testing.expectEqualStrings("opencode", oc[0]);
    try std.testing.expectEqualStrings("delete", oc[2]);
    const cr = apiCommand(a, "crush", "ses_test", "/tmp/project") orelse unreachable;
    try std.testing.expectEqualStrings("--cwd", cr[4]);
    try std.testing.expectEqualStrings("/tmp/project", cr[5]);
    try std.testing.expect(apiCommand(a, "goose", "abc", "") == null);
}
