# Add `ai-export session` and the new transcript template

* Assisted-by: OpenCode · DeepSeek V4.1 Flash <opencode-opencodego-deepseekv41flash@local>
* Companion: [1795906626356-ai-export-session-command.session.md](1795906626356-ai-export-session-command.session.md)

Status: implemented, awaiting inspection before commit

## Context

`~/Projects/vibes/skills/plans.md` records plan provenance in a companion file beside each plan. The companion used to be `.plans/<plan>.prompts.md`, written by hand from the prompt log. It needs to become a full session transcript (`.plans/<plan>.session.md`) produced by `ai-export`, and the same template has to replace the ad-hoc `### Prompt` / `### Answer` headings in every exported Markdown file. Because plan companions are committed, the transcript must be redacted before it leaves the tool.

## Decisions

| Question | Decision |
| --- | --- |
| Output | stdout only; no `--directory`, no files written by the command |
| Session selection | `--session=<id>`, else the current session from env markers, else newest session in the cwd |
| Template | each `# prompt: <title>` / `# response: <title>` / `# summary: <title>` heading followed by a JSON metadata block (`harness` or `agent`, `session`, optional `message`); `---` separates entries after the first; no `# session` block |
| Titles | Desert Ant Title by default, generated from the redacted body; `--no-titles` disables it |
| Message ids | shown as the JSON `message` key when the store has one; kept in the JSON metadata |
| Summaries | `# summary` with agent metadata (crush `is_summary_message`) |
| Cache | optional `--cache=<path>` JSON object with `titles` (`[harness, session, message, title]`) and `prunes` (`[harness, session, message, reason]`), kept outside the repository |
| Tool calls / reasoning | excluded; no include flags, by decision (use the harness/JSON source for those) |
| Identity | agent-detect `identify` recipe mode; required |
| Unresolved identity | `session` aborts; bulk export writes `unknown` and counts it |
| Redaction | gitleaks for technical secrets, then Desert Ant Redact for approved identity/financial categories; `--unsafe` skips both |
| Companion name | `<plan>.session.md`, keeping the plan's epoch-ms stem |
| Existing companions | `.prompts.md` files stay untouched; the change applies to new plans |

## Interface

```
ai-export session [--session=<session-id>] [--harness=<id>] [--cache=<path>] [--[no-]titles] [--only-prompts] [--unsafe]
```

- `--session=<id>` — exact session; searches every harness unless `--harness` narrows it.
- Omitted — `OPENCODE_SESSION_ID`, then `OPENCLAW_AGENT_SESSION_KEY`, then the newest session whose cwd matches the working directory for the harness agent-detect reports.
- `--cache=<path>` — reads a local `.json` cache of `[harness, session, message, title]` tuples and `[harness, session, message, reason]` prunes; cached titles are reused and new titles are written back.
- `--[no-]titles` — generate short heading titles with Desert Ant Title; enabled by default like redaction, `--no-titles` omits the suffix.
- `--only-prompts` — keeps the prompt entries (with their metadata) and omits responses and summaries.
- `--unsafe` — skips gitleaks secret scanning and prints a warning to stderr.
- Exit codes: 0 success, 1 runtime/detection/identity/redaction failure, 2 usage error.
- Dispatched before the export output-directory setup, so it never creates `~/Documents/AI` or `state.*.log`.

## Template

````
# prompt: <title>

``` json
{ "harness": "<harness-id>", "session": "<session-id>", "message": "<message-id>" }
```

...

---

# response: <title>

``` json
{ "agent": "<agent-id>", "session": "<session-id>", "message": "<message-id>" }
```

...

---

# summary: <title>

``` json
{ "agent": "<agent-id>", "session": "<session-id>", "message": "<message-id>" }
```

...
````

- There is no leading `# session` block; every entry carries a JSON metadata block below its heading.
- The `message` key is omitted when the store has no message id.
- `<agent-id>` is agent-detect's `agent_id` (`<harness>-<provider>-<model>`).
- A missing identity renders `unknown` in the bulk export; `session` aborts.
- The bulk export keeps the one-line `> Original: ...` duplicate link above the first entry.
- Bodies are verbatim and untruncated; only assistant text and crush summaries are emitted.
- Entries after the first are separated by `---`.
- Titles are a `session` feature; bulk `.md` exports keep the headings without titles.
- Tool calls, reasoning, system/developer messages and attachments are excluded by design. The JSON export mirrors the same text; consumers wanting raw parts should read the harness store.

## Implementation

### Model and readers

- `Message` gains `id`; `model.messageId` reads `id` / `message_id` / `messageId` / `msg_id` / `uuid`, including nested `payload` and `metadata`, and stringifies numeric ids.
- `model.parseModelPair` reads opencode/kilo's `{"id":...,"providerID":...}` blob or a plain model id.
- SQL projections now carry `id`, `provider` and `model`:
  - opencode v2 reads `session_message.id`, and text from either the inline `data.content` array (older v2) or `session_part` rows with `type='text'` (current desktop v2), with the legacy `message`/`part` pair still unioned in.
  - kilo groups text parts by `message.id`.
  - goose uses `message_id` when present, else `id`.
  - crush reads `messages.id`, `provider`, and `model_name` (falling back to `model`).
  - anythingllm and copilot have no provider/model metadata and render `unknown`.
- Session-level models are parsed into provider/model instead of leaving the raw JSON blob in `Session.model`.
- JSONL stores (codex, claude, ...) capture the first session header record, so the real session id, cwd and model are available for detection instead of the file stem.
- `readers.Select` (`id` and/or `cwd`) narrows collection, and SQL stores skip the per-session message query for non-matching rows.

### Identity

- `src/lib/identity.zig` locates `agent-detect` via `AGENT_DETECT`, then `~/Projects/vibes/agent-detect/zig-out/bin/agent-detect`, then PATH.
- Each distinct `(harness, provider, model)` runs `agent-detect identify --harness=... --provider=... --model=...`; successes and failures are cached for the run.
- `session` validates every response identity before printing and aborts with no stdout on failure.
- The bulk export writes `unknown` for unresolved triples and adds `unresolved identities` to the summary.

### Redaction

- `src/lib/redact.zig` runs `gitleaks stdin` with an embedded config passed through `GITLEAKS_CONFIG_TOML`; no external config file is required.
- gitleaks redacts technical secrets: provider API keys, access tokens, private keys, passwords, bearer tokens, JWTs and connection credentials.
- Desert Ant Redact then runs for the approved identity/financial categories only: `CREDIT_CARD`, `BANK_ACCOUNT`, `PASSPORT`, `GOVERNMENT_ID`, `DRIVERS_LICENSE`, `TAX_ID` and `SSN`. Its other labels are restored from the placeholder map; format guards keep known plan-id false positives intact.
- Missing CLI, non-zero exit, or malformed JSON aborts without printing unredacted text.
- `--unsafe` bypasses lookup and spawn and warns on stderr.

### Renderer

- `render.transcript` implements the shared template and is used by both `ai-export session` and `Writer.markdown`, so all exported `.md` files change to the new headings and metadata, with `---` between entries.
- `Message.kind` distinguishes text from summaries; crush's `is_summary_message` populates it. Summaries render `# summary: <title>` with agent metadata and are omitted by `--only-prompts`.
- `Options.title` appends the Desert Ant Title result to the heading; it receives the already-redacted body.
- `Options.pruned` skips matching harness/session/message tuples before identity resolution.
- `Cache` stores `titles` and `prunes`; `title.Cached` reads stored titles and appends newly generated ones, and `session` writes the cache after a successful render.
- `jsonDocument` adds `"id"` to each message; the schema stays `ai-export/2`.
- The duplicate `> Original:` line stays for quarantined copies.

### Files

| File | Change |
| --- | --- |
| `src/lib/model.zig` | message id, model pair, nested strings |
| `src/lib/normalize.zig` | message id extraction |
| `src/lib/readers.zig` | ids/providers/models, session_part support, JSONL headers, `Select` |
| `src/lib/render.zig` | shared template, identity resolver interface, JSON ids |
| `src/lib/identity.zig` | new: agent-detect resolution and cache |
| `src/lib/redact.zig` | new: gitleaks + Desert Ant category redaction |
| `src/lib/title.zig` | new: Desert Ant Title generator |
| `src/lib/exec.zig` | new: stdin/stdout/stderr child helper |
| `src/lib/session.zig` | new: command parsing, detection, cache loading/writing, output |
| `src/lib/cache.zig` | new: titles + prunes cache parser/writer |
| `src/main.zig` | `session` dispatch, writer identity resolver, summary counter |
| `src/transcript.test.zig`, `src/cache.test.zig` | template, id, model-pair and cache tests |
| `README.md`, `AGENTS.md` | command, template, requirements, companion rules |

### Docs and skills

- `README.md` documents the command, template, agent-detect and Desert Ant requirements, and the `.session.md` companion workflow.
- `AGENTS.md` records that identities come from agent-detect recipe mode and that committed companions are redacted `.session.md` files.
- `~/Projects/vibes/skills/plans.md` now names `<plan>.session.md`, links it as `> Session: [...]`, exports it with `ai-export session`, and keeps old `.prompts.md` companions untouched.

## Verification

- `./scripts/zig build` succeeds.
- `./scripts/zig build test` passes, including the new transcript/id/model-pair tests.
- `./scripts/zig build dist` cross-compiles all six targets.
- `./zig-out/bin/ai-export session --unsafe` prints the current session with `# prompt: <title>`/`# response: <title>` headings and harness/agent, session and message metadata.
- `./zig-out/bin/ai-export session --unsafe --no-titles` omits the title suffix.
- `./zig-out/bin/ai-export session --only-prompts --unsafe` keeps prompts with their metadata and omits responses and summaries.
- `./zig-out/bin/ai-export session --unsafe --cache=<path>` omits exactly the matching `[harness, session, message, reason]` prunes, reuses cached titles, and writes newly generated titles back to the cache.
- `./zig-out/bin/ai-export session` with gitleaks and Desert Ant installed redacts technical secrets and the approved identity/financial categories, leaves headings and metadata intact, and exits 0.
- `./zig-out/bin/ai-export session --session=nope --unsafe` exits 1 with `session not found`.
- A temp `--harness=opencode --output=/tmp/ai-export-check` run exports 25 sessions with the new template and `unresolved identities: 0`.
- A full temp run exports 567 sessions with `failed: 0`; `unresolved identities: 4605` come from archives and stores with no model metadata, which render `unknown` as designed.

## Deferred

- Direct agent-detect linkage and Desert Ant Redact embedding are both explored in [1795909376045-zero-external-deps.md](1795909376045-zero-external-deps.md). That plan keeps the binary and the CLI for now, and also inventories SQLite, zip handling and title generation.

## Follow-ups

- The companion was generated through the gitleaks + Desert Ant category path, with message bodies scanned and headings untouched. Review the output before committing.
- Commit `ai-export` and the separate `skills/plans.md` change independently, per commits.md and author.md.
- Existing `.prompts.md` companions are intentionally not renamed.
