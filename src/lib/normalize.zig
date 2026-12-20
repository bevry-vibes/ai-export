// Unless explicitly acquired and licensed from Licensor under another
// license, the contents of this file are subject to the Reciprocal Public
// License ("RPL") Version 1.5, or subsequent versions as allowed by the RPL,
// and You may not copy or use this file in either source code or executable
// form, except in compliance with the terms and conditions of the RPL.
//
// All software distributed under the RPL is provided strictly on an "AS IS" basis, WITHOUT WARRANTY OF ANY KIND. See LICENSE.md (RPL-1.5).

const std = @import("std");
const model = @import("model.zig");

const Message = model.Message;
const Attachment = model.Attachment;

fn roleOf(raw: []const u8) ?[]const u8 {
    if (std.mem.eql(u8, raw, "user") or std.mem.eql(u8, raw, "human") or
        std.mem.eql(u8, raw, "user_message") or std.mem.eql(u8, raw, "prompt")) return "user";
    if (std.mem.eql(u8, raw, "assistant") or std.mem.eql(u8, raw, "agent") or
        std.mem.eql(u8, raw, "ai") or std.mem.eql(u8, raw, "model") or
        std.mem.eql(u8, raw, "agent_message")) return "assistant";
    return null;
}

fn appendText(a: std.mem.Allocator, out: *std.ArrayList(u8), text: []const u8) !void {
    if (out.items.len > 0) try out.append(a, '\n');
    try out.appendSlice(a, text);
}

/// Harnesses such as Cline store tool results as `role: "user"` messages whose `content`
/// array mixes text blocks with tool/thinking blocks. Those are not conversation text: skip
/// them by block type so raw tool payloads and reasoning never reach transcripts or companions.
fn isNonTextBlock(obj: std.json.ObjectMap) bool {
    if (obj.get("functionCall") != null or obj.get("functionResponse") != null) return true;
    if (obj.get("thought")) |value| {
        if (value == .bool and value.bool) return true;
    }
    const kind = model.jstr(obj, "type") orelse return false;
    const non_text = [_][]const u8{
        "tool_result",       "tool_use",  "tool_call", "tool_calls",
        "toolResult",        "toolUse",   "toolCall",  "thinking",
        "redacted_thinking", "reasoning", "image",     "image_url",
        "audio",             "file",      "document",
    };
    for (non_text) |name| {
        if (std.mem.eql(u8, kind, name)) return true;
    }
    return false;
}

/// Flatten a message body (string, block array, or nested object) into plain text.
pub fn contentText(a: std.mem.Allocator, value: std.json.Value, depth: u8) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(a);
    switch (value) {
        .string => |s| try appendText(a, &out, s),
        .array => |arr| {
            for (arr.items) |item| {
                const piece = try contentText(a, item, depth + 1);
                if (piece.len > 0) try appendText(a, &out, piece);
            }
        },
        .object => |obj| {
            if (isNonTextBlock(obj)) return out.toOwnedSlice(a);
            const keys = [_][]const u8{ "text", "content", "message", "parts", "value" };
            for (keys) |key| {
                if (obj.get(key)) |item| {
                    const piece = try contentText(a, item, depth + 1);
                    if (piece.len > 0) try appendText(a, &out, piece);
                }
            }
        },
        else => {},
    }
    return out.toOwnedSlice(a);
}

fn modelOf(obj: std.json.ObjectMap) []const u8 {
    const keys = [_][]const u8{ "model", "model_name", "modelName", "modelId", "model_id", "modelID" };
    for (keys) |key| if (model.jstr(obj, key)) |v| return v;
    return "";
}

fn providerOf(obj: std.json.ObjectMap) []const u8 {
    const keys = [_][]const u8{ "provider", "provider_name", "providerName", "providerID", "provider_id", "model_provider", "modelProvider" };
    for (keys) |key| if (model.jstr(obj, key)) |v| return v;
    return "";
}

/// Structural markers that a stored message is an intermediate turn rather than an answer.
/// Used by every harness whose transcript is JSON (cline, codex, claude, freehand, ...).
pub fn isUpdateValue(value: std.json.Value, depth: u8) bool {
    if (depth > 24) return false;
    switch (value) {
        .array => |arr| {
            for (arr.items) |item| if (isUpdateValue(item, depth + 1)) return true;
        },
        .object => |obj| {
            const kinds = [_][]const u8{ "tool_use", "tool_call", "tool_result", "toolUse", "toolCall", "toolResult", "tool", "patch", "toolRequest", "toolResponse", "error" };
            if (model.jstr(obj, "type")) |kind| {
                for (kinds) |marker| if (std.mem.eql(u8, kind, marker)) return true;
            }
            for ([_][]const u8{ "tool_calls", "toolCalls" }) |key| {
                if (obj.get(key)) |calls| {
                    if (calls == .array and calls.array.items.len > 0) return true;
                }
            }
            // Qwen/Gemini-style function calls and results are tool turns, not answers.
            if (obj.get("functionCall") != null or obj.get("functionResponse") != null) return true;
            for ([_][]const u8{ "stopReason", "finishReason", "finish_reason" }) |key| {
                if (model.jstr(obj, key)) |reason| {
                    const updates = [_][]const u8{ "toolUse", "tool_use", "error", "aborted", "interrupted" };
                    for (updates) |marker| if (std.mem.eql(u8, reason, marker)) return true;
                }
            }
            if (obj.get("metadata")) |md| {
                if (md == .object) {
                    if (model.jstr(md.object, "displayRole")) |display| {
                        if (std.mem.eql(u8, display, "error")) return true;
                    }
                    if (md.object.get("displayOnly")) |v| {
                        if (v == .bool and v.bool) return true;
                    }
                }
            }
            if (obj.get("is_error")) |v| {
                if (v == .bool and v.bool) return true;
            }
            const keys = [_][]const u8{ "content", "parts", "message", "payload", "items", "messages", "data", "request", "response", "body" };
            for (keys) |key| {
                if (obj.get(key)) |item| if (isUpdateValue(item, depth + 1)) return true;
            }
        },
        else => {},
    }
    return false;
}

fn stripBlocks(a: std.mem.Allocator, text: []const u8, open: []const u8, close: []const u8) ![]const u8 {
    if (std.mem.indexOf(u8, text, open) == null) return a.dupe(u8, text);
    var out: std.ArrayList(u8) = .empty;
    var rest = text;
    while (std.mem.indexOf(u8, rest, open)) |start| {
        const head = std.mem.trimEnd(u8, rest[0..start], " \t\r\n");
        if (head.len > 0) {
            if (out.items.len > 0) try out.append(a, '\n');
            try out.appendSlice(a, head);
        }
        const after = rest[start + open.len ..];
        const end = std.mem.indexOf(u8, after, close) orelse {
            rest = "";
            break;
        };
        rest = std.mem.trimStart(u8, after[end + close.len ..], " \t\r\n");
    }
    if (rest.len > 0) {
        if (out.items.len > 0) try out.append(a, '\n');
        try out.appendSlice(a, rest);
    }
    return out.toOwnedSlice(a);
}

/// Harnesses wrap human text in UI envelopes: Cline's user_input, Freehand's
/// context, Kilo's mode_notice and system-reminder. None of it is user content.
pub fn cleanUserText(a: std.mem.Allocator, text: []const u8) ![]const u8 {
    var body = std.mem.trim(u8, text, " \t\r\n");
    const close_input = "</user_input>";
    if (std.mem.startsWith(u8, body, "<user_input")) {
        if (std.mem.indexOfScalar(u8, body, '>')) |open_end| {
            if (std.mem.endsWith(u8, body, close_input)) {
                body = std.mem.trim(u8, body[open_end + 1 .. body.len - close_input.len], " \t\r\n");
            }
        }
    }
    const close_context = "</context>";
    if (std.mem.startsWith(u8, body, "<context>")) {
        if (std.mem.indexOf(u8, body, close_context)) |close| {
            body = std.mem.trim(u8, body[close + close_context.len ..], " \t\r\n");
        }
    }
    body = try stripBlocks(a, body, "<mode_notice>", "</mode_notice>");
    body = try stripBlocks(a, body, "<system-reminder>", "</system-reminder>");
    return a.dupe(u8, body);
}

fn addMessage(a: std.mem.Allocator, out: *std.ArrayList(Message), role: []const u8, body: std.json.Value, time: []const u8, meta: std.json.ObjectMap, update: bool) !void {
    var text: []const u8 = try contentText(a, body, 0);
    if (text.len == 0) return;
    if (std.mem.eql(u8, role, "user")) text = try cleanUserText(a, text);
    if (text.len == 0) return;
    const is_context = std.mem.eql(u8, role, "user") and
        (std.mem.indexOf(u8, text, "<environment_context>") != null or std.mem.indexOf(u8, text, "<INSTRUCTIONS>") != null);
    var model_name = modelOf(meta);
    var provider = providerOf(meta);
    if (model_name.len == 0 or provider.len == 0) {
        if (meta.get("model")) |v| {
            if (v == .object) {
                if (model_name.len == 0) model_name = modelOf(v.object);
                if (provider.len == 0) provider = providerOf(v.object);
            }
        }
    }
    try out.append(a, .{
        .id = model.messageId(a, meta),
        .role = role,
        .content = text,
        .time = time,
        .provider = provider,
        .model = model_name,
        .update = update,
        .context = is_context,
    });
}

/// Walk a parsed transcript and collect user/assistant messages in file order.
pub fn collectMessages(a: std.mem.Allocator, value: std.json.Value, out: *std.ArrayList(Message), depth: u8) !void {
    if (depth > 24) return;
    switch (value) {
        .array => |arr| {
            for (arr.items) |item| try collectMessages(a, item, out, depth + 1);
        },
        .object => |obj| {
            var role: ?[]const u8 = null;
            if (model.jstr(obj, "role")) |raw| role = roleOf(raw);
            if (role == null) {
                if (model.jstr(obj, "type")) |raw| role = roleOf(raw);
            }
            if (role == null) {
                if (model.jstr(obj, "sender")) |raw| role = roleOf(raw);
            }
            if (role == null) {
                if (obj.get("payload")) |payload| {
                    if (payload == .object) {
                        if (model.jstr(payload.object, "type")) |raw| role = roleOf(raw);
                    }
                }
            }
            if (role) |r| {
                var body: ?std.json.Value = null;
                if (obj.get("raw_content")) |raw| {
                    if (raw == .string and std.mem.trim(u8, raw.string, " \t\r\n").len > 0) body = raw;
                }
                if (body == null) body = obj.get("content") orelse obj.get("message") orelse obj.get("text");
                if (body == null) {
                    if (obj.get("payload")) |payload| {
                        if (payload == .object) body = payload.object.get("message") orelse payload.object.get("content");
                    }
                }
                if (body) |b| {
                    const time = model.firstTime(obj);
                    try addMessage(a, out, r, b, time, obj, isUpdateValue(.{ .object = obj }, 0));
                    return;
                }
            }
            // transcript envelopes hold messages under these keys
            const keys = [_][]const u8{ "items", "messages", "chat_messages", "records", "data", "payload", "session", "conversation", "chat", "thread", "message", "request", "response", "body" };
            for (keys) |key| {
                if (obj.get(key)) |item| try collectMessages(a, item, out, depth + 1);
            }
        },
        else => {},
    }
}

fn addPath(a: std.mem.Allocator, out: *std.ArrayList(Attachment), raw: []const u8) !void {
    if (raw.len == 0 or raw.len > 4096) return;
    if (std.mem.indexOfScalar(u8, raw, '\n') != null) return;
    const base = std.fs.path.basename(raw);
    if (base.len == 0) return;
    var ext = std.fs.path.extension(base);
    if (ext.len > 1) ext = ext[1..] else ext = "bin";
    try out.append(a, .{
        .title = try a.dupe(u8, base),
        .source_path = try a.dupe(u8, raw),
        .extension = try a.dupe(u8, ext),
    });
}

/// Collect file paths mentioned in attachment-like fields.
pub fn collectAttachments(a: std.mem.Allocator, value: std.json.Value, out: *std.ArrayList(Attachment), depth: u8) !void {
    if (depth > 24) return;
    switch (value) {
        .array => |arr| {
            for (arr.items) |item| try collectAttachments(a, item, out, depth + 1);
        },
        .object => |obj| {
            const path_keys = [_][]const u8{ "path", "file_path", "filepath", "filename", "filePath", "url" };
            for (path_keys) |key| {
                if (model.jstr(obj, key)) |raw| {
                    if (std.mem.startsWith(u8, raw, "/") or std.mem.indexOf(u8, raw, "://") == null) {
                        try addPath(a, out, raw);
                    }
                }
            }
            const keys = [_][]const u8{ "attachments", "files", "images", "message", "messages", "items", "content", "parts", "payload", "data", "records" };
            for (keys) |key| {
                if (obj.get(key)) |item| try collectAttachments(a, item, out, depth + 1);
            }
        },
        else => {},
    }
}
