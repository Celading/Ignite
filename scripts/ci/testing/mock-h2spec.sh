#!/usr/bin/env bash
set -uo pipefail

if [[ "${1:-}" == "--version" ]]; then
  echo "Version: 2.6.0 (mock-h2spec)"
  exit 0
fi

junit=""
previous=""
for arg in "$@"; do
  if [[ "${previous}" == "-j" ]]; then
    junit="${arg}"
  fi
  previous="${arg}"
done

echo "mock-h2spec args=$*"
if [[ -n "${junit}" ]]; then
  printf '<testsuite tests="146" failures="0" skipped="1"/>\n' >"${junit}"
fi

if [[ "${IGNITE_TEST_MOCK_H2SPEC_FAIL:-0}" == "1" ]]; then
  echo "MOCK_H2SPEC_FIRST_FAILURE_SENTINEL section=http2/6.9.2/2" >&2
  exit "${IGNITE_TEST_MOCK_H2SPEC_EXIT_CODE:-37}"
fi

echo "146 tests, 145 passed, 1 skipped, 0 failed"
exit 0
