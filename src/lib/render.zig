// Unless explicitly acquired and licensed from Licensor under another
// license, the contents of this file are subject to the Reciprocal Public
// License ("RPL") Version 1.5, or subsequent versions as allowed by the RPL,
// and You may not copy or use this file in either source code or executable
// form, except in compliance with the terms and conditions of the RPL.
//
// All software distributed under the RPL is provided strictly on an "AS IS" basis, WITHOUT WARRANTY OF ANY KIND. See LICENSE.md (RPL-1.5).

const std = @import("std");
const model = @import("model.zig");
const cache_mod = @import("cache.zig");

const Session = model.Session;

pub const AgentResolver = struct {
    ctx: *anyopaque,
    resolve_fn: *const fn (ctx: *anyopaque, harness: []const u8, provider: []const u8, model: []const u8) anyerror!?[]const u8,
    note_unresolved_fn: *const fn (ctx: *anyopaque) void,

    pub fn resolve(self: AgentResolver, harness: []const u8, provider: []const u8, model_name: []const u8) !?[]const u8 {
        return self.resolve_fn(self.ctx, harness, provider, model_name);
    }

    pub fn noteUnresolved(self: AgentResolver) void {
        self.note_unresolved_fn(self.ctx);
    }
};

pub const BodyFilter = struct {
    ctx: *anyopaque,
    filter_fn: *const fn (ctx: *anyopaque, text: []const u8) anyerror![]const u8,

    pub fn apply(self: BodyFilter, text: []const u8) ![]const u8 {
        return self.filter_fn(self.ctx, text);
    }
};

pub const TitleFilter = struct {
    ctx: *anyopaque,
    filter_fn: *const fn (ctx: *anyopaque, harness: []const u8, session: []const u8, message: []const u8, text: []const u8) anyerror!?[]const u8,

    pub fn apply(self: TitleFilter, harness: []const u8, session: []const u8, message: []const u8, text: []const u8) !?[]const u8 {
        return self.filter_fn(self.ctx, harness, session, message, text);
    }
};

pub const AttachmentLink = struct {
    /// Index into Session.messages; -1 renders in the final attachments section.
    message_index: i64,
    path: []const u8,
    title: []const u8,
    extension: []const u8,
};

pub const Options = struct {
    prompts_only: bool = false,
    /// Include summary entries. View and inspect set this to false.
    include_summaries: bool = true,
    /// Include intermediate progress turns and error messages as entries.
    include_updates: bool = false,
    /// Include harness-injected context envelopes as `# context` entries.
    include_contexts: bool = false,
    /// Include user prompt entries.
    include_prompts: bool = true,
    /// Include assistant response entries.
    include_responses: bool = true,
    /// Add the normalized ISO UTC `time` field to each metadata block.
    include_time: bool = false,
    /// Fail instead of writing `unknown` when an identity cannot be resolved.
    strict: bool = false,
    agent: ?AgentResolver = null,
    /// Applied to message bodies only, so headings and ids stay intact.
    body: ?BodyFilter = null,
    /// Short heading text generated from the (already filtered) body.
    title: ?TitleFilter = null,
    /// Messages excluded before rendering, from a plan's local cache.
    pruned: ?*const cache_mod.Cache = null,
    /// Copied attachments to link from the Markdown transcript.
    attachments: []const AttachmentLink = &.{},
};

fn isPruned(options: Options, session: Session, message: model.Message) bool {
    const cache = options.pruned orelse return false;
    if (message.id.len == 0) return false;
    return cache.containsPrune(session.harness, session.id, message.id);
}

fn pairOf(provider: []const u8, model_name: []const u8) model.ModelPair {
    return .{ .provider = provider, .model = model_name };
}

fn resolveAgent(session: Session, pair: model.ModelPair, options: Options) !?[]const u8 {
    const resolver = options.agent orelse {
        if (options.strict) return error.IdentityUnresolved;
        return null;
    };
    if (pair.provider.len == 0 or pair.model.len == 0) {
        resolver.noteUnresolved();
        if (options.strict) return error.IdentityUnresolved;
        return null;
    }
    const id = try resolver.resolve(session.harness, pair.provider, pair.model);
    if (id == null and options.strict) return error.IdentityUnresolved;
    return id;
}

fn appendSeparator(a: std.mem.Allocator, out: *std.ArrayList(u8), first: *bool) !void {
    if (!first.*) try out.appendSlice(a, "---\n\n");
    first.* = false;
}

fn appendJsonString(a: std.mem.Allocator, out: *std.ArrayList(u8), value: []const u8) !void {
    const encoded = try std.json.Stringify.valueAlloc(a, value, .{});
    try out.appendSlice(a, encoded);
}

fn appendMetadata(a: std.mem.Allocator, out: *std.ArrayList(u8), id_key: []const u8, id_value: []const u8, session: Session, message: model.Message, include_time: bool) !void {
    try out.appendSlice(a, "``` json\n{ \"");
    try out.appendSlice(a, id_key);
    try out.appendSlice(a, "\": ");
    try appendJsonString(a, out, id_value);
    try out.appendSlice(a, ", \"session\": ");
    try appendJsonString(a, out, session.id);
    if (message.id.len > 0) {
        try out.appendSlice(a, ", \"message\": ");
        try appendJsonString(a, out, message.id);
    }
    if (include_time) {
        if (try model.isoTime(a, message.time)) |time| {
            try out.appendSlice(a, ", \"time\": ");
            try appendJsonString(a, out, time);
        }
    }
    try out.appendSlice(a, " }\n```\n\n");
}

fn appendHeading(a: std.mem.Allocator, out: *std.ArrayList(u8), kind: []const u8, title: ?[]const u8) !void {
    try out.appendSlice(a, "# ");
    try out.appendSlice(a, kind);
    if (title) |value| {
        if (value.len > 0) {
            try out.appendSlice(a, ": ");
            try out.appendSlice(a, value);
        }
    }
    try out.appendSlice(a, "\n\n");
}

fn appendBody(a: std.mem.Allocator, out: *std.ArrayList(u8), content: []const u8) !void {
    try out.appendSlice(a, content);
    if (content.len == 0 or content[content.len - 1] != '\n') try out.append(a, '\n');
    try out.append(a, '\n');
}

fn filteredBody(options: Options, content: []const u8) ![]const u8 {
    return if (options.body) |filter| try filter.apply(content) else content;
}

fn isImage(extension: []const u8) bool {
    const images = [_][]const u8{ "avif", "bmp", "gif", "heic", "heif", "jpeg", "jpg", "png", "svg", "webp" };
    for (images) |image| if (std.ascii.eqlIgnoreCase(extension, image)) return true;
    return false;
}

fn appendAttachmentLink(a: std.mem.Allocator, out: *std.ArrayList(u8), link: AttachmentLink) !void {
    try out.appendSlice(a, if (isImage(link.extension)) "![" else "[");
    const title = if (link.title.len > 0) link.title else "attachment";
    for (title) |c| {
        if (c == '[' or c == ']') try out.append(a, '\\');
        try out.append(a, c);
    }
    try out.appendSlice(a, "](<");
    try out.appendSlice(a, link.path);
    try out.appendSlice(a, ">)\n");
}

fn appendMessageAttachments(a: std.mem.Allocator, out: *std.ArrayList(u8), links: []const AttachmentLink, message_index: i64) !void {
    var wrote = false;
    for (links) |link| {
        if (link.message_index != message_index) continue;
        try appendAttachmentLink(a, out, link);
        wrote = true;
    }
    if (wrote) try out.append(a, '\n');
}

fn appendGlobalAttachments(a: std.mem.Allocator, out: *std.ArrayList(u8), links: []const AttachmentLink) !void {
    var heading = false;
    for (links) |link| {
        if (link.message_index >= 0) continue;
        if (!heading) {
            try out.appendSlice(a, "# attachments\n\n");
            heading = true;
        }
        try appendAttachmentLink(a, out, link);
    }
}

/// Render one message entry without a leading or trailing separator.
/// Returns null when the message is filtered out.
pub fn entryText(a: std.mem.Allocator, session: Session, message: model.Message, message_index: usize, options: Options) !?[]u8 {
    if (isPruned(options, session, message)) return null;
    if (message.update and !options.include_updates) return null;
    if (message.context and !options.include_contexts) return null;
    if (!message.update and std.mem.eql(u8, message.role, "user") and !options.include_prompts) return null;
    if (!message.update and std.mem.eql(u8, message.role, "assistant") and !options.include_responses) return null;
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(a);
    if (message.kind == .summary) {
        if (options.prompts_only or !options.include_summaries) return null;
        const pair = if (message.provider.len > 0 or message.model.len > 0)
            pairOf(message.provider, message.model)
        else
            pairOf(session.provider, session.model);
        const agent = try resolveAgent(session, pair, options);
        const body = try filteredBody(options, message.content);
        const title = if (options.title) |filter| try filter.apply(session.harness, session.id, message.id, body) else null;
        try appendHeading(a, &out, "summary", title);
        try appendMetadata(a, &out, "agent", agent orelse "unknown", session, message, options.include_time);
        try appendBody(a, &out, body);
        try appendMessageAttachments(a, &out, options.attachments, @intCast(message_index));
    } else if (message.context) {
        const body = try filteredBody(options, message.content);
        const title = if (options.title) |filter| try filter.apply(session.harness, session.id, message.id, body) else null;
        try appendHeading(a, &out, "context", title);
        try appendMetadata(a, &out, "harness", session.harness, session, message, options.include_time);
        try appendBody(a, &out, body);
        try appendMessageAttachments(a, &out, options.attachments, @intCast(message_index));
    } else if (std.mem.eql(u8, message.role, "user")) {
        const body = try filteredBody(options, message.content);
        const title = if (options.title) |filter| try filter.apply(session.harness, session.id, message.id, body) else null;
        try appendHeading(a, &out, "prompt", title);
        try appendMetadata(a, &out, "harness", session.harness, session, message, options.include_time);
        try appendBody(a, &out, body);
        try appendMessageAttachments(a, &out, options.attachments, @intCast(message_index));
    } else if (std.mem.eql(u8, message.role, "assistant")) {
        if (options.prompts_only) return null;
        const pair = if (message.provider.len > 0 or message.model.len > 0)
            pairOf(message.provider, message.model)
        else
            pairOf(session.provider, session.model);
        const agent = try resolveAgent(session, pair, options);
        const body = try filteredBody(options, message.content);
        const title = if (options.title) |filter| try filter.apply(session.harness, session.id, message.id, body) else null;
        try appendHeading(a, &out, if (message.update) "update" else "response", title);
        try appendMetadata(a, &out, "agent", agent orelse "unknown", session, message, options.include_time);
        try appendBody(a, &out, body);
        try appendMessageAttachments(a, &out, options.attachments, @intCast(message_index));
    } else {
        return null;
    }
    return try out.toOwnedSlice(a);
}

/// The one transcript template: the `# prompt`, `# response` or `# summary`
/// heading, then a JSON metadata block with the harness/agent, session and
/// optional message ids. Entries after the first are separated by `---`.
pub fn transcript(a: std.mem.Allocator, session: Session, options: Options) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(a);
    var first = true;

    if (session.link_to.len > 0) {
        try out.appendSlice(a, "> Original: ");
        try out.appendSlice(a, session.link_to);
        try out.appendSlice(a, "\n\n");
    }
    for (session.messages, 0..) |message, message_index| {
        const rendered = try entryText(a, session, message, message_index, options) orelse continue;
        try appendSeparator(a, &out, &first);
        try out.appendSlice(a, rendered);
    }
    try appendGlobalAttachments(a, &out, options.attachments);
    return out.toOwnedSlice(a);
}

pub fn sessionStem(a: std.mem.Allocator, session: Session) ![]const u8 {
    const title = try model.humanTitle(a, session.title);
    const short = try model.shortId(a, session.id);
    return std.fmt.allocPrint(a, "{s} - {s} - {s}", .{ session.stamp, short, title });
}

fn hashField(h: *std.hash.Wyhash, value: []const u8) void {
    h.update(value);
    const separator = [_]u8{0};
    h.update(&separator);
}

fn hashInt(h: *std.hash.Wyhash, value: i64) void {
    var buffer: [32]u8 = undefined;
    const text = std.fmt.bufPrint(&buffer, "{d}", .{value}) catch return;
    hashField(h, text);
}

/// Stable hash of everything that changes a session's exported transcript.
/// It deliberately excludes the output path and attachment output_path.
pub fn sessionHash(a: std.mem.Allocator, session: Session) ![]const u8 {
    var h = std.hash.Wyhash.init(0);
    // Format marker: companion-style headings and metadata invalidate older transcripts.
    h.update("ai-export/4");
    hashField(&h, session.id);
    hashField(&h, session.harness);
    hashField(&h, session.title);
    hashField(&h, session.stamp);
    hashField(&h, session.provider);
    hashField(&h, session.model);
    hashField(&h, session.cwd);
    hashField(&h, session.team);
    hashField(&h, session.source_path);
    hashField(&h, if (session.quarantined) "1" else "0");
    hashField(&h, session.link_to);
    for (session.messages) |message| {
        hashField(&h, message.id);
        hashField(&h, @tagName(message.kind));
        hashField(&h, message.role);
        hashField(&h, message.time);
        hashField(&h, message.provider);
        hashField(&h, message.model);
        hashField(&h, message.content);
        hashField(&h, if (message.update) "1" else "0");
        hashField(&h, if (message.context) "1" else "0");
    }
    for (session.attachments) |attachment| {
        hashField(&h, attachment.title);
        hashField(&h, attachment.source_path);
        hashField(&h, attachment.extension);
        hashField(&h, attachment.message_id);
        hashInt(&h, attachment.message_index);
        h.update(attachment.data);
        const separator = [_]u8{0};
        h.update(&separator);
    }
    return std.fmt.allocPrint(a, "{x:0>16}", .{h.final()});
}

pub const OverwriteMode = enum { yes, changed, no, purge };

const CopiedAttachment = struct {
    index: usize,
    path: []const u8,
};

pub const Writer = struct {
    allocator: std.mem.Allocator,
    io: std.Io,
    output: []const u8,
    agent: ?AgentResolver = null,
    title: ?TitleFilter = null,
    include_updates: bool = false,
    include_contexts: bool = false,
    include_prompts: bool = true,
    include_responses: bool = true,
    written: usize = 0,
    skipped: usize = 0,
    mode: OverwriteMode = .changed,
    attachment_count: usize = 0,

    pub fn init(a: std.mem.Allocator, io: std.Io, output: []const u8, mode: OverwriteMode, only: []const u8, harnesses: []const []const u8, agent: ?AgentResolver, include_updates: bool) !Writer {
        try std.Io.Dir.cwd().createDirPath(io, output);
        const purging = mode == .purge;
        const effective: OverwriteMode = if (purging) .yes else mode;
        var self = Writer{ .allocator = a, .io = io, .output = output, .agent = agent, .include_updates = include_updates, .mode = effective };
        try self.clean(purging, only, harnesses);
        return self;
    }

    /// Generated reports and stale state logs are rewritten on every run; the
    /// canonical state files are managed by the progress tracker and main.
    fn isGeneratedRootFile(name: []const u8) bool {
        if (std.mem.eql(u8, name, "state.json") or
            std.mem.eql(u8, name, "state.stdout.log") or
            std.mem.eql(u8, name, "state.stderr.log")) return false;
        if (std.mem.startsWith(u8, name, "duplicates") and std.mem.endsWith(u8, name, ".json")) return true;
        if (std.mem.startsWith(u8, name, "conflicts") and std.mem.endsWith(u8, name, ".json")) return true;
        if (std.mem.startsWith(u8, name, "state.") and std.mem.endsWith(u8, name, ".log")) return true;
        return false;
    }

    fn inScope(name: []const u8, only: []const u8, harnesses: []const []const u8) bool {
        if (only.len > 0 and std.mem.eql(u8, name, only)) return true;
        for (harnesses) |harness| if (std.mem.eql(u8, name, harness)) return true;
        return false;
    }

    fn cleanDuplicates(self: *Writer, path: []const u8, only: []const u8, harnesses: []const []const u8) void {
        var dir = std.Io.Dir.cwd().openDir(self.io, path, .{ .iterate = true }) catch return;
        defer dir.close(self.io);
        var it = dir.iterate();
        while (it.next(self.io) catch null) |entry| {
            if (!inScope(entry.name, only, harnesses)) continue;
            const child = std.fmt.allocPrint(self.allocator, "{s}/{s}", .{ path, entry.name }) catch continue;
            switch (entry.kind) {
                .file => std.Io.Dir.cwd().deleteFile(self.io, child) catch {},
                .directory => std.Io.Dir.cwd().deleteTree(self.io, child) catch {},
                else => {},
            }
        }
    }

    /// Only `--overwrite=purge` wipes generated directories; `--overwrite=yes`
    /// replaces session files in place and leaves unrelated files alone. Purge
    /// covers every generated directory and root file, but only the selected
    /// harness when `--harness` narrows the run.
    fn clean(self: *Writer, purge: bool, only: []const u8, harnesses: []const []const u8) !void {
        var dir = std.Io.Dir.cwd().openDir(self.io, self.output, .{ .iterate = true }) catch return;
        defer dir.close(self.io);
        var it = dir.iterate();
        while (it.next(self.io) catch null) |entry| {
            // The archives catalogue and the remote response cache are source
            // data, not generated harness exports — keep them.
            if (std.mem.eql(u8, entry.name, "archives") or std.mem.eql(u8, entry.name, "cache") or
                std.mem.eql(u8, entry.name, "state.json")) continue;
            const path = try std.fmt.allocPrint(self.allocator, "{s}/{s}", .{ self.output, entry.name });
            switch (entry.kind) {
                .file => {
                    const canonical_state = std.mem.eql(u8, entry.name, "state.stdout.log") or std.mem.eql(u8, entry.name, "state.stderr.log");
                    if (isGeneratedRootFile(entry.name) or (purge and only.len == 0 and !canonical_state)) {
                        std.Io.Dir.cwd().deleteFile(self.io, path) catch {};
                    }
                },
                .directory => {
                    if (std.mem.eql(u8, entry.name, "duplicates")) {
                        if (purge and only.len == 0) {
                            std.Io.Dir.cwd().deleteTree(self.io, path) catch {};
                        } else if (purge) {
                            self.cleanDuplicates(path, only, harnesses);
                        }
                    } else if (purge and (only.len == 0 or inScope(entry.name, only, harnesses))) {
                        std.Io.Dir.cwd().deleteTree(self.io, path) catch {};
                    }
                },
                else => {},
            }
        }
    }

    fn harnessDir(self: *Writer, harness: []const u8, quarantined: bool) ![]const u8 {
        const root = if (quarantined)
            try std.fs.path.join(self.allocator, &.{ self.output, "duplicates", harness })
        else
            try std.fs.path.join(self.allocator, &.{ self.output, harness });
        try std.Io.Dir.cwd().createDirPath(self.io, root);
        return root;
    }

    fn base(self: *Writer, session: Session) ![]const u8 {
        return sessionStem(self.allocator, session);
    }

    fn markdown(self: *Writer, session: Session, links: []const AttachmentLink) ![]u8 {
        return transcript(self.allocator, session, .{ .agent = self.agent, .title = self.title, .include_updates = self.include_updates, .include_contexts = self.include_contexts, .include_prompts = self.include_prompts, .include_responses = self.include_responses, .include_time = true, .attachments = links });
    }

    fn put(a: std.mem.Allocator, obj: *std.json.ObjectMap, key: []const u8, value: []const u8) !void {
        try obj.put(a, key, .{ .string = value });
    }

    fn jsonDocument(self: *Writer, session: Session, attachments: []const CopiedAttachment, content_hash: []const u8) ![]u8 {
        const a = self.allocator;
        var root = std.json.ObjectMap.empty;
        try put(a, &root, "content_hash", content_hash);
        try put(a, &root, "schema", "ai-export/3");

        var info = std.json.ObjectMap.empty;
        try put(a, &info, "id", session.id);
        try put(a, &info, "title", session.title);
        try put(a, &info, "harness", session.harness);
        try put(a, &info, "provider", session.provider);
        try put(a, &info, "model", session.model);
        try put(a, &info, "cwd", session.cwd);
        try put(a, &info, "source_path", session.source_path);
        try put(a, &info, "stamp", session.stamp);
        try root.put(a, "session", .{ .object = info });

        var counts = std.json.ObjectMap.empty;
        try counts.put(a, "messages", .{ .integer = @intCast(session.messages.len) });
        try counts.put(a, "attachments", .{ .integer = @intCast(attachments.len) });
        try root.put(a, "counts", .{ .object = counts });

        var att_array = std.json.Array.init(a);
        for (session.attachments, 0..) |att, i| {
            var item = std.json.ObjectMap.empty;
            try put(a, &item, "title", att.title);
            try put(a, &item, "source_path", att.source_path);
            try put(a, &item, "extension", att.extension);
            for (attachments) |copied| {
                if (copied.index == i) {
                    try put(a, &item, "output_path", try std.fmt.allocPrint(a, "attachments/{s}", .{std.fs.path.basename(copied.path)}));
                    break;
                }
            }
            try att_array.append(.{ .object = item });
        }
        try root.put(a, "attachments", .{ .array = att_array });

        var msg_array = std.json.Array.init(a);
        for (session.messages) |message| {
            var item = std.json.ObjectMap.empty;
            if (message.id.len > 0) try put(a, &item, "id", message.id);
            try put(a, &item, "kind", if (message.kind == .summary) "summary" else "text");
            try put(a, &item, "role", message.role);
            try put(a, &item, "time", message.time);
            try put(a, &item, "provider", message.provider);
            try put(a, &item, "model", message.model);
            try put(a, &item, "content", message.content);
            if (message.update) try item.put(a, "update", .{ .bool = true });
            if (message.context) try item.put(a, "context", .{ .bool = true });
            try msg_array.append(.{ .object = item });
        }
        try root.put(a, "messages", .{ .array = msg_array });

        const doc: std.json.Value = .{ .object = root };
        return std.json.Stringify.valueAlloc(a, doc, .{ .whitespace = .indent_2 });
    }

    fn copyAttachments(self: *Writer, session: Session, root: []const u8) ![]CopiedAttachment {
        const a = self.allocator;
        const short = try model.shortId(a, session.id);
        var outputs: std.ArrayList(CopiedAttachment) = .empty;
        var seen_sources = std.StringHashMap(void).init(a);
        var seen_names = std.StringHashMap(void).init(a);
        var attachments_dir: ?[]const u8 = null;
        for (session.attachments, 0..) |att, index| {
            const source = att.source_path;
            if (source.len == 0) continue;
            var resolved = source;
            if (!std.fs.path.isAbsolute(source) and session.cwd.len > 0) {
                resolved = std.fs.path.join(a, &.{ session.cwd, source }) catch source;
            }
            const remote = std.mem.startsWith(u8, resolved, "http://") or std.mem.startsWith(u8, resolved, "https://");
            if (remote and att.data.len == 0) continue;
            if (!remote) {
                if (std.Io.Dir.cwd().statFile(self.io, resolved, .{})) |_| {} else |_| continue;
            }
            if (seen_sources.contains(resolved)) continue;
            try seen_sources.put(resolved, {});
            const att_title = try model.humanTitle(a, std.fs.path.stem(att.title));
            var name = try std.fmt.allocPrint(a, "{s} - {s} - {s}.{s}", .{ session.stamp, short, att_title, att.extension });
            if (seen_names.contains(name)) {
                const digest = @as(u64, @truncate(std.hash.Wyhash.hash(0, resolved)));
                name = try std.fmt.allocPrint(a, "{s} - {s} - {s} - {x:0>8}.{s}", .{ session.stamp, short, att_title, digest, att.extension });
            }
            try seen_names.put(name, {});
            if (attachments_dir == null) {
                const dir = try std.fs.path.join(a, &.{ root, "attachments" });
                try std.Io.Dir.cwd().createDirPath(self.io, dir);
                attachments_dir = dir;
            }
            const dest = try std.fs.path.join(a, &.{ attachments_dir.?, name });
            if (remote) {
                std.Io.Dir.cwd().writeFile(self.io, .{ .sub_path = dest, .data = att.data }) catch continue;
            } else {
                std.Io.Dir.cwd().copyFile(resolved, std.Io.Dir.cwd(), dest, self.io, .{}) catch continue;
            }
            try outputs.append(a, .{ .index = index, .path = dest });
            self.attachment_count += 1;
        }
        return outputs.toOwnedSlice(a);
    }

    fn exists(self: *Writer, path: []const u8) bool {
        _ = std.Io.Dir.cwd().statFile(self.io, path, .{}) catch return false;
        return true;
    }

    /// Find an existing transcript for the same harness short id even when its
    /// title changed, so incremental runs repair rather than duplicate it.
    fn findStem(self: *Writer, root: []const u8, short: []const u8) !?[]const u8 {
        var dir = std.Io.Dir.cwd().openDir(self.io, root, .{ .iterate = true }) catch return null;
        defer dir.close(self.io);
        const needle = try std.fmt.allocPrint(self.allocator, " - {s} - ", .{short});
        var it = dir.iterate();
        while (it.next(self.io) catch null) |entry| {
            if (entry.kind != .file or !std.mem.endsWith(u8, entry.name, ".md")) continue;
            if (std.mem.indexOf(u8, entry.name, needle) == null) continue;
            return try self.allocator.dupe(u8, entry.name[0 .. entry.name.len - 3]);
        }
        return null;
    }

    /// Delete older files for the same session id whose titles or stamps changed.
    /// The session id, not the human-readable filename, is the identity of an export.
    fn removeStaleStems(self: *Writer, root: []const u8, short: []const u8, keep: []const u8) !void {
        const needle = try std.fmt.allocPrint(self.allocator, " - {s} - ", .{short});
        var dir = std.Io.Dir.cwd().openDir(self.io, root, .{ .iterate = true }) catch return;
        defer dir.close(self.io);
        var it = dir.iterate();
        while (it.next(self.io) catch null) |entry| {
            if (entry.kind != .file or !std.mem.endsWith(u8, entry.name, ".md")) continue;
            if (std.mem.indexOf(u8, entry.name, needle) == null) continue;
            const stem = entry.name[0 .. entry.name.len - 3];
            if (std.mem.eql(u8, stem, keep)) continue;
            const md = try std.fmt.allocPrint(self.allocator, "{s}/{s}", .{ root, entry.name });
            std.Io.Dir.cwd().deleteFile(self.io, md) catch {};
            const js = try std.fmt.allocPrint(self.allocator, "{s}/json/{s}.json", .{ root, stem });
            std.Io.Dir.cwd().deleteFile(self.io, js) catch {};
        }
    }

    /// Read the hash stored at the front of an existing JSON transcript.
    /// Older schema-2 files have none and are regenerated once.
    fn existingHash(self: *Writer, path: []const u8) ?[]const u8 {
        var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        defer arena.deinit();
        const bytes = std.Io.Dir.cwd().readFileAlloc(self.io, path, arena.allocator(), @fromBackingInt(@intCast(@as(u64, 256 << 20)))) catch return null;
        const marker = "\"content_hash\": \"";
        const start = std.mem.indexOf(u8, bytes, marker) orelse return null;
        const value_start = start + marker.len;
        const end = std.mem.indexOfScalar(u8, bytes[value_start..], '"') orelse return null;
        return self.allocator.dupe(u8, bytes[value_start .. value_start + end]) catch null;
    }

    pub fn writeSession(self: *Writer, session: Session) !void {
        const a = self.allocator;
        const root = try self.harnessDir(session.harness, session.quarantined);
        const json_dir = try std.fs.path.join(a, &.{ root, "json" });
        try std.Io.Dir.cwd().createDirPath(self.io, json_dir);
        const content_hash = try sessionHash(a, session);
        const short = try model.shortId(a, session.id);
        var stem = try self.base(session);
        if (self.mode != .yes) {
            const base_md = try std.fmt.allocPrint(a, "{s}/{s}.md", .{ root, stem });
            if (!self.exists(base_md)) {
                if (try self.findStem(root, short)) |existing| stem = existing;
            }
        }
        try self.removeStaleStems(root, short, stem);
        const md_path = try std.fmt.allocPrint(a, "{s}/{s}.md", .{ root, stem });
        const json_path = try std.fmt.allocPrint(a, "{s}/{s}.json", .{ json_dir, stem });
        const md_exists = self.exists(md_path);
        const json_exists = self.exists(json_path);
        if (self.mode == .no) {
            if (md_exists or json_exists) {
                self.skipped += 1;
                return;
            }
        } else if (self.mode == .changed and md_exists and json_exists) {
            if (self.existingHash(json_path)) |previous| {
                if (std.mem.eql(u8, previous, content_hash)) {
                    self.skipped += 1;
                    return;
                }
            }
        }
        const outputs = try self.copyAttachments(session, root);
        var links: std.ArrayList(AttachmentLink) = .empty;
        for (outputs) |copied| {
            const att = session.attachments[copied.index];
            try links.append(a, .{
                .message_index = att.message_index,
                .path = try std.fmt.allocPrint(a, "attachments/{s}", .{std.fs.path.basename(copied.path)}),
                .title = att.title,
                .extension = att.extension,
            });
        }
        const md = try self.markdown(session, links.items);
        const doc = try self.jsonDocument(session, outputs, content_hash);
        try std.Io.Dir.cwd().writeFile(self.io, .{ .sub_path = md_path, .data = md });
        try std.Io.Dir.cwd().writeFile(self.io, .{ .sub_path = json_path, .data = doc });
        self.written += 1;
    }
};
