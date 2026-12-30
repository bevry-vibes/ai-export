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
