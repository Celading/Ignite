#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
RUNNER="${ROOT}/scripts/ci/run-stability-receipt.sh"
MOCK_PROBE="${ROOT}/scripts/ci/testing/mock-stability-probe.sh"
MOCK_CJPM="${ROOT}/scripts/ci/testing/mock-stability-cjpm.sh"
TMP_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/ignite-stability-runner-selftest.XXXXXX")"
trap 'rm -rf "${TMP_ROOT}"' EXIT INT TERM

success="${TMP_ROOT}/success"
IGNITE_STABILITY_H1_PROBE="${MOCK_PROBE}" \
IGNITE_STABILITY_TLS_PROBE="${MOCK_PROBE}" \
IGNITE_STABILITY_CJPM_BIN="${MOCK_CJPM}" \
  bash "${RUNNER}" --skip-compile --output-dir "${success}"
[[ -f "${success}/COMPLETE" && ! -e "${success}/first-failure" ]]
grep -Fxq 'stages_passed=4' "${success}/result.txt"
(cd "${success}" && shasum -a 256 -c portable-checksums.sha256 >/dev/null)

failure="${TMP_ROOT}/failure"
set +e
IGNITE_STABILITY_H1_PROBE="${MOCK_PROBE}" \
IGNITE_STABILITY_TLS_PROBE="${MOCK_PROBE}" \
IGNITE_STABILITY_CJPM_BIN="${MOCK_CJPM}" \
IGNITE_STABILITY_MOCK_FAIL_STAGE="native-tls-pool" \
IGNITE_STABILITY_MOCK_EXIT_CODE=29 \
  bash "${RUNNER}" --skip-compile --output-dir "${failure}"
failure_exit="$?"
set -e
[[ "${failure_exit}" -eq 1 && -f "${failure}/FAILED" ]]
grep -Fxq 'stage=native-tls-pool' "${failure}/first-failure/metadata.txt"
grep -Fxq 'exit_code=29' "${failure}/first-failure/metadata.txt"
grep -Fq 'MOCK_STABILITY_FAILURE stage=native-tls-pool' "${failure}/first-failure/raw.log"
[[ "$(tail -n +2 "${failure}/summary.tsv" | wc -l | tr -d ' ')" -eq 4 ]]
(cd "${failure}" && shasum -a 256 -c portable-checksums.sha256 >/dev/null)

compile_failure="${TMP_ROOT}/compile-failure"
set +e
IGNITE_STABILITY_H1_PROBE="${MOCK_PROBE}" \
IGNITE_STABILITY_TLS_PROBE="${MOCK_PROBE}" \
IGNITE_STABILITY_CJPM_BIN="${MOCK_CJPM}" \
IGNITE_STABILITY_MOCK_FAIL_COMPILE=1 \
IGNITE_STABILITY_MOCK_EXIT_CODE=23 \
  bash "${RUNNER}" --output-dir "${compile_failure}"
compile_failure_exit="$?"
set -e
[[ "${compile_failure_exit}" -eq 1 && -f "${compile_failure}/FAILED" ]]
grep -Fxq 'stage=test-compile' "${compile_failure}/first-failure/metadata.txt"
grep -Fxq 'exit_code=23' "${compile_failure}/first-failure/metadata.txt"
(cd "${compile_failure}" && shasum -a 256 -c portable-checksums.sha256 >/dev/null)

echo '[stability-receipt-selftest] PASS success, stage failure, compile failure, continuation and checksums'
