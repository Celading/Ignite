#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
RUNNER="${ROOT}/scripts/ci/run-long-window-stability-receipt.sh"
MOCK_CYCLE="${ROOT}/scripts/ci/testing/mock-long-window-cycle.sh"
MOCK_CJPM="${ROOT}/scripts/ci/testing/mock-stability-cjpm.sh"
TMP_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/ignite-long-window-selftest.XXXXXX")"
trap 'rm -rf "${TMP_ROOT}"' EXIT INT TERM

common_env=(
  IGNITE_LONG_WINDOW_CYCLE_RUNNER="${MOCK_CYCLE}"
  IGNITE_LONG_WINDOW_CJPM_BIN="${MOCK_CJPM}"
  IGNITE_LONG_WINDOW_SKIP_RESOURCE_GATE=1
)

success="${TMP_ROOT}/success"
env "${common_env[@]}" IGNITE_LONG_WINDOW_MOCK_SLEEP_SECONDS=1 \
  bash "${RUNNER}" --skip-compile --duration-seconds 2 --min-cycles 2 \
  --heartbeat-seconds 1 --max-overrun-seconds 3 --output-dir "${success}"
[[ -f "${success}/COMPLETE" ]]
grep -Fxq 'cycles_completed=2' "${success}/result.txt"
[[ "$(tail -n +2 "${success}/resource-trend.tsv" | wc -l | tr -d ' ')" -eq 8 ]]
(cd "${success}" && shasum -a 256 -c portable-checksums.sha256 >/dev/null)

failure="${TMP_ROOT}/failure"
set +e
env "${common_env[@]}" IGNITE_LONG_WINDOW_MOCK_FAIL_CYCLE=2 \
  bash "${RUNNER}" --skip-compile --duration-seconds 10 --min-cycles 2 \
  --heartbeat-seconds 1 --max-overrun-seconds 3 --output-dir "${failure}"
failure_exit="$?"
set -e
[[ "${failure_exit}" -eq 1 && -f "${failure}/FAILED" ]]
grep -Fxq 'reason=cycle-2' "${failure}/result.txt"
(cd "${failure}" && shasum -a 256 -c portable-checksums.sha256 >/dev/null)

compile_failure="${TMP_ROOT}/compile-failure"
set +e
env "${common_env[@]}" IGNITE_STABILITY_MOCK_FAIL_COMPILE=1 \
  IGNITE_STABILITY_MOCK_EXIT_CODE=23 bash "${RUNNER}" \
  --duration-seconds 1 --min-cycles 1 --heartbeat-seconds 1 \
  --max-overrun-seconds 2 --output-dir "${compile_failure}"
compile_failure_exit="$?"
set -e
[[ "${compile_failure_exit}" -eq 23 && -f "${compile_failure}/FAILED" ]]
grep -Fxq 'reason=compile-once' "${compile_failure}/result.txt"

trend_failure="${TMP_ROOT}/trend-failure"
set +e
env "${common_env[@]}" IGNITE_LONG_WINDOW_MOCK_SLEEP_SECONDS=1 \
  IGNITE_LONG_WINDOW_MOCK_RSS_GROWTH_STEP=2 \
  IGNITE_LONG_WINDOW_MAX_SETTLED_RSS_GROWTH_KIB=0 \
  bash "${RUNNER}" --skip-compile --duration-seconds 2 --min-cycles 2 \
  --heartbeat-seconds 1 --max-overrun-seconds 3 --output-dir "${trend_failure}"
trend_failure_exit="$?"
set -e
[[ "${trend_failure_exit}" -eq 67 && -f "${trend_failure}/FAILED" ]]
grep -Fxq 'reason=resource-trend' "${trend_failure}/result.txt"

timeout="${TMP_ROOT}/timeout"
set +e
env "${common_env[@]}" IGNITE_LONG_WINDOW_MOCK_SLEEP_SECONDS=8 \
  bash "${RUNNER}" --skip-compile --duration-seconds 1 --min-cycles 1 \
  --heartbeat-seconds 1 --max-overrun-seconds 1 --output-dir "${timeout}"
timeout_exit="$?"
set -e
[[ "${timeout_exit}" -eq 124 && -f "${timeout}/TIMED_OUT" ]]
grep -Fxq 'reason=cycle-overrun' "${timeout}/result.txt"

aborted="${TMP_ROOT}/aborted"
started="${TMP_ROOT}/started.marker"
env "${common_env[@]}" IGNITE_LONG_WINDOW_MOCK_SLEEP_SECONDS=30 \
  IGNITE_LONG_WINDOW_MOCK_STARTED_FILE="${started}" \
  bash "${RUNNER}" --skip-compile --duration-seconds 30 --min-cycles 1 \
  --heartbeat-seconds 1 --max-overrun-seconds 5 --output-dir "${aborted}" &
runner_pid="$!"
for _ in 1 2 3 4 5; do [[ -f "${started}" ]] && break; sleep 1; done
[[ -f "${started}" ]]
set +e
kill -TERM "${runner_pid}"
wait "${runner_pid}"
abort_exit="$?"
set -e
[[ "${abort_exit}" -eq 143 && -f "${aborted}/ABORTED" ]]
grep -Fxq 'abort_signal=TERM' "${aborted}/result.txt"
(cd "${aborted}" && shasum -a 256 -c portable-checksums.sha256 >/dev/null)

echo '[long-window-stability-selftest] PASS success, compile/stage/trend failure, timeout, signal cleanup and checksums'
