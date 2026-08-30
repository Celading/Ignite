#!/usr/bin/env bash
set -euo pipefail

args="$*"
if [[ "${args}" == *'test --no-run'* ]]; then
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
