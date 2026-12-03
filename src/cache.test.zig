// Unless explicitly acquired and licensed from Licensor under another
// license, the contents of this file are subject to the Reciprocal Public
// License ("RPL") Version 1.5, or subsequent versions as allowed by the RPL,
// and You may not copy or use this file in either source code or executable
// form, except in compliance with the terms and conditions of the RPL.
//
// All software distributed under the RPL is provided strictly on an "AS IS" basis, WITHOUT WARRANTY OF ANY KIND. See LICENSE.md (RPL-1.5).

const std = @import("std");
const testing = std.testing;
const cache_mod = @import("lib/cache.zig");

test "cache parses titles and prunes tuples" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const text =
        \\{
        \\  "titles": [["opencode", "ses_1", "msg_1", "Parser classification"]],
        \\  "prunes": [["opencode", "ses_1", "msg_2", "unrelated to this plan"]]
        \\}
    ;
    const cache = try cache_mod.parse(a, text);
    try testing.expectEqual(@as(usize, 1), cache.titles.items.len);
    try testing.expectEqual(@as(usize, 1), cache.prunes.items.len);
    try testing.expectEqualStrings("Parser classification", cache.titleFor("opencode", "ses_1", "msg_1").?);
    try testing.expect(cache.titleFor("opencode", "ses_1", "msg_2") == null);
    try testing.expect(cache.containsPrune("opencode", "ses_1", "msg_2"));
    try testing.expect(!cache.containsPrune("opencode", "ses_1", "msg_1"));
    try testing.expectEqualStrings("unrelated to this plan", cache.prunes.items[0].reason);
}

test "cache accepts missing or empty sections" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const empty = try cache_mod.parse(a, "{}");
    try testing.expectEqual(@as(usize, 0), empty.titles.items.len);
    try testing.expectEqual(@as(usize, 0), empty.prunes.items.len);
    const sections = try cache_mod.parse(a, "{\"titles\":[],\"prunes\":[]}");
    try testing.expectEqual(@as(usize, 0), sections.titles.items.len);
}

test "cache rejects malformed input" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try testing.expectError(error.InvalidCache, cache_mod.parse(a, "[]"));
    try testing.expectError(error.InvalidCache, cache_mod.parse(a, "{\"titles\":{}}"));
    try testing.expectError(error.InvalidCache, cache_mod.parse(a, "{\"titles\":[[\"opencode\",\"ses_1\",\"msg_1\"]]}"));
    try testing.expectError(error.InvalidCache, cache_mod.parse(a, "{\"prunes\":[[\"opencode\",\"ses_1\",\"msg_1\"]]}"));
    try testing.expectError(error.InvalidCache, cache_mod.parse(a, "{\"titles\":[[1,\"ses_1\",\"msg_1\",\"title\"]]}"));
    try testing.expectError(error.InvalidCache, cache_mod.parse(a, "{\"titles\":[[\"\",\"ses_1\",\"msg_1\",\"title\"]]}"));
    try testing.expectError(error.InvalidCache, cache_mod.parse(a, "{\"titles\":[[\"opencode\",\"ses_1\",\"msg_1\",\"\"]]}"));
    try testing.expectError(error.InvalidCache, cache_mod.parse(a, "not json"));
}

test "cache adds each title once" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var cache = cache_mod.Cache{};
    try cache.putTitle(a, "opencode", "ses_1", "msg_1", "First title");
    try cache.putTitle(a, "opencode", "ses_1", "msg_1", "Ignored replacement");
    try testing.expectEqual(@as(usize, 1), cache.titles.items.len);
    try testing.expectEqualStrings("First title", cache.titleFor("opencode", "ses_1", "msg_1").?);
}
