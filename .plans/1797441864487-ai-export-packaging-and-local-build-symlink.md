# ai-export and agent-detect: distribution packaging and local build symlinks

* Assisted-by: OpenCode · DeepSeek V4.1 Flash <opencode-opencodego-deepseekv41flash@local>
* Companion: [1797441864487-ai-export-packaging-and-local-build-symlink.companion.md](1797441864487-ai-export-packaging-and-local-build-symlink.companion.md)

Status: proposed — evaluation and implementation plan; no packaging files or build changes are implemented yet

## Context

`ai-export` and `agent-detect` publish six raw binaries in GitHub Releases for Windows, macOS, and Linux on x86_64 and ARM64. The binaries work, but a new user must find and install the runtime tools that provide the complete feature set.

The request has two parts:

1. Evaluate packages for Linux (AppImage), Windows (Scoop), and macOS (Homebrew tap) that include or install the full-feature dependencies. Evaluate the same channels for `agent-detect`. Treat Snap and Nix as stretch goals.
2. Make local builds add a symlink in `XDG_BIN_HOME` to the local build when `XDG_BIN_HOME` has no entry with that name.

This plan records the dependency facts, compares the channels, recommends a scope, and defines the implementation and validation steps.

## Full-feature dependencies

`ai-export` uses external commands through `PATH` and environment overrides (`AGENT_DETECT`, `GITLEAKS`, `DESERTANT`). A complete installation must provide the following tools.

| Tool | Role in `ai-export` | Required for the full feature set | Platform and packaging facts |
| --- | --- | --- | --- |
| `agent-detect` | Resolves harness, provider, and model identities. Detects the current session. | Yes. Most commands need it unless the user passes explicit session or harness options. | Single Zig binary. No required runtime dependency. Optional `sqlite3` enables live detection for Kilo, OpenCode, Copilot, Crush, Hermes, and MiniMax Code. Linux builds are static musl. |
| `sqlite3` | Reads database-backed harness stores and supports session actions. | Yes. Missing `sqlite3` skips SQLite stores with a warning, or fails an action that needs them. | SQLite CLI 3.33 or newer is needed for `-json` output. Homebrew `sqlite` is keg-only on macOS. Scoop `main` has `sqlite` for 64bit and arm64. |
| `gitleaks` | Redacts technical secrets such as API keys, tokens, and private keys. | Yes. Missing `gitleaks` fails redaction closed. | Static Go binary from v8.30.1. Release assets exist for macOS, Linux, and Windows on x86_64 and arm64. Homebrew core and Scoop `main` have `gitleaks`. |
| `desertant` (or `da`) | Provides Desert Ant Redact and Title. Redact removes approved identity and financial categories. Title writes entry titles. | Yes for `companion` redaction and titles. Title absence warns and leaves headings untitled; missing Redact fails closed. | Desert Ant CLI v1.0.1 (core 7.0.0). Linux x86_64 and arm64 require glibc 2.35 or newer, libcurl, and a GCC 12 or newer `libstdc++`. macOS requires Apple silicon and macOS 14 or newer. Windows requires x64 and the Microsoft Visual C++ Redistributable. Release assets exist for those four combinations only. The official Homebrew tap is `desert-ant-labs/tap/desertant`. No Scoop manifest exists in the main bucket today. Model weights download on first use; they are not in the CLI archive. |

Additional observations:

- `ai-export` bundles no `unzip` dependency because its Zig zip reader handles archives. There is no `fm respond` dependency. `KAGI_SESSION` can be supplied directly; the browser helper in `scripts/kagi-session.*` needs Python 3, `cryptography`, and browser profiles. The packages exclude that helper and document the `KAGI_SESSION` route.
- `ai-export` uses `gio trash` or `trash` on Linux, `/usr/bin/trash` or `trash` on macOS, and the Recycle Bin on Windows for cleanup. When no trash tool exists, cleanup warns and deletes permanently on Windows. This tool is optional for the main feature set and is not a package dependency.
- Harness CLIs and APIs for `noise delete` and `session delete` belong to the user's installed harnesses. A package cannot provide them.
- `agent-detect` needs only `sqlite3` as an optional dependency for the full feature set. Its `index --web` action uses the platform URL opener (`xdg-open`, `open`, or `cmd start`); desktop systems already provide those openers.
- The Linux `desertant` binary is dynamically linked to `libcurl`, `libstdc++`, `libgcc_s`, and glibc. It loads resource bundles and fonts relative to its executable. `ldd` on the local Fedora host also lists transitive libraries such as OpenSSL and nghttp2.
- Desert Ant v1.0.1 release assets are `desertant-linux-x86_64.tar.gz` (35.3 MB), `desertant-linux-arm64.tar.gz` (33.8 MB), `desertant-darwin-arm64.tar.gz` (13.7 MB), `desertant-windows-x86_64.zip` (46.6 MB), `checksums.txt`, and `desertant.rb`. Unpacked Linux content is about 85 MB.
- The `bevry-vibes` organisation has no `homebrew-tap` or `scoop-bucket` repository yet. Both packages need new repositories, or a different hosting choice.

## Evaluation

### Linux AppImage for `ai-export`

AppImage gives a single executable file that contains `ai-export` and its dependencies. The AppDir can contain:

- the existing static musl `ai-export` binary;
- the static musl `agent-detect` binary;
- a static `sqlite3` CLI compiled from the pinned SQLite amalgamation with Zig and musl;
- the static `gitleaks` binary;
- the Desert Ant CLI, its resource bundles and fonts, and its required non-glibc shared libraries.

The AppRun script prepends `$APPDIR/usr/bin` to `PATH`. That shadowing is intentional because it keeps one tested dependency set inside the AppImage. The existing environment overrides still replace bundled `agent-detect`, `gitleaks`, and `desertant`; `sqlite3` has no override today. The script must use the runtime's `APPDIR` value and handle a symlink invocation.

AppImage is a good fit for this tool. It cannot sandbox the tool because `ai-export` must read hidden harness stores and arbitrary project directories, and AppImage does not add a sandbox. It does solve the user install problem.

Important limits:

- **Desert Ant raises the Linux floor.** A full-feature AppImage needs glibc 2.35 or newer because of the bundled Desert Ant binary. Alpine and other musl distributions must keep using the raw static binaries. Document this limit and test on Ubuntu 22.04 or newer and Debian 12 or newer.
- **Shared libraries need care.** Do not bundle glibc. Bundle Desert Ant's non-glibc shared library closure in a private directory and load it from a `desertant` wrapper, or document and check the host `libcurl` and `libstdc++` requirements. Prefer the private closure so the archive works on a clean desktop. Check the licence notices for every bundled library.
- **Models are not in the image.** Desert Ant downloads model weights on first use. A first run needs network access and free cache space. Document `desertant doctor` and the cache behaviour.
- **Bundled dependency versions age.** A new `agent-detect`, `gitleaks`, or Desert Ant release does not change an existing AppImage until `ai-export` cuts a new release. Keep the dependency versions in a pinned manifest, record the versions in the release notes, and refresh the pins at release time or on a set cadence.
- **Runtime tooling changed.** Use a pinned `appimagetool` and static runtime with extraction fallback, such as the current `appimagetool` 0.7.1 with `uruntime`, or `appimagetool` 1.9.1 with `type2-runtime`. The static runtime does not require the host `libfuse2` package. It still needs kernel FUSE or its extraction fallback. Test the fallback with `--appimage-extract-and-run` and ensure the temporary directory is executable.
- **Size.** Expect roughly 50–80 MB compressed, dominated by Desert Ant. That is acceptable for a full local tool, but it is much larger than the 0.6 MB core binary.

Proposed assets: `ai-export-linux-x86_64.AppImage` and `ai-export-linux-aarch64.AppImage`. Keep the six raw binaries as the minimal and musl-compatible option. Offer AppImage update information only if the builder produces a reliable zsync file; SHA-256 checksums and release updates are enough for the first version.

### Linux AppImage for `agent-detect`

Standalone AppImage for `agent-detect` is not recommended in the first version. The released Linux binary is already a single static musl file. The only optional dependency is `sqlite3`. An AppImage adds a runtime, an extraction or FUSE requirement, and another update path for little benefit. The `ai-export` AppImage already contains `agent-detect`. Keep the raw binary as the primary standalone Linux package. Revisit a small `agent-detect` AppImage only if the project wants one uniform install form for both tools.

### macOS Homebrew tap for both tools

Use a shared tap repository, `bevry-vibes/homebrew-tap`, with `Formula/ai-export.rb` and `Formula/agent-detect.rb`. Homebrew formulae are the correct channel for CLI tools because they can declare dependencies and install a `PATH` wrapper. Casks are a poor fit because they target GUI applications.

`ai-export` formula dependencies:

- `sqlite` from `homebrew/core`. This formula is keg-only on macOS, so the formula must install a wrapper that prepends `Formula["sqlite"].opt_bin` to `PATH`.
- `gitleaks` from `homebrew/core`.
- `bevry-vibes/tap/agent-detect` from the same tap.
- `desertant` from `desert-ant-labs/tap/desertant` on Apple silicon only. The upstream formula supports macOS arm64, Linux arm64, and Linux x86_64. Intel macOS has no upstream `desertant` binary.

`agent-detect` formula dependencies:

- `sqlite` from `homebrew/core`, with the same `PATH` wrapper so live database detection finds `sqlite3` even though the formula is keg-only.

The formula downloads the prebuilt release asset for the current macOS architecture, checks its SHA-256, installs the executable from `libexec`, and writes a small wrapper in `bin`. The wrapper preserves the user's `PATH` while adding the keg-only `sqlite` directory. The formula `test` block runs `--version` and checks the binary works.

Limits:

- **Intel macOS lacks Desert Ant.** `ai-export` can install, but `companion` redaction requires Desert Ant and fails closed. The formula must set `depends_on "desert-ant-labs/tap/desertant"` only on Apple silicon and put the limitation in `caveats` and the README.
- **Homebrew 6 tap trust.** Homebrew 6 requires explicit trust for non-official taps. A fully qualified `brew install bevry-vibes/tap/ai-export` trusts that formula only. Dependencies from the same tap or from `desert-ant-labs/tap` may need `brew trust` or an explicit fully qualified install. Test the exact flow before publishing and document the shortest working command sequence. Trusting the whole `bevry-vibes/tap` is simple; trusting individual formulae is stricter.
- **macOS Gatekeeper and architecture support.** Test both arm64 and Intel download and execution from a clean Homebrew environment. Homebrew does not add the quarantine attribute, but verify the release binary runs on current macOS versions.
- **Linuxbrew** can reuse the same formula later, but the requested scope is macOS. Add Linuxbrew only after separate validation.

### Windows Scoop for both tools

Use a shared bucket repository, `bevry-vibes/scoop-bucket`, with manifests for `ai-export`, `agent-detect`, and `desertant`. The main bucket already provides `sqlite` and `gitleaks`; no copy of those manifests belongs in this bucket.

The manifests use `depends` so `scoop install ai-export` installs the complete dependency set:

- `ai-export` depends on `sqlite`, `gitleaks`, `agent-detect`, and `desertant`.
- `agent-detect` depends on `sqlite`.
- `desertant` downloads the upstream `desertant-windows-x86_64.zip`, exposes both `desertant` and `da` shims, and checks the upstream SHA-256.

Each manifest uses architecture-specific URLs and hashes. The release assets have architecture names in their file names, so the manifest uses architecture-specific `bin` aliases to expose `ai-export` and `agent-detect`. Scoop resolves a plain dependency name across the installed buckets. Either document the required bucket alias and use qualified names such as `bevry/agent-detect`, or prove unqualified names resolve reliably with the documented bucket order. Choose the approach that a clean Windows test proves.

Limits:

- **Windows ARM64 is not fully covered.** `ai-export`, `agent-detect`, `sqlite`, and `gitleaks` ship ARM64 binaries. Desert Ant ships only x86_64. On Windows 11 ARM64, Scoop falls back to the x64 architecture when a manifest has no arm64 entry, so x64 emulation may work. Windows 10 ARM64 does not have that x64 fallback. The existing Windows ARM64 support is build-only. Validate ARM64 on a real host or document reduced dependencies on ARM64.
- **Visual C++ Redistributable.** Desert Ant needs the Microsoft Visual C++ Redistributable. Scoop does not have a vcredist manifest in `main` or `extras` today. Check for the runtime in `post_install` or document it as a prerequisite and add a clear error message.
- **Scoop shims and resources.** Desert Ant loads resources beside its real executable. Scoop leaves the extracted files in the version directory and the shim launches the real executable, so verify `desertant mcp` and Title/Redact from a Scoop shim.
- **User-scope install.** Scoop installs per user and needs no administrator rights. That matches the raw binary install.

### Snap (stretch)

A strict Snap is a poor fit for both tools:

- `ai-export` reads hidden harness stores under `~/.local/share`, `~/.config`, `~/.claude`, `~/.codex`, and other paths. The `home` interface does not grant hidden-file access. `personal-files` needs per-path approval for paths that vary by harness and user.
- The tool writes to arbitrary project directories (`.plans/` companions) and export directories.
- `noise delete`, session actions, and Kagi export need host harness CLIs, APIs, browser profiles, and Python helpers.
- `agent-detect` also reads hidden harness configuration and session stores.

Classic confinement solves the file access problem, but it gives up sandboxing and needs manual Snap Store review. A classic snap also adds store signing, publishing, and update machinery for little gain over AppImage. Defer Snap as a stretch goal. Revisit only if Ubuntu Store distribution becomes a requirement and classic confinement is approved. If revisited, use a classic snap with a bundled dependency set similar to the AppImage.

### Nix (stretch)

A Nix flake is a better stretch goal than Snap. It fits the existing Zig build and can wrap runtime dependencies cleanly.

Proposed scope:

- Add a flake to each repository, starting with Linux x86_64 and aarch64. Expose `packages.<system>.ai-export` and `packages.<system>.agent-detect`, plus `nix run` commands.
- Build both binaries from source with the pinned Zig version from `build.zig.zon`. Use a fixed-output derivation for the Zig tarball if nixpkgs does not carry the exact compiler version.
- Wrap `ai-export` with a `PATH` that contains `sqlite`, `gitleaks`, `agent-detect`, and a `desertant` derivation. Wrap `agent-detect` with `sqlite`.
- Package `desertant` from the upstream Linux release archive with `autoPatchelfHook` and the required libraries. Desert Ant is not in nixpkgs today. Keep the model cache outside the Nix store because the weights download at runtime.
- Validate with `nix flake check` and `nix run .#ai-export -- --version`.
- Do not start with a nixpkgs pull request. A flake is low-cost and can be proposed upstream later if maintainers want it. macOS Nix support needs separate testing because of Desert Ant's Apple silicon requirement.

### Comparison

| Channel | Targets | Dependency method | Install command shape | Main benefit | Main cost or limit | Recommendation |
| --- | --- | --- | --- | --- | --- | --- |
| AppImage (`ai-export`) | Linux x86_64 and aarch64 | Bundled pinned binaries and libraries | Download, `chmod +x`, run | One file with the full feature set | Size, glibc 2.35 floor, dependency refresh requires a release | Implement |
| AppImage (`agent-detect`) | Linux x86_64 and aarch64 | Bundle `sqlite3` | Download, `chmod +x`, run | Uniform single-file install | Adds runtime complexity to an already static binary | Defer |
| Homebrew tap | macOS arm64 and Intel | Formula dependencies plus `PATH` wrappers | `brew tap` and `brew install` | Native dependency management and updates | Intel lacks Desert Ant; Homebrew 6 tap trust; new tap repo | Implement |
| Scoop | Windows x64, ARM64 caveat | Manifest `depends` plus `PATH` shims | `scoop bucket add` and `scoop install` | Native per-user install and dependency resolution | ARM64 lacks Desert Ant; VC++ Redistributable; new bucket repo | Implement |
| Snap | Linux | Classic concatenation or strict interfaces | `snap install` | Ubuntu Store presence | Hidden stores and harness CLIs need classic confinement | Defer |
| Nix | Linux first | Wrapped runtime inputs and source build | `nix run` or flake package | Reproducible, clean dependency wrapping | Small audience, Desert Ant needs a custom derivation | Stretch |

## Proposed implementation

### 1. Local build symlink in `XDG_BIN_HOME` (both repositories)

Apply the same behaviour to `ai-export` and `agent-detect`. The default native build (`zig build`) must create a symlink after it installs the local binary.

- Resolve the destination directory from `XDG_BIN_HOME` when set and non-empty. Otherwise use `$HOME/.local/bin` on Unix and `%USERPROFILE%\.local\bin` on Windows, matching the existing `install-harnesses.ps1` convention.
- Create the destination directory when it is missing.
- The link name is `ai-export` or `agent-detect` on Unix, and `ai-export.exe` or `agent-detect.exe` on Windows.
- The link target is the absolute path to the installed local binary, usually `<repo>/zig-out/bin/<name>`. Resolve the path to an absolute path before creating the symlink.
- If any entry already exists at the destination path, leave it unchanged. This includes a regular file, a directory, a symlink to another target, and a broken symlink. Do not overwrite an existing `curl`, Homebrew, Scoop, or `XDG_BIN_HOME` managed binary.
- Try the symlink operation and treat `PathAlreadyExists` as success with no change. This check avoids a race between testing and linking.
- On POSIX, a real symlink failure fails the build with a clear message. On Windows, an unprivileged user may lack permission to create symbolic links. If creation fails there because of privilege, print a clear warning with the path and the Developer Mode or manual `mklink` instruction, and keep the build successful.
- Apply this only to the default native install step. Do not add this link during `zig build test`, `zig build dist`, cross-compilation, or `agent-detect`'s `zig build dev` step.
- Update `README.md` and `DESIGN.md` development notes. Tell developers that an existing installed binary prevents the local symlink and how to switch to the local build intentionally.
- Add integration tests with a temporary `XDG_BIN_HOME`:
  1. A fresh build creates the symlink and the symlink target runs `--version`.
  2. A second build leaves the existing symlink unchanged.
  3. An existing regular file stays byte-for-byte unchanged.
  4. An existing broken symlink stays unchanged.
  5. An unset `XDG_BIN_HOME` falls back to a temporary `HOME/.local/bin`.

### 2. Release checksums and package metadata (both repositories)

Both release workflows generate a `checksums.txt` asset that lists SHA-256 values for every published binary and AppImage. Homebrew and Scoop updaters consume this file. Desert Ant already publishes the same style of file.

Keep package manifests out of the source repositories. Use two shared repositories under `bevry-vibes`:

- `homebrew-tap` with `Formula/ai-export.rb` and `Formula/agent-detect.rb`.
- `scoop-bucket` with `bucket/ai-export.json`, `bucket/agent-detect.json`, and `bucket/desertant.json`.

Use a scheduled and manually dispatchable update workflow in each package repository. The workflow reads the latest release tag and `checksums.txt` from the source repository, rewrites the formula or manifest, validates the result, and commits only when the version or checksum changes. This design needs no cross-repository personal access token. A release-triggered dispatch with a GitHub App or personal access token is faster, but it adds a secret and a release failure point. Start with the scheduled updater and add immediate dispatch only if release latency matters.

### 3. AppImage build for `ai-export` (Linux)

Add a reproducible packaging script, for example `scripts/package-appimage` with a pinned manifest such as `packaging/appimage-dependencies.json`. The script:

1. Takes the cross-compiled `bin/ai-export-linux-x86_64` and `bin/ai-export-linux-aarch64` binaries.
2. Downloads pinned dependency archives and checks every SHA-256: `agent-detect`, `sqlite3` amalgamation, `gitleaks`, and `desertant`, plus the pinned `appimagetool` and runtime. Build static musl `sqlite3` binaries from the amalgamation with the repository's pinned Zig.
3. Builds each AppDir with this layout:

```text
AppDir/
  AppRun
  ai-export.desktop
  ai-export.svg
  usr/
    bin/
      ai-export
      agent-detect
      sqlite3
      gitleaks
      desertant -> ../libexec/desertant/desertant
      da -> ../libexec/desertant/desertant
    libexec/
      desertant/
        desertant
        DesertAnt_Tongue.resources/
        fonts/
        third-party notices and licence files
    lib/desertant/          # non-glibc shared libraries for Desert Ant, when bundled
    share/doc/              # licence and notice files
```

4. Uses an AppRun script that sets `PATH="$APPDIR/usr/bin:$PATH"` and runs `ai-export` with the original arguments. The `desertant` wrapper sets a private `LD_LIBRARY_PATH` only for the bundled Desert Ant process. The AppRun script finds `APPDIR` from the runtime environment and falls back to the directory of the script.
5. Packs output as `bin/ai-export-linux-x86_64.AppImage` and `bin/ai-export-linux-aarch64.AppImage` with the pinned runtime for the matching architecture.
6. Runs local checks before publishing: `--version` and `--help` through AppRun, `agent-detect --version`, `sqlite3 --version`, `gitleaks version`, and `desertant --version` from the extracted AppDir. Run an AppImage smoke check with `--appimage-extract-and-run`.

Update the release workflow to build the AppImages after the existing cross-compile job, publish the two AppImage assets and `checksums.txt`, and keep the six raw binaries. Keep pull-request runs limited to smoke tests; publish only on tag pushes. Do not add generated binaries to git. Update `README.md` with the two AppImage rows, the `chmod +x` example, the glibc 2.35 and first-use model download notes, and the raw-binary fallback for musl systems.

### 4. Homebrew tap formulas (macOS)

`Formula/ai-export.rb` downloads `ai-export-macos-aarch64` or `ai-export-macos-x86_64`, verifies its SHA-256, installs the executable in `libexec`, and installs a `bin/ai-export` wrapper. The wrapper prepends `Formula["sqlite"].opt_bin` to `PATH` and preserves the user's `PATH` and environment overrides. Declare `sqlite`, `gitleaks`, and `bevry-vibes/tap/agent-detect` for all macOS builds. Add `desert-ant-labs/tap/desertant` only inside the Apple silicon block. Add `caveats` for Intel macOS and for first-use Desert Ant models.

`Formula/agent-detect.rb` downloads the matching macOS binary, verifies its SHA-256, and installs a wrapper with `sqlite` on `PATH`.

Update the tap README with the Homebrew 6 trust steps. Test the exact install path on Apple silicon and Intel macOS runners, including `brew test`, wrapper execution, and dependency presence. Test that a fresh install either installs `desertant` on Apple silicon or clearly reports the Intel limitation.

### 5. Scoop bucket manifests (Windows)

`bucket/ai-export.json` downloads `ai-export-windows-x86_64.exe` or `ai-export-windows-aarch64.exe` for the selected architecture, verifies its SHA-256, exposes the `ai-export` shim, and declares `depends` on `sqlite`, `gitleaks`, `agent-detect`, and `desertant`.

`bucket/agent-detect.json` does the same for the two `agent-detect` Windows assets and depends on `sqlite`.

`bucket/desertant.json` downloads the upstream `desertant-windows-x86_64.zip`, verifies the upstream SHA-256, exposes `desertant` and `da` shims, and documents the Visual C++ Redistributable requirement. Check whether the runtime is present in `post_install` and provide a clear message when it is missing.

Update the bucket README with the bucket add command, the required alias if qualified dependencies are used, and the ARM64 limitation. Test a clean install on Windows x64: install the manifest, confirm all shims resolve through `Get-Command`, run `--version` and `agent-detect identify --help`, and confirm `desertant` starts.

### 6. `agent-detect` scope

Implement for `agent-detect`:

- the shared local build symlink step;
- the `checksums.txt` release asset;
- the Homebrew formula;
- the Scoop manifest;
- release notes and README install sections for those channels.

Do not implement a standalone AppImage or Snap package in the first version. Include `agent-detect` in the `ai-export` AppImage and keep its raw binaries as the simple direct install path.

### 7. Stretch goals

After the main channels pass their clean-install tests:

1. Add a Nix flake for Linux first, with `ai-export` and `agent-detect` packages that wrap the full dependency set. Test source builds and `nix run`.
2. Re-evaluate Snap only if a store requirement appears and classic confinement can be approved. Document the strict-confinement blockers before any Snap work starts.

## Order of work

1. Implement and test the local build symlink in `ai-export` and `agent-detect`.
2. Add `checksums.txt` generation to both release workflows.
3. Create the Homebrew tap and Scoop bucket repositories, add the formulae and manifests, and test clean installs.
4. Add the AppImage dependency pin manifest, build script, release assets, and smoke tests.
5. Update both READMEs and `DESIGN.md` for channels, dependencies, limitations, and local development symlinks.
6. Add the Nix flake if the main channels are accepted. Revisit Snap separately.

## Verification

- On Linux x86_64 and aarch64, build both AppImages from clean checkouts. Confirm both files run `--version`, `--help`, and the extracted dependency commands. Confirm the AppImage runs with `--appimage-extract-and-run` when FUSE is absent. Confirm `ai-export companion` works with a sample input using the bundled dependencies, including first-use model handling or a documented prewarm step.
- On macOS arm64, install from the Homebrew tap with a clean Homebrew prefix. Confirm `ai-export`, `agent-detect`, `sqlite3`, `gitleaks`, and `desertant` resolve through the wrappers. On Intel macOS, confirm the formula installs, `ai-export` runs, and the `caveats` explain that redaction needs Desert Ant.
- On Windows x64, install the Scoop manifests in a clean environment. Confirm dependency shims, `--version`, `agent-detect identify --help`, and `desertant --version`. Test Windows ARM64 manually or record the reduced dependency set.
- Run the README install commands verbatim for every channel. Check that checksums match the published assets.
- Run `./scripts/zig build` in both repositories with a temporary `XDG_BIN_HOME`. Confirm the symlink is created only when the path is empty. Run the cases for an existing file, existing symlink, broken symlink, and absent directory. Confirm `zig build dist` and `zig build test` do not touch `XDG_BIN_HOME`.
- Run both repositories' test suites and the existing release smoke tests. Confirm the six raw binary assets remain available for minimal and musl installs.

## Risks and mitigations

- **Upstream coverage gaps.** Desert Ant lacks Intel macOS and Windows ARM64 builds. Keep dependencies conditional and document the gaps. Never ship a stale or wrong-architecture binary under another architecture's name.
- **Stale bundled tools in AppImage.** Pin versions and checksums, record versions in release notes, and schedule a dependency refresh check. Users can set `AGENT_DETECT`, `GITLEAKS`, and `DESERTANT` to override bundled tools.
- **Homebrew 6 trust and cross-tap dependencies.** Test the exact install flow in CI and document `brew trust` commands. Consider trusting only the project tap or distributing a copy of the Desert Ant formula only if the official tap flow is too fragile.
- **Scoop bucket resolution and architecture.** Test the documented bucket alias and dependency names in a clean Windows environment. Keep architecture-specific URLs and shims.
- **Build side effects.** The symlink step writes outside the repository. Keep it to the default native install step, never overwrite an existing entry, and keep the Windows privilege failure non-fatal with a clear message.
- **AppImage portability.** Desert Ant raises the glibc floor and needs dynamic libraries. Bundle a private non-glibc library closure, test on the oldest supported distribution, and document the musl fallback.
- **Model downloads at first use.** Do not imply that the package preloads model weights. Document network and cache requirements, and test the warning path when models are unavailable.
- **Licence and notice compliance.** Include the ai-export, agent-detect, gitleaks, Desert Ant, SQLite, and shared-library notices in the AppImage and package metadata.
- **Release automation credentials.** Use the scheduled tap and bucket updaters that read public release assets. Avoid adding a cross-repository personal access token unless immediate updates become necessary.
