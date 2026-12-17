#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
OUT="${IGNITE_HQ0856_OUT:-/tmp/ignite-hq0856-small-heap}"
ROUNDS="${IGNITE_HQ0856_ROUNDS:-40}"
WARMUP_ROUNDS="${IGNITE_HQ0856_WARMUP_ROUNDS:-${ROUNDS}}"
WARMUP_STABLE_WINDOWS="${IGNITE_HQ0856_WARMUP_STABLE_WINDOWS:-2}"
WARMUP_MAX_WINDOWS="${IGNITE_HQ0856_WARMUP_MAX_WINDOWS:-4}"
THREAD_SETTLE_ALLOWANCE="${IGNITE_HQ0856_THREAD_SETTLE_ALLOWANCE:-1}"
THREAD_STABLE_SAMPLES="${IGNITE_HQ0856_THREAD_STABLE_SAMPLES:-3}"
THREAD_MAX_ATTEMPTS="${IGNITE_HQ0856_THREAD_MAX_ATTEMPTS:-12}"
THREAD_SAMPLE_INTERVAL_SECONDS="${IGNITE_HQ0856_THREAD_SAMPLE_INTERVAL_SECONDS:-0.25}"
THREAD_IDENTITY_DIAGNOSTIC="${IGNITE_HQ0856_THREAD_IDENTITY_DIAGNOSTIC:-0}"
HEAP_PROFILE="${IGNITE_HQ0856_HEAP_PROFILE:-both}"
CURRENT_PID=""

# shellcheck source=/dev/null
source "${ROOT}/manual/samples/native_h1_small_heap_hardening/thread_quiescence.sh"
# shellcheck source=/dev/null
source "${ROOT}/manual/samples/native_h1_small_heap_hardening/thread_identity.sh"
# shellcheck source=/dev/null
source "${ROOT}/manual/samples/native_h1_small_heap_hardening/request_round.sh"
# shellcheck source=/dev/null
source "${ROOT}/manual/samples/native_h1_small_heap_hardening/warmup_completion.sh"

[[ "${ROUNDS}" =~ ^[1-9][0-9]*$ ]] || {
  echo "[hq0856] IGNITE_HQ0856_ROUNDS must be a positive integer" >&2
  exit 2
}
[[ "${WARMUP_ROUNDS}" =~ ^[1-9][0-9]*$ ]] || {
  echo "[hq0856] IGNITE_HQ0856_WARMUP_ROUNDS must be a positive integer" >&2
  exit 2
}
[[ "${WARMUP_ROUNDS}" -ge "${ROUNDS}" ]] || {
  echo "[hq0856] IGNITE_HQ0856_WARMUP_ROUNDS must be >= IGNITE_HQ0856_ROUNDS" >&2
  exit 2
}
[[ "${WARMUP_STABLE_WINDOWS}" =~ ^[1-9][0-9]*$ && "${WARMUP_STABLE_WINDOWS}" -ge 2 ]] || {
  echo "[hq0856] IGNITE_HQ0856_WARMUP_STABLE_WINDOWS must be an integer >= 2" >&2
  exit 2
}
[[ "${WARMUP_MAX_WINDOWS}" =~ ^[1-9][0-9]*$ && "${WARMUP_MAX_WINDOWS}" -ge "${WARMUP_STABLE_WINDOWS}" ]] || {
  echo "[hq0856] IGNITE_HQ0856_WARMUP_MAX_WINDOWS must be >= IGNITE_HQ0856_WARMUP_STABLE_WINDOWS" >&2
  exit 2
}
[[ "${WARMUP_MAX_WINDOWS}" -le 8 ]] || {
  echo "[hq0856] IGNITE_HQ0856_WARMUP_MAX_WINDOWS must be <= 8" >&2
  exit 2
}

[[ "${THREAD_SETTLE_ALLOWANCE}" =~ ^[0-9]+$ ]] || {
  echo "[hq0856] IGNITE_HQ0856_THREAD_SETTLE_ALLOWANCE must be a non-negative integer" >&2
  exit 2
}
[[ "${THREAD_STABLE_SAMPLES}" =~ ^[0-9]+$ && "${THREAD_STABLE_SAMPLES}" -ge 2 ]] || {
  echo "[hq0856] IGNITE_HQ0856_THREAD_STABLE_SAMPLES must be an integer >= 2" >&2
  exit 2
}
[[ "${THREAD_MAX_ATTEMPTS}" =~ ^[0-9]+$ && "${THREAD_MAX_ATTEMPTS}" -ge "${THREAD_STABLE_SAMPLES}" ]] || {
  echo "[hq0856] IGNITE_HQ0856_THREAD_MAX_ATTEMPTS must be >= stable samples" >&2
  exit 2
}
[[ "${THREAD_SAMPLE_INTERVAL_SECONDS}" =~ ^[0-9]+([.][0-9]+)?$ ]] || {
  echo "[hq0856] IGNITE_HQ0856_THREAD_SAMPLE_INTERVAL_SECONDS must be non-negative" >&2
  exit 2
}
[[ "${THREAD_IDENTITY_DIAGNOSTIC}" == "0" || "${THREAD_IDENTITY_DIAGNOSTIC}" == "1" ]] || {
  echo "[hq0856] IGNITE_HQ0856_THREAD_IDENTITY_DIAGNOSTIC must be 0 or 1" >&2
  exit 2
}
[[ "${HEAP_PROFILE}" == "both" || "${HEAP_PROFILE}" == "256mb" || "${HEAP_PROFILE}" == "512mb" ]] || {
  echo "[hq0856] IGNITE_HQ0856_HEAP_PROFILE must be both, 256mb or 512mb" >&2
  exit 2
}

mkdir -p "${OUT}"
: > "${OUT}/summary.txt"

cleanup() {
  if [[ -n "${CURRENT_PID}" ]] && kill -0 "${CURRENT_PID}" 2>/dev/null; then
    kill "${CURRENT_PID}" 2>/dev/null || true
    wait "${CURRENT_PID}" 2>/dev/null || true
  fi
}
trap cleanup EXIT

measure_rss_kib() {
  local pid="$1"
  local value
  value="$(ps -o rss= -p "${pid}" | tr -d ' ' || true)"
  if [[ -z "${value}" ]]; then
    value="0"
  fi
  printf '%s\n' "${value}"
}

measure_fd_count() {
  local pid="$1"
  if ! command -v lsof >/dev/null 2>&1; then
    printf '%s\n' "unavailable"
    return
  fi
  lsof -nP -p "${pid}" 2>/dev/null | wc -l | tr -d ' '
}

measure_tcp_count() {
  local pid="$1"
  if ! command -v lsof >/dev/null 2>&1; then
    printf '%s\n' "unavailable"
    return
  fi
  local value
  value="$(lsof -nP -a -p "${pid}" -iTCP 2>/dev/null | wc -l | tr -d ' ' || true)"
  printf '%s\n' "${value}"
}

measure_thread_count() {
  local pid="$1"
  local value=""
  if [[ -d "/proc/${pid}/task" ]]; then
    value="$(find "/proc/${pid}/task" -mindepth 1 -maxdepth 1 -type d 2>/dev/null | wc -l | tr -d ' ')"
  elif [[ "$(uname -s 2>/dev/null || true)" == "Darwin" ]]; then
    value="$(ps -M "${pid}" 2>/dev/null | awk 'NR > 1 { count += 1 } END { print count + 0 }')"
  else
    value="$(ps -o nlwp= -p "${pid}" 2>/dev/null | tr -d ' ' || true)"
  fi
  printf '%s\n' "${value:-unavailable}"
}

wait_ready() {
  local base="$1"
  local attempts=0
  while [[ "${attempts}" -lt 200 ]]; do
    if curl -fsS --http1.1 --max-time 1 "${base}/poll" >/dev/null 2>&1; then
      return 0
    fi
    sleep 0.05
    attempts=$((attempts + 1))
  done
  return 1
}

run_profile() {
  local heap="$1"
  local port="$2"
  local base="http://127.0.0.1:${port}"
  local log="${OUT}/server-${heap}.log"
  local errors_file="${OUT}/errors-${heap}.log"
  local warmup_errors_file="${OUT}/warmup-errors-${heap}.log"
  : > "${errors_file}"
  : > "${warmup_errors_file}"

  echo "[hq0856] starting heap=${heap} port=${port} rounds=${ROUNDS} warmupRounds=${WARMUP_ROUNDS} warmupStableWindows=${WARMUP_STABLE_WINDOWS} warmupMaxWindows=${WARMUP_MAX_WINDOWS}"
  (
    cd "${ROOT}"
    exec env \
      cjHeapSize="${heap}" \
      IGNITE_HQ0856_PORT="${port}" \
      IGNITE_SAMPLE_SKIP_BUILD=1 \
      ./manual/samples/native_h1_small_heap_hardening/run.sh
  ) > "${log}" 2>&1 &
  CURRENT_PID="$!"

  if ! wait_ready "${base}"; then
    echo "[hq0856] server failed readiness heap=${heap}" >&2
    tail -80 "${log}" >&2
    return 1
  fi

  local identity_readiness="unavailable"
  local identity_warmup="unavailable"
  local identity_load="unavailable"
  local identity_settled="unavailable"
  local identity_warmup_to_load_added="unavailable"
  local identity_warmup_to_load_removed="unavailable"
  if [[ "${THREAD_IDENTITY_DIAGNOSTIC}" == "1" ]]; then
    if ! identity_readiness="$(hq0856_capture_thread_identity_snapshot "${CURRENT_PID}" \
        "readiness-${heap}" "${OUT}")"; then
      echo "[hq0856] readiness thread identity unavailable heap=${heap}" >&2
      return 1
    fi
  fi

  local warmup_control_requests=1
  if ! curl -fsS --http1.1 --max-time 3 "${base}/metrics" >/dev/null; then
    echo "[hq0856] warm-up metrics prime failed heap=${heap}" >&2
    return 1
  fi

  # Precondition with complete measured-shape windows until two or more
  # consecutive windows settle at the same thread count. This neither assumes
  # a platform-specific count nor lets one lucky scheduler window define the
  # baseline.
  local warmup_observation
  if ! warmup_observation="$(hq0856_run_equivalent_warmup_until_stable \
      "${CURRENT_PID}" "${base}" "${OUT}" "${heap}" "${WARMUP_ROUNDS}" \
      "${WARMUP_STABLE_WINDOWS}" "${WARMUP_MAX_WINDOWS}" \
      "${THREAD_STABLE_SAMPLES}" "${THREAD_MAX_ATTEMPTS}" \
      "${THREAD_SAMPLE_INTERVAL_SECONDS}" "${warmup_errors_file}" \
      hq0856_run_request_round hq0856_measure_thread_quiescence)"; then
    echo "[hq0856] equivalent-load warm-up did not settle heap=${heap}" >&2
    tail -80 "${log}" >&2
    return 1
  fi
  local warmup_windows
  local warmup_thread_count
  local warmup_thread_attempts
  read -r warmup_windows warmup_thread_count warmup_thread_attempts <<<"${warmup_observation}"
  local warmup_error_count
  warmup_error_count="$(wc -l < "${warmup_errors_file}" | tr -d ' ')"
  if [[ "${warmup_error_count}" != "0" ]]; then
    echo "[hq0856] warm-up failed heap=${heap}" >&2
    tail -80 "${log}" >&2
    return 1
  fi
  sleep 1

  if [[ "${THREAD_IDENTITY_DIAGNOSTIC}" == "1" ]]; then
    if ! identity_warmup="$(hq0856_capture_thread_identity_snapshot "${CURRENT_PID}" \
        "warmup-${heap}" "${OUT}")"; then
      echo "[hq0856] warm-up thread identity unavailable heap=${heap}" >&2
      return 1
    fi
    hq0856_diff_thread_identity_snapshots "readiness" "warmup" \
      "${OUT}/thread-identity-readiness-${heap}.tsv" \
      "${OUT}/thread-identity-warmup-${heap}.tsv" \
      "${OUT}/thread-identity-readiness-to-warmup-${heap}.tsv"
  fi

  local rss_before
  local rss_peak
  local rss_after
  local fd_before
  local fd_after
  local tcp_before
  local tcp_after
  local thread_before
  local thread_before_attempts
  local thread_peak
  local thread_after
  local thread_after_attempts
  local thread_observation
  rss_before="$(measure_rss_kib "${CURRENT_PID}")"
  rss_peak="${rss_before}"
  fd_before="$(measure_fd_count "${CURRENT_PID}")"
  tcp_before="$(measure_tcp_count "${CURRENT_PID}")"
  if ! thread_observation="$(hq0856_measure_thread_quiescence "${CURRENT_PID}" \
      before "${OUT}/thread-before-${heap}.tsv" "${THREAD_STABLE_SAMPLES}" \
      "${THREAD_MAX_ATTEMPTS}" "${THREAD_SAMPLE_INTERVAL_SECONDS}")"; then
    echo "[hq0856] thread baseline did not quiesce heap=${heap}" >&2
    return 1
  fi
  read -r thread_before thread_before_attempts <<<"${thread_observation}"
  thread_peak="${thread_before}"
  local warmup_baseline_match=0
  if [[ "${warmup_thread_count}" == "${thread_before}" ]]; then
    warmup_baseline_match=1
  fi
  if [[ "${warmup_baseline_match}" != "1" ]]; then
    echo "[hq0856] thread baseline changed after converged warm-up heap=${heap} warmup=${warmup_thread_count} baseline=${thread_before}" >&2
    return 1
  fi

  local round=0
  while [[ "${round}" -lt "${ROUNDS}" ]]; do
    hq0856_run_request_round "${base}" "${errors_file}" load

    local current_rss
    current_rss="$(measure_rss_kib "${CURRENT_PID}")"
    if [[ "${current_rss}" -gt "${rss_peak}" ]]; then
      rss_peak="${current_rss}"
    fi
    local current_threads
    current_threads="$(measure_thread_count "${CURRENT_PID}")"
    if [[ "${current_threads}" =~ ^[0-9]+$ && "${thread_peak}" =~ ^[0-9]+$ ]] && \
       [[ "${current_threads}" -gt "${thread_peak}" ]]; then
      thread_peak="${current_threads}"
    fi
    round=$((round + 1))
  done

  sleep 1
  if [[ "${THREAD_IDENTITY_DIAGNOSTIC}" == "1" ]]; then
    if ! identity_load="$(hq0856_capture_thread_identity_snapshot "${CURRENT_PID}" \
        "load-${heap}" "${OUT}")"; then
      echo "[hq0856] load thread identity unavailable heap=${heap}" >&2
      return 1
    fi
    hq0856_diff_thread_identity_snapshots "warmup" "load" \
      "${OUT}/thread-identity-warmup-${heap}.tsv" \
      "${OUT}/thread-identity-load-${heap}.tsv" \
      "${OUT}/thread-identity-warmup-to-load-${heap}.tsv"
    identity_warmup_to_load_added="$(awk -F '\t' 'FNR > 1 && $3 == "added" { count += 1 } END { print count + 0 }' \
      "${OUT}/thread-identity-warmup-to-load-${heap}.tsv")"
    identity_warmup_to_load_removed="$(awk -F '\t' 'FNR > 1 && $3 == "removed" { count += 1 } END { print count + 0 }' \
      "${OUT}/thread-identity-warmup-to-load-${heap}.tsv")"
  fi
  local endpoint_snapshot
  local last_async_snapshot
  endpoint_snapshot="$(curl -fsS --http1.1 --max-time 3 "${base}/metrics")"
  sleep 1
  last_async_snapshot="$(grep '\[hq0856-runtime\].*\"requestQueueDepth\":0}' "${log}" | tail -1 || true)"
  rss_after="$(measure_rss_kib "${CURRENT_PID}")"
  fd_after="$(measure_fd_count "${CURRENT_PID}")"
  tcp_after="$(measure_tcp_count "${CURRENT_PID}")"
  if ! thread_observation="$(hq0856_measure_thread_quiescence "${CURRENT_PID}" \
      after "${OUT}/thread-after-${heap}.tsv" "${THREAD_STABLE_SAMPLES}" \
      "${THREAD_MAX_ATTEMPTS}" "${THREAD_SAMPLE_INTERVAL_SECONDS}")"; then
    echo "[hq0856] settled thread count did not quiesce heap=${heap}" >&2
    return 1
  fi
  read -r thread_after thread_after_attempts <<<"${thread_observation}"
  if [[ "${THREAD_IDENTITY_DIAGNOSTIC}" == "1" ]]; then
    if ! identity_settled="$(hq0856_capture_thread_identity_snapshot "${CURRENT_PID}" \
        "settled-${heap}" "${OUT}")"; then
      echo "[hq0856] settled thread identity unavailable heap=${heap}" >&2
      return 1
    fi
    hq0856_diff_thread_identity_snapshots "load" "settled" \
      "${OUT}/thread-identity-load-${heap}.tsv" \
      "${OUT}/thread-identity-settled-${heap}.tsv" \
      "${OUT}/thread-identity-load-to-settled-${heap}.tsv"
  fi

  local error_count
  error_count="$(wc -l < "${errors_file}" | tr -d ' ')"
  local request_count
  local warmup_request_count
  request_count="$(hq0856_request_count_for_rounds "${ROUNDS}")"
  warmup_request_count="$(hq0856_request_count_for_rounds "$((WARMUP_ROUNDS * warmup_windows))")"
  local result
  result="heap=${heap} requests=${request_count} errors=${error_count} warmupRoundsPerWindow=${WARMUP_ROUNDS} warmupWindows=${warmup_windows} warmupStableWindows=${WARMUP_STABLE_WINDOWS} warmupMaxWindows=${WARMUP_MAX_WINDOWS} warmupRequests=${warmup_request_count} warmupControlRequests=${warmup_control_requests} warmupErrors=${warmup_error_count} warmupThreadCount=${warmup_thread_count} warmupThreadAttempts=${warmup_thread_attempts} warmupBaselineMatch=${warmup_baseline_match} requestRoundShape=hold2+poll8+large1 rssBeforeKiB=${rss_before} rssPeakKiB=${rss_peak} rssAfterKiB=${rss_after} fdBefore=${fd_before} fdAfter=${fd_after} tcpBefore=${tcp_before} tcpAfter=${tcp_after} threadBefore=${thread_before} threadPeak=${thread_peak} threadAfter=${thread_after} threadSettleAllowance=${THREAD_SETTLE_ALLOWANCE} threadSampling=consecutive-equal-v1 threadStableSamples=${THREAD_STABLE_SAMPLES} threadMaxAttempts=${THREAD_MAX_ATTEMPTS} threadSampleIntervalSeconds=${THREAD_SAMPLE_INTERVAL_SECONDS} threadBeforeAttempts=${thread_before_attempts} threadAfterAttempts=${thread_after_attempts}"
  printf '%s\n' "${result}" | tee -a "${OUT}/summary.txt"
  printf '%s\n' "endpointSnapshot=${endpoint_snapshot}" | tee -a "${OUT}/summary.txt"
  printf '%s\n' "lastAsyncSnapshot=${last_async_snapshot}" | tee -a "${OUT}/summary.txt"
  if [[ "${THREAD_IDENTITY_DIAGNOSTIC}" == "1" ]]; then
    printf '%s\n' "threadIdentityDiagnostic=sample-v1 heap=${heap} readiness=${identity_readiness} warmup=${identity_warmup} load=${identity_load} settled=${identity_settled} warmupToLoadAdded=${identity_warmup_to_load_added} warmupToLoadRemoved=${identity_warmup_to_load_removed}" | tee -a "${OUT}/summary.txt"
  fi

  if [[ "${error_count}" != "0" ]]; then
    echo "[hq0856] request errors observed heap=${heap}" >&2
    return 1
  fi
  if [[ "${THREAD_IDENTITY_DIAGNOSTIC}" == "1" && "${identity_warmup_to_load_added}" != "0" ]]; then
    echo "[hq0856] measured load added post-warm-up thread identities heap=${heap} added=${identity_warmup_to_load_added}" >&2
    return 1
  fi
  if [[ "${thread_before}" =~ ^[0-9]+$ && "${thread_after}" =~ ^[0-9]+$ ]] && \
     [[ "${thread_after}" -gt $((thread_before + THREAD_SETTLE_ALLOWANCE)) ]]; then
    echo "[hq0856] thread count exceeded settle allowance heap=${heap} before=${thread_before} after=${thread_after} allowance=${THREAD_SETTLE_ALLOWANCE}" >&2
    return 1
  fi
  # The metrics request observes itself, so a settled server reports exactly
  # one active/in-flight request here. The asynchronous log snapshot remains
  # receipt evidence but is not used as a timing-sensitive gate.
  if [[ "${endpoint_snapshot}" != *'"selectedBackend":"ignite-native-h1"'* ]] ||
     [[ "${endpoint_snapshot}" != *'"activeConnections":1'* ]] ||
     [[ "${endpoint_snapshot}" != *'"activeKeepAliveConnections":0'* ]] ||
     [[ "${endpoint_snapshot}" != *'"inFlightRequests":1'* ]] ||
     [[ "${endpoint_snapshot}" != *'"requestQueueDepth":0'* ]]; then
    echo "[hq0856] runtime counters did not settle heap=${heap}" >&2
    return 1
  fi

  kill "${CURRENT_PID}" 2>/dev/null || true
  wait "${CURRENT_PID}" 2>/dev/null || true
  CURRENT_PID=""
}

cd "${ROOT}"
if [[ "${IGNITE_HQ0856_SKIP_BUILD:-0}" != "1" ]]; then
  cjpm build
else
  echo "[hq0856] skipping package build; using the caller-verified target tree"
fi
case "${HEAP_PROFILE}" in
  both)
    run_profile "256mb" 18893
    run_profile "512mb" 18894
    ;;
  256mb) run_profile "256mb" 18893 ;;
  512mb) run_profile "512mb" 18894 ;;
esac

echo "[hq0856] receipt=${OUT}/summary.txt"
