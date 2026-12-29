# ai-export and agent-detect: Homebrew formulae for macOS and Linux

* Assisted-by: OpenCode · DeepSeek V4.1 Flash <opencode-opencodego-deepseekv41flash@local>
* Companion: [1798587637490-ai-export-agent-detect-homebrew-formulae.companion.md](1798587637490-ai-export-agent-detect-homebrew-formulae.companion.md)

Status: proposed — plan for review; no tap repository, formula, or workflow has been created yet.

## Context

The umbrella packaging plan ([1797441864487-ai-export-packaging-and-local-build-symlink.md](1797441864487-ai-export-packaging-and-local-build-symlink.md)) recommends a Homebrew tap for both tools as the macOS channel and defers Linux until later. The Scoop slice ([1797927115517-ai-export-agent-detect-scoop-packages.md](1797927115517-ai-export-agent-detect-scoop-packages.md)) is implemented and verified: [bevry-vibes/scoop-bucket](https://github.com/bevry-vibes/scoop-bucket) holds both manifests, the Excavator updater and PR workflow, and both READMEs have Scoop install sections.

Umbrella packaging status at plan time (2026-12-30):

- Done: `checksums.txt` release assets in both repositories; Scoop bucket, workflows, and README sections.
- Planned in this slice: Homebrew tap for macOS and Linux.
- Still pending from the umbrella plan: local `XDG_BIN_HOME` build symlink, AppImage, `.deb`/`.rpm`, mise documentation, Nix flake; pkgx and Snap remain deferred.

The request for this slice: implement the Homebrew option for `ai-export` and `agent-detect` on macOS and Linux. This plan turns that slice into concrete changes and revises the umbrella Homebrew decisions where current facts differ:

| Umbrella plan | Revised for this slice |
| --- | --- |
| Homebrew tap targets macOS; Linuxbrew only after separate validation | One shared tap supports macOS and Linux ([Homebrew on Linux](https://docs.brew.sh/Homebrew-on-Linux)) from the start, on both supported architectures |
| Upstream dependency is `desert-ant-labs/tap/desertant` | Same tap name; verified repository is [Desert-Ant-Labs/homebrew-tap](https://github.com/Desert-Ant-Labs/homebrew-tap) with `Formula/desertant.rb` at `1.5.2` |
| Homebrew 6 tap trust | Homebrew 7.0.22 at plan time; trust mechanics verified against its source |
| Tap update automation not chosen yet | Scheduled + manually dispatchable updater workflow in the tap repository, matching the Scoop Excavator model |
| Binary platform floors not stated | Both macOS binaries require macOS 15 (Sequoia); Linux binaries are static musl and the Desert Ant dependency sets the Linux floor through Homebrew's own supported configurations |

## Verified current state (2026-12-30)

- [bevry-vibes/homebrew-tap](https://github.com/bevry-vibes/homebrew-tap) does not exist yet; the authenticated account has org-admin access to `bevry-vibes`.
- Latest [bevry-vibes/ai-export](https://github.com/bevry-vibes/ai-export) release is `2026.12.22-1`; assets are the six raw platform binaries plus `checksums.txt`.
- Latest [bevry-vibes/agent-detect](https://github.com/bevry-vibes/agent-detect) release is `2026.12.29-1`; assets are the matching six raw binaries plus `checksums.txt`.
- Both `checksums.txt` files use `<lowercase-sha256>  <basename>` lines, sorted by filename.
- Downloaded `ai-export-macos-aarch64` and `agent-detect-macos-aarch64` from the releases: Mach-O arm64 executables with `LC_BUILD_VERSION minos 15.0`. Both binaries therefore require macOS 15 Sequoia or newer.
- `ai-export-linux-x86_64` and `agent-detect-linux-x86_64` are statically linked musl ELF binaries. They have no host glibc dependency; the Homebrew Linux floor is set by Homebrew itself and by the Desert Ant dependency.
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
  - `sqlite` `3.55.0`, keg-only with reason `:provided_by_macos`; bottles exist for `arm64_linux`, `x86_64_linux`, `arm64_sonoma`, `arm64_sequoia`, `arm64_tahoe`, `arm64_golden_gate`; there is currently no Intel macOS bottle, so Intel macOS builds `sqlite` from source (needs Command Line Tools);
  - `gitleaks` `8.30.1`, not keg-only; bottles exist for `x86_64_linux`, `arm64_linux`, `arm64_sonoma`, `arm64_sequoia`, `arm64_tahoe`, `arm64_golden_gate`, and Intel `sonoma` (usable from macOS 15 Intel too).
- [Homebrew Support Tiers](https://docs.brew.sh/Support-Tiers): Tier 1 Linux is Ubuntu within support, glibc `>= 2.39`, default prefix, ARM64 or x86_64 with SSSE3; Tier 1 macOS is official Apple Silicon hardware on current CI-covered macOS releases. Intel macOS is not Tier 1.
- GitHub-hosted runner labels exist for the full matrix: `macos-15` (arm64), `macos-15-intel`, `ubuntu-24.04`, `ubuntu-24.04-arm`.
- Current Scoop bucket manifests are at `agent-detect` `2026.12.29-1` and `ai-export` `2026.12.22-1`, so the Excavator workflow is keeping pace with releases.

## Decisions for review

| # | Decision | Proposed choice | Why |
| --- | --- | --- | --- |
| 1 | Tap location and name | New public repository `bevry-vibes/homebrew-tap`; tap name `bevry-vibes/tap`; formulae `Formula/agent-detect.rb` and `Formula/ai-export.rb` | Matches the umbrella plan, keeps packaging out of source repos, and gives install commands such as `brew install bevry-vibes/tap/ai-export`. |
| 2 | Platform coverage | Both formulae support macOS arm64, macOS Intel, Linux x86_64, and Linux arm64 | The user asked for macOS and Linux; one tap and one formula grammar covers all four. Homebrew on Linux is supported on both architectures. |
| 3 | Binary source per platform | `on_macos`/`on_linux` + `on_arm`/`on_intel` URL and `sha256` blocks pointing at the existing release assets | The released binaries already cover all four; no bottles or builds are needed. Explicit `version` plus `#{version}` in the base URL keeps the formula stable for the updater. |
| 4 | macOS minimum | `depends_on macos: :sequoia` in both formulae | Verified `minos 15.0` in both macOS binaries. Upstream Desert Ant requires Sonoma; our binaries are stricter. |
| 5 | Dependencies | `agent-detect`: `sqlite`. `ai-export`: `sqlite`, `gitleaks`, same-tap `agent-detect`, plus `desert-ant-labs/tap/desertant` on Apple silicon macOS and all Linux | Gives full-feature installs from one command. Intel macOS has no Desert Ant build, so it must not be a dependency there. |
| 6 | Same-tap dependency spelling | Use `depends_on "bevry-vibes/tap/agent-detect"` (fully qualified) in `ai-export.rb`; review `brew audit --strict` output and keep unqualified `"agent-detect"` only if Homebrew tooling prefers it | Bare names resolve core-first and then scan all installed taps, so they are ambiguous if a formula of the same name ever lands in core or another tap. Test both in a clean tap. |
| 7 | PATH wrapper | Install each binary in `libexec`, write an executable `bin/ai-export` / `bin/agent-detect` wrapper that prepends `Formula["sqlite"].opt_bin` to `PATH` and `exec`s the real binary with `"$@"`; preserve the caller's environment | `sqlite` is keg-only on macOS, so live detection and session-store features need `sqlite3` on `PATH`. Wrappers keep user `AGENT_DETECT`, `GITLEAKS`, and `DESERTANT` overrides intact. |
| 8 | Desert Ant handling | Depend on upstream `desert-ant-labs/tap/desertant`; do not duplicate the formula; no dependency on Intel macOS; `caveats` and README state the Intel limitation and the first-use model download (`desertant doctor`, `da init`) | Avoids forking upstream packaging, inherits its Linux and Apple silicon binaries, its `desertant`/`da` links, and its model cache behaviour. |
| 9 | Homebrew 7 trust documentation | README and tap README instruct `brew trust bevry-vibes/tap` and `brew trust desert-ant-labs/tap` before install; document the per-formula trust alternative and where trust is stored | Installing only the fully qualified top-level formula does not trust same-tap or cross-tap dependencies. Trusting both taps up front makes the clean-install path one extra command. |
| 10 | Update automation | Scheduled (every four hours) and `workflow_dispatch` `update.yml` in the tap repository runs a small dependency-free Ruby updater (`scripts/update_formulae.rb`) that reads each project's latest GitHub release and `checksums.txt`, rewrites `version` and `sha256` lines, validates, and commits only when something changed | Matches the Scoop Excavator cadence and the umbrella plan's no-cross-repo-token rule; `GITHUB_TOKEN` with `contents: write` is enough. |
| 11 | Validation in CI | `validate.yml` runs on pull requests, pushes to `main`, and `workflow_dispatch`: `brew style`/`brew audit --strict` plus a clean-install matrix on `macos-15`, `macos-15-intel`, `ubuntu-24.04`, `ubuntu-24.04-arm`, then formula tests and dependency/version smoke checks | Exercises all four platforms on every change and proves the trust and dependency flow before publishing. |
| 12 | Scope boundary | No casks, no homebrew-core pull requests, no Linux AppImage/`.deb`/`.rpm`, no mise/Nix/local-symlink changes, no Zig source changes | This slice is only the Homebrew channel for both tools, on macOS and Linux. |

## Implementation

### 1. Create `bevry-vibes/homebrew-tap`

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

It also covers: the `brew trust` requirement and `trust.json` location; the dependency sets (`agent-detect` installs `sqlite`; `ai-export` installs `sqlite`, `gitleaks`, `agent-detect`, and `desertant` where supported); Intel macOS lacking Desert Ant (redaction and titles fail closed; raw binaries remain available); first-use model downloads; macOS 15+ requirement; Linux prerequisites (Homebrew on Linux Tier 1 configuration: Ubuntu 24.04+ / glibc 2.39+); links to both source repositories; and the updater cadence.

### 2. Formulae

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
    on_intel do
      url "#{base}/agent-detect-macos-x86_64"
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
- `on_macos`/`on_linux` URL blocks for `ai-export-macos-aarch64`, `ai-export-macos-x86_64`, `ai-export-linux-aarch64`, `ai-export-linux-x86_64`;
- dependencies `depends_on macos: :sequoia`, `depends_on "sqlite"`, `depends_on "gitleaks"`, `depends_on "bevry-vibes/tap/agent-detect"`, plus `depends_on "desert-ant-labs/tap/desertant"` inside `on_macos do on_arm do ... end end` and inside `on_linux do ... end`;
- the same wrapper approach with `#{Formula["sqlite"].opt_bin}` prepended to `PATH`;
- `caveats` for Intel macOS (no Desert Ant build: redaction and titles unavailable; raw binaries still available) and for Desert Ant's first-use model downloads (`desertant doctor` / `da init`);
- `test` running `#{bin}/ai-export --version`.

Do not add a `desertant.rb` copy, bottles, casks, or a dependency on Desert Ant for Intel macOS.

### 3. Updater script and workflow

`scripts/update_formulae.rb` (standard-library Ruby only):

- For each formula (`agent-detect`, `ai-export`): `GET https://api.github.com/repos/bevry-vibes/<name>/releases/latest` (using `GITHUB_TOKEN` when present for rate limits), read `tag_name`, download that release's `checksums.txt`, and parse `<sha256>  <basename>` lines.
- In `Formula/<name>.rb`: replace the `version "..."` line and, for each platform asset basename present in the checksum file, replace the `sha256 "..."` line immediately following its `url "#{base}/<basename>"` line. Leave URLs untouched because they interpolate `#{version}`.
- Fail loudly if a release lacks `checksums.txt` or an expected asset basename; never silently leave a stale hash.
- Write files only when changed and print a summary (`ai-export 2026.12.22-1 -> ...`, per-asset hashes).

`.github/workflows/update.yml`:

- Triggers: `workflow_dispatch` and `schedule` every four hours (`20 */4 * * *`, matching the Scoop Excavator).
- `permissions: contents: write`; pinned `actions/checkout` (same pinned commit as the scoop-bucket workflow); runs on `ubuntu-latest` with the preinstalled Homebrew.
- Runs `ruby scripts/update_formulae.rb`, then `brew style Formula/*.rb` (and `brew audit --strict` where the runner supports it), fails on validation errors, and commits with the Actions bot identity only when the working tree changed. Commit message includes the new versions, e.g. `chore: update formulae to ai-export <tag>, agent-detect <tag>`.
- No cross-repository token; only the repository's own `GITHUB_TOKEN`.

### 4. Validation workflow

`.github/workflows/validate.yml` triggers on `pull_request`, `push` to `main`, and `workflow_dispatch`:

- **Style/audit job** on `ubuntu-latest`: `brew style Formula/*.rb`, `brew audit --strict --formula bevry-vibes/tap/ai-export` and `... bevry-vibes/tap/agent-detect` after placing the checkout at `$(brew --repository)/Library/Taps/bevry-vibes/homebrew-tap` (or documenting the exact alternative if `brew audit` accepts local paths).
- **Install matrix job** with `strategy.matrix` over `macos-15`, `macos-15-intel`, `ubuntu-24.04`, `ubuntu-24.04-arm`: ensure Homebrew is on `PATH` (preinstalled on GitHub runners; install via the official script only if a label lacks it), place the checkout as the `bevry-vibes/tap` tap, run `brew trust bevry-vibes/tap` and `brew trust desert-ant-labs/tap`, then:
  - `brew install bevry-vibes/tap/agent-detect`, verify `agent-detect --version`, `sqlite3 --version`, and a recipe-mode `agent-detect identify --harness=opencode --provider=opencode-go --model=<current> ` smoke check through the wrapper;
  - `brew install bevry-vibes/tap/ai-export`, verify `ai-export --version`, `ai-export --help`, `agent-detect --version`, `sqlite3 --version`, `gitleaks version`, and on Apple silicon/Linux `desertant --version` and `da --version`;
  - `brew test bevry-vibes/tap/agent-detect` and `brew test bevry-vibes/tap/ai-export`;
  - on `macos-15-intel`, assert `desertant` is absent and that `ai-export` still installs and runs with the Intel caveat;
  - assert the untrusted-dependency error path once (without prior trust) and confirm it names `brew trust`.

### 5. Source repository README updates

`ai-export/README.md`:

- Add a **Homebrew (macOS and Linux)** installation block under `### installation`, after the Scoop block:

```sh
brew trust bevry-vibes/tap
brew trust desert-ant-labs/tap   # Apple silicon macOS and Linux
brew install bevry-vibes/tap/ai-export
```

- State that the formula installs `sqlite`, `gitleaks`, `agent-detect`, and (on Apple silicon macOS and Linux) `desertant`, and that `sqlite` is keg-only on macOS so the wrapper adds `Formula["sqlite"].opt_bin` to `PATH`.
- Document the limits: macOS 15 Sequoia or newer on both architectures; Homebrew on Linux requires its Tier 1 configuration (Ubuntu 24.04+ / glibc 2.39+); Intel macOS has no Desert Ant build, so `companion` redaction and titles are unavailable there while the raw binaries remain available; Desert Ant model weights download on first use (`desertant doctor`, `da init`).
- Keep the existing Windows Desert Ant sentence unchanged.

`agent-detect/README.md`:

- Add a **Homebrew (macOS and Linux)** block:

```sh
brew trust bevry-vibes/tap
brew install bevry-vibes/tap/agent-detect
```

- Note that `sqlite` is installed as a dependency and that the wrapper adds it to `PATH` for live session-store detection; document macOS 15+ and Linux Homebrew prerequisites.

No source-code changes are needed in either repository.

## Order of work

1. Create `bevry-vibes/homebrew-tap` with README, `.gitattributes`, both formulae seeded from the current release `checksums.txt` values, the updater script, and workflows; push the initial commit.
2. Run `brew style`/`brew audit --strict` locally on the formulae; fix any style or dependency-spelling findings (decision 6).
3. Dispatch `validate.yml` and confirm all four runner platforms install and run the full dependency set (with the Intel Desert Ant limitation asserted); run `update.yml` manually and confirm it makes no commit when formulae are current.
4. Update both source READMEs with the Homebrew macOS and Linux sections and commit them.
5. Run the README commands verbatim against the published tap on Apple silicon macOS and Linux, and record any trust/dependency quirks (for example whether a per-formula trust of only `bevry-vibes/tap/ai-export` is sufficient) in the tap README.
6. On the next new release of either source repository, verify `update.yml` updates version and all four hashes together and commits only on change.

## Verification

- In the tap repository: `brew style Formula/*.rb` and `brew audit --strict --formula bevry-vibes/tap/agent-detect` / `... ai-export` pass; both formulae parse and `brew livecheck` or the updater resolves each project's latest CalVer release and its four asset hashes from `checksums.txt`.
- Clean install matrix on GitHub-hosted `macos-15` (arm64), `macos-15-intel`, `ubuntu-24.04`, `ubuntu-24.04-arm`:
  - `brew trust bevry-vibes/tap` + `brew trust desert-ant-labs/tap` then `brew install bevry-vibes/tap/agent-detect`: `agent-detect --version`, `sqlite3 --version`, recipe-mode `identify` succeeds;
  - same trust then `brew install bevry-vibes/tap/ai-export`: all commands resolve and report versions (`ai-export --version`, `ai-export --help`, `agent-detect --version`, `sqlite3 --version`, `gitleaks version`, and on Apple silicon macOS + Linux `desertant --version`, `da --version`);
  - on `macos-15-intel`: install succeeds without `desertant`, caveat explains redaction/title limitation;
  - `brew test` passes for both formulae;
  - an untrusted-tap attempt (fresh trust store with only the fully qualified formula install) shows the dependency trust error and names the `brew trust` command that fixes it.
- Run the README Homebrew commands verbatim in clean shells on Apple silicon macOS and Linux (and the Intel path on `macos-15-intel`); confirm `brew trust` entries land in `trust.json` and survive new shells.
- Run `update.yml` manually when current (no commit) and after a new release (version and all four hashes update in one commit); confirm no cross-repository secrets are required.
- Confirm the existing release workflows, `checksums.txt` assets, raw binaries, and Scoop manifests are unchanged and still pass.
- Confirm no `desertant.rb` copy exists in `bevry-vibes/homebrew-tap`.

## Risks and mitigations

- **Homebrew 7 trust friction.** Users who only run `brew install bevry-vibes/tap/ai-export` will hit trust failures on `bevry-vibes/tap/agent-detect` and `desert-ant-labs/tap/desertant`. Mitigate with README commands that trust both taps first, test the untrusted path, and put the exact error and fix in the tap README.
- **Cross-tap dependency drift.** `desert-ant-labs/tap/desertant` could move, rename, or change platform support. Depend on the upstream tap only; never vendor it; re-verify the upstream formula before release checks as the Scoop slice does for its bucket.
- **Intel macOS gaps.** Homebrew is not Tier 1 on Intel macOS, `sqlite` currently has no Intel macOS bottle (source build needs Command Line Tools), and Desert Ant has no Intel build. Keep the formulae working for the core feature set, document the Desert Ant caveat in `caveats` and README, and keep raw binaries as the fallback.
- **macOS 15 floor.** Both binaries declare `minos 15.0`; `depends_on macos: :sequoia` blocks older macOS with a clear Homebrew message. Verify the audit rubocop accepts the requirement alongside the `on_macos`/`on_linux` URL blocks.
- **Linux prerequisites.** Homebrew on Linux is Tier 1 only on Ubuntu within support (glibc 2.39+), and Desert Ant needs glibc 2.35, `libcurl`, and `libstdc++`. Document the supported configuration and test on `ubuntu-24.04` and `ubuntu-24.04-arm`; keep raw static binaries as the fallback for musl or older systems.
- **Updater corrupts a formula.** Regex rewriting of `sha256` lines could mismatch if a formula is hand-edited. Keep one asset per URL block, fail loudly on missing basenames, run `brew style`/`brew audit` before committing, and commit only when files changed.
- **Same-tap dependency ambiguity.** Bare `agent-detect` can become ambiguous if another tap or core carries that name; fully qualify `bevry-vibes/tap/agent-detect` unless audit/style rejects it, and test resolution in the validate workflow.
