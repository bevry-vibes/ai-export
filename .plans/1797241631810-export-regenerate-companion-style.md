# Companion-style exports and full ~/AI regenerate

* Assisted-by: OpenCode · Hy4 Flash <opencode-opencodego-hy4flash@local>
* Companion: [1797241631810-export-regenerate-companion-style.companion.md](1797241631810-export-regenerate-companion-style.companion.md)

Status: **in progress** — the CLI/renderer refactors are complete and committed; the actual `~/AI` regenerate has not been run yet. Remaining work is condensed under "Still to do".

## The directive

Regenerate the existing `~/AI` exports: do **not** purge; generate any new sessions and replace existing sessions with `--overwrite`. The resulting `.md` files must use the new companion-style format — titles generated automatically, entry headings and metadata matching plan companions — and every installed harness must be handled.

## Current state (observed)

- `~/AI` has 17 generated harness directories and roughly 1,000 `.md` files (claude 186, chatgpt 145, kagi 149, crush 118, cline 110, typingmind 91, zcode 67, anythingllm/kilo 59 each, reasonix 38, goose 30, opencode 25, pi 15, qwen 10, copilot 2, codewhale 1, codex 1). `archives/`, `cache/` and `duplicates/` hold source/catalogue data; hermes, freehand and dsh have no export directories yet.
- Sample exported `.md` still uses the old format: bare `# prompt` / `# response` headings and metadata without `time`. Companions use `# prompt: <title>` / `# response: <title>` / `# update: <title>` with `time` in the JSON block.
- Installed stores on this host: opencode, kilo, zcode, cline, crush, goose, copilot, anythingllm, hermes, freehand, codex, claude, pi, qwen, reasonix, dsh, plus Kagi. `autoclaw` is supported in code but its store is absent.
- `Writer.clean` still deletes an entire in-scope harness directory when `--overwrite=yes`, then regenerates from discovered sessions — effectively a purge of that harness, which can drop files whose sessions are no longer discovered.

## Work completed

- **Companion-style entries and update filtering** (`9638052`, `0dd4370`): tool-result blocks are skipped; assistant turns carrying tool calls/results or errors are marked `update` across JSON and SQLite stores; updates are dropped by default and rendered as `# update` when kept.
- **One global title flag** (`c2ea0ca`, `2c8af02`): `--[no-]titles` replaces `view --title`, `companion --no-titles` and `archive --no-title-generation`. `fm respond`, `--title-budget` and `.title-cache.tsv` are gone; Desert Ant Title generates both session titles and archive entry headings, enabled only when the provider resolves.
- **Simplified modes and filters** (`9d211c5`, `b2f26b5`, `6b58bb1`, `b6ef869`, `e3d5230`): `--purge` folded into `--overwrite=purge`; `--[no-]archives` is opt-out; `--only=update[s]` replaces `--only-prompts`; `--[no-]updates`, `--[no-]responses`, `--[no-]prompts`, `--[no-]temporary`, `--[no-]noise` and `--[no-]raw` are consistent opt-in/opt-out flags; `--only=` and `--[no-]dry | --dry-run` are global and mutually exclusive with the boolean entry filters.
- **Verified**: full test suite and build pass; global help shows all new options; `--only=updates` yields 90 update entries in the Cline session; sampled `archive` output has titled entry headings and 1 session title with titles, none with `--no-titles`.

## Still to do

### 1. `time` in archive metadata

`render.Writer.markdown` now passes the title filter but not `include_time = true`, so exported `.md` metadata still omits `time`. Add it and fold it into `sessionHash` so `--overwrite=changed` detects format changes.

### 2. Replace, do not purge

Constrain `Writer.clean` so `--overwrite=yes` replaces files for discovered sessions without deleting the whole harness directory. Stale files for sessions no longer discovered should survive unless `--overwrite=purge` is explicit. Preserve `archives/`, `cache/`, `duplicates/`, and the external-archive harness directories (`chatgpt`, `typingmind`) when `--no-archives` is passed.

### 3. Cover every installed harness

Verify each reader end to end with `ai-export view --json --harness=<id>` and a dry-run archive, especially hermes, freehand and dsh (including zstd transcripts), so the first regenerate creates their `~/AI` directories. Confirm Kagi still works without leaking `KAGI_SESSION`.

### 4. Run the regenerate

After the above are green:

```sh
./scripts/zig build
./scripts/zig build test
ai-export archive --dry-run --no-archives       # confirm discovery and counts
ai-export archive --overwrite=yes --no-archives # no --overwrite=purge
```

Verify: no harness directory was purged; new hermes/freehand/dsh files exist; sampled `.md` files have titled headings and `time`; update entries are absent; JSON `content_hash` values refreshed; `state.json` counts increase only by new sessions.

## Risks / follow-ups

- Title generation for ~1,000 sessions uses on-device Desert Ant Title with no on-disk cache; run with the provider available and budget for a slow first pass.
- `--overwrite=yes` regenerates attachments too; confirm no attachment loss in sampled harnesses.
- External archives (`chatgpt`, `typingmind`) are imported by default now; use `--no-archives` for a live-store-only run.
- `~/AI` is outside the repository; export files are not committed, only the code and this plan.
