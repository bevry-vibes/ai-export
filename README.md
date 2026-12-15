# ai-export

Export AI harness chats to plain Markdown and JSON files on disk, maintain chronological plan companions, and inspect sessions.

The tool reads harness stores read-only, except for the explicit `ai-export noise delete` and `ai-export session delete` commands and the OpenCode TUI pin write. It never writes back to a harness session store otherwise, never imports conversations into another harness, and never needs an API key.

## usage

### installation

There is no npm or crates.io package. Download the prebuilt binary for the platform from the [latest release](https://github.com/bevry-vibes/ai-export/releases/latest):

| binary | OS | arch |
| --- | --- | --- |
| [`ai-export-windows-x86_64.exe`](https://github.com/bevry-vibes/ai-export/releases/latest/download/ai-export-windows-x86_64.exe) | Windows | x86_64 |
| [`ai-export-windows-aarch64.exe`](https://github.com/bevry-vibes/ai-export/releases/latest/download/ai-export-windows-aarch64.exe) | Windows | ARM64 |
| [`ai-export-macos-x86_64`](https://github.com/bevry-vibes/ai-export/releases/latest/download/ai-export-macos-x86_64) | macOS | Intel |
| [`ai-export-macos-aarch64`](https://github.com/bevry-vibes/ai-export/releases/latest/download/ai-export-macos-aarch64) | macOS | Apple silicon |
| [`ai-export-linux-x86_64`](https://github.com/bevry-vibes/ai-export/releases/latest/download/ai-export-linux-x86_64) | Linux | x86_64 |
| [`ai-export-linux-aarch64`](https://github.com/bevry-vibes/ai-export/releases/latest/download/ai-export-linux-aarch64) | Linux | ARM64 |

```sh
# example: linux x86_64 (sh) — substitute your platform's asset name
curl -fLo ai-export https://github.com/bevry-vibes/ai-export/releases/latest/download/ai-export-linux-x86_64
chmod +x ai-export
./ai-export --version
```

```powershell
# example: windows x86_64 (powershell 7.6)
Invoke-WebRequest https://github.com/bevry-vibes/ai-export/releases/latest/download/ai-export-windows-x86_64.exe -OutFile ai-export.exe
.\ai-export.exe --version
```

The `-f` flag is required: without it, a mistyped asset name saves GitHub's "Not Found" page as the binary.

**Dependencies.** [agent-detect](https://github.com/bevry-vibes/agent-detect) resolves provider and model identities. `sqlite3` on PATH reads database-backed harness stores. `ai-export companion` needs [gitleaks](https://github.com/gitleaks/gitleaks) and [Desert Ant](https://desertant.com/) to redact and title new entries; missing Desert Ant Title leaves entries untitled with a warning. `ai-export view` and `ai-export inspect` do not redact or title by default. On Windows, use a Desert Ant build with Windows support (merged in desert-ant-cli#10, pending release) or the LiteRT bridge; see [DESIGN.md](./DESIGN.md#litert-redact-bridge). Zip archives are read by the binary itself, so `unzip` is not required. The release binary needs no Zig toolchain.

**Platform support.** macOS, Linux, and Windows are exercised in CI. Windows x86_64 runtime paths were validated on Windows 10; Windows ARM64 remains build-only.

| feature | macOS | Linux | Windows | tools and fallbacks |
| --- | --- | --- | --- | --- |
| archive export | yes | yes | yes | `sqlite3` for SQLite stores; missing `sqlite3` skips those stores with a warning |
| view / inspect | yes | yes | yes | `agent-detect`; optional `gitleaks` + Desert Ant Redact, and Desert Ant Title or the LiteRT Title model |
| zip archive import | yes | yes | yes | none — uses Zig's zip reader |
| noise delete | yes | yes | yes | each harness CLI/API; unsupported harnesses are skipped |
| session list/archive/pin/delete | yes | yes | yes | OpenCode archive API; OpenCode TUI pin file; each harness delete API |
| export cleanup | yes | yes | yes | `trash` on macOS, `gio trash`/`trash` on Linux, Recycle Bin on Windows |

**Titles on Linux and Windows.** The official `desertant` CLI only exposes Title on Apple silicon. The same model ships as a portable LiteRT bundle, so `ai-export` can use it through the [LiteRT-LM CLI](https://developers.google.com/edge/litert-lm/cli):

```sh
uv tool install litert-lm
models="${XDG_DATA_HOME:-$HOME/.local/share}/ai-export/models"
mkdir -p "$models"
curl -fL -o "$models/title.litertlm" \
  "https://huggingface.co/desert-ant-labs/title/resolve/main/litert/title.litertlm?download=true"
```

The model is 348 MB, plus about 340 MB of LiteRT cache on first use, and is covered by the [Desert Ant Labs Source-Available License](https://license.desertant.com/). `ai-export` finds `litert-lm` on `PATH` and the model at that path automatically. On Windows, put the model at `%LOCALAPPDATA%\ai-export\models\title.litertlm`. Override the executable and model with `LITERT_LM` and `AI_EXPORT_TITLE_MODEL`.

**Supported harnesses.** OpenCode, Kilo, ZCode, AnythingLLM, Goose, Crush, Copilot, Cline, CodeWhale, Codex, DSH, Pi, Qwen, Reasonix, Claude, AutoClaw, Freehand, Hermes, and Kagi. See [DESIGN.md](./DESIGN.md#supported-stores) for the store matrix.

### maintain plan companions

`ai-export companion` creates or updates a chronological plan companion:

```sh
ai-export companion .plans/<plan>.companion.md
ai-export companion .plans/<plan>.session.md   # legacy, updated in place
```

By default it adds the current session, fills missing timestamps and titles from the body, adds missing messages from sessions available on this machine, applies the local prune cache, and sorts automatically once every entry has a timestamp. Existing entry bodies, titles, and timestamps are never replaced. New companions use `.companion.md`; legacy `.session.md` files are supported without renaming.

`--session` adds whole sessions and `--message` adds specific messages. Both may be repeated, and selections are additive. `--[no-]inherit` controls whether the detected current session is added; disabling it keeps surgical and prune-only updates from appending new entries. Intermediate assistant turns (messages carrying tool calls) and error messages are not proper responses and are dropped by default; pass `--updates` to keep them, and regenerate a companion from scratch to remove updates already written to it.

```sh
ai-export companion .plans/<plan>.companion.md --json
ai-export companion .plans/<plan>.companion.md --json=changes
ai-export companion .plans/<plan>.companion.md --json --dry
ai-export companion .plans/<plan>.companion.md --no-inherit --message=<message-id>
ai-export companion .plans/<plan>.companion.md --no-inherit --prune=<message-id>
ai-export companion .plans/<plan>.companion.md --unprune=<message-id>
ai-export companion .plans/<plan>.companion.md --prunes
```

`--json` writes the companion and emits its JSONL representation with a `state` of `kept`, `added`, or `pruned`. `--json=changes` limits output to `added` and `pruned`. `--json --dry` emits the same representation without writing.

Prune ids are sensitive. They live only in the local per-companion cache under the platform data directory, never in the repository. See [DESIGN.md](./DESIGN.md#plan-companions).

### view sessions and messages

`ai-export view` prints one session transcript to stdout. It is a raw local viewer: no redaction or pruning unless explicitly requested, with entry titles on by default when Desert Ant Title is available.

```sh
ai-export view
ai-export view --json
ai-export view --message=msg_...
ai-export view --message=ses_.../msg_...
ai-export view --message=opencode/ses_.../msg_...
ai-export view --only=responses
ai-export view --redact
```

`--json` emits one object per prompt or response with `harness`, `session`, `message`, `type`, `time`, and `body`. Entry titles are generated by default when Desert Ant Title is available and add a `title` key; `--no-titles` disables them. `--redact` adds `redactions` and redacts the body. `--updates` keeps intermediate turns and errors, which are filtered out by default. Use the global `--only=<prompt[s]|response[s]|update[s]|context[s]>` to filter entries; it cannot be combined with `--[no-]updates`, `--[no-]contexts`, `--[no-]responses` or `--[no-]prompts`. `--[no-]contexts` keeps harness-injected envelopes as `# context` entries. `--session` and `--message` may each be repeated, and selections are additive. Unless `--no-inherit` is passed, the detected current session is used when no session is selected.

### inspect raw harness data

`ai-export inspect` prints raw harness JSONL for a session or selected messages:

```sh
ai-export inspect --session=opencode/ses_...
ai-export inspect --message=opencode/ses_.../msg_...
ai-export inspect --session=opencode/ses_... --only=responses
ai-export inspect --session=opencode/ses_... --raw
```

Records use `type: session|message|response` and include `raw` with the store payload. `--raw` emits only the bare payloads. Raw capture currently supports OpenCode; other harnesses report that raw inspection is not supported yet. `--session` and `--message` may each be repeated, and selections are additive. Unless `--no-inherit` is passed, the detected current session is used when no session is selected.

### archive sessions

`ai-export archive` archives every discovered session. An action is required; a bare `ai-export` exits `2`.

```sh
ai-export archive
ai-export archive --harness=opencode
ai-export archive --output=<dir>
```

Each session becomes one Markdown file and one JSON file under `~/AI`, with attachments copied beside it. Use `--dry` (alias `--dry-run`) to report without writing.

### list, archive, pin, and delete sessions

`ai-export session` lists and manages session state instead of exporting it.

```sh
ai-export session all --harness=opencode
ai-export session archived --harness=opencode
ai-export session unarchived --harness=opencode
ai-export session pinned --harness=opencode
ai-export session unpinned --harness=opencode

ai-export session unpinned --harness=opencode | ai-export session archive --stdin
ai-export session archived --harness=opencode | ai-export session unarchive --stdin
ai-export session pinned --harness=opencode | ai-export session unpin --stdin

ai-export session archive opencode/ses_...
ai-export session archive --session=ses_...
ai-export session archive --harness=opencode
ai-export session delete opencode/ses_...
ai-export session archive ses_... --dry-run
```

Listings emit one JSON object per line with only `harness` and `session`:

```json
{"harness":"opencode","session":"ses_..."}
```

`--stdin` reads those objects for `archive`, `unarchive`, `pin`, `unpin`, and `delete`. `--harness` selects every session in one harness when no selector or stdin is given. `--no-inherit` stops the action from using the detected current harness. `delete` with no selector requires `--stdin`.

`archive` and `unarchive` use the OpenCode HTTP API and never write the session database. `pin` and `unpin` update the OpenCode TUI's `session.json`; OpenCode has no pin API, so Rune Desktop pinning is not supported yet ([anomalyco/opencode#69295](https://github.com/anomalyco/opencode/issues/69295)). `delete` uses each harness's own delete command, the same path as `ai-export noise delete`, and refuses the current session.

### remove noise sessions

```sh
ai-export noise list
ai-export noise delete --from-harness
```

Review the list first. The delete command uses each harness's own API and the same per-session delete path as `ai-export session delete`. Unsupported harnesses are skipped.

### export Kagi Assistant

Set `KAGI_SESSION` and run `ai-export archive --kagi`. The browser helper is documented in [DESIGN.md](./DESIGN.md#kagi-browser-session).

Run `ai-export --help` for all options. See [DESIGN.md](./DESIGN.md) for the output layout, transcript format, supported stores, redaction, external archives, duplicates, safety, and development.

<!-- LICENSE/ -->

## License

Unless stated otherwise all works are:

- Copyright &copy; [Benjamin Lupton](https://balupton.com)

and licensed under:

- [Reciprocal Public License 1.5](http://spdx.org/licenses/RPL-1.5.html)

<!-- /LICENSE -->