# ai-export and agent-detect: Scoop packages

* Assisted-by: OpenCode · DeepSeek V4.1 Flash <opencode-deepseek-deepseekv41flash@local>
* Assisted-by: OpenCode · DeepSeek V4.1 Flash <opencode-opencodego-deepseekv41flash@local>
* Companion: [1797927115517-ai-export-agent-detect-scoop-packages.companion.md](1797927115517-ai-export-agent-detect-scoop-packages.companion.md)

Status: implemented - approved and completed 2026-12-22. The checksums, bucket, manifests, workflows, and README updates are in place; see [Implementation results](#implementation-results) for the verification record.

## Context

The packaging plan recommends Scoop as the Windows channel for both tools and keeps package manifests out of the source repositories. This plan turns the Scoop slice into concrete changes for:

- `ai-export` — checksum release asset and Scoop install documentation.
- `agent-detect` — checksum release asset and Scoop install documentation.
- a new shared bucket repository, `bevry-vibes/scoop-bucket`, with `bucket/ai-export.json` and `bucket/agent-detect.json`.

The other channels and the local build symlink remain in the umbrella packaging plan. No Zig code, CLI behavior, or standalone `desertant` manifest is changed here.

## Verified current state (2026-12-22)

- `bevry-vibes/ai-export` latest release is `2026.12.21-3`; its six assets are the raw platform binaries (`ai-export-windows-x86_64.exe`, `ai-export-windows-aarch64.exe`, macOS, and Linux variants). There is no `checksums.txt` asset yet.
- `bevry-vibes/agent-detect` latest release is `2026.12.22-1`; it has the matching six raw binaries and no `checksums.txt` asset yet.
- `bevry-vibes/scoop-bucket` does not exist yet. The current GitHub account has org-admin access to `bevry-vibes`, and neither `homebrew-tap` nor `scoop-bucket` exists.
- Upstream [`Desert-Ant-Labs/scoop-bucket`](https://github.com/Desert-Ant-Labs/scoop-bucket) exists and is added in docs as bucket `desert-ant`. Its `bucket/desertant.json` was at Desert Ant CLI `1.0.7` at plan time and had advanced to `1.1.7` by the clean-install test; it has only a `64bit` architecture entry, exposes `desertant` and `da`, includes `notes` and a `suggest` for `extras/vcredist2022`, and uses `checkver`/`autoupdate` with `checksums.txt`.
- Scoop `main` currently has `sqlite` `3.55.0` (64bit and arm64) and `gitleaks` `8.30.1` (32bit, 64bit, and arm64). `main` is the default bucket.
- Both source repositories are licensed `RPL-1.5`.
- Local Scoop `0.5.3` behavior confirmed from its implementation:
  - `depends` accepts `bucket/app` names and warns when a qualified bucket is not added; unqualified names resolve across installed buckets.
  - `Get-SupportedArchitecture` falls back from `arm64` to `64bit` on Windows 11 (build 22000 or newer) when a manifest has no `arm64` entry, and to `32bit` on Windows 10.
  - `Compare-Version` handles the CalVer `<year>.<month>.<day>-<revision>` hyphen format.
  - A `#/name.exe` URL fragment renames a downloaded single-file asset; checking hashes still uses the original asset basename.
  - `hash.url` pointing at a `checksums.txt` with `<sha256>  <filename>` lines extracts the matching hash by basename.
- GitHub's release-asset API currently exposes a `digest` (`sha256:...`) for every asset, so bootstrap hashes can be obtained for the current releases even though they lack `checksums.txt`.

## Decisions for review

| # | Decision | Proposed choice | Why |
| --- | --- | --- | --- |
| 1 | Bucket location and alias | New public repository `bevry-vibes/scoop-bucket`; document `scoop bucket add bevry https://github.com/bevry-vibes/scoop-bucket` | Matches the umbrella plan, keeps package metadata out of source repos, and gives a short alias for qualified install commands such as `scoop install bevry/ai-export`. |
| 2 | Dependency declarations | `agent-detect`: `depends: "main/sqlite"`. `ai-export`: `depends: ["main/sqlite", "main/gitleaks", "agent-detect", "desert-ant/desertant"]` | `scoop install bevry/ai-export` installs the full feature set. `main` and `desert-ant` aliases are canonical/documented; `agent-detect` stays unqualified so it resolves regardless of the user's alias for our bucket. If a clean-host test shows ambiguity, switch to `bevry/agent-detect` and require the documented alias. |
| 3 | Desert Ant handling | Depend on upstream `desert-ant/desertant`; do not add a `desertant.json` to our bucket; README documents adding the upstream bucket and the optional `extras/vcredist2022` runtime | Avoids forking upstream packaging and keeps its `desertant`/`da` aliases, notes, suggestion, update, and uninstall handoff intact. |
| 4 | Single-file asset naming | Use URL fragments `#/ai-export.exe` and `#/agent-detect.exe` with a top-level `bin` entry for both architectures | Mirrors existing `main` bucket manifests such as `jq` and avoids architecture-specific `bin` aliases; this refines the umbrella plan's earlier alias wording. |
| 5 | Bootstrapping current releases | Seed manifests for the latest existing tags using SHA-256 values obtained from the GitHub release asset digests; future updates read `checksums.txt` once the next tags publish it | Makes Scoop installation work immediately without mutating or re-tagging existing releases. |
| 6 | Update automation | Native `checkver`/`autoupdate` in both manifests; bucket workflow uses the standard pinned `ScoopInstaller/GithubActions` Excavator action on a schedule and `workflow_dispatch` | It reads the latest GitHub release tag and checksums, rewrites only changed manifests, and pushes within the bucket repo. No cross-repository token or custom updater is needed. |
| 7 | Scope boundary | No standalone Scoop package for `desertant`; no changes to AppImage, `.deb`/`.rpm`, Homebrew, mise, pkgx, Snap, or Nix in this plan | The request is specifically the Scoop channel for `ai-export` and `agent-detect`; remaining channels stay in the umbrella plan. |

## Implementation

### 1. Release `checksums.txt` assets in both source repositories

Modify `.github/workflows/build.yml` in `ai-export` and `agent-detect`:

- In the release job, after the build and smoke tests and before `gh release create`, generate `bin/checksums.txt`.
- Format each line as `<lowercase-sha256>  <basename>` in sorted filename order with LF endings, matching GNU `sha256sum` output and the upstream Desert Ant format.
- Include every release file in `bin/` except `checksums.txt` itself. This includes all six raw binaries now and any future package assets automatically.
- Keep `gh release create "$GITHUB_REF_NAME" bin/*` so `checksums.txt` is uploaded with the binaries.
- Add the same checksum generation/verification to the pull-request `dist` job (or smoke job) so the logic is exercised before a tag; verify with `sha256sum -c` on Linux and do not publish from pull-request runs.
- Note: the workflow change takes effect on the next tagged release; current releases keep their existing asset lists.

### 2. Create `bevry-vibes/scoop-bucket`

Create the new public repository with default branch `main`, description, and the GitHub topic `scoop-bucket`. Proposed file tree:

```text
scoop-bucket/
  README.md
  bucket/
    agent-detect.json
    ai-export.json
  .github/
    workflows/
      excavator.yml
      pull_request.yml
```

The `README.md` documents:

```powershell
scoop bucket add bevry https://github.com/bevry-vibes/scoop-bucket
scoop bucket add desert-ant https://github.com/Desert-Ant-Labs/scoop-bucket
scoop install bevry/agent-detect
scoop install bevry/ai-export
```

It also names the full-feature dependencies (`sqlite`, `gitleaks`, `agent-detect`, `desertant`), repeats the upstream Microsoft Visual C++ Redistributable command (`scoop bucket add extras`, `scoop install extras/vcredist2022`, or the `winget` command), explains first-use Desert Ant model downloads (`desertant doctor`/`da init`), links both source repositories, and states the Windows ARM64 limitation. It does not add a `desertant` manifest.

### 3. Bucket manifests

Create `bucket/agent-detect.json` and `bucket/ai-export.json` with the following shape (actual SHA-256 values filled from the current release assets; placeholders below show the fields to set):

`bucket/agent-detect.json`:

```json
{
  "version": "2026.12.22-1",
  "description": "Infer the current agent's harness, provider, and model",
  "homepage": "https://github.com/bevry-vibes/agent-detect",
  "license": "RPL-1.5",
  "depends": "main/sqlite",
  "architecture": {
    "64bit": {
      "url": "https://github.com/bevry-vibes/agent-detect/releases/download/2026.12.22-1/agent-detect-windows-x86_64.exe#/agent-detect.exe",
      "hash": "<sha256>"
    },
    "arm64": {
      "url": "https://github.com/bevry-vibes/agent-detect/releases/download/2026.12.22-1/agent-detect-windows-aarch64.exe#/agent-detect.exe",
      "hash": "<sha256>"
    }
  },
  "bin": "agent-detect.exe",
  "checkver": {
    "github": "https://github.com/bevry-vibes/agent-detect"
  },
  "autoupdate": {
    "architecture": {
      "64bit": {
        "url": "https://github.com/bevry-vibes/agent-detect/releases/download/$version/agent-detect-windows-x86_64.exe#/agent-detect.exe"
      },
      "arm64": {
        "url": "https://github.com/bevry-vibes/agent-detect/releases/download/$version/agent-detect-windows-aarch64.exe#/agent-detect.exe"
      }
    },
    "hash": {
      "url": "$baseurl/checksums.txt"
    }
  }
}
```

`bucket/ai-export.json` uses the same shape with:

- `version`: current latest `ai-export` tag; bootstrap at `2026.12.21-3` unless a newer checksum-bearing release exists by implementation time.
- `homepage`: `https://github.com/bevry-vibes/ai-export`.
- `license`: `RPL-1.5`.
- `depends`: `["main/sqlite", "main/gitleaks", "agent-detect", "desert-ant/desertant"]`.
- `architecture.64bit.url` / `architecture.arm64.url`: the two `ai-export-windows-*.exe` release assets with `#/ai-export.exe`.
- `bin`: `"ai-export.exe"`.
- `checkver.github`: `https://github.com/bevry-vibes/ai-export`.
- `autoupdate`: per-architecture URLs using `$version/...exe#/ai-export.exe`, and `hash.url` of `$baseurl/checksums.txt`.

Do not add architecture-specific `bin` arrays, vcredist checks, or a `desertant` manifest. The `autoupdate.hash.url` relies on the `checksums.txt` asset added in step 1; while bootstrapping against current tags, the per-architecture `hash` fields are pinned directly from GitHub asset digests.

### 4. Bucket update and validation workflows

Add `.github/workflows/excavator.yml` modeled on the Scoop bucket template and pinned to a reviewed `ScoopInstaller/GithubActions` commit:

- Triggers: `workflow_dispatch` and a scheduled run (every 4 hours, matching the upstream template).
- `permissions: contents: write`.
- Runs on `windows-latest`, checks out the bucket, and runs the pinned `ScoopInstaller/GithubActions` Excavator action with `SKIP_UPDATED: 1`.
- Native `checkver`/`autoupdate` in each manifest handles the release tag and `checksums.txt` lookup; the action commits only when version or hash changes. No secret or personal access token is required beyond the repository `GITHUB_TOKEN`.
- Add a pull-request validation workflow (the template's `pull_request.yml` / pinned `ScoopInstaller/GithubActions` PR handler, or equivalent schema/URL checks) so manifest changes are verified before merge.
- After repository creation, verify the org/repository Actions setting allows workflows to write with `contents: write`; otherwise adjust repository permissions or fall back to opening a PR instead of pushing.

### 5. Source repository README updates

`ai-export/README.md`:

- Add a Scoop installation snippet under installation:
  - add `bevry` and `desert-ant` buckets, then `scoop install bevry/ai-export`;
  - state that Scoop installs `sqlite`, `gitleaks`, `agent-detect`, and `desertant` as dependencies;
  - note the `desert-ant` bucket prerequisite and the upstream Visual C++ Redistributable command;
  - note that Desert Ant model weights download on first use (`desertant doctor` / `da init`);
  - document that the `desertant` manifest has only a `64bit` entry: Windows 11 ARM64 uses x64 emulation, Windows 10 ARM64 is not covered, and the raw binary remains available for supported architectures.
- Update the existing Windows Desert Ant dependency sentence to mention `scoop install desertant` as the Scoop alternative to the `irm` installer.

`agent-detect/README.md`:

- Add the Scoop installation snippet (`scoop bucket add bevry ...`, `scoop install bevry/agent-detect`) and note that `main/sqlite` is installed as a dependency for live detection.
- Document that both Windows x86_64 and ARM64 assets are covered by the manifest.

No source-code changes are needed in either repository.

## Order of work

1. Add `checksums.txt` generation/validation to both release workflows and test the build/checksum steps locally or in pull-request CI.
2. Create `bevry-vibes/scoop-bucket`, add both manifests seeded with hashes from the current release assets, add README and Excavator/PR workflows, and push the initial commit.
3. Run clean Scoop installation tests on Windows x64, plus `--arch arm64` download/hash validation and a missing-bucket error-path test.
4. Update both source READMEs with the Scoop instructions and prerequisites.
5. On the first new release that publishes `checksums.txt`, verify the Excavator workflow updates the manifests and commits only on change; record the ARM64 test result.

## Verification

- In both source repositories: run the normal test suites and `zig build dist --prefix .`; generate `checksums.txt` and verify every published asset is listed, hashes match `sha256sum -c`/GitHub asset digests, the file has LF endings, and it does not list itself.
- Validate both bucket manifests as JSON against Scoop's schema; check `checkver` resolves each project's CalVer latest release and `autoupdate` resolves both architecture URLs and the `checksums.txt` hash source.
- In a clean Windows x64 Scoop root with `main`, `desert-ant`, and `bevry` buckets:
  - `scoop bucket add bevry https://github.com/bevry-vibes/scoop-bucket`
  - `scoop bucket add desert-ant https://github.com/Desert-Ant-Labs/scoop-bucket`
  - `scoop install bevry/agent-detect` installs `agent-detect` and `main/sqlite`; verify `Get-Command agent-detect`, `agent-detect --version`, and `agent-detect identify --harness=opencode --provider=deepseek --model=deepseekv41flash`.
  - `scoop install bevry/ai-export` installs `ai-export`, `sqlite`, `gitleaks`, `agent-detect`, and `desertant`; verify `Get-Command ai-export, agent-detect, sqlite3, gitleaks, desertant, da` and `ai-export --version`, `ai-export --help`, `sqlite3 --version`, `gitleaks version`, `desertant --version`, and `da --version`.
  - Test the documented missing-`desert-ant`-bucket failure path and confirm the error tells the user which bucket to add; test `scoop install` with the bucket added in a clean shell.
  - Use `scoop download --arch arm64` (or equivalent) for both manifests to verify the ARM64 URLs and hashes; note whether a real ARM64 host was available.
  - Re-run the Excavator workflow when manifests are current and confirm it makes no commit; after a checksum-bearing release, confirm it updates version, URLs, and hashes together.
- Run the README commands verbatim and confirm no duplicate `desertant` manifest exists in `bevry-vibes/scoop-bucket`.
- Confirm the source-repository release smoke tests still pass and all six raw binary assets remain available.

## Implementation results

Implemented on 2026-12-22:

- **Bucket repository:** created and pushed public [`bevry-vibes/scoop-bucket`](https://github.com/bevry-vibes/scoop-bucket) with topic `scoop-bucket`, `README.md`, `.gitattributes`, `bucket/ai-export.json`, `bucket/agent-detect.json`, `.github/workflows/excavator.yml`, and `.github/workflows/pull_request.yml`. Commits: `ef8b7d1` (initial manifests, README, workflows) and `6117d51` (Scoop-standard four-space manifest formatting and the LF-preserving line-ending policy). The extra `.gitattributes` and four-space formatting are small deviations from the proposed tree to match Scoop tooling and the source repositories.
- **Manifest bootstrap:** `agent-detect` is seeded at `2026.12.22-1` and `ai-export` at `2026.12.21-3`, with SHA-256 values from the GitHub release asset digests for both `64bit` and `arm64`. `autoupdate.hash.url` points at `$baseurl/checksums.txt`.
- **Checksum workflows:** both source repositories generate and verify `bin/checksums.txt` in the release job before publishing and in the PR/smoke job. Local `zig build dist` plus the workflow checksum shell block produced sorted two-space SHA-256 lines and passed `sha256sum -c`; `zig build test` passed in both repositories. `actionlint` passed on all workflows.
- **Manifest validation:** both manifests pass Scoop's `schema.json` via `Test-Json`; `checkver.ps1` resolves both latest release tags. A forced autoupdate on temporary copies verified the URL substitutions and computed the expected hashes, falling back to asset hashes because the current releases predate `checksums.txt`. `get_hash_for_app` with a mock `checksums.txt` verified the `$baseurl/checksums.txt` lookup with the `#/...exe` URL fragment.
- **Clean Scoop test (Windows x64):** in an isolated Scoop root with `main`, `bevry`, and `desert-ant` buckets:
  - installing `bevry/ai-export` before adding `desert-ant` printed `WARN  Bucket 'desert-ant' not added. Add it with 'scoop bucket add desert-ant <repo>'.` and `Couldn't find manifest for 'desertant' from 'desert-ant' bucket.` (local Scoop 0.5.3 still exited `0` on this abort path);
  - `scoop depends bevry/ai-export` resolved `main/sqlite`, `main/gitleaks`, `bevry/agent-detect`, `desert-ant/desertant`, then `bevry/ai-export`;
  - `scoop install bevry/agent-detect` installed `sqlite` `3.55.0` and `agent-detect` `2026.12.22-1`; `agent-detect --version` and recipe-mode `identify` passed;
  - `scoop install bevry/ai-export` installed `gitleaks` `8.30.1`, `desertant` `1.1.7` from upstream, and `ai-export` `2026.12.21-3`; all shims resolved and `ai-export --version`, `ai-export --help`, `agent-detect --version`, `sqlite3 --version`, `gitleaks version`, `desertant --version`, and `da --version` passed;
  - `scoop download bevry/agent-detect --arch arm64` and `scoop download bevry/ai-export --arch arm64` both downloaded and passed hash checks;
  - `scoop uninstall ai-export` left its dependencies installed; `scoop uninstall desertant` while `ai-export` was installed removed `desertant` but left `ai-export` installed and runnable, confirming Scoop does not block removing a dependency (redaction needs `desertant` reinstalled).
- **Excavator workflow:** a manual `workflow_dispatch` run ([51018246175](https://github.com/bevry-vibes/scoop-bucket/actions/runs/51018246175)) completed successfully and made no commit because both manifests were current. The first new release that publishes `checksums.txt` will exercise the checksum-file update path in production.
- **Source documentation:** both READMEs now include the Scoop install commands, dependencies, Visual C++ Redistributable note, first-use model note, and ARM64 limitation.

## Risks and mitigations

- **Cross-bucket dependency resolution.** `ai-export` depends on an app from the upstream `desert-ant` bucket. The README must document adding that bucket before installing; qualified `desert-ant/desertant` gives a clear missing-bucket warning. Test a clean host and switch the same-bucket `agent-detect` dependency to `bevry/agent-detect` only if unqualified resolution proves ambiguous.
- **Windows ARM64 coverage gap.** Upstream Desert Ant has only a `64bit` manifest. Windows 11 ARM64 can fall back to x64 emulation; Windows 10 ARM64 cannot. Keep both architecture entries for our binaries, test arm64 downloads, and document the limitation instead of claiming full ARM64 support.
- **Visual C++ Redistributable and first-use models.** Upstream Desert Ant owns the runtime note and suggestion. Repeat the requirement in our README; do not duplicate checks or download models in package scripts.
- **CalVer and automated updates.** Verify `checkver` handles the hyphenated CalVer tag and `autoupdate` reads `checksums.txt`; test the scheduled workflow with a dispatch and verify a no-change run is a no-op. If Actions cannot push, configure the repository write permission or use a PR-based update flow.
- **Bootstrap hashes on old releases.** Current tags lack `checksums.txt`; seed hashes from GitHub's asset `digest` values and do not rewrite old releases. Future updates use the new asset.
- **Uninstall and dependency lifecycle.** Confirm `scoop uninstall` behavior for the dependent packages (for example, uninstalling `ai-export` leaves its dependencies intact or behaves as expected) and record the result in the bucket README if surprising.
