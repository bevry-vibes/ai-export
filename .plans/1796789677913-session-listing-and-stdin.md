# Session listing, stdin selection, and reversals

* Assisted-by: OpenCode · DeepSeek V4.1 Flash <opencode-opencodego-deepseekv41flash@local>
* Companion: [1796789677913-session-listing-and-stdin.companion.md](1796789677913-session-listing-and-stdin.companion.md)

Status: implemented — listing, stdin selection, and the unarchive/unpin reversals are in place. The follow-up pipeline archived every unpinned OpenCode session.

## Context

`ai-export session` could archive, pin, and delete explicit sessions. It had no unarchive or unpin action. Bulk work still needed a list of session ids. OpenCode CLI, Desktop, and Rune share one session store, but pin state is split between the TUI `session.json` file and Rune's `navigation.pins` store.

The next task is to archive every unpinned OpenCode session. The CLI needs a JSONL listing first, then a stdin import so the list can feed the archive action.

## Goals

- Add `ai-export session all|archived|unarchived|pinned|unpinned` JSONL listings.
- Add `ai-export session unarchive` and `ai-export session unpin`.
- Emit exactly `{ "harness": "...", "session": "..." }` per line.
- Add `--stdin` to `archive`, `unarchive`, `pin`, `unpin`, and `delete` to read that JSONL.
- Add `--harness=<harness>` and `--no-inherit` to every `session` action.
- Keep stdout pure JSONL for listings; warnings go to stderr.
- Use only official archive/unarchive/delete APIs and read-only pin stores.

## CLI

```sh
ai-export session all --harness=opencode
ai-export session archived --harness=opencode
ai-export session unarchived --harness=opencode
ai-export session pinned --harness=opencode
ai-export session unpinned --harness=opencode
ai-export session unpinned --harness=opencode | ai-export session archive --stdin
ai-export session archive --harness=opencode
ai-export session archive --stdin --dry-run
ai-export session pinned --harness=opencode | ai-export session unpin --stdin
ai-export session archived --harness=opencode | ai-export session unarchive --stdin
```

`--session=...[<harness-id>/]<session-id>` remains repeatable and additive. `--stdin` is additive with selectors.

## Selection rules

Use this order:

1. Explicit `--session` selectors.
2. `--stdin` records.
3. `--harness=<harness>` selects every session in that harness.
4. If none of the above, inherit the current harness unless `--no-inherit` is set.

If `--no-inherit` is set and no selector, stdin record, or harness is given, return a usage error. The inherited harness comes from `OPENCODE_SESSION_ID`, `OPENCLAW_AGENT_SESSION_KEY`, then `agent-detect` current-harness detection.

`--harness` is a default for stdin records without a harness. A stdin record with a different harness is skipped with a warning. A `--session` selector with a different harness is an error.

For `delete`, a harness-only bulk selection is refused. Require `--stdin` or explicit selectors, because deleting every session in a harness is too easy to trigger by accident.

## JSONL contract

Each line has exactly two keys in this order:

```json
{"harness":"opencode","session":"ses_..."}
```

- `session` is the harness session id.
- Sort by harness, then session id, for stable output.
- Deduplicate by `(harness, session)`.
- Do not print titles, timestamps, counts, or summaries on stdout.

## Archived and pin state

### Archived

Add `archived: bool` to `model.Session`. Set it from each store:

- OpenCode `session_v2.time_archived`.
- Kilo `session.time_archived`.
- ZCode `session.time_archived`.
- File stores and stores without an archive concept: false.

Add `Select.include_archived` and `Select.include_empty`. Listings use both. Discovery keeps its current default of hiding archived sessions.

`session archive` sends `{"archived":true}`. `session unarchive` sends `{"archived":false}`. Both use the OpenCode HTTP API. Legacy OpenCode rows cannot use either call; they are reported as `ignored`.

### Pinned

The pinned set is the union of:

- OpenCode TUI `<state>/opencode/session.json` `pinned` ids.
- Rune `<data>/rune-opencode/opencode.sqlite`, `opencode.global.dat` / `navigation.pins`, loose sessions and group members with `server: sidecar`.

Read the Rune database only. Do not write it. If a present pin store cannot be read, fail the listing instead of guessing; archiving a pinned session by mistake is worse than a clear error. For harnesses other than OpenCode, the pinned set is empty, so every session is unpinned.

`session pin` and `session unpin` write only the TUI `session.json` file. Rune pin writing remains out of scope because OpenCode has no pin API.

## Changes

- `src/lib/model.zig`: add `archived`.
- `src/lib/readers.zig`: expose archived rows, add `include_archived`, allow `include_empty` without an id, and select `time_archived` for Kilo and ZCode.
- `src/lib/pin_state.zig` (new): read the TUI and Rune pin stores; keep the TUI pin and unpin writes used by `session pin` and `session unpin`.
- `src/lib/session_actions.zig`: parse listing and reversal actions, harness and inherit options, stdin JSONL, selection fallback, dedupe, sort, and JSONL output.
- `src/lib/help.zig` and `src/help.test.zig`: document the listings, reversals, `--stdin`, `--harness`, and `--no-inherit`.
- `src/lib/session_actions.zig` tests and `src/normalize.test.zig`: cover JSONL shape, filters, stdin parsing, pinned union, archived selection, and pin/unpin state.
- `README.md` and `DESIGN.md`: document the JSONL contract, selection order, and pin-state sources.
- `.plans/1796789677913-session-listing-and-stdin.md`: this plan; regenerate the companion after approval and implementation.

## Safety

- Archive and unarchive remain OpenCode HTTP API calls. Legacy OpenCode rows stay in the listing, but both actions report them as `ignored` and do not count them as failures, so a bulk pipeline can finish cleanly.
- Delete remains the shared harness CLI/API path.
- Pin listing reads both stores; pin and unpin writing remain TUI-only.
- No direct session-store writes.
- `--dry-run` applies to mutating actions only.

## Validation

- `./scripts/zig build test` passes.
- `session all`, `archived`, `unarchived`, `pinned`, and `unpinned` emit valid JSONL with the two keys only. Counts before the archive run: all 46, archived 11, unarchived 35, pinned 0, unpinned 46.
- `--harness` and `--no-inherit` select the expected harness. A bare `--session` resolves, and `--no-inherit` without a selection returns exit `2`.
- `session pinned --harness=opencode | session unpin --stdin --dry-run` changed nothing. The real unpin removed the TUI pin.
- `session unpinned --harness=opencode | session archive --stdin` archived 46 sessions with 0 ignored and 0 failed.
- `session unarchived --harness=opencode` now returns 0 rows; `session archived --harness=opencode` returns 46. `session_v2` has 0 rows with `time_archived IS NULL` and 46 with a timestamp.
- `--dry-run` reports the same selection without API calls or pin-store writes.
- Rune pin reading succeeds while Rune is closed; the local store has no `navigation.pins` row, so the pinned set is empty.
- Help lists the full session action set, global `--[no-]inherit` and `--[no-]dry | --dry-run`, and no `--[no-]tui`. `view`, `inspect`, and `noise list` accept the global dry option as a no-op; `noise delete --dry-run` reports without deleting. `--dry` and `--no-dry` toggle the same state.

## Follow-up

The archive pipeline is complete:

```sh
ai-export session unpinned --harness=opencode | ai-export session archive --stdin
```

The run archived 46 sessions. Verification showed 0 unarchived OpenCode sessions and 46 archived rows in `session_v2`. The pinned set was empty, so no pinned session changed state.
