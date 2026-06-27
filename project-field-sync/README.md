# project-field-sync

A reusable composite action that keeps a **Projects v2 single-select field** in sync with a **label prefix** on issues. Generic — `client:*` → `Client` today, `priority:*` → `Priority` tomorrow.

It is the on-tag-change/drift companion to `actions/add-to-project`: that action handles board *membership*, this one sets the *field* (and adds the item if a matching label is present but the issue isn't on the board yet).

## Why it exists
GitHub has no built-in workflow that maps a label to a *custom* single-select field. Board columns require a single-valued field, and labels are multi-valued — so to column a board by client you need the field, and to keep that field correct from the labels you need this.

## Inputs
| Input | Required | Default | Description |
|---|---|---|---|
| `project-url` | yes | | e.g. `https://github.com/orgs/ORG/projects/6` (orgs or users) |
| `label-prefix` | yes | | e.g. `client:` |
| `field-name` | yes | | single-select field to write, e.g. `Client` |
| `token` | yes | | PAT/App token with **`project`** scope (default `GITHUB_TOKEN` can't write org projects) |
| `mode` | no | `event` | `event` (the triggering issue) or `reconcile` (sweep all items) |

## Matching
The label **suffix** is matched to a field **option** by normalising both (lowercase, strip non-alphanumerics): `anupa-ramnarain` ⇒ `Anupa Ramnarain`, `kpmed-core` ⇒ `Kpmed/Core`. A label with no matching option is logged and left alone. No matching label ⇒ the field is cleared.

## Usage
```yaml
name: Sync Client field
on:
  issues:
    types: [opened, labeled, unlabeled]   # on-create + on-tag-change
  schedule:
    - cron: '17 * * * *'                  # hourly drift repair
jobs:
  sync:
    runs-on: ubuntu-latest
    steps:
      - uses: Cryptex-Data-Solutions/gh-custom-actions/project-field-sync@v1
        with:
          project-url: https://github.com/orgs/Cryptex-Data-Solutions/projects/6
          label-prefix: "client:"
          field-name: "Client"
          token: ${{ secrets.PROJECTS_TOKEN }}
          mode: ${{ github.event_name == 'schedule' && 'reconcile' || 'event' }}
```

## Prerequisites / gotchas
- **`PROJECTS_TOKEN`** — a PAT or GitHub App token with `project` scope, stored as an org or repo secret.
- **Private action access** — for *private* repos to `uses:` this private action repo, enable it: this repo → Settings → Actions → allow access to org repos (or make the action repo internal).
- Runs on GitHub-hosted runners (Node 20, global `fetch`); zero dependencies.
