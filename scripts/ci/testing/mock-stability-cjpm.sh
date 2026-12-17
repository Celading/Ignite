#!/usr/bin/env bash
set -euo pipefail

args="$*"
if [[ "${args}" == *'test --no-run'* ]]; then
  if [[ "${IGNITE_STABILITY_MOCK_REQUIRE_PARALLEL_ONE:-0}" == 1 && " ${args} " != *' --parallel 1 '* ]]; then
    echo 'MOCK_STABILITY_FAILURE reason=parallel-one-missing' >&2
    exit 24
  fi
  if [[ -n "${IGNITE_STABILITY_MOCK_COMPILE_STARTED_FILE:-}" ]]; then
    printf '%s\n' "$$" >"${IGNITE_STABILITY_MOCK_COMPILE_STARTED_FILE}"
  fi
  child_pid=""
  cleanup_child() {
    if [[ -n "${child_pid}" ]]; then
      kill "${child_pid}" 2>/dev/null || true
      wait "${child_pid}" 2>/dev/null || true
    fi
  }
  trap cleanup_child EXIT TERM INT HUP
  if [[ -n "${IGNITE_STABILITY_MOCK_DESCENDANT_PID_FILE:-}" ]]; then
    sleep "${IGNITE_STABILITY_MOCK_DESCENDANT_SLEEP_SECONDS:-60}" &
    child_pid="$!"
    printf '%s\n' "${child_pid}" >"${IGNITE_STABILITY_MOCK_DESCENDANT_PID_FILE}"
  fi
  sleep "${IGNITE_STABILITY_MOCK_COMPILE_SLEEP_SECONDS:-0}"
  if [[ "${IGNITE_STABILITY_MOCK_FAIL_COMPILE:-0}" == "1" ]]; then
    echo 'MOCK_STABILITY_FAILURE stage=test-compile' >&2
    exit "${IGNITE_STABILITY_MOCK_EXIT_CODE:-23}"
  fi
  echo 'MOCK_STABILITY_PASS stage=test-compile'
  exit 0
fi

if [[ "${args}" == *'testRepeatedConnectionChurnSettlesEverySocketTurn'* ]]; then
  stage="native-h2-connection-churn"
  marker='testRepeatedConnectionChurnSettlesEverySocketTurn'
else
  stage="client-fault-baseline"
  marker='ClientFaultBaselineTestSuite'
fi

if [[ "${IGNITE_STABILITY_MOCK_FAIL_STAGE:-}" == "${stage}" ]]; then
  echo "MOCK_STABILITY_FAILURE stage=${stage}" >&2
  exit "${IGNITE_STABILITY_MOCK_EXIT_CODE:-31}"
fi

echo "[ PASSED ] CASE: ${marker}"
