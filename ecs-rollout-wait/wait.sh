#!/usr/bin/env bash
# ecs-rollout-wait: watch an ECS rolling deployment until it completes, fails,
# rolls back, or times out. Read-only: never deploys, never rolls back.
#
# Inputs come from the environment (set by action.yml, or by hand to test):
#   CLUSTER, SERVICE, TASK_DEFINITION, TIMEOUT, INTERVAL, REGION (optional)
# Outputs are appended to $GITHUB_OUTPUT: result, deployment-id, elapsed.
set -euo pipefail

CLUSTER="${CLUSTER:-}"
SERVICE="${SERVICE:-}"
TASK_DEFINITION="${TASK_DEFINITION:-}"
TIMEOUT="${TIMEOUT:-300}"
INTERVAL="${INTERVAL:-10}"
REGION="${REGION:-}"
OUTPUT_FILE="${GITHUB_OUTPUT:-/dev/null}"

WORK_DIR="$(mktemp -d)"
trap 'rm -rf "$WORK_DIR"' EXIT

START_TIME="$(date +%s)"
DEPLOYMENT_ID=""
LAST_STATE="no successful poll yet"

elapsed_seconds() {
  echo $(( $(date +%s) - START_TIME ))
}

# ---- AWS call wrapper ------------------------------------------------------
# aws_ecs <label> <ecs subcommand and args...>
# On success: returns 0, JSON in $AWS_OUT.
# On failure: returns 1, $AWS_KIND is one of throttle|denied|notfound|
# credentials|unsupported|other, and $AWS_ERR holds the AWS CLI stderr.
# Throttling and connection errors are retried (3 attempts in total).
AWS_OUT=""
AWS_ERR=""
AWS_KIND=""

classify_aws_error() {
  local text="$1"
  if grep -qiE 'Throttling|Rate exceeded|RequestLimitExceeded|TooManyRequests' <<<"$text"; then
    AWS_KIND="throttle"
  elif grep -qiE 'Could not connect to the endpoint|Connection reset|Read timeout|Connect timeout' <<<"$text"; then
    AWS_KIND="throttle"   # transient network trouble: treated like throttling (retry)
  elif grep -qiE 'AccessDenied|not authorized|UnauthorizedOperation' <<<"$text"; then
    AWS_KIND="denied"
  elif grep -qiE 'ClusterNotFound|ServiceNotFound|ServiceNotActive' <<<"$text"; then
    AWS_KIND="notfound"
  elif grep -qiE 'Unable to locate credentials|ExpiredToken|InvalidClientTokenId|security token' <<<"$text"; then
    AWS_KIND="credentials"
  elif grep -qiE 'Invalid choice|invalid choice|Unknown options' <<<"$text"; then
    AWS_KIND="unsupported"
  else
    AWS_KIND="other"
  fi
}

aws_ecs() {
  local label="$1"
  shift
  local attempt=1
  local max_attempts=3
  local region_args=()
  if [[ -n "$REGION" ]]; then
    region_args=(--region "$REGION")
  fi

  while true; do
    if AWS_OUT="$(aws ecs "$@" --output json ${region_args[@]+"${region_args[@]}"} 2>"$WORK_DIR/aws-stderr")"; then
      return 0
    fi
    # one line, so it fits in a ::warning:: / ::error:: annotation
    AWS_ERR="$(tr '\n' ' ' < "$WORK_DIR/aws-stderr" | sed 's/  */ /g; s/^ //; s/ $//')"
    classify_aws_error "$AWS_ERR"
    if [[ "$AWS_KIND" == "throttle" && "$attempt" -lt "$max_attempts" ]]; then
      echo "::warning::${label}: throttled/transient error (attempt ${attempt}/${max_attempts}), retrying in $((attempt * 2))s: ${AWS_ERR}"
      sleep $((attempt * 2))
      attempt=$((attempt + 1))
      continue
    fi
    return 1
  done
}

# Print a clear ::error:: for a failed aws call and exit. Used for calls the
# action cannot work without (describe-services).
die_aws() {
  local label="$1"
  local hint=""
  case "$AWS_KIND" in
    denied) hint=" The caller's AWS role lacks permission for this call; see the IAM section of ecs-rollout-wait/README.md." ;;
    notfound) hint=" Check the cluster and service inputs, and the region." ;;
    credentials) hint=" No usable AWS credentials; run aws-actions/configure-aws-credentials before this action." ;;
    throttle) hint=" Still failing after 3 attempts." ;;
  esac
  echo "::error::${label} failed (${AWS_KIND}).${hint} AWS CLI said: ${AWS_ERR}"
  write_outputs "" "$(elapsed_seconds)"
  exit 1
}

write_outputs() {
  local result="$1"
  local elapsed="$2"
  {
    echo "result=${result}"
    echo "deployment-id=${DEPLOYMENT_ID}"
    echo "elapsed=${elapsed}"
  } >> "$OUTPUT_FILE"
}

# ---- 1. Validate inputs ----------------------------------------------------
echo "Step 1/3: validating inputs"

if [[ -z "$CLUSTER" || -z "$SERVICE" || -z "$TASK_DEFINITION" ]]; then
  echo "::error::cluster, service and task-definition are all required."
  exit 1
fi
# Names or ARNs; must not start with '-' so they can never be read as CLI options.
name_regex='^[A-Za-z0-9_:/.][A-Za-z0-9_:/.-]*$'
if [[ ! "$CLUSTER" =~ $name_regex ]]; then
  echo "::error::Invalid cluster '${CLUSTER}'. Expected a cluster name or ARN."
  exit 1
fi
if [[ ! "$SERVICE" =~ $name_regex ]]; then
  echo "::error::Invalid service '${SERVICE}'. Expected a service name or ARN."
  exit 1
fi

# arn:aws(-cn|-us-gov|...):ecs:<region>:<12-digit account>:task-definition/<family>:<revision>
td_regex='^arn:aws(-[a-z]+)*:ecs:([a-z0-9-]+):[0-9]{12}:task-definition/[A-Za-z0-9_-]+:[0-9]+$'
if [[ ! "$TASK_DEFINITION" =~ $td_regex ]]; then
  echo "::error::Invalid task-definition '${TASK_DEFINITION}'. Expected the full ARN including the revision, e.g. arn:aws:ecs:<region>:<account>:task-definition/<family>:<revision> (terraform output -raw ...)."
  exit 1
fi
arn_region="${BASH_REMATCH[2]}"

if [[ ! "$TIMEOUT" =~ ^[1-9][0-9]*$ ]]; then
  echo "::error::Invalid timeout '${TIMEOUT}'. Expected a positive integer (seconds)."
  exit 1
fi
if [[ ! "$INTERVAL" =~ ^[1-9][0-9]*$ ]]; then
  echo "::error::Invalid interval '${INTERVAL}'. Expected a positive integer (seconds)."
  exit 1
fi
if [[ -n "$REGION" && "$REGION" != "$arn_region" ]]; then
  echo "::error::region input '${REGION}' does not match the region in task-definition ARN '${arn_region}'. The deployment would never be found."
  exit 1
fi

echo "cluster: ${CLUSTER}"
echo "service: ${SERVICE}"
echo "task definition: ${TASK_DEFINITION}"
echo "timeout: ${TIMEOUT}s, interval: ${INTERVAL}s, region: ${REGION:-<AWS CLI default>}"

# ---- Diagnostics (printed on any non-success result) ------------------------

# Why did tasks of our task definition stop? Up to 5 most recent.
print_stopped_tasks() {
  echo "--- Recently STOPPED tasks for this task definition (newest first, max 5) ---"
  if ! aws_ecs "ecs list-tasks" list-tasks --cluster "$CLUSTER" --service-name "$SERVICE" --desired-status STOPPED; then
    echo "::warning::ecs list-tasks failed (${AWS_KIND}), cannot show stopped tasks: ${AWS_ERR}"
    return 0
  fi
  local task_arns=()
  while IFS= read -r arn; do
    task_arns+=("$arn")
  done < <(jq -r '.taskArns[:100][]' <<<"$AWS_OUT")
  if [[ ${#task_arns[@]} -eq 0 ]]; then
    echo "(no stopped tasks listed for service ${SERVICE})"
    return 0
  fi
  if ! aws_ecs "ecs describe-tasks" describe-tasks --cluster "$CLUSTER" --tasks "${task_arns[@]}"; then
    echo "::warning::ecs describe-tasks failed (${AWS_KIND}), cannot show stopped tasks: ${AWS_ERR}"
    return 0
  fi
  local lines
  lines="$(jq -r --arg td "$TASK_DEFINITION" '
    [.tasks[] | select(.taskDefinitionArn == $td)]
    | sort_by(.stoppedAt) | reverse | .[:5][]
    | "task \(.taskArn | split("/") | last)  stoppedAt=\(.stoppedAt // "-")  stopCode=\(.stopCode // "-")\n  stoppedReason: \(.stoppedReason // "-")"
      + ([.containers[]? | "\n  container \(.name): reason=\(.reason // "-") exitCode=\(.exitCode // "-") lastStatus=\(.lastStatus // "-")"] | join(""))
  ' <<<"$AWS_OUT")"
  if [[ -z "$lines" ]]; then
    echo "(none of the ${#task_arns[@]} stopped tasks belong to ${TASK_DEFINITION})"
  else
    echo "$lines"
  fi
}

# Last 10 service events from the last describe-services response (newest first).
print_service_events() {
  echo "--- Last 10 service events (newest first) ---"
  if [[ ! -s "$WORK_DIR/last-services.json" ]]; then
    echo "(no describe-services response was received)"
    return 0
  fi
  jq -r '.services[0].events[:10][] | "\(.createdAt)  \(.message)"' "$WORK_DIR/last-services.json"
}

# Ask the ECS service-deployments API what it says about our rollout.
# Optional: needs a recent AWS CLI and ecs:ListServiceDeployments +
# ecs:DescribeServiceRevisions. On any problem, warn and carry on.
print_service_deployment_evidence() {
  echo "--- ECS service-deployments API (rollback evidence) ---"
  if ! aws_ecs "ecs list-service-deployments" list-service-deployments \
    --cluster "$CLUSTER" --service "$SERVICE" \
    --status ROLLBACK_REQUESTED ROLLBACK_IN_PROGRESS ROLLBACK_SUCCESSFUL ROLLBACK_FAILED \
    --max-results 5; then
    case "$AWS_KIND" in
      unsupported) echo "::warning::this AWS CLI has no 'ecs list-service-deployments'; falling back to describe-services evidence only." ;;
      denied) echo "::warning::ecs list-service-deployments: AccessDenied; falling back to describe-services evidence only. (${AWS_ERR})" ;;
      *) echo "::warning::ecs list-service-deployments failed (${AWS_KIND}); falling back to describe-services evidence only. (${AWS_ERR})" ;;
    esac
    return 0
  fi
  local rollback_list="$AWS_OUT"
  local count
  count="$(jq '.serviceDeployments | length' <<<"$rollback_list")"
  if [[ "$count" -eq 0 ]]; then
    echo "no service deployment in a ROLLBACK_* state for ${SERVICE}"
    return 0
  fi

  # Map each rollback-state deployment to its task definition, to find ours.
  local revision_arns=()
  while IFS= read -r arn; do
    revision_arns+=("$arn")
  done < <(jq -r '.serviceDeployments | sort_by(.createdAt) | reverse | .[].targetServiceRevisionArn' <<<"$rollback_list")

  if ! aws_ecs "ecs describe-service-revisions" describe-service-revisions --service-revision-arns "${revision_arns[@]}"; then
    echo "::warning::ecs describe-service-revisions failed (${AWS_KIND}); cannot match rollbacks to ${TASK_DEFINITION}. (${AWS_ERR})"
    echo "newest ROLLBACK_* deployment (NOT confirmed to be ours):"
    jq -r '.serviceDeployments | sort_by(.createdAt) | reverse | .[0]
      | "  \(.serviceDeploymentArn | split("/") | last) status=\(.status) reason=\(.statusReason // "-")"' <<<"$rollback_list"
    return 0
  fi
  local ours_revision
  ours_revision="$(jq -r --arg td "$TASK_DEFINITION" '[.serviceRevisions[] | select(.taskDefinition == $td)] | first | .serviceRevisionArn // empty' <<<"$AWS_OUT")"
  if [[ -z "$ours_revision" ]]; then
    echo "no ROLLBACK_* deployment targets ${TASK_DEFINITION} (the rollbacks listed belong to other revisions)"
    return 0
  fi
  echo "service deployment for ${TASK_DEFINITION} (confirmed by task definition):"
  jq -r --arg rev "$ours_revision" '.serviceDeployments[] | select(.targetServiceRevisionArn == $rev)
    | "  \(.serviceDeploymentArn | split("/") | last) status=\(.status) reason=\(.statusReason // "-")"' <<<"$rollback_list"
}

print_diagnostics() {
  echo "::group::Diagnostics"
  print_service_deployment_evidence
  print_stopped_tasks
  print_service_events
  echo "::endgroup::"
}

# finish <result> <message>: record outputs, print diagnostics, exit non-zero.
fail_with() {
  local result="$1"
  local message="$2"
  local elapsed
  elapsed="$(elapsed_seconds)"
  write_outputs "$result" "$elapsed"
  echo "Step 3/3: result"
  echo "::error::${message} (last observed: ${LAST_STATE})"
  print_diagnostics
  exit 1
}

# ---- 2. Poll ---------------------------------------------------------------
echo "Step 2/3: watching the rollout"

seen_ours=0
poll_count=0
warned_no_rollout_state=0

while true; do
  poll_count=$((poll_count + 1))
  elapsed="$(elapsed_seconds)"

  if ! aws_ecs "ecs describe-services" describe-services --cluster "$CLUSTER" --services "$SERVICE"; then
    die_aws "ecs describe-services (cluster=${CLUSTER}, service=${SERVICE})"
  fi
  services_json="$AWS_OUT"

  service_count="$(jq '.services | length' <<<"$services_json")"
  if [[ "$service_count" -eq 0 ]]; then
    failure_text="$(jq -r '[.failures[]? | "\(.reason // "unknown") (\(.arn // "-"))"] | join("; ")' <<<"$services_json")"
    AWS_ERR="no service returned. failures: ${failure_text:-none reported}"
    AWS_KIND="notfound"
    die_aws "ecs describe-services (cluster=${CLUSTER}, service=${SERVICE})"
  fi
  printf '%s\n' "$services_json" > "$WORK_DIR/last-services.json"

  # Our deployment: exact taskDefinition match.
  our_json="$(jq -c --arg td "$TASK_DEFINITION" '[.services[0].deployments[]? | select(.taskDefinition == $td)] | first // empty' <<<"$services_json")"
  # Other deployments that are still PRIMARY/ACTIVE (INACTIVE ones are finished).
  others="$(jq --arg td "$TASK_DEFINITION" '[.services[0].deployments[]? | select(.taskDefinition != $td and .status != "INACTIVE")] | length' <<<"$services_json")"
  primary_td="$(jq -r '[.services[0].deployments[]? | select(.status == "PRIMARY")] | first | .taskDefinition // "none"' <<<"$services_json")"

  if [[ -z "$our_json" ]]; then
    LAST_STATE="no deployment for ${TASK_DEFINITION} yet (PRIMARY is ${primary_td##*/})"
    if [[ "$seen_ours" -eq 1 ]]; then
      echo "[${elapsed}s] deployment ${DEPLOYMENT_ID} is gone; PRIMARY is now ${primary_td##*/}"
      fail_with "rolled_back" "Deployment ${DEPLOYMENT_ID} (${TASK_DEFINITION}) disappeared from the service after it was seen: ECS rolled back"
    fi
    echo "[${elapsed}s] no deployment for ${TASK_DEFINITION} yet (PRIMARY is ${primary_td##*/})"
  else
    seen_ours=1
    DEPLOYMENT_ID="$(jq -r '.id' <<<"$our_json")"
    status="$(jq -r '.status // "-"' <<<"$our_json")"
    rollout="$(jq -r '.rolloutState // "-"' <<<"$our_json")"
    rollout_reason="$(jq -r '.rolloutStateReason // "-"' <<<"$our_json")"
    running="$(jq -r '.runningCount // 0' <<<"$our_json")"
    pending="$(jq -r '.pendingCount // 0' <<<"$our_json")"
    desired="$(jq -r '.desiredCount // 0' <<<"$our_json")"
    failed_tasks="$(jq -r '.failedTasks // 0' <<<"$our_json")"

    LAST_STATE="deployment=${DEPLOYMENT_ID} status=${status} rollout=${rollout} running=${running} pending=${pending} desired=${desired} failedTasks=${failed_tasks} others_draining=${others}"
    echo "[${elapsed}s] ${LAST_STATE}"

    if [[ "$rollout" == "-" && "$warned_no_rollout_state" -eq 0 ]]; then
      echo "::warning::deployment has no rolloutState. ECS only reports it for the rolling-update (ECS) deployment controller; this action cannot succeed without it and will time out."
      warned_no_rollout_state=1
    fi

    # Rollback / supersede: a different task definition is now PRIMARY.
    if [[ "$primary_td" != "$TASK_DEFINITION" ]]; then
      echo "PRIMARY is now ${primary_td}, not ours (status=${status} rollout=${rollout} reason=${rollout_reason})"
      fail_with "rolled_back" "Deployment ${DEPLOYMENT_ID} (${TASK_DEFINITION}) is no longer PRIMARY; ${primary_td##*/} is. ECS rolled back (or another deploy superseded it)"
    fi

    if [[ "$rollout" == "FAILED" ]]; then
      echo "rolloutStateReason: ${rollout_reason}"
      fail_with "failed" "ECS rollout FAILED for ${TASK_DEFINITION} (reason: ${rollout_reason}). With the circuit breaker on, ECS now rolls back to the previous task definition"
    fi

    # Success: PRIMARY + COMPLETED + nothing else left (old tasks drained).
    if [[ "$status" == "PRIMARY" && "$rollout" == "COMPLETED" && "$others" -eq 0 ]]; then
      if [[ "$poll_count" -eq 1 ]]; then
        echo "deployment was already COMPLETED on the first poll (apply changed nothing, or the rollout finished before this step)"
      fi
      elapsed="$(elapsed_seconds)"
      write_outputs "completed" "$elapsed"
      echo "Step 3/3: result"
      echo "ECS rollout completed: ${TASK_DEFINITION} is PRIMARY and COMPLETED, no old deployments remain (${elapsed}s)"
      exit 0
    fi
  fi

  if [[ "$elapsed" -ge "$TIMEOUT" ]]; then
    fail_with "timeout" "Timed out after ${TIMEOUT}s waiting for ${TASK_DEFINITION} to roll out"
  fi
  remaining=$((TIMEOUT - elapsed))
  sleep_for="$INTERVAL"
  if [[ "$remaining" -lt "$sleep_for" ]]; then
    sleep_for="$remaining"
  fi
  sleep "$sleep_for"
done
