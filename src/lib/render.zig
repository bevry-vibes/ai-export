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

pub const Options = struct {
    prompts_only: bool = false,
    /// Fail instead of writing `unknown` when an identity cannot be resolved.
    strict: bool = false,
    agent: ?AgentResolver = null,
    /// Applied to message bodies only, so headings and ids stay intact.
    body: ?BodyFilter = null,
    /// Short heading text generated from the (already filtered) body.
    title: ?TitleFilter = null,
    /// Messages excluded before rendering, from a plan's local cache.
    pruned: ?*const cache_mod.Cache = null,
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

fn appendMetadata(a: std.mem.Allocator, out: *std.ArrayList(u8), id_key: []const u8, id_value: []const u8, session: Session, message: model.Message) !void {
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
    for (session.messages) |message| {
        if (isPruned(options, session, message)) continue;
        if (message.kind == .summary) {
            if (options.prompts_only) continue;
            const pair = if (message.provider.len > 0 or message.model.len > 0)
                pairOf(message.provider, message.model)
            else
                pairOf(session.provider, session.model);
            const agent = try resolveAgent(session, pair, options);
            const body = try filteredBody(options, message.content);
            const title = if (options.title) |filter| try filter.apply(session.harness, session.id, message.id, body) else null;
            try appendSeparator(a, &out, &first);
            try appendHeading(a, &out, "summary", title);
            try appendMetadata(a, &out, "agent", agent orelse "unknown", session, message);
            try appendBody(a, &out, body);
        } else if (std.mem.eql(u8, message.role, "user")) {
            const body = try filteredBody(options, message.content);
            const title = if (options.title) |filter| try filter.apply(session.harness, session.id, message.id, body) else null;
            try appendSeparator(a, &out, &first);
            try appendHeading(a, &out, "prompt", title);
            try appendMetadata(a, &out, "harness", session.harness, session, message);
            try appendBody(a, &out, body);
        } else if (std.mem.eql(u8, message.role, "assistant")) {
            if (options.prompts_only) continue;
            const pair = if (message.provider.len > 0 or message.model.len > 0)
                pairOf(message.provider, message.model)
            else
                pairOf(session.provider, session.model);
            const agent = try resolveAgent(session, pair, options);
            const body = try filteredBody(options, message.content);
            const title = if (options.title) |filter| try filter.apply(session.harness, session.id, message.id, body) else null;
            try appendSeparator(a, &out, &first);
            try appendHeading(a, &out, "response", title);
            try appendMetadata(a, &out, "agent", agent orelse "unknown", session, message);
            try appendBody(a, &out, body);
        }
    }
    return out.toOwnedSlice(a);
}

pub fn sessionStem(a: std.mem.Allocator, session: Session) ![]const u8 {
    const title = try model.humanTitle(a, session.title);
    const short = try model.shortId(a, session.id);
    return std.fmt.allocPrint(a, "{s} - {s} - {s}", .{ session.stamp, short, title });
}

pub const Writer = struct {
    allocator: std.mem.Allocator,
    io: std.Io,
    output: []const u8,
    agent: ?AgentResolver = null,
    written: usize = 0,
    attachment_count: usize = 0,

    pub fn init(a: std.mem.Allocator, io: std.Io, output: []const u8, purge: bool, agent: ?AgentResolver) !Writer {
        try std.Io.Dir.cwd().createDirPath(io, output);
        var self = Writer{ .allocator = a, .io = io, .output = output, .agent = agent };
        if (purge) try self.clean();
        return self;
    }

    /// Every run is a full regeneration: wipe previous harness exports so a format
    /// change never leaves two generations of files side by side.
    fn clean(self: *Writer) !void {
        var dir = std.Io.Dir.cwd().openDir(self.io, self.output, .{ .iterate = true }) catch return;
        defer dir.close(self.io);
        var it = dir.iterate();
        while (it.next(self.io) catch null) |entry| {
            // The archives catalogue is source data, not a generated harness
            // export — keep it. Everything else is regenerated from scratch.
            if (std.mem.eql(u8, entry.name, "archives") or std.mem.eql(u8, entry.name, "cache") or
                std.mem.eql(u8, entry.name, "state.json") or std.mem.eql(u8, entry.name, "state.stdout.log") or
                std.mem.eql(u8, entry.name, "state.stderr.log")) continue;
            const path = try std.fmt.allocPrint(self.allocator, "{s}/{s}", .{ self.output, entry.name });
            switch (entry.kind) {
                .file => std.Io.Dir.cwd().deleteFile(self.io, path) catch {},
                .directory => std.Io.Dir.cwd().deleteTree(self.io, path) catch {},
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

    fn markdown(self: *Writer, session: Session) ![]u8 {
        return transcript(self.allocator, session, .{ .agent = self.agent });
    }

    fn put(a: std.mem.Allocator, obj: *std.json.ObjectMap, key: []const u8, value: []const u8) !void {
        try obj.put(a, key, .{ .string = value });
    }

    fn jsonDocument(self: *Writer, session: Session, attachments: []const []const u8) ![]u8 {
        const a = self.allocator;
        var root = std.json.ObjectMap.empty;
        try put(a, &root, "schema", "ai-export/2");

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
            if (i < attachments.len) try put(a, &item, "output_path", attachments[i]);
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
            try msg_array.append(.{ .object = item });
        }
        try root.put(a, "messages", .{ .array = msg_array });

        const doc: std.json.Value = .{ .object = root };
        return std.json.Stringify.valueAlloc(a, doc, .{ .whitespace = .indent_2 });
    }

    fn copyAttachments(self: *Writer, session: Session, root: []const u8) ![][]const u8 {
        const a = self.allocator;
        const short = try model.shortId(a, session.id);
        var outputs: std.ArrayList([]const u8) = .empty;
        var attachments_dir: ?[]const u8 = null;
        for (session.attachments) |att| {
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
            const att_title = try model.humanTitle(a, std.fs.path.stem(att.title));
            const name = try std.fmt.allocPrint(a, "{s} - {s} - {s}.{s}", .{ session.stamp, short, att_title, att.extension });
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
            try outputs.append(a, dest);
            self.attachment_count += 1;
        }
        return outputs.toOwnedSlice(a);
    }

    pub fn writeSession(self: *Writer, session: Session) !void {
        const a = self.allocator;
        const root = try self.harnessDir(session.harness, session.quarantined);
        const json_dir = try std.fs.path.join(a, &.{ root, "json" });
        try std.Io.Dir.cwd().createDirPath(self.io, json_dir);
        const stem = try self.base(session);
        const outputs = try self.copyAttachments(session, root);
        const md = try self.markdown(session);
        const doc = try self.jsonDocument(session, outputs);
        const md_path = try std.fmt.allocPrint(a, "{s}/{s}.md", .{ root, stem });
        const json_path = try std.fmt.allocPrint(a, "{s}/{s}.json", .{ json_dir, stem });
        try std.Io.Dir.cwd().writeFile(self.io, .{ .sub_path = md_path, .data = md });
        try std.Io.Dir.cwd().writeFile(self.io, .{ .sub_path = json_path, .data = doc });
        self.written += 1;
    }
};
