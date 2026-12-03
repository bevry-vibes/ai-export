// Unless explicitly acquired and licensed from Licensor under another
// license, the contents of this file are subject to the Reciprocal Public
// License ("RPL") Version 1.5, or subsequent versions as allowed by the RPL,
// and You may not copy or use this file in either source code or executable
// form, except in compliance with the terms and conditions of the RPL.
//
// All software distributed under the RPL is provided strictly on an "AS IS" basis, WITHOUT WARRANTY OF ANY KIND. See LICENSE.md (RPL-1.5).

const std = @import("std");
const exec = @import("exec.zig");
const model = @import("model.zig");
const platform = @import("platform.zig");
const render = @import("render.zig");
const tool = @import("tool.zig");

/// Resolve harness/provider/model triples to agent-detect's alphanumeric
/// `agent_id` (`<harness>-<provider>-<model>`). The recipe form of
/// `agent-detect identify` is the only source: ids are never reimplemented or
/// guessed here.
pub const Resolver = struct {
    a: std.mem.Allocator,
    io: std.Io,
    home: []const u8,
    env: *const std.process.Environ.Map,
    exe: ?[]const u8 = null,
    cache: std.StringHashMap(?[]const u8),
    resolved: usize = 0,
    unresolved: usize = 0,
    lookups: usize = 0,

    pub fn init(a: std.mem.Allocator, io: std.Io, home: []const u8, env: *const std.process.Environ.Map) Resolver {
        return .{ .a = a, .io = io, .home = home, .env = env, .cache = std.StringHashMap(?[]const u8).init(a) };
    }

    /// `AGENT_DETECT` first, then the local agent-detect checkout, then PATH.
    pub fn locate(self: *Resolver) ![]const u8 {
        if (self.exe) |value| return value;
        if (self.env.get("AGENT_DETECT")) |value| {
            if (value.len > 0) {
                self.exe = value;
                return value;
            }
        }
        const checkout_name: []const u8 = if (platform.currentOs() == .windows) "agent-detect.exe" else "agent-detect";
        const checkout = try std.fs.path.join(self.a, &.{ self.home, "Projects/vibes/agent-detect/zig-out/bin", checkout_name });
        if (std.Io.Dir.cwd().statFile(self.io, checkout, .{})) |_| {
            self.exe = checkout;
            return checkout;
        } else |_| {}
        const found = (try tool.find(self.a, self.io, self.env, null, "agent-detect")) orelse return error.AgentDetectUnavailable;
        self.exe = found;
        return found;
    }

    /// Cheap preflight: the binary exists and runs. Keeps bulk exports from
    /// failing halfway through with a bare `AgentDetectUnavailable`.
    pub fn probe(self: *Resolver) !void {
        const exe = try self.locate();
        const argv = [_][]const u8{ exe, "--version" };
        const result = exec.run(self.a, self.io, &argv, null) catch |err| switch (err) {
            error.FileNotFound => return error.AgentDetectUnavailable,
            else => return err,
        };
        if (result.code != 0) return error.AgentDetectUnavailable;
    }

    pub fn resolve(self: *Resolver, harness: []const u8, provider: []const u8, model_name: []const u8) !?[]const u8 {
        if (harness.len == 0 or provider.len == 0 or model_name.len == 0) {
            self.unresolved += 1;
            return null;
        }
        const key = try std.fmt.allocPrint(self.a, "{s}\x00{s}\x00{s}", .{ harness, provider, model_name });
        if (self.cache.get(key)) |value| {
            if (value == null) self.unresolved += 1 else self.resolved += 1;
            return value;
        }
        const exe = try self.locate();
        const argv = [_][]const u8{
            exe,
            "identify",
            try std.fmt.allocPrint(self.a, "--harness={s}", .{harness}),
            try std.fmt.allocPrint(self.a, "--provider={s}", .{provider}),
            try std.fmt.allocPrint(self.a, "--model={s}", .{model_name}),
        };
        self.lookups += 1;
        const result = exec.run(self.a, self.io, &argv, null) catch |err| switch (err) {
            error.FileNotFound => return error.AgentDetectUnavailable,
            else => return err,
        };
        if (result.code != 0) {
            try self.cache.put(key, null);
            self.unresolved += 1;
            return null;
        }
        const parsed = std.json.parseFromSlice(std.json.Value, self.a, result.stdout, .{}) catch {
            try self.cache.put(key, null);
            self.unresolved += 1;
            return null;
        };
        if (parsed.value != .object) {
            try self.cache.put(key, null);
            self.unresolved += 1;
            return null;
        }
        const id = model.jstr(parsed.value.object, "agent_id") orelse "";
        if (id.len == 0) {
            try self.cache.put(key, null);
            self.unresolved += 1;
            return null;
        }
        const owned = try self.a.dupe(u8, id);
        try self.cache.put(key, owned);
        self.resolved += 1;
        return owned;
    }

    /// The harness agent-detect reports for the current process, used when no
    /// session env marker names it.
    pub fn detectHarness(self: *Resolver) !?[]const u8 {
        const exe = try self.locate();
        const argv = [_][]const u8{ exe, "identify" };
        const result = exec.run(self.a, self.io, &argv, null) catch |err| switch (err) {
            error.FileNotFound => return error.AgentDetectUnavailable,
            else => return err,
        };
        const parsed = std.json.parseFromSlice(std.json.Value, self.a, result.stdout, .{}) catch return null;
        if (parsed.value != .object) return null;
        const harness = model.jstr(parsed.value.object, "harness_id") orelse "";
        if (harness.len == 0) return null;
        return try self.a.dupe(u8, harness);
    }

    fn resolveThunk(ctx: *anyopaque, harness: []const u8, provider: []const u8, model_name: []const u8) anyerror!?[]const u8 {
        const self: *Resolver = @ptrCast(@alignCast(ctx));
        return self.resolve(harness, provider, model_name);
    }

    fn noteUnresolvedThunk(ctx: *anyopaque) void {
        const self: *Resolver = @ptrCast(@alignCast(ctx));
        self.unresolved += 1;
    }

    pub fn agentResolver(self: *Resolver) render.AgentResolver {
        return .{ .ctx = self, .resolve_fn = resolveThunk, .note_unresolved_fn = noteUnresolvedThunk };
    }
};
