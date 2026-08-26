#!/usr/bin/env bash
set -uo pipefail

if [[ "${1:-}" == "--version" ]]; then
  echo "mock-cjpm 1.0"
  exit 0
fi

kind="unknown"
if [[ "${1:-}" == "build" ]]; then
  kind="build"
elif [[ "${1:-}" == "test" ]]; then
  kind="tests"
  for arg in "$@"; do
    if [[ "${arg}" == "--no-run" ]]; then
      kind="test-compile"
      break
    fi
  done
fi

echo "mock-cjpm kind=${kind} args=$*"
if [[ "${IGNITE_TEST_MOCK_FAIL_KIND:-}" == "${kind}" ]]; then
  echo "MOCK_FIRST_FAILURE_SENTINEL kind=${kind}" >&2
  exit "${IGNITE_TEST_MOCK_EXIT_CODE:-23}"
fi

exit 0
