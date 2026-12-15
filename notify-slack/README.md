# notify-slack

Post the workflow status to a Slack incoming webhook. A drop-in replacement for [`ravsamhq/notify-slack-action`](https://github.com/ravsamhq/notify-slack-action) (pinned `be814b2`): same inputs, same placeholders, same payload. Upstream declares `node20` and is no longer maintained; this one is a composite action that uses `bash`, `curl` and `jq` (all on GitHub-hosted runners) and no Node.

## Migrating

Change only the `uses:` line:

```diff
-      - uses: ravsamhq/notify-slack-action@be814b201e233b2dc673608aa46e5447c8ab13f2
+      - uses: Cryptex-Data-Solutions/gh-custom-actions/notify-slack@v1
        if: always()
        with:
          status: ${{ job.status }}
          notification_title: '{workflow} has {status_message}'
        env:
          SLACK_WEBHOOK_URL: ${{ secrets.SLACK_WEBHOOK_URL }}
```

The webhook is read from the `SLACK_WEBHOOK_URL` environment variable (not an input), as upstream.

## Inputs

| Input | Required | Default | Description |
|---|---|---|---|
| `status` | yes | | `success`, `failure`, `cancelled`, `skipped`. Anything else is treated as "warnings". |
| `token` | no | `""` | GitHub token. Only used to look up `{workflow_url}`. |
| `notification_title` | no | `New Github Action Run` | Title, shown above the message. Placeholders allowed. |
| `message_format` | no | `{emoji} *{workflow}* {status_message} in <{repo_url}\|{repo}@{branch}> on <{commit_url}\|{commit_sha}>` | Message body. Placeholders allowed. |
| `footer` | no | `<{run_url}\|View Run>` | Footer. Placeholders allowed. (Upstream's default also credits RavSam; this one does not.) |
| `notify_when` | no | `success,failure,cancelled,warnings,skipped` | Comma-separated statuses that send a notification. |
| `mention_users` | no | `""` | Comma-separated Slack user IDs, rendered `<@ID>`. |
| `mention_users_when` | no | all statuses | Statuses on which users are mentioned. |
| `mention_groups` | no | `""` | Comma-separated Slack group IDs, rendered `<!subteam^ID>`. An ID starting with `!` is rendered `<!ID>` (e.g. `!channel`). |
| `mention_groups_when` | no | all statuses | Statuses on which groups are mentioned. |
| `icon_success` | no | `:heavy_check_mark:` | `{emoji}` for success. |
| `icon_failure` | no | `:x:` | `{emoji}` for failure. |
| `icon_cancelled` | no | `:x:` | `{emoji}` for cancelled. |
| `icon_warnings` | no | `:large_orange_diamond:` | `{emoji}` for warnings. |
| `icon_skipped` | no | `:fast_forward:` | `{emoji}` for skipped. |
| `fail_on_error` | no | `false` | **Addition.** `true` fails the step if the Slack POST fails. |
| `key_steps` | no | `""` | **Addition.** JSON array `[{"name":"...","outcome":"..."}]`. |
| `text` | no | `""` | **Addition.** Replaces the whole message. |

No outputs (same as upstream).

## Placeholders

Usable in `notification_title`, `message_format`, `footer` and `text`. An unknown `{name}` is left as written.

| Placeholder | Value |
|---|---|
| `{emoji}` | The `icon_*` input for the status |
| `{status_message}` | `passed`, `failed`, `cancelled`, `skipped`, or `passed with warnings` (plus ` at <step>`, see `key_steps`) |
| `{color}` | `good`, `danger`, `#4a4a4a` (skipped), `warning` |
| `{workflow}` | Workflow name |
| `{workflow_url}` | URL of the workflow, found by name via the API (needs `token` for private repos); empty if not found |
| `{job}` | Job id |
| `{repo}` | `owner/repo` |
| `{repo_url}` | `https://github.com/owner/repo` |
| `{branch}` | The full ref, e.g. `refs/heads/main` (as upstream) |
| `{branch_url}` | `{repo_url}/tree/<branch>` |
| `{commit_sha}` | 7-character SHA |
| `{commit_url}` | Link to the commit |
| `{run_url}` | Link to this run |
| `{pr}` | **New.** PR number on `pull_request` events (or `workflow_run` with a PR); empty otherwise |
| `{actor}` | **New.** `github.actor` |
| `{commit_title}` | **New.** First line of the head commit message on `push` events; empty otherwise |

## Payload

Same as upstream, one Slack attachment:

```json
{"attachments": [{"text": "<message>\n<@users>\n<!groups>", "fallback": "<title>", "pretext": "<title>",
                  "color": "good", "mrkdwn_in": ["text"], "footer": "<footer>"}]}
```

With `text` set the payload is `{"text": "<text>\n<@users>\n<!groups>"}`.

## Additions over upstream

- **JSON built with `jq`.** Quotes, backslashes, newlines and `$(...)` in commit titles or inputs cannot break the payload or run anything. Inputs reach the script through `env:`, never interpolated into it.
- **No webhook, no failure.** If `SLACK_WEBHOOK_URL` is unset or empty it logs a notice and exits 0. (Upstream fails the step.)
- **Slack failure is a warning.** A non-2xx reply or an unreachable Slack logs `::warning::` (with the status code and Slack's reply, never the URL) and exits 0. Set `fail_on_error: 'true'` to fail the step instead. The POST times out after 30 s.
- **`key_steps`.** When `status` is not `success`, ` at <name>` of the first step whose `outcome` is `failure` or `cancelled` is appended to `{status_message}`:
  ```yaml
  key_steps: '[{"name":"Configure AWS","outcome":"${{ steps.aws.outcome }}"},{"name":"Terraform Apply","outcome":"${{ steps.apply.outcome }}"}]'
  ```
  Invalid JSON logs a warning and is ignored; the notification is still sent.
- **`text`.** Replaces the message. `notification_title`, `message_format` and `footer` are ignored; mentions still apply; placeholders are expanded; `notify_when` still applies.
- **`{pr}`, `{actor}`, `{commit_title}`** placeholders.

## Differences from upstream

Behaviour I matched on purpose, including quirks: `notify_when` is an exact match on the comma-separated list, while `mention_*_when` is a substring match on the raw string. So a `status` of `warning` (singular, which is not a GitHub `job.status` value) is not in the default `notify_when` and sends nothing; `warnings` does.

Differences:

- `{workflow_url}` is only looked up when a template uses it (upstream always calls the API). Like upstream it reads the first page of workflows only (30). With no `token` it calls the API anonymously instead of sending an empty token.
- Placeholders are replaced in a single pass. Upstream replaces them one after another, so a value that itself contains `{repo}` (say, a workflow named `Deploy {repo}`) would be expanded a second time there. Here it stays as written.
- Upstream does not wait for the POST and ignores the result. This waits for it (see the failure handling above).
- Upstream's own `NODE_ENV=test` shortcut for `{workflow_url}` is not reproduced (test-only).
- **Input whitespace.** Upstream trims every input (`getInput`). This trims only `status` and the comma-separated lists (`notify_when`, `mention_users`, `mention_groups`). `notification_title`, `message_format`, `footer`, `icon_*`, `token` and `text` keep their leading and trailing whitespace. YAML block scalars (`|`) end with a newline, so use `|-` if that matters.
- **`{pr}`, `{actor}` and `{commit_title}` expand.** Upstream does not know them and leaves them in the message as literal text. A message that contains one of these literally will change.
- **Empty message.** If the rendered message (`text`, or title, format and footer) is empty and there are no mentions, nothing is posted and a notice is logged. Upstream would post an empty message.
- `{commit_title}` comes from the event payload, so it is only set on `push` events. On `pull_request` it is empty.

## Tests

[`.github/workflows/test-notify-slack.yml`](../.github/workflows/test-notify-slack.yml) runs the action against a local fake webhook ([`test/listener.py`](test/listener.py)) and checks the captured payloads: unset webhook, default format, `notify_when`, custom format and mentions, `text`, `key_steps`, and the failure modes. No Slack secret is needed.
