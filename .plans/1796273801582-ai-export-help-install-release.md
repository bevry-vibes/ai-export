# ai-export help, install docs, and release workflow

* Assisted-by: OpenCode · DeepSeek V4.1 Flash <opencode-opencodego-deepseekv41flash@local>
* Assisted-by: OpenCode · GLM 5.3 Flash <opencode-opencodego-glm53flash@local>
* Companion: [1796273801582-ai-export-help-install-release.session.md](1796273801582-ai-export-help-install-release.session.md)

Status: proposal — for review, nothing implemented

## Context

`ai-export --help` is a flat ad-hoc list. `ai-export session --help` and `ai-export noise --help` are filtered views. The help does not follow the Dorothy help structure in `$DOROTHY/docs/dorothy/help.md`, and the filtered views make the help surface inconsistent.

`README.md` starts with a source build and a requirements list. It has no prebuilt binary table or install commands. The repository already has `.github/workflows/build.yml`, but its asset names and release notes do not match the `agent-detect` release workflow. Use `agent-detect` as the reference for the help shape, README installation section, and release automation.

## Goals

1. Make `ai-export --help` follow the Dorothy help structure.
2. Remove the filtered `--help` options and keep one top-level help view.
3. Give `README.md` a minimal installation and use path for release users.
4. Align the existing release workflow with the `agent-detect` pattern.
5. Keep the current command behaviour and output.

## Help

### Structure

Rewrite the top-level help in `src/main.zig` in this order:

1. `ABOUT:`
2. `USAGE:`
3. `OPTIONS:`
4. `ACTIONS:`
5. `EXIT STATUSES:`
6. `EXAMPLES:`

Use shared option groups only when two or more actions use the same options. Put action-specific options under the action. Use the Dorothy rules for `& ` action markers, aliases, `--[no-]flag`, `<name:value|value>`, `...<name>`, `!` conflict lines, backticks, and uppercase STDOUT, STDERR, and TTY.

### Actions

Add `export` as an explicit alias for the current no-action export. Keep `ai-export` with no action working unchanged.

```text
& export [...options]
& session [...arguments]
& noise list [...options]
& noise delete [...options]
```

Document the default export options under `& export`. Document session and noise options under their actions. Do not repeat shared group references in the action body.

### Remove filtered help

Delete the focused help views for `session` and `noise`. Make every help alias print the top-level help:

- `--help`
- `-h`
- `help`
- `session --help`
- `noise --help`
- `help session`
- `help noise`

This removes the filtered `--help` options and satisfies the Dorothy rule that focused help is optional. Do not advertise focused help.

### Options and statuses

List the built-in aliases in `OPTIONS`:

```text
--help | -h | help
    Show this help information.
--version | -V | version
    Print the ai-export version.
```

Use the current exit statuses. If the project has no registry section, add one to `DESIGN.md` and reference it with the Dorothy full-registry line. Include the common cases only, for example `[0]` success, `[1]` runtime failure, `[2]` usage error.

### Verification

The help must parse with:

```sh
ai-export --help | echo-help
```

Add a test for section order, action markers, option aliases, and the absence of focused help. Add a manual check with `echo-help` when it is available.

## README

### Installation first

Move installation above the detailed usage reference. Use the `agent-detect` README as the model:

- one short paragraph that says the release ships prebuilt binaries;
- a table of the six assets: Windows x86_64 and ARM64, macOS Intel and ARM, Linux x86_64 and ARM64;
- a `curl` example for Linux and macOS;
- a PowerShell `Invoke-WebRequest` example for Windows;
- the `chmod +x` step for Linux and macOS;
- a note that a mistyped asset name fails clearly.

Do not require Zig for release users. Keep the source build in a separate development section.

### Minimal use

After installation, show these first:

```sh
ai-export                         # export to ~/Documents/AI
ai-export session                 # print the current session transcript
ai-export noise list              # review noise sessions
```

Then document the optional tools and platform limits:

- `agent-detect` for identities;
- `sqlite3` for database-backed harnesses;
- `gitleaks` and Desert Ant for session redaction;
- Desert Ant Title for headings;
- the Linux and Windows fallbacks from the cross-platform plan.

### Release workflow

The repository has `.github/workflows/build.yml`. Audit it and align it with `agent-detect`:

- keep the tag trigger for `<year>.<month>.<day>-<revision>` or the project’s current release pattern;
- cross-compile all six targets;
- assert the emitted asset names match the README table;
- run the Linux x86_64 smoke tests on the built binary;
- publish the annotated tag message as the release body with `--notes-file`;
- fail when the tag has no release notes;
- mark the release latest;
- keep pull-request and manual runs to smoke tests only.

The current workflow uses `--generate-notes`. Replace it with the tag-message flow from `agent-detect` so the annotated tag is the source of truth. If the current `zig build dist` output path does not produce `bin/ai-export-<os>-<arch>`, fix the build step or the workflow, not the README table.

## Order of work

1. Rewrite the help and remove focused help.
2. Update the help tests and `echo-help` check.
3. Rewrite the README installation and minimal use sections.
4. Audit and fix the release workflow and asset names.
5. Update `DESIGN.md` if the help adds an exit-status registry reference.

## Validation

- `ai-export --help` has the Dorothy section order and action markers.
- `ai-export --help | echo-help` parses without errors.
- `session --help`, `noise --help`, and `help session` print the top-level help.
- Every README command works from a clean install on macOS, Linux, and Windows.
- The release workflow produces six correctly named assets and a release body from the annotated tag.
- `./scripts/zig build && ./scripts/zig build test` pass.

## Risks

- Removing focused help is a visible change. Scripts that parse `session --help` or `noise --help` must use the top-level help.
- The `export` alias adds a command word. Keep no-action invocation as the default and test both paths.
- Release asset names must match the README table. A mismatch breaks `releases/latest/download/<asset>` links.
- The tag-notes gate requires annotated tags. Document the release command in the workflow and in the project release notes.
