#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
HELPER="${ROOT}/manual/samples/native_h1_small_heap_hardening/thread_quiescence.sh"
TMP_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/ignite-h1-thread-quiescence-selftest.XXXXXX")"
trap 'rm -rf "${TMP_ROOT}"' EXIT INT TERM

# shellcheck source=/dev/null
source "${HELPER}"

fake_measure_thread_count() {
  local sequence_file="$1"
  local value
  value="$(sed -n '1p' "${sequence_file}")"
  sed -n '2,$p' "${sequence_file}" >"${sequence_file}.next"
  mv "${sequence_file}.next" "${sequence_file}"
  printf '%s\n' "${value}"
}

write_sequence() {
  local path="$1"
  shift
  printf '%s\n' "$@" >"${path}"
}

immediate_sequence="${TMP_ROOT}/immediate.sequence"
immediate_trace="${TMP_ROOT}/immediate.tsv"
write_sequence "${immediate_sequence}" 8 8 8
immediate="$(hq0856_measure_thread_quiescence "${immediate_sequence}" before \
  "${immediate_trace}" 3 5 0 fake_measure_thread_count)"
[[ "${immediate}" == "8 3" ]]
[[ "$(tail -n +2 "${immediate_trace}" | wc -l | tr -d ' ')" -eq 3 ]]

delayed_sequence="${TMP_ROOT}/delayed.sequence"
delayed_trace="${TMP_ROOT}/delayed.tsv"
write_sequence "${delayed_sequence}" 7 8 9 9 9
delayed="$(hq0856_measure_thread_quiescence "${delayed_sequence}" before \
  "${delayed_trace}" 3 6 0 fake_measure_thread_count)"
[[ "${delayed}" == "9 5" ]]
grep -Fq $'before\t1\t7\t1' "${delayed_trace}"
grep -Fq $'before\t5\t9\t3' "${delayed_trace}"

invalid_sequence="${TMP_ROOT}/invalid.sequence"
invalid_trace="${TMP_ROOT}/invalid.tsv"
write_sequence "${invalid_sequence}" 8 unavailable
set +e
hq0856_measure_thread_quiescence "${invalid_sequence}" after "${invalid_trace}" \
  3 5 0 fake_measure_thread_count >/dev/null
invalid_exit="$?"
set -e
[[ "${invalid_exit}" -eq 65 ]]
grep -Fq $'after\t2\tunavailable\tinvalid' "${invalid_trace}"

exhausted_sequence="${TMP_ROOT}/exhausted.sequence"
exhausted_trace="${TMP_ROOT}/exhausted.tsv"
write_sequence "${exhausted_sequence}" 7 8 7 8 7
set +e
hq0856_measure_thread_quiescence "${exhausted_sequence}" after \
  "${exhausted_trace}" 3 5 0 fake_measure_thread_count >/dev/null
exhausted_exit="$?"
set -e
[[ "${exhausted_exit}" -eq 66 ]]
[[ "$(tail -n +2 "${exhausted_trace}" | wc -l | tr -d ' ')" -eq 5 ]]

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

assert_probe_policy_rejected 'THREAD_STABLE_SAMPLES must be an integer >= 2' \
  IGNITE_HQ0856_THREAD_STABLE_SAMPLES=1
assert_probe_policy_rejected 'THREAD_MAX_ATTEMPTS must be >= stable samples' \
  IGNITE_HQ0856_THREAD_STABLE_SAMPLES=3 IGNITE_HQ0856_THREAD_MAX_ATTEMPTS=2
assert_probe_policy_rejected 'THREAD_SAMPLE_INTERVAL_SECONDS must be non-negative' \
  IGNITE_HQ0856_THREAD_SAMPLE_INTERVAL_SECONDS=not-a-number

echo '[native-h1-thread-quiescence-selftest] PASS immediate, delayed, invalid, exhausted and policy-validation cases'
