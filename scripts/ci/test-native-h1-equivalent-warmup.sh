#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
HELPER="${ROOT}/manual/samples/native_h1_small_heap_hardening/request_round.sh"
COMPLETION_HELPER="${ROOT}/manual/samples/native_h1_small_heap_hardening/warmup_completion.sh"
TMP_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/ignite-h1-equivalent-warmup-selftest.XXXXXX")"
trap 'rm -rf "${TMP_ROOT}"' EXIT INT TERM

# shellcheck source=/dev/null
source "${HELPER}"
# shellcheck source=/dev/null
source "${COMPLETION_HELPER}"

CALLS_LOG="${TMP_ROOT}/calls.log"
FAKE_CURL_FAIL_PATTERN=""
FAKE_CURL_BARRIER=1
BARRIER_HOLD_LOG="${TMP_ROOT}/barrier-holds.log"
BARRIER_RELEASE="${TMP_ROOT}/barrier-release"
curl() {
  printf '%s\n' "$*" >>"${CALLS_LOG}"
  if [[ "${FAKE_CURL_BARRIER}" == "1" && "$*" == *'/hold'* ]]; then
    printf '%s\n' hold >>"${BARRIER_HOLD_LOG}"
    local attempt=0
    while [[ "${attempt}" -lt 100 ]]; do
      [[ -e "${BARRIER_RELEASE}" ]] && return 0
      sleep 0.01
      attempt=$((attempt + 1))
    done
    return 28
  fi
  if [[ "${FAKE_CURL_BARRIER}" == "1" && "$*" == *'/poll'* ]]; then
    local attempt=0
    while [[ "${attempt}" -lt 100 ]]; do
      if [[ -f "${BARRIER_HOLD_LOG}" ]] &&
         [[ "$(wc -l < "${BARRIER_HOLD_LOG}" | tr -d ' ')" -eq 2 ]]; then
        : >"${BARRIER_RELEASE}"
        return 0
      fi
      sleep 0.01
      attempt=$((attempt + 1))
    done
    return 28
  fi
  if [[ -n "${FAKE_CURL_FAIL_PATTERN}" && "$*" == *"${FAKE_CURL_FAIL_PATTERN}"* ]]; then
    return 22
  fi
  return 0
}

errors="${TMP_ROOT}/errors.log"
: >"${CALLS_LOG}"
: >"${BARRIER_HOLD_LOG}"
: >"${errors}"
hq0856_run_request_round "http://127.0.0.1:18894" "${errors}" warmup
FAKE_CURL_BARRIER=0
[[ ! -s "${errors}" ]]
[[ -e "${BARRIER_RELEASE}" ]]
[[ "$(wc -l < "${CALLS_LOG}" | tr -d ' ')" -eq 4 ]]
[[ "$(grep -o 'http://127.0.0.1:18894/poll' "${CALLS_LOG}" | wc -l | tr -d ' ')" -eq 8 ]]
[[ "$(grep -o 'http://127.0.0.1:18894/hold' "${CALLS_LOG}" | wc -l | tr -d ' ')" -eq 2 ]]
[[ "$(grep -o 'http://127.0.0.1:18894/large' "${CALLS_LOG}" | wc -l | tr -d ' ')" -eq 1 ]]
grep -Fq -- '--fail-early' "${CALLS_LOG}"
[[ "$(hq0856_request_count_for_rounds 20)" -eq 220 ]]

SEQUENCE_FILE="${TMP_ROOT}/sequence.txt"
ROUND_LOG="${TMP_ROOT}/rounds.log"
fake_request_round() {
  local unused_base="$1"
  local unused_errors="$2"
  local phase="$3"
  printf '%s\n' "${phase}" >>"${ROUND_LOG}"
}
fake_quiescence() {
  local unused_pid="$1"
  local unused_phase="$2"
  local trace="$3"
  local value
  value="$(sed -n '1p' "${SEQUENCE_FILE}")"
  sed -n '2,$p' "${SEQUENCE_FILE}" >"${SEQUENCE_FILE}.next"
  mv "${SEQUENCE_FILE}.next" "${SEQUENCE_FILE}"
  printf 'phase\tattempt\tthread_count\tconsecutive\n%s\t3\t%s\t3\n' \
    "${unused_phase}" "${value}" >"${trace}"
  printf '%s 3\n' "${value}"
}

printf '%s\n' 7 8 9 9 >"${SEQUENCE_FILE}"
: >"${ROUND_LOG}"
: >"${errors}"
delayed="$(hq0856_run_equivalent_warmup_until_stable 1234 http://probe \
  "${TMP_ROOT}" delayed 2 2 4 3 6 0 "${errors}" \
  fake_request_round fake_quiescence)"
[[ "${delayed}" == "4 9 3" ]]
[[ "$(wc -l < "${ROUND_LOG}" | tr -d ' ')" -eq 8 ]]
grep -Fq $'4\t2\t22\t9\t3\t2\t0\tCONVERGED' "${TMP_ROOT}/warmup-windows-delayed.tsv"

printf '%s\n' 8 8 >"${SEQUENCE_FILE}"
: >"${ROUND_LOG}"
: >"${errors}"
immediate="$(hq0856_run_equivalent_warmup_until_stable 1234 http://probe \
  "${TMP_ROOT}" immediate 2 2 4 3 6 0 "${errors}" \
  fake_request_round fake_quiescence)"
[[ "${immediate}" == "2 8 3" ]]
[[ "$(wc -l < "${ROUND_LOG}" | tr -d ' ')" -eq 4 ]]
grep -Fq $'2\t2\t22\t8\t3\t2\t0\tCONVERGED' "${TMP_ROOT}/warmup-windows-immediate.tsv"

printf '%s\n' 7 8 8 >"${SEQUENCE_FILE}"
: >"${ROUND_LOG}"
: >"${errors}"
third_window="$(hq0856_run_equivalent_warmup_until_stable 1234 http://probe \
  "${TMP_ROOT}" third-window 2 2 4 3 6 0 "${errors}" \
  fake_request_round fake_quiescence)"
[[ "${third_window}" == "3 8 3" ]]

printf '%s\n' 8 8 8 >"${SEQUENCE_FILE}"
: >"${ROUND_LOG}"
: >"${errors}"
three_equal="$(hq0856_run_equivalent_warmup_until_stable 1234 http://probe \
  "${TMP_ROOT}" three-equal 1 3 4 3 6 0 "${errors}" \
  fake_request_round fake_quiescence)"
[[ "${three_equal}" == "3 8 3" ]]

printf '%s\n' 7 8 9 10 >"${SEQUENCE_FILE}"
: >"${ROUND_LOG}"
: >"${errors}"
set +e
hq0856_run_equivalent_warmup_until_stable 1234 http://probe \
  "${TMP_ROOT}" exhausted 1 2 4 3 6 0 "${errors}" \
  fake_request_round fake_quiescence >/dev/null
exhausted_exit="$?"
set -e
[[ "${exhausted_exit}" -eq 70 ]]
grep -Fq $'4\t1\t11\t10\t3\t1\t0\tEXHAUSTED' "${TMP_ROOT}/warmup-windows-exhausted.tsv"

printf '%s\n' 7 8 7 8 >"${SEQUENCE_FILE}"
: >"${errors}"
set +e
hq0856_run_equivalent_warmup_until_stable 1234 http://probe \
  "${TMP_ROOT}" oscillating 1 2 4 3 6 0 "${errors}" \
  fake_request_round fake_quiescence >/dev/null
oscillating_exit="$?"
set -e
[[ "${oscillating_exit}" -eq 70 ]]

fake_failing_request_round() {
  local unused_base="$1"
  local target_errors="$2"
  local phase="$3"
  printf '%s\n' "${phase}-synthetic" >>"${target_errors}"
}
printf '%s\n' 8 8 >"${SEQUENCE_FILE}"
: >"${errors}"
set +e
hq0856_run_equivalent_warmup_until_stable 1234 http://probe \
  "${TMP_ROOT}" request-error 1 2 4 3 6 0 "${errors}" \
  fake_failing_request_round fake_quiescence >/dev/null
request_error_exit="$?"
set -e
[[ "${request_error_exit}" -eq 69 ]]
grep -Fxq 'warmup-synthetic' "${errors}"
grep -Fq $'1\t1\t11\tunavailable\t0\t0\t1\tREQUEST_ERROR' \
  "${TMP_ROOT}/warmup-windows-request-error.tsv"

fake_failing_quiescence() {
  local unused_pid="$1"
  local unused_phase="$2"
  local trace="$3"
  printf 'phase\tattempt\tthread_count\tconsecutive\n' >"${trace}"
  return 66
}
: >"${errors}"
set +e
hq0856_run_equivalent_warmup_until_stable 1234 http://probe \
  "${TMP_ROOT}" quiescence-error 1 2 4 3 6 0 "${errors}" \
  fake_request_round fake_failing_quiescence >/dev/null
quiescence_error_exit="$?"
set -e
[[ "${quiescence_error_exit}" -eq 71 ]]
grep -Fq $'1\t1\t11\tunavailable\t0\t0\t0\tQUIESCENCE_ERROR' \
  "${TMP_ROOT}/warmup-windows-quiescence-error.tsv"

: >"${CALLS_LOG}"
: >"${errors}"
FAKE_CURL_FAIL_PATTERN="/large"
hq0856_run_request_round "http://127.0.0.1:18894" "${errors}" load
grep -Fxq 'load-large' "${errors}"

: >"${CALLS_LOG}"
: >"${errors}"
FAKE_CURL_FAIL_PATTERN="/poll"
hq0856_run_request_round "http://127.0.0.1:18894" "${errors}" load
grep -Fxq 'load-poll' "${errors}"

: >"${CALLS_LOG}"
: >"${errors}"
FAKE_CURL_FAIL_PATTERN="/hold"
hq0856_run_request_round "http://127.0.0.1:18894" "${errors}" load
[[ "$(grep -Fc 'load-hold' "${errors}")" -eq 2 ]]

assert_probe_policy_rejected() {
  local expected="$1"
  shift
  local log="${TMP_ROOT}/${expected}.log"
  set +e
  env "$@" bash "${ROOT}/manual/samples/native_h1_small_heap_hardening/probe.sh" \
    >"${log}" 2>&1
  local exit_code="$?"
  set -e
  [[ "${exit_code}" -eq 2 ]]
  grep -Fq "${expected}" "${log}"
}

assert_probe_policy_rejected 'ROUNDS must be a positive integer' \
  IGNITE_HQ0856_ROUNDS=0
assert_probe_policy_rejected 'WARMUP_ROUNDS must be a positive integer' \
  IGNITE_HQ0856_ROUNDS=1 IGNITE_HQ0856_WARMUP_ROUNDS=0
assert_probe_policy_rejected 'WARMUP_ROUNDS must be >= IGNITE_HQ0856_ROUNDS' \
  IGNITE_HQ0856_ROUNDS=20 IGNITE_HQ0856_WARMUP_ROUNDS=19
assert_probe_policy_rejected 'WARMUP_STABLE_WINDOWS must be an integer >= 2' \
  IGNITE_HQ0856_WARMUP_STABLE_WINDOWS=1
assert_probe_policy_rejected 'WARMUP_STABLE_WINDOWS must be an integer >= 2' \
  IGNITE_HQ0856_WARMUP_STABLE_WINDOWS=not-a-number
assert_probe_policy_rejected 'WARMUP_STABLE_WINDOWS must be an integer >= 2' \
  IGNITE_HQ0856_WARMUP_STABLE_WINDOWS=08
assert_probe_policy_rejected 'WARMUP_MAX_WINDOWS must be >= IGNITE_HQ0856_WARMUP_STABLE_WINDOWS' \
  IGNITE_HQ0856_WARMUP_STABLE_WINDOWS=3 IGNITE_HQ0856_WARMUP_MAX_WINDOWS=2
assert_probe_policy_rejected 'WARMUP_MAX_WINDOWS must be >= IGNITE_HQ0856_WARMUP_STABLE_WINDOWS' \
  IGNITE_HQ0856_WARMUP_MAX_WINDOWS=not-a-number
assert_probe_policy_rejected 'WARMUP_MAX_WINDOWS must be <= 8' \
  IGNITE_HQ0856_WARMUP_MAX_WINDOWS=9

echo '[native-h1-equivalent-warmup-selftest] PASS shared 11-request shape, bounded delayed/immediate/exhausted convergence, error attribution and fail-closed policy'
