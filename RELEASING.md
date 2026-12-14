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

The repo has a tag ruleset `protect-version-tags` (id 18200500) that restricts creating, updating and deleting `refs/tags/v*` to the repository Admin role. The default `GITHUB_TOKEN` cannot push those tags unless **GitHub Actions is a bypass actor** on that ruleset (Repo Settings > Rules > Rulesets > `protect-version-tags` > Bypass list > "GitHub Actions"). Without it, the workflow's tag pushes are rejected and it fails with an error pointing here.

That bypass applies to every workflow in the repo, not just this one. It is safe only while these hold:

- **The repo default workflow token is read-only**, and Actions may not approve pull requests (Settings > Actions > General).
- **Every workflow except `release.yml` sets an explicit read-only `permissions:` block.** Branch and PR workflows run code anyone with write access can change, so they must never get `contents: write`.
- **`release.yml` is the only workflow with `contents: write`**, and its job only runs when `github.ref` is `refs/heads/main`, i.e. reviewed code.
- **No `pull_request_target` or `workflow_run` triggers.**
- **The worker bot (GitHub App) never gets the `workflows` permission.** Without it the bot cannot add or edit a workflow, so it cannot create one that moves tags.
- **Only the repo owner has direct write access.**

If any of these stop holding (a second human writer, or the bot needs to edit workflows), switch to a dedicated GitHub App for tagging: make it the only bypass actor, keep its key in a `release` environment restricted to `main`, and mint its token in the release job.

## Consuming

- `terraform-setup`: pin by **commit SHA**. The SHA pins the trusted checksums committed in the repo; a moving tag does not.
- Other actions: `@v1` is a convenience that follows the latest `v1.x.y`. Pin to a `vX.Y.Z` tag or a SHA if you need it fixed.
