// Unless explicitly acquired and licensed from Licensor under another
// license, the contents of this file are subject to the Reciprocal Public
// License ("RPL") Version 1.5, or subsequent versions as allowed by the RPL,
// and You may not copy or use this file in either source code or executable
// form, except in compliance with the terms and conditions of the RPL.
//
// All software distributed under the RPL is provided strictly on an "AS IS" basis, WITHOUT WARRANTY OF ANY KIND. See LICENSE.md (RPL-1.5).

const std = @import("std");
const model = @import("model.zig");
const normalize = @import("normalize.zig");
const readers = @import("readers.zig");
const progress = @import("progress.zig");
const tool = @import("tool.zig");

const Session = model.Session;
const Stats = readers.Stats;
const api = "https://assistant.kagi.com/api";

fn parse(a: std.mem.Allocator, bytes: []const u8) ?std.json.Value {
    const parsed = std.json.parseFromSlice(std.json.Value, a, bytes, .{}) catch return null;
    return parsed.value;
}

const Fetch = struct {
    io: std.Io,
    a: std.mem.Allocator,
    cookie: ?[]const u8,
    cache_root: []const u8,
    curl: []const u8,

    /// curl with a hard timeout: a stalled Kagi request must never hang the whole export. The cookie goes in an argv header on this local machine.
    fn get(self: *Fetch, path: []const u8) ![]u8 {
        const url = if (std.mem.startsWith(u8, path, "http://") or std.mem.startsWith(u8, path, "https://"))
            path
        else
            try std.fmt.allocPrint(self.a, "{s}{s}", .{ api, path });
        var argv: std.ArrayList([]const u8) = .empty;
        try argv.appendSlice(self.a, &.{ self.curl, "--silent", "--show-error", "--fail", "--max-time", "20", "--compressed", "-A", "ai-export/1.0", "-H", "Accept: application/json" });
        if (self.cookie) |token| {
            // Kagi renamed the browser cookie to `assistant_session`; older deployments still read `kagi_session`. Send the one token under both names so either API generation authenticates.
            try argv.append(self.a, "-H");
            try argv.append(self.a, try std.fmt.allocPrint(self.a, "Cookie: assistant_session={s}; kagi_session={s}", .{ token, token }));
        }
        try argv.append(self.a, url);
        var child = std.process.spawn(self.io, .{ .argv = argv.items, .stdout = .pipe, .stderr = .ignore }) catch return error.KagiRequestFailed;
        var out: std.ArrayList(u8) = .empty;
        errdefer out.deinit(self.a);
        var buf: [8192]u8 = undefined;
        var reader = child.stdout.?.reader(self.io, &buf);
        while (true) {
            var chunk: [8192]u8 = undefined;
            const n = reader.interface.readSliceShort(&chunk) catch break;
            if (n == 0) break;
            try out.appendSlice(self.a, chunk[0..n]);
        }
        const term = child.wait(self.io) catch return error.KagiRequestFailed;
        switch (term) {
            .exited => |code| if (code != 0) return error.KagiHttpError,
            else => return error.KagiRequestFailed,
        }
        return out.toOwnedSlice(self.a);
    }

    /// Cached remote read. Callers choose the key so branch changes (new prompts, revived threads) naturally miss the cache and refetch.
    fn getCached(self: *Fetch, url: []const u8, key: []const u8, fallback_prefix: []const u8) ![]u8 {
        const dir = try std.fs.path.join(self.a, &.{ self.cache_root, "kagi" });
        const path = try std.fs.path.join(self.a, &.{ dir, key });
        if (std.Io.Dir.cwd().readFileAlloc(self.io, path, self.a, @fromBackingInt(@intCast(@as(u64, 128 << 20))))) |bytes| return bytes else |_| {}
        const bytes = self.get(url) catch {
            // Request failed: reuse the newest raw response cached for this endpoint/branch even if its revision key has changed.
            var fallback_dir = std.Io.Dir.cwd().openDir(self.io, dir, .{ .iterate = true }) catch return error.KagiRequestFailed;
            defer fallback_dir.close(self.io);
            var it = fallback_dir.iterate();
            while (it.next(self.io) catch null) |entry| {
                if (entry.kind != .file) continue;
                if (!std.mem.startsWith(u8, entry.name, fallback_prefix)) continue;
                const stale_path = try std.fs.path.join(self.a, &.{ dir, entry.name });
                if (std.Io.Dir.cwd().readFileAlloc(self.io, stale_path, self.a, @fromBackingInt(@intCast(@as(u64, 128 << 20))))) |old| return old else |_| {}
            }
            return error.KagiRequestFailed;
        };
        try std.Io.Dir.cwd().createDirPath(self.io, dir);
        try std.Io.Dir.cwd().writeFile(self.io, .{ .sub_path = path, .data = bytes });
        return bytes;
    }
};

fn itemsOf(value: std.json.Value, key: []const u8) []const std.json.Value {
    if (value == .object) {
        if (value.object.get(key)) |v| {
            if (v == .array) return v.array.items;
        }
    }
    if (value == .array) return value.array.items;
    return &.{};
}

fn nestedItems(value: std.json.Value, outer: []const u8, inner: []const u8) []const std.json.Value {
    if (value != .object) return &.{};
    const box = value.object.get(outer) orelse return &.{};
    if (box == .object) {
        if (box.object.get(inner)) |v| {
            if (v == .array) return v.array.items;
        }
    }
    if (box == .array) return box.array.items;
    return &.{};
}

/// The page cursor must be part of the cache key.
/// Keying only by branch, revision and total count made every page read the first page's cache entry, which duplicated the first page up to the 20-page cap.
fn pageCacheKey(a: std.mem.Allocator, branch_id: []const u8, page: usize, cursor: []const u8, revision: []const u8, count: u64) ![]u8 {
    const cursor_hash = @as(u64, @truncate(std.hash.Wyhash.hash(0, cursor)));
    // The revision is an ISO timestamp with `:` characters. Hash it so the cache name is valid on Windows.
    const revision_hash = @as(u64, @truncate(std.hash.Wyhash.hash(0, revision)));
    return std.fmt.allocPrint(a, "messages-{s}-{d}-{x}-{x}-{d}.json", .{
        branch_id,
        page,
        cursor_hash,
        revision_hash,
        count,
    });
}

/// Kagi marks temporary threads with a non-empty `temporary_duration` (`24h`, `7d`, or `30d`). Permanent threads omit it or use null.
fn isTemporary(conv: std.json.Value) bool {
    if (conv != .object) return false;
    const duration = model.jstr(conv.object, "temporary_duration") orelse return false;
    return duration.len > 0;
}

/// A present `has_more: false` must stop paging; checking for the key alone keeps replaying the first page. Only a literal true continues.
fn hasMore(value: std.json.Value) bool {
    if (value != .object) return false;
    const box = value.object.get("messages") orelse value;
    if (box != .object) return false;
    const flag = box.object.get("has_more") orelse return false;
    return flag == .bool and flag.bool;
}

fn fetchAttachments(a: std.mem.Allocator, fetch: ?*Fetch, item: std.json.Value, out: *std.ArrayList(model.Attachment), message_id: []const u8, message_index: i64) !void {
    const f = fetch orelse return;
    if (item != .object) return;
    const atts = item.object.get("attachments") orelse return;
    if (atts != .array) return;
    for (atts.array.items) |att| {
        if (att != .object) continue;
        const rel = model.jstr(att.object, "url") orelse continue;
        const filename = model.jstr(att.object, "filename") orelse model.jstr(att.object, "original_filename") orelse "attachment";
        const mime = model.jstr(att.object, "mime_type") orelse "";
        var ext = std.fs.path.extension(filename);
        if (ext.len > 1) ext = ext[1..] else if (std.mem.indexOfScalar(u8, mime, '/')) |slash| ext = mime[slash + 1 ..] else ext = "bin";
        const url = if (std.mem.startsWith(u8, rel, "/"))
            try std.fmt.allocPrint(a, "https://assistant.kagi.com{s}", .{rel})
        else
            rel;
        const key = try std.fmt.allocPrint(a, "attachment-{x}-{s}.bin", .{ @as(u64, @truncate(std.hash.Wyhash.hash(0, url))), ext });
        const bytes = f.getCached(url, key, try std.fmt.allocPrint(a, "attachment-{x}-", .{@as(u64, @truncate(std.hash.Wyhash.hash(0, url)))})) catch continue;
        try out.append(a, .{
            .title = try a.dupe(u8, model.jstr(att.object, "original_filename") orelse filename),
            .source_path = url,
            .extension = try a.dupe(u8, ext),
            .data = bytes,
            .message_id = message_id,
            .message_index = message_index,
        });
    }
}

fn addMessages(a: std.mem.Allocator, fetch: ?*Fetch, items: []const std.json.Value, out: *std.ArrayList(model.Message), attachments: *std.ArrayList(model.Attachment)) !void {
    for (items) |item| {
        if (item != .object) continue;
        var messages: std.ArrayList(model.Message) = .empty;
        try normalize.collectMessages(a, item, &messages, 0);
        for (messages.items) |m| try out.append(a, m);
        const last = if (out.items.len > 0) out.items[out.items.len - 1] else null;
        const message_index: i64 = if (out.items.len > 0) @intCast(out.items.len - 1) else -1;
        try fetchAttachments(a, fetch, item, attachments, if (last) |m| m.id else "", message_index);
    }
}

/// Kagi returns branch pages newest-first. Sort the finished transcript by the API's microsecond timestamps, using original order to break ties.
fn sortMessages(a: std.mem.Allocator, messages: *std.ArrayList(model.Message)) !void {
    if (messages.items.len < 2) return;
    const Ctx = struct {
        items: []const model.Message,

        fn lessThan(ctx: @This(), x: usize, y: usize) bool {
            const tx = ctx.items[x].time;
            const ty = ctx.items[y].time;
            if (tx.len > 0 and ty.len > 0) {
                const order = std.mem.order(u8, tx, ty);
                if (order == .lt) return true;
                if (order == .gt) return false;
            } else if (tx.len > 0) {
                return true;
            } else if (ty.len > 0) {
                return false;
            }
            return x < y;
        }
    };
    const indices = try a.alloc(usize, messages.items.len);
    for (indices, 0..) |*idx, i| idx.* = i;
    std.mem.sort(usize, indices, Ctx{ .items = messages.items }, Ctx.lessThan);
    var sorted: std.ArrayList(model.Message) = .empty;
    try sorted.ensureTotalCapacity(a, messages.items.len);
    for (indices) |idx| sorted.appendAssumeCapacity(messages.items[idx]);
    messages.deinit(a);
    messages.* = sorted;
}

fn dedupeMessages(a: std.mem.Allocator, messages: *std.ArrayList(model.Message)) void {
    var seen = std.StringHashMap(void).init(a);
    var i: usize = 0;
    while (i < messages.items.len) {
        const id = messages.items[i].id;
        if (id.len == 0) {
            i += 1;
            continue;
        }
        const gop = seen.getOrPut(id) catch {
            i += 1;
            continue;
        };
        if (gop.found_existing) {
            _ = messages.orderedRemove(i);
        } else {
            i += 1;
        }
    }
}

fn dedupeAttachments(a: std.mem.Allocator, attachments: *std.ArrayList(model.Attachment)) void {
    var seen = std.StringHashMap(void).init(a);
    var i: usize = 0;
    while (i < attachments.items.len) {
        const key = if (attachments.items[i].source_path.len > 0) attachments.items[i].source_path else attachments.items[i].title;
        if (key.len == 0) {
            i += 1;
            continue;
        }
        const gop = seen.getOrPut(key) catch {
            i += 1;
            continue;
        };
        if (gop.found_existing) {
            _ = attachments.orderedRemove(i);
        } else {
            i += 1;
        }
    }
}

fn remapAttachmentIndices(messages: []const model.Message, attachments: []model.Attachment) void {
    for (attachments) |*att| {
        if (att.message_id.len == 0) {
            att.message_index = -1;
            continue;
        }
        for (messages, 0..) |message, index| {
            if (std.mem.eql(u8, message.id, att.message_id)) {
                att.message_index = @intCast(index);
                break;
            }
        }
    }
}

fn addBranch(a: std.mem.Allocator, io: std.Io, fetch: *Fetch, branch: std.json.Value, title: []const u8, out: *std.ArrayList(Session), stats: *Stats) !void {
    if (branch != .object) return;
    const branch_id = model.idOf(branch.object);
    if (branch_id.len == 0) return;
    var messages: std.ArrayList(model.Message) = .empty;
    var attachments: std.ArrayList(model.Attachment) = .empty;
    var before: []const u8 = "";
    var page: usize = 0;
    while (page < 20) : (page += 1) {
        const path = if (before.len > 0)
            try std.fmt.allocPrint(a, "/branches/{s}/messages?limit=100&before={s}", .{ branch_id, before })
        else
            try std.fmt.allocPrint(a, "/branches/{s}/messages?limit=100", .{branch_id});
        const revision = model.firstTime(branch.object);
        const cache_key = try pageCacheKey(a, branch_id, page, if (before.len > 0) before else "first", revision, @intCast(branch.object.count()));
        const fallback_prefix = try std.fmt.allocPrint(a, "messages-{s}-{d}-", .{ branch_id, page });
        const bytes = fetch.getCached(path, cache_key, fallback_prefix) catch break;
        const value = parse(a, bytes) orelse break;
        const page_items = nestedItems(value, "messages", "items");
        if (page_items.len == 0) break;
        try addMessages(a, fetch, page_items, &messages, &attachments);
        var oldest: []const u8 = "";
        for (page_items) |item| {
            if (item != .object) continue;
            const id = model.idOf(item.object);
            const time = model.firstTime(item.object);
            if (oldest.len == 0 or (time.len > 0 and oldest.len > 0 and std.mem.order(u8, time, oldest) == .lt)) {
                oldest = time;
                if (id.len > 0) before = id;
            }
        }
        if (!hasMore(value)) break;
        if (before.len == 0) break;
    }
    dedupeMessages(a, &messages);
    dedupeAttachments(a, &attachments);
    try sortMessages(a, &messages);
    remapAttachmentIndices(messages.items, attachments.items);
    if (messages.items.len == 0) {
        stats.skipped += 1;
        return;
    }
    stats.scanned += 1;
    try out.append(a, .{
        .id = try a.dupe(u8, branch_id),
        .harness = "kagi",
        .title = try a.dupe(u8, if (title.len > 0) title else branch_id),
        .stamp = try model.stamp(a, io, model.firstTime(branch.object)),
        .source_path = try std.fmt.allocPrint(a, "kagi://branch/{s}", .{branch_id}),
        .messages = try messages.toOwnedSlice(a),
        .attachments = try attachments.toOwnedSlice(a),
    });
}

pub fn collectKagi(a: std.mem.Allocator, io: std.Io, env: *const std.process.Environ.Map, out: *std.ArrayList(Session), stats: *Stats, tracker: ?*progress.Tracker, cache_root: []const u8, include_temporary: bool) !void {
    const token = env.get("KAGI_SESSION") orelse return;
    if (std.mem.trim(u8, token, " \t\r\n").len == 0) return;
    const curl = (try tool.find(a, io, env, null, "curl")) orelse return error.KagiRequestFailed;

    var fetch = Fetch{ .io = io, .a = a, .cookie = token, .cache_root = cache_root, .curl = curl };

    // Enumerate the full conversation list with the web app's after_id cursor. /init only carries the first 50 rows; /api/conversations pages by 100.
    var after_id: []const u8 = "";
    var seen = std.StringHashMap(void).init(a);
    var page: usize = 0;
    var found: usize = 0;
    var total: usize = 0;
    while (page < 50) : (page += 1) {
        const path = if (after_id.len > 0)
            try std.fmt.allocPrint(a, "/conversations?limit=100&after_id={s}", .{after_id})
        else
            "/conversations?limit=100";
        const bytes = fetch.get(path) catch break;
        const value = parse(a, bytes) orelse break;
        var rows = itemsOf(value, "conversations");
        if (rows.len == 0 and value == .object) rows = itemsOf(value, "items");
        if (rows.len == 0) break;
        for (rows) |conv| {
            if (conv != .object) continue;
            const id = model.idOf(conv.object);
            if (id.len == 0) continue;
            if (seen.contains(id)) continue;
            try seen.put(try a.dupe(u8, id), {});
            found += 1;
            if (!include_temporary and isTemporary(conv)) {
                stats.temporary += 1;
                continue;
            }
            total += 1;
            if (tracker) |t| try t.note("kagi:conversations", total, 0);

            const title = model.titleOf(conv.object);
            const branch_bytes = fetch.get(try std.fmt.allocPrint(a, "/conversations/{s}/branches", .{id})) catch {
                stats.failed += 1;
                continue;
            };
            const branch_value = parse(a, branch_bytes) orelse {
                stats.failed += 1;
                continue;
            };
            const branches = itemsOf(branch_value, "branches");
            for (branches) |branch| addBranch(a, io, &fetch, branch, title, out, stats) catch {
                stats.failed += 1;
            };
        }
        var has_more = false;
        if (value == .object) {
            const cursor_field = value.object.get("conversations") orelse value;
            if (cursor_field == .object) {
                if (cursor_field.object.get("has_more")) |hm| has_more = hm == .bool and hm.bool;
            }
        }
        if (!has_more) break;
        after_id = try a.dupe(u8, model.idOf(rows[rows.len - 1].object));
        if (after_id.len == 0) break;
    }
    if (found == 0) return error.KagiNoConversationList;
}

pub fn collectShare(a: std.mem.Allocator, io: std.Io, env: *const std.process.Environ.Map, share_uuid: []const u8, out: *std.ArrayList(Session), stats: *Stats, cache_root: []const u8) !void {
    const curl = (try tool.find(a, io, env, null, "curl")) orelse return error.KagiRequestFailed;
    var fetch = Fetch{ .io = io, .a = a, .cookie = null, .cache_root = cache_root, .curl = curl };

    const bytes = try fetch.get(try std.fmt.allocPrint(a, "/shares/{s}", .{share_uuid}));
    const value = parse(a, bytes) orelse return error.KagiShareUnreadable;
    if (value != .object) return;
    const conv = value.object.get("conversation") orelse return;
    const title = if (conv == .object) model.titleOf(conv.object) else "";
    var messages: std.ArrayList(model.Message) = .empty;
    var attachments: std.ArrayList(model.Attachment) = .empty;
    try addMessages(a, &fetch, itemsOf(value, "messages"), &messages, &attachments);
    dedupeMessages(a, &messages);
    dedupeAttachments(a, &attachments);
    try sortMessages(a, &messages);
    remapAttachmentIndices(messages.items, attachments.items);
    if (messages.items.len == 0) {
        stats.skipped += 1;
        return;
    }
    stats.scanned += 1;
    try out.append(a, .{
        .id = try a.dupe(u8, share_uuid),
        .harness = "kagi",
        .title = try a.dupe(u8, if (title.len > 0) title else share_uuid),
        .stamp = try model.stamp(a, io, if (conv == .object) model.firstTime(conv.object) else ""),
        .source_path = try std.fmt.allocPrint(a, "kagi://share/{s}", .{share_uuid}),
        .messages = try messages.toOwnedSlice(a),
        .attachments = try attachments.toOwnedSlice(a),
    });
}

test "kagi page cache keys separate pages and cursors" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const first = try pageCacheKey(a, "branch", 0, "first", "2026-01-01T00:00:00.000000", 10);
    const page_one = try pageCacheKey(a, "branch", 1, "msg_1", "2026-01-01T00:00:00.000000", 10);
    const other_cursor = try pageCacheKey(a, "branch", 1, "msg_2", "2026-01-01T00:00:00.000000", 10);
    const other_revision = try pageCacheKey(a, "branch", 1, "msg_1", "2026-01-01T00:00:01.000000", 10);
    try std.testing.expect(!std.mem.eql(u8, first, page_one));
    try std.testing.expect(!std.mem.eql(u8, page_one, other_cursor));
    try std.testing.expect(!std.mem.eql(u8, page_one, other_revision));
    // Cache names must be valid on Windows: no colon from the ISO timestamp.
    try std.testing.expect(std.mem.indexOfScalar(u8, page_one, ':') == null);
}

test "kagi hasMore requires a literal true" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const false_value = parse(a, "{\"messages\":{\"items\":[],\"has_more\":false}}").?;
    const true_value = parse(a, "{\"messages\":{\"items\":[],\"has_more\":true}}").?;
    const missing = parse(a, "{\"messages\":{\"items\":[]}}").?;
    try std.testing.expect(!hasMore(false_value));
    try std.testing.expect(hasMore(true_value));
    try std.testing.expect(!hasMore(missing));
}

test "kagi marks temporary threads by temporary_duration" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try std.testing.expect(isTemporary(parse(a, "{\"temporary_duration\":\"24h\"}").?));
    try std.testing.expect(isTemporary(parse(a, "{\"temporary_duration\":\"7d\"}").?));
    try std.testing.expect(!isTemporary(parse(a, "{\"temporary_duration\":null}").?));
    try std.testing.expect(!isTemporary(parse(a, "{}").?));
}

test "kagi remaps attachment indices after sorting" {
    const messages = [_]model.Message{
        .{ .id = "new", .role = "assistant", .time = "2026-01-01T00:00:02" },
        .{ .id = "old", .role = "user", .time = "2026-01-01T00:00:01" },
    };
    var attachments = [_]model.Attachment{
        .{ .message_id = "old" },
        .{ .message_id = "new" },
    };
    remapAttachmentIndices(&messages, &attachments);
    try std.testing.expectEqual(@as(i64, 1), attachments[0].message_index);
    try std.testing.expectEqual(@as(i64, 0), attachments[1].message_index);
}

test "kagi dedupes repeated page messages and attachments" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var messages: std.ArrayList(model.Message) = .empty;
    try messages.append(a, .{ .id = "a", .role = "user" });
    try messages.append(a, .{ .id = "a", .role = "user" });
    try messages.append(a, .{ .id = "b", .role = "assistant" });
    dedupeMessages(a, &messages);
    try std.testing.expectEqual(@as(usize, 2), messages.items.len);
    var attachments: std.ArrayList(model.Attachment) = .empty;
    try attachments.append(a, .{ .source_path = "https://example.test/a.jpg" });
    try attachments.append(a, .{ .source_path = "https://example.test/a.jpg" });
    try attachments.append(a, .{ .source_path = "https://example.test/b.jpg" });
    dedupeAttachments(a, &attachments);
    try std.testing.expectEqual(@as(usize, 2), attachments.items.len);
}

test "kagi sorts branch messages oldest first" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var messages: std.ArrayList(model.Message) = .empty;
    try messages.append(a, .{ .role = "assistant", .time = "2026-01-01T00:00:02" });
    try messages.append(a, .{ .role = "user", .time = "2026-01-01T00:00:01" });
    try messages.append(a, .{ .role = "assistant", .time = "2026-01-01T00:00:03" });
    try sortMessages(a, &messages);
    try std.testing.expectEqualStrings("2026-01-01T00:00:01", messages.items[0].time);
    try std.testing.expectEqualStrings("2026-01-01T00:00:02", messages.items[1].time);
    try std.testing.expectEqualStrings("2026-01-01T00:00:03", messages.items[2].time);
}
