// Unless explicitly acquired and licensed from Licensor under another
// license, the contents of this file are subject to the Reciprocal Public
// License ("RPL") Version 1.5, or subsequent versions as allowed by the RPL,
// and You may not copy or use it in either source code or executable
// form, except in compliance with the terms and conditions of the RPL.
//
// All software distributed under the RPL is provided strictly on an "AS IS" basis, WITHOUT WARRANTY OF ANY KIND. See LICENSE.md (RPL-1.5).

const std = @import("std");

pub const usage =
    \\ABOUT:
    \\Archive AI harness chats to Markdown and JSON files, maintain plan companions, and inspect sessions.
    \\
    \\USAGE:
    \\`ai-export <action> [...arguments] [...options]`
    \\An action is required: `companion`, `view`, `inspect`, `archive`, `session`, or `noise`.
    \\
    \\OPTIONS:
    \\--help | -h | help
    \\    Show this help information.
    \\--version | -V | version
    \\    Print the `ai-export` version.
    \\--[no-]inherit
    \\    If omitted or enabled, inherit the current session.
    \\    If disabled, do not inherit the current session; useful for surgical and prune-only updates.
    \\    ! Applies to companion, view, and inspect.
    \\
    \\ACTIONS:
    \\& companion <path> [...arguments]
    \\    Create or update a plan companion (`.companion.md`, or legacy `.session.md`).
    \\    --session=...[<harness-id>/]<session-id>
    \\        Add or target this session.
    \\        ! Unless <inherit> is disabled, then non-pruned messages will be added.
    \\    --message=...[[<harness-id>/]<session-id>/]<message-id>
    \\        Add this message.
    \\    --prune=...[[<harness-id>/]<session-id>/]<message-id>
    \\        Add a message to the local prune cache and remove it from the companion.
    \\    --unprune=...[[<harness-id>/]<session-id>/]<message-id>
    \\        Remove a message from the local prune cache.
    \\    --reason=<text>
    \\        Store a reason with this invocation's prunes.
    \\    --prunes
    \\        List the local prune cache as JSONL and exit.
    \\    --json[=all|changes]
    \\        Write the companion, then emit its JSONL representation.
    \\        `changes` emits only `added` and `pruned` states.
    \\    --json --dry-run
    \\        Emit the JSONL representation without writing.
    \\    --dry-run
    \\        Print the projected Markdown companion without writing.
    \\    --no-titles
    \\        Do not generate missing titles.
    \\
    \\& view [...arguments]
    \\    Print session transcripts, or selected messages, to STDOUT.
    \\    --session=...[<harness-id>/]<session-id>
    \\        Print this session.
    \\        ! Unless <inherit> is disabled, then messages from the detected current session are printed.
    \\    --message=...[[<harness-id>/]<session-id>/]<message-id>
    \\        Print this message.
    \\    --only=<prompt[s]|response[s]>
    \\        Keep prompts or responses only.
    \\    --only-prompts
    \\        Alias for `--only=prompts`.
    \\    --json
    \\        Emit JSONL instead of Markdown.
    \\    --title
    \\        Generate heading titles. No cache.
    \\    --redact
    \\        Redact secrets and identity data. No cache.
    \\
    \\& inspect [...arguments]
    \\    Print raw harness JSONL for sessions or selected messages.
    \\    --session=...[<harness-id>/]<session-id>
    \\        Inspect this session.
    \\        ! Unless <inherit> is disabled, then messages from the detected current session are inspected.
    \\    --message=...[[<harness-id>/]<session-id>/]<message-id>
    \\        Inspect this message.
    \\    --only=<prompt[s]|response[s]>
    \\        Keep prompts or responses only.
    \\    --only-prompts
    \\        Alias for `--only=prompts`.
    \\    --only-raw
    \\        Emit only the bare store payloads, without wrappers.
    \\
    \\& archive [...output] [...harness] [...arguments]
    \\    Archive every discovered harness session to Markdown and JSON files.
    \\    --archive=...<path>
    \\        Ingest an external export. Repeat the option for more than one archive.
    \\    --kagi
    \\        Fetch Kagi Assistant chats. Requires `KAGI_SESSION`.
    \\    --kagi-share=...<share-id>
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
    \\& session all|archived|unarchived|pinned|unpinned|archive|unarchive|pin|unpin|delete [...arguments]
    \\    List, archive, unarchive, pin, unpin, or delete sessions.
    \\    ! Listings emit JSONL objects with only `harness` and `session`.
    \\    --session=...[<harness-id>/]<session-id>
    \\        Target this session. Repeatable; positional selectors are also accepted.
    \\    --stdin
    \\        Read JSONL objects with `harness` and `session` fields.
    \\    --harness=<harness>
    \\        Select every session in this harness when no selector or stdin is given.
    \\    --no-inherit
    \\        Do not use the detected current harness when no session is selected.
    \\    --dry-run
    \\        Report without changing the harness or the pin store.
    \\    --[no-]tui
    \\        Update the OpenCode TUI pin file. Pin has no other target yet.
    \\    ! archive and unarchive use the OpenCode API; pin and unpin use the OpenCode TUI state file; delete uses each harness API.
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
    \\    Limit archive discovery, archive import, Kagi, or a session action to one harness.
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
    \\`ai-export companion .plans/<plan>.companion.md`
    \\    Add the current session and hydrate the companion.
    \\`ai-export view --json`
    \\    Print the current session as JSONL.
    \\`ai-export inspect --session=opencode/ses_...`
    \\    Print the raw session and message records.
    \\`ai-export archive`
    \\    Archive every discovered harness session.
    \\`ai-export archive --harness=opencode`
    \\    Archive one harness.
    \\`ai-export session unpinned --harness=opencode`
    \\    List every unpinned OpenCode session as JSONL.
    \\`ai-export session unpinned --harness=opencode | ai-export session archive --stdin`
    \\    Archive every unpinned OpenCode session.
    \\`ai-export session archive opencode/ses_...`
    \\    Archive one OpenCode session.
    \\`ai-export session pin --session=ses_...`
    \\    Pin one session in the OpenCode TUI.
    \\`ai-export session delete opencode/ses_...`
    \\    Delete one session through the OpenCode CLI.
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
