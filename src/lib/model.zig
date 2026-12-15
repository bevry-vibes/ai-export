// Unless explicitly acquired and licensed from Licensor under another
// license, the contents of this file are subject to the Reciprocal Public
// License ("RPL") Version 1.5, or subsequent versions as allowed by the RPL,
// and You may not copy or use this file in either source code or executable
// form, except in compliance with the terms and conditions of the RPL.
//
// All software distributed under the RPL is provided strictly on an "AS IS" basis, WITHOUT WARRANTY OF ANY KIND. See LICENSE.md (RPL-1.5).

const std = @import("std");

pub const MessageKind = enum { text, summary };

pub const Message = struct {
    id: []const u8 = "",
    kind: MessageKind = .text,
    role: []const u8 = "unknown",
    content: []const u8 = "",
    time: []const u8 = "",
    provider: []const u8 = "",
    model: []const u8 = "",
    /// Intermediate progress turn, tool-only turn, or error rather than a proper answer.
    update: bool = false,
    /// Harness-injected context envelope rather than something the user said.
    context: bool = false,
};

pub const ModelPair = struct {
    provider: []const u8 = "",
    model: []const u8 = "",
};

/// Parse the model shapes stores use: a plain model id, or the
/// `{"id":...,"providerID":...}` JSON blob opencode, kilo and friends keep.
pub fn parseModelPair(a: std.mem.Allocator, raw: []const u8) ModelPair {
    const trimmed = std.mem.trim(u8, raw, " \t\r\n");
    if (trimmed.len == 0) return .{};
    if (trimmed[0] != '{') return .{ .model = trimmed };
    const parsed = std.json.parseFromSlice(std.json.Value, a, trimmed, .{}) catch return .{ .model = trimmed };
    if (parsed.value != .object) return .{ .model = trimmed };
    const obj = parsed.value.object;
    const provider = jstr(obj, "providerID") orelse
        jstr(obj, "providerId") orelse
        jstr(obj, "provider") orelse
        jstr(obj, "modelProvider") orelse
        jstr(obj, "model_provider") orelse "";
    const model_name = jstr(obj, "id") orelse
        jstr(obj, "modelID") orelse
        jstr(obj, "modelId") orelse
        jstr(obj, "model") orelse "";
    return .{ .provider = provider, .model = model_name };
}

fn idFromObject(a: std.mem.Allocator, obj: std.json.ObjectMap) []const u8 {
    const keys = [_][]const u8{ "id", "message_id", "messageId", "messageID", "msg_id", "uuid" };
    for (keys) |key| {
        if (jstr(obj, key)) |value| {
            const trimmed = std.mem.trim(u8, value, " \t\r\n");
            if (trimmed.len > 0) return if (trimmed.len > 128) trimmed[0..128] else trimmed;
        }
        if (jint(obj, key)) |value| {
            return std.fmt.allocPrint(a, "{d}", .{value}) catch "";
        }
    }
    return "";
}

/// The harness-assigned id of a message, including the nested `payload` /
/// `metadata` shapes Codex and friends use. Empty when the store has none.
pub fn messageId(a: std.mem.Allocator, obj: std.json.ObjectMap) []const u8 {
    const direct = idFromObject(a, obj);
    if (direct.len > 0) return direct;
    const containers = [_][]const u8{ "payload", "message", "metadata" };
    for (containers) |key| {
        if (nested(obj, key)) |inner| {
            const found = idFromObject(a, inner);
            if (found.len > 0) return found;
        }
    }
    return "";
}

/// First string value for `key`, looking inside the common nested envelopes.
pub fn nestedString(obj: std.json.ObjectMap, key: []const u8) ?[]const u8 {
    if (jstr(obj, key)) |value| return value;
    const containers = [_][]const u8{ "payload", "metadata", "message", "session" };
    for (containers) |container| {
        if (nested(obj, container)) |inner| {
            if (jstr(inner, key)) |value| return value;
        }
    }
    return null;
}

pub const Attachment = struct {
    title: []const u8 = "attachment",
    source_path: []const u8 = "",
    extension: []const u8 = "bin",
    data: []const u8 = "",
    /// Message id/index when the store associates the attachment with a
    /// message; an empty id and -1 index mean it is session-level.
    message_id: []const u8 = "",
    message_index: i64 = -1,
};

pub const Session = struct {
    id: []const u8,
    harness: []const u8,
    title: []const u8,
    stamp: []const u8,
    provider: []const u8 = "",
    model: []const u8 = "",
    cwd: []const u8 = "",
    team: []const u8 = "",
    archived: bool = false,
    quarantined: bool = false,
    link_to: []const u8 = "",
    source_path: []const u8,
    messages: []const Message = &.{},
    attachments: []const Attachment = &.{},
};

pub fn jstr(obj: std.json.ObjectMap, key: []const u8) ?[]const u8 {
    const value = obj.get(key) orelse return null;
    return switch (value) {
        .string => |s| s,
        else => null,
    };
}

pub fn jint(obj: std.json.ObjectMap, key: []const u8) ?i64 {
    const value = obj.get(key) orelse return null;
    return switch (value) {
        .integer => |n| n,
        .float => |n| @intFromFloat(n),
        else => null,
    };
}

/// Lowercase slug for file names: runs of non-alphanumerics become one dash.
pub fn slug(a: std.mem.Allocator, raw: []const u8) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(a);
    var pending_dash = false;
    for (raw) |c| {
        const lower = std.ascii.toLower(c);
        if (std.ascii.isAlphanumeric(lower)) {
            if (pending_dash and out.items.len > 0) try out.append(a, '-');
            pending_dash = false;
            if (out.items.len < 60) try out.append(a, lower);
        } else {
            pending_dash = true;
        }
    }
    while (out.items.len > 0 and out.items[out.items.len - 1] == '-') _ = out.pop();
    if (out.items.len == 0) try out.appendSlice(a, "untitled");
    return out.toOwnedSlice(a);
}

fn daysFromCivil(year: i64, month: i64, day: i64) i64 {
    const y = year - @as(i64, if (month <= 2) 1 else 0);
    const era = @divFloor(y, 400);
    const yoe = y - era * 400;
    const shifted = month + @as(i64, if (month > 2) -3 else 9);
    const doy = @divTrunc(153 * shifted + 2, 5) + day - 1;
    const doe = yoe * 365 + @divTrunc(yoe, 4) - @divTrunc(yoe, 100) + doy;
    return era * 146097 + doe - 719468;
}

/// Parse the common ISO-8601 shape `YYYY-MM-DDTHH:MM:SS[.fff][Z|+HH:MM]`.
fn isoSecs(raw: []const u8) ?i64 {
    if (raw.len < 19) return null;
    if (raw[4] != '-' or raw[7] != '-' or (raw[10] != 'T' and raw[10] != ' ')) return null;
    const year = std.fmt.parseInt(i64, raw[0..4], 10) catch return null;
    const month = std.fmt.parseInt(i64, raw[5..7], 10) catch return null;
    const day = std.fmt.parseInt(i64, raw[8..10], 10) catch return null;
    const hour = std.fmt.parseInt(i64, raw[11..13], 10) catch return null;
    const minute = std.fmt.parseInt(i64, raw[14..16], 10) catch return null;
    const second = std.fmt.parseInt(i64, raw[17..19], 10) catch return null;
    var secs = daysFromCivil(year, month, day) * 86400 + hour * 3600 + minute * 60 + second;
    var i: usize = 19;
    if (i < raw.len and raw[i] == '.') {
        i += 1;
        while (i < raw.len and std.ascii.isDigit(raw[i])) : (i += 1) {}
    }
    if (i < raw.len and (raw[i] == '+' or raw[i] == '-')) {
        const sign: i64 = if (raw[i] == '+') -1 else 1;
        // Offsets arrive as +HH:MM (ISO) or +HHMM (Freehand's session.json `created` stamp).
        if (i + 6 <= raw.len and raw[i + 3] == ':') {
            const oh = std.fmt.parseInt(i64, raw[i + 1 .. i + 3], 10) catch return null;
            const om = std.fmt.parseInt(i64, raw[i + 4 .. i + 6], 10) catch return null;
            secs += sign * (oh * 3600 + om * 60);
        } else if (i + 5 == raw.len) {
            const oh = std.fmt.parseInt(i64, raw[i + 1 .. i + 3], 10) catch return null;
            const om = std.fmt.parseInt(i64, raw[i + 3 .. i + 5], 10) catch return null;
            secs += sign * (oh * 3600 + om * 60);
        } else return null;
    }
    return secs;
}

/// Parse the common message timestamp shapes into Unix milliseconds.
/// Numeric values are seconds unless they are large enough to be milliseconds.
/// ISO values accept `T` or a space, optional fractional seconds, and an optional `Z` or `+HH:MM` offset.
fn unixMillis(raw: []const u8) ?i64 {
    const value = std.mem.trim(u8, raw, " \t\r\n");
    if (value.len == 0) return null;
    var all_digits = true;
    for (value) |c| {
        if (!std.ascii.isDigit(c)) {
            all_digits = false;
            break;
        }
    }
    if (all_digits) {
        const number = std.fmt.parseInt(i64, value, 10) catch return null;
        if (number < 0) return null;
        return if (number > 100_000_000_000) number else number * 1000;
    }
    if (value.len < 19) return null;
    if (value[4] != '-' or value[7] != '-' or (value[10] != 'T' and value[10] != ' ')) return null;
    const year = std.fmt.parseInt(i64, value[0..4], 10) catch return null;
    const month = std.fmt.parseInt(i64, value[5..7], 10) catch return null;
    const day = std.fmt.parseInt(i64, value[8..10], 10) catch return null;
    const hour = std.fmt.parseInt(i64, value[11..13], 10) catch return null;
    const minute = std.fmt.parseInt(i64, value[14..16], 10) catch return null;
    const second = std.fmt.parseInt(i64, value[17..19], 10) catch return null;
    if (month < 1 or month > 12 or day < 1 or day > 31 or hour > 23 or minute > 59 or second > 60) return null;
    var millis = (daysFromCivil(year, month, day) * 86400 + hour * 3600 + minute * 60 + second) * 1000;
    var i: usize = 19;
    if (i < value.len and value[i] == '.') {
        i += 1;
        var fraction: i64 = 0;
        var digits: usize = 0;
        while (i < value.len and std.ascii.isDigit(value[i]) and digits < 3) : (i += 1) {
            fraction = fraction * 10 + (value[i] - '0');
            digits += 1;
        }
        while (i < value.len and std.ascii.isDigit(value[i])) : (i += 1) {}
        while (digits < 3) : (digits += 1) fraction *= 10;
        millis += fraction;
    }
    if (i < value.len and (value[i] == '+' or value[i] == '-')) {
        const direction: i64 = if (value[i] == '+') -1 else 1;
        // Offsets arrive as +HH:MM (ISO) or +HHMM (Freehand's session.json `created` stamp).
        if (i + 6 <= value.len and value[i + 3] == ':') {
            const offset_hours = std.fmt.parseInt(i64, value[i + 1 .. i + 3], 10) catch return null;
            const offset_minutes = std.fmt.parseInt(i64, value[i + 4 .. i + 6], 10) catch return null;
            millis += direction * (offset_hours * 3600 + offset_minutes * 60) * 1000;
        } else if (i + 5 == value.len) {
            const offset_hours = std.fmt.parseInt(i64, value[i + 1 .. i + 3], 10) catch return null;
            const offset_minutes = std.fmt.parseInt(i64, value[i + 3 .. i + 5], 10) catch return null;
            millis += direction * (offset_hours * 3600 + offset_minutes * 60) * 1000;
        } else return null;
    }
    if (millis < 0) return null;
    return millis;
}

/// Normalize a message timestamp to ISO 8601 UTC with milliseconds: `YYYY-MM-DDTHH:MM:SS.sssZ`.
/// Returns null when the source has no usable timestamp. It never falls back to the current time.
pub fn isoTime(a: std.mem.Allocator, raw: []const u8) !?[]u8 {
    const millis = unixMillis(raw) orelse return null;
    const secs: u64 = @intCast(@divTrunc(millis, 1000));
    const milliseconds: u32 = @intCast(@mod(millis, 1000));
    const epoch: std.time.epoch.EpochSeconds = .{ .secs = secs };
    const day = epoch.getEpochDay();
    const year_day = day.calculateYearDay();
    const month_day = year_day.calculateMonthDay();
    const day_seconds = epoch.getDaySeconds();
    return try std.fmt.allocPrint(a, "{d:0>4}-{d:0>2}-{d:0>2}T{d:0>2}:{d:0>2}:{d:0>2}.{d:0>3}Z", .{
        year_day.year,
        @backingInt(month_day.month),
        @as(u32, month_day.day_index) + 1,
        day_seconds.getHoursIntoDay(),
        day_seconds.getMinutesIntoHour(),
        day_seconds.getSecondsIntoMinute(),
        milliseconds,
    });
}

/// Filesystem-safe UTC timestamp: YYYYMMDDTHHMMSSZ.
pub fn stamp(a: std.mem.Allocator, io: std.Io, raw: []const u8) ![]u8 {
    var secs: ?u64 = null;
    if (raw.len > 0) {
        var all_digits = true;
        for (raw) |c| {
            if (!std.ascii.isDigit(c)) {
                all_digits = false;
                break;
            }
        }
        if (all_digits) {
            const value = std.fmt.parseInt(u64, raw, 10) catch 0;
            secs = if (value > 100_000_000_000) @intCast(@divTrunc(value, 1000)) else value;
        } else if (isoSecs(raw)) |parsed| {
            if (parsed >= 0) secs = @intCast(parsed);
        }
    }
    const now_ns = std.Io.Timestamp.now(io, .real).nanoseconds;
    const now_secs: u64 = if (now_ns > 0) @intCast(@divTrunc(now_ns, std.time.ns_per_s)) else 0;
    const epoch: std.time.epoch.EpochSeconds = .{ .secs = secs orelse now_secs };
    const day = epoch.getEpochDay();
    const yd = day.calculateYearDay();
    const md = yd.calculateMonthDay();
    const ds = epoch.getDaySeconds();
    return std.fmt.allocPrint(a, "{d:0>4}-{d:0>2}-{d:0>2} {d:0>2}-{d:0>2}", .{
        yd.year,
        @backingInt(md.month),
        @as(u32, md.day_index) + 1,
        ds.getHoursIntoDay(),
        ds.getMinutesIntoHour(),
    });
}

fn lastCodepointStart(bytes: []const u8) ?usize {
    if (bytes.len == 0) return null;
    var i = bytes.len - 1;
    var extra: usize = 0;
    while (i > 0 and (bytes[i] & 0b1100_0000) == 0b1000_0000 and extra < 3) : (extra += 1) i -= 1;
    const expected = std.unicode.utf8ByteSequenceLength(bytes[i]) catch return null;
    if (@as(usize, expected) != bytes.len - i) return null;
    return i;
}

fn isTitleTrim(c: u21) bool {
    if (c < 0x80) {
        const byte: u8 = @intCast(c);
        return std.ascii.isWhitespace(byte) or std.ascii.isPunctuation(byte);
    }
    return switch (c) {
        0x00A0, 0x1680, 0x2000...0x200A, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000 => true,
        0x00A1, 0x00A7, 0x00AB, 0x00B6, 0x00B7, 0x00BB, 0x00BF,
        0x060C, 0x061B, 0x061F, 0x06D4,
        0x2010...0x2027, 0x2030...0x205E,
        0x2E00...0x2E7F,
        0x3001...0x3003, 0x3008...0x3011, 0x3014...0x301F, 0x3030, 0x303D,
        0xFE10...0xFE19, 0xFE30...0xFE6B,
        0xFF01...0xFF0F, 0xFF1A...0xFF20, 0xFF3B...0xFF40, 0xFF5B...0xFF65,
        => true,
        else => false,
    };
}

/// Keep titles human: spaces and punctuation stay inside the title,
/// filesystem-hostile bytes go, and trailing whitespace and punctuation are stripped.
pub fn humanTitle(a: std.mem.Allocator, raw: []const u8) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(a);
    var pending_space = false;
    for (raw) |c| {
        if (c < 0x20 or c == '/' or c == '\\' or c == ':' or c == '*' or c == '?' or c == '"' or c == '<' or c == '>' or c == '|') {
            pending_space = out.items.len > 0;
            continue;
        }
        if (std.ascii.isWhitespace(c)) {
            pending_space = out.items.len > 0;
            continue;
        }
        if (pending_space and out.items.len > 0) try out.append(a, ' ');
        pending_space = false;
        if (out.items.len < 70) try out.append(a, c);
    }
    while (out.items.len > 0) {
        const start = lastCodepointStart(out.items) orelse break;
        const c = std.unicode.utf8Decode(out.items[start..]) catch break;
        if (!isTitleTrim(c)) break;
        while (out.items.len > start) _ = out.pop();
    }
    if (out.items.len == 0) try out.appendSlice(a, "Untitled session");
    return out.toOwnedSlice(a);
}

/// Stable hash of the export payload: used to skip sessions that did not change.
pub fn hashMessages(messages: []const Message, attachments: []const Attachment) u64 {
    var hasher = std.hash.Wyhash.init(0);
    for (messages) |m| {
        hasher.update(m.role);
        hasher.update(m.content);
        hasher.update(m.time);
    }
    for (attachments) |att| {
        hasher.update(att.title);
        hasher.update(att.source_path);
    }
    return hasher.final();
}

fn nested(obj: std.json.ObjectMap, key: []const u8) ?std.json.ObjectMap {
    const value = obj.get(key) orelse return null;
    return if (value == .object) value.object else null;
}

test "isoTime normalizes epoch and ISO timestamps to UTC milliseconds" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    try std.testing.expectEqualStrings("2026-12-04T00:40:08.453Z", (try isoTime(a, "1796344808453")).?);
    try std.testing.expectEqualStrings("2026-12-04T00:40:08.000Z", (try isoTime(a, "2026-12-04T08:40:08+08:00")).?);
    try std.testing.expectEqualStrings("2026-12-04T00:40:08.000Z", (try isoTime(a, "2026-12-04T08:40:08+0800")).?);
    try std.testing.expectEqualStrings("2026-12-04T00:40:08.123Z", (try isoTime(a, "2026-12-04T00:40:08.123456Z")).?);
    try std.testing.expectEqualStrings("2026-12-04T00:40:08.000Z", (try isoTime(a, "2026-12-04 00:40:08")).?);
    try std.testing.expect((try isoTime(a, "")) == null);
    try std.testing.expect((try isoTime(a, "not a timestamp")) == null);
}

/// First timestamp-looking value, including common nested `metadata` / `payload`
/// objects. Caller owns the returned string only when it came from an integer.
pub fn firstTime(obj: std.json.ObjectMap) []const u8 {
    const keys = [_][]const u8{ "createdAt", "created_at", "time_created", "timestamp", "startedAt", "started_at", "updatedAt", "updated_at", "time", "ts" };
    for (keys) |key| {
        if (jstr(obj, key)) |v| return v;
        if (jint(obj, key)) |n| {
            return std.fmt.allocPrint(std.heap.page_allocator, "{d}", .{n}) catch "";
        }
    }
    const containers = [_][]const u8{ "metadata", "payload", "time", "info" };
    for (containers) |key| {
        if (nested(obj, key)) |inner| {
            const found = firstTime(inner);
            if (found.len > 0) return found;
        }
    }
    return "";
}

pub fn titleOf(obj: std.json.ObjectMap) []const u8 {
    if (jstr(obj, "title")) |v| return v;
    if (jstr(obj, "name")) |v| return v;
    if (nested(obj, "metadata")) |meta| {
        if (jstr(meta, "title")) |v| return v;
    }
    return "";
}

pub fn idOf(obj: std.json.ObjectMap) []const u8 {
    const keys = [_][]const u8{ "session_id", "sessionId", "id", "uuid", "traceId", "requestId" };
    for (keys) |key| {
        if (jstr(obj, key)) |v| return v;
    }
    if (nested(obj, "metadata")) |meta| {
        for (keys) |key| {
            if (jstr(meta, key)) |v| return v;
        }
    }
    if (nested(obj, "payload")) |payload| {
        for (keys) |key| {
            if (jstr(payload, key)) |v| return v;
        }
    }
    return "";
}

/// Short deterministic suffix from a full session id.
pub fn shortId(a: std.mem.Allocator, id: []const u8) ![]u8 {
    const hash: u32 = @truncate(std.hash.Wyhash.hash(0, id));
    return std.fmt.allocPrint(a, "{x:0>8}", .{hash});
}
