// Unless explicitly acquired and licensed from Licensor under another
// license, the contents of this file are subject to the Reciprocal Public
// License ("RPL") Version 1.5, or subsequent versions as allowed by the RPL,
// and You may not copy or use this file in either source code or executable
// form, except in compliance with the terms and conditions of the RPL.
//
// All software distributed under the RPL is provided strictly on an "AS IS" basis, WITHOUT WARRANTY OF ANY KIND. See LICENSE.md (RPL-1.5).

const std = @import("std");
const build_options = @import("build_options");
const readers = @import("lib/readers.zig");
const render = @import("lib/render.zig");
const model = @import("lib/model.zig");
const normalize = @import("lib/normalize.zig");
const archives = @import("lib/archives.zig");
const dedupe = @import("lib/dedupe.zig");
const kagi = @import("lib/kagi.zig");
const noise = @import("lib/noise.zig");
const prune = @import("lib/prune.zig");
const view_mod = @import("lib/view.zig");
const companion_mod = @import("lib/companion.zig");
const inspect_mod = @import("lib/inspect.zig");
const help = @import("lib/help.zig");
const identity = @import("lib/identity.zig");
const platform = @import("lib/platform.zig");
const session_actions = @import("lib/session_actions.zig");
const tool = @import("lib/tool.zig");
const trash = @import("lib/trash.zig");

pub const usage = help.usage;

var log_output: ?[]const u8 = null;

fn appendLog(io: std.Io, name: []const u8, text: []const u8) void {
    const root = log_output orelse return;
    if (text.len == 0) return;
    const a = std.heap.page_allocator;
    const path = std.fs.path.join(a, &.{ root, name }) catch return;
    var bytes: []const u8 = text;
    if (std.Io.Dir.cwd().readFileAlloc(io, path, a, @fromBackingInt(@intCast(@as(u64, 16 << 20))))) |old| {
        bytes = std.mem.concat(a, u8, &.{ old, text }) catch text;
    } else |_| {}
    std.Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = bytes }) catch {};
}

fn writeOut(io: std.Io, text: []const u8) void {
    std.Io.File.stdout().writeStreamingAll(io, text) catch {};
    appendLog(io, "state.stdout.log", text);
}

fn writeErr(io: std.Io, text: []const u8) void {
    std.Io.File.stderr().writeStreamingAll(io, text) catch {};
    appendLog(io, "state.stderr.log", text);
}

const progress_mod = @import("lib/progress.zig");
const Progress = progress_mod.Tracker;

fn capture(a: std.mem.Allocator, io: std.Io, argv: []const []const u8) ![]u8 {
    var child = std.process.spawn(io, .{ .argv = argv, .stdout = .pipe, .stderr = .ignore }) catch return error.TitleGeneratorUnavailable;
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(a);
    var buf: [4096]u8 = undefined;
    var reader = child.stdout.?.reader(io, &buf);
    while (true) {
        var chunk: [4096]u8 = undefined;
        const n = reader.interface.readSliceShort(&chunk) catch break;
        if (n == 0) break;
        try out.appendSlice(a, chunk[0..n]);
    }
    const term = child.wait(io) catch return error.TitleGeneratorUnavailable;
    switch (term) {
        .exited => |code| if (code != 0) return error.TitleGeneratorUnavailable,
        else => return error.TitleGeneratorUnavailable,
    }
    return out.toOwnedSlice(a);
}

fn isGenericTitle(a: std.mem.Allocator, title: []const u8) bool {
    const lowered = std.ascii.allocLowerString(a, std.mem.trim(u8, title, " \t-")) catch return false;
    const generic = [_][]const u8{ "thread", "new chat", "new session", "untitled", "chat", "conversation", "session", "start implementation" };
    for (generic) |word| if (std.mem.eql(u8, lowered, word)) return true;
    return std.mem.startsWith(u8, lowered, "new session -");
}

fn poorTitle(title: []const u8) bool {
    if (title.len > 55 or title.len < 8) return true;
    if (std.mem.indexOf(u8, title, "...") != null or std.mem.indexOf(u8, title, "…") != null) return true;
    var has_alnum = false;
    for (title) |c| if (std.ascii.isAlphanumeric(c)) {
        has_alnum = true;
        break;
    };
    return !has_alnum;
}

fn generateTitle(a: std.mem.Allocator, io: std.Io, env: *const std.process.Environ.Map, cache: *std.StringHashMap([]const u8), budget: *usize, session: model.Session) !?[]const u8 {
    const generic = isGenericTitle(a, session.title);
    if (!generic and !poorTitle(session.title)) return null;
    if (cache.get(session.id)) |cached| return cached;
    const initial = if (session.messages.len > 0) session.messages[0].content else "";
    if (initial.len == 0) return null;
    // Generic harness-generated titles can be replaced from the opening line without spending an fm call.
    if (generic) {
        const line_end = std.mem.indexOfScalar(u8, initial, '\n') orelse initial.len;
        const line = std.mem.trim(u8, initial[0..line_end], " \t#*-_\">");
        if (line.len > 0) {
            const title = try model.humanTitle(a, line[0..@min(line.len, 70)]);
            try cache.put(try a.dupe(u8, session.id), title);
            return title;
        }
    }
    if (budget.* == 0) {
        const line_end = std.mem.indexOfScalar(u8, initial, '\n') orelse initial.len;
        const title = try model.humanTitle(a, initial[0..@min(line_end, 70)]);
        try cache.put(try a.dupe(u8, session.id), title);
        return title;
    }
    budget.* -= 1;
    const snippet = initial[0..@min(initial.len, 600)];
    const prompt = try std.fmt.allocPrint(a, "Summarise the following into a single-line title, compatible with APFS filesystem:\n\n{s}", .{snippet});
    const fm = (try tool.find(a, io, env, null, "fm")) orelse return null;
    const raw = capture(a, io, &.{ fm, "respond", "--no-stream", "--greedy", prompt }) catch return null;
    const trimmed = std.mem.trim(u8, raw, " \t\r\n\"'`");
    if (trimmed.len == 0) return null;
    const title = try model.humanTitle(a, trimmed);
    if (title.len == 0) return null;
    try cache.put(try a.dupe(u8, session.id), title);
    return title;
}

fn oneLine(a: std.mem.Allocator, text: []const u8, limit: usize) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(a);
    for (text) |c| {
        if (out.items.len >= limit) break;
        try out.append(a, if (c == '\n' or c == '\r' or c == '\t') ' ' else c);
    }
    if (text.len > limit) try out.appendSlice(a, "...");
    return out.toOwnedSlice(a);
}

fn collectNoise(a: std.mem.Allocator, io: std.Io, env: *const std.process.Environ.Map, only: []const u8) !std.ArrayList(prune.Candidate) {
    return prune.collect(a, io, env, only, true) catch |err| {
        if (err == error.SqliteUnavailable) {
            writeErr(io, "sqlite3 is not installed — database-backed harnesses were skipped\n");
            return prune.collect(a, io, env, only, false);
        }
        return err;
    };
}

const NoiseAction = enum { none, list, delete };

fn keyOf(a: std.mem.Allocator, harness: []const u8, id: []const u8) ![]const u8 {
    return std.fmt.allocPrint(a, "{s}\x00{s}", .{ harness, id });
}

const NoiseWidths = struct {
    harness: usize,
    id: usize,
    cwd: usize,
    keyword: usize,
};

fn padRight(a: std.mem.Allocator, text: []const u8, width: usize) ![]const u8 {
    if (text.len >= width) return text;
    var out: std.ArrayList(u8) = .empty;
    try out.appendSlice(a, text);
    var i = text.len;
    while (i < width) : (i += 1) try out.append(a, ' ');
    return out.toOwnedSlice(a);
}

fn padCount(a: std.mem.Allocator, value: usize, width: usize) ![]const u8 {
    const raw = try std.fmt.allocPrint(a, "{d}", .{value});
    if (raw.len >= width) return raw;
    var out: std.ArrayList(u8) = .empty;
    var i = raw.len;
    while (i < width) : (i += 1) try out.append(a, ' ');
    try out.appendSlice(a, raw);
    return out.toOwnedSlice(a);
}

fn shortened(a: std.mem.Allocator, text: []const u8, cap: usize) ![]const u8 {
    if (text.len <= cap) return text;
    if (cap <= 3) return text[0..cap];
    return std.mem.concat(a, u8, &.{ text[0 .. cap - 3], "..." });
}

fn measureNoise(a: std.mem.Allocator, w: *NoiseWidths, harness: []const u8, id: []const u8, cwd: []const u8, keyword: []const u8) !void {
    const values = [_][]const u8{
        try shortened(a, harness, 18),
        try shortened(a, id, 42),
        try shortened(a, cwd, 64),
        try shortened(a, keyword, 56),
    };
    const slots = [_]*usize{ &w.harness, &w.id, &w.cwd, &w.keyword };
    for (values, slots) |value, slot| {
        if (value.len > slot.*) slot.* = value.len;
    }
}

fn writeNoiseLine(a: std.mem.Allocator, io: std.Io, w: NoiseWidths, harness: []const u8, id: []const u8, cwd: []const u8, keyword: []const u8, users: usize, systems: usize, show_command: []const u8) !void {
    const line = try std.fmt.allocPrint(a, "{s}  {s}  {s}  {s}  {s} prompts  {s} responses  {s}\n", .{
        try padRight(a, try shortened(a, harness, 18), w.harness),
        try padRight(a, try shortened(a, id, 42), w.id),
        try padRight(a, try shortened(a, cwd, 64), w.cwd),
        try padRight(a, try shortened(a, keyword, 56), w.keyword),
        try padCount(a, users, 3),
        try padCount(a, systems, 3),
        show_command,
    });
    writeOut(io, line);
}

fn writeNoiseHeader(a: std.mem.Allocator, io: std.Io, w: NoiseWidths) !void {
    const line = try std.fmt.allocPrint(a, "{s}  {s}  {s}  {s}  {s}  {s}  command to show session\n", .{
        try padRight(a, "harness", w.harness),
        try padRight(a, "session id", w.id),
        try padRight(a, "cwd", w.cwd),
        try padRight(a, "keyword", w.keyword),
        try padRight(a, "prompts", 8),
        try padRight(a, "responses", 11),
    });
    writeOut(io, line);
}

var stream_mutex: std.Io.Mutex = .init;

fn streamOut(io: std.Io, text: []const u8) void {
    stream_mutex.lockUncancelable(io);
    defer stream_mutex.unlock(io);
    std.Io.File.stdout().writeStreamingAll(io, text) catch {};
}

fn streamErr(io: std.Io, text: []const u8) void {
    stream_mutex.lock();
    defer stream_mutex.unlock();
    std.Io.File.stderr().writeStreamingAll(io, text) catch {};
}

fn streamAction(a: std.mem.Allocator, io: std.Io, w: NoiseWidths, action: []const u8, harness: []const u8, id: []const u8, cwd: []const u8, delete_command: []const u8) void {
    const line = std.fmt.allocPrint(a, "{s}  {s}  {s}  {s}  {s}\n", .{
        action,
        padRight(a, shortened(a, harness, 18) catch harness, w.harness) catch harness,
        padRight(a, shortened(a, id, 42) catch id, w.id) catch id,
        shortened(a, cwd, 64) catch cwd,
        delete_command,
    }) catch return;
    streamOut(io, line);
}

const HarnessResult = struct {
    harness: []const u8,
    removed: usize = 0,
    failed: usize = 0,
    ignored: usize = 0,
    out: std.ArrayList(u8) = .empty,
    err: std.ArrayList(u8) = .empty,
};

const QueueJob = struct {
    a: std.mem.Allocator,
    io: std.Io,
    env: *const std.process.Environ.Map,
    candidates: []const prune.Candidate,
    indices: []const usize,
    current: []const u8,
    result: *HarnessResult,
    widths: NoiseWidths,
    v2: ?std.StringHashMap(void),
    dry_run: bool = false,
};

fn appendFmt(a: std.mem.Allocator, buf: *std.ArrayList(u8), comptime fmt: []const u8, args: anytype) void {
    const line = std.fmt.allocPrint(a, fmt, args) catch return;
    buf.appendSlice(a, line) catch {};
}

fn actionLine(a: std.mem.Allocator, buf: *std.ArrayList(u8), action: []const u8, w: NoiseWidths, harness: []const u8, id: []const u8, cwd: []const u8, delete_command: []const u8) void {
    appendFmt(a, buf, "{s}  {s}  {s}  {s}  {s}\n", .{
        action,
        padRight(a, shortened(a, harness, 18) catch harness, w.harness) catch harness,
        padRight(a, shortened(a, id, 42) catch id, w.id) catch id,
        shortened(a, cwd, 64) catch cwd,
        delete_command,
    });
}

/// One queue per harness: sessions within it are deleted in order, while different harness queues run in parallel threads.
fn drainQueue(job: QueueJob) void {
    const result = job.result;
    for (job.indices) |index| {
        const candidate = job.candidates[index];
        if (std.mem.eql(u8, result.harness, "opencode")) {
            if (job.v2) |v2| {
                if (!v2.contains(candidate.session.id)) {
                    result.ignored += 1;
                    streamAction(job.a, job.io, job.widths, "legacy", result.harness, candidate.session.id, prune.inspectDir(candidate.session), prune.deleteCommand(job.a, candidate.session, prune.inspectDir(candidate.session)) catch "");
                    continue;
                }
            } else {
                // The session_v2 index was unreadable: do not call a delete API that cannot resolve legacy ids.
                result.ignored += 1;
                streamAction(job.a, job.io, job.widths, "unverified", result.harness, candidate.session.id, prune.inspectDir(candidate.session), prune.deleteCommand(job.a, candidate.session, prune.inspectDir(candidate.session)) catch "");
                continue;
            }
        }
        if (job.current.len > 0 and std.mem.eql(u8, candidate.session.id, job.current)) {
            result.ignored += 1;
            streamAction(job.a, job.io, job.widths, "skipped", result.harness, candidate.session.id, prune.inspectDir(candidate.session), prune.deleteCommand(job.a, candidate.session, prune.inspectDir(candidate.session)) catch "");
            continue;
        }
        if (job.dry_run) {
            result.removed += 1;
            streamAction(job.a, job.io, job.widths, "would delete", result.harness, candidate.session.id, prune.inspectDir(candidate.session), prune.deleteCommand(job.a, candidate.session, prune.inspectDir(candidate.session)) catch "");
            continue;
        }
        prune.remove(job.a, job.io, job.env, candidate) catch |err| {
            if (err == error.NoDeleteApi or err == error.ApiUnavailable) {
                result.ignored += 1;
                continue;
            }
            result.failed += 1;
            streamAction(job.a, job.io, job.widths, "failed", result.harness, candidate.session.id, prune.inspectDir(candidate.session), prune.deleteCommand(job.a, candidate.session, prune.inspectDir(candidate.session)) catch "");
            continue;
        };
        result.removed += 1;
        streamAction(job.a, job.io, job.widths, "deleted", result.harness, candidate.session.id, prune.inspectDir(candidate.session), prune.deleteCommand(job.a, candidate.session, prune.inspectDir(candidate.session)) catch "");
    }
}

fn usageError(a: std.mem.Allocator, io: std.Io, message: []const u8) !u8 {
    writeOut(io, try help.withError(a, message));
    return 2;
}

fn runNoise(a: std.mem.Allocator, io: std.Io, home: []const u8, env: *const std.process.Environ.Map, current: []const u8, args: []const []const u8) !u8 {
    var action: NoiseAction = .none;
    var only: []const u8 = "";
    var output: []const u8 = "";
    var from_harness = false;
    var from_export = false;
    var dry_run = false;
    for (args) |arg| {
        if (std.mem.eql(u8, arg, "list")) {
            if (action != .none) return usageError(a, io, "only one noise action is allowed: list or delete");
            action = .list;
        } else if (std.mem.eql(u8, arg, "delete")) {
            if (action != .none) return usageError(a, io, "only one noise action is allowed: list or delete");
            action = .delete;
        } else if (std.mem.startsWith(u8, arg, "--harness=")) {
            only = arg["--harness=".len..];
        } else if (std.mem.startsWith(u8, arg, "--output=")) {
            output = arg["--output=".len..];
        } else if (std.mem.eql(u8, arg, "--from-harness")) {
            from_harness = true;
        } else if (std.mem.eql(u8, arg, "--from-export")) {
            from_export = true;
        } else if (std.mem.eql(u8, arg, "--dry-run") or std.mem.eql(u8, arg, "--dry")) {
            dry_run = true;
        } else if (std.mem.eql(u8, arg, "--no-dry")) {
            dry_run = false;
        } else {
            writeOut(io, try help.withError(a, try std.fmt.allocPrint(a, "unrecognised argument: {s}", .{arg})));
            return 2;
        }
    }
    if (action == .none) {
        writeOut(io, try help.withError(a, "missing action: use `noise list` or `noise delete`"));
        return 2;
    }
    if (action == .delete and !from_harness and !from_export) {
        writeOut(io, try help.withError(a, "noise delete requires --from-harness and/or --from-export"));
        return 2;
    }
    if (action == .list and !from_harness and !from_export) {
        from_harness = true;
        from_export = true;
    }
    if (output.len == 0) output = try std.fs.path.join(a, &.{ home, "AI" });

    var candidates = try collectNoise(a, io, env, only);
    // The session running this command matched only because its prompt quotes the noise phrases; it is not agent-detect noise itself.
    if (current.len > 0) {
        var ci = candidates.items.len;
        while (ci > 0) {
            ci -= 1;
            if (std.mem.eql(u8, candidates.items[ci].session.id, current)) _ = candidates.orderedRemove(ci);
        }
    }
    const exported = try prune.collectExport(a, io, output, only);

    var export_index = std.StringHashMap(usize).init(a);
    for (exported.items, 0..) |entry, i| {
        try export_index.put(try keyOf(a, entry.harness, entry.id), i);
    }
    var harness_keys = std.StringHashMap(void).init(a);
    for (candidates.items) |candidate| {
        try harness_keys.put(try keyOf(a, candidate.session.harness, candidate.session.id), {});
    }

    switch (action) {
        .list => {
            var both: usize = 0;
            var export_only: usize = 0;
            var harness_only: usize = 0;

            var widths = NoiseWidths{ .harness = "harness".len, .id = "session id".len, .cwd = "cwd".len, .keyword = "keyword".len };
            for (candidates.items) |candidate| {
                try measureNoise(a, &widths, candidate.session.harness, candidate.session.id, prune.inspectDir(candidate.session), candidate.matched);
            }
            for (exported.items) |entry| {
                try measureNoise(a, &widths, entry.harness, entry.id, entry.cwd, entry.matched);
            }
            try writeNoiseHeader(a, io, widths);
            writeOut(io, "== in our export and the harness ==\n");
            for (candidates.items) |candidate| {
                const key = try keyOf(a, candidate.session.harness, candidate.session.id);
                if (!export_index.contains(key)) continue;
                both += 1;
                const shape = noise.shape(candidate.session);
                const cwd = prune.inspectDir(candidate.session);
                try writeNoiseLine(a, io, widths, candidate.session.harness, candidate.session.id, cwd, candidate.matched, shape.users, shape.systems, try prune.showCommand(a, candidate.session, cwd));
            }
            if (from_export) {
                writeOut(io, "\n== only in our export ==\n");
                for (exported.items) |entry| {
                    const key = try keyOf(a, entry.harness, entry.id);
                    if (harness_keys.contains(key)) continue;
                    export_only += 1;
                    try writeNoiseLine(a, io, widths, entry.harness, entry.id, entry.cwd, entry.matched, entry.users, entry.systems, try prune.showPathCommand(a, entry.json_path));
                }
            }
            if (from_harness) {
                writeOut(io, "\n== only in our harness ==\n");
                for (candidates.items) |candidate| {
                    const key = try keyOf(a, candidate.session.harness, candidate.session.id);
                    if (export_index.contains(key)) continue;
                    harness_only += 1;
                    const shape = noise.shape(candidate.session);
                    const cwd = prune.inspectDir(candidate.session);
                    try writeNoiseLine(a, io, widths, candidate.session.harness, candidate.session.id, cwd, candidate.matched, shape.users, shape.systems, try prune.showCommand(a, candidate.session, cwd));
                }
            }
            var summary: std.ArrayList(u8) = .empty;
            try summary.appendSlice(a, try std.fmt.allocPrint(a, "\nnoise list: {d} in both", .{both}));
            if (from_export) try summary.appendSlice(a, try std.fmt.allocPrint(a, " · {d} only in export", .{export_only}));
            if (from_harness) try summary.appendSlice(a, try std.fmt.allocPrint(a, " · {d} only in harness", .{harness_only}));
            try summary.appendSlice(a, "\n");
            writeOut(io, summary.items);
            return 0;
        },
        .delete => {
            var removed: usize = 0;
            var failed: usize = 0;
            var ignored: usize = 0;
            var widths = NoiseWidths{ .harness = "harness".len, .id = "session id".len, .cwd = "cwd".len, .keyword = "keyword".len };
            const v2 = prune.opencodeV2Ids(a, io, env);
            for (candidates.items) |candidate| {
                try measureNoise(a, &widths, candidate.session.harness, candidate.session.id, prune.inspectDir(candidate.session), candidate.matched);
            }
            for (exported.items) |entry| {
                try measureNoise(a, &widths, entry.harness, entry.id, entry.cwd, entry.matched);
            }
            var results: std.ArrayList(*HarnessResult) = .empty;
            var threads: std.ArrayList(std.Thread) = .empty;
            var queues = std.StringHashMap(std.ArrayList(usize)).init(a);
            for (candidates.items, 0..) |candidate, ci| {
                const gop = try queues.getOrPut(candidate.session.harness);
                if (!gop.found_existing) gop.value_ptr.* = .empty;
                try gop.value_ptr.append(a, ci);
            }
            var qit = queues.iterator();
            while (qit.next()) |entry| {
                const result = try a.create(HarnessResult);
                result.* = .{ .harness = entry.key_ptr.* };
                try results.append(a, result);
                const job = QueueJob{
                    .a = a,
                    .io = io,
                    .env = env,
                    .candidates = candidates.items,
                    .indices = entry.value_ptr.items,
                    .current = current,
                    .result = result,
                    .widths = widths,
                    .v2 = v2,
                    .dry_run = dry_run,
                };
                try threads.append(a, try std.Thread.spawn(.{}, drainQueue, .{job}));
            }
            for (threads.items) |thread| thread.join();
            for (results.items) |result| {
                if (result.out.items.len > 0) writeOut(io, result.out.items);
                if (result.err.items.len > 0) writeErr(io, result.err.items);
                removed += result.removed;
                failed += result.failed;
                ignored += result.ignored;
            }
            var tempOut: std.ArrayList(u8) = .empty;
            if (from_export) {
                for (exported.items) |entry| {
                    if (!dry_run) prune.removeExport(a, io, env, entry);
                    removed += 1;
                    const label = trash.commandLabel(a, entry.json_path) catch "";
                    actionLine(a, &tempOut, if (dry_run) "would delete" else "deleted", widths, entry.harness, entry.id, entry.cwd, label);
                }
            }
            if (tempOut.items.len > 0) writeOut(io, tempOut.items);
            if (dry_run) {
                writeOut(io, try std.fmt.allocPrint(a, "noise delete: {d} would remove, {d} ignored (no delete API), {d} failed\n", .{ removed, ignored, failed }));
            } else {
                writeOut(io, try std.fmt.allocPrint(a, "noise delete: {d} removed, {d} ignored (no delete API), {d} failed\n", .{ removed, ignored, failed }));
            }
            return if (failed == 0) 0 else 1;
        },
        .none => unreachable,
    }
}

pub fn main(init: std.process.Init) u8 {
    return mainInner(init) catch |err| {
        writeErr(init.io, @errorName(err));
        writeErr(init.io, "\n");
        return 1;
    };
}

fn mainInner(init: std.process.Init) !u8 {
    const a = init.arena.allocator();
    const io = init.io;
    const env = init.environ_map;
    platform.initConsole();

    var output: []const u8 = "";
    var only: []const u8 = "";
    var dry_run = false;
    var want_kagi = false;
    var import_archives = false;
    var title_generation = true;
    var title_budget: usize = 100;
    var include_noise = false;
    var include_temporary = false;
    var overwrite: render.OverwriteMode = .changed;
    var purge = false;
    var archive_paths: std.ArrayList([]const u8) = .empty;
    var share_ids: std.ArrayList([]const u8) = .empty;
    var args = std.process.Args.Iterator.initAllocator(init.minimal.args, a) catch return 1;
    defer args.deinit();
    _ = args.skip();
    var positional: std.ArrayList([]const u8) = .empty;
    while (args.next()) |arg| try positional.append(a, arg);

    // Version and help win over every action, including focused action help.
    for (positional.items) |arg| {
        if (std.mem.eql(u8, arg, "--version") or std.mem.eql(u8, arg, "-V") or std.mem.eql(u8, arg, "version")) {
            writeOut(io, build_options.version);
            writeOut(io, "\n");
            return 0;
        }
    }
    for (positional.items) |arg| {
        if (std.mem.eql(u8, arg, "--help") or std.mem.eql(u8, arg, "-h") or std.mem.eql(u8, arg, "help")) {
            writeOut(io, usage);
            return 0;
        }
    }

    if (positional.items.len == 0) {
        writeOut(io, try help.withError(a, "missing action: use `companion`, `view`, `inspect`, `archive`, `session`, or `noise`"));
        return 2;
    }
    if (std.mem.eql(u8, positional.items[0], "archive")) {
        _ = positional.orderedRemove(0);
    } else if (std.mem.eql(u8, positional.items[0], "session")) {
        const home = platform.homeDir(env, platform.currentOs()) orelse {
            writeErr(io, "the home directory is not set\n");
            return 1;
        };
        const outcome = try session_actions.run(a, io, home, env, positional.items[1..]);
        if (outcome.stderr.len > 0) writeErr(io, outcome.stderr);
        if (outcome.stdout.len > 0) writeOut(io, outcome.stdout);
        return outcome.exit;
    } else if (std.mem.eql(u8, positional.items[0], "companion")) {
        const home = platform.homeDir(env, platform.currentOs()) orelse {
            writeErr(io, "the home directory is not set\n");
            return 1;
        };
        const outcome = try companion_mod.run(a, io, home, env, positional.items[1..]);
        if (outcome.stderr.len > 0) writeErr(io, outcome.stderr);
        if (outcome.stdout.len > 0) writeOut(io, outcome.stdout);
        return outcome.exit;
    } else if (std.mem.eql(u8, positional.items[0], "inspect")) {
        const home = platform.homeDir(env, platform.currentOs()) orelse {
            writeErr(io, "the home directory is not set\n");
            return 1;
        };
        const outcome = try inspect_mod.run(a, io, home, env, positional.items[1..]);
        if (outcome.stderr.len > 0) writeErr(io, outcome.stderr);
        if (outcome.stdout.len > 0) writeOut(io, outcome.stdout);
        return outcome.exit;
    } else if (std.mem.eql(u8, positional.items[0], "view")) {
        const home = platform.homeDir(env, platform.currentOs()) orelse {
            writeErr(io, "the home directory is not set\n");
            return 1;
        };
        const outcome = try view_mod.run(a, io, home, env, positional.items[1..]);
        if (outcome.stderr.len > 0) writeErr(io, outcome.stderr);
        if (outcome.stdout.len > 0) writeOut(io, outcome.stdout);
        return outcome.exit;
    } else if (std.mem.eql(u8, positional.items[0], "noise")) {
        const home = platform.homeDir(env, platform.currentOs()) orelse {
            writeErr(io, "the home directory is not set\n");
            return 1;
        };
        return try runNoise(a, io, home, env, env.get("OPENCODE_SESSION_ID") orelse "", positional.items[1..]);
    } else {
        writeOut(io, try help.withError(a, try std.fmt.allocPrint(a, "unrecognised action: {s}", .{positional.items[0]})));
        return 2;
    }
    for (positional.items) |arg| {
        if (std.mem.eql(u8, arg, "--help") or std.mem.eql(u8, arg, "-h")) {
            writeOut(io, usage);
            return 0;
        } else if (std.mem.eql(u8, arg, "--version") or std.mem.eql(u8, arg, "-V")) {
            writeOut(io, build_options.version);
            writeOut(io, "\n");
            return 0;
        } else if (std.mem.eql(u8, arg, "--kagi")) {
            want_kagi = true;
        } else if (std.mem.startsWith(u8, arg, "--kagi-share=")) {
            try share_ids.append(a, arg["--kagi-share=".len..]);
        } else if (std.mem.eql(u8, arg, "--import-archives")) {
            import_archives = true;
        } else if (std.mem.eql(u8, arg, "--no-title-generation")) {
            title_generation = false;
        } else if (std.mem.startsWith(u8, arg, "--title-budget=")) {
            title_budget = std.fmt.parseInt(usize, arg["--title-budget=".len..], 10) catch 100;
        } else if (std.mem.eql(u8, arg, "--purge")) {
            purge = true;
        } else if (std.mem.eql(u8, arg, "--overwrite")) {
            overwrite = .yes;
        } else if (std.mem.eql(u8, arg, "--no-overwrite")) {
            overwrite = .no;
        } else if (std.mem.startsWith(u8, arg, "--overwrite=")) {
            const value = arg["--overwrite=".len..];
            if (std.mem.eql(u8, value, "yes")) {
                overwrite = .yes;
            } else if (std.mem.eql(u8, value, "changed")) {
                overwrite = .changed;
            } else if (std.mem.eql(u8, value, "no")) {
                overwrite = .no;
            } else {
                writeOut(io, try help.withError(a, try std.fmt.allocPrint(a, "invalid --overwrite value: {s}", .{value})));
                return 2;
            }
        } else if (std.mem.eql(u8, arg, "--include-temporary")) {
            include_temporary = true;
        } else if (std.mem.eql(u8, arg, "--include-noise")) {
            include_noise = true;
        } else if (std.mem.eql(u8, arg, "--dry-run") or std.mem.eql(u8, arg, "--dry")) {
            dry_run = true;
        } else if (std.mem.eql(u8, arg, "--no-dry")) {
            dry_run = false;
        } else if (std.mem.startsWith(u8, arg, "--output=")) {
            output = arg["--output=".len..];
        } else if (std.mem.startsWith(u8, arg, "--harness=")) {
            only = arg["--harness=".len..];
        } else if (std.mem.startsWith(u8, arg, "--archive=")) {
            try archive_paths.append(a, arg["--archive=".len..]);
        } else {
            writeOut(io, try help.withError(a, try std.fmt.allocPrint(a, "unrecognised argument: {s}", .{arg})));
            return 2;
        }
    }

    const home = platform.homeDir(env, platform.currentOs()) orelse {
        writeErr(io, "the home directory is not set\n");
        return 1;
    };
    if (output.len == 0) output = try std.fs.path.join(a, &.{ home, "AI" });
    try std.Io.Dir.cwd().createDirPath(io, output);
    log_output = output;
    for ([_][]const u8{ "state.stdout.log", "state.stderr.log" }) |name| {
        const path = try std.fs.path.join(a, &.{ output, name });
        std.Io.Dir.cwd().deleteFile(io, path) catch {};
    }
    var progress = Progress{ .a = a, .io = io, .output = output, .started_ns = Progress.now(io), .last_ns = Progress.now(io) };
    try progress.write();
    const progress_thread = try progress.start();
    defer {
        progress.stop();
        progress_thread.join();
    }

    var sessions: std.ArrayList(model.Session) = .empty;
    var stats = readers.Stats{};
    progress.phase = "file-stores";
    try progress.write();
    try readers.collectFileSessions(a, io, env, &sessions, &stats, only, null, &progress);
    progress.phase = "sql-stores";
    try progress.write();
    readers.collectSqlSessions(a, io, env, &sessions, &stats, only, null, &progress) catch |err| {
        if (err == error.SqliteUnavailable) {
            writeErr(io, "sqlite3 is not installed — database-backed harnesses were skipped\n");
        } else {
            return err;
        }
    };

    progress.phase = "kagi";
    try progress.write();
    const cache_root = try std.fs.path.join(a, &.{ output, "cache" });
    try std.Io.Dir.cwd().createDirPath(io, cache_root);
    if (want_kagi or (import_archives and env.get("KAGI_SESSION") != null)) {
        kagi.collectKagi(a, io, env, &sessions, &stats, &progress, cache_root, include_temporary) catch |err| {
            writeErr(io, "kagi fetch failed: ");
            writeErr(io, @errorName(err));
            writeErr(io, "\n");
        };
    }
    for (share_ids.items) |id| {
        kagi.collectShare(a, io, env, id, &sessions, &stats, cache_root) catch |err| {
            writeErr(io, "kagi share failed: ");
            writeErr(io, @errorName(err));
            writeErr(io, "\n");
        };
    }

    progress.phase = "archives";
    try progress.write();
    if (import_archives) {
        const archives_root = try std.fs.path.join(a, &.{ output, "archives" });
        archives.collectFromArchives(a, io, archives_root, &sessions, &stats) catch |err| {
            writeErr(io, "exports import failed: ");
            writeErr(io, @errorName(err));
            writeErr(io, "\n");
        };
    }

    progress.phase = "discovered";
    progress.total = sessions.items.len;
    progress.processed = sessions.items.len;
    try progress.write();

    progress.phase = "filtering";
    try progress.write();
    var noise_filtered: usize = 0;
    if (!include_noise) {
        var i: usize = sessions.items.len;
        while (i > 0) {
            i -= 1;
            if (noise.isNoise(a, sessions.items[i])) {
                _ = sessions.orderedRemove(i);
                noise_filtered += 1;
            }
        }
    }

    var report = dedupe.Result{};
    if (archive_paths.items.len > 0 or want_kagi or share_ids.items.len > 0) {
        const catalog_root = try std.fs.path.join(a, &.{ output, "archives" });
        if (!dry_run) try std.Io.Dir.cwd().createDirPath(io, catalog_root);
        archives.collectArchives(a, io, env, archive_paths.items, &sessions, &stats, catalog_root, !dry_run) catch |err| {
            writeErr(io, "archive ingest failed: ");
            writeErr(io, @errorName(err));
            writeErr(io, "\n");
        };
    }
    // --harness narrows every source, including archives and Kagi shares, not only the file and SQL stores discovered above.
    if (only.len > 0) {
        var i: usize = sessions.items.len;
        while (i > 0) {
            i -= 1;
            if (!std.mem.eql(u8, sessions.items[i].harness, only)) _ = sessions.orderedRemove(i);
        }
    }
    report = try dedupe.process(a, &sessions);
    progress.phase = "consolidated";
    progress.total = sessions.items.len;
    progress.processed = sessions.items.len;
    progress.noise_filtered = noise_filtered;
    progress.collapsed = report.collapsed;
    progress.merged = report.merged;
    progress.duplicates = report.duplicates.len;
    progress.conflicts = report.conflicts.len;
    try progress.write();

    const archives_root = try std.fs.path.join(a, &.{ output, "archives" });
    if (!dry_run) try std.Io.Dir.cwd().createDirPath(io, archives_root);
    var title_cache = std.StringHashMap([]const u8).init(a);
    const cache_path = try std.fs.path.join(a, &.{ archives_root, ".title-cache.tsv" });
    if (std.Io.Dir.cwd().readFileAlloc(io, cache_path, a, @fromBackingInt(@intCast(@as(u64, 4 << 20))))) |bytes| {
        var lines = std.mem.splitScalar(u8, bytes, '\n');
        while (lines.next()) |line| {
            if (line.len == 0) continue;
            var fields = std.mem.splitScalar(u8, line, '\t');
            const id = fields.next() orelse continue;
            const title = fields.next() orelse continue;
            try title_cache.put(try a.dupe(u8, id), try a.dupe(u8, title));
        }
    } else |_| {}
    var titled: usize = 0;
    var budget = title_budget;
    if (title_generation) {
        progress.phase = "titles";
        for (sessions.items) |*session| {
            if (try generateTitle(a, io, env, &title_cache, &budget, session.*)) |title| {
                session.title = title;
                titled += 1;
            }
            progress.titled = titled;
            try progress.maybe();
        }
    }
    if (!dry_run) {
        var cache_out: std.ArrayList(u8) = .empty;
        var cit = title_cache.iterator();
        while (cit.next()) |entry| {
            const line = try std.fmt.allocPrint(a, "{s}\t{s}\n", .{ entry.key_ptr.*, entry.value_ptr.* });
            try cache_out.appendSlice(a, line);
        }
        try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = cache_path, .data = cache_out.items });
    }

    // Known cross-harness copies: only byte-identical (normalised) duplicates are quarantined.
    // Variants and extended copies stay in their harness directory with a link back to the original transcript.
    for (report.duplicates) |dup| {
        if (!std.mem.eql(u8, dup.confidence, "high")) continue;
        const copy_id = if (std.mem.eql(u8, dup.copy_harness, dup.a_harness)) dup.a_id else dup.b_id;
        const original_id = if (std.mem.eql(u8, dup.copy_harness, dup.a_harness)) dup.b_id else dup.a_id;
        var copy: ?*model.Session = null;
        var original: ?*model.Session = null;
        for (sessions.items) |*session| {
            if (copy == null and std.mem.eql(u8, session.harness, dup.copy_harness) and std.mem.eql(u8, session.id, copy_id)) copy = session;
            if (original == null and std.mem.eql(u8, session.harness, dup.original_harness) and std.mem.eql(u8, session.id, original_id)) original = session;
        }
        const c = copy orelse continue;
        const o = original orelse continue;
        if (std.mem.eql(u8, dup.kind, "exact")) {
            c.quarantined = true;
        } else if (c.link_to.len == 0) {
            const stem = try render.sessionStem(a, o.*);
            c.link_to = try std.fmt.allocPrint(a, "[{s}](../{s}/{s}.md)", .{ o.title, o.harness, stem });
        }
    }
    var quarantined: usize = 0;
    var linked: usize = 0;
    for (sessions.items) |session| {
        if (session.quarantined) quarantined += 1 else if (session.link_to.len > 0) linked += 1;
    }

    var identities = identity.Resolver.init(a, io, home, env);
    if (!dry_run) {
        identities.probe() catch |err| switch (err) {
            error.AgentDetectUnavailable => {
                writeErr(io, "agent-detect is required to resolve provider/model ids; install it or set AGENT_DETECT\n");
                return 1;
            },
            else => return err,
        };
    }
    var harness_list: std.ArrayList([]const u8) = .empty;
    var harness_seen = std.StringHashMap(void).init(a);
    for (sessions.items) |session| {
        const gop = try harness_seen.getOrPut(session.harness);
        if (!gop.found_existing) try harness_list.append(a, session.harness);
    }
    var writer = if (dry_run) null else try render.Writer.init(a, io, output, purge, overwrite, only, harness_list.items, identities.agentResolver());
    progress.phase = "writing";
    progress.total = sessions.items.len;
    progress.processed = 0;
    for (sessions.items) |session| {
        if (writer) |*w| {
            try w.writeSession(session);
            progress.exported = w.written;
            progress.attachments = w.attachment_count;
        }
        progress.processed += 1;
        try progress.maybe();
    }
    if (writer != null) try dedupe.writeReports(a, io, output, report);
    progress.phase = "done";
    progress.processed = sessions.items.len;
    try progress.write();

    const summary = try std.fmt.allocPrint(
        a,
        "scanned: {d} sessions · noise filtered: {d} · temporary filtered: {d} · titled: {d} · quarantined: {d} · linked: {d} · exported: {d} · unchanged: {d} · skipped: {d} · failed: {d} · attachments: {d} · collapsed: {d} · merged: {d} · cross-harness duplicates: {d} · conflicts: {d} · unresolved identities: {d}\noutput: {s}\n",
        .{ stats.scanned, noise_filtered, stats.temporary, titled, quarantined, linked, if (writer) |w| w.written else 0, if (writer) |w| w.skipped else 0, stats.skipped, stats.failed, if (writer) |w| w.attachment_count else 0, report.collapsed, report.merged, report.duplicates.len, report.conflicts.len, identities.unresolved, output },
    );
    writeOut(io, summary);
    return 0;
}
