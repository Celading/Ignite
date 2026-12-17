#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
RUNNER="${ROOT}/scripts/ci/run-tiered-tests.sh"
MOCK_CJPM="${ROOT}/scripts/ci/testing/mock-cjpm.sh"
MOCK_H2SPEC="${ROOT}/scripts/ci/testing/mock-h2spec.sh"
H2SPEC_READY_PROBE="${ROOT}/scripts/ci/wait-h2spec-server-ready.sh"
SELFTEST_TMP_ROOT="${TMPDIR:-/tmp}"
SELFTEST_TMP_ROOT="${SELFTEST_TMP_ROOT%/}"
SELFTEST_ROOT="$(mktemp -d "${SELFTEST_TMP_ROOT}/ignite-tiered-runner-selftest.XXXXXX")"

cleanup() {
  if [[ "${SELFTEST_ROOT}" == "${SELFTEST_TMP_ROOT}"/ignite-tiered-runner-selftest.* ]]; then
    rm -rf "${SELFTEST_ROOT}"
  fi
}
trap cleanup EXIT INT TERM

READY_FILE="${SELFTEST_ROOT}/server.ready"
printf 'bound on 127.0.0.1:18444\n' >"${READY_FILE}"
"${H2SPEC_READY_PROBE}" "$$" "${READY_FILE}" 18444 1

MISSING_READY_FILE="${SELFTEST_ROOT}/missing-server.ready"
: >"${MISSING_READY_FILE}"
set +e
"${H2SPEC_READY_PROBE}" "$$" "${MISSING_READY_FILE}" 18444 1 >/dev/null 2>&1
missing_ready_exit="$?"
set -e
[[ "${missing_ready_exit}" -eq 1 ]]

grep -q '^HOST="${IGNITE_H2SPEC_HOST:-localhost}"$' "${ROOT}/manual/samples/h2wire/h2spec_smoke.sh"
grep -q 'IGNITE_SAMPLE_COMPILE_ONLY=1' "${ROOT}/manual/samples/h2wire/h2spec_smoke.sh"
grep -q 'IGNITE_SAMPLE_RUN_PREBUILT=1' "${ROOT}/manual/samples/h2wire/h2spec_smoke.sh"
grep -q 'IGNITE_H2_READY_FILE="${SERVER_READY_FILE}"' "${ROOT}/manual/samples/h2wire/h2spec_smoke.sh"
grep -q 'registerReadyFileHook(app)' "${ROOT}/manual/samples/h2wire/main.cj"
grep -q 'RUN_PREBUILT="${IGNITE_SAMPLE_RUN_PREBUILT:-0}"' \
  "${ROOT}/manual/samples/_shared/run_server_sample.sh"
if grep -E 'curl .*--http2.*READY|if curl -k --http2' "${ROOT}/manual/samples/h2wire/h2spec_smoke.sh" >/dev/null; then
  echo "[tiered-tests-selftest] destructive curl readiness probe returned" >&2
  exit 1
fi

FAIL_DIR="${SELFTEST_ROOT}/failure"
set +e
IGNITE_TEST_CJPM_BIN="${MOCK_CJPM}" \
IGNITE_TEST_MOCK_FAIL_KIND="test-compile" \
IGNITE_TEST_MOCK_EXIT_CODE="23" \
  "${RUNNER}" --tier 0 --continue-after-failure --output-dir "${FAIL_DIR}"
failure_exit="$?"
set -e

[[ "${failure_exit}" -eq 1 ]]
[[ -f "${FAIL_DIR}/FAILED" ]]
[[ ! -e "${FAIL_DIR}/COMPLETE" ]]
[[ -f "${FAIL_DIR}/first-failure/raw.log" ]]
[[ -f "${FAIL_DIR}/first-failure/environment.txt" ]]
grep -q '^stage=tier0-test-compile$' "${FAIL_DIR}/first-failure/metadata.txt"
grep -q '^exit_code=23$' "${FAIL_DIR}/first-failure/metadata.txt"
grep -q 'MOCK_FIRST_FAILURE_SENTINEL kind=test-compile' "${FAIL_DIR}/first-failure/raw.log"

SUCCESS_DIR="${SELFTEST_ROOT}/success"
IGNITE_TEST_CJPM_BIN="${MOCK_CJPM}" \
  "${RUNNER}" --tier all --attempts 2 --output-dir "${SUCCESS_DIR}"

[[ -f "${SUCCESS_DIR}/COMPLETE" ]]
[[ ! -e "${SUCCESS_DIR}/FAILED" ]]
[[ ! -e "${SUCCESS_DIR}/first-failure" ]]
[[ "$(find "${SUCCESS_DIR}/targets" -mindepth 1 -maxdepth 1 -type d | wc -l | tr -d ' ')" -eq 6 ]]
[[ "$(tail -n +2 "${SUCCESS_DIR}/summary.tsv" | wc -l | tr -d ' ')" -eq 6 ]]
grep -q '^first_failure=none$' "${SUCCESS_DIR}/result.txt"

TIER2_FAILURE_DIR="${SELFTEST_ROOT}/tier2-failure"
set +e
IGNITE_TEST_CJPM_BIN="${MOCK_CJPM}" \
IGNITE_TEST_MOCK_FAIL_FILTER="NativeH2RestClientTestSuite" \
IGNITE_TEST_MOCK_EXIT_CODE="29" \
  "${RUNNER}" --tier 2 --output-dir "${TIER2_FAILURE_DIR}"
tier2_failure_exit="$?"
set -e

[[ "${tier2_failure_exit}" -eq 1 ]]
[[ -f "${TIER2_FAILURE_DIR}/FAILED" ]]
[[ "$(tail -n +2 "${TIER2_FAILURE_DIR}/attempts/tier2-socket-wire-1/socket-wire/summary.tsv" | wc -l | tr -d ' ')" -eq 6 ]]
grep -q '^stage=tier2-socket-wire$' "${TIER2_FAILURE_DIR}/first-failure/metadata.txt"
grep -q '^suite=NativeH2RestClientTestSuite$' "${TIER2_FAILURE_DIR}/attempts/tier2-socket-wire-1/socket-wire/first-failure/metadata.txt"
grep -q '^exit_code=29$' "${TIER2_FAILURE_DIR}/attempts/tier2-socket-wire-1/socket-wire/first-failure/metadata.txt"
grep -q 'MOCK_TIER2_FIRST_FAILURE_SENTINEL filter=NativeH2RestClientTestSuite' \
  "${TIER2_FAILURE_DIR}/attempts/tier2-socket-wire-1/socket-wire/first-failure/raw.log"

TIER2_SUCCESS_DIR="${SELFTEST_ROOT}/tier2-success"
IGNITE_TEST_CJPM_BIN="${MOCK_CJPM}" \
  "${RUNNER}" --tier 2 --attempts 2 --output-dir "${TIER2_SUCCESS_DIR}"

[[ -f "${TIER2_SUCCESS_DIR}/COMPLETE" ]]
[[ ! -e "${TIER2_SUCCESS_DIR}/first-failure" ]]
[[ "$(find "${TIER2_SUCCESS_DIR}/targets" -mindepth 1 -maxdepth 1 -type d | wc -l | tr -d ' ')" -eq 2 ]]
[[ "$(tail -n +2 "${TIER2_SUCCESS_DIR}/summary.tsv" | wc -l | tr -d ' ')" -eq 2 ]]
for attempt in 1 2; do
  socket_wire_dir="${TIER2_SUCCESS_DIR}/attempts/tier2-socket-wire-${attempt}/socket-wire"
  [[ -f "${socket_wire_dir}/COMPLETE" ]]
  [[ "$(tail -n +2 "${socket_wire_dir}/summary.tsv" | wc -l | tr -d ' ')" -eq 6 ]]
done

TIER3_SUCCESS_DIR="${SELFTEST_ROOT}/tier3-success"
IGNITE_TEST_H2SPEC_BIN="${MOCK_H2SPEC}" \
IGNITE_H2SPEC_SKIP_GUARD=1 \
IGNITE_H2SPEC_SKIP_SERVER=1 \
  "${RUNNER}" --tier 3 --output-dir "${TIER3_SUCCESS_DIR}"

[[ -f "${TIER3_SUCCESS_DIR}/COMPLETE" ]]
tier3_success="${TIER3_SUCCESS_DIR}/attempts/tier3-h2spec-1/h2spec"
[[ -f "${tier3_success}/COMPLETE" ]]
[[ -f "${tier3_success}/smoke/h2spec.junit.xml" ]]
grep -q '^profile=complete$' "${tier3_success}/metadata.txt"
grep -q '^status=CONFORMANCE_PASS$' "${tier3_success}/metadata.txt"
if grep -q ' generic\($\| \)' "${tier3_success}/smoke/command.txt"; then
  echo "[tiered-tests-selftest] complete profile leaked generic selector" >&2
  exit 1
fi

TIER3_FAILURE_DIR="${SELFTEST_ROOT}/tier3-failure"
set +e
IGNITE_TEST_H2SPEC_BIN="${MOCK_H2SPEC}" \
IGNITE_H2SPEC_SKIP_GUARD=1 \
IGNITE_H2SPEC_SKIP_SERVER=1 \
IGNITE_TEST_MOCK_H2SPEC_FAIL=1 \
  "${RUNNER}" --tier 3 --output-dir "${TIER3_FAILURE_DIR}"
tier3_failure_exit="$?"
set -e

[[ "${tier3_failure_exit}" -eq 1 ]]
tier3_failure="${TIER3_FAILURE_DIR}/attempts/tier3-h2spec-1/h2spec"
[[ -f "${TIER3_FAILURE_DIR}/FAILED" ]]
[[ -f "${tier3_failure}/FAILED" ]]
[[ -f "${tier3_failure}/first-failure/h2spec.log" ]]
grep -q '^status=CONFORMANCE_FAIL$' "${tier3_failure}/first-failure/metadata.txt"
grep -q 'MOCK_H2SPEC_FIRST_FAILURE_SENTINEL' "${tier3_failure}/first-failure/h2spec.log"

TIER3_MISSING_DIR="${SELFTEST_ROOT}/tier3-missing"
set +e
IGNITE_TEST_H2SPEC_BIN="${SELFTEST_ROOT}/missing-h2spec" \
IGNITE_H2SPEC_SKIP_GUARD=1 \
IGNITE_H2SPEC_SKIP_SERVER=1 \
  "${RUNNER}" --tier 3 --output-dir "${TIER3_MISSING_DIR}"
tier3_missing_exit="$?"
set -e

[[ "${tier3_missing_exit}" -eq 1 ]]
tier3_missing="${TIER3_MISSING_DIR}/attempts/tier3-h2spec-1/h2spec"
[[ -f "${tier3_missing}/TOOL_MISSING" ]]
grep -q '^status=TOOL_MISSING$' "${tier3_missing}/metadata.txt"
grep -q '^exit_code=127$' "${tier3_missing}/first-failure/metadata.txt"

JSON_BODY='{"framework":"ignite","version":"0.8.17","ok":true}'
[[ "$(printf '%s' "${JSON_BODY}" | wc -c | tr -d ' ')" -eq 51 ]]
grep -q 'json:51' "${ROOT}/manual/benchmark/run.sh"
grep -q 'json:51' "${ROOT}/manual/benchmark/run_public_matrix.sh"
if grep -q 'json:50' "${ROOT}/manual/benchmark/run.sh" || \
   grep -q 'json:50' "${ROOT}/manual/benchmark/run_public_matrix.sh"; then
  echo "[tiered-tests-selftest] stale json:50 benchmark contract" >&2
  exit 1
fi

echo "[tiered-tests-selftest] PASS"
