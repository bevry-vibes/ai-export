# Companion-style exports and full ~/AI regenerate

* Assisted-by: OpenCode · Hy4 Flash <opencode-opencodego-hy4flash@local>
* Companion: [1797241631810-export-regenerate-companion-style.companion.md](1797241631810-export-regenerate-companion-style.companion.md)

Status: **planned** — no export files or code have been changed yet. This is the work order for the next batch.

## The directive

Regenerate the existing `~/AI` exports: do **not** purge; generate any new sessions and replace existing sessions with `--overwrite`. The resulting `.md` files must use the new companion-style format — titles generated automatically, entry headings and metadata matching plan companions — and `--no-titles` must move from the companion action into global `OPTIONS`. More harnesses are installed now, so every installed store must be handled.

## Current state (observed)

- `~/AI` has 17 generated harness directories and roughly 1,000 `.md` files (claude 186, chatgpt 145, kagi 149, crush 118, cline 110, typingmind 91, zcode 67, anythingllm/kilo 59 each, reasonix 38, goose 30, opencode 25, pi 15, qwen 10, copilot 2, codewhale 1, codex 1). `archives/`, `cache/` and `duplicates/` hold source/catalogue data.
- Sample exported `.md` uses the old format: bare `# prompt` / `# response` headings and metadata without `time`. Companions now use `# prompt: <title>` / `# response: <title>` / `# update: <title>` with `time` in the JSON block and updates filtered by default.
- `--no-titles` is currently parsed only in `companion`; `archive` has a different `--no-title-generation` that skips `fm respond` **session-title** summaries. Entry titles are not generated for archives: `render.Writer.markdown` calls `render.transcript` with `.{ .agent, .attachments }` only — no `TitleFilter` and no `include_time`.
- Installed stores on this host: opencode, kilo, zcode, cline, crush, goose, copilot, anythingllm, hermes, freehand, codex, claude, pi, qwen, reasonix, dsh, plus Kagi. `~/AI` has no directories yet for hermes, freehand or dsh — those are the new sessions the regenerate should add. `autoclaw` is supported in code but its store is not present here.
- `Writer.clean` currently deletes an entire in-scope harness directory when `--overwrite=yes`, then regenerates from discovered sessions. That is effectively a purge of that harness and could drop `.md` files whose sessions are no longer discovered (archived, deleted, or from an external archive not imported this run).

## Work

### 1. Global `--no-titles`

Move the flag from the companion action into the shared `OPTIONS` block in `help.zig`, parse it in `main.zig` for `archive` and in `view.zig` / `companion.zig` for those actions, and have each pass it to `render.Options`. Keep `--no-title-generation` for `fm respond` session titles but document the distinction: `--no-titles` disables per-entry Desert Ant titles in the `.md`, `--no-title-generation` disables generic session-title rewriting.

### 2. Archive entries match companion style

Give `render.Writer` a `TitleFilter` (using the same `title.Generator.apply` or cached cache as companions), set `include_time = true`, and reuse `render.entryText` so archive `.md` files get:

- `# prompt: <title>` / `# response: <title>` / `# update: <title>` headings,
- `time` in the metadata JSON block,
- the same default exclusion of progress updates.

Include generated titles and `time` in `sessionHash` so `--overwrite=changed` detects format changes too. Generate titles once per message via the existing cache rather than re-running Desert Ant Title for every harness.

### 3. Replace, do not purge

Constrain `Writer.clean` so `--overwrite=yes` replaces files for discovered sessions without deleting the whole harness directory. Stale files from sessions no longer discovered should survive unless `--purge` is explicitly passed. Preserve `archives/`, `cache/`, `duplicates/`, and the external-archive harness directories (`chatgpt`, `typingmind`) when `--import-archives` is not used.

### 4. Cover every installed harness

Inventory the stores above and verify each reader end to end with `ai-export view --json --harness=<id>` and a dry-run archive. Add or fix store rows/tests for hermes, freehand and dsh (including dsh's zstd transcripts) so the first regenerate actually creates their `~/AI` directories. Confirm Kagi still works without leaking `KAGI_SESSION`.

### 5. Run the regenerate

After code and tests are green:

```sh
./scripts/zig build
./scripts/zig build test
ai-export archive --dry-run                       # confirm discovery and counts
ai-export archive --overwrite=yes                 # no --purge, no --import-archives
```

Verify: no harness directory was purged; new hermes/freehand/dsh files exist; sampled `.md` files have titled headings and `time`; update entries are absent; JSON `content_hash` values refreshed; `state.json` counts increase only by new sessions.

## Risks / follow-ups

- Title generation for ~1,000 sessions may be slow and uses on-device Desert Ant; run with the cache warm and check availability first. If the provider is missing, fail loudly rather than writing untitled files by accident.
- `--overwrite=yes` regenerates attachments too; confirm no attachment loss in sampled harnesses.
- Existing external archives (`chatgpt`, `typingmind`) remain untouched unless `--import-archives` is passed.
- `~/AI` is outside the repository; export files are not committed, only the code and this plan.
