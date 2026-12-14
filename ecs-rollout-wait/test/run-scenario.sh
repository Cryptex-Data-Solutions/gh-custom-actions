#!/usr/bin/env bash
# Run wait.sh against one fixture scenario with the fake aws shim, outside
# GitHub Actions. Usage: test/run-scenario.sh <scenario-name> [timeout] [interval]
# Prints the log, then checks exit status and the result output against the
# scenario's `expect` file. Never calls real AWS.
set -euo pipefail

scenario="${1:?usage: run-scenario.sh <scenario-name> [timeout] [interval]}"
test_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
fixtures="${test_dir}/fixtures/${scenario}"
if [[ ! -d "$fixtures" ]]; then
  echo "unknown scenario '${scenario}' (no ${fixtures})" >&2
  exit 2
fi

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

export PATH="${test_dir}/bin:${PATH}"
export FAKE_AWS_FIXTURES="$fixtures"
export FAKE_AWS_STATE="${work}/state"
export GITHUB_OUTPUT="${work}/output"
: > "$GITHUB_OUTPUT"

export CLUSTER="example-cluster"
export SERVICE="example-service"
export TASK_DEFINITION="arn:aws:ecs:us-east-1:111111111111:task-definition/example-app:42"
export TIMEOUT="${2:-6}"
export INTERVAL="${3:-1}"
export REGION=""

status=0
bash "${test_dir}/../wait.sh" || status=$?

result="$(sed -n 's/^result=//p' "$GITHUB_OUTPUT" | tail -n 1)"
# shellcheck source=/dev/null
source "${fixtures}/expect"
echo "-----"
echo "scenario=${scenario} exit=${status} result='${result}' (expected outcome=${EXPECT_OUTCOME} result='${EXPECT_RESULT}')"

if [[ "$EXPECT_OUTCOME" == "success" && "$status" -ne 0 ]] || [[ "$EXPECT_OUTCOME" == "failure" && "$status" -eq 0 ]]; then
  echo "FAIL: unexpected exit status" >&2
  exit 1
fi
if [[ "$result" != "$EXPECT_RESULT" ]]; then
  echo "FAIL: unexpected result" >&2
  exit 1
fi
echo "PASS"
