# prompt: AI-export and agent-detect plan revisions

``` json
{ "harness": "opencode", "session": "ses_d3bd7e553ffeEf0B6odjbJ6vGR", "message": "msg_2c4281aab001Ef0B6odjbJ6vGR", "time": "2026-12-29T23:34:53.137Z" }
```

somewhere inside ai-export and agent-detect there will be a plan about package system deployments, homebrew/brew and scoop, etc; we have already done the scoop option i believe for both

now let's do the homebrew for macos and linux option for them

revise the plan / remind me of the plan for this

---

# response: Revised Homebrew plan for macOS and Linux

``` json
{ "agent": "opencode-opencodego-deepseekv41flash", "session": "ses_d3bd7e553ffeEf0B6odjbJ6vGR", "message": "msg_2c42f4b82001uIxezRVmUs0khV", "time": "2026-12-29T23:42:43.589Z" }
```

Created and pushed the revised Homebrew slice plan (commit `b4fbc8a`):

- [1798587637490-ai-export-agent-detect-homebrew-formulae.md](/Users/balupton/Projects/vibes/ai-export/.plans/1798587637490-ai-export-agent-detect-homebrew-formulae.md) (+ its companion)
- Reviewable at [ai-export `.plans/`](https://github.com/bevry-vibes/ai-export/blob/main/.plans/1798587637490-ai-export-agent-detect-homebrew-formulae.md)

## Reminder: the umbrella packaging plan

From [1797441864487-ai-export-packaging-and-local-build-symlink.md](/Users/balupton/Projects/vibes/ai-export/.plans/1797441864487-ai-export-packaging-and-local-build-symlink.md):

- **Done:** `checksums.txt` release assets in [ai-export](https://github.com/bevry-vibes/ai-export) and [agent-detect](https://github.com/bevry-vibes/agent-detect), plus the Scoop slice: [bevry-vibes/scoop-bucket](https://github.com/bevry-vibes/scoop-bucket) with both manifests, Excavator + PR workflows, README sections. The bucket is current at `agent-detect 2026.12.29-1` and `ai-export 2026.12.22-1`.
- **This slice:** Homebrew for macOS and Linux.
- **Still pending:** local `XDG_BIN_HOME` build symlink, AppImage, `.deb`/`.rpm`, mise docs, Nix flake; pkgx and Snap deferred.

## What the revised Homebrew plan proposes

1. **New tap repo** `bevry-vibes/homebrew-tap` (tap `bevry-vibes/tap`) with `Formula/agent-detect.rb` and `Formula/ai-export.rb`, covering macOS arm64 + Intel and Linux x86_64 + arm64 with the existing release assets.
2. **Platform floors:** both macOS binaries declare `minos 15.0`, so `depends_on macos: :sequoia`. Linux binaries are static musl; Homebrew on Linux Tier 1 requires Ubuntu 24.04+ / glibc ≥ 2.39 ([Homebrew Support Tiers](https://docs.brew.sh/Support-Tiers)).
3. **Dependencies:**
   - `agent-detect`: `sqlite`
   - `ai-export`: `sqlite`, `gitleaks`, `bevry-vibes/tap/agent-detect`, and upstream `desert-ant-labs/tap/desertant` on Apple silicon macOS and all Linux — not Intel macOS. Verified [Desert-Ant-Labs/homebrew-tap](https://github.com/Desert-Ant-Labs/homebrew-tap) at v1.5.2 has macOS arm + Linux x86_64/arm64 only.
4. **PATH wrappers:** binaries installed in `libexec`; small `bin/` wrapper prepends `Formula["sqlite"].opt_bin` to `PATH` (important on macOS where `sqlite` is keg-only).
5. **Homebrew 7 trust flow:** `brew install bevry-vibes/tap/ai-export` only trusts the named formula, not its same-tap or cross-tap dependencies. Docs will say:
   ```sh
   brew trust bevry-vibes/tap
   brew trust desert-ant-labs/tap
   brew install bevry-vibes/tap/ai-export
   ```
6. **Automation:** scheduled (every 4 h) + `workflow_dispatch` updater reads each project's latest release + `checksums.txt`, rewrites `version`/`sha256` blocks, validates (`brew style`/`brew audit --strict`), and commits only on change. A `validate.yml` matrix runs clean installs on `macos-15`, `macos-15-intel`, `ubuntu-24.04`, `ubuntu-24.04-arm`, including `brew test` and the Intel no-Desert-Ant caveat.
7. **README updates** in both source repos with Homebrew macOS/Linux install blocks, trust steps, prerequisites, Intel limitation, and first-use Desert Ant model notes.

The plan's **Decisions for review** table has 12 entries (tap name, platform coverage, dependency spelling, wrapper, trust docs, updater, CI, scope boundary). Approve or adjust, and I'll implement it.

---

# prompt: macOS Intel compatibility for homebrew

``` json
{ "harness": "opencode", "session": "ses_d3bd7e553ffeEf0B6odjbJ6vGR", "message": "msg_2c43728ef001reYYUHI0Yw9vQ3", "time": "2026-12-29T23:51:20.110Z" }
```

> local XDG_BIN_HOME build symlink

include this

> AppImage, .deb/.rpm, mise docs, Nix flake; pkgx and Snap deferred.

skip

> Automation: scheduled (every 4 h) 

why 4 hours?

---

drop macOS Intel for homebrew, keep the releases build; homebrew does not work well (and no longer supports) anymore on macos intel (first hand experience)

---

otherwise all good, do it

---

# response: Homebrew tap updates and audit changes

``` json
{ "agent": "opencode-opencodego-deepseekv41flash", "session": "ses_d3bd7e553ffeEf0B6odjbJ6vGR", "message": "msg_2c45657ec001O5nzzQagcGvpRa", "time": "2026-12-30T00:25:22.676Z" }
```

Implemented everything approved, with two upstream/Homebrew findings to flag.

## Local build symlink (both repos)

- Added `scripts/local-bin-symlink.zig`, run by the default native `zig build` only (skipped for cross-target builds, `zig build test`, `zig build dist`, and `agent-detect`'s `zig build dev`).
- Links `zig-out/bin/<name>` into `XDG_BIN_HOME`, else `~/.local/bin` (Windows: `%USERPROFILE%\.local\bin`), never replaces an existing entry, warns and succeeds on Windows symlink-privilege failures, and fails on real POSIX errors.
- Added `scripts/test-local-bin-symlink.sh` covering all five prescribed cases plus non-native/test/dist/dev no-ops; wired into GitHub Actions and CircleCI (ai-export).
- Commits: ai-export `5645cb4`, agent-detect `bc34bb5`, CI fix `be48742`; docs updated in both repos.
- CI green: [ai-export run 52642769472](https://github.com/bevry-vibes/ai-export/actions/runs/52642769472), [agent-detect run 52642839790](https://github.com/bevry-vibes/agent-detect/actions/runs/52642839790).

## Homebrew tap

Created public [bevry-vibes/homebrew-tap](https://github.com/bevry-vibes/homebrew-tap) (tap `bevry-vibes/tap`) with:

- `Formula/agent-detect.rb` and `Formula/ai-export.rb`: macOS Apple silicon + Linux x86_64/arm64, `sqlite` keg-only wrapper via `formula_opt_bin("sqlite")`, executable `chmod` on release binaries.
- `scripts/update_formulae.rb` + `update.yml`: daily schedule (`17 6 * * *`) and `workflow_dispatch`. Four hours came from the Scoop Excavator template; Homebrew has no app-store cache, so daily plus manual dispatch after a release is enough. Manual run [52642163844](https://github.com/bevry-vibes/homebrew-tap/actions/runs/52642163844) passed with no commit when current.
- `validate.yml`: style/audit plus install matrix on `macos-15`, `ubuntu-24.04`, `ubuntu-24.04-arm`.
- Dropped macOS Intel from the tap; release workflows still publish all six raw binaries including `*-macos-x86_64`.
- Source README updates: ai-export (`5e483d3`, `00756bd`, `37b6ab0`), agent-detect (`9f7cc18`).

## Findings and deviations

1. **Homebrew 7 rejects `depends_on macos:` at top level on Linux.** It must sit inside `on_macos` (`depends_on macos: :sequoia`), otherwise `brew install` fails on Linux with `This formula requires macOS.` Fixed (`f81e66a`).
2. **Upstream `desertant` formula is broken on Linux:** `desert-ant-labs/tap/desertant` still has top-level `depends_on macos: :sonoma`, so Homebrew on Linux refuses it with `desertant: This formula requires macOS.` Per the no-duplication decision, `ai-export` now depends on `desertant` only on Apple silicon macOS; Linux users are pointed to `curl -fsSL https://desertant.com/install.sh | sh` for companion redaction and titles. Once upstream moves that stanza inside `on_macos`, the Linux dependency can be re-added in one line.
3. **`brew install` does not auto-tap a dependency's third-party tap**, so the macOS instructions and CI explicitly `brew tap desert-ant-labs/tap` and `brew trust desert-ant-labs/tap` before installing `ai-export`.
4. **Homebrew drops the executable bit on single-file release downloads**, so formulae `chmod 0755` the `libexec` binary as well as the wrapper.

## Verification

- Tap `brew style` and `brew audit --strict --online` pass locally on Homebrew 7.0.22.
- `validate.yml` run [52644850811](https://github.com/bevry-vibes/homebrew-tap/actions/runs/52644850811): Style/audit passed; `ubuntu-24.04` and `ubuntu-24.04-arm` installs passed (trust flow, untrusted-dependency error, both installs, wrapper sqlite grep, `brew test`, Linux Desert Ant absence asserted).
- Local macOS install test on this Apple silicon Mac passed both formulae, `brew test`, all dependency versions, and cleaned up afterwards without changing the host's existing Desert Ant 1.3.0. The GitHub `macos-15` job was still queued on runner capacity at write time.
- Updated plan with full results: [1798587637490-ai-export-agent-detect-homebrew-formulae.md](/Users/balupton/Projects/vibes/ai-export/.plans/1798587637490-ai-export-agent-detect-homebrew-formulae.md) (commit `131aaf1`).
- Skipped as requested: AppImage, `.deb`/`.rpm`, mise docs, Nix; pkgx and Snap remain deferred.

---

# prompt: Upstream desertant formula issues on Linux

``` json
{ "harness": "opencode", "session": "ses_d3bd7e553ffeEf0B6odjbJ6vGR", "message": "msg_2c46018550012W7kmwWnDq9fCa", "time": "2026-12-30T00:36:02.732Z" }
```

> Upstream desertant formula is broken on Linux: 

let them know
