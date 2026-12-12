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

## Prerequisite: tag ruleset bypass

The repo has a tag ruleset `protect-version-tags` (id 18200500) that restricts creating, updating and deleting `refs/tags/v*` to the repository Admin role. The default `GITHUB_TOKEN` cannot bypass it, so **the workflow's tag pushes are rejected until one of these is set up**. The workflow then fails with an error pointing here.

| Option | Setup | Trade-off |
|---|---|---|
| A. Add the GitHub Actions integration as a bypass actor on `protect-version-tags` | Repo Settings > Rules > Rulesets > `protect-version-tags` > Bypass list > add "GitHub Actions" | Simplest, no secrets. But it bypasses for every workflow in the repo, so any workflow that can get `contents: write` can move `v*` tags. Keep workflow changes under review (CODEOWNERS). |
| B. Push with a GitHub App token | Create an App with `contents: write`, add it as a bypass actor, store its credentials as secrets, mint a token in the workflow (this needs one more action, which today's workflow deliberately avoids) and use it for the push | Only that App can bypass, and the token is short-lived. More setup, a key to manage, and an extra pinned action. |

Neither is configured by this repo's code.

## Consuming

- `terraform-setup`: pin by **commit SHA**. The SHA pins the trusted checksums committed in the repo; a moving tag does not.
- Other actions: `@v1` is a convenience that follows the latest `v1.x.y`. Pin to a `vX.Y.Z` tag or a SHA if you need it fixed.
