# ai-export cross-platform support: Linux and Windows

* Assisted-by: OpenCode · DeepSeek V4.1 Flash <opencode-opencodego-deepseekv41flash@local>
* Assisted-by: OpenCode · GLM 5.3 Flash <opencode-opencodego-glm53flash@local>
* Companion: [1796273631766-ai-export-cross-platform.session.md](1796273631766-ai-export-cross-platform.session.md)

Status: in progress — Windows x86_64 runtime paths, tool lookup, Recycle Bin cleanup, batch shims, Kagi export, and the official Desert Ant CLI (Title and Redact) are integrated; Linux Title and Redact were revalidated with Desert Ant CLI 1.0.1, while Windows revalidation with the released CLI 1.0.0+ and Windows ARM64 runtime remain pending

## Progress

- [x] Platform path helpers (`homeDir`, `dataDir`, `configDir`, `localAppDataDir`, `pathEqual`) with fake-environment tests.
- [x] Harness path audit for Linux, macOS, and Windows, with per-OS rows and a fixture-style test per store.
- [x] External tool lookup (`AGENT_DETECT`, `GITLEAKS`, `DESERTANT`, `sqlite3`, `fm`, `curl`, harness CLIs) with PATH and Windows suffix handling.
- [x] Desert Ant Title absence now warns once and falls back to untitled headings; redaction still fails closed.
- [x] The official Desert Ant CLI (`desertant`/`da`, overridden by `DESERTANT`) provides Title and Redact on macOS, Linux, and Windows; missing Title warns once and leaves headings untitled, while redaction fails closed.
- [x] Zip import uses Zig's `std.zip`; no `unzip` dependency.
- [x] Cleanup uses `trash` (macOS), `gio trash`/`trash` (Linux), and the Recycle Bin on Windows with a warned permanent fallback; Goose deletion is skipped because its CLI needs an interactive terminal (aaif-goose/goose#13777).
- [x] Windows console code page set at startup; Windows binaries cross-compile.
- [x] GitHub Actions test matrix (Ubuntu, macOS, Windows) and a pinned-toolchain cross-compile job.
- [x] README platform support table and DESIGN updates.
- [x] Windows runtime path audit on Windows 10 x86_64: opencode, kilo, zcode, goose, copilot, cline, pi, qwen, and crush stores were read; the Goose and Copilot paths were corrected.
- [x] Windows CLI lookup prefers `.exe` and runs `.cmd`/`.bat` shims through `cmd.exe`; Recycle Bin cleanup uses `SHFileOperationW`.
- [x] Kagi cache keys hash the ISO revision, so Windows accepts the file name; the browser helper reads Edge, prefers the Windows default browser, and prefers the Linux HTTPS handler (`xdg-settings`, `xdg-mime`, `gio`, then `$BROWSER`).
- [x] Noise patterns cover the Windows `agent-detect.exe fixtures capture` and `agent-detect-dev.exe fixtures capture` commands.
- [x] Desert Ant CLI 1.0.0 (core 7.0.0) ships Title and Redact on Linux and Windows x64. The LiteRT-LM Title path and the `scripts/redact-session.*` LiteRT bridge were removed in favour of the official CLI.
- [x] Revalidated on Linux (Fedora 45 x86_64) with Desert Ant CLI 1.0.1: `ai-export view` generated entry titles and parsed Redact JSON through the official CLI.
- [ ] Revalidate Title and Redact on Windows x86_64 with the released Desert Ant CLI 1.0.0 or newer.

Windows runtime result: the final archive wrote 149 Kagi transcripts and 221 attachments, with 0 failures. The noise pass removed 134 sessions from harnesses and the export. The 87 remaining noise entries use a harness with no delete API, a legacy OpenCode row that the current API cannot resolve, or Goose's interactive-only confirmation. The final plan companion was generated with gitleaks and Desert Ant Redact, and its headings with Desert Ant Title.


## Context

`ai-export` builds for macOS, Linux, and Windows on x86_64 and ARM64. The binary is portable, but the full feature stack is not. Linux and Windows users can export many sessions, yet some paths, tools, and cleanup commands are macOS-only or POSIX-only.

This plan closes the Linux and Windows gaps without changing the macOS behaviour. The release pipeline is a separate plan. This plan covers the runtime and test work that makes the six targets usable.

## Current support

| Component | macOS | Linux | Windows |
| --- | --- | --- | --- |
| `ai-export` binary | Intel and ARM | x86_64 and ARM64, static musl | x86_64 and ARM64, MinGW |
| `agent-detect` | Intel and ARM | x86_64 and ARM64 | x86_64 and ARM64 |
| `sqlite3` CLI | yes | yes | install separately |
| `gitleaks` | yes | yes | install separately |
| Desert Ant Redact CLI | yes, CLI 1.0.0+ | yes, CLI 1.0.0+ | yes, CLI 1.0.0+ on Windows x64 |
| Desert Ant Title | yes, CLI 1.0.0+ | yes, CLI 1.0.0+ | yes, CLI 1.0.0+ on Windows x64 |
| `fm` title generation | Apple silicon | no | no |
| `unzip` for archives | not needed | not needed | not needed |
| Trash integration | `trash` | `gio trash` or `trash` | Recycle Bin via `SHFileOperationW`; permanent delete with warning on failure |
| Goose batch delete | skipped: CLI needs a TTY | skipped: CLI needs a TTY | skipped: CLI needs a TTY (aaif-goose/goose#13777) |

## Goals

1. Make every non-AI feature work on Linux and Windows without undocumented tools.
2. Keep the macOS behaviour and output unchanged.
3. Make missing optional tools fail with a clear message, never with a partial file.
4. Add a test matrix that runs on the three operating systems.
5. Keep harness discovery aligned with `agent-detect`.

## Non-goals

- Write a Title model replacement. `ai-export` uses the official Desert Ant CLI; the weights are not bundled.
- Add code signing, notarisation, or the release pipeline. A separate plan covers those.
- Change the transcript format or redaction categories.

## Work items

### 1. Add a platform test matrix

Add a GitHub Actions workflow that runs `./scripts/zig build test` on:

- `macos-latest` (ARM64)
- `ubuntu-latest` (x86_64)
- `windows-latest` (x86_64)

Add a cross-compile job for the six `zig build dist` targets. The test matrix must use the pinned toolchain wrapper, not a system Zig.

Add tests for path selection that run on every host. Use fake environment maps and fake home directories instead of real harness stores.

### 2. Replace hard-coded home paths

Add a small platform module with these functions:

- `homeDir(env)` — `HOME` on macOS and Linux, `USERPROFILE` on Windows.
- `dataDir(env)` — `~/Library/Application Support` on macOS, `XDG_DATA_HOME` or `~/.local/share` on Linux, `%LOCALAPPDATA%` on Windows.
- `configDir(env)` — the matching config root for each OS.
- `localAppDataDir(env)` — Windows-specific local data root.
- `pathEqual(a, b)` — case-insensitive on Windows, case-sensitive elsewhere.

Replace the hard-coded paths in `src/lib/readers.zig`. Keep each harness path table row beside the OS that uses it.

### 3. Audit harness store paths per OS

Use `agent-detect` as the source of truth for each harness store. Audit these families:

- home-relative JSON and JSONL stores: cline, codewhale, dsh, zcode, autoclaw, codex, claude, pi, qwen, reasonix;
- `.local/share` SQL stores: opencode, kilo, goose;
- macOS `Library/Application Support` stores: AnythingLLM, Copilot;
- project-local Crush stores.

For each row, record the macOS, Linux, and Windows path. Add a test fixture for each row. If a harness has no Linux or Windows store, mark it as unsupported on that OS instead of using a macOS path.

### 4. Resolve external tools per OS

Centralise executable lookup with these rules:

- Check the documented environment variable first: `AGENT_DETECT`, `GITLEAKS`, `DESERTANT`.
- Check `PATH` next, including the `.exe` suffix on Windows.
- Report the missing tool, the affected action, and the fallback flag.

Apply the lookup to `agent-detect`, `gitleaks`, `desertant`, `sqlite3`, `fm`, `unzip`, `curl`, and the harness CLIs.

### 5. Define the Desert Ant integration

Desert Ant CLI 1.0.0 (core 7.0.0) provides Title and Redact on macOS, Linux, and Windows x64. The CLI downloads its models on first use and can be checked with `desertant doctor`.

Do this:

- Locate `desertant` (or `da`) on PATH or through `DESERTANT` on every OS.
- Treat a missing or failing Title provider as non-fatal: print one warning and leave headings untitled. Keep redaction failure fatal.
- Add tests for tool lookup and the missing-provider behavior.

### 6. Remove the `unzip` requirement

`src/lib/archives.zig` calls `unzip` for zip archives. Windows does not ship it. Choose one of these implementations:

1. Use Zig to read zip files directly. Zip uses DEFLATE, which Zig can decompress. This adds no external tool.
2. Use the platform archive tool: `tar` on Windows and macOS, `unzip` on Linux. This adds a branch and a dependency check.
3. Use PowerShell `Expand-Archive` on Windows only.

Prefer option 1 if the zip reader stays small. Otherwise use option 2 with explicit detection and tests. Do not require a tool that a standard Windows install lacks.

### 7. Replace POSIX-only cleanup

- Replace `/usr/bin/trash` with a small platform function: macOS trash CLI, Linux `gio trash` when available, Windows Recycle Bin or permanent delete with a warning.
- Replace the Goose batch command that uses `/bin/sh` and `/usr/bin/script`. Do not call `goose session remove` non-interactively: current releases ask for a terminal confirmation and have no `--yes` flag (aaif-goose/goose#13777), so Goose is reported as ignored until upstream adds one.
- Keep the harness CLI delete path. Never write to a harness store directly.

### 8. Fix Windows console and path details

- Set the Windows console code page to UTF-8 at startup, as `agent-detect` does.
- Check every external command for a Windows path form and a `.exe` suffix.
- Keep LF output. Do not add CRLF conversion.
- Test paths with spaces, Unicode names, and long paths.
- Check the attachment copy path and the output directory on Windows.

### 9. Update the documentation

Add a platform support table to `README.md` with these columns:

- feature;
- macOS;
- Linux;
- Windows;
- required tools and fallback flag.

Record the Title and Redact limits, the archive fallback, and the noise-delete limits. Keep the commands in the table copy-pasteable.

## Delivery order

1. Platform path helpers and harness path audit.
2. External tool lookup and Desert Ant integration.
3. Zip handling and cleanup commands.
4. Windows console and path fixes.
5. GitHub Actions test matrix.
6. Documentation table.

Each step must keep the macOS tests green.

## Validation

- `./scripts/zig build test` passes on macOS, Linux, and Windows.
- `./scripts/zig build dist` produces all six binaries.
- A fake-store fixture for each harness path passes on its target OS.
- `ai-export --dry-run` finds the same sessions on Linux and Windows as `agent-detect` reports.
- `ai-export session --unsafe --no-titles` works in a plain shell on every OS.
- Missing `gitleaks`, Desert Ant, `sqlite3`, or an archive tool prints a clear error and writes no partial companion.
- A zip import works on Windows without `unzip`.
- Noise deletion works for every harness with a delete API, or reports the harness as unsupported.

## Risks and decisions

- **Desert Ant CLI needs its models.** The official CLI provides Title and Redact on every platform and downloads models on first use; `desertant doctor` reports readiness. A missing or failing Title provider warns and falls back to untitled headings.
- **Redact requires Desert Ant CLI 1.0.0+.** On Windows x64 the released CLI and Microsoft Visual C++ Redistributable are required; never silently skip redaction.
- **Harness paths drift.** `agent-detect` and `ai-export` duplicate the path knowledge. Add a fixture per row and check it against `agent-detect` releases.
- **Zip support has a cost.** A Zig zip reader avoids a dependency but adds code. A platform branch is smaller but less uniform. Choose after a short spike.
- **Windows ARM64 is build-only for now.** Test it when a hosted runner or local machine is available.
