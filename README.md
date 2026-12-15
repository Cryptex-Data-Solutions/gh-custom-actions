# Cryptex custom GitHub Actions

A monorepo of reusable composite actions for **Cryptex-Data-Solutions**. Each action lives in its own subdirectory with its own `action.yml`, referenced by path.

## Actions

| Action | Purpose | Needs a token? |
|---|---|---|
| [`git-commit-id`](git-commit-id) | Build a version string from git tags + commit count + short hash | no |
| [`project-field-sync`](project-field-sync) | Set a Projects v2 single-select field from a `prefix:*` label (e.g. `area:*` → Area) | **yes** — PAT with `project` scope |
| [`better-add-to-project`](better-add-to-project) | Add the triggering issue/PR to a Projects v2 board, idempotently | **yes** — PAT with `project` scope |
| [`deploy-version-poll`](deploy-version-poll) | Poll a URL until it reports the expected version, or fail on timeout (deploy gate) | no |
| [`ecs-rollout-wait`](ecs-rollout-wait) | After `terraform apply`, watch an ECS/Fargate rolling deploy until it completes, fails, rolls back or times out; prints stop reasons | no (needs AWS credentials from the caller) |
| [`notify-slack`](notify-slack) | Post the workflow status to a Slack incoming webhook; drop-in for `ravsamhq/notify-slack-action` | no (needs `SLACK_WEBHOOK_URL` in env) |
| [`terraform-setup`](terraform-setup) | Install Terraform, verified against a SHA256 checksum committed in this repo (pin by commit SHA) | no |

## Usage

Reference each by its subdirectory path:

```yaml
uses: Cryptex-Data-Solutions/gh-custom-actions/git-commit-id@v1
uses: Cryptex-Data-Solutions/gh-custom-actions/project-field-sync@v1
uses: Cryptex-Data-Solutions/gh-custom-actions/better-add-to-project@v1
uses: Cryptex-Data-Solutions/gh-custom-actions/deploy-version-poll@v1
uses: Cryptex-Data-Solutions/gh-custom-actions/ecs-rollout-wait@v1
uses: Cryptex-Data-Solutions/gh-custom-actions/notify-slack@v1
uses: Cryptex-Data-Solutions/gh-custom-actions/terraform-setup@<commit-sha>   # pin by SHA: this pins the committed hashes
```

They compose naturally — `git-commit-id` emits a `version_string`, you deploy that build, then `deploy-version-poll` waits for that exact version to go live before the workflow proceeds.

## Versioning

One repo, one set of tags: a tag like `@v1` covers **all actions at once** (the `uses:` ref is repo-wide). Advance the shared tag to release; pin consumers to a tag or a commit SHA. Independent per-action semver is not possible in a monorepo — each action is simply whatever is in its folder at the referenced ref. Tags are created automatically from the squash-commit title on merge to `main` — see [RELEASING.md](RELEASING.md). Pin `terraform-setup` by commit SHA; `@v1` is for convenience.

## Notes

- `project-field-sync` and `deploy-version-poll` are zero-dependency Node 20 composite actions (global `fetch`, no `npm install`); `git-commit-id`, `ecs-rollout-wait` and `notify-slack` are bash (`ecs-rollout-wait` also uses the `aws` CLI and `jq` already on GitHub-hosted runners).
- `project-field-sync` needs a `PROJECTS_TOKEN` secret (PAT/App token, `project` scope). The default `GITHUB_TOKEN` cannot write org Projects v2.
- This is a **public** repo — any workflow can `uses:` these directly, no access configuration needed. Changes are locked down (PR review + protected `v*` tags); consumers should pin to a tag or SHA.
- `git-commit-id` is also still published standalone at `Cryptex-Data-Solutions/git-commit-id`. That repo stays live until its consumers are migrated to the `gh-custom-actions/git-commit-id` path; then it can be archived.
