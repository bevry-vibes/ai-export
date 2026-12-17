# ai-export and agent-detect: distribution packaging and local build symlinks

* Assisted-by: OpenCode · DeepSeek V4.1 Flash <opencode-opencodego-deepseekv41flash@local>
* Companion: [1797441864487-ai-export-packaging-and-local-build-symlink.companion.md](1797441864487-ai-export-packaging-and-local-build-symlink.companion.md)

Status: proposed — evaluation and implementation plan; no packaging files or build changes are implemented yet

## Context

`ai-export` and `agent-detect` publish six raw binaries in GitHub Releases for Windows, macOS, and Linux on x86_64 and ARM64. The binaries work, but a new user must find and install the runtime tools that provide the complete feature set.

The requests cover:

1. Evaluate packages for Linux (AppImage), Windows (Scoop), and macOS (Homebrew tap) that include or install the full-feature dependencies. Evaluate the same channels for `agent-detect`. Treat Snap and Nix as stretch goals.
2. Make local builds add a symlink in `XDG_BIN_HOME` to the local build when `XDG_BIN_HOME` has no entry with that name.
3. A follow-up request adds `.deb` and `.rpm` Linux packages to the comparison and consideration.
4. A second follow-up request adds `mise` and `pkgx` (`https://github.com/pkgxdev/pkgx`) to the comparison and consideration.

This plan records the dependency facts, compares the channels, recommends a scope, and defines the implementation and validation steps.

## Full-feature dependencies

`ai-export` uses external commands through `PATH` and environment overrides (`AGENT_DETECT`, `GITLEAKS`, `DESERTANT`). A complete installation must provide the following tools.

| Tool | Role in `ai-export` | Required for the full feature set | Platform and packaging facts |
| --- | --- | --- | --- |
| `agent-detect` | Resolves harness, provider, and model identities. Detects the current session. | Yes. Most commands need it unless the user passes explicit session or harness options. | Single Zig binary. No required runtime dependency. Optional `sqlite3` enables live detection for Kilo, OpenCode, Copilot, Crush, Hermes, and MiniMax Code. Linux builds are static musl. |
| `sqlite3` | Reads database-backed harness stores and supports session actions. | Yes. Missing `sqlite3` skips SQLite stores with a warning, or fails an action that needs them. | SQLite CLI 3.33 or newer is needed for `-json` output. Homebrew `sqlite` is keg-only on macOS. Scoop `main` has `sqlite` for 64bit and arm64. |
| `gitleaks` | Redacts technical secrets such as API keys, tokens, and private keys. | Yes. Missing `gitleaks` fails redaction closed. | Static Go binary from v8.30.1. Release assets exist for macOS, Linux, and Windows on x86_64 and arm64. Homebrew core and Scoop `main` have `gitleaks`. |
| `desertant` (or `da`) | Provides Desert Ant Redact and Title. Redact removes approved identity and financial categories. Title writes entry titles. | Yes for `companion` redaction and titles. Title absence warns and leaves headings untitled; missing Redact fails closed. | Desert Ant CLI v1.0.3 (core 7.0.1). Linux x86_64 and arm64 require glibc 2.35 or newer, libcurl, and a GCC 12 or newer `libstdc++`. macOS requires Apple silicon and macOS 14 or newer. Windows requires x64 and the Microsoft Visual C++ Redistributable. Release assets exist for those four combinations only. The official Homebrew tap is `desert-ant-labs/tap/desertant`. The official Scoop bucket is `Desert-Ant-Labs/scoop-bucket`. Model weights download on first use; they are not in the CLI archive. |

Additional observations:

- `ai-export` bundles no `unzip` dependency because its Zig zip reader handles archives. There is no `fm respond` dependency. `KAGI_SESSION` can be supplied directly; the browser helper in `scripts/kagi-session.*` needs Python 3, `cryptography`, and browser profiles. The packages exclude that helper and document the `KAGI_SESSION` route.
- `ai-export` uses `gio trash` or `trash` on Linux, `/usr/bin/trash` or `trash` on macOS, and the Recycle Bin on Windows for cleanup. When no trash tool exists, cleanup warns and deletes permanently on Windows. This tool is optional for the main feature set and is not a package dependency.
- Harness CLIs and APIs for `noise delete` and `session delete` belong to the user's installed harnesses. A package cannot provide them.
- `agent-detect` needs only `sqlite3` as an optional dependency for the full feature set. Its `index --web` action uses the platform URL opener (`xdg-open`, `open`, or `cmd start`); desktop systems already provide those openers.
- The Linux `desertant` binary is dynamically linked to `libcurl`, `libstdc++`, `libgcc_s`, and glibc. It loads resource bundles and fonts relative to its executable. `ldd` on the local Fedora host also lists transitive libraries such as OpenSSL and nghttp2.
- Desert Ant v1.0.3 release assets include `desertant-linux-x86_64.tar.gz`, `desertant-linux-arm64.tar.gz`, `desertant-darwin-arm64.tar.gz`, `desertant-windows-x86_64.zip`, `checksums.txt`, `desertant.rb`, and `desertant.json`. Unpacked Linux content is about 85 MB.
- The `bevry-vibes` organisation has no `homebrew-tap` or `scoop-bucket` repository yet. Both packages need new repositories, or a different hosting choice.
- Debian trixie provides `gitleaks` 8.16 and Debian sid provides 8.26. Fedora provides a `gitleaks` package. Distribution versions vary by release, and `agent-detect` and `desertant` are not distribution packages.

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

### Linux `.deb` and `.rpm` for `ai-export`

A `.deb` package serves Debian, Ubuntu, Linux Mint, and Pop!_OS on `amd64` and `arm64`. An `.rpm` package serves Fedora, RHEL, AlmaLinux, Rocky Linux, and openSUSE on `x86_64` and `aarch64`. Both formats install files under `/usr`, use the system package database, and update through `apt upgrade` or `dnf upgrade` when a signed repository is available. Both need root access at install time, although the tool runs as the normal user after installation.

These channels are a good secondary Linux option. They reuse the full-feature dependency stage from the AppImage and give users native package tracking and uninstall. They do not replace the AppImage: the AppImage works without root, is one file, and does not require a distribution-specific package repository.

Dependency strategy:

- **Bundle the complete set privately for consistent full-feature behavior.** Install `ai-export` and its pinned `agent-detect`, static `sqlite3`, `gitleaks`, and Desert Ant files under `/usr/lib/ai-export`. Install a small `/usr/bin/ai-export` wrapper that prepends `/usr/lib/ai-export/bin` to `PATH`. Keep Desert Ant's non-glibc shared libraries in a private directory and load them from the bundled `desertant` wrapper. Do not expose the bundled `agent-detect`, `gitleaks`, `sqlite3`, or `desertant` as global commands, so they do not collide with distribution packages or other install methods.
- **A hybrid dependency model is possible but weaker.** Debian and Fedora provide `sqlite3` and `gitleaks` in some releases, but versions vary and `agent-detect` and `desertant` are not distribution packages. Relying on distribution `gitleaks` needs a tested minimum version, and older releases may lack the package. Keep the complete bundled stage for the first version. Consider using distribution `sqlite3` and `gitleaks` later only where the package metadata can require a tested version and the release is in support.
- **The glibc floor remains.** The bundled Desert Ant binary needs glibc 2.35 or newer, so a full-feature package targets Debian 12, Ubuntu 22.04, Fedora 41, and newer. State this in package metadata where the format allows it (`libc6 (>= 2.35)` and `glibc >= 2.35`) and in the README. The core raw binaries remain the option for musl and older systems.
- **Models stay runtime data.** Do not download model weights in package scripts. Document the first-use download and cache behavior in the package description and README.

Package details:

- `.deb` metadata uses `Package: ai-export`, `Version: 2026.12.16-1`, `Architecture: amd64` or `arm64`, `Section: utils`, `Priority: optional`, copyright data in `/usr/share/doc/ai-export/copyright`, and no maintainer scripts unless a real need appears. The package installs the same files as the RPM.
- `.rpm` metadata uses `Name: ai-export`, `Version: 2026.12.16`, `Release: 1`, `Arch: x86_64` or `aarch64`, `License: RPL-1.5`, `%doc` and `%license` files, and no scriptlets unless a real need appears.
- Use conventional asset names such as `ai-export_2026.12.16-1_amd64.deb` and `ai-export-2026.12.16-1.x86_64.rpm`. Keep the architecture suffix in the release asset table.
- Build both formats from one staged directory with a pinned tool such as `nfpm`, or with native `dpkg-deb` and `rpmbuild` if the tool cannot meet the metadata needs. Do not duplicate the dependency download and layout logic from the AppImage build.
- Publish packages as release assets first. Add a signed apt repository and a signed dnf repository only if users need automatic upgrades; otherwise document manual download and `apt install ./...deb` or `dnf install ./...rpm`.
- Validate each package with metadata inspection and a clean container install: `dpkg-deb -I`, `apt install ./...deb`, `rpm -qip`, `dnf install ./...rpm`, `ai-export --version`, bundled dependency versions, and uninstall. Run `lintian` and `rpmlint` when available.

### Linux `.deb` and `.rpm` for `agent-detect`

Standalone `.deb` and `.rpm` packages are not recommended for the first version. The released Linux binary is a single static musl file, and its only optional dependency is `sqlite3`. A standalone package adds two more formats for very little gain. If demand appears, reuse the same package builder to create `agent-detect` packages that install `/usr/bin/agent-detect` and depend on the distribution `sqlite3` CLI package or a private static `sqlite3`. Do not build a second full dependency bundle. Keep the raw static binary as the primary standalone Linux install.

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

Use a shared bucket repository, `bevry-vibes/scoop-bucket`, with manifests for `ai-export` and `agent-detect`. The main bucket already provides `sqlite` and `gitleaks`; no copy of those manifests belongs in this bucket.

Upstream Scoop packaging landed on 2026-12-16. Desert Ant CLI issue [#19](https://github.com/Desert-Ant-Labs/desert-ant-cli/issues/19) closed with PR [#20](https://github.com/Desert-Ant-Labs/desert-ant-cli/pull/20). Release v1.0.3 attaches `desertant.json` beside `desertant.rb`, and the bucket repository [`Desert-Ant-Labs/scoop-bucket`](https://github.com/Desert-Ant-Labs/scoop-bucket) publishes the manifest:

```powershell
scoop bucket add desert-ant https://github.com/Desert-Ant-Labs/scoop-bucket
scoop install desertant
```

The upstream manifest exposes `desertant` and `da` through `bin` aliases, keeps the zip together in Scoop's app folder, uses `checkver` and `autoupdate` with `checksums.txt`, suggests `extras/vcredist2022`, and hands `da update` and `da uninstall` to Scoop. Do not duplicate a `desertant` manifest in our bucket. Document the upstream bucket command as a prerequisite in our README and test dependency resolution against the upstream bucket.

Our manifests use `depends` so `scoop install ai-export` installs the complete dependency set:

- `ai-export` depends on `sqlite`, `gitleaks`, `agent-detect`, and `desertant` from the upstream bucket.
- `agent-detect` depends on `sqlite`.

Each manifest uses architecture-specific URLs and hashes. The release assets have architecture names in their file names, so the manifests use architecture-specific `bin` aliases to expose `ai-export` and `agent-detect`. Scoop resolves plain dependency names across installed buckets. Test the documented bucket setup and prefer qualified names such as `bevry/agent-detect` or `desert-ant/desertant` if they prove more reliable on a clean Windows machine.

Limits:

- **Windows ARM64 is not fully covered.** `ai-export`, `agent-detect`, `sqlite`, and `gitleaks` ship ARM64 binaries. The upstream Desert Ant manifest has only a `64bit` entry. On Windows 11 ARM64, Scoop falls back to the x64 architecture when a manifest has no arm64 entry, so x64 emulation may work. Windows 10 ARM64 does not have that x64 fallback. The existing Windows ARM64 support is build-only. Validate ARM64 on a real host or document reduced dependencies on ARM64.
- **Visual C++ Redistributable.** The upstream `desertant` manifest already includes a note and a `suggest` for `extras/vcredist2022`. Our README must repeat the `scoop bucket add extras` and `scoop install extras/vcredist2022` command, or the `winget` command, if the runtime is missing. Do not duplicate the check in our manifests.
- **Scoop shims and resources.** The upstream release verify job tests the Scoop install, the `da` alias, and the ffmpeg smoke through the shim. Our clean install must still confirm `desertant --version` and `desertant mcp` from a Scoop shim on Windows x64.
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

### mise (supplemental)

`mise` is a per-user tool version manager. It can install tools from GitHub Releases through its `github:` backend and exposes them on `PATH` through shims. The `ubi:` backend was deprecated in mise 2026.4.0 and removed after 2026.11.14. Use `github:owner/repo`, not `ubi:owner/repo`.

Current facts and fit:

- `mise` 2026.12.0 has the `github:` backend. It selects a release asset by OS, architecture, and libc score, extracts archives as a whole, and verifies the release digest or checksum file. Single-file downloads can use the `bin` option. Our release assets have OS and architecture in their names, so the default may work, but the exact options need a real test.
- The mise registry already includes `gitleaks` (`aqua:gitleaks/gitleaks`) and `sqlite` (`conda:sqlite` and `asdf:mise-plugins/mise-sqlite`). `ai-export`, `agent-detect`, and `desertant` are not in the registry. Users can install them with backend identifiers without a registry entry, such as `github:bevry-vibes/ai-export` and `github:Desert-Ant-Labs/desert-ant-cli`.
- mise does not bundle a fixed dependency set and does not make runtime dependencies of one tool depend on another. A full-feature install is a `mise.toml` or set of `mise use` commands that install `ai-export`, `agent-detect`, `gitleaks`, `sqlite`, and `desertant` together. Verify which `sqlite` backend provides the `sqlite3` CLI on each OS, including Windows. Fall back to a system package where a backend is unavailable.
- Desert Ant needs its extracted archive resources beside the executable. The `github:` backend extracts whole archives, so this should work, but test `desertant --version` and `desertant mcp` from the mise shim. The Desert Ant README still shows `ubi:` syntax that current mise rejects; our documentation must use `github:` or the upstream installer.
- The Linux glibc 2.35 floor for Desert Ant, the model weight download at first use, and the Intel macOS and Windows ARM64 Desert Ant gaps remain the same as in the other channels.
- Adding shorthands to the curated mise registry is optional and may not fit a young project. Backend identifiers work without a shorthand. Ship documentation and tested options first, then consider registry entries if the tools gain adoption.

Recommendation: document and test `mise` as a low-cost supplemental install path for both tools. It needs no new package artifacts beyond the planned `checksums.txt` release asset. Do not claim that mise installs the full-feature dependency set automatically.

### pkgx (defer pending adoption)

`pkgx` is a standalone package runner. It runs packages from the `pkgxdev/pantry` definitions in temporary environments and can provide shell scripts and `dev` environments with dependencies. Packages are built from source recipes with `brewkit` into bottles. The pantry contains `sqlite.org` and `gitleaks.io` packages. It does not contain `ai-export`, `agent-detect`, or `desertant`.

Fit and limits:

- A `pkgx` package for `ai-export` needs a pantry recipe that builds the Zig binary with the pinned Zig toolchain, declares dependencies on `sqlite.org`, `gitleaks.io`, `agent-detect`, and `desertant`, and exposes `ai-export` through `provides`.
- `agent-detect` needs its own recipe. `desertant` needs a separate Swift build recipe or a bottle recipe that preserves its resource bundles and platform limits. The Desert Ant package is the largest gap.
- The pantry contribution guide says it is cautious about brand-new, single-maintainer projects with little adoption. It recommends a `mash` script as an interim distribution path. Both projects are young, so a pantry pull request may wait for broader adoption.
- pkgx supports macOS 11 or newer on Intel and Apple silicon, and Linux x86_64 and arm64 with glibc 2.28 or newer. Desert Ant still needs glibc 2.35 or newer. Native Windows support is experimental with limited packages; WSL is the reliable Windows path. This does not cover the Windows channel that Scoop provides.
- A pkgx package gives isolated, on-demand execution through `pkgx ai-export`, but it does not provide a persistent system command or a desktop package. Users who need a stable install still need the raw binary, AppImage, Homebrew, Scoop, or a distribution package.

Recommendation: defer pkgx in the first version. Revisit after the main channels ship, the project has broader adoption, and a `desertant` pantry recipe is feasible. Use a `pkgxdev/mash` script only if a user explicitly asks for a temporary pkgx path.

### Comparison

| Channel | Targets | Dependency method | Install command shape | Main benefit | Main cost or limit | Recommendation |
| --- | --- | --- | --- | --- | --- | --- |
| AppImage (`ai-export`) | Linux x86_64 and aarch64 | Bundled pinned binaries and libraries | Download, `chmod +x`, run | One file with the full feature set | Size, glibc 2.35 floor, dependency refresh requires a release | Implement |
| AppImage (`agent-detect`) | Linux x86_64 and aarch64 | Bundle `sqlite3` | Download, `chmod +x`, run | Uniform single-file install | Adds runtime complexity to an already static binary | Defer |
| `.deb` (`ai-export`) | Debian/Ubuntu amd64 and arm64 | Private bundled full set plus package metadata | `sudo apt install ./ai-export_<version>_amd64.deb` | Native apt package tracking and system install | Root install, glibc 2.35 floor, automatic upgrades need a signed apt repository | Implement after AppImage |
| `.rpm` (`ai-export`) | Fedora/RHEL family x86_64 and aarch64 | Private bundled full set plus package metadata | `sudo dnf install ./ai-export-<version>-1.x86_64.rpm` | Native dnf package tracking and system install | Root install, glibc 2.35 floor, automatic upgrades need a signed dnf repository | Implement after AppImage |
| `.deb` and `.rpm` (`agent-detect`) | Debian/Ubuntu and Fedora/RHEL families | Distribution `sqlite3` or private static `sqlite3` if requested | Package install later | Native package tracking | Extra formats for an already static binary | Defer; include in `ai-export` packages |
| Homebrew tap | macOS arm64 and Intel | Formula dependencies plus `PATH` wrappers | `brew tap` and `brew install` | Native dependency management and updates | Intel lacks Desert Ant; Homebrew 6 tap trust; new tap repo | Implement |
| Scoop | Windows x64, ARM64 caveat | Manifest `depends` plus `PATH` shims | `scoop bucket add` and `scoop install` | Native per-user install and dependency resolution | ARM64 lacks Desert Ant; VC++ Redistributable; new bucket repo | Implement |
| `mise` (supplemental) | macOS, Linux, Windows where backends work | User-declared tool entries; `github:` backend plus registry backends | `mise use -g github:bevry-vibes/ai-export` with the other tools listed | Per-user version-managed tool install across platforms | No automatic dependency bundle; `ubi:` is removed; verify asset options and `sqlite3` backend per OS | Document and test; optional registry entries |
| `pkgx` | macOS and Linux; Windows experimental or WSL | Pantry source recipes and declared dependencies | `pkgx ai-export` after a pantry package exists | Isolated on-demand execution with dependency resolution | No packages yet; Desert Ant and Zig recipes; pantry caution for young projects; limited Windows | Defer; revisit after adoption |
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

Both release workflows generate a `checksums.txt` asset that lists SHA-256 values for every published binary and package asset (AppImage, `.deb`, and `.rpm` when present). Homebrew, Scoop, and package repository updaters consume this file. Desert Ant already publishes the same style of file.

Keep package manifests out of the source repositories. Use two shared repositories under `bevry-vibes`:

- `homebrew-tap` with `Formula/ai-export.rb` and `Formula/agent-detect.rb`.
- `scoop-bucket` with `bucket/ai-export.json` and `bucket/agent-detect.json`. The `desertant` manifest lives in the upstream `Desert-Ant-Labs/scoop-bucket` repository and is documented as a prerequisite.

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

### 4. `.deb` and `.rpm` builds for `ai-export` (Linux, after AppImage)

Reuse the staged full-feature Linux directory from the AppImage build. Move the staging step into a shared Linux packaging script or library so the AppImage, `.deb`, and `.rpm` outputs use the same pinned dependency versions, library closure, licence files, and `PATH` wrapper logic.

Add a pinned package tool such as `nfpm` to the packaging dependencies. Generate both formats from the shared stage:

- `/usr/bin/ai-export` wrapper that prepends `/usr/lib/ai-export/bin` to `PATH`.
- `/usr/lib/ai-export/bin` with `agent-detect`, `sqlite3`, `gitleaks`, `desertant`, and `da`.
- `/usr/lib/ai-export/libexec/desertant` with the Desert Ant resources and fonts.
- `/usr/lib/ai-export/lib/desertant` with the private non-glibc shared libraries and wrapper.
- `/usr/share/doc/ai-export` with the copyright, licence, and third-party notice files. Ensure RPM packaging marks the licence files with `%license` and the docs with `%doc`.

Set package metadata for each format:

- `.deb` uses `Package: ai-export`, `Version: 2026.12.16-1`, `Architecture: amd64` or `arm64`, `Section: utils`, `Priority: optional`, and `Depends: libc6 (>= 2.35)` for the private full bundle. Keep `Depends` minimal because bundled libraries are private.
- `.rpm` uses `Name: ai-export`, `Version: 2026.12.16`, `Release: 1`, `Arch: x86_64` or `aarch64`, `License: RPL-1.5`, and `Requires: glibc >= 2.35` for the private full bundle.
- Add description text that names the included tools, the Linux glibc floor, and the first-use Desert Ant model download. Keep configuration and user data out of the package.

Add both package outputs to the release build after the AppImage step, include them in `checksums.txt`, and keep pull-request runs smoke-only. Publish the `.deb` and `.rpm` files as release assets without a hosted apt or dnf repository in the first version. Add a hosted repository with signed metadata only if automatic package updates are requested later.

Update `README.md` with a short installation table for Debian/Ubuntu and Fedora/RHEL-family systems. Use `sudo apt install ./ai-export_<version>_amd64.deb` and `sudo dnf install ./ai-export-<version>-1.x86_64.rpm` examples, note that the bundled tool set remains private to `/usr/lib/ai-export`, and state that users run `ai-export` without root.

Test package construction and installation in clean containers:

- On Debian 12 and Ubuntu 22.04 or newer `amd64` and `arm64`, inspect the control file, install the `.deb`, run `ai-export --version`, check every bundled tool version, and remove the package.
- On Fedora 41 or newer `x86_64` and `aarch64`, inspect the RPM metadata, install the `.rpm`, run the same checks, and remove the package.
- Run `lintian` and `rpmlint` where they are available. Confirm that no package script downloads models or writes to the user's home directory.

### 5. Homebrew tap formulas (macOS)

`Formula/ai-export.rb` downloads `ai-export-macos-aarch64` or `ai-export-macos-x86_64`, verifies its SHA-256, installs the executable in `libexec`, and installs a `bin/ai-export` wrapper. The wrapper prepends `Formula["sqlite"].opt_bin` to `PATH` and preserves the user's `PATH` and environment overrides. Declare `sqlite`, `gitleaks`, and `bevry-vibes/tap/agent-detect` for all macOS builds. Add `desert-ant-labs/tap/desertant` only inside the Apple silicon block. Add `caveats` for Intel macOS and for first-use Desert Ant models.

`Formula/agent-detect.rb` downloads the matching macOS binary, verifies its SHA-256, and installs a wrapper with `sqlite` on `PATH`.

Update the tap README with the Homebrew 6 trust steps. Test the exact install path on Apple silicon and Intel macOS runners, including `brew test`, wrapper execution, and dependency presence. Test that a fresh install either installs `desertant` on Apple silicon or clearly reports the Intel limitation.

### 6. Scoop bucket manifests (Windows)

`bucket/ai-export.json` downloads `ai-export-windows-x86_64.exe` or `ai-export-windows-aarch64.exe` for the selected architecture, verifies its SHA-256, exposes the `ai-export` shim, and declares `depends` on `sqlite`, `gitleaks`, `agent-detect`, and `desertant`.

`bucket/agent-detect.json` does the same for the two `agent-detect` Windows assets and depends on `sqlite`.

Do not add `bucket/desertant.json` to our bucket. The upstream `Desert-Ant-Labs/scoop-bucket` manifest ships with Desert Ant v1.0.3 and already handles the zip layout, `desertant` and `da` shims, `extras/vcredist2022` suggestion, checksums, and `da update` and `da uninstall` handoff. Verify the upstream manifest version before release tests and keep our README command in sync with upstream's README.

Update our bucket README with the upstream bucket command (`scoop bucket add desert-ant https://github.com/Desert-Ant-Labs/scoop-bucket`), the extras bucket command for the Visual C++ Redistributable when needed, the required alias if qualified dependencies are used, and the ARM64 limitation. Test a clean install on Windows x64 with both our bucket and the upstream `desert-ant` bucket: install the manifest, confirm all shims resolve through `Get-Command`, run `--version` and `agent-detect identify --help`, and confirm `desertant` starts and `da --version` works. Confirm that `scoop uninstall desertant` leaves our `ai-export` install intact, or record the dependency limit if Scoop blocks it.

### 7. `agent-detect` scope

Implement for `agent-detect`:

- the shared local build symlink step;
- the `checksums.txt` release asset;
- the Homebrew formula;
- the Scoop manifest;
- the tested `mise` install instructions for `agent-detect`;
- release notes and README install sections for those channels.

Do not implement a standalone AppImage, `.deb`, `.rpm`, or Snap package in the first version. Include `agent-detect` in the `ai-export` AppImage and `ai-export` `.deb`/`.rpm` packages, and keep its raw binaries as the simple direct install path.

### 8. mise documentation and pkgx decision

For `mise`:

- Test `github:bevry-vibes/ai-export` and `github:bevry-vibes/agent-detect` on Linux and macOS, and on Windows where the backend works. Check that asset autodetection picks the right architecture and that checksum verification uses the release `checksums.txt`.
- Record the exact backend options needed for the raw single-file assets (`bin` or platform options) in the README examples. Do not use `ubi:` in new documentation.
- Test a full-feature `mise.toml` example with entries for `ai-export`, `agent-detect`, `gitleaks`, `sqlite`, and `desertant`. Verify `sqlite3` is on the path from the selected sqlite backend, and document a system package fallback where a backend is unavailable or incomplete. Verify `desertant --version` and `desertant mcp` from the mise install.
- Add a short `mise` section to each README with the tested `mise use` commands and the dependency caveat. Do not claim that mise bundles the dependency set.
- Consider mise registry shorthand pull requests for `ai-export` and `agent-detect` only after the backend-change guidance is tested and adoption justifies a curated entry.

For `pkgx`, make no first-version implementation change. Keep the defer decision and the adoption and `desertant` recipe prerequisites in the plan and README follow-ups.

### 9. Stretch goals

After the main channels pass their clean-install tests:

1. Add a Nix flake for Linux first, with `ai-export` and `agent-detect` packages that wrap the full dependency set. Test source builds and `nix run`.
2. Re-evaluate Snap only if a store requirement appears and classic confinement can be approved. Document the strict-confinement blockers before any Snap work starts.
3. Re-evaluate `pkgx` after project adoption and only if a `desertant` pantry recipe is practical.

## Order of work

1. Implement and test the local build symlink in `ai-export` and `agent-detect`.
2. Add `checksums.txt` generation to both release workflows.
3. Create the Homebrew tap and our Scoop bucket repository, add the formulae and manifests, and test clean installs with the upstream `desert-ant` Scoop bucket.
4. Add the AppImage dependency pin manifest, build script, release assets, and smoke tests.
5. Reuse the Linux dependency stage to build `.deb` and `.rpm` release assets, add metadata checks, and test clean container installs.
6. Test and document the `mise` backend identifiers and full-feature `mise.toml` examples for both tools. Record the `pkgx` defer decision.
7. Update both READMEs and `DESIGN.md` for channels, dependencies, limitations, and local development symlinks.
8. Add the Nix flake if the main channels are accepted. Revisit Snap and `pkgx` separately.

## Verification

- On Linux x86_64 and aarch64, build both AppImages from clean checkouts. Confirm both files run `--version`, `--help`, and the extracted dependency commands. Confirm the AppImage runs with `--appimage-extract-and-run` when FUSE is absent. Confirm `ai-export companion` works with a sample input using the bundled dependencies, including first-use model handling or a documented prewarm step.
- Build `ai-export` `.deb` and `.rpm` packages from the same Linux stage. Install them in clean Debian 12 or newer, Ubuntu 22.04 or newer, and Fedora 41 or newer containers for both supported architectures. Confirm `apt install ./...deb` and `dnf install ./...rpm` work, every bundled tool reports its pinned version, `ai-export` runs as a normal user, and uninstall removes the package files.
- On macOS arm64, install from the Homebrew tap with a clean Homebrew prefix. Confirm `ai-export`, `agent-detect`, `sqlite3`, `gitleaks`, and `desertant` resolve through the wrappers. On Intel macOS, confirm the formula installs, `ai-export` runs, and the `caveats` explain that redaction needs Desert Ant.
- On Windows x64, install the Scoop manifests in a clean environment with the upstream `desert-ant` bucket and, when needed, the `extras` bucket. Confirm dependency shims, `--version`, `agent-detect identify --help`, `desertant --version`, and `da --version`. Confirm the README matches the current upstream bucket install commands. Test Windows ARM64 manually or record the reduced dependency set.
- In clean shells on Linux, macOS, and supported Windows environments, run the README `mise` commands for both tools and the full-feature `mise.toml` example. Confirm asset selection, checksum verification, `ai-export --version`, `agent-detect --version`, and that every required runtime tool resolves on `PATH`. Confirm the documented system package fallback where a `mise` backend is unavailable.
- `pkgx` has no verification step in this scope because no package is produced. Revisit the checks when a pantry recipe is proposed.
- Run the README install commands verbatim for every channel. Check that checksums match the published assets.
- Run `./scripts/zig build` in both repositories with a temporary `XDG_BIN_HOME`. Confirm the symlink is created only when the path is empty. Run the cases for an existing file, existing symlink, broken symlink, and absent directory. Confirm `zig build dist` and `zig build test` do not touch `XDG_BIN_HOME`.
- Run both repositories' test suites and the existing release smoke tests. Confirm the six raw binary assets remain available for minimal and musl installs.

## Risks and mitigations

- **Upstream coverage gaps.** Desert Ant lacks Intel macOS and Windows ARM64 builds. Keep dependencies conditional and document the gaps. Never ship a stale or wrong-architecture binary under another architecture's name.
- **Stale bundled tools in AppImage, `.deb`, and `.rpm`.** Pin versions and checksums, record versions in release notes, and schedule a dependency refresh check. Users can set `AGENT_DETECT`, `GITLEAKS`, and `DESERTANT` to override bundled tools.
- **Linux package distribution and updates.** `.deb` and `.rpm` need per-format metadata, container install tests, and possibly signed apt and dnf repositories before they can provide automatic upgrades. Start with release assets and manual install commands. Do not rely on distribution `gitleaks` versions without a tested minimum. Keep the AppImage and raw binaries as the portable Linux options.
- **Supplemental channel churn.** mise changed backends from `ubi:` to `github:` and the registry is curated. Test the documented commands against a recent mise release and avoid depending on a shorthand the registry does not carry. pkgx pantry acceptance and build recipes depend on project adoption and Desert Ant packaging feasibility. Keep both channels outside the full-feature guarantees until they are tested and packaged.
- **Homebrew 6 trust and cross-tap dependencies.** Test the exact install flow in CI and document `brew trust` commands. Consider trusting only the project tap or distributing a copy of the Desert Ant formula only if the official tap flow is too fragile.
- **Scoop bucket resolution and architecture.** Our dependencies span `main`, the upstream `desert-ant` bucket, and our bucket. Test the documented bucket alias and dependency names in a clean Windows environment. Keep architecture-specific URLs and shims, and do not fork or duplicate the upstream `desertant` manifest.
- **Build side effects.** The symlink step writes outside the repository. Keep it to the default native install step, never overwrite an existing entry, and keep the Windows privilege failure non-fatal with a clear message.
- **AppImage portability.** Desert Ant raises the glibc floor and needs dynamic libraries. Bundle a private non-glibc library closure, test on the oldest supported distribution, and document the musl fallback.
- **Model downloads at first use.** Do not imply that the package preloads model weights. Document network and cache requirements, and test the warning path when models are unavailable.
- **Licence and notice compliance.** Include the ai-export, agent-detect, gitleaks, Desert Ant, SQLite, and shared-library notices in the AppImage and package metadata.
- **Release automation credentials.** Use the scheduled tap and bucket updaters that read public release assets. Avoid adding a cross-repository personal access token unless immediate updates become necessary.
