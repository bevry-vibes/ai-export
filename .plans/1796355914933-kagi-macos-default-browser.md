# Kagi macOS default browser

* Assisted-by: OpenCode · DeepSeek V4.1 Flash <opencode-opencodego-deepseekv41flash@local>
* Companion: [1796355914933-kagi-macos-default-browser.companion.md](1796355914933-kagi-macos-default-browser.companion.md)

Status: implemented — the Kagi session helper prefers the system default HTTPS browser on macOS, Windows, and Linux. Commit `e649e40`.

## Context

The Kagi session helper reads only the `assistant_session` cookie or the legacy `kagi_session` cookie from local browser stores. It does not use the OpenCode browse integration. Windows and Linux already moved the system default browser to the front. macOS returned no default browser, so it always used the fixed order.

## Goals

- Detect the macOS HTTPS handler from LaunchServices.
- Try the system default browser first on every platform.
- Keep the fixed order for unsupported defaults, missing stores, or failed detection.
- Remove the proposed browse preference because token fetching never uses browse.

## Changes

- `scripts/kagi-session.py`
  - Add `macos_default_browser()`.
  - Read `~/Library/Preferences/com.apple.LaunchServices/com.apple.launchservices.secure.plist`.
  - Prefer `LSHandlerRoleAll`, then `LSHandlerRoleViewer`.
  - Map Chrome, Vivaldi, Firefox, and Safari bundle ids.
  - Use the result in `default_browser()`.
  - Fall back to Chrome, Vivaldi, Edge, Firefox, Safari when the default is unsupported or unreadable.
- `DESIGN.md`
  - State that every platform tries the system default HTTPS browser first.
  - Document the LaunchServices, registry, and XDG detection paths.

## Validation

- `python3 -m py_compile` and `ruff` pass.
- Synthetic LaunchServices plists cover role-all, role-viewer, latest-row, unsupported, malformed, and missing cases.
- The candidate order puts the detected browser first and removes duplicates.
- The helper `--help` runs.
- The live macOS default was Choosy, which the helper cannot read, so detection returned no browser and the fixed order was used.
- Commit `e649e40` passed the repository commit checks.

## Commits

- `e649e40` — `feat(kagi): prefer the macOS default browser`

## Follow-ups

- Add macOS Edge profile support only after its cookie decryption is verified.
