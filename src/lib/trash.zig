// Unless explicitly acquired and licensed from Licensor under another
// license, the contents of this file are subject to the Reciprocal Public
// License ("RPL") Version 1.5, or subsequent versions as allowed by the RPL,
// and You may not copy or use this file in either source code or executable
// form, except in compliance with the terms and conditions of the RPL.
//
// All software distributed under the RPL is provided strictly on an "AS IS" basis, WITHOUT WARRANTY OF ANY KIND. See LICENSE.md (RPL-1.5).

const std = @import("std");
const builtin = @import("builtin");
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

extern "shell32" fn SHFileOperationW(operation: *SHFILEOPSTRUCTW) callconv(.winapi) c_int;

const SHFILEOPSTRUCTW = extern struct {
    hwnd: ?*anyopaque,
    wFunc: u32,
    pFrom: [*:0]const u16,
    pTo: ?[*:0]const u16,
    fFlags: u16,
    fAnyOperationsAborted: i32,
    hNameMappings: ?*anyopaque,
    lpszProgressTitle: ?[*:0]const u16,
};

const FO_DELETE: u32 = 3;
const FOF_SILENT: u16 = 0x0004;
const FOF_NOCONFIRMATION: u16 = 0x0010;
const FOF_ALLOWUNDO: u16 = 0x0040;
const FOF_NOERRORUI: u16 = 0x0400;

/// Send one path to the Windows Recycle Bin. `SHFileOperationW` takes a double-null-terminated list and works for files and directories.
fn recycleWindows(path: []const u8) bool {
    if (builtin.os.tag != .windows) return false;
    const a = std.heap.page_allocator;
    const windows_path = std.mem.replaceOwned(u8, a, path, "/", "\\") catch return false;
    defer a.free(windows_path);
    const text = std.unicode.utf8ToUtf16LeAllocZ(a, windows_path) catch return false;
    defer a.free(text);
    const from = a.alloc(u16, text.len + 2) catch return false;
    defer a.free(from);
    @memcpy(from[0..text.len], text);
    from[text.len] = 0;
    from[text.len + 1] = 0;
    var operation = SHFILEOPSTRUCTW{
        .hwnd = null,
        .wFunc = FO_DELETE,
        .pFrom = @ptrCast(from.ptr),
        .pTo = null,
        .fFlags = FOF_ALLOWUNDO | FOF_NOCONFIRMATION | FOF_SILENT | FOF_NOERRORUI,
        .fAnyOperationsAborted = 0,
        .hNameMappings = null,
        .lpszProgressTitle = null,
    };
    return SHFileOperationW(&operation) == 0 and operation.fAnyOperationsAborted == 0;
}

/// The command label shown after an export deletion.
pub fn commandLabel(a: std.mem.Allocator, path: []const u8) ![]const u8 {
    return std.fmt.allocPrint(a, "{s} \"{s}\"", .{
        if (platform.currentOs() == .windows) "recycle" else "trash",
        path,
    });
}

/// Move a path to the platform's trash. Returns false when no trash tool is available; the caller then decides whether permanent deletion is acceptable.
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
        .windows => if (recycleWindows(path)) return true,
    }
    return false;
}

/// Trash when possible, otherwise delete permanently. On Windows the fallback prints one warning because the deletion is not recoverable.
pub fn remove(a: std.mem.Allocator, io: std.Io, env: *const std.process.Environ.Map, path: []const u8) !void {
    if (move(a, io, env, path)) return;
    if (platform.currentOs() == .windows) {
        std.Io.File.stderr().writeStreamingAll(io, "warning: recycle bin is unavailable; deleting permanently\n") catch {};
    }
    try std.Io.Dir.cwd().deleteFile(io, path);
}
