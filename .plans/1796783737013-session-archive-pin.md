# Session archive, pin, and delete actions

* Assisted-by: OpenCode · DeepSeek V4.1 Flash <opencode-opencodego-deepseekv41flash@local>
* Companion: [1796783737013-session-archive-pin.companion.md](1796783737013-session-archive-pin.companion.md)

Status: implemented — `ai-export session archive|pin|delete` is in place, the noise delete path is shared, and the upstream pin request is https://github.com/anomalyco/opencode/issues/69295.

## Context

`ai-export archive` already means "export sessions to Markdown and JSON". OpenCode Desktop/Rune use **archive**, **pin**, and **delete** as session actions instead: archived sessions leave the active list, pinned sessions stay at the top of the sidebar, and delete removes a session through the harness.

`opencode session --help` (v2.4.6) has `list`, `delete`, `export`, and `import`, but no archive or pin subcommand. The HTTP API supports archive (`PATCH /api/session/<id>` with `{"archived":true}`); pin is still client-local, with no API.

## Proposed CLI

Add a `session` action group, so the existing export action keeps its name:

```sh
ai-export session archive opencode/ses_...
ai-export session archive --session=ses_...
ai-export session pin opencode/ses_...
ai-export session pin --session=ses_... --session=opencode/ses_...
ai-export session delete opencode/ses_...
ai-export session delete --session=ses_... --session=opencode/ses_...
ai-export session archive ses_... --dry-run
```

- Selectors are positional and/or repeated `--session=...[<harness-id>/]<session-id>`.
- At least one selector is required; `session` does not inherit the current session.
- `--dry-run` reports without writing.
- OpenCode is the only supported harness for archive and pin in this pass. Delete uses each harness's existing delete API, so it keeps the same harness coverage as `noise delete`.
- `session delete` refuses the detected current session. The user must run it from another session.

## How each action works

### Archive

One OpenCode API call per session:

```sh
opencode api patch /api/session/<session-id> --data '{"archived":true}'
```

- No direct `session_v2` write.
- A legacy OpenCode session that is not in `session_v2` is reported as unsupported.
- The call is idempotent; repeating the same state is a no-op.

### Delete

Use the harness's official delete command, exactly as `noise delete` does today:

| harness | command |
| --- | --- |
| opencode | `opencode session delete <id>` |
| kilo | `kilo session delete <id>` |
| crush | `crush session delete <id> --cwd <project>` |
| codex | `codex delete <id>` |
| cline | `cline history delete --session-id <id>` |
| goose | skipped: interactive confirmation only |

- The command construction stays in one shared delete module; `noise delete` calls the same module.
- No direct database or file deletion of harness session stores.
- Harnesses without a delete API report "no delete API" and count as ignored.

### Pin

OpenCode has no official pin API. To follow the "official APIs over direct database writes" rule:

- Do **not** write Rune's `opencode.sqlite`.
- Update only the OpenCode TUI's client preference file: `<state>/opencode/session.json` (`$XDG_STATE_HOME` or `~/.local/state`), shape `{"pinned":["ses_..."]}`.
- Read, preserve unrelated keys and existing pins, add the id if missing, and write atomically.
- Rune Desktop pin is out of scope until OpenCode exposes a pin API. `session pin` reports Rune as unsupported rather than writing its database.
- `--no-tui` disables the TUI write; with no target left, the command reports that no pin API exists.

If writing the TUI preference file is also too close to a "direct write", the alternative is to defer pin entirely and only file the upstream request. This plan keeps the TUI file because it is the client's own preference store, not a harness session database.

## Why this shape

| Decision | Reason |
| --- | --- |
| New `session` action group | Keeps `ai-export archive` as export; matches `opencode session ...` |
| Archive through the HTTP API | Official, reversible, no store write |
| Delete through each harness CLI | Already the `noise delete` contract; no direct store writes |
| Pin only the TUI preference file | No pin API exists; avoids Rune's database |
| Shared delete module | `session delete` and `noise delete` cannot drift |
| OpenCode only for archive/pin | Other harnesses have no verified APIs |
| No `unarchive`/`unpin` in v1 | Keeps the first change small; add reversals once agreed |

## Refactoring `noise delete`

Move the per-session delete construction and execution from `prune.zig`/`main.zig` into a shared delete module:

```zig
pub fn remove(a, io, env, session, cwd) !void
pub fn label(session, cwd) ![]const u8
```

- `session delete` resolves explicit selectors and calls `remove` for each.
- `noise delete` keeps its discovery, grouping, per-harness queues, and export deletion, but calls the same `remove`.
- `noise delete` keeps the current-session exclusion; `session delete` refuses the current session outright.
- `noise delete` behaviour and output stay unchanged, except that the delete path is shared.

## Upstream feature request

- Archive is already tracked in [anomalyco/opencode#63518](https://github.com/anomalyco/opencode/issues/63518) (`opencode session archive/unarchive`), so no duplicate was filed.
- Delete already exists in the CLI; no request needed.
- Filed [anomalyco/opencode#69295](https://github.com/anomalyco/opencode/issues/69295) for `opencode session pin|unpin`, linking #63518 and the Desktop pin requests (#55764, #28813). The issue explains that pin is client-local today and asks for a shared backend API.
- The body follows the feature-request template and ends with a fresh `Assisted-by` trailer from `agent-detect trailer assisted-by --all`.

## Changes

- `src/lib/session_actions.zig` (new): parse subcommands/selectors, resolve sessions, archive through the API, pin the TUI file, and call the shared delete module.
- `src/lib/session_delete.zig` (new): shared per-session delete command construction and execution; `prune.zig` wrappers delegate to it so `noise delete` uses the same path.
- `src/lib/readers.zig`: `Select.include_empty` keeps an explicitly selected session that has no messages yet, so archive/pin/delete resolve new sessions.
- `src/lib/prune.zig`: delete construction/execution delegates to `session_delete`; noise discovery and export deletion stay in place.
- `src/main.zig`: dispatch `session`; `noise delete` keeps its queues and calls the shared delete path.
- `src/lib/platform.zig`: add the OpenCode state directory root.
- `src/lib/help.zig`, `src/help.test.zig`, and `src/normalize.test.zig`: document the new action and include the new test modules.
- `README.md` and `DESIGN.md`: document the commands, API-first rule, TUI-only pin, Rune limitation, and shared delete path.
- `.plans/1796783737013-session-archive-pin.md`: this plan; regenerate its companion after implementation.

## Validation

- `./scripts/zig build test` passes.
- A temporary empty OpenCode v2 session resolves with `Select.include_empty`, archives through the API, and `time_archived` changes from `0` to a timestamp.
- `session pin` with `XDG_STATE_HOME` pointed at a scratch directory writes `{"pinned":["ses_test_ai_export_actions"]}`; a second run reports `unchanged`.
- `session delete` refuses the current session (`OPENCODE_SESSION_ID`), `--dry-run` leaves the row in place, and the real run removes it through `opencode session delete`.
- `noise delete` keeps the same `prune.remove` entry point, now delegating to `session_delete`; the existing `prune.apiCommand` tests still pass.
- `--dry-run` changes nothing.
- No code writes `opencode.sqlite` or `session_v2`.

## Follow-ups

- Add `session unarchive` and `session unpin`.
- Add Rune pin support only after an official pin API exists.
- Switch archive to `opencode session archive` after #63518 lands.
- Add archive/pin support for other harnesses once they expose stable APIs.
