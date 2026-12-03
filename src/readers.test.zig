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
    readers.collectSqlSessions(a, std.testing.io, home, &sessions, &stats, "zcode", null, null) catch |err| switch (err) {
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
