# ZCode DB reader and agent state migration

* Assisted-by: OpenCode · DeepSeek V4.1 Flash <opencode-opencodego-deepseekv41flash@local>
* Assisted-by: OpenCode · GLM 5.3 Flash <opencode-opencodego-glm53flash@local>
* Companion: [1796276036114-zcode-db-and-agent-state-migration.session.md](1796276036114-zcode-db-and-agent-state-migration.session.md)

Status: implemented — awaiting review

## Context

Agent state directories appear in the bevry-vibes repositories, but the shared `bevry/base` ignore file does not cover them. The observed directories are `.crush`, `.zcode`, `.codewhale`, and `.kilo`.

ZCode keeps its authoritative session store in `~/.zcode/cli/db/db.sqlite`. The `ai-export` reader only reads the legacy `~/.zcode/cli/rollout/*.jsonl` files. The database contains 67 sessions, including the three rollout sessions and the skills plan session.

The skills plan `skills/.zcode/plans/plan-sess_684c38ba-78af-45bd-a8c9-cce3072307f8.md` is a historical revision of the generic-skills and AGENTS.md normalization work. Its session persists with 342 messages. The two `agent-detect/.zcode/plans/` files refer to sessions that no longer exist. `aural-keyboard/.zcode` contains no plans and only `.DS_Store`.

## Decisions

- Add `.crush/`, `.zcode/`, `.codewhale/`, and `.kilo/` to the `bevry/base` custom section, and update the header to `2026 December 3`.
- Commit the base change directly to `master`, with the system identity and one generated co-author trailer. Do not sign the commit.
- Add a ZCode SQLite specification to `ai-export`, and remove the rollout JSONL specification. The database is authoritative and already contains every rollout session.
- Add the raw ZCode provider keys to the `zcode` provider variations in `agent-detect`, so recipe-mode identity resolution accepts the values stored in the database.
- Migrate the skills plan to `.plans/1788899960000-generic-skills-upstreaming-agents-normalization.md`. Keep the plan text and add a status line that names the newer outcome plan.
- Generate the companion from messages between 2026-09-08 20:05 and 20:40 UTC. That window covers the prompts and responses that created revisions 1 to 5. Prune all messages outside the window, and prune harness reminder messages.
- Leave the two `agent-detect` plans in place. Their sessions are gone, so a companion is impossible.
- Remove the empty `.zcode` directories in `aural-keyboard` and `skills` after the migration.
- Run the full verification suite before each commit and verify every commit with the author, trailer, and signature check.

## Steps

1. Update `bevry/base/.gitignore`
   - Change the header date.
   - Add the four agent state directories to the custom section.
   - Commit, push, and verify the commit.

2. Add ZCode identity support to `agent-detect`
   - Add `builtin:zai-coding-plan`, `coding-plan:builtin:zai-coding-plan`, and `account:zai-individual-coding-plan` to the `zcode` provider variations.
   - Test recipe-mode identification with `--harness=zcode --provider=<raw-key> --model=GLM-5.3-Flash`.
   - Commit and verify.

3. Add the ZCode database reader to `ai-export`
   - Add a SQLite specification for `~/.zcode/cli/db/db.sqlite` with session, message, and part queries.
   - Remove the rollout JSONL file specification.
   - Add an integration test with a temporary database.
   - Update the supported-stores table and the design record.
   - Commit and verify.

4. Migrate the skills plan
   - Move the plan to the epoch name above.
   - Add a historical status line.
   - Build the prune cache and generate the companion.
   - Verify the companion has the expected prompts and responses, no redaction placeholders, and resolved identities.
   - Delete `skills/.zcode`.
   - Commit the plan and companion, and verify.

5. Clean up and verify
   - Remove `aural-keyboard/.zcode`.
   - Confirm the two `agent-detect` plans remain, and ignore the directory.
   - Check the status of every affected repository.
   - Run `./scripts/zig build`, `./scripts/zig build test`, and `./scripts/zig build dist` in `ai-export`.
   - Run the `agent-detect` test suite.

## Risks

- The ZCode database schema can change between releases. The reader must use the columns the current store provides and fail without writing partial output.
- The companion pruning can remove context that shaped a decision. The review must read the companion and compare it with the plan.
- A provider variation can change identity resolution for other ZCode sessions. The tests must cover the raw keys and the existing variation.

## Outcome

- `bevry/base` commit `0b4b637` adds the four agent state directories and updates the header date.
- `agent-detect` commit `7d1457b` resolves the raw ZCode provider keys in recipe mode.
- `ai-export` commit `ce52bbd` reads the ZCode SQLite store and removes the rollout source.
- The skills plan and companion are in `.plans/` as local, untracked history, consistent with the other plan files in that repository.
- The two `agent-detect` plans stay in their tracked `.zcode/plans/` directory because their sessions no longer exist.
- The empty `aural-keyboard/.zcode` and `skills/.zcode` directories are removed.
