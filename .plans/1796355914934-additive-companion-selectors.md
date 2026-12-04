# Additive companion selectors

* Assisted-by: OpenCode · DeepSeek V4.1 Flash <opencode-opencodego-deepseekv41flash@local>
* Companion: [1796355914934-additive-companion-selectors.companion.md](1796355914934-additive-companion-selectors.companion.md)

Status: implemented — companion, view, and inspect accept additive session and message selectors. `--[no-]inherit` is global. Commit `2a7359c`, with the nested-fence fix in `5fe469b` and the initial `--no-inherit` option in `6c2164a`.

## Context

A companion update added the current session to every historical plan. The prune flow removed the entries, but it required many prune entries and exposed two gaps. The companion parser treated headings inside a longer nested fence as entries. The helper had no option to update a companion without inheriting the current session.

The help also understated the repeatable selectors and described `--message` as exclusive.

## Goals

- Add global `--[no-]inherit` for companion, view, and inspect.
- Add companion `--message` for specific messages.
- Make `--session` repeatable for view and inspect.
- Keep selections additive across `--session` and `--message`.
- Accept bare message selectors for prune and unprune.
- Mark repeatable options with `...` in help.
- Fix fence parsing for nested fences of different lengths.

## Changes

- `src/lib/companion.zig`
  - Add `--message=...[[<harness-id>/]<session-id>/]<message-id>`.
  - Resolve bare messages through loaded sources, companion entries, then local stores.
  - Add whole-session and message-only targets. Both are additive.
  - Add `--[no-]inherit`. Disabled mode advances only explicit `--session` targets.
  - Resolve bare prune selectors through local sessions.
  - Refactor loaded-session hydration into `appendLoadedSession`.
  - Track fence character and length in `parseEntries`.
  - Add a regression test for quadruple-backtick examples with triple fences.
- `src/lib/view.zig` and `src/lib/inspect.zig`
  - Accept repeated `--session`.
  - Support `--[no-]inherit`.
  - Print or inspect all selected sessions in order.
  - Error when no session is selected and inheritance is disabled.
- `src/lib/help.zig`
  - Move `--[no-]inherit` to global OPTIONS.
  - Mark `--session`, `--message`, `--prune`, `--unprune`, and `--kagi-share` as repeatable.
  - Remove "only" and "Repeat for more than one" from message descriptions.
- `README.md` and `DESIGN.md`
  - Document additive selections, `--message`, `--[no-]inherit`, and the flexible prune selectors.

## Data cleanup

- Restore the five historical `.plans/*.session.md` files.
- Record eight prune entries for this session in each historical companion prune cache. The caches stay outside the repository.

## Validation

- `./scripts/zig build test` passes.
- Companion `--no-inherit --message` added one message and two messages in separate tests.
- Companion `--no-inherit --session` plus `--message` added the whole session and the selected message from another session.
- Bare `--prune` resolved through local sessions. Bare `--unprune` removed the cache entry.
- `view` and `inspect` printed two sessions with repeated `--session`.
- `--no-inherit` without a selection returned a clear error.
- `--inherit` re-enabled the detected current session when it followed `--no-inherit`.
- Help showed the global option and the repeatable selector markers.

## Commits

- `5fe469b` — `fix(companion): respect nested fence lengths`
- `6c2164a` — `feat(companion): add --[no-]inherit option`
- `2a7359c` — `feat: add additive session/message selectors`

## Follow-ups

- Add automated CLI tests for additive selectors and prune resolution.
- Consider whether bare `--unprune` should reject ambiguous message ids.
