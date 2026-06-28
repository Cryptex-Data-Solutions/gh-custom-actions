# project-field-sync

A reusable composite action that keeps a **Projects v2 single-select field** in sync with a **label prefix** on issues. Generic — `area:*` → `Area`, `team:*` → `Team`, `priority:*` → `Priority`, whatever you wire up.

It is the on-tag-change/drift companion to [`better-add-to-project`](../better-add-to-project): that action handles board *membership*, this one sets the *field* (and adds the item if a matching label is present but the issue isn't on the board yet).

## Why it exists
GitHub has no built-in workflow that maps a label to a *custom* single-select field. Board columns require a single-valued field, and labels are multi-valued — so to column a board by any label-driven dimension you need the field, and to keep that field correct from the labels you need this.

## Inputs
| Input | Required | Default | Description |
|---|---|---|---|
| `project-url` | yes | | e.g. `https://github.com/orgs/ORG/projects/N` (orgs or users) |
| `label-prefix` | yes | | e.g. `area:` |
| `field-name` | yes | | single-select field to write, e.g. `Area` |
| `token` | yes | | PAT/App token with **`project`** scope (default `GITHUB_TOKEN` can't write org projects) |
| `mode` | no | `event` | `event` (the triggering issue) or `reconcile` (sweep all items) |

## Matching
The label **suffix** is matched to a field **option** by normalising both (lowercase, strip non-alphanumerics): `back-end` ⇒ `Back End`, `core-api` ⇒ `Core/API`. A label with no matching option is logged and left alone. No matching label ⇒ the field is cleared.

## Usage
```yaml
name: Sync project field from labels
on:
  issues:
    types: [opened, labeled, unlabeled]   # on-create + on-tag-change
  schedule:
    - cron: '17 * * * *'                  # periodic drift repair
jobs:
  sync:
    runs-on: ubuntu-latest
    steps:
      - uses: Cryptex-Data-Solutions/gh-custom-actions/project-field-sync@v1
        with:
          project-url: https://github.com/orgs/ORG/projects/N
          label-prefix: "area:"
          field-name: "Area"
          token: ${{ secrets.PROJECTS_TOKEN }}
          mode: ${{ github.event_name == 'schedule' && 'reconcile' || 'event' }}
```

## Notes
- **`token`** — a PAT or GitHub App token with `project` scope, stored as a secret (the default `GITHUB_TOKEN` can't write org Projects v2).
- Runs on GitHub-hosted runners (Node 20, global `fetch`); zero dependencies.
