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
    \\    If omitted or enabled, inherit the current session or harness.
    \\    If disabled, do not inherit the current session or harness; useful for surgical and prune-only updates.
    \\    ! Applies to companion, view, inspect, and session.
    \\--[no-]updates
    \\    If omitted or disabled, drop intermediate progress turns and error messages.
    \\    If enabled, include them as `# update` entries.
    \\    ! Applies to companion, view, and archive.
    \\--[no-]contexts
    \\    If omitted or disabled, drop harness-injected context envelopes.
    \\    If enabled, include them as `# context` entries.
    \\    ! Applies to companion, view, and archive.
    \\--[no-]responses
    \\    If omitted or enabled, include assistant responses.
    \\    If disabled, drop assistant responses.
    \\    ! Applies to companion, view, and archive.
    \\--[no-]prompts
    \\    If omitted or enabled, include user prompts.
    \\    If disabled, drop user prompts.
    \\    ! Applies to companion, view, and archive.
    \\--only=<prompt[s]|response[s]|update[s]|context[s]>
    \\    Keep prompts, responses, updates or contexts only.
    \\    ! Cannot be used with <updates>, <contexts>, <responses>, <prompts>.
    \\--[no-]titles
    \\    If omitted or enabled, generate entry and session titles when Desert Ant Title is available.
    \\    If disabled, leave headings untitled and keep source session titles.
    \\    ! Applies to companion, view, and archive.
    \\--[no-]dry | --dry-run
    \\    If omitted or disabled, write generated files.
    \\    If enabled, report without writing.
    \\    ! Applies to all actions.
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
    \\    --json --dry
    \\        Emit the JSONL representation without writing.

    \\
    \\& view [...arguments]
    \\    Print session transcripts, or selected messages, to STDOUT.
    \\    --session=...[<harness-id>/]<session-id>
    \\        Print this session.
    \\        ! Unless <inherit> is disabled, then messages from the detected current session are printed.
    \\    --message=...[[<harness-id>/]<session-id>/]<message-id>
    \\        Print this message.

    \\    --json
    \\        Emit JSONL instead of Markdown.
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
    \\    --[no-]raw
    \\        If omitted or disabled, wrap raw records with metadata.
    \\        If enabled, emit only the bare store payloads.
    \\
    \\& archive [...output] [...harness] [...arguments]
    \\    Archive every discovered harness session to Markdown and JSON files.
    \\    --archive=...<path>
    \\        Ingest an external export. Repeat the option for more than one archive.
    \\    --kagi
    \\        Fetch Kagi Assistant chats. Requires `KAGI_SESSION`.
    \\    --kagi-share=...<share-id>
    \\        Fetch one public Kagi share.
    \\    --[no-]temporary
    \\        If omitted or disabled, skip Kagi threads marked temporary.
    \\        If enabled, keep them.
    \\    --[no-]noise
    \\        If omitted or disabled, filter agent-detect fixture-capture sessions.
    \\        If enabled, keep them.
    \\    --[no-]archives
    \\        If omitted or enabled, import every archive under `<output>/archives` alongside live stores.
    \\        If disabled, read only live harness stores.
    \\    --overwrite[=changed|yes|no|purge] | --[no-]overwrite
    \\        If omitted or `changed`, rewrite only when session data changed.
    \\        If disabled or `no`, never touch existing files.
    \\        If enabled or `yes`, regenerate every selected session.
    \\        If `purge`, delete every generated directory and report before writing, not only this run's.
    \\
    \\& session all|closed|unclosed|pinned|unpinned|close|unclose|pin|unpin|delete [...arguments]
    \\    List, close, unclose, pin, unpin, or delete sessions.
    \\    Outputs JSONL objects with only `harness` and `session`.
    \\    ! `close` and `unclose` manage OpenCode Desktop session tabs (and clear Desktop Hide on unclose); `pin` and `unpin` use the OpenCode TUI state file; `delete` uses each harness API.
    \\    ! Quit OpenCode Desktop before `close` or `unclose`; the running app holds its desktop database lock.
    \\    --session=...[<harness-id>/]<session-id>
    \\        Target this session. Repeatable; positional selectors are also accepted.
    \\    --harness=<harness>
    \\        Select every session in this harness when no selector or stdin is given.
    \\    --stdin
    \\        Read JSONL objects with `harness` and `session` fields.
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
    \\`ai-export session unpinned --harness=opencode | ai-export session close --stdin`
    \\    Close every unpinned OpenCode session's Desktop tab.
    \\`ai-export session close opencode/ses_...`
    \\    Close one OpenCode session's Desktop tab.
    \\`ai-export session closed --harness=opencode | ai-export session unclose --stdin`
    \\    Unclose (and unhide) every closed OpenCode session.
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
