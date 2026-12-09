# prompt: CLI actions for archived and pinned sessions

``` json
{ "harness": "opencode", "session": "ses_da765d683ffeCwg38OXzGm0fmB", "message": "msg_2589a2982001IePCRsYLY9t9Y5", "time": "2026-12-09T02:20:28.084Z" }
```

OpenCode Desktop/Rune has the concept of archived and pinned sessions.

Add a cli action:

```
ai-export archive ...[<harness-id>/]<session-id> | ---session=...[<harness-id>/]<session-id
```

For archiving sessions.

Do the same for pinning. So `ai-export pin ...`

Note that `opencode session --help` does not have a `opencode session archive ...` action, nor for pinning. File a feature request of the opencode cli issue tracker for archive and pin. Remember to follow `author.md` conventions for the issue creation, and any CONTRIBUTING.md or whatever guidelines they have.

Create a plan file for this work, following `plan.md` conventions.

---

# response: Developing CLI skills and understanding structure

``` json
{ "agent": "opencode-opencodego-deepseekv41flash", "session": "ses_da765d683ffeCwg38OXzGm0fmB", "message": "msg_2589a2a52001wsOYRpnZ5Wiy0e", "time": "2026-12-09T02:20:28.129Z" }
```

I'll start by exploring the codebase to understand the CLI structure and conventions, then load the relevant skills.

---

# prompt: Importance of initial planning before coding

``` json
{ "harness": "opencode", "session": "ses_da765d683ffeCwg38OXzGm0fmB", "message": "msg_258ae021c001Jf6gaTdJ5d4pIP", "time": "2026-12-09T02:42:24.042Z" }
```

Give me the plan first before we code, you may be overcomplicating things.

---

# response: CLI and archive plan for opencode

``` json
{ "agent": "opencode-opencodego-deepseekv41flash", "session": "ses_da765d683ffeCwg38OXzGm0fmB", "message": "msg_258aec979001SgTBuBmlKXMBjy", "time": "2026-12-09T02:42:59.590Z" }
```

I stopped coding and reverted the draft implementation. Only the plan file remains:

- `.plans/1796783737013-session-archive-pin.md`

Here is the plan in short:

## CLI

Keep `ai-export archive` as the export action, and add a `session` action group:

```sh
ai-export session archive opencode/ses_...
ai-export session archive --session=ses_...
ai-export session pin opencode/ses_...
ai-export session pin --session=ses_... --session=opencode/ses_...
ai-export session archive ses_... --dry-run
```

- Positional and repeated `--session=` selectors are both accepted.
- At least one selector is required; no current-session inheritance.
- OpenCode is the only supported harness in v1.

## Archive

Call the official API, no database writes:

```sh
opencode api patch /api/session/<id> --data '{"archived":true}'
```

Legacy OpenCode sessions that are not in `session_v2` report as unsupported.

## Pin

OpenCode has no pin API, so pin writes its two existing client stores:

| Target | Store | Shape |
| --- | --- | --- |
| TUI | `$XDG_STATE_HOME/opencode/session.json` or `~/.local/state/opencode/session.json` | `{"pinned":["ses_..."]}` |
| Rune | `<data>/rune-opencode/opencode.sqlite`, `state` table, `opencode.global.dat` / `navigation.pins` | `{"items":[{"type":"session","server":"sidecar","sessionId":"ses_..."}],"collapsed":{}}` |

Rune must be closed; if its WAL files are present, Rune is skipped with a warning and the TUI write still succeeds. `--no-tui` and `--no-rune` can narrow the targets.

## Upstream

Archive already has an open feature request: [anomalyco/opencode#63518](https://github.com/anomalyco/opencode/issues/63518). I would **not** file a duplicate. Instead, file one new request for `opencode session pin|unpin`, linking #63518 and the existing Desktop pin requests.

## Deliberately out of scope for v1

- `unarchive` and `unpin` (follow-up once the forward actions are agreed)
- Archive/pin support for other harnesses
- Any direct `session_v2` write

## Open questions before coding

1. Should `unarchive`/`unpin` be included now, or deferred?
2. Is writing Rune's `opencode.sqlite` acceptable, given Rune must be quit first?
3. For upstream, is a pin-only request that links #63518 acceptable, or do you want one combined issue even though archive is already tracked?

If this shape looks right, say go and I will implement it, then generate the plan companion and file the feature request.

---

# prompt: Adding `ai-export session delete` and `ai-export noise delete`

``` json
{ "harness": "opencode", "session": "ses_da765d683ffeCwg38OXzGm0fmB", "message": "msg_258a90027001uV4HsgcSm4N0op", "time": "2026-12-09T02:43:12.606Z" }
```

Add `ai-export session delete ...` as well. Have `ai-export noise delete` use it behind the scenes.

---

# prompt: Using official APIs for pin/archive/delete

``` json
{ "harness": "opencode", "session": "ses_da765d683ffeCwg38OXzGm0fmB", "message": "msg_258ac3c36001ZBWF5r0BVKCwcC", "time": "2026-12-09T02:43:28.421Z" }
```

So prefer official APIs, instead of direct database writes, for pin/archive/delete actions.

---

# response: Updated plan for session deletion

``` json
{ "agent": "opencode-opencodego-deepseekv41flash", "session": "ses_da765d683ffeCwg38OXzGm0fmB", "message": "msg_258afd118001l5P3hsFoic5Btw", "time": "2026-12-09T02:44:07.078Z" }
```

Updated the plan: `.plans/1796783737013-session-archive-pin.md`

Changes from the previous draft:

## Added `session delete`

```sh
ai-export session delete opencode/ses_...
ai-export session delete --session=ses_... --session=opencode/ses_...
```

- Uses each harness's official delete command.
- Refuses the detected current session.
- Supports `--dry-run`.

## Shared delete path

A new `session_delete` module owns the per-session command construction and execution.

- `ai-export session delete` uses it for explicit selectors.
- `ai-export noise delete` keeps its discovery, grouping, queues, and export deletion, but calls the same module.
- `noise delete` behaviour stays the same.

## Official APIs over direct database writes

- Archive: `opencode api patch /api/session/<id>`.
- Delete: `opencode session delete`, `kilo session delete`, etc.
- Pin: **no official API exists**, so the plan no longer writes Rune's `opencode.sqlite`.
- Pin now updates only the OpenCode TUI client preference file (`session.json`), which is not a session database.
- Rune pin is explicitly out of scope until OpenCode exposes a pin API.

The one open decision: is writing the TUI's `session.json` acceptable under your API-first rule, or should `session pin` be deferred entirely and only filed upstream? If the TUI file is acceptable, I will implement the plan as written.

---

# prompt: Planning and building a project

``` json
{ "harness": "opencode", "session": "ses_da765d683ffeCwg38OXzGm0fmB", "message": "msg_258b182ee001e4lq3vFC2Li77m", "time": "2026-12-09T02:45:58.195Z" }
```

plan is good, build it
