# ai-export

Export AI harness chats to plain Markdown and JSON files on disk, maintain chronological plan companions, and inspect sessions.

The tool reads harness stores read-only, except for the explicit `ai-export noise delete` and `ai-export session delete` commands, `ai-export session close` and `unclose` (the OpenCode Desktop client state), and the OpenCode TUI pin write. It never writes back to a harness session store otherwise, never imports conversations into another harness, and never needs an API key.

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

**Scoop (Windows).** [Scoop](https://scoop.sh/) installs the prebuilt binary together with `sqlite`, `gitleaks`, `agent-detect`, and the upstream Desert Ant CLI:

```powershell
scoop bucket add bevry https://github.com/bevry-vibes/scoop-bucket
scoop bucket add desert-ant https://github.com/Desert-Ant-Labs/scoop-bucket
scoop install bevry/ai-export
```

The `desert-ant` bucket provides `desertant` and `da`; the package depends on it, on `main/sqlite`, `main/gitleaks`, and `agent-detect`. Desert Ant needs the Microsoft Visual C++ Redistributable (`scoop bucket add extras` then `scoop install extras/vcredist2022`, or `winget install Microsoft.VCRedist.2015+.x64`). Its model weights download on first use; `desertant doctor` shows readiness and `da init` picks a model. The upstream `desertant` manifest has only a `64bit` entry: Windows 11 ARM64 uses x64 emulation, Windows 10 ARM64 is not covered, and the raw binaries above remain available for both architectures.

**Homebrew (macOS Apple silicon and Linux).** [Homebrew](https://brew.sh/) installs the prebuilt binary together with `sqlite`, `gitleaks`, and `agent-detect` (and, on Apple silicon macOS, the upstream Desert Ant CLI):

```sh
brew trust bevry-vibes/tap
brew install bevry-vibes/tap/ai-export
```

On Apple silicon macOS, `ai-export` also depends on the upstream `desert-ant-labs/tap/desertant` formula. `brew install` does not tap another third-party tap on its own, so tap and trust it first:

```sh
brew tap desert-ant-labs/tap
brew trust desert-ant-labs/tap
```

Homebrew requires non-official taps to be trusted before loading their formulae. Installing only `bevry-vibes/tap/ai-export` trusts that formula but not its dependencies, so trust the tap first as shown. The formula supports Apple silicon macOS (macOS 15 Sequoia or newer) and Linux on x86_64 and arm64 via [Homebrew on Linux](https://docs.brew.sh/Homebrew-on-Linux) (Tier 1: Ubuntu 24.04 or newer, glibc 2.39 or newer). Intel macOS is not supported by the tap; use the raw `ai-export-macos-x86_64` binary above. `sqlite` is keg-only on macOS, so the formula's wrapper adds `sqlite3` to `PATH`.

On Linux, the formula does not yet install the Desert Ant CLI: the upstream `desertant` Homebrew formula declares a top-level `depends_on macos: :sonoma` requirement that Homebrew 7 rejects on Linux (reported in [Desert-Ant-Labs/desert-ant-cli#52](https://github.com/Desert-Ant-Labs/desert-ant-cli/issues/52)). Install Desert Ant for companion redaction and titles with its installer (`curl -fsSL https://desertant.com/install.sh | sh`); its model weights download on first use, `desertant doctor` shows readiness, and `da init` picks a model. The raw binaries above remain available as the fallback for Intel macOS, older Linux, and musl systems.

**Dependencies.** [agent-detect](https://github.com/bevry-vibes/agent-detect) resolves provider and model identities. `sqlite3` on PATH reads database-backed harness stores. `ai-export companion` needs [gitleaks](https://github.com/gitleaks/gitleaks) and the [Desert Ant CLI](https://github.com/Desert-Ant-Labs/desert-ant-cli) 1.0.0 or newer to redact and title new entries; missing Desert Ant Title leaves entries untitled with a warning. `ai-export view` and `ai-export inspect` do not redact or title by default. Zip archives are read by the binary itself, so `unzip` is not required. The release binary needs no Zig toolchain.

**Platform support.** macOS, Linux, and Windows are exercised in CI. Windows x86_64 runtime paths were validated on Windows 10; Windows ARM64 remains build-only.

| feature | macOS | Linux | Windows | tools and fallbacks |
| --- | --- | --- | --- | --- |
| archive export | yes | yes | yes | `sqlite3` for SQLite stores; missing `sqlite3` skips those stores with a warning |
| view / inspect | yes | yes | yes | `agent-detect`; optional `gitleaks` + Desert Ant Redact, and Desert Ant Title |
| zip archive import | yes | yes | yes | none — uses Zig's zip reader |
| noise delete | yes | yes | yes | each harness CLI/API; unsupported harnesses are skipped |
| session list/close/pin/delete | yes | yes | yes | OpenCode Desktop client SQLite state (`sqlite3`); OpenCode TUI pin file; each harness delete API |
| export cleanup | yes | yes | yes | `trash` on macOS, `gio trash`/`trash` on Linux, Recycle Bin on Windows |

**Desert Ant CLI.** Desert Ant CLI 1.0.0 (core 7.0.0) ships Title and Redact on macOS, Linux, and Windows x64. `ai-export` uses a persistent `desertant mcp` session when available so each model loads once per command, and falls back to one-shot CLI calls otherwise. It finds `desertant` (or `da`) on `PATH`; set `DESERTANT` to override the executable. Weights download on first use, and `desertant doctor` checks their readiness. On Windows, install with `scoop install desertant` after adding the `desert-ant` bucket (see the Scoop installation above), or use `irm https://raw.githubusercontent.com/Desert-Ant-Labs/desert-ant-cli/main/install.ps1 | iex`, and keep the Microsoft Visual C++ Redistributable installed.

**Supported harnesses.** OpenCode, Kilo, ZCode, AnythingLLM, Goose, Crush, Copilot, Cline, CodeWhale, Codex, DSH, Pi, Qwen, Kimi Code, OMP, Vibe, Reasonix, Claude, AutoClaw, Freehand, Hermes, and Kagi. See [DESIGN.md](./DESIGN.md#supported-stores) for the store matrix.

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

### list, close, pin, and delete sessions

`ai-export session` lists and manages session state instead of exporting it.

```sh
ai-export session all --harness=opencode
ai-export session closed --harness=opencode
ai-export session unclosed --harness=opencode
ai-export session pinned --harness=opencode
ai-export session unpinned --harness=opencode

ai-export session unpinned --harness=opencode | ai-export session close --stdin
ai-export session closed --harness=opencode | ai-export session unclose --stdin
ai-export session pinned --harness=opencode | ai-export session unpin --stdin

ai-export session close opencode/ses_...
ai-export session close --session=ses_...
ai-export session close --harness=opencode
ai-export session unclose opencode/ses_...
ai-export session delete opencode/ses_...
ai-export session close ses_... --dry-run
```

Listings emit one JSON object per line with only `harness` and `session`:

```json
{"harness":"opencode","session":"ses_..."}
```

`--stdin` reads those objects for `close`, `unclose`, `pin`, `unpin`, and `delete`. `--harness` selects every session in one harness when no selector or stdin is given. `--no-inherit` stops the action from using the detected current harness. `delete` with no selector requires `--stdin`.

`close` and `unclose` manage OpenCode Desktop's local client state, matching its Close tab and reopening behavior: `close` removes matching open tabs from every Rune desktop window, records them in that window's Recently closed list (`tabs.closed`), and leaves the session on the server; `unclose` restores closed tabs and clears any Desktop Hide mark (`hidden`, `hiddenUntilReply`, `hiddenUntil`) so the session is visible in the sidebar again. Mute is untouched. Quit OpenCode Desktop before running `close` or `unclose`, because the running app holds an exclusive SQLite lock on its desktop database; `--dry-run` and listings read a temporary snapshot instead. The OpenCode server's legacy `time_archived` field is not changed by these commands. `pin` and `unpin` update the OpenCode TUI's `session.json`; OpenCode has no pin API, so pinning from Rune Desktop and the legacy desktop app is not supported yet ([anomalyco/opencode#69295](https://github.com/anomalyco/opencode/issues/69295)). Listings read pins from the TUI file and both desktop client databases. `delete` uses each harness's own delete command, the same path as `ai-export noise delete`, and refuses the current session.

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