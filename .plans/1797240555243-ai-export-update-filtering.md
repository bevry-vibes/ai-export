# ai-export: filter progress updates from responses

* Assisted-by: OpenCode · Hy4 Flash <opencode-opencodego-hy4flash@local>
* Companion: [1797240555243-ai-export-update-filtering.companion.md](1797240555243-ai-export-update-filtering.companion.md)

Status: **implemented** — tool-result leakage fixed, progress updates filtered by default with `--include-updates` to opt back in, Cline prompt wrappers stripped, and the downstream agent-detect companion regenerated and its plan history amended. Commits `9638052` and `0dd4370`.

## The directive

The committed companion for the Cline OpenCode transport plan in agent-detect contained raw tool-result JSON (`{"query":"edit:...","result":"...","success":true}`) rendered as `# prompt` entries. The owner called it garbage and asked for the root cause, then for ai-export to drop every "response" that is not a proper answer, to consider other harnesses, to add `--include-updates`, and to strip the bogus `<user_input>` / `<mode_notice>` HTML wrapper from Cline prompts.

## Root cause

- Cline stores tool results as `role: "user"` messages whose `content` block is a `tool_result` carrying a JSON **string** payload (`editor`: 14 of 165 tool results). `normalize.collectMessages` derived the role from the message only and flattened every `content`/`text`/`parts` key without checking block `type`, so those payloads became prompt bodies. Array-shaped tool results (`run_commands`, `read_files`, ...) were dropped by accident because `query`/`result`/`success` are not flatten keys — hence the inconsistency.
- `DESIGN.md` says tool calls and results are excluded by design; the implementation never enforced it. Freehand worked only because it labels tool results `role: "tool"`, which `roleOf()` rejects.
- Every heading in that companion was untitled because it had been generated with `--no-titles`.

## Work

### 1. Structural block filtering (`9638052`)

`normalize.contentText` now skips `tool_result`, `tool_use`, `thinking` and other non-text block types. A regression test covers string- and array-shaped tool results.

### 2. Updates are not responses (`0dd4370`)

- `model.Message` gained `update: bool`. `normalize` marks messages with tool-call/tool-result/error markers or `metadata.displayOnly`; SQLite readers add an `is_update` column derived from tool parts (OpenCode `tool`/`patch`, Kilo/ZCode `tool`/`patch`, Goose `toolRequest`/`toolResponse`, Crush `tool_call`/`tool_result`). AnythingLLM, Copilot and Hermes store no tool parts and report `0`.
- `render.entryText` drops updates by default across companions, views and archives. `--include-updates` / `--no-include-updates` opts in; kept updates get their own `# update` heading kind, which the companion parser and titler recognise.
- `view --json` applies the same filter, so Markdown and JSON views agree.

### 3. Cline prompt wrappers (`0dd4370`)

`cleanUserText` unwraps `<user_input mode="…">…</user_input>` and removes `<mode_notice>…</mode_notice>` blocks, leaving only what the user said. `DESIGN.md`, `README.md` and the CLI help were updated.

### 4. Downstream companion and history

The agent-detect companion was regenerated from scratch with the fixed binary and titles enabled: 12 entries (8 prompts + 4 real answers), all titled, no tool blobs, no wrappers, no progress lines, gitleaks clean. Its plan commit was amended to `71f27c6` and the three later commits replayed onto it (`b171e86`, `4a620c0`, `4c77792`). The four `b@lupton.cc` occurrences were left by decision — plain emails are outside the documented redaction scope.

## Verification

- `./scripts/zig build test` → pass (77 tests, 3 skipped); `./scripts/zig build` → pass.
- Cline session: 12 entries by default; with `--include-updates` → 8 prompts, 4 responses, 90 updates (verified in both `view` and a companion).
- OpenCode: 159 entries by default vs 370 with the flag; ZCode and Kilo readers are covered by the same SQL flag.
- Regenerated agent-detect companion: gitleaks clean; 12/12 headings titled; zero tool blobs, wrappers or progress text.

## Follow-ups

- Companions generated before this change still contain update entries; regenerate them from scratch (or prune the specific ids) to remove them.
- `ai-export inspect` remains raw by design and still shows tool blocks.
- Nested `# prompt` headings quoted inside a user message can be split into spurious companion entries by `parseEntries`; this plan's companion carries one such entry from the original bug report.
