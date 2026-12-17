#!/usr/bin/env bash

# Caller contract:
# - run_round_fn <base> <errors-file> <phase> executes one complete request round;
# - quiescence_fn follows hq0856_measure_thread_quiescence's six-argument shape;
# - stdout on success is: "<window-count> <stable-thread-count> <last-attempt-count>".
hq0856_run_equivalent_warmup_until_stable() {
  local pid="$1"
  local base="$2"
  local output_dir="$3"
  local heap="$4"
  local rounds_per_window="$5"
  local required_equal_windows="$6"
  local max_windows="$7"
  local required_samples="$8"
  local max_attempts="$9"
  local interval_seconds="${10}"
  local errors_file="${11}"
  local run_round_fn="${12}"
  local quiescence_fn="${13}"
  local windows_trace="${output_dir}/warmup-windows-${heap}.tsv"
  local window=0
  local previous_count=""
  local equal_windows=0

  printf 'window\trounds\trequests\tthread_count\tquiescence_attempts\tconsecutive_equal_windows\terror_count\tstatus\n' \
    >"${windows_trace}"

  while [[ "${window}" -lt "${max_windows}" ]]; do
    window=$((window + 1))
    local round=0
    while [[ "${round}" -lt "${rounds_per_window}" ]]; do
      "${run_round_fn}" "${base}" "${errors_file}" warmup
      round=$((round + 1))
    done

    local error_count
    error_count="$(wc -l < "${errors_file}" | tr -d ' ')"
    if [[ "${error_count}" != "0" ]]; then
      printf '%s\t%s\t%s\tunavailable\t0\t0\t%s\tREQUEST_ERROR\n' \
        "${window}" "${rounds_per_window}" "$((rounds_per_window * 11))" \
        "${error_count}" >>"${windows_trace}"
      echo "[hq0856] warm-up request error window=${window} heap=${heap}" >&2
      return 69
    fi

    local observation
    if ! observation="$("${quiescence_fn}" "${pid}" "warmup-window-${window}" \
        "${output_dir}/thread-warmup-window-${window}-${heap}.tsv" \
        "${required_samples}" "${max_attempts}" "${interval_seconds}")"; then
      printf '%s\t%s\t%s\tunavailable\t0\t0\t0\tQUIESCENCE_ERROR\n' \
        "${window}" "${rounds_per_window}" "$((rounds_per_window * 11))" \
        >>"${windows_trace}"
      echo "[hq0856] warm-up thread quiescence failed window=${window} heap=${heap}" >&2
      return 71
    fi
    local thread_count
    local attempt_count
    read -r thread_count attempt_count <<<"${observation}"

    if [[ "${thread_count}" == "${previous_count}" ]]; then
      equal_windows=$((equal_windows + 1))
    else
      previous_count="${thread_count}"
      equal_windows=1
    fi
    local window_status="CONTINUE"
    if [[ "${equal_windows}" -ge "${required_equal_windows}" ]]; then
      window_status="CONVERGED"
    elif [[ "${window}" -eq "${max_windows}" ]]; then
      window_status="EXHAUSTED"
    fi
    printf '%s\t%s\t%s\t%s\t%s\t%s\t0\t%s\n' \
      "${window}" "${rounds_per_window}" "$((rounds_per_window * 11))" \
      "${thread_count}" "${attempt_count}" "${equal_windows}" \
      "${window_status}" >>"${windows_trace}"

    if [[ "${window_status}" == "CONVERGED" ]]; then
      printf '%s %s %s\n' "${window}" "${thread_count}" "${attempt_count}"
      return 0
    fi
  done

  echo "[hq0856] warm-up windows did not converge heap=${heap} windows=${max_windows} requiredEqual=${required_equal_windows}" >&2
  return 70
}
