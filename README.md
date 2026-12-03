# ai-export

Export AI harness chats to plain Markdown and JSON files on disk, and print one session transcript.

The tool reads harness stores read-only, except for the explicit `ai-export noise delete` command. It never writes back to a harness otherwise, never imports conversations into another harness, and never needs an API key.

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

**Dependencies.** [agent-detect](https://github.com/bevry-vibes/agent-detect) resolves provider and model identities. `sqlite3` on PATH reads database-backed harness stores. `ai-export session` also needs [gitleaks](https://github.com/gitleaks/gitleaks) and [Desert Ant](https://desertant.com/) unless you pass `--unsafe` or `--no-titles`; when Desert Ant Title is absent, `session` prints one warning and emits untitled headings instead of failing. Zip archives are read by the binary itself, so `unzip` is not required. The release binary needs no Zig toolchain.

**Platform support.** macOS, Linux, and Windows are exercised in CI. Windows x86_64 runtime paths were validated on Windows 11; Windows ARM64 remains build-only.

| feature | macOS | Linux | Windows | tools and fallbacks |
| --- | --- | --- | --- | --- |
| archive export | yes | yes | yes | `sqlite3` for SQLite stores; missing `sqlite3` skips those stores with a warning |
| session transcript | yes | yes | yes | `agent-detect`; `gitleaks` + Desert Ant Redact for safety; Desert Ant Title on macOS, or the LiteRT Title model on Linux/Windows (see below) |
| zip archive import | yes | yes | yes | none — uses Zig's zip reader |
| noise delete | yes | yes | yes | each harness CLI/API; `.cmd` and `.bat` shims run through `cmd.exe`; harnesses without a delete API are skipped |
| export cleanup | yes | yes | yes | `trash` on macOS, `gio trash`/`trash` on Linux, Recycle Bin on Windows; permanent delete after a warning if the Recycle Bin fails |

**Titles on Linux and Windows.** The official `desertant` CLI only exposes Title on Apple silicon. The same model ships as a portable LiteRT bundle, so `ai-export` can use it through the [LiteRT-LM CLI](https://developers.google.com/edge/litert-lm/cli):

```sh
uv tool install litert-lm
models="${XDG_DATA_HOME:-$HOME/.local/share}/ai-export/models"
mkdir -p "$models"
curl -fL -o "$models/title.litertlm" \
  "https://huggingface.co/desert-ant-labs/title/resolve/main/litert/title.litertlm?download=true"
```

The model is 348 MB, plus about 340 MB of LiteRT cache on first use, and is covered by the [Desert Ant Labs Source-Available License](https://license.desertant.com/). `ai-export` finds `litert-lm` on `PATH` and the model at that path automatically. Override them with `LITERT_LM` and `AI_EXPORT_TITLE_MODEL`.

**Supported harnesses.** OpenCode, Kilo, ZCode, AnythingLLM, Goose, Crush, Copilot, Cline, CodeWhale, Codex, DSH, Pi, Qwen, Reasonix, Claude, AutoClaw, and Kagi. See [DESIGN.md](./DESIGN.md#supported-stores) for the store matrix.

### print one session

`ai-export session` prints one session transcript to stdout. It writes no files and copies no attachments. Use it as a plan companion:

```sh
ai-export session >> ".plans/<epoch-ms>-<slug>.session.md"
ai-export session --only-prompts >> ".plans/<epoch-ms>-<slug>.session.md"
```

The default is the detected current session. Use `--session=<id>` and `--harness=<id>` to select another. Use `--cache=<path>` to reuse titles and prunes, `--no-titles` to omit heading titles, and `--unsafe` to skip redaction. The default behavior is in [DESIGN.md](./DESIGN.md#plan-companions).

### archive sessions

`ai-export archive` archives every discovered session. An action is required; a bare `ai-export` exits `2`.

```sh
ai-export archive
ai-export archive --harness=opencode
ai-export archive --output=<dir>
```

Each session becomes one Markdown file and one JSON file under `~/AI`, with attachments copied beside it. Use `--dry-run` to report without writing.

### remove noise sessions

```sh
ai-export noise list
ai-export noise delete --from-harness
```

Review the list first. The delete command uses each harness's own API. Harnesses without a delete API are skipped. Goose is skipped because its CLI needs an interactive terminal and has no non-interactive `--yes` flag.

### export Kagi Assistant

Kagi needs a browser session token. The helper reads only the Kagi cookie from a local browser and validates it:

```sh
KAGI_SESSION="$(./scripts/kagi-session --print)" ai-export archive --kagi
```

On Windows, use this PowerShell sequence:

```powershell
$env:KAGI_SESSION = .\scripts\kagi-session.cmd --print
.\ai-export.exe archive --kagi
Remove-Item Env:KAGI_SESSION
```

The helper checks Chrome, Vivaldi, Edge, Firefox, and Safari. On Windows it tries the default HTTPS browser first. Chrome and Edge on Windows use app-bound v20 cookie encryption, which the helper does not decrypt; use Vivaldi, Firefox, or set `KAGI_SESSION` yourself.

Run `ai-export --help` for all options. See [DESIGN.md](./DESIGN.md) for the output layout, transcript format, supported stores, redaction, external archives, duplicates, safety, and development.

<!-- LICENSE/ -->

## License

Unless stated otherwise all works are:

- Copyright &copy; [Benjamin Lupton](https://balupton.com)

and licensed under:

- [Reciprocal Public License 1.5](http://spdx.org/licenses/RPL-1.5.html)

<!-- /LICENSE -->