# better-add-to-project

A **drop-in replacement for `actions/add-to-project`** — identical interface (`project-url`, `github-token`, `labeled`, `label-operator`, and the `itemId` output) — with one added advantage: it's **idempotent**.

## The difference
`addProjectV2ItemById` returns the **existing** item when the content is already on the board, so adding a duplicate is success, not an error. That means:
- **runs on every event** — no `if` guard to skip already-added items,
- **no concurrency group** needed,
- **no third-party dependency.**

Swapping is a one-line change: replace `uses: actions/add-to-project@vX` with `uses: Cryptex-Data-Solutions/gh-custom-actions/better-add-to-project@v1`. Same inputs, same output.

## Inputs
| Input | Required | Default | Description |
|---|---|---|---|
| `project-url` | yes | | `https://github.com/orgs/ORG/projects/N` (orgs or users) |
| `github-token` | yes | | PAT/App token with **`project`** scope (default `GITHUB_TOKEN` can't write org projects) |
| `labeled` | no | `''` | comma-separated labels; only add if the issue/PR matches (see `label-operator`). Empty = add everything |
| `label-operator` | no | `OR` | `OR` (has any), `AND` (has all), `NOT` (has none) |
| `content-id` | no | event item | *extension:* explicit node ID of the issue/PR; defaults to the triggering event item |

## Outputs
`itemId` — the project item node ID (newly added or already existing).

## Usage
```yaml
name: Add issues to the board
on:
  issues:
    types: [opened, labeled, reopened]   # safe to run on every event — it's idempotent
jobs:
  add:
    runs-on: ubuntu-latest
    steps:
      - uses: Cryptex-Data-Solutions/gh-custom-actions/better-add-to-project@v1
        with:
          project-url: https://github.com/orgs/ORG/projects/N
          github-token: ${{ secrets.PROJECTS_TOKEN }}
          labeled: bug,enhancement        # optional filter
          label-operator: OR
```

## Notes
- **`github-token`** — PAT or GitHub App token with `project` scope, stored as a secret.
- Runs on GitHub-hosted runners (Node 20, global `fetch`); zero dependencies.
