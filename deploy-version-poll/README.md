# deploy-version-poll

A reusable composite action that **polls a URL until it reports the expected version**, then succeeds — or fails on timeout. Use it as a deploy gate: after a Fargate/ECS service is updated, block until the new version is actually serving before declaring the deploy good (or roll back).

## Inputs
| Input | Required | Default | Description |
|---|---|---|---|
| `url` | yes | | endpoint to poll, e.g. `https://service.example.com/version` |
| `check_type` | no | `body` | where the version is: `body` or `header` |
| `check_value` | yes | | **body:** JSON key (dot-path) or regex. **header:** header name (e.g. `x-version-num`) |
| `expected_version` | yes | | version to wait for, e.g. `1.4.2` |
| `interval` | no | `10` | seconds between polls |
| `timeout` | no | `300` | seconds before failing |
| `consecutive` | no | `1` | required matches in a row (rolling-deploy guard) |

## Outputs
`matched` (`true`/`false`), `observed_version`, `elapsed`.

## Behaviour
- Connection refused / 5xx / 4xx during boot = **not ready** → keep polling. Only the **timeout** fails the step.
- A stale/old version **resets the consecutive-match streak**, so a draining old task during a rolling deploy can't trigger a false success. Set `consecutive: 2`–`3` for rolling deploys.
- On timeout, the failure logs the last observed version and elapsed time so you can tell "never came up" from "stuck on old version".

## Usage
**Body (JSON `{"version":"1.4.2"}`):**
```yaml
- uses: Cryptex-Data-Solutions/gh-custom-actions/deploy-version-poll@v1
  with:
    url: https://service.example.com/version
    check_type: body
    check_value: version          # or data.version, or a regex like "v([0-9.]+)"
    expected_version: ${{ steps.release.outputs.version }}
    interval: 10
    timeout: 300
    consecutive: 2
```

**Header (`X-Version-Num: 1.4.2`):**
```yaml
- uses: Cryptex-Data-Solutions/gh-custom-actions/deploy-version-poll@v1
  with:
    url: https://service.example.com/healthz
    check_type: header
    check_value: x-version-num
    expected_version: 1.4.2
```

Runs on GitHub-hosted runners (Node 20, global `fetch`); zero dependencies. For private cross-repo use, enable action access in this repo's Settings → Actions.
