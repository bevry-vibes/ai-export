# Design

## exit status registry

The canonical exit statuses for `ai-export`.

| code | name | meaning |
| --- | --- | --- |
| 0 | success | the action completed |
| 1 | runtime failure | an input, tool, or write operation failed |
| 2 | usage error | an argument is unknown, conflicting, or incomplete |

## zcode session store

The ZCode SQLite database at `~/.zcode/cli/db/db.sqlite` is authoritative. The legacy rollout JSONL files are not read because the database contains every rollout session and also sessions that have no rollout file. The reader uses the `session`, `message`, and `part` tables and accepts only text parts. Provider keys pass to agent-detect unchanged; agent-detect resolves the raw ZCode provider keys through the `zcode` provider variations.
