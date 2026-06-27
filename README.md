# Cryptex custom GitHub Actions

A monorepo of reusable composite actions for **Cryptex-Data-Solutions**. Each action lives in its own subdirectory with its own `action.yml`, referenced by path.

## Actions

| Action | Purpose | Needs a token? |
|---|---|---|
| [`git-commit-id`](git-commit-id) | Build a version string from git tags + commit count + short hash | no |
| [`project-field-sync`](project-field-sync) | Set a Projects v2 single-select field from a `prefix:*` label (e.g. `client:*` → Client) | **yes** — PAT with `project` scope |
| [`deploy-version-poll`](deploy-version-poll) | Poll a URL until it reports the expected version, or fail on timeout (deploy gate) | no |

## Usage

Reference each by its subdirectory path:

```yaml
uses: Cryptex-Data-Solutions/gh-custom-actions/git-commit-id@v1
uses: Cryptex-Data-Solutions/gh-custom-actions/project-field-sync@v1
uses: Cryptex-Data-Solutions/gh-custom-actions/deploy-version-poll@v1
```

They compose naturally — `git-commit-id` emits a `version_string`, you deploy that build, then `deploy-version-poll` waits for that exact version to go live before the workflow proceeds.

## Versioning

One repo, one set of tags: a tag like `@v1` covers **all three actions at once** (the `uses:` ref is repo-wide). Advance the shared tag to release; pin consumers to a tag or a commit SHA. Independent per-action semver is not possible in a monorepo — each action is simply whatever is in its folder at the referenced ref.

## Notes

- `project-field-sync` and `deploy-version-poll` are zero-dependency Node 20 composite actions (global `fetch`, no `npm install`); `git-commit-id` is bash.
- `project-field-sync` needs a `PROJECTS_TOKEN` secret (PAT/App token, `project` scope). The default `GITHUB_TOKEN` cannot write org Projects v2.
- For **private** repos to `uses:` these, enable access on this repo: Settings → Actions → "Accessible from repositories in the organization."
- `git-commit-id` is also still published standalone at `Cryptex-Data-Solutions/git-commit-id`. That repo stays live until its consumers are migrated to the `gh-custom-actions/git-commit-id` path; then it can be archived.
