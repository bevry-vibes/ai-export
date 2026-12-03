# Design

## exit status registry

The canonical exit statuses for `ai-export`.

| code | name | meaning |
| --- | --- | --- |
| 0 | success | the action completed |
| 1 | runtime failure | an input, tool, or write operation failed |
| 2 | usage error | an argument is unknown, conflicting, or incomplete |
