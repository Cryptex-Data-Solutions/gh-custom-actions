# ecs-rollout-wait

A reusable composite action that **watches an ECS rolling deployment after `terraform apply`** until it completes, fails, rolls back or times out. It is read-only: it never runs Terraform, never starts a deploy and never rolls back. The ECS deployment circuit breaker does the rollback; this action reports what happened, with the reasons, so a failed deploy can be diagnosed from the workflow log without the AWS console.

Bash only (`aws` CLI and `jq`, both on GitHub-hosted runners). The logic is in [`wait.sh`](wait.sh) and can be run outside Actions.

## Usage

Put it right after the step that applies Terraform. The caller authenticates to AWS first (for example `aws-actions/configure-aws-credentials` with OIDC); the action never handles credentials.

```yaml
- uses: aws-actions/configure-aws-credentials@<sha>
  with:
    role-to-assume: <your role>
    aws-region: <region>

- name: Terraform apply
  run: terraform apply -auto-approve

- id: tf
  run: echo "task_def=$(terraform output -raw task_definition_arn)" >> "$GITHUB_OUTPUT"

- uses: Cryptex-Data-Solutions/gh-custom-actions/ecs-rollout-wait@v1
  with:
    cluster: my-cluster
    service: my-service
    task-definition: ${{ steps.tf.outputs.task_def }}
    timeout: 300

# optional: confirm the new version is actually serving
- uses: Cryptex-Data-Solutions/gh-custom-actions/deploy-version-poll@v1
  with:
    url: https://service.example.com/version
    check_value: version
    expected_version: ${{ steps.release.outputs.version }}
```

## Inputs
| Input | Required | Default | Description |
|---|---|---|---|
| `cluster` | yes | | ECS cluster name or ARN |
| `service` | yes | | ECS service name or ARN |
| `task-definition` | yes | | full task definition ARN **including the revision**, `arn:aws:ecs:<region>:<account>:task-definition/<family>:<revision>` (partitions such as `aws-cn` and `aws-us-gov` are accepted). Typically `terraform output -raw ...` |
| `timeout` | no | `300` | seconds before failing with `result=timeout`; positive integer |
| `interval` | no | `10` | seconds between polls; positive integer |
| `region` | no | AWS CLI default | AWS region. If set it must match the region in the task definition ARN |

## Outputs
| Output | Description |
|---|---|
| `result` | `completed`, `failed`, `rolled_back` or `timeout`. Empty if an AWS call failed (AccessDenied, not found, ...) or the inputs were invalid; the step fails with an `::error::` in those cases |
| `deployment-id` | the ECS deployment id (`ecs-svc/...`) for the given task definition, if it was seen |
| `elapsed` | seconds elapsed |

## How it decides
Each poll calls `aws ecs describe-services` and finds the deployment whose `taskDefinition` equals the input ARN exactly. One log line per poll shows elapsed time, deployment id, status, rolloutState, running/pending/desired, failedTasks and how many other (old) deployments are still draining.

| Situation | Result |
|---|---|
| Our deployment is `PRIMARY`, `rolloutState` is `COMPLETED`, **and no other `PRIMARY`/`ACTIVE` deployment remains** | `completed` (step passes) |
| Our deployment's `rolloutState` is `FAILED` | `failed`, the `rolloutStateReason` is printed |
| After we have seen our deployment: it disappears, or a different task definition becomes `PRIMARY` | `rolled_back` |
| `timeout` seconds pass without any of the above | `timeout`, with the last observed state |

Details:
- **Success is deliberately conservative.** `COMPLETED` alone means the new tasks reached steady state, but the old tasks may still be draining and the old deployment is still `ACTIVE`. The action waits until the old deployment is gone, so the next step (for example `deploy-version-poll`) cannot hit an old task. Deployments in `INACTIVE` state do not count as draining.
- **Deployment not found yet** (ECS has not registered it right after apply): keeps polling with `no deployment for <arn> yet`. The timeout covers this. The rollback rule only applies once our deployment has been seen.
- **Unchanged apply** (Terraform changed nothing, so the revision is already `PRIMARY` and `COMPLETED` with nothing else running): passes on the first poll.
- **Rollback confirmation.** On `failed` and `rolled_back` the action also calls the ECS service-deployments API (`list-service-deployments --status ROLLBACK_*`, then `describe-service-revisions` to match the deployment to your task definition) and prints its status (`ROLLBACK_IN_PROGRESS`, `ROLLBACK_SUCCESSFUL`, `ROLLBACK_FAILED`) and reason. This is evidence only and never changes `result`. If the runner's AWS CLI lacks the subcommands, or the role lacks the permissions, it logs a warning and falls back to the `describe-services` evidence.
- `rolled_back` also covers "another deployment superseded ours" (a concurrent apply). The log says which task definition is `PRIMARY` now.

## Diagnostics on any non-success result
- the service-deployments evidence above;
- up to 5 recently `STOPPED` tasks for your task definition (`list-tasks --desired-status STOPPED`, `describe-tasks`): stopped time, `stopCode`, `stoppedReason`, and each container's name, `reason` and `exitCode`;
- the last 10 service events (newest first).

## AWS errors
Throttling and transient connection errors are retried (3 attempts, 2s then 4s). AccessDenied, expired credentials and cluster/service not found fail immediately with an `::error::` naming the failing call. Failures of the optional diagnostic calls only produce warnings.

## Assumptions
- **The deployment circuit breaker is ON with rollback** on the service (`deployment_circuit_breaker { enable = true, rollback = true }`). Without it a bad deploy never reaches `FAILED`; the action then runs until `timeout`.
- **Keep `wait_for_steady_state` off** in `aws_ecs_service`. This action replaces it, fails faster, and explains why. Terraform's wait only reports a timeout and runs without reasons.
- The service uses the rolling-update (`ECS`) deployment controller. ECS only reports `rolloutState` for that controller, so CodeDeploy-managed or external services are not supported (the action warns and times out).

## Required IAM permissions
Minimal policy for the caller's role. These are read-only actions.
```json
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Effect": "Allow",
      "Action": [
        "ecs:DescribeServices",
        "ecs:ListTasks",
        "ecs:DescribeTasks",
        "ecs:ListServiceDeployments",
        "ecs:DescribeServiceRevisions"
      ],
      "Resource": "*"
    }
  ]
}
```
`ecs:DescribeServices` is required. `ListTasks` and `DescribeTasks` give the stop reasons; the two service-deployment actions give the rollback confirmation. Without those three the action still works and warns.

## Testing
`test/` holds a fake `aws` executable and canned scenarios; no real AWS is involved. Run one locally with `ecs-rollout-wait/test/run-scenario.sh rolled-back`. CI runs all of them through the action in `.github/workflows/test-ecs-rollout-wait.yml`.
