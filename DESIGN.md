* Assisted-by: OpenCode · DeepSeek V4.1 Flash <opencode-opencodego-deepseekv41flash@local>
* Assisted-by: OpenCode · GLM 5.3 Flash <opencode-opencodego-glm53flash@local>

# design

## problem and goals

Export AI harness chats to plain Markdown and JSON files on disk, maintain chronological plan companions, and inspect sessions. The tool reads harness stores read-only, except for the explicit `ai-export noise delete` and `ai-export session delete` commands. It never imports conversations into another harness and never needs an API key.

## history

The old Dorothy `ai-sync` command imported TypingMind JSON exports into AnythingLLM's SQLite database. That direction is gone. This project only exports harness chats to files, so the result is portable, greppable, and independent of any vendor's import format.

Harness discovery follows [agent-detect](https://github.com/bevry-vibes/agent-detect)'s session-store paths and Zig conventions. `agent-detect` remains the source of truth for which harnesses exist and where they keep their sessions; this project adds the transcript-reading and file-rendering half.

## architecture

- `src/lib/readers.zig` discovers file and SQLite session stores.
- `src/lib/normalize.zig` folds harness-specific message shapes into one form.
- `src/lib/render.zig` writes the Markdown transcript and the bulk archive files.
- `src/lib/dedupe.zig` collapses copies and records cross-harness duplicates.
- `src/lib/view.zig` prints one session or selected messages to STDOUT.
- `src/lib/companion.zig` parses, hydrates, prunes, and sorts plan companions.
- `src/lib/inspect.zig` emits raw OpenCode session and message payloads.
- `src/lib/redact.zig` and `src/lib/title.zig` provide redaction and titles for new companion entries.
- `src/lib/noise.zig` and `src/lib/prune.zig` find and delete noise sessions.
- `src/lib/session_delete.zig` builds and runs the per-harness delete command for explicit and noise deletes.
- `src/lib/pin_state.zig` reads the TUI, legacy Electron desktop, and Rune pin stores and writes the TUI pin file.
- `src/lib/rune_desktop.zig` closes/uncloses OpenCode Desktop session tabs and clears Desktop Hide marks in Rune's client SQLite state.
- `src/lib/session_actions.zig` lists, closes, uncloses, pins, unpins, and deletes selected sessions.
- `src/main.zig` runs the archive pipeline and the action dispatch.

Session-store paths and message shapes come from [agent-detect](https://github.com/bevry-vibes/agent-detect). Provider and model identities come from `agent-detect identify` recipe mode; never reimplement or guess them. All modes read the stores read-only except the explicit session and noise actions described below.

## supported stores

| Family | Harnesses |
| --- | --- |
| SQLite session stores | opencode (v2 + legacy parts), kilo, zcode, anythingllm, goose, crush (project-local), copilot (VS Code chat), hermes (`~/.hermes/state.db`) |
| JSON session directories | cline, codewhale, freehand |
| JSONL transcript trees | codex, dsh (zstd-compressed), pi, qwen, kimi-code (wire event log), omp (record stream), vibe (legacy sessions), reasonix, claude, autoclaw |

Adding a store is a table row in `src/lib/readers.zig`. Each row names platform roots (`home`, `data`, `config`, `app_data`) instead of hard-coded home paths, so `XDG_DATA_HOME`/`XDG_CONFIG_HOME` work on Linux, macOS keeps `~/Library/Application Support`, and Windows uses `%USERPROFILE%`, `%APPDATA%`, and `%LOCALAPPDATA%`. Windows store paths and their SQLite schemas were validated on Windows 10 x86_64. Message-shape differences are handled in `src/lib/normalize.zig`, which folds strings, block arrays, nested `message`/`payload`/`request` objects, and `user`/`assistant`/`agent` role spellings into one shape. Qwen's delegated `subagents/` transcripts reuse the parent session id and are not read; the `chats/` transcript is authoritative.

SQLite store paths audited against [agent-detect](https://github.com/bevry-vibes/agent-detect) and the harnesses' own data roots:

| harness | macOS | Linux | Windows |
| --- | --- | --- | --- |
| opencode | `~/.local/share/opencode/opencode.db`, then `~/Library/Application Support/opencode/opencode.db` | `$XDG_DATA_HOME/opencode/opencode.db` or `~/.local/share/opencode/opencode.db` | `~/.local/share/opencode/opencode.db` |
| kilo | `~/.local/share/kilo/kilo.db`, then `~/Library/Application Support/kilo/kilo.db` | `$XDG_DATA_HOME/kilo/kilo.db` or `~/.local/share/kilo/kilo.db` | `~/.local/share/kilo/kilo.db` |
| goose | `~/.local/share/goose/sessions/sessions.db` | `$XDG_DATA_HOME/goose/sessions/sessions.db` or `~/.local/share/goose/sessions/sessions.db` | `%APPDATA%\Block\goose\data\sessions\sessions.db`, then `%APPDATA%\Block\goose\sessions\sessions.db` |
| zcode | `~/.zcode/cli/db/db.sqlite` | same | same |
| hermes | `~/.hermes/state.db` | same | same |
| anythingllm | `~/Library/Application Support/anythingllm-desktop/storage/anythingllm.db` | `$XDG_CONFIG_HOME/anythingllm-desktop/storage/anythingllm.db` or `~/.config/anythingllm-desktop/storage/anythingllm.db` | `%APPDATA%\anythingllm-desktop\storage\anythingllm.db` |
| copilot | `~/Library/Application Support/Code/User/globalStorage/github.copilot-chat/session-store.db` | `$XDG_CONFIG_HOME/Code/User/globalStorage/github.copilot-chat/session-store.db` or `~/.config/Code/User/globalStorage/github.copilot-chat/session-store.db` | `%APPDATA%\Code\User\globalStorage\github.copilot-chat\session-store.db` |
| crush | `<project>/.crush/crush.db` | same | same |

File-store rows (`cline`, `codewhale`, `freehand`, `dsh`, `autoclaw`, `codex`, `claude`, `pi`, `qwen`, `kimi-code`, `omp`, `vibe`) are home-relative on all three systems; `reasonix` reads `~/.reasonix/projects` on macOS/Linux and `%APPDATA%\reasonix\projects` on Windows. The Windows rows were validated against the harnesses that were installed on Windows 10. OpenCode v2 archived sessions stay out of general discovery. An explicit session id still reads them, so historical plan companions can hydrate missing timestamps.

Kimi Code stores each session under `~/.kimi-code/sessions/<workspace>/session_<id>/agents/main/wire.jsonl`, with identity/title/cwd timestamps in the sibling `state.json`. Only `context.append_message` rows whose `origin.kind` is `user` are prompts (injections are skipped); assistant text comes from `content.part` `part.type=text` events grouped by `stepUuid` and emitted at `step.end` (using `messageId` when present, otherwise the step uuid), while `think` parts are ignored. `llm.request` supplies the provider/model pair per step and session, and `finishReason` values `tool_use`/`error`/`interrupted`/`aborted` mark an update. Older states without `id`/`title` fall back to the session directory name and prompt-derived title, and accept `workDir` as the cwd.

OMP stores JSONL record streams under `~/.omp/agent/sessions/<workspace>/`; `__advisor.jsonl` sidecars are skipped. The `session` header carries the id/timestamp/cwd, `title`/`title_change` records supply the latest non-empty title, and `model_change` (`provider/model`) is a fallback for assistant rows. Messages use the outer record's `id` and `timestamp`, keep user and assistant text only, drop `toolResult`/`developer` rows, and reject thinking/`toolCall` blocks through normalization. `stopReason` values `toolUse`/`error`/`aborted` mark updates; inner assistant provider/model fields are preserved, otherwise the model split falls back to the latest `model_change`.

Vibe reads legacy session directories under `~/.vibe/logs/session/session_*/` (`messages.jsonl` plus sibling `meta.json` for session id, `start_time`, `environment.working_directory` and title). Injected rows are skipped, tool rows and assistant rows with no display content are omitted, and messages inherit the session `start_time` because legacy rows carry no timestamps. Provider/model stay empty because the legacy config carries no active model; no guess is made from the harness name.

Reasonix reads `<reasonixHome>/projects/<project>/sessions/*.jsonl` and the sibling `<file>.jsonl.meta` for id, `created_at`, optional `provider/model` (split on the first slash), and preview; `*.events.jsonl` snapshots are skipped. User rows prefer `raw_content` over the wrapped `content`, system/tool rows and tool-only assistants are dropped, and assistant rows carrying `tool_calls` alongside content are marked updates. Assistant rows without a store timestamp keep an empty time; user rows keep their `createdAt` epoch milliseconds.


The ZCode SQLite database at `~/.zcode/cli/db/db.sqlite` is authoritative. The legacy rollout JSONL files are not read because the database contains every rollout session and also sessions that have no rollout file. The reader uses the `session`, `message`, and `part` tables and accepts only text parts. Provider keys pass to agent-detect unchanged; agent-detect resolves the raw ZCode provider keys through the `zcode` provider variations.

Freehand keeps one directory per session under `~/.freehand/sessions/<id>/`; the terminal and desktop interfaces share the store.
`transcript.json` is an `items` envelope of `role`/`content` records — tool results are not exported, matching the other stores' text-only shapes — while the `session.json` and `config.json` siblings carry the id/cwd/created stamp and the model/transport/`api_base` the session ran with.
The transport is never a provider identity on its own: a known preset endpoint host folds first (`openrouter.ai` → openrouter, `generativelanguage.googleapis.com` → google, `amazonaws.com` → amazon-bedrock, `.ai.azure.com` → azure-foundry, …), then the transport's own provider (`anthropic`, `openai-responses` → openai, `copilot` → github-copilot with its `auto` selector folded to copilotfusion for recipe resolution); an `openai-chat` transport on an unknown host stays unresolved.
Agent-detect recipe mode still canonicalizes the final identity, as everywhere else. A `.trashed-at` sibling marks a runtime-deleted session and excludes it from discovery.

Hermes keeps one canonical SQLite store at `~/.hermes/state.db` (the default profile; profile-scoped/HERMES_HOME stores are not read yet). The `sessions` table is authoritative for id/title/start/cwd/model/billing provider; the `messages` table carries the display text. The reader uses `billing_provider` as the provider and `model` as the model string, so agent-detect resolves the Nous portal identity from the raw model (e.g. `upstage/solar-mini-4-5:free` → `hermes-nous-solarmini45`). Timestamps are Unix seconds (REAL) and are converted to ISO UTC in SQL. It exports user/assistant text and excludes `role='tool'` rows, tool-call-only assistants with empty content, and `_compressed_summary=1` rows; the live log uses `active=0`/`compacted=1`, so the reader deliberately does not filter on those inverted flags. Duplicate compacted rows are retained as stored. Current-session detection reads `HERMES_SESSION_ID` or `HERMES_SESSION_CHAT_ID` before stale OpenCode/OpenClaw markers; discovery falls back to the newest Hermes session for the cwd via agent-detect.

## open items

Not covered yet: Claude Desktop's IndexedDB LevelDB store, Codex's secondary SQLite mirrors (the JSONL rollouts are used instead), Copilot CLI's empty-window JSONL, harnesses with no local transcript such as Zed on this machine, Hermes profile-scoped stores and hosted-room/foreign session ids (only the default `~/.hermes/state.db` is read), and Vibe's unified session layout (legacy `~/.vibe/logs/session/session_*` sessions are read).

## output layout and naming

Output files live under `~/AI` by default.

```
~/AI/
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

The timestamp is the session's own creation time in UTC, rendered as `yyyy-mm-dd hh-mm`. The short id is a stable hash of the source session id. Titles keep human-readable spaces and punctuation inside the title; filesystem-hostile characters become spaces, and trailing whitespace and punctuation are stripped from filenames. When a source title is missing, truncated, or generic, Desert Ant Title turns the opening prompt into a single-line filesystem-safe summary, gated by the global `--[no-]titles` flag. There is no `fm respond` dependency and no title cache — titles are regenerated by the same provider on every run.

By default an existing Markdown/JSON pair is left alone when the session's `content_hash` still matches the latest store data; missing or changed sessions are written. `--overwrite` (or `--overwrite=yes`) clears the selected harness directories and regenerates every selected session, `--overwrite=changed` is the default, and `--overwrite=no` (or `--no-overwrite`) never modifies an existing pair. `--overwrite=purge` deletes every generated harness directory and report, including other harnesses; `archives/` and `cache/` are always preserved.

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

# update: <title>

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

There is no leading `# session` block; every entry carries a JSON metadata block below its heading. `# update` marks an intermediate turn or error kept by `--updates`, and `# context` marks a harness-injected envelope kept by `--contexts`. The `message` key is omitted when the store has no message id. Entries after the first are separated by `---`. An identity agent-detect cannot resolve renders as `unknown`. `<agent-id>` is agent-detect's alphanumeric id (`<harness>-<provider>-<model>`, e.g. `opencode-opencodego-deepseekv41flash`), resolved per response so deliberate same-prompt/different-model comparisons stay readable.

`<title>` is the short Desert Ant Title result for that entry, generated from the redacted body. `ai-export companion` fills missing titles; the global `--no-titles` skips generation. Bulk `.md` exports keep the headings without titles.

Only assistant text is rendered. System and developer messages, reasoning, tool calls and tool results are excluded by design; `view` and `inspect` exclude summaries as well.

An assistant message is an **update**, not a proper answer, when its store marks it `displayOnly`/error, when its finish/stop reason is `tool_use`/`toolUse`/`error`/`aborted`/`interrupted` (Kimi, OMP and other JSON stores), when its content carries camelCase or snake_case tool-call/tool-result blocks (`toolCall`/`toolUse`/`toolResult`, `tool_calls` arrays, Qwen/Gemini `functionCall`/`functionResponse` parts: Cline, Codex, Claude, Freehand, Qwen, OMP, Vibe, Reasonix and the other JSON stores), or when it has a tool part in a SQLite store (OpenCode, Kilo, ZCode, Goose, Crush). Qwen `thought` parts are excluded like reasoning blocks. Rendering drops updates by default, leaving prompts and final answers; `--updates` keeps them as `# update` entries, distinct from answers. Cline's `<user_input>` wrapper and `<mode_notice>` injections are stripped from prompt bodies. The `.json` file holds all metadata: session id, title, harness, provider, model, working directory, source store, timestamp, attachment records (with relative `attachments/<file>` output paths), and every message with its id, role, time, and `update`/`context` flags when set. It starts with a `content_hash` (schema `ai-export/3`) over that data, excluding output paths; `--overwrite=changed` uses it to skip an unchanged pair. Downloaded attachments are linked from the Markdown: after the originating message when the source gives a message id, otherwise under a final `# attachments` section. Kagi upload URLs are downloaded with the session cookie and written into the harness's `attachments/` directory; no other harness currently exposes attachment files.

## plan companions

`ai-export companion` creates or updates a flat, chronological companion. New companions use `.companion.md`; legacy `.session.md` files are accepted and updated in place without renaming.

```sh
ai-export companion .plans/<epoch-ms>-<slug>.companion.md
ai-export companion .plans/<epoch-ms>-<slug>.session.md
```

The current session is detected from `OPENCODE_SESSION_ID` or `OPENCLAW_AGENT_SESSION_KEY`, then from the newest session whose cwd matches the working directory in the harness agent-detect reports. `--session=...[<harness-id>/]<session-id>` adds whole sessions and `--message=...[[<harness-id>/]<session-id>/]<message-id>` adds specific messages; both may be repeated, and selections are additive. `--[no-]inherit` applies to companion, view, and inspect: disabling it prevents the detected current session from being added and leaves the companion's session set alone for surgical and prune-only updates. Existing session ids in the companion are still hydrated when their store is available locally.

### companion entries

Each prompt, response, or summary is a standalone entry:

````md
# prompt: <title>

``` json
{ "harness": "<harness>", "session": "<session-id>", "message": "<message-id>", "time": "2026-12-04T06:48:12.123Z" }
```

<body>
````

- `time` is ISO 8601 UTC with milliseconds. It is omitted when the source has no canonical timestamp; no Git, file mtime, or current-time fallback is ever written.
- Titles live in the heading. Missing titles are generated from the body; existing titles are never replaced.
- Entry bodies are immutable. Existing entries are never re-rendered or re-redacted. Only missing `time` and title metadata is filled. Updates already in a companion are removed only by an explicit prune or by regenerating the companion from scratch.
- Missing messages from locally available sessions are added.
- Entry identity is `(harness, session, message)`. Entries without a message id are left alone with a warning.

### pruning

The local per-companion prune cache is the source of truth:

```text
<data>/ai-export/companions/<stem>.prune.json
```

On Linux this is `$XDG_DATA_HOME/ai-export/companions/...` or `~/.local/share/ai-export/companions/...`; macOS uses `~/Library/Application Support/ai-export/companions/...`; Windows uses `%LOCALAPPDATA%\ai-export\companions\...`. The file is created with user-only permissions where supported, is never committed, and is not portable between machines because session stores are machine-bound.

```json
{
  "version": 1,
  "prunes": [
    ["opencode", "ses_...", "msg_...", "unrelated workstream"]
  ]
}
```

Rules:

- An entry in the cache is removed from the companion.
- A locally available, non-pruned message missing from the companion is added.
- A missing message that is pruned is omitted; it is already absent.
- `--prune=...[[<harness-id>/]<session-id>/]<message-id>` adds a prune and updates the companion. A bare message resolves through the companion first, then local sessions.
- `--[no-]inherit` controls current-session inheritance; disabling it prevents a prune update from appending unrelated entries.
- `--unprune=...[[<harness-id>/]<session-id>/]<message-id>` removes the prune and restores the message when its session is available.
- `--prunes` lists the full local cache as JSONL objects with `harness`, `session`, `message`, and `reason`.

### legacy cache migration

The old `session` cache is detected deterministically from the companion stem:

1. `<data>/ai-export/cache/<stem>.json`
2. `<home>/.local/share/ai-export/cache/<stem>.json`

When the new prune cache does not exist, titles fill missing headings and prunes seed the new cache. After the new prune cache is written, the legacy cache file or files are deleted. A dry run never imports or deletes. Legacy caches outside these paths are not detected.

### sorting

- If any entry lacks `time`, do not sort. Existing entries keep their order and new entries append at the end.
- If every entry has `time`, sort automatically by `time` ascending. Equal timestamps keep their previous relative order.
- The update that fills the last missing timestamp performs the first sort.

### JSON representation

`ai-export companion <path> --json` writes or updates the companion, then emits one JSONL object per message in the representation. `--json=changes` emits only `added` and `pruned`. `--json --dry` emits the same representation without writing.

```json
{"harness":"opencode","session":"ses_...","message":"msg_...","body":"...","time":"2026-12-04T06:48:12.123Z","title":"...","redactions":null,"state":"kept"}
```

`state` is `kept`, `added`, or `pruned`, computed against the projected prune set after this invocation's `--prune`/`--unprune` changes. `pruned` only appears for entries that were in the companion. Prune-cache-only entries that were never in the companion are omitted. `redactions` is true or false only when the raw source is local and the companion body exists after the operation; it is null for pruned entries, projected additions under a dry run, and unavailable sources.

### view and inspect

`ai-export view` is the raw session viewer. It has no cache or pruning, and redaction is applied only with `--redact`. Entry titles are generated by default when Desert Ant Title is available; the global `--no-titles` disables them. `--json` emits `harness`, `session`, `message`, `type`, `time`, and `body`, with optional `title` and `redactions` keys when those flags are used. `--session` and `--message` may each be repeated, and selections are additive. `--[no-]inherit` controls whether the detected current session is used when no session is selected. `--message` selects `[[<harness-id>/]<session-id>/]<message-id>`, and the global `--only=prompt|prompts|response|responses|update|updates|context|contexts` filters entries; it cannot be combined with `--[no-]updates`, `--[no-]contexts`, `--[no-]responses` or `--[no-]prompts`. `--updates` keeps intermediate turns and errors; by default they are filtered from both Markdown and `--json` output.

`ai-export inspect` emits raw harness JSONL. It uses `type: session|message|response` and includes `time` and `raw`. `--raw` emits only the bare store payloads. `--session` and `--message` may each be repeated, and selections are additive. `--[no-]inherit` controls whether the detected current session is used when no session is selected. Raw capture currently supports OpenCode; other harnesses report that raw inspection is not supported yet.

Never commit `view` output. The companion action is the only committed path and it redacts new entries.

## session listing, close, pin, and delete

`ai-export session` lists and changes session state in the harness. Selectors are positional or repeated `--session=...[<harness-id>/]<session-id>`. The action uses this selection order: explicit `--session`, `--stdin`, `--harness`, then the detected current harness unless `--no-inherit` is set. If no selection remains, the command returns a usage error.

Listings are `all`, `closed`, `unclosed`, `pinned`, and `unpinned`. They emit one JSONL object per session with only `harness` and `session`, sorted by harness and session id. `--stdin` reads those objects for `close`, `unclose`, `pin`, `unpin`, and `delete`. The old archive action names are intentionally not accepted.

```sh
ai-export session unpinned --harness=opencode | ai-export session close --stdin
ai-export session closed --harness=opencode | ai-export session unclose --stdin
ai-export session pinned --harness=opencode | ai-export session unpin --stdin
```

`close` and `unclose` manage the local OpenCode Desktop (Rune) client state, not the server's legacy `time_archived` field or server session database. `close` mirrors Desktop's Close tab for tab-bearing windows (`opencode.window.<id>.dat` rows): it removes matching sidecar session tabs from `tabs`, removes their `tabs.info` entries, appends them to `tabs.closed` (newest last, deduplicated by session, capped at 100), and updates `tabs.recent` / `lastActiveUrl` when the closed tab was active. The session stays on the server and is not marked Desktop-hidden. `unclose` restores the newest matching `tabs.closed` entry at its saved index (putting title/directory back into `tabs.info` and making it the recent/active page), removes closed entries, and clears any Desktop Hide marks for the session in `opencode.global.dat`'s `session.preferences` (`hidden`, `hiddenUntilReply`, `hiddenUntil`) so the reopened session is visible in the Recent sidebar. `muted` is a separate preference and is never touched. A session counts as closed in listings when it has a closed tab entry (and is not open in any window) or carries any Desktop Hide mark; mute does not count. A legacy OpenCode id that is absent from `session_v2` is reported as `ignored`, so a bulk pipeline can finish cleanly.

Rune holds its client SQLite database under an exclusive lock while the app runs. Actual `close` and `unclose` writes require OpenCode Desktop to be quit first; otherwise the row fails with an actionable locked message. Listings and `--dry-run` read a temporary snapshot of the database and its WAL/journal sidecars when locked. Writes use a single `sqlite3` transaction (`INSERT OR REPLACE INTO state`).

The pinned set is the union of the OpenCode TUI `<state>/opencode/session.json` ids and the OpenCode desktop client databases: the legacy Electron desktop's `<app-data>/ai.opencode.desktop*/drafts.sqlite` and Rune's `<app-data|data>/rune-opencode*/opencode.sqlite` (channel and profile suffixes such as `.stable`, `.beta`, and `.pr-*` are discovered by scanning the platform roots). Both desktop generations store `navigation.pins` under `opencode.global.dat` in their own `state` table, so the desktop apps keep separate pin sets and ai-export reads all of them. Listings only read these stores; if a present pin store cannot be read, the listing fails instead of guessing. Rune holds an exclusive SQLite lock while running, so a locked database is read from a temporary snapshot of the database and its WAL/journal sidecars.

`pin` and `unpin` update the OpenCode TUI client preference at `<state>/opencode/session.json`, where `<state>` is `$XDG_STATE_HOME` or `~/.local/state`. They keep unrelated keys and existing pins, add or remove the session id, and write atomically. OpenCode has no pin API and Rune Desktop keeps a separate SQLite store, so Rune pin writing is not supported; use the upstream request ([anomalyco/opencode#69295](https://github.com/anomalyco/opencode/issues/69295)) instead of writing its database. Closing or unclosing does not change pins or mute.

`delete` uses the harness's own CLI/API and the same `src/lib/session_delete.zig` path as `ai-export noise delete`. OpenCode uses `opencode session delete`, Kilo `kilo session delete`, Crush `crush session delete --cwd`, Codex `codex delete`, and Cline `cline history delete --session-id`; Goose is skipped because its CLI only confirms interactively. The current session is refused. A harness-only bulk delete requires `--stdin` or explicit selectors. `--dry-run` reports without calling the harness.

`ai-export noise delete` keeps its discovery, per-harness queues, and export cleanup, but calls the shared delete module for every candidate, so the explicit and noise paths cannot drift.

## redaction, titles, and identity

`ai-export companion` passes every new message body through two on-device filters before writing it, leaving the heading and metadata lines intact. [gitleaks](https://github.com/gitleaks/gitleaks) redacts technical secrets: provider API keys and access tokens (OpenAI, Anthropic, GitHub, GitLab, Slack, Stripe, AWS, Google, Hugging Face, npm, PyPI, SendGrid), JWTs, private keys, bearer tokens, password assignments and credentials in connection URLs. [Desert Ant Redact](https://desertant.com/models/redact/) then redacts only the approved identity and financial categories: credit card, bank account, passport, government ID, driver’s license, tax ID and SSN. Every other Redact label is restored. Titles then come from [Desert Ant Title](https://desertant.com/models/title/); the global `--no-titles` skips them. `view --redact` applies the same filters on demand, and failure aborts without output. The official Desert Ant CLI (`desertant` or `da`, overridden by `DESERTANT`) provides both Redact and Title on macOS, Linux, and Windows since CLI 1.0.0 (core 7.0.0); models download on first use. A command keeps one `desertant mcp --quiet` session open for Title and Redact so each model loads once per run, and falls back to one-shot CLI calls if the MCP session cannot start or fails. When the CLI is missing, `companion` prints one warning and omits missing titles rather than failing; a CLI that runs and then fails leaves the entry untitled. Every response identity must resolve with agent-detect, so a companion never carries a guessed model.

## external archives and duplicates

External archives (TypingMind JSON, Claude conversation exports, ChatGPT/OpenAI zip exports) are ingested with `--archive`; zip files are read in place with Zig's zip reader (no `unzip` dependency), only their extracted contents are catalogued under `<output>/archives/<timestamp> - <harness>/`, and the transport zips are then moved to the Trash. For `--archives`, the maintainer relocates downloads into `archives/<timestamp> - <harness>/` first; the CLI only reads the paths it is given and never copies from the original download locations. Archive import is **enabled by default**: a plain `ai-export archive` also reads `archives/`; pass `--no-archives` to read only live harness stores.

Within a harness, a repeated session id always collapses to one transcript — the best copy is kept, and divergent same-id copies are listed in `<output>/conflicts.json`. Exact copies collapse and an older transcript that is contained in a longer one is merged away — including repeated short tasks that picked up a fresh session id but kept the same title and opening prompt. Copies with identical prompts but different answers are treated as model comparisons and kept without a conflict entry; other divergent copies are kept and listed in `<output>/conflicts.json`. Dedupe runs on every invocation, not only when archives are supplied. Between harnesses, copies are **never** merged — `<output>/duplicates.json` records each pair as `exact`, `extended`, or `variant`, with the harnesses, titles, ids, and how many extra messages one side has. It also records a `confidence` and a `reason`. Three import paths are high confidence: ChatGPT → TypingMind, TypingMind → AnythingLLM, and ChatGPT → AnythingLLM (the chain). Other pairs only get a low-confidence ordering by timestamp. Bogus 1970 timestamps in TypingMind exports are ignored when inferring direction. High-confidence copies are written to `<output>/duplicates/<harness>/` instead of the harness directory, so the originals stay uncluttered.

## noise filtering and deletion

Agent-detect noise is filtered out of archives by default. It matches fixture-capture commands (`agent-detect-dev fixtures capture`, `agent-detect fixtures capture`) when the first real prompt starts with `run`, regardless of how many progress or follow-up responses the harness recorded, and the repeated short probes (`reply with exactly`, `reply with the single word ...`, `reply ok`), case-insensitively in user messages. Harness context envelopes, summary entries, and intermediate/error/tool update turns are ignored: only real prompts and final responses count, and a noisy short-probe prompt is filtered when it has no distinct final response or one distinct final response. Other short tasks such as `Translate humanist to/from Indonesian` are ordinary conversations and go through consolidation.

Run `ai-export noise list` first. It groups matching sessions into **in our export and the harness**, **only in our export**, and **only in our harness**, with space-aligned columns (at least two spaces between columns): `harness  session id  cwd  keyword  N prompts  N responses  command to show session  command to delete session`. The show command is ready to run, e.g. `crush session show <id> --cwd <cwd>` (Crush keeps sessions in project-local stores). It considers both sources by default; pass `--from-harness` and/or `--from-export` to narrow what it reports.

After reviewing that output, run `ai-export noise delete --from-harness` and/or `--from-export` — at least one is required. Harness deletions go exclusively through each harness's own CLI/API, with one queue per harness running in parallel (sessions within a harness stay in order; every harness uses one delete call per session: `opencode session delete`, `kilo session delete`, `crush session delete`, `codex delete`, `cline history delete`); the per-session delete path is shared with `ai-export session delete`, harness stores are never written to directly, and harnesses without a delete API are skipped and counted as ignored. Goose is skipped because its CLI asks for an interactive confirmation and has no non-interactive `--yes` flag (aaif-goose/goose#13777). On Windows a resolved `.cmd` or `.bat` shim starts through `cmd.exe`, because `CreateProcess` cannot run batch files. Export deletions remove the session's Markdown, JSON and matching attachment files, sending them to the Trash where available (`trash` on macOS, `gio trash` or `trash` on Linux, the Recycle Bin on Windows; permanent deletion after a warning if the Recycle Bin call fails). Both commands accept `--harness=<id>` and `--output=<dir>` to narrow the scope. The session running the command is excluded by its session id.

## kagi cache

Remote harnesses (Kagi) cache raw API responses under `<output>/cache/kagi/`. Branch message pages are sorted oldest-first before rendering, keyed by branch id, page cursor, revision time and message count so pages cannot poison each other, and revived or extended threads refetch automatically; attachments are keyed by URL. If a request fails, the newest cached raw response for that page is reused instead of dropping the data. Kagi marks temporary threads with a non-empty `temporary_duration` (`24h`, `7d`, or `30d`); they are omitted from the export unless `--temporary` is passed. The cache is preserved by `--overwrite=purge`; a full purge without `--kagi` removes the generated Kagi directory, and a later run with `KAGI_SESSION` regenerates it from the remote source.

## safety

Harness session stores are never written to directly. `ai-export noise delete --from-harness` and `ai-export session delete` only invoke the harness's own delete API; harnesses without an API are left alone. `ai-export session close` and `unclose` write only OpenCode Desktop's client state (`opencode.window.<id>.dat` tab rows and `session.preferences` hide marks in Rune's `opencode.sqlite`), never OpenCode's server session store. `ai-export session pin` and `unpin` write only the OpenCode TUI client preference file, never a session store or the Rune database. Session listings read the OpenCode TUI and desktop state databases (copying a locked desktop database to a temporary snapshot when needed) without modifying them. All other harness data is never deleted, moved, or rewritten. Never create, modify, or overwrite a harness's config or auth files, and never set API keys. Generated files under the output directory are disposable.

## advanced options

An action is required for data operations: `archive`, `session`, or `noise`. A bare `ai-export` exits `2`; `--help` and `--version` still work alone. A usage error prints the help and closes with an `ERROR:` line.

- `--output=<dir>` changes the destination (default: `~/AI`).
- `--harness=<id>` limits every source to one harness, including archive import and Kagi.
- `--[no-]archives` reads every archive under `<output>/archives/` in addition to the harness stores; enabled by default, and `--no-archives` disables it.
- `--overwrite=purge` deletes every generated harness directory and report before writing, not only those this run writes. With `--harness`, only that harness is purged.
- `--overwrite[=changed|yes|no] | --[no-]overwrite` controls regeneration. If omitted or `changed`, rewrite only when the session's `content_hash` differs. If disabled or `no`, never touch existing files. If enabled or `yes`, clear and regenerate every selected session.
- `--archive=<path>` ingests an ad-hoc external export. Repeat the option for more than one archive.
- `--kagi` fetches Kagi Assistant chats using the `KAGI_SESSION` token from the environment; the token is sent as both the current `assistant_session` cookie and the legacy `kagi_session` cookie.
- `--kagi-share=<id>` fetches one public Kagi share.
- `--[no-]temporary` keeps Kagi threads marked temporary (`temporary_duration` of `24h`, `7d`, or `30d`); opt-in.
- `--[no-]titles` controls all title generation — entry headings and session titles — by Desert Ant Title; it is enabled by default when Desert Ant Title is available on the platform.
- `--[no-]noise` keeps agent-detect fixture-capture sessions; opt-in.
- `--[no-]updates` keeps intermediate assistant turns and error messages in companions, views, and archives; by default they are dropped.
- `--[no-]contexts` keeps harness-injected context envelopes as `# context` entries; by default they are dropped.
- `--[no-]responses` includes assistant responses; enabled by default.
- `--[no-]prompts` includes user prompts; enabled by default.
- `--only=<prompt[s]|response[s]|update[s]|context[s]>` keeps only that kind of entry; it cannot be used with `--[no-]updates`, `--[no-]contexts`, `--[no-]responses` or `--[no-]prompts`.
- `--[no-]dry` (alias `--dry-run`) reports without writing; opt-in.
- `--help` prints all options.

## maintainer helpers

### Kagi browser session

`scripts/kagi-session` discovers Chrome, Vivaldi, Edge, Firefox, and Safari profiles, reads only the Kagi session cookie (the current `assistant_session` or legacy `kagi_session`), validates it against the Kagi API, and keeps it in memory. macOS, Windows, and Linux are supported; Safari is macOS only and Edge is Windows only. Each platform tries the system default HTTPS browser first, then the remaining browsers in a fixed order. On macOS the helper reads the LaunchServices handler; on Windows the registry handler; on Linux it asks `xdg-settings`, `xdg-mime`, or `gio`, then falls back to `$BROWSER`. On Linux, Chrome and Vivaldi also read their Flatpak config roots. Python 3 is required, plus the `cryptography` package for Chromium-based browsers (Chrome, Vivaldi, and Edge). Chrome and Edge on Windows use app-bound v20 cookie encryption, which this helper does not decrypt; Vivaldi, Firefox, or `KAGI_SESSION` remain the supported routes.

```sh
./scripts/kagi-session
KAGI_SESSION="$(./scripts/kagi-session --print)" ./zig-out/bin/ai-export archive --kagi
```

```powershell
$env:KAGI_SESSION = .\scripts\kagi-session.cmd --print
.\ai-export.exe archive --kagi
Remove-Item Env:KAGI_SESSION
```

`--print` refuses to write the token to a terminal; use command substitution. On Windows, run `scripts\kagi-session.cmd` or `python scripts\kagi-session.py`. On macOS, Chrome and Vivaldi may prompt for keychain access the first time; allow it or set `KAGI_SESSION` manually.

### Desert Ant CLI

[Desert Ant CLI](https://github.com/Desert-Ant-Labs/desert-ant-cli) 1.0.0 (core 7.0.0) ships Title and Redact on macOS, Linux, and Windows x64. `ai-export` invokes `desertant` (or `da`) for both and no longer needs a LiteRT bridge. Put the CLI on PATH or set `DESERTANT` to its executable.

- On Windows, install from PowerShell with `irm https://raw.githubusercontent.com/Desert-Ant-Labs/desert-ant-cli/main/install.ps1 | iex`. The release zip holds `desertant.exe` and the DLLs Windows does not ship; the CLI needs the Microsoft Visual C++ Redistributable.
- Redact and Title download their models on first use into the Desert Ant cache; `desertant doctor` shows their readiness. `ai-export` uses one persistent `desertant mcp` session per command when available and falls back to one-shot CLI calls otherwise.
- `gitleaks` still handles technical secrets. `ai-export companion` runs both filters before writing new entries.
- The previous LiteRT-LM Title path and the `scripts/redact-session.*` Redact bridge were removed in favour of the official CLI.

### iCloud output folders

The default `~/AI` is outside iCloud. If `--output` points inside iCloud Drive, iCloud can restore deleted generations after a purge. On macOS, exclude that folder from iCloud sync with:

```sh
./scripts/icloud-nosync <output-dir>
```

This sets Apple's private `com.apple.fileprovider.ignore#P` attribute and verifies `isExcludedFromSync` with `fileproviderctl`. `--unset` resumes syncing.

Removing the exclusion resumes normal bidirectional reconciliation; it does not make local authoritative. Local changes and new files can upload, remote items missing locally can be downloaded again, and deletions made while excluded are not guaranteed to propagate as remote deletions. There is no supported per-directory force-sync command; `brctl` is private and mostly global, and `fileproviderctl check/repair` is not a sync-direction control. Keep the exclusion until the old cloud copy is removed, or move the output outside iCloud.

## development

Build with Zig 0.17.0:

```sh
./scripts/zig build
./zig-out/bin/ai-export --dry
./scripts/zig build test
./scripts/zig build dist
```

The compiler pin lives in `build.zig.zon`. `dist` cross-compiles the six release targets.

The default native build also links the installed binary into the developer's bin directory: `XDG_BIN_HOME` when set and non-empty, otherwise `~/.local/bin` on Unix or `%USERPROFILE%\.local\bin` on Windows. It creates the directory when needed and never overwrites an existing entry (a regular file, directory, symlink, or dangling symlink): an existing installed `ai-export` — from Homebrew or any other installer — keeps precedence, and the local link is skipped. To use the local build instead, remove that entry or point `XDG_BIN_HOME` at a directory earlier on `PATH`. `zig build test`, `zig build dist`, cross-target builds (`-Dtarget=...`), and the release workflows do not touch this directory. On Windows, a user without Developer Mode or administrator rights gets a warning naming the `mklink` command instead of a failed build.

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
| Harness session stores are read-only except `noise delete` and `session delete`; OpenCode Desktop client state is editable by `session close`/`unclose`. | User data must never be rewritten, but Desktop Close tab and Hide are local client state with no API. | A harness adds a safe delete API and the policy changes. |
| Session state uses official APIs before client stores, except `close`/`unclose`, which must edit Desktop's local tab/hide state directly. | Direct database writes can race the harness; Desktop offers no close-tab or hide API. | A harness exposes a stable API for the missing state. |
| Pin writes only the OpenCode TUI preference file. | No pin API exists, and Rune keeps its own database. | OpenCode exposes a pin API. |
| Plan companions fail on an unresolved identity. | A companion must not carry a guessed model. | The policy changes. |
| Redaction uses gitleaks for secrets and approved Desert Ant categories for identity and financial data. | It keeps false positives out. | The approved category list changes. |
| The ZCode SQLite database is authoritative. | It contains every session, including sessions without rollout files. | ZCode removes the database or changes its schema. |
| An action is required; `ai-export archive` is the only archive entry point. | Explicit actions keep the CLI unambiguous. | The CLI gains a default action again. |
| Intermediate assistant turns and errors are not responses. | Companions should read as prompts and answers, not agent chatter. | A harness cannot mark tool turns structurally, or the policy changes. |