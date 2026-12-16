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
const platform = @import("platform.zig");
const progress = @import("progress.zig");
const tool = @import("tool.zig");

const Session = model.Session;
const Message = model.Message;
const Attachment = model.Attachment;

pub const FileSpec = struct {
    harness: []const u8,
    paths: []const platform.StorePath,
    suffix: []const u8,
    jsonl: bool,
};

/// Session stores whose layout follows agent-detect's discovery paths.
/// New harnesses are one row here plus (at most) a message-shape case in normalize.zig.
/// Windows rows are the paths agent-detect already documents; Linux rows use the platform data/config roots so XDG overrides work.
pub const file_specs = [_]FileSpec{
    .{ .harness = "cline", .paths = &.{.{ .location = .home, .relative = ".cline/data/sessions" }}, .suffix = ".json", .jsonl = false },
    .{ .harness = "codewhale", .paths = &.{.{ .location = .home, .relative = ".codewhale/sessions" }}, .suffix = ".json", .jsonl = false },
    .{ .harness = "freehand", .paths = &.{.{ .location = .home, .relative = ".freehand/sessions" }}, .suffix = "transcript.json", .jsonl = false },
    .{ .harness = "dsh", .paths = &.{.{ .location = .home, .relative = ".dsh/sessions" }}, .suffix = ".jsonl", .jsonl = true },
    .{ .harness = "dsh", .paths = &.{.{ .location = .home, .relative = ".dsh/sessions" }}, .suffix = ".jsonl.zstd", .jsonl = true },
    .{ .harness = "autoclaw", .paths = &.{.{ .location = .home, .relative = ".openclaw-autoclaw/agents" }}, .suffix = ".jsonl", .jsonl = true },
    .{ .harness = "codex", .paths = &.{.{ .location = .home, .relative = ".codex/sessions" }}, .suffix = ".jsonl", .jsonl = true },
    .{ .harness = "claude", .paths = &.{.{ .location = .home, .relative = ".claude/projects" }}, .suffix = ".jsonl", .jsonl = true },
    .{ .harness = "pi", .paths = &.{.{ .location = .home, .relative = ".pi/agent/sessions" }}, .suffix = ".jsonl", .jsonl = true },
    .{ .harness = "qwen", .paths = &.{.{ .location = .home, .relative = ".qwen/projects" }}, .suffix = ".jsonl", .jsonl = true },
    .{ .harness = "reasonix", .paths = &.{.{ .location = .home, .relative = ".reasonix/projects" }}, .suffix = ".jsonl", .jsonl = true },
};

pub const SqlSpec = struct {
    harness: []const u8,
    paths: []const platform.StorePath,
    sessions_sql: []const u8,
    messages_sql: []const u8, // {s} is replaced with the quoted session id
    // Optional legacy queries, run only when every listed table exists alongside the current schema.
    legacy_sessions_tables: []const []const u8 = &.{},
    legacy_sessions_sql: []const u8 = "",
    legacy_messages_tables: []const []const u8 = &.{},
    legacy_messages_sql: []const u8 = "",
    discover_root: []const u8 = "",
    discover_suffix: []const u8 = "",
};

const opencode_sessions =
    \\SELECT id, COALESCE(title,slug,'') AS title, time_created AS time, directory AS cwd, COALESCE(model,'') AS model, COALESCE(time_archived,0) AS archived FROM session_v2
    \\
;

const opencode_legacy_sessions =
    \\SELECT p.session_id AS id, COALESCE(s.title,s.slug,'') AS title, MIN(p.time_created) AS time, s.directory AS cwd, COALESCE(s.model,'') AS model, 0 AS archived FROM part p JOIN session s ON s.id = p.session_id WHERE s.id NOT IN (SELECT id FROM session_v2) GROUP BY p.session_id
    \\
;

// OpenCode v2 keeps prompts/answers in session_message.data; the legacy 13 sessions keep them in part.data.
// Select display text only — never dump the whole `data` blob, which can carry tool input with credentials.
const opencode_messages =
    \\SELECT sm.id AS id, sm.time_created AS time, sm.type AS role,
    \\  json_extract(sm.data,'$.model.providerID') AS provider,
    \\  json_extract(sm.data,'$.model.id') AS model,
    \\  CASE WHEN sm.type = 'user' THEN json_extract(sm.data,'$.text')
    \\       ELSE (SELECT group_concat(json_extract(je.value,'$.text'), char(10))
    \\             FROM json_each(json_extract(sm.data,'$.content')) je
    \\             WHERE json_extract(je.value,'$.type') = 'text' AND json_extract(je.value,'$.text') IS NOT NULL)
    \\  END AS content,
    \\  EXISTS(SELECT 1 FROM json_each(json_extract(sm.data,'$.content')) je
    \\         WHERE json_extract(je.value,'$.type') IN ('tool','patch')) AS is_update
    \\FROM session_message sm
    \\WHERE sm.session_id = {s} AND sm.type IN ('user','assistant')
    \\  AND (sm.type = 'user' OR COALESCE(json_array_length(json_extract(sm.data,'$.content')), 0) > 0)
    \\UNION ALL
    \\SELECT sm.id AS id, sm.time_created AS time, sm.type AS role,
    \\  json_extract(sm.data,'$.model.providerID') AS provider,
    \\  json_extract(sm.data,'$.model.id') AS model,
    \\  (SELECT group_concat(text, char(10)) FROM (
    \\     SELECT json_extract(sp.data,'$.text') AS text
    \\     FROM session_part sp
    \\     WHERE sp.message_id = sm.id AND sp.type = 'text'
    \\     ORDER BY sp.ordinal
    \\   )) AS content,
    \\  EXISTS(SELECT 1 FROM session_part sp2 WHERE sp2.message_id = sm.id
    \\         AND sp2.type IN ('tool','patch')) AS is_update
    \\FROM session_message sm
    \\WHERE sm.session_id = {s}
    \\  AND ((sm.type = 'assistant' AND COALESCE(json_array_length(json_extract(sm.data,'$.content')), 0) = 0)
    \\    OR (sm.type = 'user' AND COALESCE(json_extract(sm.data,'$.text'),'') = ''))
    \\
;

const opencode_legacy_messages =
    \\SELECT m.id AS id, MIN(p.time_created) AS time, json_extract(m.data,'$.role') AS role,
    \\  json_extract(m.data,'$.providerID') AS provider,
    \\  json_extract(m.data,'$.modelID') AS model,
    \\  (SELECT group_concat(text, char(10)) FROM (
    \\     SELECT json_extract(p2.data,'$.text') AS text
    \\     FROM part p2
    \\     WHERE p2.message_id = m.id AND json_extract(p2.data,'$.type') = 'text'
    \\     ORDER BY p2.time_created, p2.id
    \\   )) AS content,
    \\  EXISTS(SELECT 1 FROM part p3 WHERE p3.message_id = m.id
    \\         AND json_extract(p3.data,'$.type') IN ('tool','patch')) AS is_update
    \\FROM part p JOIN message m ON m.id = p.message_id
    \\WHERE p.session_id = {s} AND json_extract(p.data,'$.type') = 'text'
    \\GROUP BY m.id
    \\
;

const kilo_sessions =
    \\SELECT id, COALESCE(title,slug,'') AS title, time_created AS time, directory AS cwd, COALESCE(model,'') AS model, COALESCE(time_archived,0) AS archived FROM session ORDER BY time_created DESC
    \\
;

const kilo_messages =
    \\SELECT m.id AS id, m.time_created AS time, json_extract(m.data,'$.role') AS role,
    \\  json_extract(m.data,'$.providerID') AS provider,
    \\  json_extract(m.data,'$.modelID') AS model,
    \\  (SELECT group_concat(text, char(10)) FROM (
    \\     SELECT json_extract(p2.data,'$.text') AS text
    \\     FROM part p2
    \\     WHERE p2.message_id = m.id AND json_extract(p2.data,'$.type') = 'text'
    \\       AND json_extract(p2.data,'$.text') IS NOT NULL
    \\     ORDER BY p2.time_created, p2.id
    \\   )) AS content,
    \\  EXISTS(SELECT 1 FROM part p3 WHERE p3.message_id = m.id
    \\         AND json_extract(p3.data,'$.type') IN ('tool','patch')) AS is_update
    \\FROM part p JOIN message m ON m.id = p.message_id
    \\WHERE p.session_id = {s} AND json_extract(p.data,'$.type') = 'text'
    \\  AND json_extract(p.data,'$.text') IS NOT NULL
    \\GROUP BY m.id
    \\ORDER BY time
    \\
;

const zcode_sessions =
    \\SELECT id, COALESCE(title,'') AS title, time_created AS time, directory AS cwd,
    \\  COALESCE((
    \\    SELECT json_object(
    \\      'providerID', COALESCE(json_extract(m.data,'$.providerID'), json_extract(m.data,'$.model.providerID')),
    \\      'modelID', COALESCE(json_extract(m.data,'$.modelID'), json_extract(m.data,'$.model.modelID'))
    \\    )
    \\    FROM message m
    \\    WHERE m.session_id = session.id AND json_extract(m.data,'$.role') = 'assistant'
    \\    ORDER BY m.time_created, m.sequence
    \\    LIMIT 1
    \\  ), '') AS model,
    \\  COALESCE(time_archived,0) AS archived
    \\FROM session
    \\WHERE time_deleted IS NULL
    \\ORDER BY time_created DESC
    \\
;

// ZCode stores every prompt and answer as a message row plus typed parts.
// The database replaced the rollout JSONL files and holds the same sessions, so it is the only zcode source read here.
const zcode_messages =
    \\SELECT m.id AS id, m.time_created AS time, json_extract(m.data,'$.role') AS role,
    \\  COALESCE(json_extract(m.data,'$.providerID'), json_extract(m.data,'$.model.providerID')) AS provider,
    \\  COALESCE(json_extract(m.data,'$.modelID'), json_extract(m.data,'$.model.modelID')) AS model,
    \\  (SELECT group_concat(text, char(10)) FROM (
    \\     SELECT json_extract(p.data,'$.text') AS text
    \\     FROM part p
    \\     WHERE p.message_id = m.id AND json_extract(p.data,'$.type') = 'text'
    \\       AND json_extract(p.data,'$.text') IS NOT NULL
    \\     ORDER BY p.time_created, p.sequence
    \\   )) AS content,
    \\  EXISTS(SELECT 1 FROM part p3 WHERE p3.message_id = m.id
    \\         AND json_extract(p3.data,'$.type') IN ('tool','patch')) AS is_update
    \\FROM message m
    \\WHERE m.session_id = {s}
    \\  AND json_extract(m.data,'$.role') IN ('user','assistant')
    \\  AND EXISTS (SELECT 1 FROM part p WHERE p.message_id = m.id
    \\       AND json_extract(p.data,'$.type') = 'text'
    \\       AND COALESCE(json_extract(p.data,'$.text'),'') <> '')
    \\ORDER BY m.time_created, m.sequence
    \\
;

const anythingllm_sessions =
    \\SELECT t.id, COALESCE(t.name,'') AS title, MIN(c.createdAt) AS time,
    \\  COALESCE(w.name,'') AS cwd, '' AS model
    \\FROM workspace_threads t
    \\LEFT JOIN workspaces w ON w.id = t.workspace_id
    \\LEFT JOIN workspace_chats c ON c.thread_id = t.id
    \\GROUP BY t.id
    \\
;

const anythingllm_messages =
    // ai-sync stored prompt/response pairs in one chat row with separate created/lastUpdated timestamps. Order by row + role, not by timestamp, or all prompts sort before all answers.
    \\SELECT c.id AS ord, 0 AS role_order, c.createdAt AS time, 'user' AS role, c.prompt AS content, 0 AS is_update
    \\FROM workspace_chats c WHERE c.thread_id = {s} AND c.prompt IS NOT NULL
    \\UNION ALL
    \\SELECT c.id AS ord, 1 AS role_order, c.lastUpdatedAt AS time, 'assistant' AS role,
    \\  COALESCE(json_extract(c.response,'$.text'), c.response) AS content, 0 AS is_update
    \\FROM workspace_chats c WHERE c.thread_id = {s} AND c.response IS NOT NULL
    \\ORDER BY ord, role_order
    \\
;

const goose_sessions =
    \\SELECT id, COALESCE(name,'') AS title, created_at AS time,
    \\  COALESCE(working_dir,'') AS cwd, '' AS model FROM sessions
    \\
;

const goose_messages =
    \\SELECT COALESCE(NULLIF(m.message_id,''), CAST(m.id AS TEXT)) AS id,
    \\  m.created_timestamp AS time, m.role AS role,
    \\  (SELECT group_concat(json_extract(je.value,'$.text'), char(10))
    \\   FROM json_each(m.content_json) je
    \\   WHERE json_extract(je.value,'$.type') = 'text') AS content,
    \\  EXISTS(SELECT 1 FROM json_each(m.content_json) je2
    \\         WHERE json_extract(je2.value,'$.type') IN ('toolRequest','toolResponse')) AS is_update
    \\FROM messages m WHERE m.session_id = {s}
    \\
;

const crush_sessions =
    \\SELECT id, COALESCE(title,'') AS title, created_at AS time, '' AS cwd, '' AS model FROM sessions
    \\
;

const crush_messages =
    \\SELECT m.id AS id, m.created_at AS time, m.role AS role,
    \\  COALESCE(m.is_summary_message, 0) AS is_summary,
    \\  COALESCE(m.provider,'') AS provider,
    \\  COALESCE(m.model,'') AS model,
    \\  (SELECT group_concat(json_extract(je.value,'$.data.text'), char(10))
    \\   FROM json_each(m.parts) je
    \\   WHERE json_extract(je.value,'$.type') = 'text') AS content,
    \\  EXISTS(SELECT 1 FROM json_each(m.parts) je2
    \\         WHERE json_extract(je2.value,'$.type') IN ('tool_call','tool_result')) AS is_update
    \\FROM messages m WHERE m.session_id = {s}
    \\
;

const copilot_sessions =
    \\SELECT id, COALESCE(summary,'') AS title, created_at AS time,
    \\  COALESCE(cwd,'') AS cwd, COALESCE(agent_name,'') AS model FROM sessions
    \\
;

const copilot_messages =
    \\SELECT t.timestamp AS time, 'user' AS role, t.user_message AS content, 0 AS is_update
    \\FROM turns t WHERE t.session_id = {s} AND t.user_message IS NOT NULL
    \\UNION ALL
    \\SELECT t.timestamp AS time, 'assistant' AS role, t.assistant_response AS content, 0 AS is_update
    \\FROM turns t WHERE t.session_id = {s} AND t.assistant_response IS NOT NULL
    \\ORDER BY time
    \\
;

// Hermes keeps one canonical SQLite store at ~/.hermes/state.db. The sessions table carries the id/title/start/cwd/model/billing provider; the messages table carries the display text. Hermes timestamps are Unix seconds (REAL), so they are converted to ISO UTC here; model.stamp treats all-digit epoch values as seconds, but the explicit ISO form keeps the millisecond precision and the UTC offset unambiguous. Tool messages and tool-call-only assistant rows have empty display text and are excluded, matching the text-only transcript shape of the other stores.
const hermes_sessions =
    \\SELECT id,
    \\  COALESCE(title,'') AS title,
    \\  strftime('%Y-%m-%dT%H:%M:%fZ', started_at, 'unixepoch') AS time,
    \\  COALESCE(cwd,'') AS cwd,
    \\  COALESCE(billing_provider,'') AS provider,
    \\  model,
    \\  archived
    \\FROM sessions
    \\ORDER BY started_at DESC
    \\
;

const hermes_messages =
    \\SELECT CAST(m.id AS TEXT) AS id,
    \\  strftime('%Y-%m-%dT%H:%M:%fZ', m.timestamp, 'unixepoch') AS time,
    \\  m.role AS role,
    \\  COALESCE(m.content,'') AS content,
    \\  COALESCE((SELECT billing_provider FROM sessions s WHERE s.id = m.session_id),'') AS provider,
    \\  COALESCE((SELECT model FROM sessions s WHERE s.id = m.session_id),'') AS model, 0 AS is_update
    \\FROM messages m
    \\WHERE m.session_id = {s}
    \\  AND m._compressed_summary = 0
    \\  AND m.role IN ('user','assistant')
    \\  AND m.content IS NOT NULL
    \\  AND m.content != ''
    \\ORDER BY m.timestamp, m.id
    \\
;

pub const sql_specs = [_]SqlSpec{
    .{
        .harness = "opencode",
        .paths = &.{
            .{ .os = .macos, .location = .home, .relative = ".local/share/opencode/opencode.db" },
            .{ .os = .macos, .location = .data, .relative = "opencode/opencode.db" },
            .{ .os = .linux, .location = .data, .relative = "opencode/opencode.db" },
            .{ .os = .windows, .location = .home, .relative = ".local/share/opencode/opencode.db" },
        },
        .sessions_sql = opencode_sessions,
        .messages_sql = opencode_messages,
        .legacy_sessions_tables = &.{ "session", "part" },
        .legacy_sessions_sql = opencode_legacy_sessions,
        .legacy_messages_tables = &.{ "message", "part" },
        .legacy_messages_sql = opencode_legacy_messages,
    },
    .{
        .harness = "kilo",
        .paths = &.{
            .{ .os = .macos, .location = .home, .relative = ".local/share/kilo/kilo.db" },
            .{ .os = .macos, .location = .data, .relative = "kilo/kilo.db" },
            .{ .os = .linux, .location = .data, .relative = "kilo/kilo.db" },
            .{ .os = .windows, .location = .home, .relative = ".local/share/kilo/kilo.db" },
        },
        .sessions_sql = kilo_sessions,
        .messages_sql = kilo_messages,
    },
    .{
        .harness = "zcode",
        .paths = &.{.{ .location = .home, .relative = ".zcode/cli/db/db.sqlite" }},
        .sessions_sql = zcode_sessions,
        .messages_sql = zcode_messages,
    },
    .{
        .harness = "anythingllm",
        .paths = &.{
            .{ .os = .macos, .location = .data, .relative = "anythingllm-desktop/storage/anythingllm.db" },
            .{ .os = .linux, .location = .config, .relative = "anythingllm-desktop/storage/anythingllm.db" },
            .{ .os = .windows, .location = .app_data, .relative = "anythingllm-desktop/storage/anythingllm.db" },
        },
        .sessions_sql = anythingllm_sessions,
        .messages_sql = anythingllm_messages,
    },
    .{
        .harness = "goose",
        .paths = &.{
            .{ .os = .macos, .location = .home, .relative = ".local/share/goose/sessions/sessions.db" },
            .{ .os = .linux, .location = .data, .relative = "goose/sessions/sessions.db" },
            .{ .os = .windows, .location = .app_data, .relative = "Block/goose/data/sessions/sessions.db" },
            .{ .os = .windows, .location = .app_data, .relative = "Block/goose/sessions/sessions.db" },
        },
        .sessions_sql = goose_sessions,
        .messages_sql = goose_messages,
    },
    .{
        .harness = "crush",
        .paths = &.{},
        .sessions_sql = crush_sessions,
        .messages_sql = crush_messages,
        .discover_root = "Projects",
        .discover_suffix = ".crush/crush.db",
    },
    .{
        .harness = "copilot",
        .paths = &.{
            .{ .os = .macos, .location = .data, .relative = "Code/User/globalStorage/github.copilot-chat/session-store.db" },
            .{ .os = .linux, .location = .config, .relative = "Code/User/globalStorage/github.copilot-chat/session-store.db" },
            .{ .os = .windows, .location = .app_data, .relative = "Code/User/globalStorage/github.copilot-chat/session-store.db" },
        },
        .sessions_sql = copilot_sessions,
        .messages_sql = copilot_messages,
    },
    .{
        // Hermes keeps one canonical store at ~/.hermes/state.db; the default profile only.
        .harness = "hermes",
        .paths = &.{.{ .location = .home, .relative = ".hermes/state.db" }},
        .sessions_sql = hermes_sessions,
        .messages_sql = hermes_messages,
    },
};

pub const Stats = struct {
    scanned: usize = 0,
    exported: usize = 0,
    skipped: usize = 0,
    failed: usize = 0,
    attachments: usize = 0,
    temporary: usize = 0,
};

/// Narrow a collection to one session (for explicit session actions). An empty id or cwd means "don't filter on it"; both empty collects everything.
pub const Select = struct {
    id: []const u8 = "",
    cwd: []const u8 = "",
    /// Keep a selected session even when its transcript has no messages yet.
    include_empty: bool = false,
    /// Keep archived rows when the caller lists or inspects them explicitly.
    include_archived: bool = false,
};

fn pathEql(a: std.mem.Allocator, left: []const u8, right: []const u8) bool {
    return platform.pathEqual(a, platform.currentOs(), left, right);
}

/// Crush keeps a project-local database and no cwd column, so the project root is the directory above `.crush/`.
fn crushCwd(db: []const u8) []const u8 {
    const dir = std.fs.path.dirname(db) orelse return "";
    return std.fs.path.dirname(dir) orelse "";
}

fn matchesSelect(a: std.mem.Allocator, select: ?Select, id: []const u8, cwd: []const u8) bool {
    const sel = select orelse return true;
    if (sel.id.len > 0 and !std.mem.eql(u8, sel.id, id)) return false;
    if (sel.cwd.len > 0) {
        if (cwd.len == 0 or !pathEql(a, cwd, sel.cwd)) return false;
    }
    return true;
}

fn readBounded(a: std.mem.Allocator, io: std.Io, path: []const u8, limit: usize) ![]u8 {
    return std.Io.Dir.cwd().readFileAlloc(io, path, a, @fromBackingInt(@intCast(@as(u64, limit))));
}

fn parseJson(a: std.mem.Allocator, bytes: []const u8) ?std.json.Value {
    const parsed = std.json.parseFromSlice(std.json.Value, a, bytes, .{}) catch return null;
    return parsed.value;
}

fn sqlId(a: std.mem.Allocator, obj: std.json.ObjectMap) ?[]const u8 {
    if (model.jstr(obj, "id")) |v| return v;
    if (model.jint(obj, "id")) |n| return std.fmt.allocPrint(a, "{d}", .{n}) catch null;
    return null;
}

fn sqlQuote(a: std.mem.Allocator, raw: []const u8) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(a);
    try out.append(a, '\'');
    for (raw) |c| {
        if (c == '\'') try out.append(a, '\'');
        try out.append(a, c);
    }
    try out.append(a, '\'');
    return out.toOwnedSlice(a);
}

fn sqliteJson(a: std.mem.Allocator, io: std.Io, env: *const std.process.Environ.Map, db: []const u8, sql: []const u8) ![]u8 {
    const exe = (try tool.find(a, io, env, null, "sqlite3")) orelse return error.SqliteUnavailable;
    const db_z = try a.dupeSentinel(u8, db, 0);
    const sql_z = try a.dupeSentinel(u8, sql, 0);
    var argv = [_][]const u8{ exe, "-json", "-batch", db_z, sql_z };
    var child = std.process.spawn(io, .{
        .argv = &argv,
        .stdout = .pipe,
        .stderr = .ignore,
    }) catch |err| switch (err) {
        error.FileNotFound => return error.SqliteUnavailable,
        else => return error.SqliteSpawnFailed,
    };
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(a);
    var buf: [8192]u8 = undefined;
    var reader = child.stdout.?.reader(io, &buf);
    while (true) {
        var chunk: [8192]u8 = undefined;
        const n = reader.interface.readSliceShort(&chunk) catch break;
        if (n == 0) break;
        try out.appendSlice(a, chunk[0..n]);
    }
    const term = child.wait(io) catch return error.SqliteSpawnFailed;
    switch (term) {
        .exited => |code| if (code != 0) return error.SqliteError,
        else => return error.SqliteError,
    }
    return out.toOwnedSlice(a);
}

fn rowsOf(a: std.mem.Allocator, bytes: []const u8) []std.json.Value {
    const value = parseJson(a, bytes) orelse return &.{};
    if (value != .array) return &.{};
    return value.array.items;
}

fn titleFromMessages(a: std.mem.Allocator, messages: []const Message, fallback: []const u8) ![]const u8 {
    // Control preambles ("user input mode", "AGENTS.md instructions", context summaries) make terrible file names. Prefer the first genuine prompt.
    const noise = [_][]const u8{ "user input mode", "agents.md", "context summary", "<system", "<environment", "<context", "this is a tool result" };
    for (messages) |message| {
        if (!std.mem.eql(u8, message.role, "user")) continue;
        const first = message.content;
        const line_end = std.mem.indexOfScalar(u8, first, '\n') orelse first.len;
        const line = std.mem.trim(u8, first[0..line_end], " \t#*-_>");
        if (line.len == 0) continue;
        var skip = false;
        for (noise) |prefix| {
            if (std.ascii.startsWithIgnoreCase(line, prefix)) skip = true;
        }
        if (skip) continue;
        const end = @min(line.len, 40);
        return try a.dupe(u8, line[0..end]);
    }
    return try a.dupe(u8, fallback);
}

fn isSessionMeta(obj: std.json.ObjectMap) bool {
    if (model.nestedString(obj, "session_id") != null or model.nestedString(obj, "sessionId") != null) return true;
    if (model.jstr(obj, "type")) |kind| {
        if (std.mem.eql(u8, kind, "session_meta")) return true;
    }
    return false;
}

/// Fold a Freehand session config's transport + `api_base` onto the provider name its built-in service presets use.
/// `provider` there is a transport (`openai-responses` | `openai-chat` | `anthropic` | `copilot`), not the provider: the
/// preset endpoint host names the surface (an OpenRouter preset records `openai-chat` with an `openrouter.ai` base), so a
/// known preset host wins; otherwise the transport's own provider applies, and `openai-chat` with an unknown host names
/// none (the empty string leaves the identity unresolved in agent-detect recipe mode — never guessed).
/// The canonical agent id still comes from agent-detect; this only translates the store's own fields into its vocabulary.
fn freehandProviderId(provider_field: []const u8, api_base: []const u8) []const u8 {
    if (api_base.len > 0) {
        const hosts = [_][2][]const u8{
            .{ "openrouter.ai", "openrouter" },
            .{ "generativelanguage.googleapis.com", "google" },
            .{ "aiplatform.googleapis.com", "google-vertex" },
            .{ "amazonaws.com", "amazon-bedrock" },
            .{ ".ai.azure.com", "azure-foundry" },
            .{ "anthropic.com", "anthropic" },
            .{ "api.deepseek.com", "deepseek" },
            .{ "moonshot.ai", "moonshotai" },
            .{ "moonshot.cn", "moonshotai" },
            .{ "dashscope", "alibaba" },
            .{ "api.z.ai", "zai" },
            .{ "open.bigmodel.cn", "zai" },
            .{ "api.minimax.io", "minimax" },
            .{ "api.minimax.cn", "minimax" },
            .{ "api.x.ai", "xai" },
            .{ "api.groq.com", "groq" },
            .{ "api.mistral.ai", "mistral" },
            .{ "openai.com", "openai" },
        };
        for (hosts) |pair| {
            if (std.mem.indexOf(u8, api_base, pair[0]) != null) return pair[1];
        }
    }
    if (std.mem.eql(u8, provider_field, "anthropic")) return "anthropic";
    if (std.mem.eql(u8, provider_field, "openai-responses")) return "openai";
    if (std.mem.eql(u8, provider_field, "copilot")) return "github-copilot";
    return "";
}

/// Freehand keeps one directory per session under `~/.freehand/sessions/<id>/`: the transcript is `transcript.json`
/// (an `items` envelope the generic walk reaches via normalize), while identity lives in the siblings — `session.json`
/// (id/cwd/created) and `config.json` (model/transport/api_base). A `.trashed-at` marker file means the runtime deleted
/// the session from its listing, so the export skips it too.
const FreehandMeta = struct {
    trashed: bool = false,
    id: []const u8 = "",
    cwd: []const u8 = "",
    created: []const u8 = "",
    provider: []const u8 = "",
    model: []const u8 = "",
};

fn freehandMeta(a: std.mem.Allocator, io: std.Io, transcript_path: []const u8) FreehandMeta {
    var out = FreehandMeta{};
    const dir = std.fs.path.dirname(transcript_path) orelse return out;
    const marker = std.fmt.allocPrint(a, "{s}/.trashed-at", .{dir}) catch return out;
    if (std.Io.Dir.cwd().statFile(io, marker, .{})) |_| {
        out.trashed = true;
    } else |_| {}
    const session_path = std.fmt.allocPrint(a, "{s}/session.json", .{dir}) catch return out;
    if (readBounded(a, io, session_path, 1 << 20)) |bytes| {
        if (parseJson(a, bytes)) |value| {
            if (value == .object) {
                out.id = model.idOf(value.object);
                out.cwd = model.jstr(value.object, "cwd") orelse "";
                out.created = model.firstTime(value.object);
                if (out.created.len == 0) out.created = model.jstr(value.object, "created") orelse "";
            }
        }
    } else |_| {}
    const config_path = std.fmt.allocPrint(a, "{s}/config.json", .{dir}) catch return out;
    if (readBounded(a, io, config_path, 1 << 20)) |bytes| {
        if (parseJson(a, bytes)) |value| {
            if (value == .object) {
                const transport = model.jstr(value.object, "provider") orelse "";
                const api_base = model.jstr(value.object, "api_base") orelse "";
                out.provider = freehandProviderId(transport, api_base);
                const raw_model = model.jstr(value.object, "model") orelse "";
                // The copilot transport records its dynamic route as the generic `auto` selector; agent-detect folds that
                // spelling to its copilotfusion rule inside Copilot sessions, so translate it here for recipe resolution.
                out.model = if (std.mem.eql(u8, transport, "copilot") and std.mem.eql(u8, raw_model, "auto")) "copilotfusion" else raw_model;
            }
        }
    } else |_| {}
    return out;
}

fn collectFile(a: std.mem.Allocator, io: std.Io, spec: FileSpec, path: []const u8, out: *std.ArrayList(Session), stats: *Stats, select: ?Select) !void {
    stats.scanned += 1;
    var bytes = readBounded(a, io, path, 64 << 20) catch {
        stats.failed += 1;
        return;
    };
    if (std.mem.endsWith(u8, path, ".zstd")) {
        var input: std.Io.Reader = .fixed(bytes);
        var z = std.compress.zstd.Decompress.init(&input, &.{}, .{});
        bytes = z.reader.allocRemaining(a, .limited64(64 << 20)) catch {
            stats.failed += 1;
            return;
        };
    }
    var messages: std.ArrayList(Message) = .empty;
    var attachments: std.ArrayList(Attachment) = .empty;
    var meta: ?std.json.ObjectMap = null;
    var time_raw: []const u8 = "";
    // Last resort for stores without a timestamp field: the file's own mtime keeps each session on its own date instead of collapsing onto "now".
    if (std.Io.Dir.cwd().statFile(io, path, .{})) |st| {
        if (st.mtime.nanoseconds > 0) {
            time_raw = try std.fmt.allocPrint(a, "{d}", .{@divTrunc(st.mtime.nanoseconds, std.time.ns_per_ms)});
        }
    } else |_| {}

    const fh_meta = if (!spec.jsonl and std.mem.eql(u8, spec.harness, "freehand")) freehandMeta(a, io, path) else FreehandMeta{};
    if (fh_meta.trashed) {
        stats.skipped += 1;
        return;
    }

    if (spec.jsonl) {
        var lines = std.mem.splitScalar(u8, bytes, '\n');
        while (lines.next()) |line| {
            const trimmed = std.mem.trim(u8, line, " \r\t");
            if (trimmed.len == 0) continue;
            const value = parseJson(a, trimmed) orelse continue;
            if (value == .object) {
                if (time_raw.len == 0) time_raw = model.firstTime(value.object);
                // JSONL stores (codex, claude, ...) put the session id, cwd and model in a header record; capture the first one.
                if (meta == null and isSessionMeta(value.object)) meta = value.object;
            }
            try normalize.collectMessages(a, value, &messages, 0);
            try normalize.collectAttachments(a, value, &attachments, 0);
        }
    } else {
        const value = parseJson(a, bytes) orelse {
            stats.failed += 1;
            return;
        };
        if (value == .object) meta = value.object;
        try normalize.collectMessages(a, value, &messages, 0);
        try normalize.collectAttachments(a, value, &attachments, 0);
        if (meta) |obj| {
            const declared_time = model.firstTime(obj);
            if (declared_time.len > 0) time_raw = declared_time;
            if (fh_meta.created.len > 0) time_raw = fh_meta.created;
            if (model.jstr(obj, "messages_path")) |messages_path| {
                if (std.fs.path.isAbsolute(messages_path)) {
                    if (readBounded(a, io, messages_path, 64 << 20)) |mb| {
                        // Cline writes one pretty-printed JSON object here, not JSONL — parse the whole file in one go.
                        if (parseJson(a, mb)) |v| {
                            try normalize.collectMessages(a, v, &messages, 0);
                            try normalize.collectAttachments(a, v, &attachments, 0);
                        }
                    } else |_| {}
                }
            }
        }
    }

    if (messages.items.len == 0) {
        stats.skipped += 1;
        return;
    }
    const fallback = std.fs.path.stem(std.fs.path.basename(path));
    const declared_title = if (meta) |obj| model.titleOf(obj) else "";
    const session_id = if (fh_meta.id.len > 0) fh_meta.id else if (meta) |obj| model.idOf(obj) else "";
    const title = if (declared_title.len > 0)
        try a.dupe(u8, declared_title)
    else
        try titleFromMessages(a, messages.items, fallback);
    const provider = if (fh_meta.provider.len > 0)
        fh_meta.provider
    else if (meta) |obj|
        (model.nestedString(obj, "provider") orelse
            model.nestedString(obj, "model_provider") orelse
            model.nestedString(obj, "providerID") orelse "")
    else
        "";
    const model_name = if (fh_meta.model.len > 0)
        fh_meta.model
    else if (meta) |obj|
        (model.nestedString(obj, "model") orelse model.nestedString(obj, "modelID") orelse "")
    else
        "";
    const cwd = if (fh_meta.cwd.len > 0) fh_meta.cwd else if (meta) |obj| (model.nestedString(obj, "cwd") orelse "") else "";
    const final_id = try a.dupe(u8, if (session_id.len > 0) session_id else fallback);
    const final_cwd = try a.dupe(u8, cwd);
    if (!matchesSelect(a, select, final_id, final_cwd)) return;
    try out.append(a, .{
        .id = final_id,
        .harness = spec.harness,
        .title = try a.dupe(u8, title),
        .stamp = try model.stamp(a, io, time_raw),
        .provider = try a.dupe(u8, provider),
        .model = try a.dupe(u8, model_name),
        .cwd = final_cwd,
        .team = if (meta) |obj| (model.jstr(obj, "team_name") orelse "") else "",
        .source_path = try a.dupe(u8, path),
        .messages = try messages.toOwnedSlice(a),
        .attachments = try attachments.toOwnedSlice(a),
    });
    stats.attachments += attachments.items.len;
}

fn walkDir(a: std.mem.Allocator, io: std.Io, path: []const u8, spec: FileSpec, out: *std.ArrayList(Session), stats: *Stats, select: ?Select) void {
    var dir = std.Io.Dir.cwd().openDir(io, path, .{ .iterate = true }) catch return;
    defer dir.close(io);
    var it = dir.iterate();
    while (it.next(io) catch null) |entry| {
        const child = std.fmt.allocPrint(a, "{s}/{s}", .{ path, entry.name }) catch continue;
        switch (entry.kind) {
            .directory => {
                // Qwen stores each delegated agent under `subagents/<parent-session-id>/`; importing it would create a second file with the parent's session id.
                // The `chats/` file is the authoritative transcript.
                if (std.mem.eql(u8, spec.harness, "qwen") and std.mem.eql(u8, entry.name, "subagents")) continue;
                walkDir(a, io, child, spec, out, stats, select);
            },
            .file => {
                // Cline's `*.messages.json` is the message body of the companion session `*.json`; importing both duplicates it and loses the richer session metadata.
                if (std.mem.eql(u8, spec.harness, "cline") and
                    (std.mem.endsWith(u8, entry.name, ".messages.json") or std.mem.endsWith(u8, entry.name, ".compaction.json"))) continue;
                if (std.mem.endsWith(u8, entry.name, spec.suffix)) {
                    collectFile(a, io, spec, child, out, stats, select) catch {
                        stats.failed += 1;
                    };
                }
            },
            else => {},
        }
    }
}

pub fn collectFileSessions(a: std.mem.Allocator, io: std.Io, env: *const std.process.Environ.Map, out: *std.ArrayList(Session), stats: *Stats, only: []const u8, select: ?Select, tracker: ?*progress.Tracker) !void {
    const os = platform.currentOs();
    for (file_specs, 0..) |spec, si| {
        if (only.len > 0 and !std.mem.eql(u8, only, spec.harness)) continue;
        if (tracker) |t| try t.note(try std.fmt.allocPrint(a, "files:{s}", .{spec.harness}), si, file_specs.len);
        for (spec.paths) |path| {
            const root = try platform.resolveStorePath(a, env, os, path) orelse continue;
            walkDir(a, io, root, spec, out, stats, select);
        }
    }
}

fn tableNames(a: std.mem.Allocator, io: std.Io, env: *const std.process.Environ.Map, db: []const u8) ![]const []const u8 {
    const bytes = try sqliteJson(a, io, env, db, "SELECT name FROM sqlite_master WHERE type='table'");
    const rows = rowsOf(a, bytes);
    var names: std.ArrayList([]const u8) = .empty;
    for (rows) |row| {
        if (row != .object) continue;
        const name = model.jstr(row.object, "name") orelse continue;
        try names.append(a, try a.dupe(u8, name));
    }
    return names.toOwnedSlice(a);
}

fn hasAllTables(existing: []const []const u8, required: []const []const u8) bool {
    for (required) |want| {
        var found = false;
        for (existing) |got| {
            if (std.mem.eql(u8, got, want)) {
                found = true;
                break;
            }
        }
        if (!found) return false;
    }
    return true;
}

fn rowsForSession(a: std.mem.Allocator, io: std.Io, env: *const std.process.Environ.Map, spec: SqlSpec, db: []const u8, id: []const u8, legacy_messages: bool) ![]const std.json.Value {
    const quoted = try sqlQuote(a, id);
    if (spec.legacy_messages_sql.len == 0) {
        const sql = try std.mem.replaceOwned(u8, a, spec.messages_sql, "{s}", quoted);
        const bytes = try sqliteJson(a, io, env, db, sql);
        return rowsOf(a, bytes);
    }
    const current = try std.mem.replaceOwned(u8, a, spec.messages_sql, "{s}", quoted);
    const sql = if (legacy_messages) blk: {
        const legacy = try std.mem.replaceOwned(u8, a, spec.legacy_messages_sql, "{s}", quoted);
        break :blk try std.fmt.allocPrint(a, "SELECT * FROM (\n{s}\n)\nUNION ALL\nSELECT * FROM (\n{s}\n)\nORDER BY time", .{ current, legacy });
    } else try std.fmt.allocPrint(a, "{s}\nORDER BY time", .{current});
    const bytes = try sqliteJson(a, io, env, db, sql);
    return rowsOf(a, bytes);
}

fn walkDbs(a: std.mem.Allocator, io: std.Io, path: []const u8, suffix: []const u8, out: *std.ArrayList([]const u8)) void {
    var dir = std.Io.Dir.cwd().openDir(io, path, .{ .iterate = true }) catch return;
    defer dir.close(io);
    var it = dir.iterate();
    while (it.next(io) catch null) |entry| {
        const child = std.fmt.allocPrint(a, "{s}/{s}", .{ path, entry.name }) catch continue;
        switch (entry.kind) {
            .directory => walkDbs(a, io, child, suffix, out),
            .file => {
                if (std.mem.endsWith(u8, child, suffix)) out.append(a, child) catch {};
            },
            else => {},
        }
    }
}

pub fn collectSqlSessions(a: std.mem.Allocator, io: std.Io, env: *const std.process.Environ.Map, out: *std.ArrayList(Session), stats: *Stats, only: []const u8, select: ?Select, tracker: ?*progress.Tracker) !void {
    const os = platform.currentOs();
    for (sql_specs, 0..) |spec, si| {
        if (only.len > 0 and !std.mem.eql(u8, only, spec.harness)) continue;
        if (tracker) |t| try t.note(try std.fmt.allocPrint(a, "sql:{s}", .{spec.harness}), si, sql_specs.len);
        var dbs: std.ArrayList([]const u8) = .empty;
        if (spec.discover_root.len > 0) {
            const home = platform.homeDir(env, os) orelse continue;
            const root = try std.fs.path.join(a, &.{ home, spec.discover_root });
            walkDbs(a, io, root, spec.discover_suffix, &dbs);
        } else {
            var seen = std.StringHashMap(void).init(a);
            for (spec.paths) |path| {
                const db = try platform.resolveStorePath(a, env, os, path) orelse continue;
                if (seen.contains(db)) continue;
                try seen.put(db, {});
                try dbs.append(a, db);
            }
        }
        for (dbs.items) |db| {
            if (std.Io.Dir.cwd().statFile(io, db, .{})) |_| {} else |_| continue;
            var table_name_list: []const []const u8 = &.{};
            if (spec.legacy_sessions_sql.len > 0 or spec.legacy_messages_sql.len > 0) {
                table_name_list = tableNames(a, io, env, db) catch |err| {
                    if (err == error.SqliteUnavailable) return err;
                    stats.failed += 1;
                    continue;
                };
            }
            const legacy_sessions = spec.legacy_sessions_sql.len > 0 and hasAllTables(table_name_list, spec.legacy_sessions_tables);
            const legacy_messages = spec.legacy_messages_sql.len > 0 and hasAllTables(table_name_list, spec.legacy_messages_tables);
            const sessions_sql = if (legacy_sessions)
                try std.mem.concat(a, u8, &.{ spec.sessions_sql, "\nUNION ALL\n", spec.legacy_sessions_sql })
            else
                spec.sessions_sql;
            const bytes = sqliteJson(a, io, env, db, sessions_sql) catch |err| {
                if (err == error.SqliteUnavailable) return err;
                stats.failed += 1;
                continue;
            };
            const rows = rowsOf(a, bytes);
            for (rows, 0..) |row, ri| {
                if (tracker) |t| try t.tick(ri, rows.len);
                if (row != .object) continue;
                const obj = row.object;
                const id = sqlId(a, obj) orelse continue;
                const archived = (model.jint(obj, "archived") orelse 0) != 0;
                const selecting_id = if (select) |sel| sel.id.len > 0 else false;
                const include_archived = if (select) |sel| sel.include_archived else false;
                // Archived sessions stay out of discovery, but an explicit id or listing must still find them.
                if (archived and !selecting_id and !include_archived) continue;
                stats.scanned += 1;
                const row_cwd = model.jstr(obj, "cwd") orelse "";
                const session_cwd = if (row_cwd.len > 0 or !std.mem.eql(u8, spec.harness, "crush"))
                    row_cwd
                else
                    crushCwd(db);
                if (!matchesSelect(a, select, id, session_cwd)) continue;
                var messages: std.ArrayList(Message) = .empty;
                var attachments: std.ArrayList(Attachment) = .empty;
                const msg_rows = rowsForSession(a, io, env, spec, db, id, legacy_messages) catch {
                    stats.failed += 1;
                    continue;
                };
                for (msg_rows) |msg_row| {
                    if (msg_row != .object) continue;
                    const mo = msg_row.object;
                    const time = model.firstTime(mo);
                    if (mo.get("body")) |body| {
                        if (body == .string) {
                            if (parseJson(a, body.string)) |parsed| {
                                try normalize.collectMessages(a, parsed, &messages, 0);
                                try normalize.collectAttachments(a, parsed, &attachments, 0);
                            }
                        }
                    }
                    if (mo.get("content")) |content| {
                        if (content == .string and content.string.len > 0) {
                            const role = model.jstr(mo, "role") orelse "user";
                            const summary = (model.jint(mo, "is_summary") orelse 0) != 0;
                            try messages.append(a, .{
                                .id = model.nestedString(mo, "id") orelse "",
                                .kind = if (summary) .summary else .text,
                                .role = role,
                                .content = if (std.mem.eql(u8, role, "user")) try normalize.cleanUserText(a, content.string) else content.string,
                                .time = time,
                                .provider = model.nestedString(mo, "provider") orelse "",
                                .model = model.nestedString(mo, "model") orelse "",
                                .update = (model.jint(mo, "is_update") orelse 0) != 0,
                            });
                        }
                    }
                }
                if (messages.items.len == 0) {
                    const allow_empty = if (select) |sel| sel.include_empty else false;
                    if (!allow_empty) {
                        stats.skipped += 1;
                        continue;
                    }
                }
                const title = model.titleOf(obj);
                const final_title = if (title.len > 0) title else try titleFromMessages(a, messages.items, id);
                const provider = model.jstr(obj, "provider") orelse "";
                const model_name = model.jstr(obj, "model") orelse "";
                // Stores that carry an explicit provider column (Hermes' billing_provider) keep it even
                // when the model string also contains a vendor prefix; otherwise parse the usual pair.
                const pair: model.ModelPair = if (provider.len > 0)
                    .{ .provider = provider, .model = model_name }
                else
                    model.parseModelPair(a, model_name);
                try out.append(a, .{
                    .id = try a.dupe(u8, id),
                    .harness = spec.harness,
                    .title = try a.dupe(u8, final_title),
                    .stamp = try model.stamp(a, io, model.firstTime(obj)),
                    .provider = try a.dupe(u8, pair.provider),
                    .model = try a.dupe(u8, pair.model),
                    .cwd = try a.dupe(u8, session_cwd),
                    .archived = archived,
                    .source_path = try std.fmt.allocPrint(a, "{s}#{s}", .{ db, id }),
                    .messages = try messages.toOwnedSlice(a),
                    .attachments = try attachments.toOwnedSlice(a),
                });
                stats.attachments += attachments.items.len;
            }
        }
    }
}
