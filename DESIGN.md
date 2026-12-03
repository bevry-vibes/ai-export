* Assisted-by: OpenCode · DeepSeek V4.1 Flash <opencode-opencodego-deepseekv41flash@local>
* Assisted-by: OpenCode · GLM 5.3 Flash <opencode-opencodego-glm53flash@local>

# design

## problem and goals

Export AI harness chats to plain Markdown and JSON files on disk, and print one session transcript for plan companions. The tool reads harness stores read-only, except for the explicit `ai-export noise delete` command. It never imports conversations into another harness and never needs an API key.

## history

The old Dorothy `ai-sync` command imported TypingMind JSON exports into AnythingLLM's SQLite database. That direction is gone. This project only exports harness chats to files, so the result is portable, greppable, and independent of any vendor's import format.

Harness discovery follows [agent-detect](https://github.com/bevry-vibes/agent-detect)'s session-store paths and Zig conventions. `agent-detect` remains the source of truth for which harnesses exist and where they keep their sessions; this project adds the transcript-reading and file-rendering half.

## architecture

- `src/lib/readers.zig` discovers file and SQLite session stores.
- `src/lib/normalize.zig` folds harness-specific message shapes into one form.
- `src/lib/render.zig` writes the Markdown transcript and the bulk archive files.
- `src/lib/dedupe.zig` collapses copies and records cross-harness duplicates.
- `src/lib/session.zig` prints one transcript for a plan companion.
- `src/lib/redact.zig`, `src/lib/title.zig`, and `src/lib/cache.zig` provide redaction, titles, and the local plan cache.
- `src/lib/noise.zig` and `src/lib/prune.zig` find and delete noise sessions.
- `src/main.zig` runs the archive pipeline and the action dispatch.

Session-store paths and message shapes come from [agent-detect](https://github.com/bevry-vibes/agent-detect). Provider and model identities come from `agent-detect identify` recipe mode; never reimplement or guess them. All modes read the stores read-only.

## supported stores

| Family | Harnesses |
| --- | --- |
| SQLite session stores | opencode (v2 + legacy parts), kilo, zcode, anythingllm, goose, crush (project-local), copilot (VS Code chat) |
| JSON session directories | cline, codewhale |
| JSONL transcript trees | codex, dsh (zstd-compressed), pi, qwen, reasonix, claude, autoclaw |

Adding a store is a table row in `src/lib/readers.zig`. Message-shape differences are handled in `src/lib/normalize.zig`, which folds strings, block arrays, nested `message`/`payload`/`request` objects, and `user`/`assistant`/`agent` role spellings into one shape.

The ZCode SQLite database at `~/.zcode/cli/db/db.sqlite` is authoritative. The legacy rollout JSONL files are not read because the database contains every rollout session and also sessions that have no rollout file. The reader uses the `session`, `message`, and `part` tables and accepts only text parts. Provider keys pass to agent-detect unchanged; agent-detect resolves the raw ZCode provider keys through the `zcode` provider variations.

## open items

Not covered yet: Claude Desktop's IndexedDB LevelDB store, Codex's secondary SQLite mirrors (the JSONL rollouts are used instead), Copilot CLI's empty-window JSONL, and harnesses with no local transcript such as Zed on this machine.

## output layout and naming

Output files live under `~/Documents/AI` by default.

```
~/Documents/AI/
├── opencode/
│   ├── 2026-08-13 20-11 - 7858be5c - Fixtures to JSON top weekly programming models.md
│   ├── json/
│   │   └── 2026-08-13 20-11 - 7858be5c - Fixtures to JSON top weekly programming models.json
│   └── attachments/          (created only when there are attachments)
│       └── 2026-08-13 20-11 - 7858be5c - Screenshot.png
├── cline/
├── kilo/
└── ...
```

The timestamp is the session's own creation time in UTC, rendered as `yyyy-mm-dd hh-mm`. The short id is a stable hash of the source session id. Titles keep human-readable spaces and punctuation; filesystem-hostile characters become spaces. When a source title is missing, truncated, or generic, the tool asks on-device `fm respond` for a single-line APFS-safe summary of the opening prompt; results are cached in `archives/.title-cache.tsv`.

## transcript format

The `.md` file uses one transcript template:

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

There is no leading `# session` block; every entry carries a JSON metadata block below its heading. The `message` key is omitted when the store has no message id. Entries after the first are separated by `---`. An identity agent-detect cannot resolve renders as `unknown`. `<agent-id>` is agent-detect's alphanumeric id (`<harness>-<provider>-<model>`, e.g. `opencode-opencodego-deepseekv41flash`), resolved per response so deliberate same-prompt/different-model comparisons stay readable.

`<title>` is the short Desert Ant Title result for that entry, generated from the redacted body. Titles are enabled by default for `ai-export session`, matching redaction; pass `--no-titles` to omit the `: <title>` suffix. Bulk `.md` exports keep the headings without titles.

Only assistant text is rendered. System and developer messages, reasoning, tool calls and tool results are excluded by design; `ai-export session` has no include flags for them. The `.json` file holds all metadata: session id, title, harness, provider, model, working directory, source store, timestamp, attachment records, and every message with its id, role and time. Kagi upload URLs are downloaded with the session cookie and written into the harness's `attachments/` directory; no other harness currently exposes attachment files.

## plan companions

`ai-export session` prints one session's transcript to stdout — no files, no attachments, no dedupe — for use as a plan's provenance companion:

```sh
ai-export session >> ".plans/<epoch-ms>-<slug>.session.md"
ai-export session --only-prompts >> ".plans/<epoch-ms>-<slug>.session.md"
```

The current session is detected from `OPENCODE_SESSION_ID` or `OPENCLAW_AGENT_SESSION_KEY`, then from the newest session whose cwd matches the working directory in the harness agent-detect reports. `--session=<id>` overrides it and `--harness=<id>` disambiguates. Several sessions sharing the newest minute, or an id present in more than one harness, abort with a list instead of guessing.

Pass `--cache=<path>` to keep a plan's working cache. It is a local, uncommitted `.json` file with two sections:

```json
{
  "titles": [
    ["opencode", "ses_...", "msg_...", "Short heading title"]
  ],
  "prunes": [
    ["opencode", "ses_...", "msg_...", "unrelated workstream"],
    ["opencode", "ses_...", "msg_...", "private"]
  ]
}
```

`titles` is maintained automatically: `ai-export` reuses a stored `[harness, session, message, title]` tuple instead of calling Desert Ant Title again, and appends new titles as it generates them. `prunes` is maintained by the agent writing the plan; each `[harness, session, message, reason]` tuple omits that message before rendering. Both tuples match exactly, so one cache can cover several sessions without affecting the wrong message. Keep the cache outside the repository (for example under `~/.local/share/ai-export/cache/`), update the prunes as the plan evolves, and pass the same `--cache` every time the companion is regenerated.

Existing `.prompts.md` companions stay as they are; new plans use `.session.md`. Never use `--unsafe` for a committed plan.

## redaction, titles, and identity

Every message body is passed through two on-device filters by default, leaving the heading and metadata lines intact. [gitleaks](https://github.com/gitleaks/gitleaks) redacts technical secrets: provider API keys and access tokens (OpenAI, Anthropic, GitHub, GitLab, Slack, Stripe, AWS, Google, Hugging Face, npm, PyPI, SendGrid), JWTs, private keys, bearer tokens, password assignments and credentials in connection URLs. [Desert Ant Redact](https://desertant.com/models/redact/) then redacts only the approved identity and financial categories: credit card, bank account, passport, government ID, driver’s license, tax ID and SSN. Every other Redact label is restored. `--unsafe` skips both filters and prints a warning; redaction failures abort without printing unredacted text. Titles then come from [Desert Ant Title](https://desertant.com/models/title/); `--no-titles` skips them. Title failures abort without printing a partial transcript. Every response identity must resolve with agent-detect, so a companion never carries a guessed model.

## external archives and duplicates

External archives (TypingMind JSON, Claude conversation exports, ChatGPT/OpenAI zip exports) are ingested with `--archive`; zip files are read in place, only their extracted contents are catalogued under `<output>/archives/<timestamp> - <harness>/`, and the transport zips are then moved to the Trash. For `--import-archives`, the maintainer relocates downloads into `archives/<timestamp> - <harness>/` first; the CLI only reads the paths it is given and never copies from the original download locations.

Within a harness, exact copies collapse and an older transcript that is contained in a longer one is merged away — including repeated short tasks that picked up a fresh session id but kept the same title and opening prompt. Copies with identical prompts but different answers are treated as model comparisons and kept without a conflict entry; other divergent copies are kept and listed in `<output>/conflicts.json`. Dedupe runs on every invocation, not only when archives are supplied. Between harnesses, copies are **never** merged — `<output>/duplicates.json` records each pair as `exact`, `extended`, or `variant`, with the harnesses, titles, ids, and how many extra messages one side has. It also records a `confidence` and a `reason`. Three import paths are high confidence: ChatGPT → TypingMind, TypingMind → AnythingLLM, and ChatGPT → AnythingLLM (the chain). Other pairs only get a low-confidence ordering by timestamp. Bogus 1970 timestamps in TypingMind exports are ignored when inferring direction. High-confidence copies are written to `<output>/duplicates/<harness>/` instead of the harness directory, so the originals stay uncluttered.

## noise filtering and deletion

Agent-detect noise is filtered out of archives by default. It matches the fixture-capture instructions (`agent-detect-dev fixtures capture`, `agent-detect fixtures capture`) and the repeated short probes (`reply with exactly`, `reply with the single word pong`, `reply ok`), case-insensitively in user messages. Other short tasks such as `Translate humanist to/from Indonesian` are ordinary conversations and go through consolidation.

Run `ai-export noise list` first. It groups matching sessions into **in our export and the harness**, **only in our export**, and **only in our harness**, with space-aligned columns (at least two spaces between columns): `harness  session id  cwd  keyword  N prompts  N responses  command to show session  command to delete session`. The show command is ready to run, e.g. `crush session show <id> --cwd <cwd>` (Crush keeps sessions in project-local stores). It considers both sources by default; pass `--from-harness` and/or `--from-export` to narrow what it reports.

After reviewing that output, run `ai-export noise delete --from-harness` and/or `--from-export` — at least one is required. Harness deletions go exclusively through each harness's own CLI/API, with one queue per harness running in parallel (sessions within a harness stay in order); Goose uses its single `session remove --regex` call where possible (`opencode session delete`, `kilo session delete`, `crush session delete`, `codex delete`, `cline history delete`, `goose session remove`); harness stores are never written to directly, and harnesses without a delete API are skipped and counted as ignored. Export deletions remove the session's Markdown, JSON and matching attachment files, sending them to the Trash where available. Both commands accept `--harness=<id>` and `--output=<dir>` to narrow the scope. The session running the command is excluded by its session id.

## kagi cache

Remote harnesses (Kagi) cache raw API responses under `<output>/cache/kagi/`. Branch message pages are keyed by branch id, revision time and message count, so revived or extended threads refetch automatically; attachments are keyed by URL. If a request fails, the newest cached raw response for that endpoint is reused instead of dropping the data. The cache is preserved by `--purge`.

## safety

Harness stores are never written to directly. `ai-export noise delete --from-harness` only invokes the harness's own delete API for noise sessions listed by `ai-export noise list`; harnesses without an API are left alone. All other harness data is never deleted, moved, or rewritten. Never create, modify, or overwrite a harness's config or auth files, and never set API keys. Generated files under the output directory are disposable.

## advanced options

An action is required for data operations: `archive`, `session`, or `noise`. A bare `ai-export` exits `2`; `--help` and `--version` still work alone. A usage error prints the help and closes with an `ERRORS:` section.

- `--output=<dir>` changes the destination (default: `~/Documents/AI`).
- `--harness=<id>` limits the run to one harness.
- `--import-archives` reads every archive under `<output>/archives/` in addition to the harness stores.
- `--purge` deletes harness directories and reports before writing.
- `--archive=<path>` ingests an ad-hoc external export. Repeat the option for more than one archive.
- `--kagi` fetches Kagi Assistant chats using the `KAGI_SESSION` cookie from the environment.
- `--kagi-share=<id>` fetches one public Kagi share.
- `--no-title-generation` skips `fm respond` title summaries.
- `--include-noise` keeps agent-detect fixture-capture sessions.
- `--dry-run` reports without writing.
- `--help` prints all options.

## development

Build with Zig 0.17.0:

```sh
./scripts/zig build
./zig-out/bin/ai-export --dry-run
./scripts/zig build test
./scripts/zig build dist
```

The compiler pin lives in `build.zig.zon`. `dist` cross-compiles the six release targets.

## exit status registry

The canonical exit statuses for `ai-export`.

| code | name | meaning |
| --- | --- | --- |
| 0 | success | the action completed |
| 1 | runtime failure | an input, tool, or write operation failed |
| 2 | usage error | an argument is unknown, conflicting, or incomplete |

## decision register

| decision | reason | reopen when |
| --- | --- | --- |
| Harness stores are read-only except `noise delete`. | User data must never be rewritten. | A harness adds a safe delete API and the policy changes. |
| Plan companions fail on an unresolved identity. | A companion must not carry a guessed model. | The policy changes. |
| Redaction uses gitleaks for secrets and approved Desert Ant categories for identity and financial data. | It keeps false positives out. | The approved category list changes. |
| The ZCode SQLite database is authoritative. | It contains every session, including sessions without rollout files. | ZCode removes the database or changes its schema. |
| An action is required; `ai-export archive` is the only archive entry point. | Explicit actions keep the CLI unambiguous. | The CLI gains a default action again. |