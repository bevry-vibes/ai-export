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

/// A long-lived `desertant mcp --quiet` session. It keeps the specialist models
/// loaded across calls within one command instead of spawning a CLI process and
/// reloading the model for every title or redaction. Any failure disables the
/// session and lets the caller fall back to one-shot CLI calls.
pub const Client = struct {
    a: std.mem.Allocator,
    io: std.Io,
    env: *const std.process.Environ.Map,
    child: ?std.process.Child = null,
    pending: std.ArrayList(u8) = .empty,
    next_id: u64 = 1,
    started: bool = false,
    disabled: bool = false,
    last_error: []const u8 = "",

    pub fn init(a: std.mem.Allocator, io: std.Io, env: *const std.process.Environ.Map) Client {
        return .{ .a = a, .io = io, .env = env };
    }

    pub fn deinit(self: *Client) void {
        self.stop();
        self.pending.deinit(std.heap.page_allocator);
    }

    fn stop(self: *Client) void {
        if (self.child) |*child| {
            child.kill(self.io);
            self.child = null;
        }
        self.started = false;
    }

    fn setError(self: *Client, text: []const u8) void {
        self.last_error = self.a.dupe(u8, text) catch text;
    }

    fn disableWith(self: *Client, err: anyerror) void {
        if (self.last_error.len == 0) {
            self.last_error = std.fmt.allocPrint(self.a, "desertant mcp failed: {s}\n", .{@errorName(err)}) catch "desertant mcp failed\n";
        }
        self.disabled = true;
        self.stop();
    }

    /// Call a Desert Ant MCP tool with a single `text` argument. Returns null
    /// when MCP is unavailable or failed so the caller can use the one-shot CLI.
    pub fn call(self: *Client, tool_name: []const u8, text: []const u8) !?std.json.Value {
        if (self.disabled) return null;
        if (!self.started) {
            self.last_error = "";
            self.start() catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                else => {
                    self.disableWith(err);
                    return null;
                },
            };
        }
        return self.callTool(tool_name, text) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => {
                self.disableWith(err);
                return null;
            },
        };
    }

    fn start(self: *Client) !void {
        const exe = (try tool.find(self.a, self.io, self.env, "DESERTANT", "desertant")) orelse
            (try tool.find(self.a, self.io, self.env, "DESERTANT", "da")) orelse
            return error.ToolUnavailable;
        const argv = [_][]const u8{ exe, "mcp", "--quiet" };
        self.child = try std.process.spawn(self.io, .{
            .argv = &argv,
            .stdin = .pipe,
            .stdout = .pipe,
            .stderr = .ignore,
        });
        errdefer self.stop();
        self.pending.clearRetainingCapacity();
        self.next_id = 1;

        const init_id = self.next_id;
        self.next_id += 1;
        var init_buf: [512]u8 = undefined;
        const init_line = try std.fmt.bufPrint(
            &init_buf,
            "{s}{d}{s}",
            .{
                "{\"jsonrpc\":\"2.0\",\"id\":",
                init_id,
                ",\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"2024-11-05\",\"capabilities\":{},\"clientInfo\":{\"name\":\"ai-export\",\"version\":\"1\"}}}",
            },
        );
        try self.writeLine(init_line);
        const init_result = try self.readResponse(init_id);
        if (init_result != .object) {
            self.setError("desertant mcp returned an invalid initialize response\n");
            return error.McpProtocol;
        }
        try self.writeLine("{\"jsonrpc\":\"2.0\",\"method\":\"notifications/initialized\",\"params\":{}}");
        self.started = true;
    }

    fn writeLine(self: *Client, line: []const u8) !void {
        const child = if (self.child) |*value| value else return error.McpClosed;
        const stdin = child.stdin orelse return error.McpClosed;
        try stdin.writeStreamingAll(self.io, line);
        try stdin.writeStreamingAll(self.io, "\n");
    }

    fn fillUntilNewline(self: *Client) ![]u8 {
        while (std.mem.indexOfScalar(u8, self.pending.items, '\n') == null) {
            const child = if (self.child) |*value| value else return error.McpClosed;
            const stdout = child.stdout orelse return error.McpClosed;
            var chunk: [16384]u8 = undefined;
            var slices = [_][]u8{&chunk};
            const n = stdout.readStreaming(self.io, &slices) catch |err| switch (err) {
                error.EndOfStream => return error.McpClosed,
                else => return err,
            };
            if (n == 0) return error.McpClosed;
            try self.pending.appendSlice(std.heap.page_allocator, chunk[0..n]);
            if (self.pending.items.len > (64 << 20)) return error.McpResponseTooLong;
        }
        const end = std.mem.indexOfScalar(u8, self.pending.items, '\n').?;
        return self.pending.items[0..end];
    }

    fn consumeLine(self: *Client, line_len: usize) void {
        const count = @min(self.pending.items.len, line_len + 1);
        const remainder = self.pending.items.len - count;
        std.mem.copyForwards(u8, self.pending.items[0..remainder], self.pending.items[count..]);
        self.pending.items.len = remainder;
    }

    fn readResponse(self: *Client, want_id: u64) !std.json.Value {
        while (true) {
            const raw_line = try self.fillUntilNewline();
            const raw_len = raw_line.len;
            const line = std.mem.trim(u8, raw_line, " \t\r");
            const parsed = std.json.parseFromSliceLeaky(std.json.Value, self.a, line, .{ .allocate = .alloc_always }) catch {
                self.setError("desertant mcp returned invalid JSON\n");
                self.consumeLine(raw_len);
                return error.McpProtocol;
            };
            self.consumeLine(raw_len);
            if (parsed != .object) {
                self.setError("desertant mcp returned an unexpected JSON value\n");
                return error.McpProtocol;
            }
            const obj = parsed.object;
            const id_value = obj.get("id") orelse continue;
            if (id_value != .integer) continue;
            const id_u = std.math.cast(u64, id_value.integer) orelse continue;
            if (id_u != want_id) continue;
            if (obj.get("error")) |err_value| {
                const message = if (err_value == .object) model.jstr(err_value.object, "message") else null;
                const text = std.fmt.allocPrint(self.a, "desertant mcp error: {s}\n", .{message orelse "unknown error"}) catch "desertant mcp error\n";
                self.setError(text);
                return error.McpToolError;
            }
            return obj.get("result") orelse {
                self.setError("desertant mcp returned no result\n");
                return error.McpProtocol;
            };
        }
    }

    fn callTool(self: *Client, tool_name: []const u8, text: []const u8) !std.json.Value {
        const scratch = std.heap.page_allocator;
        const id = self.next_id;
        self.next_id += 1;
        var req: std.ArrayList(u8) = .empty;
        defer req.deinit(scratch);
        try req.appendSlice(scratch, "{\"jsonrpc\":\"2.0\",\"id\":");
        var id_buf: [32]u8 = undefined;
        try req.appendSlice(scratch, try std.fmt.bufPrint(&id_buf, "{d}", .{id}));
        try req.appendSlice(scratch, ",\"method\":\"tools/call\",\"params\":{\"name\":\"");
        try req.appendSlice(scratch, tool_name);
        try req.appendSlice(scratch, "\",\"arguments\":{\"text\":");
        const encoded = try std.json.Stringify.valueAlloc(scratch, text, .{});
        defer scratch.free(encoded);
        try req.appendSlice(scratch, encoded);
        try req.appendSlice(scratch, "}}}");
        try self.writeLine(req.items);
        const result = try self.readResponse(id);
        if (result != .object) {
            self.setError("desertant mcp returned an unexpected result\n");
            return error.McpProtocol;
        }
        const result_obj = result.object;
        if (result_obj.get("isError")) |is_error| {
            if (is_error == .bool and is_error.bool) {
                const message = firstContentText(result_obj) orelse "tool failed";
                const err_text = std.fmt.allocPrint(self.a, "desertant mcp {s} failed: {s}\n", .{ tool_name, message }) catch "desertant mcp tool failed\n";
                self.setError(err_text);
                return error.McpToolError;
            }
        }
        const content = result_obj.get("content") orelse {
            self.setError("desertant mcp returned no content\n");
            return error.McpProtocol;
        };
        if (content != .array) {
            self.setError("desertant mcp returned unexpected content\n");
            return error.McpProtocol;
        }
        var payload: ?[]const u8 = null;
        for (content.array.items) |item| {
            if (item != .object) continue;
            const kind = model.jstr(item.object, "type") orelse "text";
            if (!std.mem.eql(u8, kind, "text")) continue;
            if (model.jstr(item.object, "text")) |value| {
                payload = value;
                break;
            }
        }
        const text_value = payload orelse {
            self.setError("desertant mcp returned no text\n");
            return error.McpProtocol;
        };
        return std.json.parseFromSliceLeaky(std.json.Value, self.a, text_value, .{ .allocate = .alloc_always }) catch {
            self.setError("desertant mcp tool returned invalid JSON\n");
            return error.McpProtocol;
        };
    }

    fn firstContentText(result_obj: std.json.ObjectMap) ?[]const u8 {
        const content = result_obj.get("content") orelse return null;
        if (content != .array) return null;
        for (content.array.items) |item| {
            if (item != .object) continue;
            if (model.jstr(item.object, "type")) |kind| {
                if (!std.mem.eql(u8, kind, "text")) continue;
            }
            if (model.jstr(item.object, "text")) |text| return text;
        }
        return null;
    }
};
