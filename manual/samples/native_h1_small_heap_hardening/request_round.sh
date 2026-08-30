#!/usr/bin/env bash

hq0856_request_count_for_rounds() {
  local rounds="$1"
  printf '%s\n' "$((rounds * 11))"
}

hq0856_run_request_round() {
  local base="$1"
  local errors_file="$2"
  local phase="$3"

  (curl -fsS --http1.1 --max-time 3 "${base}/hold" >/dev/null ||
    printf '%s\n' "${phase}-hold" >>"${errors_file}") &
  local hold_one="$!"
  (curl -fsS --http1.1 --max-time 3 "${base}/hold" >/dev/null ||
    printf '%s\n' "${phase}-hold" >>"${errors_file}") &
  local hold_two="$!"

  if ! curl -fsS --fail-early --http1.1 --max-time 3 -o /dev/null \
    "${base}/poll" "${base}/poll" "${base}/poll" "${base}/poll" \
    "${base}/poll" "${base}/poll" "${base}/poll" "${base}/poll" \
    >/dev/null; then
    printf '%s\n' "${phase}-poll" >>"${errors_file}"
  fi
  if ! curl -fsS --http1.1 --max-time 3 "${base}/large" >/dev/null; then
    printf '%s\n' "${phase}-large" >>"${errors_file}"
  fi

  wait "${hold_one}" || true
  wait "${hold_two}" || true
}
