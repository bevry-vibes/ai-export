// Unless explicitly acquired and licensed from Licensor under another
// license, the contents of this file are subject to the Reciprocal Public
// License ("RPL") Version 1.5, or subsequent versions as allowed by the RPL,
// and You may not copy or use this file in either source code or executable
// form, except in compliance with the terms and conditions of the RPL.
//
// All software distributed under the RPL is provided strictly on an "AS IS" basis, WITHOUT WARRANTY OF ANY KIND. See LICENSE.md (RPL-1.5).

const std = @import("std");
const testing = std.testing;
const model = @import("lib/model.zig");
const platform = @import("lib/platform.zig");
const readers = @import("lib/readers.zig");
const exec = @import("lib/exec.zig");

test "zcode sqlite store reads text parts and filters non-text messages" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDirPath(std.testing.io, ".zcode/cli/db");
    const home = try std.fs.path.join(a, &.{ std.testing.TmpDir.parent_dir_path, tmp.sub_path[0..] });
    const db = try std.fs.path.join(a, &.{ home, ".zcode/cli/db/db.sqlite" });
    var env = std.process.Environ.Map.init(a);
    try env.put("HOME", home);

    const sql =
        \\CREATE TABLE session (id TEXT PRIMARY KEY, title TEXT NOT NULL, directory TEXT NOT NULL, time_created INTEGER NOT NULL, time_archived INTEGER, time_deleted INTEGER);
        \\CREATE TABLE message (id TEXT PRIMARY KEY, session_id TEXT NOT NULL, time_created INTEGER NOT NULL, data TEXT NOT NULL, sequence INTEGER);
        \\CREATE TABLE part (id TEXT PRIMARY KEY, message_id TEXT NOT NULL, session_id TEXT NOT NULL, time_created INTEGER NOT NULL, data TEXT NOT NULL, sequence INTEGER);
        \\INSERT INTO session VALUES ('sess_1','Plan chat','/tmp/project',1788893730689,NULL,NULL);
        \\INSERT INTO session VALUES ('sess_deleted','Deleted','/tmp/project',1788893730000,NULL,1788893730000);
        \\INSERT INTO message VALUES ('msg_1','sess_1',1788893731200,'{"role":"user","model":{"providerID":"builtin:zai-coding-plan","modelID":"GLM-5.3-Flash"}}',1);
        \\INSERT INTO message VALUES ('msg_2','sess_1',1788893731300,'{"role":"assistant","providerID":"builtin:zai-coding-plan","modelID":"GLM-5.3-Flash"}',2);
        \\INSERT INTO message VALUES ('msg_3','sess_1',1788893731400,'{"role":"assistant","providerID":"builtin:zai-coding-plan","modelID":"GLM-5.3-Flash"}',3);
        \\INSERT INTO part VALUES ('part_1','msg_1','sess_1',1788893731200,'{"type":"text","text":"hello"}',1);
        \\INSERT INTO part VALUES ('part_2a','msg_2','sess_1',1788893731300,'{"type":"text","text":"first"}',1);
        \\INSERT INTO part VALUES ('part_2b','msg_2','sess_1',1788893731301,'{"type":"text","text":"second"}',2);
        \\INSERT INTO part VALUES ('part_3','msg_3','sess_1',1788893731400,'{"type":"tool","text":"ignored"}',1);
        \\
    ;
    const created = exec.run(a, std.testing.io, &.{ "sqlite3", db }, sql) catch |err| switch (err) {
        error.FileNotFound => return error.SkipZigTest,
        else => return err,
    };
    if (created.code != 0) return error.SkipZigTest;

    var sessions: std.ArrayList(model.Session) = .empty;
    var stats = readers.Stats{};
    readers.collectSqlSessions(a, std.testing.io, &env, &sessions, &stats, "zcode", null, null) catch |err| switch (err) {
        error.SqliteUnavailable => return error.SkipZigTest,
        else => return err,
    };

    try testing.expectEqual(@as(usize, 1), sessions.items.len);
    const session = sessions.items[0];
    try testing.expectEqualStrings("sess_1", session.id);
    try testing.expectEqualStrings("Plan chat", session.title);
    try testing.expectEqualStrings("/tmp/project", session.cwd);
    try testing.expectEqualStrings("builtin:zai-coding-plan", session.provider);
    try testing.expectEqualStrings("GLM-5.3-Flash", session.model);
    try testing.expectEqual(@as(usize, 2), session.messages.len);
    try testing.expectEqualStrings("user", session.messages[0].role);
    try testing.expectEqualStrings("hello", session.messages[0].content);
    try testing.expectEqualStrings("assistant", session.messages[1].role);
    try testing.expectEqualStrings("first\nsecond", session.messages[1].content);
    try testing.expectEqualStrings("builtin:zai-coding-plan", session.messages[1].provider);
}

test "hermes sqlite store reads text turns and hides tool/tool-call-only/summary rows" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDirPath(std.testing.io, ".hermes");
    const home = try std.fs.path.join(a, &.{ std.testing.TmpDir.parent_dir_path, tmp.sub_path[0..] });
    const db = try std.fs.path.join(a, &.{ home, ".hermes/state.db" });
    var env = std.process.Environ.Map.init(a);
    try env.put("HOME", home);

    const sql =
        \\CREATE TABLE sessions (id TEXT PRIMARY KEY, title TEXT, started_at REAL, cwd TEXT, billing_provider TEXT, model TEXT, archived INTEGER);
        \\CREATE TABLE messages (id INTEGER PRIMARY KEY, session_id TEXT NOT NULL, role TEXT NOT NULL, content TEXT, tool_calls TEXT, timestamp REAL, active INTEGER NOT NULL, compacted INTEGER NOT NULL, _compressed_summary INTEGER NOT NULL);
        \\INSERT INTO sessions VALUES ('sess_hermes','Hermes test',1797225907.475203,'/tmp/hermes-project','nous','upstage/solar-mini-4-5:free',0);
        \\INSERT INTO messages VALUES (1,'sess_hermes','user','hello',NULL,1797226106.302825,0,1,0);
        \\INSERT INTO messages VALUES (2,'sess_hermes','assistant','', '{"name":"bash"}',1797226107.5,0,1,0);
        \\INSERT INTO messages VALUES (3,'sess_hermes','tool','tool output',NULL,1797226108.0,0,0,0);
        \\INSERT INTO messages VALUES (4,'sess_hermes','assistant','answer',NULL,1797226110.25,0,1,0);
        \\INSERT INTO messages VALUES (5,'sess_hermes','user','second',NULL,1797226120.0,0,1,0);
        \\INSERT INTO messages VALUES (6,'sess_hermes','assistant','summary',NULL,1797226130.0,1,0,1);
        \\
    ;
    const created = exec.run(a, std.testing.io, &.{ "sqlite3", db }, sql) catch |err| switch (err) {
        error.FileNotFound => return error.SkipZigTest,
        else => return err,
    };
    if (created.code != 0) return error.SkipZigTest;

    var sessions: std.ArrayList(model.Session) = .empty;
    var stats = readers.Stats{};
    readers.collectSqlSessions(a, std.testing.io, &env, &sessions, &stats, "hermes", null, null) catch |err| switch (err) {
        error.SqliteUnavailable => return error.SkipZigTest,
        else => return err,
    };

    try testing.expectEqual(@as(usize, 1), sessions.items.len);
    const session = sessions.items[0];
    try testing.expectEqualStrings("sess_hermes", session.id);
    try testing.expectEqualStrings("Hermes test", session.title);
    try testing.expectEqualStrings("/tmp/hermes-project", session.cwd);
    try testing.expectEqualStrings("nous", session.provider);
    try testing.expectEqualStrings("upstage/solar-mini-4-5:free", session.model);
    try testing.expectEqual(@as(usize, 3), session.messages.len);
    try testing.expectEqualStrings("user", session.messages[0].role);
    try testing.expectEqualStrings("hello", session.messages[0].content);
    try testing.expectEqualStrings("2026-12-14T05:28:26.303Z", session.messages[0].time);
    try testing.expectEqualStrings("assistant", session.messages[1].role);
    try testing.expectEqualStrings("answer", session.messages[1].content);
    try testing.expectEqualStrings("user", session.messages[2].role);
    try testing.expectEqualStrings("second", session.messages[2].content);
    try testing.expectEqualStrings("nous", session.messages[0].provider);
    try testing.expectEqualStrings("upstage/solar-mini-4-5:free", session.messages[0].model);
}

test "opencode archived sessions are hidden from discovery but readable by id" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDirPath(std.testing.io, ".local/share/opencode");
    const home = try std.fs.path.join(a, &.{ std.testing.TmpDir.parent_dir_path, tmp.sub_path[0..] });
    const db = try std.fs.path.join(a, &.{ home, ".local/share/opencode/opencode.db" });
    var env = std.process.Environ.Map.init(a);
    try env.put("HOME", home);

    const sql =
        \\CREATE TABLE session_v2 (id TEXT PRIMARY KEY, title TEXT, slug TEXT, time_created INTEGER, time_archived INTEGER, directory TEXT, model TEXT);
        \\CREATE TABLE session_message (id TEXT PRIMARY KEY, session_id TEXT NOT NULL, time_created INTEGER NOT NULL, type TEXT NOT NULL, data TEXT NOT NULL);
        \\CREATE TABLE session_part (message_id TEXT NOT NULL, type TEXT NOT NULL, text TEXT, ordinal INTEGER NOT NULL);
        \\CREATE TABLE session (id TEXT PRIMARY KEY, title TEXT, slug TEXT, directory TEXT, model TEXT);
        \\CREATE TABLE part (id TEXT PRIMARY KEY, session_id TEXT NOT NULL, time_created INTEGER NOT NULL, data TEXT NOT NULL);
        \\INSERT INTO session_v2 VALUES ('ses_active','Active','active',1788893730000,NULL,'/tmp/project','builtin:test');
        \\INSERT INTO session_v2 VALUES ('ses_archived','Archived','archived',1788893730000,1788893740000,'/tmp/project','builtin:test');
        \\INSERT INTO session_message VALUES ('msg_active','ses_active',1788893731000,'user','{"text":"active prompt"}');
        \\INSERT INTO session_message VALUES ('msg_archived','ses_archived',1788893732000,'user','{"text":"archived prompt"}');
        \\
    ;
    const created = exec.run(a, std.testing.io, &.{ "sqlite3", db }, sql) catch |err| switch (err) {
        error.FileNotFound => return error.SkipZigTest,
        else => return err,
    };
    if (created.code != 0) return error.SkipZigTest;

    var discovered: std.ArrayList(model.Session) = .empty;
    var stats = readers.Stats{};
    readers.collectSqlSessions(a, std.testing.io, &env, &discovered, &stats, "opencode", null, null) catch |err| switch (err) {
        error.SqliteUnavailable => return error.SkipZigTest,
        else => return err,
    };
    try testing.expectEqual(@as(usize, 1), discovered.items.len);
    try testing.expectEqualStrings("ses_active", discovered.items[0].id);

    var archived: std.ArrayList(model.Session) = .empty;
    var archived_stats = readers.Stats{};
    readers.collectSqlSessions(a, std.testing.io, &env, &archived, &archived_stats, "opencode", .{ .id = "ses_archived" }, null) catch |err| switch (err) {
        error.SqliteUnavailable => return error.SkipZigTest,
        else => return err,
    };
    try testing.expectEqual(@as(usize, 1), archived.items.len);
    try testing.expectEqualStrings("ses_archived", archived.items[0].id);
    try testing.expectEqual(@as(usize, 1), archived.items[0].messages.len);
    try testing.expectEqualStrings("archived prompt", archived.items[0].messages[0].content);
    try testing.expectEqualStrings("2026-09-08T18:55:32.000Z", archived.items[0].messages[0].time);

    var listed: std.ArrayList(model.Session) = .empty;
    var listed_stats = readers.Stats{};
    try readers.collectSqlSessions(a, std.testing.io, &env, &listed, &listed_stats, "opencode", .{ .include_archived = true, .include_empty = true }, null);
    try testing.expectEqual(@as(usize, 2), listed.items.len);
    var active_seen = false;
    var archived_seen = false;
    for (listed.items) |session| {
        if (std.mem.eql(u8, session.id, "ses_active")) {
            active_seen = true;
            try testing.expect(!session.archived);
        }
        if (std.mem.eql(u8, session.id, "ses_archived")) {
            archived_seen = true;
            try testing.expect(session.archived);
        }
    }
    try testing.expect(active_seen and archived_seen);
}

test "opencode v2-only databases without legacy tables are read" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDirPath(std.testing.io, ".local/share/opencode");
    const home = try std.fs.path.join(a, &.{ std.testing.TmpDir.parent_dir_path, tmp.sub_path[0..] });
    const db = try std.fs.path.join(a, &.{ home, ".local/share/opencode/opencode.db" });
    var env = std.process.Environ.Map.init(a);
    try env.put("HOME", home);

    const sql =
        \\CREATE TABLE session_v2 (id TEXT PRIMARY KEY, title TEXT, slug TEXT, time_created INTEGER, time_archived INTEGER, directory TEXT, model TEXT);
        \\CREATE TABLE session_message (id TEXT PRIMARY KEY, session_id TEXT NOT NULL, time_created INTEGER NOT NULL, type TEXT NOT NULL, data TEXT NOT NULL);
        \\CREATE TABLE session_part (message_id TEXT NOT NULL, session_id TEXT, ordinal INTEGER NOT NULL, type TEXT NOT NULL, data TEXT NOT NULL);
        \\INSERT INTO session_v2 VALUES ('ses_fresh','Fresh','fresh',1788893730000,NULL,'/tmp/fresh','builtin:test');
        \\INSERT INTO session_message VALUES ('msg_prompt','ses_fresh',1788893731000,'user','{"text":"fresh prompt"}');
        \\INSERT INTO session_message VALUES ('msg_answer','ses_fresh',1788893732000,'assistant','{"model":{"providerID":"test","id":"test-model"},"content":[{"type":"text","text":"fresh answer"}]}');
        \\
    ;
    const sqlite = if (platform.currentOs() == .windows) "sqlite3.exe" else "sqlite3";
    const created = exec.run(a, std.testing.io, &.{ sqlite, db }, sql) catch |err| switch (err) {
        error.FileNotFound => return error.SkipZigTest,
        else => return err,
    };
    if (created.code != 0) return error.SkipZigTest;

    var sessions: std.ArrayList(model.Session) = .empty;
    var stats = readers.Stats{};
    readers.collectSqlSessions(a, std.testing.io, &env, &sessions, &stats, "opencode", null, null) catch |err| switch (err) {
        error.SqliteUnavailable => return error.SkipZigTest,
        else => return err,
    };
    try testing.expectEqual(@as(usize, 0), stats.failed);
    try testing.expectEqual(@as(usize, 1), sessions.items.len);
    const session = sessions.items[0];
    try testing.expectEqualStrings("ses_fresh", session.id);
    try testing.expectEqual(@as(usize, 2), session.messages.len);
    try testing.expectEqualStrings("fresh prompt", session.messages[0].content);
    try testing.expectEqualStrings("fresh answer", session.messages[1].content);
}

test "store path audit covers macOS, Linux, and Windows roots" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var env = std.process.Environ.Map.init(a);
    try env.put("HOME", "/home/tester");
    try env.put("USERPROFILE", "C:\\Users\\Tester");
    try env.put("XDG_DATA_HOME", "/home/tester/data");
    try env.put("XDG_CONFIG_HOME", "/home/tester/config");
    try env.put("APPDATA", "C:\\Users\\Tester\\AppData\\Roaming");
    try env.put("LOCALAPPDATA", "C:\\Users\\Tester\\AppData\\Local");

    const Expected = struct { harness: []const u8, os: platform.Os, path: []const u8 };
    const expected = [_]Expected{
        .{ .harness = "opencode", .os = .linux, .path = "/home/tester/data/opencode/opencode.db" },
        .{ .harness = "opencode", .os = .macos, .path = "/home/tester/Library/Application Support/opencode/opencode.db" },
        .{ .harness = "opencode", .os = .windows, .path = "C:/Users/Tester/.local/share/opencode/opencode.db" },
        .{ .harness = "kilo", .os = .linux, .path = "/home/tester/data/kilo/kilo.db" },
        .{ .harness = "kilo", .os = .windows, .path = "C:/Users/Tester/.local/share/kilo/kilo.db" },
        .{ .harness = "goose", .os = .linux, .path = "/home/tester/data/goose/sessions/sessions.db" },
        .{ .harness = "goose", .os = .windows, .path = "C:/Users/Tester/AppData/Roaming/Block/goose/data/sessions/sessions.db" },
        .{ .harness = "anythingllm", .os = .linux, .path = "/home/tester/config/anythingllm-desktop/storage/anythingllm.db" },
        .{ .harness = "anythingllm", .os = .macos, .path = "/home/tester/Library/Application Support/anythingllm-desktop/storage/anythingllm.db" },
        .{ .harness = "anythingllm", .os = .windows, .path = "C:/Users/Tester/AppData/Roaming/anythingllm-desktop/storage/anythingllm.db" },
        .{ .harness = "copilot", .os = .linux, .path = "/home/tester/config/Code/User/globalStorage/github.copilot-chat/session-store.db" },
        .{ .harness = "copilot", .os = .macos, .path = "/home/tester/Library/Application Support/Code/User/globalStorage/github.copilot-chat/session-store.db" },
        .{ .harness = "copilot", .os = .windows, .path = "C:/Users/Tester/AppData/Roaming/Code/User/globalStorage/github.copilot-chat/session-store.db" },
        .{ .harness = "zcode", .os = .linux, .path = "/home/tester/.zcode/cli/db/db.sqlite" },
        .{ .harness = "zcode", .os = .macos, .path = "/home/tester/.zcode/cli/db/db.sqlite" },
        .{ .harness = "zcode", .os = .windows, .path = "C:/Users/Tester/.zcode/cli/db/db.sqlite" },
        .{ .harness = "kimi-code", .os = .linux, .path = "/home/tester/.kimi-code/sessions" },
        .{ .harness = "kimi-code", .os = .macos, .path = "/home/tester/.kimi-code/sessions" },
        .{ .harness = "kimi-code", .os = .windows, .path = "C:/Users/Tester/.kimi-code/sessions" },
        .{ .harness = "omp", .os = .linux, .path = "/home/tester/.omp/agent/sessions" },
        .{ .harness = "omp", .os = .macos, .path = "/home/tester/.omp/agent/sessions" },
        .{ .harness = "omp", .os = .windows, .path = "C:/Users/Tester/.omp/agent/sessions" },
        .{ .harness = "vibe", .os = .linux, .path = "/home/tester/.vibe/logs/session" },
        .{ .harness = "vibe", .os = .macos, .path = "/home/tester/.vibe/logs/session" },
        .{ .harness = "vibe", .os = .windows, .path = "C:/Users/Tester/.vibe/logs/session" },
        .{ .harness = "reasonix", .os = .linux, .path = "/home/tester/.reasonix/projects" },
        .{ .harness = "reasonix", .os = .macos, .path = "/home/tester/.reasonix/projects" },
        .{ .harness = "reasonix", .os = .windows, .path = "C:/Users/Tester/AppData/Roaming/reasonix/projects" },
    };

    for (expected) |want| {
        var found = false;
        for (readers.sql_specs) |spec| {
            if (!std.mem.eql(u8, spec.harness, want.harness)) continue;
            for (spec.paths) |path| {
                const got = try platform.resolveStorePath(a, &env, want.os, path) orelse continue;
                const normalized = try std.mem.replaceOwned(u8, a, got, "\\", "/");
                if (std.mem.eql(u8, normalized, want.path)) found = true;
            }
        }
        for (readers.file_specs) |spec| {
            if (!std.mem.eql(u8, spec.harness, want.harness)) continue;
            for (spec.paths) |path| {
                const got = try platform.resolveStorePath(a, &env, want.os, path) orelse continue;
                const normalized = try std.mem.replaceOwned(u8, a, got, "\\", "/");
                if (std.mem.eql(u8, normalized, want.path)) found = true;
            }
        }
        if (!found) {
            std.debug.print("missing store path: {s} on {s} -> {s}\n", .{ want.harness, @tagName(want.os), want.path });
            return error.TestExpectedEqual;
        }
    }

    // File store rows resolve on at least one audited operating system; Reasonix uses APPDATA on Windows and ~/.reasonix on POSIX.
    for (readers.file_specs) |spec| {
        var resolved = false;
        for ([_]platform.Os{ .linux, .macos, .windows }) |os| {
            for (spec.paths) |path| {
                if (try platform.resolveStorePath(a, &env, os, path)) |_| resolved = true;
            }
        }
        try testing.expect(resolved);
    }
}

fn appendU16(list: *std.ArrayList(u8), a: std.mem.Allocator, value: u16) !void {
    var buf: [2]u8 = undefined;
    std.mem.writeInt(u16, &buf, value, .little);
    try list.appendSlice(a, &buf);
}

fn appendU32(list: *std.ArrayList(u8), a: std.mem.Allocator, value: u32) !void {
    var buf: [4]u8 = undefined;
    std.mem.writeInt(u32, &buf, value, .little);
    try list.appendSlice(a, &buf);
}

fn storedZip(a: std.mem.Allocator) ![]u8 {
    const name = "conversations.json";
    const data =
        \\{"data":{"chats":[{"id":"zip-chat-1","chatTitle":"Zip archive chat","messages":[{"role":"user","content":"hello from a zip"}]}]}}
    ;
    var zip: std.ArrayList(u8) = .empty;
    try appendU32(&zip, a, 0x04034b50);
    try appendU16(&zip, a, 20);
    try appendU16(&zip, a, 0);
    try appendU16(&zip, a, 0);
    try appendU16(&zip, a, 0);
    try appendU16(&zip, a, 0);
    try appendU32(&zip, a, 0);
    try appendU32(&zip, a, data.len);
    try appendU32(&zip, a, data.len);
    try appendU16(&zip, a, name.len);
    try appendU16(&zip, a, 0);
    try zip.appendSlice(a, name);
    try zip.appendSlice(a, data);

    const central_offset = zip.items.len;
    try appendU32(&zip, a, 0x02014b50);
    try appendU16(&zip, a, 20);
    try appendU16(&zip, a, 20);
    try appendU16(&zip, a, 0);
    try appendU16(&zip, a, 0);
    try appendU16(&zip, a, 0);
    try appendU16(&zip, a, 0);
    try appendU32(&zip, a, 0);
    try appendU32(&zip, a, data.len);
    try appendU32(&zip, a, data.len);
    try appendU16(&zip, a, name.len);
    try appendU16(&zip, a, 0);
    try appendU16(&zip, a, 0);
    try appendU16(&zip, a, 0);
    try appendU16(&zip, a, 0);
    try appendU32(&zip, a, 0);
    try appendU32(&zip, a, 0);
    try zip.appendSlice(a, name);
    const central_size = zip.items.len - central_offset;

    try appendU32(&zip, a, 0x06054b50);
    try appendU16(&zip, a, 0);
    try appendU16(&zip, a, 0);
    try appendU16(&zip, a, 1);
    try appendU16(&zip, a, 1);
    try appendU32(&zip, a, @intCast(central_size));
    try appendU32(&zip, a, @intCast(central_offset));
    try appendU16(&zip, a, 0);
    return zip.toOwnedSlice(a);
}

test "zip archives import without unzip" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const zip_bytes = try storedZip(a);
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "export.zip", .data = zip_bytes });
    const path = try std.fs.path.join(a, &.{ std.testing.TmpDir.parent_dir_path, tmp.sub_path[0..], "export.zip" });
    const catalog = try std.fs.path.join(a, &.{ std.testing.TmpDir.parent_dir_path, tmp.sub_path[0..], "catalog" });

    var env = std.process.Environ.Map.init(a);
    try env.put("HOME", "/home/tester");
    var sessions: std.ArrayList(model.Session) = .empty;
    var stats = readers.Stats{};
    try @import("lib/archives.zig").collectArchives(a, std.testing.io, &env, &.{path}, &sessions, &stats, catalog, false);

    try testing.expectEqual(@as(usize, 1), sessions.items.len);
    try testing.expectEqualStrings("zip-chat-1", sessions.items[0].id);
    try testing.expectEqualStrings("Zip archive chat", sessions.items[0].title);
    try testing.expectEqual(@as(usize, 1), sessions.items[0].messages.len);
    try testing.expectEqualStrings("hello from a zip", sessions.items[0].messages[0].content);
}

test "freehand file store reads transcript with sibling session and config metadata" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDirPath(std.testing.io, ".freehand/sessions/20261211-085226-0a36a5");
    try tmp.dir.createDirPath(std.testing.io, ".freehand/sessions/20261211-090000-trashed1");
    const home = try std.fs.path.join(a, &.{ std.testing.TmpDir.parent_dir_path, tmp.sub_path[0..] });
    var env = std.process.Environ.Map.init(a);
    try env.put("HOME", home);

    const session_json =
        \\{"id":"20261211-085226-0a36a5","cwd":"/tmp/project","project":"/tmp/project","created":"2026-12-11T08:52:26+0800","interactive":true}
    ;
    const config_json =
        \\{"provider":"openai-chat","model":"meta/muse-ember-1.1:free","api_base":"https://openrouter.ai/api/v1","auth":"api_key","api_key_env":"OPENROUTER_API_KEY"}
    ;
    const transcript_json =
        \\{"items":[{"role":"user","content":"<context>\n<environment>\ncwd: /tmp/project</environment></context>\nFix the failing test please"},{"role":"user","content":"Fix the failing test please"},{"role":"assistant","content":"On it","tool_calls":[{"id":"t1","type":"function","function":{"name":"bash"}}]},{"role":"tool","tool_call_id":"t1","content":"tool output"}]}
    ;
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = ".freehand/sessions/20261211-085226-0a36a5/session.json", .data = session_json });
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = ".freehand/sessions/20261211-085226-0a36a5/config.json", .data = config_json });
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = ".freehand/sessions/20261211-085226-0a36a5/transcript.json", .data = transcript_json });
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = ".freehand/sessions/20261211-090000-trashed1/session.json", .data = session_json });
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = ".freehand/sessions/20261211-090000-trashed1/config.json", .data = config_json });
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = ".freehand/sessions/20261211-090000-trashed1/transcript.json", .data = transcript_json });
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = ".freehand/sessions/20261211-090000-trashed1/.trashed-at", .data = "" });

    var sessions: std.ArrayList(model.Session) = .empty;
    var stats = readers.Stats{};
    try readers.collectFileSessions(a, std.testing.io, &env, &sessions, &stats, "freehand", null, null);

    // the trashed twin is skipped; the live session keeps its sibling identity
    try testing.expectEqual(@as(usize, 1), sessions.items.len);
    const session = sessions.items[0];
    try testing.expectEqualStrings("freehand", session.harness);
    try testing.expectEqualStrings("20261211-085226-0a36a5", session.id);
    try testing.expectEqualStrings("/tmp/project", session.cwd);
    try testing.expectEqualStrings("openrouter", session.provider);
    try testing.expectEqualStrings("meta/muse-ember-1.1:free", session.model);
    try testing.expectEqualStrings("2026-12-11 00-52", session.stamp);
    try testing.expectEqualStrings("Fix the failing test please", session.title);
    try testing.expectEqual(@as(usize, 3), session.messages.len);
    try testing.expectEqualStrings("Fix the failing test please", session.messages[0].content);
    try testing.expectEqualStrings("assistant", session.messages[2].role);
    try testing.expectEqualStrings("On it", session.messages[2].content);
}

test "kimi wire groups step text and reads state metadata" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const session_rel = ".kimi-code/sessions/wd_test/session_11111111-1111-1111-1111-111111111111";
    try tmp.dir.createDirPath(std.testing.io, session_rel ++ "/agents/main");
    try tmp.dir.createDirPath(std.testing.io, session_rel ++ "/agents/sub");
    const home = try std.fs.path.join(a, &.{ std.testing.TmpDir.parent_dir_path, tmp.sub_path[0..] });
    var env = std.process.Environ.Map.init(a);
    try env.put("HOME", home);

    const state_json =
        \\{"id":"session_11111111-1111-1111-1111-111111111111","createdAt":"2026-09-02T03:18:16.970Z","updatedAt":"2026-09-02T03:18:17.073Z","title":"Wire title","cwd":"C:/work/kimi","archived":false}
    ;
    const wire =
        \\{"type":"metadata","protocol_version":"1.5"}
        \\{"type":"context.append_message","agentId":"main","message":{"role":"user","content":[{"type":"text","text":"Hello kimi"}],"toolCalls":[],"id":"msg_user_1","origin":{"kind":"user"}},"time":1788319097105}
        \\{"type":"context.append_message","agentId":"main","message":{"role":"user","content":[{"type":"text","text":"Injected reminder"}],"toolCalls":[],"id":"msg_injected","origin":{"kind":"injection"}},"time":1788319097106}
        \\{"type":"context.append_loop_event","agentId":"main","event":{"type":"step.begin","uuid":"step-1","turnId":"0","step":1},"time":1788319097110}
        \\{"type":"llm.request","kind":"primary","provider":"openai","model":"deepseek-ai/DeepSeek-V4-Flash-0731-TEE","modelAlias":"chutes/deepseek-ai/DeepSeek-V4-Flash-0731-TEE","turnStep":"0.1","time":1788319097114}
        \\{"type":"context.append_loop_event","agentId":"main","event":{"type":"content.part","uuid":"part-think","turnId":"0","step":1,"stepUuid":"step-1","part":{"type":"think","think":"hidden"}},"time":1788319100000}
        \\{"type":"context.append_loop_event","agentId":"main","event":{"type":"content.part","uuid":"part-text-1","turnId":"0","step":1,"stepUuid":"step-1","part":{"type":"text","text":"Checking"}},"time":1788319103000}
        \\{"type":"context.append_loop_event","agentId":"main","event":{"type":"step.end","uuid":"step-1","turnId":"0","step":1,"finishReason":"tool_use","messageId":"asst_msg_1"},"time":1788319103473}
        \\{"type":"context.append_loop_event","agentId":"main","event":{"type":"step.begin","uuid":"step-2","turnId":"0","step":2},"time":1788319103474}
        \\{"type":"llm.request","kind":"primary","provider":"openai","model":"deepseek-ai/DeepSeek-V4-Flash-0731-TEE","modelAlias":"chutes/deepseek-ai/DeepSeek-V4-Flash-0731-TEE","turnStep":"0.2","time":1788319103475}
        \\{"type":"context.append_loop_event","agentId":"main","event":{"type":"content.part","uuid":"part-text-2","turnId":"0","step":2,"stepUuid":"step-2","part":{"type":"text","text":"All done"}},"time":1788319107000}
        \\{"type":"context.append_loop_event","agentId":"main","event":{"type":"step.end","uuid":"step-2","turnId":"0","step":2,"finishReason":"end_turn"},"time":1788319107009}
    ;
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = session_rel ++ "/state.json", .data = state_json });
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = session_rel ++ "/agents/main/wire.jsonl", .data = wire });
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = session_rel ++ "/agents/sub/wire.jsonl", .data = wire });

    var sessions: std.ArrayList(model.Session) = .empty;
    var stats = readers.Stats{};
    try readers.collectFileSessions(a, std.testing.io, &env, &sessions, &stats, "kimi-code", null, null);

    try testing.expectEqual(@as(usize, 1), sessions.items.len);
    try testing.expectEqual(@as(usize, 1), stats.scanned);
    const session = sessions.items[0];
    try testing.expectEqualStrings("kimi-code", session.harness);
    try testing.expectEqualStrings("session_11111111-1111-1111-1111-111111111111", session.id);
    try testing.expectEqualStrings("Wire title", session.title);
    try testing.expectEqualStrings("C:/work/kimi", session.cwd);
    try testing.expectEqualStrings("openai", session.provider);
    try testing.expectEqualStrings("deepseek-ai/DeepSeek-V4-Flash-0731-TEE", session.model);
    try testing.expectEqualStrings("2026-09-02 03-18", session.stamp);
    try testing.expectEqual(@as(usize, 3), session.messages.len);
    try testing.expectEqualStrings("user", session.messages[0].role);
    try testing.expectEqualStrings("Hello kimi", session.messages[0].content);
    try testing.expectEqualStrings("msg_user_1", session.messages[0].id);
    try testing.expectEqualStrings("1788319097105", session.messages[0].time);
    try testing.expectEqualStrings("assistant", session.messages[1].role);
    try testing.expectEqualStrings("Checking", session.messages[1].content);
    try testing.expectEqualStrings("asst_msg_1", session.messages[1].id);
    try testing.expectEqual(true, session.messages[1].update);
    try testing.expectEqualStrings("openai", session.messages[1].provider);
    try testing.expectEqualStrings("deepseek-ai/DeepSeek-V4-Flash-0731-TEE", session.messages[1].model);
    try testing.expectEqualStrings("assistant", session.messages[2].role);
    try testing.expectEqualStrings("All done", session.messages[2].content);
    try testing.expectEqualStrings("step-2", session.messages[2].id);
    try testing.expectEqual(false, session.messages[2].update);
}

test "kimi old state falls back to directory id workDir and prompt title" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const session_rel = ".kimi-code/sessions/wd_old/session_old_abc";
    try tmp.dir.createDirPath(std.testing.io, session_rel ++ "/agents/main");
    const home = try std.fs.path.join(a, &.{ std.testing.TmpDir.parent_dir_path, tmp.sub_path[0..] });
    var env = std.process.Environ.Map.init(a);
    try env.put("HOME", home);

    const state_json =
        \\{"createdAt":1795679051669,"updatedAt":1795679200240,"workDir":"C:/work/old","custom":{},"isCustomTitle":false}
    ;
    const wire =
        \\{"type":"context.append_message","message":{"role":"user","content":[{"type":"text","text":"Old prompt here"}],"id":"msg_old","origin":{"kind":"user"}},"time":1795679051947}
        \\{"type":"context.append_loop_event","event":{"type":"step.begin","uuid":"step-old","turnId":"0","step":1},"time":1795679052028}
        \\{"type":"context.append_loop_event","event":{"type":"content.part","uuid":"p1","stepUuid":"step-old","part":{"type":"text","text":"Partial reply"}},"time":1795679052500}
        \\{"type":"context.append_loop_event","event":{"type":"step.end","uuid":"step-old","turnId":"0","step":1,"finishReason":"error"},"time":1795679052963}
    ;
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = session_rel ++ "/state.json", .data = state_json });
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = session_rel ++ "/agents/main/wire.jsonl", .data = wire });

    var sessions: std.ArrayList(model.Session) = .empty;
    var stats = readers.Stats{};
    try readers.collectFileSessions(a, std.testing.io, &env, &sessions, &stats, "kimi-code", null, null);

    try testing.expectEqual(@as(usize, 1), sessions.items.len);
    const session = sessions.items[0];
    try testing.expectEqualStrings("session_old_abc", session.id);
    try testing.expectEqualStrings("Old prompt here", session.title);
    try testing.expectEqualStrings("C:/work/old", session.cwd);
    try testing.expectEqualStrings("", session.provider);
    try testing.expectEqualStrings("", session.model);
    try testing.expectEqualStrings(try model.stamp(a, std.testing.io, "1795679051669"), session.stamp);
    try testing.expectEqual(@as(usize, 2), session.messages.len);
    try testing.expectEqualStrings("user", session.messages[0].role);
    try testing.expectEqualStrings("Old prompt here", session.messages[0].content);
    try testing.expectEqualStrings("msg_old", session.messages[0].id);
    try testing.expectEqualStrings("assistant", session.messages[1].role);
    try testing.expectEqualStrings("Partial reply", session.messages[1].content);
    try testing.expectEqualStrings("step-old", session.messages[1].id);
    try testing.expectEqual(true, session.messages[1].update);
    try testing.expectEqualStrings("", session.messages[1].provider);
    try testing.expectEqualStrings("", session.messages[1].model);
}

test "omp jsonl reads header titles models and skips tool result and advisor files" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir_rel = ".omp/agent/sessions/proj";
    try tmp.dir.createDirPath(std.testing.io, dir_rel);
    const home = try std.fs.path.join(a, &.{ std.testing.TmpDir.parent_dir_path, tmp.sub_path[0..] });
    var env = std.process.Environ.Map.init(a);
    try env.put("HOME", home);

    const transcript =
        \\{"type":"title","v":1,"title":"","updatedAt":"2026-09-02T05:16:23.382Z","pad":" "}
        \\{"type":"session","version":3,"id":"01a0608c-01d6-75a3-bbf2-898c8b79d66d","timestamp":"2026-09-02T05:16:23.382Z","cwd":"C:/work/omp"}
        \\{"type":"model_change","id":"mc1","parentId":null,"timestamp":"2026-09-02T05:16:23.483Z","model":"openrouter/~deepseek/deepseek-v4-flash-latest"}
        \\{"type":"message","id":"u1","parentId":"mc1","timestamp":"2026-09-02T05:16:23.940Z","message":{"role":"user","content":[{"type":"text","text":"Hello omp"}],"timestamp":1788326183539}}
        \\{"type":"message","id":"a1","parentId":"u1","timestamp":"2026-09-02T05:16:27.283Z","message":{"role":"assistant","content":[{"type":"thinking","thinking":"hidden"},{"type":"toolCall","id":"call1","name":"bash","arguments":{}},{"type":"text","text":"Running"}],"provider":"github-copilot","model":"gpt-5-mini","stopReason":"toolUse","timestamp":1788326183942}}
        \\{"type":"message","id":"tr1","parentId":"a1","timestamp":"2026-09-02T05:16:27.465Z","message":{"role":"toolResult","content":[{"type":"text","text":"tool out"}],"timestamp":1788326187463}}
        \\{"type":"title_change","id":"t1","parentId":"mc1","timestamp":"2026-09-02T05:16:30.000Z","title":"OMP first title"}
        \\{"type":"title_change","id":"t2","parentId":"t1","timestamp":"2026-09-02T05:16:31.000Z","title":"OMP final title"}
        \\{"type":"message","id":"a2","parentId":"tr1","timestamp":"2026-09-02T05:16:35.000Z","message":{"role":"assistant","content":[{"type":"text","text":"Done omp"}],"stopReason":"stop","timestamp":1788326195000}}
    ;
    const advisor =
        \\{"type":"session","id":"advisor","timestamp":"2026-09-02T05:16:23.382Z","cwd":"C:/work/omp"}
        \\{"type":"message","id":"adv1","timestamp":"2026-09-02T05:16:24.000Z","message":{"role":"user","content":[{"type":"text","text":"advisor noise"}]}}
    ;
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = dir_rel ++ "/2026-09-02T05-16-23-382Z_01a0608c-01d6-75a3-bbf2-898c8b79d66d.jsonl", .data = transcript });
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = dir_rel ++ "/__advisor.jsonl", .data = advisor });

    var sessions: std.ArrayList(model.Session) = .empty;
    var stats = readers.Stats{};
    try readers.collectFileSessions(a, std.testing.io, &env, &sessions, &stats, "omp", null, null);

    try testing.expectEqual(@as(usize, 1), sessions.items.len);
    try testing.expectEqual(@as(usize, 1), stats.scanned);
    const session = sessions.items[0];
    try testing.expectEqualStrings("omp", session.harness);
    try testing.expectEqualStrings("01a0608c-01d6-75a3-bbf2-898c8b79d66d", session.id);
    try testing.expectEqualStrings("OMP final title", session.title);
    try testing.expectEqualStrings("C:/work/omp", session.cwd);
    try testing.expectEqualStrings("2026-09-02 05-16", session.stamp);
    try testing.expectEqualStrings("github-copilot", session.provider);
    try testing.expectEqualStrings("gpt-5-mini", session.model);
    try testing.expectEqual(@as(usize, 3), session.messages.len);
    try testing.expectEqualStrings("user", session.messages[0].role);
    try testing.expectEqualStrings("Hello omp", session.messages[0].content);
    try testing.expectEqualStrings("u1", session.messages[0].id);
    try testing.expectEqualStrings("2026-09-02T05:16:23.940Z", session.messages[0].time);
    try testing.expectEqualStrings("assistant", session.messages[1].role);
    try testing.expectEqualStrings("Running", session.messages[1].content);
    try testing.expectEqualStrings("a1", session.messages[1].id);
    try testing.expectEqual(true, session.messages[1].update);
    try testing.expectEqualStrings("github-copilot", session.messages[1].provider);
    try testing.expectEqualStrings("gpt-5-mini", session.messages[1].model);
    try testing.expectEqualStrings("assistant", session.messages[2].role);
    try testing.expectEqualStrings("Done omp", session.messages[2].content);
    try testing.expectEqualStrings("a2", session.messages[2].id);
    try testing.expectEqual(false, session.messages[2].update);
    try testing.expectEqualStrings("openrouter", session.messages[2].provider);
    try testing.expectEqualStrings("~deepseek/deepseek-v4-flash-latest", session.messages[2].model);
}

test "vibe legacy store reads meta and skips injected tool and tool-only rows" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir_rel = ".vibe/logs/session/session_20260902_011723_cea54a2a";
    try tmp.dir.createDirPath(std.testing.io, dir_rel);
    const home = try std.fs.path.join(a, &.{ std.testing.TmpDir.parent_dir_path, tmp.sub_path[0..] });
    var env = std.process.Environ.Map.init(a);
    try env.put("HOME", home);

    const meta_json =
        \\{"session_id":"cea54a2a-b731-cb3c-ccd3-c4a00b8889bb","start_time":"2026-09-02T01:17:23.135315+00:00","environment":{"working_directory":"/tmp/vibe-project"},"origin_directory":"/tmp/vibe-origin","title":null,"title_source":"auto","config":{"active_model":""}}
    ;
    const messages_jsonl =
        \\{"role":"user","content":"First prompt","injected":false,"message_id":"u1"}
        \\{"role":"user","content":"Injected context","injected":true,"message_id":"u0"}
        \\{"role":"assistant","injected":false,"reasoning_content":"thinking","reasoning_message_id":"r1","tool_calls":[{"id":"t1"}]}
        \\{"role":"tool","content":"<user_cancellation>","injected":false,"name":"bash","tool_call_id":"t1"}
        \\{"role":"assistant","injected":false,"content":"Working on it","tool_calls":[{"id":"t2"}],"message_id":"a1"}
        \\{"role":"assistant","injected":false,"content":"Done","message_id":"a2"}
    ;
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = dir_rel ++ "/meta.json", .data = meta_json });
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = dir_rel ++ "/messages.jsonl", .data = messages_jsonl });

    var sessions: std.ArrayList(model.Session) = .empty;
    var stats = readers.Stats{};
    try readers.collectFileSessions(a, std.testing.io, &env, &sessions, &stats, "vibe", null, null);

    try testing.expectEqual(@as(usize, 1), sessions.items.len);
    const session = sessions.items[0];
    try testing.expectEqualStrings("vibe", session.harness);
    try testing.expectEqualStrings("cea54a2a-b731-cb3c-ccd3-c4a00b8889bb", session.id);
    try testing.expectEqualStrings("First prompt", session.title);
    try testing.expectEqualStrings("/tmp/vibe-project", session.cwd);
    try testing.expectEqualStrings("2026-09-02 01-17", session.stamp);
    try testing.expectEqualStrings("", session.provider);
    try testing.expectEqualStrings("", session.model);
    try testing.expectEqual(@as(usize, 3), session.messages.len);
    try testing.expectEqualStrings("First prompt", session.messages[0].content);
    try testing.expectEqualStrings("u1", session.messages[0].id);
    try testing.expectEqualStrings("2026-09-02T01:17:23.135315+00:00", session.messages[0].time);
    try testing.expectEqualStrings("Working on it", session.messages[1].content);
    try testing.expectEqual(true, session.messages[1].update);
    try testing.expectEqualStrings("Done", session.messages[2].content);
    try testing.expectEqual(false, session.messages[2].update);
    try testing.expectEqualStrings("2026-09-02T01:17:23.135315+00:00", session.messages[2].time);
}

test "reasonix windows store reads meta model times and skips event snapshots" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir_rel = if (platform.currentOs() == .windows)
        "AppData/Roaming/reasonix/projects/proj/sessions"
    else
        ".reasonix/projects/proj/sessions";
    try tmp.dir.createDirPath(std.testing.io, dir_rel);
    const home = try std.fs.path.join(a, &.{ std.testing.TmpDir.parent_dir_path, tmp.sub_path[0..] });
    var env = std.process.Environ.Map.init(a);
    try env.put("HOME", home);
    try env.put("APPDATA", try std.fs.path.join(a, &.{ home, "AppData/Roaming" }));

    const meta_one =
        \\{"id":"20260902-063019.603811900-deepseek-v4-flash","created_at":"2026-09-02T06:30:19.6647528Z","model":"deepseek-flash/deepseek-v4-flash","preview":"run the thing"}
    ;
    const transcript_one =
        \\{"role":"system","content":"You are Reasonix"}
        \\{"role":"user","content":"<response-language>wrapped</response-language>\n\nrun the thing","raw_content":"run the thing","createdAt":1788328219664}
        \\{"role":"assistant","reasoning_content":"thinking","reasoning_signature":"sig","tool_calls":[{"id":"t1","name":"bash"}]}
        \\{"role":"tool","content":"tool out","tool_call_id":"t1","name":"bash"}
        \\{"role":"assistant","content":"Step text","reasoning_content":"more","tool_calls":[{"id":"t2","name":"bash"}],"workDurationMs":10}
        \\{"role":"assistant","content":"Final answer","workDurationMs":10}
    ;
    const meta_two =
        \\{"id":"reasonix-two","created_at":"2026-09-03T00:00:00Z","preview":"second"}
    ;
    const transcript_two =
        \\{"role":"user","content":"Second prompt","raw_content":"Second prompt","createdAt":1788393600000}
    ;
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = try std.fmt.allocPrint(a, "{s}/20260902-063019.603811900-deepseek-v4-flash.jsonl", .{dir_rel}), .data = transcript_one });
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = try std.fmt.allocPrint(a, "{s}/20260902-063019.603811900-deepseek-v4-flash.jsonl.meta", .{dir_rel}), .data = meta_one });
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = try std.fmt.allocPrint(a, "{s}/20260902-063019.603811900-deepseek-v4-flash.events.jsonl", .{dir_rel}), .data = "{\"role\":\"user\",\"content\":\"event noise\"}" });
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = try std.fmt.allocPrint(a, "{s}/reasonix-two.jsonl", .{dir_rel}), .data = transcript_two });
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = try std.fmt.allocPrint(a, "{s}/reasonix-two.jsonl.meta", .{dir_rel}), .data = meta_two });

    var sessions: std.ArrayList(model.Session) = .empty;
    var stats = readers.Stats{};
    try readers.collectFileSessions(a, std.testing.io, &env, &sessions, &stats, "reasonix", null, null);

    try testing.expectEqual(@as(usize, 2), sessions.items.len);
    try testing.expectEqual(@as(usize, 2), stats.scanned);
    var found_one: ?model.Session = null;
    var found_two: ?model.Session = null;
    for (sessions.items) |session| {
        if (std.mem.eql(u8, session.id, "20260902-063019.603811900-deepseek-v4-flash")) found_one = session;
        if (std.mem.eql(u8, session.id, "reasonix-two")) found_two = session;
    }
    const one = found_one orelse return error.TestExpectedEqual;
    try testing.expectEqualStrings("reasonix", one.harness);
    try testing.expectEqualStrings("run the thing", one.title);
    try testing.expectEqualStrings("2026-09-02 06-30", one.stamp);
    try testing.expectEqualStrings("deepseek-flash", one.provider);
    try testing.expectEqualStrings("deepseek-v4-flash", one.model);
    try testing.expectEqualStrings("", one.cwd);
    try testing.expectEqual(@as(usize, 3), one.messages.len);
    try testing.expectEqualStrings("user", one.messages[0].role);
    try testing.expectEqualStrings("run the thing", one.messages[0].content);
    try testing.expectEqualStrings("1788328219664", one.messages[0].time);
    try testing.expectEqualStrings("assistant", one.messages[1].role);
    try testing.expectEqualStrings("Step text", one.messages[1].content);
    try testing.expectEqual(true, one.messages[1].update);
    try testing.expectEqualStrings("", one.messages[1].time);
    try testing.expectEqualStrings("assistant", one.messages[2].role);
    try testing.expectEqualStrings("Final answer", one.messages[2].content);
    try testing.expectEqual(false, one.messages[2].update);
    try testing.expectEqualStrings("", one.messages[2].time);

    const two = found_two orelse return error.TestExpectedEqual;
    try testing.expectEqualStrings("Second prompt", two.title);
    try testing.expectEqualStrings("", two.provider);
    try testing.expectEqualStrings("", two.model);
    try testing.expectEqual(@as(usize, 1), two.messages.len);
    try testing.expectEqualStrings("Second prompt", two.messages[0].content);
}
