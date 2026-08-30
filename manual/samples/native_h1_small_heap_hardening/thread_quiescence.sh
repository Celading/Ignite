#!/usr/bin/env bash

# Caller contract:
# - define measure_thread_count <pid>, or pass another function name as arg 7;
# - validate policy knobs before calling from a production probe;
# - capture stdout as: "<stable-count> <attempt-count>".
hq0856_measure_thread_quiescence() {
  local pid="$1"
  local phase="$2"
  local trace="$3"
  local required_samples="$4"
  local max_attempts="$5"
  local interval_seconds="$6"
  local measure_fn="${7:-measure_thread_count}"
  local attempt=0
  local previous=""
  local consecutive=0
  local value=""

  : >"${trace}"
  printf 'phase\tattempt\tthread_count\tconsecutive\n' >>"${trace}"

  while [[ "${attempt}" -lt "${max_attempts}" ]]; do
    attempt=$((attempt + 1))
    value="$("${measure_fn}" "${pid}")"
    if [[ ! "${value}" =~ ^[0-9]+$ ]]; then
      printf '%s\t%s\t%s\tinvalid\n' "${phase}" "${attempt}" "${value}" >>"${trace}"
      echo "[hq0856] non-numeric thread sample phase=${phase} attempt=${attempt} value=${value}" >&2
      return 65
    fi

    if [[ "${value}" == "${previous}" ]]; then
      consecutive=$((consecutive + 1))
    else
      previous="${value}"
      consecutive=1
    fi
    printf '%s\t%s\t%s\t%s\n' "${phase}" "${attempt}" "${value}" "${consecutive}" >>"${trace}"

    if [[ "${consecutive}" -ge "${required_samples}" ]]; then
      printf '%s %s\n' "${value}" "${attempt}"
      return 0
    fi
    if [[ "${attempt}" -lt "${max_attempts}" ]]; then
      sleep "${interval_seconds}"
    fi
  done

  echo "[hq0856] thread count did not reach quiescence phase=${phase} attempts=${max_attempts} requiredConsecutive=${required_samples}" >&2
  return 66
}
