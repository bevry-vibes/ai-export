# Companion-style exports and full ~/AI regenerate

* Assisted-by: OpenCode · Hy4 Flash <opencode-opencodego-hy4flash@local>
* Companion: [1797241631810-export-regenerate-companion-style.companion.md](1797241631810-export-regenerate-companion-style.companion.md)

Status: **implemented and merged** — all code work and the full `~/AI` regenerate are complete. The full pass exceeded the 2-hour tool cap twice, so it was resumed harness by harness using the `harness`/`harness_queue` fields in `state.json`. Local work was merged with origin/main (`d81b7f8`), preserving the upstream session actions and the `2026.12.9-1` release.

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

### 1. `time` in archive metadata — done (`7f63ec6`)

`render.Writer.markdown` passes `include_time = true`, and a format marker in `sessionHash` invalidates older transcripts. Verified on a hermes export: metadata has `time`.

### 2. Replace, do not purge — done (`7f63ec6`)

`Writer.clean` only wipes directories under `--overwrite=purge`; `--overwrite=yes` leaves unrelated files in place. Verified with a stale file in a harness directory that survived an overwrite run.

### 3. Cover every installed harness — done

Dry-run archive discovered hermes 1, freehand 15 and dsh 1 sessions (dsh's zstd reader included); their `~/AI` directories will be created by this run. Kagi uses cached responses when `KAGI_SESSION` is absent.

### 4. Export defects found during the run — fixed (`7985125`)

- Freehand's first user message carries a `<context>…<project_instructions>…AGENTS.md…</context>` envelope before the real prompt. `normalize.cleanUserText` now strips a leading `<context>…</context>` block, so the first prompt is the human text only.
- `--overwrite=yes` keyed files by the generated stem (date + title), so a changed title produced a second file for the same session. `Writer.removeStaleStems` matches by the short hash of the **session id** and deletes older files for that id. Verified: the duplicate zcode and kilo pairs collapsed to one file each. Every harness has a session id — file stores fall back to the transcript filename stem, SQLite stores use row ids, Kagi uses API ids; only *message* ids can be absent, which DESIGN already documents.

### 5. Harness-aware progress (`7f46da7`)

`state.json` now includes `harness` (the harness currently being written) and `harness_queue` (the harnesses still to come), and sessions are written harness by harness so the ETA reflects the active sweep rather than an undifferentiated session count.

### 6. Injected-wrapper handling (`9eaa351`)

- Codex's first message (`# AGENTS.md instructions` + `<INSTRUCTIONS>` + `<environment_context>`) is now classified as `context: true` and rendered as `# context`, excluded by default and available via `--[no-]contexts` / `--only=contexts` alongside prompts, responses and updates.
- `<system-reminder>…</system-reminder>` blocks are stripped from every user message, including SQLite-backed harnesses (readers now route those through `normalize.cleanUserText`).
- Cline's `<user_input mode="…">…</user_input>` wrapper is removed around the prompt, leaving the human text.

Verified: a codex export shows no `# context` by default and exactly one with `--contexts`; kilo `.md` exports contain zero `<system-reminder>` blocks.

### 7. Full sweep — done

`ai-export archive --overwrite=yes` with titles and archives included ran across every harness. Final verification:

- **0 duplicated session ids** across all export directories (down from 140).
- **0 `# context` headings** by default; codex's injected envelope appears only with `--contexts`.
- **0 injected wrappers** in normal exports: the only `.md` containing `<user_input>`, `<system-reminder>` or `<context>` is the export of this workstream itself, where those strings are quoted in the conversation.
- Freehand's first prompt is the human text only; sampled Kilo/other `.md` files have titled headings and `time` in metadata.
- All harnesses were written, including new hermes (1), freehand (1) and dsh (1) directories; `state.json` reported the active harness and remaining queue throughout, ending with claude and an empty queue.

A scan found 140 duplicated session ids left over from exports made before the session-id fix (crush 75, chatgpt 28, cline 16, claude 10, anythingllm 6, opencode 2, pi 1, qwen 1, codewhale 1). A full `ai-export archive --overwrite=yes` with the fixed binary and titles is running; it removes stale files by session id as it writes.

After the above are green:

```sh
./scripts/zig build
./scripts/zig build test
ai-export archive --dry-run                      # confirm discovery and counts, including archives
ai-export archive --overwrite=yes                # no --overwrite=purge; archives included by default
# re-scan: no harness directory should contain two .md files with the same session-id hash
```

Verify: no harness directory was purged; new hermes/freehand/dsh files exist; sampled `.md` files have titled headings and `time`; update entries are absent; JSON `content_hash` values refreshed; `state.json` counts increase only by new sessions.

## Integration

`origin/main` had diverged with the session-archive/pin and session-listing/stdin features. The merge (`d81b7f8`) resolved conflicts in help, CLI dispatch and docs in favour of the global option model from this workstream while keeping the `session` action and its JSONL contract. Full test suite and build pass after the merge.

## Risks / follow-ups

- Title generation for ~1,000 sessions uses on-device Desert Ant Title with no on-disk cache; run with the provider available and budget for a slow first pass.
- `--overwrite=yes` regenerates attachments too; confirm no attachment loss in sampled harnesses.
- External archives (`chatgpt`, `typingmind`) are included in this regenerate; `--no-archives` would restrict it to live stores.
- `~/AI` is outside the repository; export files are not committed, only the code and this plan.
