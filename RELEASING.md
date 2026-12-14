# Releasing

Releases are tags on `main`, created automatically when a change is merged.

## How it works

Every change lands on `main` as one squash-merge commit whose title is a conventional commit. On each push to `main`, [`.github/workflows/release.yml`](.github/workflows/release.yml) runs [`.github/scripts/release-tag.sh`](.github/scripts/release-tag.sh), which reads that commit and decides:

| HEAD commit | Result |
|---|---|
| `type!: ...` or a `BREAKING CHANGE:` footer | major (`v1.2.0` -> `v2.0.0`) |
| `feat` | minor (`v1.2.0` -> `v1.3.0`) |
| `fix`, `perf` | patch (`v1.2.0` -> `v1.2.1`) |
| anything else (`chore`, `docs`, `ci`, `test`, `refactor`, `style`, `build`, `revert`, non-conventional) | no release |

When it releases, it creates a lightweight `vX.Y.Z` tag on HEAD, pushes it, then moves the floating major tag `vX` to HEAD (creating it if absent). It never moves `vX` backwards: if HEAD is not a descendant of the current `vX` target, it fails. If HEAD already has a `vX.Y.Z` tag it creates no new version, but it still checks `vX`: a missing or lagging `vX` is created or moved forward to HEAD (this repairs a run that pushed `vX.Y.Z` but failed to move `vX`; just re-run the workflow), and if `vX` already points at HEAD it does nothing. No GitHub Release is created.

Manual release or override: run the **Release** workflow from the Actions tab (on `main`) and pick `bump` = `patch`, `minor` or `major`. `auto` behaves like a push.

Check what a commit would do, without changing anything:

```bash
.github/scripts/release-tag.sh --dry-run
.github/scripts/release-tag.sh --dry-run --bump minor
```

## Prerequisite: release App and tag ruleset bypass

The tag ruleset `protect-version-tags` (id 18200500) restricts creating, updating and deleting `refs/tags/v*` to its bypass actors. The default `GITHUB_TOKEN` cannot be one: GitHub rejects the built-in GitHub Actions app as a bypass actor ("must be part of the ruleset source or owner organization"). So the release job pushes tags as a dedicated org GitHub App instead. One App serves every repo in the org that releases this way.

**The App (once per org).** Owned by the `Cryptex-Data-Solutions` org, repository permission **Contents: Read and write** only, webhooks off, installable only on this account. It is used for nothing but release tagging: never give it to the worker bot or anything else.

**Per repo:**

1. Install the App on the repo (App settings > Install App).
2. Add the App as a bypass actor on the repo's `v*` tag ruleset.
3. Create a `release` environment with deployment branches limited to `main`, holding:
   - variable `RELEASE_APP_CLIENT_ID`: the App's client ID
   - secret `RELEASE_APP_PRIVATE_KEY`: the App's private key (`.pem`)
4. Copy `.github/workflows/release.yml` and `.github/scripts/release-tag.sh`.

The job mints a token scoped to its own repo with `contents: write`, checks out with it, and pushes tags with it. If any of this is missing, the token step or the tag push fails and the error points here.

**Why this is safe.** The App's key is only reachable from the `release` environment, and only workflow runs on `main` (reviewed code) can deploy to it. Keep these holding as well:

- **The repo default workflow token is read-only**, and Actions may not approve pull requests (Settings > Actions > General).
- **Every workflow sets an explicit `permissions:` block**, read-only unless it has a reviewed reason not to be.
- **No `pull_request_target` or `workflow_run` triggers.**
- **The worker bot never gets the `workflows` permission**, so it cannot add a workflow that targets the `release` environment.

**Rotating the key:** generate a new private key in the App settings, update `RELEASE_APP_PRIVATE_KEY` in every repo's `release` environment, then delete the old key in the App settings.

## Consuming

- `terraform-setup`: pin by **commit SHA**. The SHA pins the trusted checksums committed in the repo; a moving tag does not.
- Other actions: `@v1` is a convenience that follows the latest `v1.x.y`. Pin to a `vX.Y.Z` tag or a SHA if you need it fixed.
