# ai-export and agent-detect: Homebrew formulae (macOS Apple silicon + Linux) and local build symlink

* Assisted-by: OpenCode · DeepSeek V4.1 Flash <opencode-opencodego-deepseekv41flash@local>
* Companion: [1798587637490-ai-export-agent-detect-homebrew-formulae.companion.md](1798587637490-ai-export-agent-detect-homebrew-formulae.companion.md)

Status: implemented 2026-12-30 — approved with revisions; local build symlink in both repositories and the Homebrew tap for macOS Apple silicon and Linux shipped. See [Implementation results](#implementation-results).

## Context

The umbrella packaging plan ([1797441864487-ai-export-packaging-and-local-build-symlink.md](1797441864487-ai-export-packaging-and-local-build-symlink.md)) recommends a Homebrew tap for both tools as the macOS channel, defers Linux until later, and defines a local build symlink step. The Scoop slice ([1797927115517-ai-export-agent-detect-scoop-packages.md](1797927115517-ai-export-agent-detect-scoop-packages.md)) is implemented and verified: [bevry-vibes/scoop-bucket](https://github.com/bevry-vibes/scoop-bucket) holds both manifests, the Excavator updater and PR workflow, and both READMEs have Scoop install sections.

Owner decisions for this slice (2026-12-30):

- **Include** the local `XDG_BIN_HOME` build symlink (umbrella plan section 1) in both repositories.
- **Skip** AppImage, `.deb`/`.rpm`, mise documentation, and the Nix flake for now; pkgx and Snap remain deferred.
- **Homebrew updater cadence:** the earlier four-hour schedule was copied from the Scoop Excavator template. Homebrew formulae are not served from a cached app store, so a daily scheduled check plus `workflow_dispatch` (run manually right after a release) is enough; four-hour polling is unnecessary.
- **Drop macOS Intel from the Homebrew tap.** Homebrew no longer works well (and no longer supports) Intel macOS. The release workflow still builds and publishes the `ai-export-macos-x86_64` and `agent-detect-macos-x86_64` raw binaries; only the Homebrew tap does not offer Intel macOS.
- Everything else in the revised plan below is approved as written.

Revisions to the umbrella Homebrew decisions:

| Umbrella plan | This slice |
| --- | --- |
| Homebrew tap targets macOS; Linuxbrew only after separate validation | One shared tap supports macOS Apple silicon and Linux ([Homebrew on Linux](https://docs.brew.sh/Homebrew-on-Linux)) on x86_64 and arm64 |
| Upstream dependency is `desert-ant-labs/tap/desertant` | Same tap name; verified repository is [Desert-Ant-Labs/homebrew-tap](https://github.com/Desert-Ant-Labs/homebrew-tap) with `Formula/desertant.rb` at `1.5.2` |
| Homebrew 6 tap trust | Homebrew 7.0.22 at plan time; trust mechanics verified against its source |
| Tap update automation not chosen yet | Daily scheduled + manually dispatchable updater workflow in the tap repository (no four-hour polling) |
| Binary platform floors not stated | macOS binaries require macOS 15 (Sequoia); Linux binaries are static musl and the Desert Ant dependency sets the Linux floor through Homebrew's own supported configurations |
| Local symlink in a separate umbrella section | Implemented in this slice alongside the tap |

## Verified current state (2026-12-30)

- [bevry-vibes/homebrew-tap](https://github.com/bevry-vibes/homebrew-tap) does not exist yet; the authenticated account has org-admin access to `bevry-vibes`.
- Latest [bevry-vibes/ai-export](https://github.com/bevry-vibes/ai-export) release is `2026.12.22-1`; assets are the six raw platform binaries plus `checksums.txt`.
- Latest [bevry-vibes/agent-detect](https://github.com/bevry-vibes/agent-detect) release is `2026.12.29-1`; assets are the matching six raw binaries plus `checksums.txt`.
- Both `checksums.txt` files use `<lowercase-sha256>  <basename>` lines, sorted by filename.
- Downloaded macOS arm64 release binaries (`ai-export-macos-aarch64`, `agent-detect-macos-aarch64`): Mach-O arm64 executables with `LC_BUILD_VERSION minos 15.0`, so they require macOS 15 Sequoia or newer.
- `ai-export-linux-x86_64` and `agent-detect-linux-x86_64` are statically linked musl ELF binaries with no host glibc dependency; the Homebrew Linux floor is set by Homebrew itself and by the Desert Ant dependency.
- [Homebrew](https://brew.sh/) on this Mac is `7.0.22-120-gc1dac1d`. `brew trust --help` and the `trust/*.rb` source confirm:
  - non-official taps need explicit trust; trust entries live in `${XDG_CONFIG_HOME}/homebrew/trust.json` when set, otherwise `~/.homebrew/trust.json`;
  - `brew trust <user>/<tap>` trusts a whole tap by name, without the tap needing to be installed first;
  - `brew install <user>/<tap>/<formula>` trusts the named formula (`trust_fully_qualified_items!`), and in an interactive terminal also asks before doing so;
  - dependency formulae from an untrusted tap still fail with an error that refuses to load the formula from the untrusted tap and tells the user to run `brew trust --formula <user>/<tap>/<name>` or `brew trust <user>/<tap>`;
  - this host already has `desert-ant-labs/tap` tapped and `desert-ant-labs/tap/desertant` trusted at the formula level.
- Upstream [Desert-Ant-Labs/homebrew-tap](https://github.com/Desert-Ant-Labs/homebrew-tap) has `Formula/desertant.rb` at `1.5.2`:
  - macOS: `on_arm` only, `depends_on macos: :sonoma`; no Intel macOS URL or support;
  - Linux: `on_arm` (`desertant-linux-arm64.tar.gz`) and `on_intel` (`desertant-linux-x86_64.tar.gz`);
  - installs the archive contents in `libexec` and symlinks `desertant` and `da` into `bin`; license is `:cannot_represent`;
  - its README states Homebrew asks to approve an unknown tap on install, that answering the prompt covers one cask/formula, and `brew trust desert-ant-labs/tap` covers the whole tap.
- Homebrew core ([formulae.brew.sh](https://formulae.brew.sh/)):
  - `sqlite` `3.55.0`, keg-only with reason `:provided_by_macos`; bottles exist for `arm64_linux`, `x86_64_linux`, `arm64_sonoma`, `arm64_sequoia`, `arm64_tahoe`, `arm64_golden_gate`;
  - `gitleaks` `8.30.1`, not keg-only; bottles exist for `x86_64_linux`, `arm64_linux`, `arm64_sonoma`, `arm64_sequoia`, `arm64_tahoe`, `arm64_golden_gate`.
- [Homebrew Support Tiers](https://docs.brew.sh/Support-Tiers): Tier 1 Linux is Ubuntu within support, glibc `>= 2.39`, default prefix, ARM64 or x86_64 with SSSE3; Tier 1 macOS is official Apple Silicon hardware on current CI-covered macOS releases. Intel macOS is not Tier 1, which matches the decision to drop it from the tap.
- GitHub-hosted runner labels exist for the Homebrew matrix: `macos-15` (arm64), `ubuntu-24.04`, `ubuntu-24.04-arm`.
- Current Scoop bucket manifests are at `agent-detect` `2026.12.29-1` and `ai-export` `2026.12.22-1`, so the Excavator workflow is keeping pace with releases.
- Neither repository's `build.zig` creates a local `XDG_BIN_HOME` symlink yet. Both use `scripts/zig` (PowerShell `zig.ps1` wrapper) with pinned Zig 0.17.x (ai-export 0.17.0, agent-detect 0.17.1); Zig 0.17 builds have no custom `Step` kind, so the symlink step can run a small host-compiled Zig helper via `b.addRunArtifact`.

## Decisions for review

| # | Decision | Proposed choice | Why |
| --- | --- | --- | --- |
| 1 | Tap location and name | New public repository `bevry-vibes/homebrew-tap`; tap name `bevry-vibes/tap`; formulae `Formula/agent-detect.rb` and `Formula/ai-export.rb` | Matches the umbrella plan, keeps packaging out of source repos, and gives install commands such as `brew install bevry-vibes/tap/ai-export`. |
| 2 | Platform coverage | Both formulae support macOS arm64 (Apple silicon), Linux x86_64, and Linux arm64. macOS Intel is excluded from the tap; release builds keep publishing the macOS x86_64 raw binaries | Owner decision: Homebrew no longer works well on Intel macOS. Linux on both architectures is supported by Homebrew on Linux. |
| 3 | Binary source per platform | `on_macos do on_arm ... end` + `on_linux do on_arm/on_intel ... end` URL and `sha256` blocks pointing at the existing release assets | The released binaries already cover those platforms; no bottles or builds are needed. Explicit `version` plus `#{version}` in the base URL keeps the formula stable for the updater. |
| 4 | macOS minimum | `depends_on macos: :sequoia` in both formulae | Verified `minos 15.0` in both macOS arm64 binaries. Upstream Desert Ant requires Sonoma; our binaries are stricter. |
| 5 | Dependencies | `agent-detect`: `sqlite`. `ai-export`: `sqlite`, `gitleaks`, same-tap `agent-detect`, plus `desert-ant-labs/tap/desertant` on Apple silicon macOS and all Linux | Gives full-feature installs from one command. No Intel macOS dependency exists. |
| 6 | Same-tap dependency spelling | Use `depends_on "bevry-vibes/tap/agent-detect"` (fully qualified) in `ai-export.rb`; keep unqualified `"agent-detect"` only if `brew audit --strict` or resolution requires it | Bare names resolve core-first and then scan all installed taps, so they are ambiguous if a formula of the same name ever lands in core or another tap. |
| 7 | PATH wrapper | Install each binary in `libexec`, write an executable `bin/ai-export` / `bin/agent-detect` wrapper that prepends `Formula["sqlite"].opt_bin` to `PATH` and `exec`s the real binary with `"$@"`; preserve the caller's environment | `sqlite` is keg-only on macOS, so live detection and session-store features need `sqlite3` on `PATH`. Wrappers keep user `AGENT_DETECT`, `GITLEAKS`, and `DESERTANT` overrides intact. |
| 8 | Desert Ant handling | Depend on upstream `desert-ant-labs/tap/desertant`; do not duplicate the formula; `caveats` and README state first-use model downloads (`desertant doctor`, `da init`) | Avoids forking upstream packaging and inherits its Apple silicon and Linux binaries, its `desertant`/`da` links, and its model cache behaviour. |
| 9 | Homebrew 7 trust documentation | README and tap README instruct `brew trust bevry-vibes/tap` and `brew trust desert-ant-labs/tap` before install; document the per-formula trust alternative and where trust is stored | Installing only the fully qualified top-level formula does not trust same-tap or cross-tap dependencies. Trusting both taps up front makes the clean-install path one extra command. |
| 10 | Update automation | Daily scheduled (`17 6 * * *`) and `workflow_dispatch` `update.yml` in the tap repository runs a small dependency-free Ruby updater (`scripts/update_formulae.rb`) that reads each project's latest GitHub release and `checksums.txt`, rewrites `version` and `sha256` lines, validates, and commits only when something changed | No app-store cache to defeat; daily is enough and `workflow_dispatch` lets a maintainer update immediately after a release. Avoids pointless four-hour polling and keeps the no-cross-repo-token rule. |
| 11 | Validation in CI | `validate.yml` runs on pull requests, pushes to `main`, and `workflow_dispatch`: `brew style`/`brew audit --strict` plus a clean-install matrix on `macos-15`, `ubuntu-24.04`, `ubuntu-24.04-arm`, then formula tests and dependency/version smoke checks | Exercises all supported tap platforms on every change and proves the trust and dependency flow before publishing. |
| 12 | Local build symlink | Apply umbrella plan section 1 in both repos: default native `zig build` creates `XDG_BIN_HOME` (or `~/.local/bin`, Windows `%USERPROFILE%\.local\bin`) symlink to the installed local binary only when nothing exists at that path; POSIX failures fail the build; Windows symlink privilege failures warn and keep the build green; integrate with tests | Makes a local build directly invocable without overriding an existing Homebrew or install-managed entry; an existing entry (file, directory, symlink, broken symlink) is never replaced. |
| 13 | Scope boundary | This slice implements the Homebrew tap (macOS Apple silicon + Linux) and the local build symlink. AppImage, `.deb`/`.rpm`, mise docs, Nix, pkgx, Snap, casks, homebrew-core PRs, and Zig source CLI changes are excluded | Owner decision 2026-12-30: skip those channels now; pkgx and Snap remain deferred. |

## Implementation

### 1. Local build symlink in `XDG_BIN_HOME` (both repositories)

Apply the same behaviour to `ai-export` and `agent-detect`, per umbrella plan section 1:

- The default native build (`zig build` / `./scripts/zig build`) creates a symlink after it installs the local binary.
- Resolve the destination directory from `XDG_BIN_HOME` when set and non-empty. Otherwise use `$HOME/.local/bin` on Unix and `%USERPROFILE%\.local\bin` on Windows.
- Create the destination directory when missing.
- Link name is `ai-export` or `agent-detect` on Unix, and `ai-export.exe` or `agent-detect.exe` on Windows.
- Target is the absolute path to the installed local binary, usually `<repo>/zig-out/bin/<name>`, canonicalised before linking.
- If any entry already exists at the destination path, leave it unchanged: regular file, directory, symlink to another target, and broken symlink. Try the symlink operation and treat `PathAlreadyExists` as success with no change.
- On POSIX, a real symlink failure fails the build with a clear message. On Windows, failure to create the symlink for lack of privilege prints a clear warning naming the path and the Developer Mode or `mklink` instruction, and keeps the build successful.
- Apply only to the default native install step: skip when the build target is not the host (`-Dtarget`/cross-compilation), and never run during `zig build test`, `zig build dist`, or `agent-detect`'s `zig build dev` step.
- Zig 0.17 build steps have no custom step kind, so add `scripts/local-bin-symlink.zig` (a small host-compiled helper) and run it via `b.addRunArtifact` with `has_side_effects = true`, after the native install artifact and before the top-level install step completes. The helper receives the installed binary path, resolves the environment and target, creates the destination directory, and calls `std.Io.Dir.symLink`.

Update `README.md` and `DESIGN.md` (and `CONTRIBUTING.md` / `zig.md` where development builds are described) with the symlink behaviour, that an existing installed binary prevents the symlink, and how to switch to the local build intentionally (for example removing the symlink or placing `XDG_BIN_HOME` earlier on `PATH`).

Add `scripts/test-local-bin-symlink.sh` (POSIX integration test; wired into CI) covering with a temporary `XDG_BIN_HOME`:

1. a fresh build creates the symlink and the symlink target runs `--version`;
2. a second build leaves the existing symlink unchanged;
3. an existing regular file stays byte-for-byte unchanged;
4. an existing broken symlink stays unchanged;
5. an unset `XDG_BIN_HOME` falls back to a temporary `HOME/.local/bin`;
6. `zig build test` and `zig build dist` do not touch `XDG_BIN_HOME`, and `agent-detect`'s `zig build dev` does not create a symlink.

### 2. Create `bevry-vibes/homebrew-tap`

Create the new public repository with default branch `main`, description, and the GitHub topic `homebrew-tap`. Proposed file tree:

```text
homebrew-tap/
  README.md
  .gitattributes
  Formula/
    agent-detect.rb
    ai-export.rb
  scripts/
    update_formulae.rb
  .github/
    workflows/
      update.yml
      validate.yml
```

The `README.md` documents:

```sh
brew trust bevry-vibes/tap
brew trust desert-ant-labs/tap   # Apple silicon macOS and Linux: provides desertant
brew install bevry-vibes/tap/agent-detect
brew install bevry-vibes/tap/ai-export
```

It also covers: the `brew trust` requirement and `trust.json` location; the dependency sets (`agent-detect` installs `sqlite`; `ai-export` installs `sqlite`, `gitleaks`, `agent-detect`, and `desertant`); macOS Apple silicon and macOS 15+ requirement; Intel macOS not supported by the tap (use the raw macOS x86_64 release binary); Linux prerequisites (Homebrew on Linux Tier 1 configuration: Ubuntu 24.04+ / glibc 2.39+); first-use Desert Ant model downloads; links to both source repositories; and the daily updater cadence.

### 3. Formulae

Both formulae follow the upstream `desertant.rb` structure: explicit `version`, `base` URL built from `#{version}`, platform URL/`sha256` blocks, `install`, `caveats` where needed, and `test`.

`Formula/agent-detect.rb`:

```ruby
class AgentDetect < Formula
  desc "Infer the current agent's harness, provider, and model"
  homepage "https://github.com/bevry-vibes/agent-detect"
  version "2026.12.29-1"
  license "RPL-1.5"

  base = "https://github.com/bevry-vibes/agent-detect/releases/download/#{version}"

  on_macos do
    on_arm do
      url "#{base}/agent-detect-macos-aarch64"
      sha256 "<sha256 from checksums.txt>"
    end
  end

  on_linux do
    on_arm do
      url "#{base}/agent-detect-linux-aarch64"
      sha256 "<sha256 from checksums.txt>"
    end
    on_intel do
      url "#{base}/agent-detect-linux-x86_64"
      sha256 "<sha256 from checksums.txt>"
    end
  end

  depends_on macos: :sequoia
  depends_on "sqlite"

  def install
    binary = Dir["agent-detect-*"].first
    libexec.install binary => "agent-detect"
    (bin/"agent-detect").write <<~SH
      #!/bin/sh
      export PATH="#{Formula["sqlite"].opt_bin}:$PATH"
      exec "#{libexec}/agent-detect" "$@"
    SH
    chmod 0755, bin/"agent-detect"
  end

  test do
    assert_match version.to_s, shell_output("#{bin}/agent-detect --version")
  end
end
```

`Formula/ai-export.rb` uses the same shape with:

- `version` set to the current latest `ai-export` tag (`2026.12.22-1` unless a newer checksum-bearing release exists by implementation time);
- `desc` `"Export AI harness chats to Markdown and JSON files on disk"`;
- `homepage` `"https://github.com/bevry-vibes/ai-export"`; `license "RPL-1.5"`;
- `on_macos do on_arm` URL for `ai-export-macos-aarch64`; `on_linux` URLs for `ai-export-linux-aarch64` and `ai-export-linux-x86_64`; no macOS Intel block;
- dependencies `depends_on macos: :sequoia`, `depends_on "sqlite"`, `depends_on "gitleaks"`, `depends_on "bevry-vibes/tap/agent-detect"`, plus `depends_on "desert-ant-labs/tap/desertant"` inside `on_macos do on_arm do ... end end` and inside `on_linux do ... end`;
- the same wrapper approach with `#{Formula["sqlite"].opt_bin}` prepended to `PATH`;
- `caveats` for Desert Ant's first-use model downloads (`desertant doctor` / `da init`);
- `test` running `#{bin}/ai-export --version`.

Do not add a `desertant.rb` copy, bottles, casks, or a macOS Intel block. The release workflows keep building the macOS x86_64 raw binaries unchanged.

### 4. Updater script and workflow

`scripts/update_formulae.rb` (standard-library Ruby only):

- For each formula (`agent-detect`, `ai-export`): `GET https://api.github.com/repos/bevry-vibes/<name>/releases/latest` (using `GITHUB_TOKEN` when present for rate limits), read `tag_name`, download that release's `checksums.txt`, and parse `<sha256>  <basename>` lines.
- In `Formula/<name>.rb`: replace the `version "..."` line and, for each platform asset basename present in the checksum file, replace the `sha256 "..."` line immediately following its `url "#{base}/<basename>"` line. Leave URLs untouched because they interpolate `#{version}`.
- Fail loudly if a release lacks `checksums.txt` or an expected asset basename; never silently leave a stale hash.
- Write files only when changed and print a summary.

`.github/workflows/update.yml`:

- Triggers: `workflow_dispatch` and a daily `schedule` (`17 6 * * *`, UTC). The Scoop Excavator's four-hour cadence is unnecessary here; dispatch after a release for an immediate bump.
- `permissions: contents: write`; pinned `actions/checkout` (same pinned commit as the scoop-bucket workflow); runs on `ubuntu-latest` with the preinstalled Homebrew.
- Runs `ruby scripts/update_formulae.rb`, then `brew style Formula/*.rb` (and `brew audit --strict` where the runner supports it), fails on validation errors, and commits with the Actions bot identity only when the working tree changed.
- No cross-repository token; only the repository's own `GITHUB_TOKEN`.

### 5. Validation workflow

`.github/workflows/validate.yml` triggers on `pull_request`, `push` to `main`, and `workflow_dispatch`:

- **Style/audit job** on `ubuntu-latest`: `brew style Formula/*.rb`, `brew audit --strict --formula bevry-vibes/tap/ai-export` and `... bevry-vibes/tap/agent-detect` after placing the checkout at `$(brew --repository)/Library/Taps/bevry-vibes/homebrew-tap` (or the exact alternative if `brew audit` accepts local paths).
- **Install matrix job** with `strategy.matrix` over `macos-15`, `ubuntu-24.04`, `ubuntu-24.04-arm`: ensure Homebrew is on `PATH` (preinstalled on GitHub runners; install via the official script only if a label lacks it), place the checkout as the `bevry-vibes/tap` tap, run `brew trust bevry-vibes/tap` and `brew trust desert-ant-labs/tap`, then:
  - `brew install bevry-vibes/tap/agent-detect`, verify `agent-detect --version`, `sqlite3 --version`, and a recipe-mode `agent-detect identify` smoke check through the wrapper;
  - `brew install bevry-vibes/tap/ai-export`, verify `ai-export --version`, `ai-export --help`, `agent-detect --version`, `sqlite3 --version`, `gitleaks version`, `desertant --version`, and `da --version`;
  - `brew test bevry-vibes/tap/agent-detect` and `brew test bevry-vibes/tap/ai-export`;
  - assert the untrusted-dependency error path once (without prior trust) and confirm it names `brew trust`.

### 6. Source repository README and development documentation updates

`ai-export/README.md`:

- Add a **Homebrew (macOS Apple silicon and Linux)** installation block under `### installation`, after the Scoop block:

```sh
brew trust bevry-vibes/tap
brew trust desert-ant-labs/tap   # Apple silicon macOS and Linux
brew install bevry-vibes/tap/ai-export
```

- State that the formula installs `sqlite`, `gitleaks`, `agent-detect`, and (on Apple silicon macOS and Linux) `desertant`, and that `sqlite` is keg-only on macOS so the wrapper adds `Formula["sqlite"].opt_bin` to `PATH`.
- Document the limits: macOS 15 Sequoia or newer on Apple silicon only (the tap does not support Intel macOS; the raw `ai-export-macos-x86_64` binary remains available); Homebrew on Linux requires its Tier 1 configuration (Ubuntu 24.04+ / glibc 2.39+); Desert Ant model weights download on first use (`desertant doctor`, `da init`).
- Add the local-build symlink note to the development/contributing docs as described in section 1.

`agent-detect/README.md`:

- Add a **Homebrew (macOS Apple silicon and Linux)** block:

```sh
brew trust bevry-vibes/tap
brew install bevry-vibes/tap/agent-detect
```

- Note that `sqlite` is installed as a dependency and that the wrapper adds it to `PATH` for live session-store detection; document macOS 15+ Apple silicon and Linux Homebrew prerequisites; note Intel macOS is not supported by the tap (raw macOS x86_64 binary remains available).
- Add the local-build symlink note to `CONTRIBUTING.md` / `DESIGN.md` as described in section 1.

No CLI behavior changes are needed in either repository; only `build.zig`, the symlink helper, its integration test script, docs, and CI wiring change.

## Order of work

1. Revise this plan (done) and commit it.
2. Implement the local build symlink helper, build.zig wiring, docs, and integration test script in `ai-export` and `agent-detect`; run `zig build test` and the integration script locally.
3. Create `bevry-vibes/homebrew-tap` with README, `.gitattributes`, both formulae seeded from the current release `checksums.txt` values, the updater script, and workflows; push the initial commit.
4. Run `brew style`/`brew audit --strict` locally on the formulae; fix any style or dependency-spelling findings (decision 6).
5. Dispatch `validate.yml` and confirm all three runner platforms install and run the full dependency set; dispatch `update.yml` and confirm it makes no commit when formulae are current.
6. Update both source READMEs (Homebrew sections and local-build symlink docs) and commit them.
7. Run the README commands verbatim against the published tap on Apple silicon macOS; use CI for Linux; record trust/dependency quirks in the tap README.
8. Record implementation results in this plan, regenerate the companion, and commit/push.

## Verification

- Local build symlink (both repositories): `zig build` in a fresh temp `XDG_BIN_HOME` creates the symlink and the link target runs `--version`; second build leaves the link unchanged; existing regular file stays byte-for-byte unchanged; existing broken symlink stays unchanged; unset `XDG_BIN_HOME` falls back to temp `HOME/.local/bin`; `zig build test`, `zig build dist`, and `agent-detect`'s `zig build dev` do not touch `XDG_BIN_HOME`; build with a non-native `-Dtarget` does not create the link.
- In the tap repository: `brew style Formula/*.rb` and `brew audit --strict --formula bevry-vibes/tap/agent-detect` / `... ai-export` pass; both formulae parse and the updater resolves each project's latest CalVer release and its three Homebrew asset hashes from `checksums.txt`.
- Clean install matrix on GitHub-hosted `macos-15` (arm64), `ubuntu-24.04`, `ubuntu-24.04-arm`:
  - `brew trust bevry-vibes/tap` + `brew trust desert-ant-labs/tap` then `brew install bevry-vibes/tap/agent-detect`: `agent-detect --version`, `sqlite3 --version`, recipe-mode `identify` succeeds;
  - same trust then `brew install bevry-vibes/tap/ai-export`: all commands resolve and report versions (`ai-export --version`, `ai-export --help`, `agent-detect --version`, `sqlite3 --version`, `gitleaks version`, `desertant --version`, `da --version`);
  - `brew test` passes for both formulae;
  - an untrusted-tap attempt (fresh trust store with only the fully qualified formula install) shows the dependency trust error and names the `brew trust` command that fixes it.
- Run the README Homebrew commands verbatim in clean shells on Apple silicon macOS and Linux; confirm `brew trust` entries land in `trust.json` and survive new shells.
- Run `update.yml` manually when current (no commit) and after a new release (version and all three hashes update in one commit); confirm no cross-repository secrets are required.
- Confirm the existing release workflows, `checksums.txt` assets, raw binaries (including the macOS x86_64 binaries), and Scoop manifests are unchanged and still pass.
- Confirm no `desertant.rb` copy exists in `bevry-vibes/homebrew-tap`.

## Risks and mitigations

- **Homebrew 7 trust friction.** Users who only run `brew install bevry-vibes/tap/ai-export` hit trust failures on `bevry-vibes/tap/agent-detect` and `desert-ant-labs/tap/desertant`. Mitigate with README commands that trust both taps first, test the untrusted path, and put the exact error and fix in the tap README.
- **Cross-tap dependency drift.** `desert-ant-labs/tap/desertant` could move, rename, or change platform support. Depend on the upstream tap only; never vendor it; re-verify the upstream formula before release checks as the Scoop slice does for its bucket.
- **macOS Intel omission.** The tap excludes Intel macOS by owner decision; Intel users keep the raw `*-macos-x86_64` release binary. Say so clearly in both READMEs and the tap README so the tap failure is not mistaken for missing binaries.
- **macOS 15 floor.** Both binaries declare `minos 15.0`; `depends_on macos: :sequoia` blocks older macOS with a clear Homebrew message. Verify the audit rubocop accepts the requirement alongside the `on_macos`/`on_linux` URL blocks.
- **Linux prerequisites.** Homebrew on Linux is Tier 1 only on Ubuntu within support (glibc 2.39+), and Desert Ant needs glibc 2.35, `libcurl`, and `libstdc++`. Document the supported configuration and test on `ubuntu-24.04` and `ubuntu-24.04-arm`; keep raw static binaries as the fallback for musl or older systems.
- **Updater corrupts a formula.** Regex rewriting of `sha256` lines could mismatch if a formula is hand-edited. Keep one asset per URL block, fail loudly on missing basenames, run `brew style`/`brew audit` before committing, and commit only when files changed.
- **Same-tap dependency ambiguity.** Bare `agent-detect` can become ambiguous if another tap or core carries that name; fully qualify `bevry-vibes/tap/agent-detect` unless audit/style rejects it, and test resolution in the validate workflow.
- **Build side effects.** The symlink step writes outside the repository. Keep it to the default native install step, never overwrite an existing entry, skip cross-target builds, and keep the Windows privilege failure non-fatal with a clear message.

## Implementation results

Implemented on 2026-12-30 (with owner revisions applied):

- **Plan revisions committed:** `4517a0a` (`docs(plans): revise Homebrew slice and include build symlink`).
- **Local build symlink (both repositories):**
  - `ai-export` commit `5645cb4` and `agent-detect` commit `bc34bb5` (`feat(build): link local build into XDG_BIN_HOME`), plus `agent-detect` CI fix `be48742`.
  - Added `scripts/local-bin-symlink.zig`, a host-compiled Zig helper run by the default native install step via `b.addRunArtifact` with `has_side_effects = true`. It runs only when `native_target.query.isNative()` (skipped for `-Dtarget` cross builds), never during `zig build test`, `zig build dist`, or `agent-detect`'s `zig build dev`. The target is the canonical `zig-out/bin/<name>[.exe]` path; destination is `XDG_BIN_HOME` when set/non-empty, otherwise `$HOME/.local/bin` (Unix) or `%USERPROFILE%\.local\bin` (Windows). Existing entries are preserved via `PathAlreadyExists`; Windows privilege failures warn and keep the build green; POSIX failures fail the build.
  - Added `scripts/test-local-bin-symlink.sh` covering fresh creation and target execution, second-build preservation, regular-file and broken-symlink preservation, unset-`XDG_BIN_HOME` HOME fallback, and no-op assertions for `zig build test`, cross-target build, `zig build dist`, and `agent-detect` `zig build dev`. Wired into `ai-export` GitHub Actions test matrix and CircleCI macOS job, and `agent-detect` GitHub Actions smoke job. Documented in `ai-export/DESIGN.md`, `agent-detect/CONTRIBUTING.md`, `agent-detect/zig.md`, and `agent-detect/DESIGN.md`.
  - Verified locally on this Apple silicon Mac for both repositories (all integration cases pass). CI: `ai-export` build workflow [52642769472](https://github.com/bevry-vibes/ai-export/actions/runs/52642769472) passed (ubuntu integration tests, windows unit tests, dist); `agent-detect` build workflow [52642839790](https://github.com/bevry-vibes/agent-detect/actions/runs/52642839790) passed (including the integration tests).

- **Homebrew tap repository:** created public [`bevry-vibes/homebrew-tap`](https://github.com/bevry-vibes/homebrew-tap) with topic `homebrew-tap`, defaults branch `main`, and files `README.md`, `.gitattributes`, `Formula/agent-detect.rb`, `Formula/ai-export.rb`, `scripts/update_formulae.rb`, `.github/workflows/update.yml`, `.github/workflows/validate.yml`. History: `35278df` initial formulae/workflows/README, `f81e66a` scope macOS requirement, `a7691b4` make release binaries executable, `8f3057d` chmod one path at a time, `2e4a7db` document desert-ant tap prerequisite, `248f4e8` drop Linux desertant dependency.
- **Final formulae:** no macOS Intel blocks (releases still publish `*-macos-x86_64` raw binaries); `on_macos` has `depends_on macos: :sequoia` plus `on_arm` URL; `on_linux` has `on_arm` and `on_intel` URLs. `agent-detect` depends on `sqlite`; `ai-export` depends on `bevry-vibes/tap/agent-detect`, `gitleaks`, `sqlite`, and (inside `on_macos do on_arm`) `desert-ant-labs/tap/desertant`. Both install into `libexec`, `chmod 0755` the binary, and write a `bin/` wrapper prepending `formula_opt_bin("sqlite")` to `PATH`. No `desertant.rb` copy exists in the tap.
- **Deviations discovered and fixed during implementation:**
  1. `depends_on macos: :sequoia` had to move inside the `on_macos` block: a top-level `depends_on macos:` requirement made Homebrew on Linux refuse the formula with `This formula requires macOS.` (`agent-detect` failed on Ubuntu until fixed).
  2. Homebrew does not preserve the executable bit on single-file release downloads, so the formula now `chmod 0755`s the `libexec` binary as well as the wrapper; and Homebrew's `chmod` helper accepts one path per call.
  3. `brew install` does not tap a dependency's third-party tap automatically; the macOS instructions and validation workflow now `brew tap desert-ant-labs/tap` and `brew trust desert-ant-labs/tap` before installing `ai-export`.
  4. The upstream `desert-ant-labs/tap/desertant` formula (v1.5.2) still has a top-level `depends_on macos: :sonoma` stanza, which Homebrew 7 rejects on Linux (`desertant: This formula requires macOS.`), reported upstream in [Desert-Ant-Labs/desert-ant-cli#52](https://github.com/Desert-Ant-Labs/desert-ant-cli/issues/52). Per the no-duplication decision, `ai-export` therefore does not depend on `desertant` on Linux; the tap README and `ai-export/README.md` document the Linux installer fallback (`curl -fsSL https://desertant.com/install.sh | sh`) for companion redaction and titles. Once upstream scopes that requirement inside `on_macos`, the Linux dependency can be added back in one line.
  5. `brew style` fixes: dependency order, `formula_opt_bin("sqlite")` instead of `Formula["sqlite"].opt_bin`, and a single `on_macos`/`on_linux` block per formula (conditional `depends_on` entries live inside the same blocks as the URLs).
- **Validation workflows:**
  - `update.yml` dispatched manually ([52642163844](https://github.com/bevry-vibes/homebrew-tap/actions/runs/52642163844)): success, no commit because both formulae were current. Local synthetic-version test verified both formulae are rewritten back to current tags/hashes.
  - `validate.yml` on `248f4e8` ([52644850811](https://github.com/bevry-vibes/homebrew-tap/actions/runs/52644850811)): Style and audit passed (`brew style`, `brew audit --strict --online`); Install (`ubuntu-24.04`) and Install (`ubuntu-24.04-arm`) passed (trust step, untrusted-dependency error path naming `brew trust`, `brew install` of both formulae, wrapper sqlite grep, `brew test` for both, `desertant` absent on Linux asserted). Install (`macos-15`) was still queued (GitHub Apple silicon capacity) at write time.
  - Local macOS install test on this Apple silicon Mac (Homebrew 7.0.22, temporary tap symlink, `HOMEBREW_NO_INSTALL_UPGRADE=1` so the host's existing `desertant` 1.3.0 stayed untouched): `brew install bevry-vibes/tap/agent-detect` and `brew install bevry-vibes/tap/ai-export` both installed; `agent-detect --version`, `ai-export --version`, `ai-export --help`, `sqlite3 --version`, `gitleaks version`, `desertant --version`, `da --version`, wrapper sqlite-path greps, and `brew test` for both formulae passed; `brew uninstall` of both formulae, the temporary tap symlink, and the `bevry-vibes/tap` trust entry were removed afterwards (host's `desertant` 1.3.0, `gitleaks`, and `sqlite` unchanged).
  - Local `brew style Formula/*.rb` and `brew audit --strict --online --formula` passed on this Mac (Homebrew 7.0.22) with a temporary local tap symlink, then tap/trust were removed.
- **Source README updates:** `ai-export/README.md` Homebrew section (commits `5e483d3`, `00756bd`, `37b6ab0`) with macOS Apple silicon + Linux install, trust/tap steps, platform limits, Intel macOS fallback, and the Linux Desert Ant limitation; `agent-detect/README.md` Homebrew section (`9f7cc18`).
- **Skipped per owner decision:** AppImage, `.deb`/`.rpm`, mise documentation, Nix flake; pkgx and Snap remain deferred.
