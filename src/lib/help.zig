// Unless explicitly acquired and licensed from Licensor under another
// license, the contents of this file are subject to the Reciprocal Public
// License ("RPL") Version 1.5, or subsequent versions as allowed by the RPL,
// and You may not copy or use this file in either source code or executable
// form, except in compliance with the terms and conditions of the RPL.
//
// All software distributed under the RPL is provided strictly on an "AS IS" basis, WITHOUT WARRANTY OF ANY KIND. See LICENSE.md (RPL-1.5).

const std = @import("std");

pub const usage =
    \\ABOUT:
    \\Archive AI harness chats to Markdown and JSON files, and print one session transcript.
    \\
    \\USAGE:
    \\`ai-export <action> [...arguments] [...options]`
    \\An action is required: `archive`, `session`, or `noise`.
    \\
    \\OPTIONS:
    \\--help | -h | help
    \\    Show this help information.
    \\--version | -V | version
    \\    Print the `ai-export` version.
    \\
    \\ACTIONS:
    \\& session [...harness]
    \\    Print one session transcript to STDOUT.
    \\    --session=<session-id>
    \\        Print this session. The default is the detected current session.
    \\    --cache=<path>
    \\        Use the local title and prune cache.
    \\    --[no-]titles
    \\        Generate heading titles with Desert Ant Title. The default is enabled.
    \\    --only-prompts
    \\        Print prompts only. Omit responses and summaries.
    \\    --unsafe
    \\        Skip secret and identity redaction.
    \\
    \\& archive [...output] [...harness]
    \\    Archive every discovered harness session to Markdown and JSON files.
    \\    --archive=...<path>
    \\        Ingest an external export. Repeat the option for more than one archive.
    \\    --kagi
    \\        Fetch Kagi Assistant chats. Requires `KAGI_SESSION`.
    \\    --kagi-share=<share-id>
    \\        Fetch one public Kagi share.
    \\    --include-temporary
    \\        Keep Kagi threads marked temporary. They are omitted by default.
    \\    --import-archives
    \\        Import every archive under `<output>/archives`. Opt-in.
    \\    --purge
    \\        Delete every generated harness directory and report, not only this run's.
    \\    --overwrite[=changed|yes|no] |  --[no-]overwrite
    \\        If omitted or `changed`, rewrite only when session data changed.
    \\        If disabled or `no`, never touch existing files.
    \\        If enabled or `yes`, regenerate every selected session.
    \\    --no-title-generation
    \\        Skip `fm respond` title summaries.
    \\    --include-noise
    \\        Keep agent-detect fixture-capture sessions.
    \\    --dry-run
    \\        Discover and report. Write nothing.
    \\
    \\& noise list [...output] [...harness] [...sources]
    \\    List `agent-detect` noise sessions in the selected sources.
    \\
    \\& noise delete [...output] [...harness] [...sources]
    \\    Delete noise sessions through each harness API or from the export.
    \\
    \\OUTPUT OPTIONS:
    \\--output=<dir>
    \\    Write generated files into this directory (default: `~/AI`).
    \\
    \\HARNESS OPTIONS:
    \\--harness=<harness>
    \\    Limit discovery, archive import, and Kagi to one harness.
    \\
    \\NOISE SOURCE OPTIONS:
    \\--from-harness
    \\    Include harness stores.
    \\--from-export
    \\    Include the export directory.
    \\
    \\EXIT STATUSES:
    \\[0]  success
    \\[1]  runtime failure
    \\[2]  usage error
    \\
    \\Full registry under `exit status registry` inside `DESIGN.md`
    \\
    \\EXAMPLES:
    \\`ai-export session`
    \\    Print the current session transcript.
    \\`ai-export session --cache="$HOME/.local/share/ai-export/cache/<plan-stem>.json"`
    \\    Print the current session with cached titles and prunes.
    \\`ai-export archive`
    \\    Archive every discovered harness session.
    \\`ai-export archive --harness=opencode`
    \\    Archive one harness.
    \\`ai-export noise list`
    \\    Review noise in both sources.
    \\`ai-export noise delete --from-harness`
    \\    Delete noise sessions through the harness APIs.
    \\
;

/// Append a usage error after the help text, under an `ERRORS:` heading.
pub fn withError(a: std.mem.Allocator, message: []const u8) ![]u8 {
    return std.fmt.allocPrint(a, "{s}\nERROR: {s}\n", .{ usage, message });
}
