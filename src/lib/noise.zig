// Unless explicitly acquired and licensed from Licensor under another
// license, the contents of this file are subject to the Reciprocal Public
// License ("RPL") Version 1.5, or subsequent versions as allowed by the RPL,
// and You may not copy or use this file in either source code or executable
// form, except in compliance with the terms and conditions of the RPL.
//
// All software distributed under the RPL is provided strictly on an "AS IS" basis, WITHOUT WARRANTY OF ANY KIND. See LICENSE.md (RPL-1.5).

const std = @import("std");
const model = @import("model.zig");

/// Fixture-capture commands are exclusive to agent-detect; any matching
/// session is noise regardless of how many progress or follow-up turns the
/// harness recorded. The command prompt always starts with `run`.
const fixture_patterns = [_][]const u8{
    "agentdetectdev fixtures capture",
    "agentdetect fixtures capture",
    // Windows command lines keep the executable suffix. Normalisation removes the dot, not the `exe`.
    "agentdetectdevexe fixtures capture",
    "agentdetectexe fixtures capture",
};

/// Repeated short probes can also appear in ordinary conversations, so those
/// only qualify while they have no more than one distinct final response.
const probe_patterns = [_][]const u8{
    "reply with exactly",
    "reply with the single word",
};
const probe_exact = [_][]const u8{"reply ok"};

pub const Shape = struct {
    messages: usize = 0,
    users: usize = 0,
    first_prompt_len: usize = 0,
    max_prompt_len: usize = 0,
    systems: usize = 0,
};

/// Structural facts about a session, reported in the list output for review.
pub fn shape(session: model.Session) Shape {
    var out = Shape{};
    out.messages = session.messages.len;
    for (session.messages) |message| {
        if (!std.mem.eql(u8, message.role, "user")) continue;
        if (out.users == 0) out.first_prompt_len = message.content.len;
        if (message.content.len > out.max_prompt_len) out.max_prompt_len = message.content.len;
        out.users += 1;
    }
    for (session.messages) |message| {
        if (!std.mem.eql(u8, message.role, "user")) out.systems += 1;
    }
    return out;
}

/// Lowercase, drop punctuation, collapse whitespace. Used for both the match
/// and the de-duplication so formatting drift does not create false variants.
fn normalized(a: std.mem.Allocator, text: []const u8) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(a);
    for (text) |c| {
        if (std.ascii.isAlphanumeric(c)) {
            try out.append(a, std.ascii.toLower(c));
        } else if (c == ' ' or c == '\t' or c == '\n' or c == '\r') {
            if (out.items.len > 0 and out.items[out.items.len - 1] != ' ') try out.append(a, ' ');
        }
    }
    return out.toOwnedSlice(a);
}

fn isPrompt(message: model.Message) bool {
    return std.mem.eql(u8, message.role, "user") and !message.context and !message.update and message.kind != .summary;
}

fn isResponse(message: model.Message) bool {
    return std.mem.eql(u8, message.role, "assistant") and !message.context and !message.update and message.kind != .summary;
}

/// Match the first real prompt, then de-duplicate real responses by normalized
/// content. Harness context entries, summaries, and intermediate updates are
/// not prompts or answers and never count. Noise has no response, or exactly
/// one distinct one.
pub fn match(a: std.mem.Allocator, session: model.Session) ?[]const u8 {
    if (session.messages.len == 0) return null;

    var first: ?model.Message = null;
    for (session.messages) |message| {
        if (isPrompt(message)) {
            first = message;
            break;
        }
        // A genuine response before any prompt is not a fixture/noise session.
        if (isResponse(message)) return null;
    }
    const prompt = first orelse return null;
    const head = normalized(a, prompt.content) catch return null;
    const trimmed = std.mem.trim(u8, head, " ");

    if (std.mem.startsWith(u8, trimmed, "run ")) {
        for (fixture_patterns) |pattern| {
            if (std.mem.indexOf(u8, head, pattern) != null) return pattern;
        }
    }

    var found: ?[]const u8 = null;
    for (probe_patterns) |pattern| {
        if (std.mem.indexOf(u8, head, pattern) != null) {
            found = pattern;
            break;
        }
    }
    if (found == null) {
        for (probe_exact) |word| {
            if (std.mem.eql(u8, trimmed, word)) {
                found = word;
                break;
            }
        }
    }
    if (found == null) return null;

    var seen = std.StringHashMap(void).init(a);
    var responses: usize = 0;
    for (session.messages) |message| {
        if (!isResponse(message)) continue;
        const content = normalized(a, message.content) catch continue;
        if (content.len == 0) continue;
        const entry = seen.getOrPut(content) catch continue;
        if (!entry.found_existing) responses += 1;
    }
    if (responses > 1) return null;
    return found;
}

pub fn isNoise(a: std.mem.Allocator, session: model.Session) bool {
    return match(a, session) != null;
}
