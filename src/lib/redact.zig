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

const gitleaks_unavailable =
    "gitleaks is required to redact technical secrets from session output.\n" ++
    "Install it from https://github.com/gitleaks/gitleaks or pass --unsafe.\n";

const desertant_unavailable =
    "Desert Ant Redact is required to redact identity and financial data.\n" ++
    "Install it from https://desertant.com/models/redact/ or pass --unsafe.\n";

const config_toml =
    \\title = "ai-export technical secrets"
    \\[extend]
    \\useDefault = true
    \\
    \\[[rules]]
    \\id = "known-token"
    \\description = "Known provider token prefix"
    \\regex = '''(sk-(proj-|svcacct-|admin-)?[A-Za-z0-9_-]{20,}|sk-ant-[A-Za-z0-9_-]{20,}|gh[pousr]_[A-Za-z0-9]{20,}|github_pat_[A-Za-z0-9_]{20,}|glpat-[A-Za-z0-9_-]{20,}|xox[baprs]-[A-Za-z0-9-]{10,}|(sk|rk)_(live|test)_[A-Za-z0-9]{16,}|AKIA[0-9A-Z]{16}|ASIA[0-9A-Z]{16}|AIza[0-9A-Za-z_-]{35}|hf_[A-Za-z0-9]{20,}|npm_[A-Za-z0-9]{20,}|pypi-[A-Za-z0-9_-]{20,}|SG[.][A-Za-z0-9_-]{16,}[.][A-Za-z0-9_-]{16,})'''
    \\secretGroup = 1
    \\
    \\[[rules]]
    \\id = "generic-password"
    \\description = "Password or secret assignment"
    \\regex = '''(?i)(?:password|passwd|pwd|secret|token|api[_-]?key|access[_-]?key|private[_-]?key|client[_-]?secret|auth[_-]?token)[[:space:]]*[:=][[:space:]]*["']?([A-Za-z0-9._~+/=!@#$%^&*()-]{4,})'''
    \\secretGroup = 1
    \\
    \\[[rules]]
    \\id = "bearer-token"
    \\description = "Bearer token"
    \\regex = '''(?i)Bearer[[:space:]]+([A-Za-z0-9._~+/=-]{8,})'''
    \\secretGroup = 1
    \\
    \\[[rules]]
    \\id = "url-credentials"
    \\description = "Password in a connection URL"
    \\regex = '''://[^/[:space:]:@]+:([A-Za-z0-9._~+=-]+)@'''
    \\secretGroup = 1
    \\
    \\[[rules]]
    \\id = "jwt"
    \\description = "JSON Web Token"
    \\regex = '''(eyJ[A-Za-z0-9_-]+[.]eyJ[A-Za-z0-9_-]+[.][A-Za-z0-9_-]+)'''
    \\secretGroup = 1
;

/// These are the only Desert Ant Redact categories that remain masked. Every other Redact label is restored from the placeholder map after scanning.
const approved_labels = [_][]const u8{
    "CREDIT_CARD",
    "BANK_ACCOUNT",
    "PASSPORT",
    "GOVERNMENT_ID",
    "DRIVERS_LICENSE",
    "TAX_ID",
    "SSN",
};

const Finding = struct {
    rule: []const u8,
    match: []const u8,
    secret: []const u8,
};

/// Runs gitleaks for technical secrets, then Desert Ant Redact for approved identity/financial categories.
/// The gitleaks config is embedded and passed through `GITLEAKS_CONFIG_TOML`, so no external config file is required.
pub const Redactor = struct {
    a: std.mem.Allocator,
    io: std.Io,
    env: *const std.process.Environ.Map,
    gitleaks_exe: ?[]const u8 = null,
    desertant_exe: ?[]const u8 = null,
    child_env: ?std.process.Environ.Map = null,
    last_error: []const u8 = "",

    pub fn init(a: std.mem.Allocator, io: std.Io, env: *const std.process.Environ.Map) Redactor {
        return .{ .a = a, .io = io, .env = env };
    }

    pub fn apply(self: *Redactor, text: []const u8) ![]const u8 {
        self.last_error = "";
        const secrets_redacted = try self.redactSecrets(text);
        return try self.redactIdentity(secrets_redacted);
    }

    fn ensureChildEnv(self: *Redactor) !*const std.process.Environ.Map {
        if (self.child_env) |*map| return map;
        var map = try self.env.clone(self.a);
        try map.put("GITLEAKS_CONFIG_TOML", config_toml);
        self.child_env = map;
        return if (self.child_env) |*stored| stored else unreachable;
    }

    fn redactSecrets(self: *Redactor, text: []const u8) ![]const u8 {
        const child_env = try self.ensureChildEnv();
        if (self.gitleaks_exe) |cached| {
            if (try self.scanSecrets(cached, child_env, text)) |findings| return try redactFindings(self.a, text, findings);
        }
        const exe = (try tool.find(self.a, self.io, self.env, "GITLEAKS", "gitleaks")) orelse {
            self.last_error = gitleaks_unavailable;
            return error.RedactUnavailable;
        };
        if (self.gitleaks_exe == null or !std.mem.eql(u8, self.gitleaks_exe.?, exe)) {
            if (try self.scanSecrets(exe, child_env, text)) |findings| {
                self.gitleaks_exe = exe;
                return try redactFindings(self.a, text, findings);
            }
        }
        self.last_error = gitleaks_unavailable;
        return error.RedactUnavailable;
    }

    fn scanSecrets(self: *Redactor, exe: []const u8, child_env: *const std.process.Environ.Map, text: []const u8) !?[]Finding {
        const argv = [_][]const u8{
            exe,
            "stdin",
            "--no-banner",
            "--log-level",
            "error",
            "--exit-code",
            "0",
            "--report-format",
            "json",
            "--report-path",
            "-",
        };
        const result = exec.runWithEnv(self.a, self.io, &argv, text, child_env) catch |err| switch (err) {
            error.FileNotFound => return null,
            else => return err,
        };
        if (result.code != 0) {
            self.last_error = std.fmt.allocPrint(self.a, "gitleaks failed ({s}): {s}\n", .{
                exe,
                std.mem.trim(u8, result.stderr, " \t\r\n"),
            }) catch "gitleaks failed\n";
            return error.RedactFailed;
        }
        const parsed = std.json.parseFromSlice(std.json.Value, self.a, result.stdout, .{}) catch {
            self.last_error = "gitleaks returned invalid JSON\n";
            return error.RedactFailed;
        };
        if (parsed.value != .array) {
            self.last_error = "gitleaks returned an unexpected JSON value\n";
            return error.RedactFailed;
        }
        var findings: std.ArrayList(Finding) = .empty;
        for (parsed.value.array.items) |item| {
            if (item != .object) continue;
            const rule = model.jstr(item.object, "RuleID") orelse "secret";
            const match = model.jstr(item.object, "Match") orelse continue;
            const secret = model.jstr(item.object, "Secret") orelse continue;
            if (match.len == 0 or secret.len == 0) continue;
            findings.append(self.a, .{ .rule = rule, .match = match, .secret = secret }) catch return error.OutOfMemory;
        }
        return findings.toOwnedSlice(self.a) catch return error.OutOfMemory;
    }

    fn hasSeparator(name: []const u8) bool {
        return std.mem.indexOfAny(u8, name, "/\\") != null;
    }

    /// The LiteRT Redact bridge is an alternative to the Desert Ant CLI on Windows. It uses the same official model files and emits the same JSON shape.
    fn findBridge(self: *Redactor) !?[]const u8 {
        if (platform.currentOs() != .windows) return null;
        if (self.env.get("AI_EXPORT_REDACT")) |value_raw| {
            const value = std.mem.trim(u8, value_raw, " \t\r\n");
            if (value.len > 0) {
                if (hasSeparator(value)) {
                    if (std.Io.Dir.cwd().statFile(self.io, value, .{})) |_| {
                        return try self.a.dupe(u8, value);
                    } else |_| {}
                } else if (try tool.find(self.a, self.io, self.env, null, value)) |found| {
                    return found;
                }
            }
        }
        const candidates = [_][]const u8{ "scripts/redact-session.cmd", "redact-session.cmd" };
        for (candidates) |candidate| {
            if (std.Io.Dir.cwd().statFile(self.io, candidate, .{})) |_| {
                return try self.a.dupe(u8, candidate);
            } else |_| {}
        }
        return null;
    }

    fn redactIdentity(self: *Redactor, text: []const u8) ![]const u8 {
        // An explicit AI_EXPORT_REDACT wins. Otherwise the official CLI is preferred, and the LiteRT bridge is the fallback.
        const explicit_bridge = self.env.get("AI_EXPORT_REDACT") != null;
        if (explicit_bridge) {
            if (try self.findBridge()) |bridge| {
                if (try self.runDesertant(bridge, text)) |value| return value;
            }
        }
        if (self.desertant_exe) |cached| {
            if (try self.runDesertant(cached, text)) |value| return value;
        }
        const names = [_][]const u8{ "desertant", "da" };
        for (names) |name| {
            const exe = (try tool.find(self.a, self.io, self.env, "DESERTANT", name)) orelse continue;
            if (self.desertant_exe) |cached| {
                if (std.mem.eql(u8, cached, exe)) continue;
            }
            if (try self.runDesertant(exe, text)) |value| {
                self.desertant_exe = exe;
                return value;
            }
        }
        if (!explicit_bridge) {
            if (try self.findBridge()) |bridge| {
                if (try self.runDesertant(bridge, text)) |value| return value;
            }
        }
        self.last_error = desertant_unavailable;
        return error.RedactUnavailable;
    }

    /// `null` means "not found on this candidate"; a real failure returns an error.
    fn runDesertant(self: *Redactor, exe: []const u8, text: []const u8) !?[]const u8 {
        const args = [_][]const u8{ "redact", "--json" };
        const argv = try tool.commandArgv(self.a, self.env, exe, &args);
        const result = exec.run(self.a, self.io, argv, text) catch |err| switch (err) {
            error.FileNotFound => return null,
            else => return err,
        };
        if (result.code != 0) {
            self.last_error = std.fmt.allocPrint(self.a, "desertant redact failed ({s}): {s}\n", .{
                exe,
                std.mem.trim(u8, result.stderr, " \t\r\n"),
            }) catch "desertant redact failed\n";
            return error.RedactFailed;
        }
        const parsed = std.json.parseFromSlice(std.json.Value, self.a, result.stdout, .{}) catch {
            self.last_error = "desertant redact returned invalid JSON\n";
            return error.RedactFailed;
        };
        if (parsed.value != .object) {
            self.last_error = "desertant redact returned an unexpected JSON value\n";
            return error.RedactFailed;
        }
        const redacted = model.jstr(parsed.value.object, "redacted") orelse {
            self.last_error = "desertant redact returned no redacted text\n";
            return error.RedactFailed;
        };
        const items = parsed.value.object.get("items") orelse {
            self.last_error = "desertant redact returned no placeholder map\n";
            return error.RedactFailed;
        };
        if (items != .array) {
            self.last_error = "desertant redact returned an unexpected placeholder map\n";
            return error.RedactFailed;
        }
        return try restoreUnapproved(self.a, redacted, items);
    }

    fn redactFindings(a: std.mem.Allocator, text: []const u8, findings: []const Finding) ![]const u8 {
        var out = try a.dupe(u8, text);
        for (findings) |finding| {
            if (looksLikePlaceholder(a, finding.secret)) continue;
            const placeholder = try std.fmt.allocPrint(a, "[REDACTED:{s}]", .{finding.rule});
            const redacted_match = if (std.mem.eql(u8, finding.match, finding.secret))
                placeholder
            else
                try std.mem.replaceOwned(u8, a, finding.match, finding.secret, placeholder);
            out = try std.mem.replaceOwned(u8, a, out, finding.match, redacted_match);
        }
        return out;
    }

    fn restoreUnapproved(a: std.mem.Allocator, redacted: []const u8, items: std.json.Value) ![]const u8 {
        var out = try a.dupe(u8, redacted);
        for (items.array.items) |item| {
            if (item != .object) continue;
            const label = model.jstr(item.object, "label") orelse continue;
            const original = model.jstr(item.object, "original") orelse continue;
            if (keepApproved(label, original)) continue;
            const placeholder = model.jstr(item.object, "placeholder") orelse continue;
            if (placeholder.len == 0) continue;
            out = try std.mem.replaceOwned(u8, a, out, placeholder, original);
        }
        return out;
    }

    fn isApproved(label: []const u8) bool {
        for (approved_labels) |candidate| if (std.mem.eql(u8, candidate, label)) return true;
        return false;
    }

    fn keepApproved(label: []const u8, original: []const u8) bool {
        if (!isApproved(label)) return false;
        // Avoid known false positives on long plan ids while keeping the approved categories masked when they have their real shape.
        if (std.mem.eql(u8, label, "SSN")) return looksLikeNumericId(original, 9, 9);
        if (std.mem.eql(u8, label, "ROUTING_NUMBER")) return looksLikeNumericId(original, 9, 9);
        if (std.mem.eql(u8, label, "CREDIT_CARD")) return looksLikeNumericId(original, 12, 19);
        if (std.mem.eql(u8, label, "BANK_ACCOUNT")) return looksLikeNumericId(original, 4, 34);
        if (std.mem.eql(u8, label, "TAX_ID")) return looksLikeNumericId(original, 8, 20);
        if (std.mem.eql(u8, label, "PASSPORT")) return looksLikeDocumentId(original, 6, 12, false);
        if (std.mem.eql(u8, label, "DRIVERS_LICENSE")) return looksLikeDocumentId(original, 5, 20, true);
        if (std.mem.eql(u8, label, "GOVERNMENT_ID")) return looksLikeDocumentId(original, 5, 20, true);
        return true;
    }

    fn looksLikeNumericId(original: []const u8, min_digits: usize, max_digits: usize) bool {
        var digits: usize = 0;
        for (original) |c| {
            if (std.ascii.isDigit(c)) {
                digits += 1;
            } else if (c != '-' and c != ' ') {
                return false;
            }
        }
        return digits >= min_digits and digits <= max_digits;
    }

    fn looksLikeDocumentId(original: []const u8, min_len: usize, max_len: usize, allow_separators: bool) bool {
        if (original.len < min_len or original.len > max_len) return false;
        for (original) |c| {
            if (std.ascii.isAlphanumeric(c)) continue;
            if (allow_separators and (c == '-' or c == ' ')) continue;
            return false;
        }
        return true;
    }

    fn looksLikePlaceholder(a: std.mem.Allocator, secret: []const u8) bool {
        const trimmed = std.mem.trim(u8, secret, " \t\r\n");
        if (trimmed.len < 4) return true;
        if (trimmed[0] == '<' or trimmed[0] == '$' or trimmed[0] == '%' or trimmed[0] == '{') return true;
        const lower = std.ascii.allocLowerString(a, trimmed) catch return false;
        const markers = [_][]const u8{ "example", "redacted", "your-", "your_", "placeholder", "***", "...", "xxxx" };
        for (markers) |marker| if (std.mem.indexOf(u8, lower, marker) != null) return true;
        return false;
    }

    fn filterThunk(ctx: *anyopaque, text: []const u8) anyerror![]const u8 {
        const self: *Redactor = @ptrCast(@alignCast(ctx));
        return self.apply(text);
    }

    pub fn bodyFilter(self: *Redactor) render.BodyFilter {
        return .{ .ctx = self, .filter_fn = filterThunk };
    }
};

test "redactFindings replaces only the secret portion and skips placeholders" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const findings = [_]Finding{
        .{ .rule = "generic-api-key", .match = "OPENAI_API_KEY=sk-proj-1234567890", .secret = "sk-proj-1234567890" },
        .{ .rule = "generic-password", .match = "API_KEY=<your-key>", .secret = "<your-key>" },
    };
    const out = try Redactor.redactFindings(a, "OPENAI_API_KEY=sk-proj-1234567890 and API_KEY=<your-key>", &findings);
    try std.testing.expectEqualStrings("OPENAI_API_KEY=[REDACTED:generic-api-key] and API_KEY=<your-key>", out);
}

test "restoreUnapproved keeps approved labels and restores the rest" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const items_text =
        \\{"items":[
        \\  {"label":"GIVEN_NAME","original":"Alice","placeholder":"[GIVEN_NAME_1]"},
        \\  {"label":"EMAIL","original":"alice@example.com","placeholder":"[EMAIL_1]"},
        \\  {"label":"CREDIT_CARD","original":"4111111111111111","placeholder":"[CREDIT_CARD_1]"},
        \\  {"label":"SSN","original":"123-45-6789","placeholder":"[SSN_1]"},
        \\  {"label":"SSN","original":"1795910852261-identify-trailer-all","placeholder":"[SSN_2]"},
        \\  {"label":"TAX_ID","original":"12-3456789","placeholder":"[TAX_ID_1]"},
        \\  {"label":"TAX_ID","original":"1795906626356-ai-export-session-command","placeholder":"[TAX_ID_2]"}
        \\]}
    ;
    const parsed = try std.json.parseFromSlice(std.json.Value, a, items_text, .{});
    const items = parsed.value.object.get("items").?;
    const out = try Redactor.restoreUnapproved(a, "[GIVEN_NAME_1] [EMAIL_1] [CREDIT_CARD_1] [SSN_1] [SSN_2] [TAX_ID_1] [TAX_ID_2]", items);
    try std.testing.expectEqualStrings("Alice alice@example.com [CREDIT_CARD_1] [SSN_1] 1795910852261-identify-trailer-all [TAX_ID_1] 1795906626356-ai-export-session-command", out);
}

test "missing gitleaks fails closed instead of returning the input" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var env = std.process.Environ.Map.init(a);
    try env.put("PATH", "/nonexistent");
    var redactor = Redactor.init(a, std.testing.io, &env);
    try std.testing.expectError(error.RedactUnavailable, redactor.apply("secret"));
}
