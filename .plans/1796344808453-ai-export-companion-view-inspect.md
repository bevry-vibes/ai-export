# ai-export companion, view, and inspect

* Assisted-by: OpenCode · DeepSeek V4.1 Flash <opencode-opencodego-deepseekv41flash@local>
* Companion: [1796344808453-ai-export-companion-view-inspect.companion.md](1796344808453-ai-export-companion-view-inspect.companion.md)

Status: implemented — `companion`, `view`, and `inspect` are in place; raw inspect coverage is OpenCode; the cross-platform legacy companion is updated. The Windows session still needs canonical times before the first automatic sort.

## Progress

- [x] Add the `companion` action with `.companion.md`, legacy `.session.md`, hydration, reconciliation, sorting, and atomic writes.
- [x] Normalize message times to ISO 8601 UTC milliseconds; omit missing times without fallback.
- [x] Fill missing titles from entry bodies; never replace existing titles.
- [x] Add the local per-companion prune cache, deterministic legacy import, and legacy cache deletion.
- [x] Add `--json[=changes]`, `--json --dry-run`, `--prune`, `--unprune`, and `--prunes`.
- [x] Rename `session` to `view`; add `--json`, `--message`, `--only`, `--title`, and `--redact`.
- [x] Add `inspect` with `type: session|message|response`, raw OpenCode payloads, combined selectors, and `--only-raw`.
- [x] Update help, README, and DESIGN.
- [x] Regenerate the cross-platform legacy companion; it now has times for the local session and this implementation session.
- [ ] Fill the Windows session times on that host and let the first automatic sort run.

## Initial state (before implementation)

- The manual `# update: Linux default browser preference for Kagi` block was removed from the cross-platform `.session.md`.
- The Kagi commit was amended and no longer touches the companion.
- `ai-export session` still renders one session with titles, redaction, and a local title/prune cache.
- Existing companions are session-grouped and have no timestamp metadata.
- Two of the cross-platform companion's three sessions are unavailable on this Linux host, so a full re-render cannot migrate it.

## Context

Plan companions aggregate transcripts from several sessions, often from different machines. The current `session` workflow is single-session and stdout-only. Appending it manually is unsafe: the companion may not end with a newline, there is no separator, reruns duplicate sessions, and there is no way to fill metadata from a session that is unavailable locally.

The companion should be a flat, chronological timeline of immutable entries. Titles and times belong only in the companion. A local per-companion prune cache is the source of truth for exclusions. `session` becomes a raw viewer, and `inspect` exposes the harness store's raw JSON.

## Goals

1. Make `ai-export companion` the only sanctioned way to create or update a plan companion.
2. Use `.companion.md` for new companions; accept legacy `.session.md` in place without renaming.
3. Store canonical ISO UTC millisecond timestamps in each JSON block when the source provides one; omit the field otherwise.
4. Never fabricate timestamps and never overwrite an existing body, time, or title.
5. Fill missing titles from the body without a title cache.
6. Reconcile the companion against a local per-companion prune cache: remove pruned entries and add missing non-pruned messages from locally available sessions.
7. Sort automatically only when every entry has a timestamp.
8. Rename `session` to `view`; make it a raw stdout viewer with opt-in title and redaction.
9. Add `view --json`, `view --message`, and `--only`.
10. Add `inspect` for raw harness JSONL.
11. Remove title, time, and prune caches from `view`; keep only the companion prune cache.
12. Keep `archive` and `noise` behavior unchanged.

## Non-goals

- No cross-machine prune replication. Sessions are machine-bound, so prune state is local.
- No content updates to existing companion entries.
- No title or time cache.
- No tool or summary entries in `view` or `inspect` for now.
- No plan-path derivation; the companion path is explicit.
- No automatic rename of legacy `.session.md` files.
- No change to the archive Markdown/JSON format.

## Final decisions

- Action order, in help and implementation: `companion`, `view`, `inspect`, `archive`, `noise`.
- `companion` owns file writing, hydration, sorting, pruning, and `.companion.md`.
- `view` replaces `session` and owns raw viewing plus opt-in title/redaction.
- `inspect` owns raw harness JSON.
- The companion is a flat timeline, not session-grouped blocks.
- Every companion entry is immutable after creation, except for filling a missing `time` and a missing heading title.
- Prune ids are sensitive and never committed.
- The prune cache is local, per companion, under the platform data directory.
- Legacy caches are auto-detected deterministically; there is no `--import-cache` flag.
- Missing message ids warn now; a timestamp fallback is a later decision.
- `--prunes` emits JSONL objects with `harness`, `session`, `message`, and `reason`.
- `companion --json[=changes]` writes or updates by default; `--json --dry-run` is read-only and emits the same JSON representation.
- Companion JSON uses `state: kept|added|pruned`, not a `pruned` boolean.
- `inspect` uses `type: session|message|response` with no `record` field, and supports combining `--session` with `--message`.
- `inspect` supports `--only-raw` to emit bare store payloads without wrappers.

## Action surface

```text
& companion <path>
& view
& inspect
& archive
& noise
```

The old `session` action exits `2` with a message pointing to `view`.

## Companion

### Paths

- New companion: `.plans/<stem>.companion.md`
- Legacy companion: `.plans/<stem>.session.md`
- Both are accepted. Legacy files are written back in place and never renamed.
- Prune cache: `<data>/ai-export/companions/<stem>.prune.json`
  - Linux: `$XDG_DATA_HOME/ai-export/companions/...` or `~/.local/share/ai-export/companions/...`
  - macOS: `~/Library/Application Support/ai-export/companions/...`
  - Windows: `%LOCALAPPDATA%\ai-export\companions\...`
- The prune cache is local, never committed, and created with user-only permissions where the platform supports it.

### CLI

```sh
ai-export companion .plans/<plan>.companion.md
ai-export companion .plans/<plan>.session.md
ai-export companion .plans/<plan>.companion.md --session=opencode/ses_...
ai-export companion .plans/<plan>.companion.md --prune=<message-id> --reason="..."
ai-export companion .plans/<plan>.companion.md --prune=opencode/ses_.../msg_...
ai-export companion .plans/<plan>.companion.md --unprune=<message-id>
ai-export companion .plans/<plan>.companion.md --prunes
ai-export companion .plans/<plan>.companion.md --json
ai-export companion .plans/<plan>.companion.md --json=changes
ai-export companion .plans/<plan>.companion.md --json --dry-run
ai-export companion .plans/<plan>.companion.md --dry-run
```

Options:

- `--session=[<harness-id>/]<session-id>` — repeatable. If omitted, use the detected current session.
- `--prune=[<harness-id>/]<session-id>/<message-id>` or a bare message id — repeatable.
- `--unprune=...` — repeatable.
- `--reason=<text>` — stored in the prune cache for this invocation's prunes.
- `--prunes` — list the local prune cache as JSONL and exit. Standalone; cannot be combined with `--json`, `--dry-run`, `--prune`, or `--unprune`.
- `--json[=all|changes]` — write or update the companion, then emit its JSONL representation. `changes` emits only `added` and `pruned` states.
- `--json --dry-run` — emit the JSONL representation without writing.
- `--dry-run` — print the projected Markdown companion without writing.
- `--no-titles` — do not generate missing titles.
- No `--cache`; the prune cache path is derived from the companion.
- No `--plan`; the companion path is explicit.

### Companion entry format

Each prompt, response, or summary is a standalone entry:

````md
# prompt: Cross-platform support for AI-export stack

``` json
{ "harness": "opencode", "session": "ses_...", "message": "msg_...", "time": "2026-12-04T06:48:12.123Z" }
```

<body>
````

````md
# response: Cross-platform binary support and runtime stack

``` json
{ "agent": "opencode-opencodego-deepseekv41flash", "session": "ses_...", "message": "msg_...", "time": "2026-12-04T06:48:12.123Z" }
```

<body>
````

Rules:

- Timestamps are ISO 8601 UTC with milliseconds: `YYYY-MM-DDTHH:MM:SS.sssZ`.
- `time` is omitted when no canonical timestamp exists. It is never `null` in the file.
- The field order is stable: identity, `session`, `message`, `time`.
- A title lives in the heading, not the JSON block.
- Existing entries are parsed and, when untouched, written back byte-for-byte.
- The parser recognizes `# prompt`, `# response`, and `# summary` at column 0, then the adjacent JSON fence.
- JSON fences inside message bodies are ignored.
- Files that do not look like generated companions, or that have non-whitespace content outside entries, are refused.

### Entry identity

Entries are keyed by `(harness, session, message)`.

- Existing entry and canonical time available locally: fill a missing `time`.
- Existing entry and title available: fill a missing heading title.
- Existing entry and no missing metadata: leave it untouched.
- Missing message and not pruned: add it.
- Missing message and pruned: skip it.
- Entry without a message id: warn once, leave it alone, and do not prune or hydrate it by id. A timestamp fallback is a later decision.

### Update algorithm

1. Determine the companion path and derive `<stem>`.
2. Load the local prune cache. If it does not exist, auto-import the legacy cache once, then remove the legacy cache after the new prune cache is written.
3. Read `--prune` and `--unprune` options and update the in-memory prune set.
4. Parse the companion entries.
5. Build the session set from existing companion entries plus the current session or explicit `--session` ids.
6. For each locally available session:
   - remove pruned entries;
   - add missing non-pruned messages;
   - fill missing `time` and title on existing entries.
7. For every entry with a missing title, generate it from the body, including entries from unavailable sessions.
8. Remove every entry in the prune set.
9. If every remaining entry has `time`, sort by `time` ascending; otherwise preserve order and append new entries.
10. If `--prunes`, print the cache and exit without writing.
11. If `--json` and not `--dry-run`, write the prune cache and companion atomically, then emit the JSONL representation, filtered to `added` and `pruned` when `--json=changes`.
12. If `--json` and `--dry-run`, emit the same JSONL representation without writing.
13. If `--dry-run` without `--json`, print the projected Markdown without writing.
14. Otherwise, write the prune cache and companion atomically, skipping unchanged files.

### Metadata rules

`time`:

- Only the canonical message timestamp is written.
- No Git time, file mtime, current time, or other fallback.
- A machine that has the session fills the missing timestamp.
- An unavailable session stays without `time` until its machine runs `companion`.
- No time cache.

Title:

- `# prompt` becomes `# prompt: <title>` only when no title is present.
- Source order: existing heading, then title generation from the body.
- Titles can be filled for entries from unavailable sessions because the body is in the companion.
- An existing title is never replaced.
- No title cache.
- If the title model is unavailable or fails, leave the heading untitled and warn.

Body:

- Never rewritten after the entry exists.
- New entries are rendered, redacted, and titled once when added.
- Existing redaction is never reapplied.
- If the source message content differs later, the companion keeps the original body.

### Sorting

- If any entry lacks `time`, do not sort at all.
  - Existing entries keep their order.
  - New entries append at the end.
- If every entry has `time`, sort automatically by `time` ascending.
- Equal timestamps keep their previous relative order.
- No `--sort` flag and no prompt.
- The update that fills the last missing timestamp performs the first sort.
- If a prune removes the last untimestamped entry, the same run sorts.

### Prune cache

Schema:

```json
{
  "version": 1,
  "prunes": [
    ["opencode", "ses_...", "msg_...", "unrelated workstream"]
  ]
}
```

The cache is the source of truth. Each run reconciles the companion to it:

- An entry in the cache is removed from the companion.
- A locally available, non-pruned message missing from the companion is added.
- A message whose session is unavailable and is not in the local cache is left missing; another machine will add it when it can.
- `--unprune` removes the cache entry; the message is restored when its session is available locally, or by another machine later.
- Unknown prune ids error to catch typos.

Prune cache writes:

1. Render the companion in memory.
2. Write the cache.
3. Write the companion via temp file and atomic rename.

If the companion write fails, the prune is recorded and the next run applies it. This avoids silently resurrecting a pruned message.

`--prunes` output:

```json
{"harness":"opencode","session":"ses_...","message":"msg_...","reason":"unrelated workstream"}
```

- One object per line.
- Sorted by `harness`, `session`, `message`.
- No bodies, titles, or times.
- Lists every cached prune, including messages already absent from the companion. Unlike `companion --json`, it does not limit output to entries that were in the companion.
- Local stdout only; the cache itself is never committed.

### Legacy cache migration

The legacy `session` cache is deterministic from the companion stem:

```sh
cache="$HOME/.local/share/ai-export/cache/<stem>.json"
```

Detection candidates:

1. `<data>/ai-export/cache/<stem>.json`
2. `<home>/.local/share/ai-export/cache/<stem>.json`
   - Checked when it differs from candidate 1.

Import once when the new prune cache does not exist:

- `titles` fill only missing headings and never overwrite existing titles.
- `prunes` seed the new local prune cache; those entries are then reconciled out of the companion.
- The new prune cache is created even when the import is empty, marking the migration complete.
- After the new prune cache is successfully written, delete the imported legacy cache file or files.
  - If both detection candidates exist, merge both and delete both.
  - If deletion fails, warn; the new prune cache still prevents re-import, but the file remains on disk until the user removes it.
  - A dry run never deletes the legacy cache.
  - If the companion write fails after the prune cache is written, the prunes are safe and titles can be regenerated from bodies.
- No `--import-cache` flag. A non-standard legacy cache is not detected or removed; the user must copy it to the conventional path before the first run.
- After the new prune cache exists, auto-import is skipped so `--unprune` cannot be undone by a stale legacy cache.

### Companion JSON output

`--json` writes or updates the companion, then emits one JSONL object per message in that representation. It is the JSON representation of the companion plus a `state` field; it is not a separate report.

`--json --dry-run` emits the same representation without writing anything.

`--json=changes` writes or updates the companion and emits only objects with `state: added` or `state: pruned`. With `--dry-run`, it emits only the projected changes and writes nothing. `--json` without a value means `--json=all`. Prune-cache-only messages that were never in the companion are not emitted.

```json
{"harness":"opencode","session":"ses_...","message":"msg_...","body":"...","time":"2026-12-04T06:48:12.123Z","title":"Kagi default browser","redactions":null,"state":"kept"}
```

Field rules:

| Field | Value |
| --- | --- |
| `harness` | Harness id, or null if unknown |
| `session` | Session id |
| `message` | Message id, or null if the source has none; warn |
| `body` | Companion body for kept and added messages; null for pruned messages |
| `time` | ISO UTC ms, or null |
| `title` | Companion title for kept and added messages; null for pruned messages or when not determined |
| `redactions` | null if unknown; true if the companion body differs from the raw source body; false if identical |
| `state` | `kept`, `added`, or `pruned` |

State decisions use the projected prune set: the loaded local cache after applying this invocation's `--prune` additions and `--unprune` removals in memory.

- `kept`: the entry was already in the companion and remains.
- `added`: the message was missing and is now in the companion, or would be added by a dry run, including when `--unprune` makes it eligible.
- `pruned`: the entry was in the companion and is removed, or would be removed by a dry run, because it is, or will become, in the prune cache.

Message universe:

- every entry currently in the companion, whether kept or pruned;
- every message from locally available sessions that is missing from the companion and is not in the projected prune set.

A message that is missing from the companion and in the projected prune set is omitted from the JSON output entirely. It is already absent, so there is nothing to represent. `--prunes` is the command that lists the full prune cache.

Deduplicate by `(harness, session, message)`.

Ordering:

- Kept and added objects follow the projected companion order.
- Pruned objects follow the kept and added objects, in their previous companion order.
- Messages that are absent and pruned do not appear.

`redactions`:

- true or false only when the raw source is available locally and the companion body exists after the operation.
- For `kept`, the companion body exists.
- For `added` with `--json`, the write happens before output, so the companion body exists.
- For `added` with `--json --dry-run`, the body is only projected, so `redactions` is null.
- For `pruned`, or when the source is unavailable, `redactions` is null.
- true when the raw source body differs from the companion body; false when identical.
- Never compare against a projected body.

`--json` combined with `--prune` or `--unprune` applies the changes to the projected prune set, writes unless `--dry-run`, and emits the final state.

Redaction failure for a new entry aborts the whole operation with no companion write and no JSON output.

## View

`view` replaces `session`.

```sh
ai-export view
ai-export view --session=opencode/ses_...
ai-export view --message=msg_...
ai-export view --message=ses_.../msg_...
ai-export view --message=opencode/ses_.../msg_...
ai-export view --message=msg_... --json
ai-export view --json
ai-export view --only=prompt
ai-export view --only=response
ai-export view --only-prompts
ai-export view --title
ai-export view --redact
```

Options:

- `--session=[<harness-id>/]<session-id>` — default is the detected current session.
- `--message=[[<harness-id>/]<session-id>/]<message-id>` — repeatable.
  - A bare message searches the current session first, then all local sessions; ambiguity errors.
  - A session/message selector searches all harnesses.
  - A harness/session/message selector is exact.
  - Results are emitted in selector order.
- `--only=<prompt[s]|response[s]>` — case-insensitive filter.
- `--only-prompts` — alias for `--only=prompts`.
  - Both forms together are a usage error.
  - An explicit `--message` selection that conflicts with `--only` is an error.
- `--json` — emit JSONL.
- `--title` — generate missing heading titles; no cache.
- `--redact` — apply gitleaks and Desert Ant Redact; no cache.
- No `--cache`, `--unsafe`, or `--harness`.

Behavior:

- Tool and summary entries are excluded from both JSON and Markdown.
- Without `--json`, output is a Markdown transcript.
- Without `--title`, headings are `# prompt` and `# response`.
- Without `--redact`, bodies are raw.
- `--title` failure warns and continues untitled.
- `--redact` failure aborts with no output.
- `view` is for local inspection only; its output must never be committed.

### `view --json`

Base object:

```json
{"harness":"opencode","session":"ses_...","message":"msg_...","type":"message","time":"2026-12-04T06:48:12.123Z","body":"..."}
```

- Key order: `harness`, `session`, `message`, `type`, `time`, `body`.
- `type`: `"message"` for user prompts, `"response"` for assistant responses.
- `time`: ISO UTC milliseconds, or null.
- `body`: raw by default; redacted with `--redact`.
- Tool and summary entries are excluded.

With `--title`:

```json
{"harness":"opencode","session":"ses_...","message":"msg_...","type":"message","time":"2026-12-04T06:48:12.123Z","body":"...","title":"Kagi default browser"}
```

With `--redact`:

```json
{"harness":"opencode","session":"ses_...","message":"msg_...","type":"message","time":"2026-12-04T06:48:12.123Z","body":"...","redactions":true}
```

With both:

```json
{"harness":"opencode","session":"ses_...","message":"msg_...","type":"message","time":"2026-12-04T06:48:12.123Z","body":"...","title":"Kagi default browser","redactions":true}
```

Conditional key rules:

- `title` is present only when `--title` is passed.
- `redactions` is present only when `--redact` is passed.
- Optional keys append after `body`, in the order `title`, `redactions`.
- `title` is null when it could not be determined.
- `redactions` is true when the redacted body differs from the raw body, false when identical.
- With `--redact`, the raw source is local, so `redactions` is never null; failure aborts.
- With both, the title is generated from the redacted body.

## Inspect

`inspect` emits raw harness JSONL. No redaction, titles, cache, or pruning.

```sh
ai-export inspect --session=opencode/ses_...
ai-export inspect --message=msg_...
ai-export inspect --message=opencode/ses_.../msg_...
ai-export inspect --session=opencode/ses_... --only=response
ai-export inspect --session=opencode/ses_... --message=opencode/ses_.../msg_...
ai-export inspect --session=opencode/ses_... --message=msg_...
ai-export inspect --session=opencode/ses_... --only-raw
ai-export inspect --message=msg_... --only-raw
```

Session output:

```json
{"harness":"opencode","session":"ses_...","type":"session","raw":{...}}
{"harness":"opencode","session":"ses_...","message":"msg_...","type":"message","time":"2026-12-04T06:48:12.123Z","raw":{...}}
```

Message output:

```json
{"harness":"opencode","session":"ses_...","message":"msg_...","type":"response","time":null,"raw":{...}}
```

Rules:

- `type`: `"session"` for a session record, `"message"` for a user prompt, `"response"` for an assistant response.
- For a session record, `type` comes immediately after `session`.
- For a message record, `type` comes immediately after `message`.
- `time`: ISO UTC milliseconds for message records, or null. Session records have no `time`.
- `raw`: the harness store's original JSON payload.
- Tool and summary entries are excluded.
- `--only` matches `view` and filters message records only; session records are unaffected.
- `--only-raw`: emit only the raw store JSON value for each selected record, with no wrapper. A session inspection emits the raw session object followed by each selected raw message object; a message inspection emits only the selected raw message objects. `--only` still filters message records; the session raw record remains.
- Always JSONL; no `--json` flag.
- Raw capture starts with OpenCode and the JSON-file harnesses. SQL harnesses without a raw JSON column return `raw inspection is not supported for <harness>` until their reader is extended.

Combining `--session` and `--message`:

- `--session` contributes the session record and, without `--message`, all its message records.
- `--message` contributes only the selected message records.
- Both together emit the selected session record or records, followed by only the selected messages.
- A bare `--message` is resolved within the selected `--session` scope.
- A fully qualified `--message` must belong to one of the selected sessions; otherwise it is a usage error.
- Message records follow selector order; session records come first.

## JSON schemas summary

`view --json` base:

```json
{"harness":"opencode","session":"ses_...","message":"msg_...","type":"message","time":"2026-12-04T06:48:12.123Z","body":"..."}
```

`view --json --title --redact`:

```json
{"harness":"opencode","session":"ses_...","message":"msg_...","type":"message","time":"2026-12-04T06:48:12.123Z","body":"...","title":"Kagi default browser","redactions":false}
```

`inspect`:

```json
{"harness":"opencode","session":"ses_...","message":"msg_...","type":"message","time":"2026-12-04T06:48:12.123Z","raw":{...}}
```

`inspect` session record:

```json
{"harness":"opencode","session":"ses_...","type":"session","raw":{...}}
```

`inspect --only-raw`:

```json
{...}
```

`companion --json`:

```json
{"harness":"opencode","session":"ses_...","message":"msg_...","body":"...","time":"2026-12-04T06:48:12.123Z","title":"Kagi default browser","redactions":null,"state":"kept"}
```

`companion --prunes`:

```json
{"harness":"opencode","session":"ses_...","message":"msg_...","reason":"unrelated workstream"}
```

## Implementation phases

### Phase 1: companion core

- Add the `companion` action, dispatch, and help.
- Add `.companion.md` and legacy `.session.md` handling.
- Add the flat entry parser/serializer.
- Add ISO UTC millisecond normalization for message times.
- Add hydration: fill missing `time` and title, add missing messages.
- Add per-companion local prune cache and deterministic legacy cache import.
- Add reconciliation, automatic sorting, and atomic writes.
- Add `--json[=changes]`, `--json --dry-run`, `--dry-run`, `--prune`, `--unprune`, `--prunes`.
- Add unit tests for parsing, hydration, reconciliation, sorting, JSON state, and cache migration.

### Phase 2: view

- Rename `session` to `view`; the old name exits with a migration message.
- Remove cache, titles, redaction, and `--harness` from `view`.
- Add `--json`, `--message`, `--only`, `--title`, and `--redact`.
- Exclude tool and summary entries.
- Add ISO UTC time to view output.
- Add tests for selectors, JSON key order, conditional keys, and redaction comparison.

### Phase 3: inspect

- Add the `inspect` action.
- Add raw JSON capture to the reader model for OpenCode and JSON-file harnesses.
- Emit JSONL session and message records with `type: session|message|response`.
- Support combining `--session` with `--message`.
- Add `--only-raw` to emit the bare store payloads without wrappers.
- Return a clear unsupported error for harnesses without raw capture.
- Add tests for raw record shapes, combined selectors, `--only`, and `--only-raw`.

### Phase 4: docs and migration

- Update `README.md` and `DESIGN.md`.
- Update `help.zig` in the action order: `companion`, `view`, `inspect`, `archive`, `noise`.
- Update upstream `bevry-vibes/skills/plans.md` for `.companion.md` and `ai-export companion`.
- Migrate the existing cross-platform `.session.md`:
  - Linux: `ai-export companion .plans/1796273631766-ai-export-cross-platform.session.md`
  - Windows: run the same command to fill Windows timestamps.
  - Once every entry has `time`, the sort runs automatically.
- Commit the companion and the code.
- Keep `archive` and `noise` behavior unchanged.

## Tests

- Companion parser:
  - prompts, responses, summaries;
  - JSON fences inside bodies ignored;
  - legacy entries without time;
  - malformed metadata;
  - non-companion files refused.
- Time normalization:
  - epoch milliseconds;
  - ISO with offsets;
  - ISO without zone;
  - second-only precision;
  - missing and invalid values.
- Hydration:
  - fill missing time from local session;
  - never overwrite existing time;
  - fill missing title from body;
  - never overwrite existing title;
  - body byte-identical;
  - entries from unavailable sessions untouched.
- Reconciliation:
  - add missing non-pruned messages;
  - remove pruned messages;
  - duplicate protection;
  - locally unavailable sessions skipped;
  - unknown ids error.
- Sorting:
  - no sort while any entry lacks time;
  - automatic sort when the last time is filled;
  - stable equal timestamps;
  - prune removal can trigger sorting.
- Prune cache:
  - local path derivation;
  - 0600 permissions where supported;
  - legacy import once, then removes the legacy cache after the new prune cache is written;
  - dry run leaves the legacy cache in place;
  - deletion failure warns but does not fail the run;
  - titles fill missing headings only;
  - unprune behavior with local and unavailable sessions;
  - `--prunes` JSONL shape and order.
- `companion --json`:
  - key order and `state` values `kept`, `added`, `pruned`;
  - `pruned` only for entries that were in the companion;
  - messages absent from the companion and pruned are omitted;
  - redactions true/false for kept and written added entries with a local source;
  - redactions null for projected added entries under `--dry-run` and for pruned entries;
  - `--json` writes or updates the companion;
  - `--json --dry-run` writes nothing;
  - `--json=changes` emits only `added` and `pruned`, and excludes prune-cache-only messages;
  - `--prune` on a kept entry yields `pruned`;
  - `--unprune` on a pruned companion entry yields `kept`;
  - `--unprune` on a pruned missing message yields `added`;
  - `--prune` on a missing message omits it entirely;
  - title projection.
- View:
  - rename from session;
  - `--session` harness prefix;
  - `--message` resolution and ambiguity;
  - `--only` and `--only-prompts`;
  - JSON key order and conditional `title`/`redactions`;
  - tool and summary exclusion;
  - redaction true/false;
  - title generation from redacted body when both flags are set.
- Inspect:
  - raw session and message records;
  - `type` values `session`, `message`, and `response`;
  - `type` after `session` on session records and after `message` on message records;
  - no `record` field;
  - combined `--session` and `--message` selection;
  - `--only-raw` emits only the bare store payloads;
  - unsupported harness error;
  - tool and summary exclusion.
- Help snapshots for the action order and options.
- Cross-platform path tests for the prune cache and legacy cache candidates.

## Validation

- `./scripts/zig build test` passes.
- `./scripts/zig build dist` builds all six targets.
- `ai-export companion --json --dry-run` on a scratch companion produces stable JSONL and writes nothing.
- `ai-export companion --json` writes the companion and emits the same JSONL.
- `ai-export companion --json=changes` emits only `added` and `pruned` states, and omits messages that are absent and pruned.
- `ai-export companion --json --prune` and `--json --unprune` reflect the projected prune set in their `state` values.
- Running `companion` twice produces no diff.
- A companion with mixed timestamps is not sorted.
- Filling the final missing timestamp triggers one automatic sort.
- Legacy `.session.md` is updated in place.
- Legacy cache import fills missing titles, seeds prunes, and removes the legacy cache file.
- A dry run leaves the legacy cache in place.
- `view --json` emits the exact key order and conditional keys.
- `view --message` selects only requested messages.
- `inspect` emits raw JSON for supported harnesses and a clear error for unsupported ones.
- `inspect --session --message` emits the session record plus only the selected messages.
- `inspect --only-raw` emits only the bare store payloads.
- The cross-platform companion is updated on Linux and Windows without rewriting unavailable sessions.
- `archive` and `noise` behavior is unchanged.

## Risks and decisions

- **Raw inspect coverage.** The current readers normalize and discard raw JSON. Raw capture starts with OpenCode and JSON-file harnesses; other SQL harnesses follow.
- **Local prune cache.** Prunes are machine-local and never committed. With machine-bound session stores, another machine cannot re-add a message it does not have.
- **Missing message ids.** Entries without ids cannot be hydrated or pruned reliably. Warn now; revisit with a timestamp fallback.
- **Title generation cost.** No title cache means missing titles retry on each run. Once written, a title is not regenerated.
- **Redaction is not reapplied.** Existing bodies keep their original redaction. New entries are redacted once.
- **Large first sort.** When the last timestamp is filled, the companion may reorder substantially. That is expected.
- **`--json` writes by default.** Use `--json --dry-run` for a read-only JSON representation. `redactions` is null for added entries only in the dry-run case, because the companion body does not exist yet.
- **View is raw.** `view` output must never be redirected into a committed companion.
- **Action rename.** `session` is removed; stale docs and scripts must be updated.

## Follow-ups

- Add raw inspection for the remaining SQL harnesses.
- Decide the no-message-id fallback, likely timestamp matching.
- Consider a non-identifying committed prune marker only if session stores become shared across machines.
- Revisit whether archive exports should include ISO timestamps.
