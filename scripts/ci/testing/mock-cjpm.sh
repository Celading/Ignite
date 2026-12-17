#!/usr/bin/env bash
set -uo pipefail

if [[ "${1:-}" == "--version" ]]; then
  echo "mock-cjpm 1.0"
  exit 0
fi

kind="unknown"
filter=""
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
  previous=""
  for arg in "$@"; do
    if [[ "${previous}" == "--filter" ]]; then
      filter="${arg}"
      break
    fi
    previous="${arg}"
  done
fi

echo "mock-cjpm kind=${kind} filter=${filter:-none} args=$*"
if [[ "${IGNITE_TEST_MOCK_FAIL_KIND:-}" == "${kind}" ]]; then
  echo "MOCK_FIRST_FAILURE_SENTINEL kind=${kind}" >&2
  exit "${IGNITE_TEST_MOCK_EXIT_CODE:-23}"
fi
if [[ -n "${IGNITE_TEST_MOCK_FAIL_FILTER:-}" && "${IGNITE_TEST_MOCK_FAIL_FILTER}" == "${filter}" ]]; then
  echo "MOCK_TIER2_FIRST_FAILURE_SENTINEL filter=${filter}" >&2
  exit "${IGNITE_TEST_MOCK_EXIT_CODE:-23}"
fi

exit 0
